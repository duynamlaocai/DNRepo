#import "../../DNYT.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"
#import <objc/runtime.h>

#import <Foundation/Foundation.h>
#import <objc/message.h>

static NSString *const DNYTTVName = @"TVHTML5";
static NSString *const DNYTTVVersion = @"7.20260707.07.00";
static NSString *const DNYTTVNumber = @"7";
static NSString *const DNYTTVDeviceMake = @"Sony";
static NSString *const DNYTTVDeviceModel = @"PS4";
static NSString *const DNYTTVOSName = @"PlayStation 4";
static NSString *const DNYTTVPlatform = @"GAME_CONSOLE";
static NSString *const DNYTTVUserAgent =
    @"Mozilla/5.0 (PS4; Leanback Shell) Gecko/20100101 Firefox/65.0 "
     "LeanbackShell/01.00.01.75 Sony PS4/ (PS4, , no, CH)";
static NSString *const DNYTTVWiiUUserAgent =
    @"Mozilla/5.0 (Nintendo WiiU) AppleWebKit/534.52 (KHTML, like Gecko) NX/2.1.0.8.23 NintendoBrowser/1.1.0.7579.EU";
static char DNYTTVAgentKey;
static char DNYTTVSignedInKey;
static NSString *const DNYTTVVisitorKey = @"DNYT.Cache.TVVisitor";
static NSString *const DNYTTVTimestampKey = @"DNYT.Cache.TVSignatureTimestamps";
static const NSTimeInterval DNYTTVVisitorLifetime = 30.0 * 24.0 * 60.0 * 60.0;

// The user agent a TV response was fetched with: its stream requests have to match it.
NSString *DNYTTVUserAgentForResponse(id response) {
    NSString *agent = response ? objc_getAssociatedObject(response, &DNYTTVAgentKey) : nil;
    return agent ?: DNYTTVUserAgent;
}

BOOL DNYTTVResponseSignedIn(id response) {
    return response != nil && objc_getAssociatedObject(response, &DNYTTVSignedInKey) != nil;
}

static NSDictionary *DNYTTVContext(NSString *visitor) {
    NSMutableDictionary *client = [@{
        @"clientName": DNYTTVName, @"clientVersion": DNYTTVVersion,
        @"platform": DNYTTVPlatform, @"deviceMake": DNYTTVDeviceMake,
        @"deviceModel": DNYTTVDeviceModel, @"osName": DNYTTVOSName, @"osVersion": @"",
        @"hl": DNYTYouTubeRequestLanguage(), @"gl": @"GB", @"utcOffsetMinutes": @0} mutableCopy];
    if (visitor.length != 0) client[@"visitorData"] = visitor;
    return @{@"client": client, @"request": @{@"useSsl": @YES},
             @"user": @{@"lockedSafetyMode": @NO}};
}

NSDictionary<NSString *, NSString *> *DNYTTVHeaders(NSString *visitor) {
    NSMutableDictionary *headers = [@{
        @"User-Agent": DNYTTVUserAgent, @"X-YouTube-Client-Name": DNYTTVNumber,
        @"X-YouTube-Client-Version": DNYTTVVersion, @"Origin": @"https://www.youtube.com"} mutableCopy];
    if (visitor.length != 0) headers[@"X-Goog-Visitor-Id"] = visitor;
    return headers;
}

static void DNYTTVAppendField(NSMutableData *data, uint64_t key, NSData *value) {
    while (key >= 0x80) { uint8_t byte = (uint8_t)(key | 0x80); [data appendBytes:&byte length:1]; key >>= 7; }
    uint8_t last = (uint8_t)key;
    [data appendBytes:&last length:1];
    if (value == nil) return;
    uint64_t length = value.length;
    while (length >= 0x80) { uint8_t byte = (uint8_t)(length | 0x80); [data appendBytes:&byte length:1]; length >>= 7; }
    uint8_t tail = (uint8_t)length;
    [data appendBytes:&tail length:1];
    [data appendData:value];
}

NSData *DNYTTVClientInfo(void) {
    NSMutableData *data = [NSMutableData data];
    NSData *(^text)(NSString *) = ^NSData *(NSString *value) {
        return [value dataUsingEncoding:NSUTF8StringEncoding];
    };
    DNYTTVAppendField(data, (12 << 3) | 2, text(DNYTTVDeviceMake));
    DNYTTVAppendField(data, (13 << 3) | 2, text(DNYTTVDeviceModel));
    DNYTTVAppendField(data, (16 << 3) | 0, nil);
    uint8_t name = 7;
    [data appendBytes:&name length:1];
    DNYTTVAppendField(data, (17 << 3) | 2, text(DNYTTVVersion));
    DNYTTVAppendField(data, (18 << 3) | 2, text(DNYTTVOSName));
    DNYTTVAppendField(data, (21 << 3) | 2, text(@"en"));
    DNYTTVAppendField(data, (22 << 3) | 2, text(@"GB"));
    return data;
}

static NSData *DNYTTVFetch(NSURLRequest *request, NSInteger *status) {
    __block NSData *result = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
        result = data;
        code = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
    if (status != NULL) *status = code;
    return result;
}

static NSMutableURLRequest *DNYTTVRequest(NSString *path, NSDictionary *body, NSString *visitor) {
    NSURL *URL = [NSURL URLWithString:[@"https://youtubei.googleapis.com/youtubei/v1/" stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *headers = DNYTTVHeaders(visitor);
    for (NSString *key in headers) [request setValue:headers[key] forHTTPHeaderField:key];
    return request;
}

static NSString *DNYTTVVisitor(BOOL refresh) {
    NSDictionary *cached = DNYTPreferenceObject(DNYTTVVisitorKey);
    if (!refresh && [cached isKindOfClass:NSDictionary.class]) {
        NSString *value = cached[@"id"];
        NSNumber *time = cached[@"time"];
        if ([value isKindOfClass:NSString.class] && value.length != 0 &&
            NSDate.date.timeIntervalSince1970 - time.doubleValue < DNYTTVVisitorLifetime) {
            return value;
        }
    }
    NSInteger status = 0;
    NSData *data = DNYTTVFetch(DNYTTVRequest(
        @"guide?prettyPrint=false&fields=responseContext.visitorData",
        @{@"context": DNYTTVContext(nil)}, nil), &status);
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSString *visitor = [json isKindOfClass:NSDictionary.class] ? json[@"responseContext"][@"visitorData"] : nil;
    if ([visitor isKindOfClass:NSString.class] && visitor.length != 0) {
        DNYTSetPreferenceObject(DNYTTVVisitorKey,
            @{@"id": visitor, @"time": @(NSDate.date.timeIntervalSince1970)});
        return visitor;
    }
    DNYTDownloadLog(@"tv", @"visitor failed http=%ld", (long)status);
    return nil;
}

static NSString *DNYTTVFirstMatch(NSString *text, NSString *pattern) {
    if (text.length == 0) return nil;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return match ? [text substringWithRange:[match rangeAtIndex:1]] : nil;
}

static BOOL DNYTTVPlayer(NSString **playerID, NSString **playerJS, NSInteger *timestamp) {
    static NSString *cachedIdentifier;
    static CFAbsoluteTime cachedAt;
    NSString *identifier = nil;
    @synchronized (DNYTTVTimestampKey) {
        if (cachedIdentifier.length != 0 && CFAbsoluteTimeGetCurrent() - cachedAt < 6.0 * 60.0 * 60.0) {
            identifier = cachedIdentifier;
        }
    }
    if (identifier.length == 0) {
        NSData *api = DNYTTVFetch([NSURLRequest requestWithURL:
            [NSURL URLWithString:@"https://www.youtube.com/iframe_api"]], NULL);
        identifier = DNYTTVFirstMatch(
            api ? [[NSString alloc] initWithData:api encoding:NSUTF8StringEncoding] : nil,
            @"player\\\\?/([0-9a-f]{8})\\\\?/");
        if (identifier.length == 0) return NO;
        @synchronized (DNYTTVTimestampKey) {
            cachedIdentifier = identifier;
            cachedAt = CFAbsoluteTimeGetCurrent();
        }
    }
    *playerID = identifier;
    NSDictionary *known = DNYTPreferenceObject(DNYTTVTimestampKey);
    NSNumber *stored = [known isKindOfClass:NSDictionary.class] ? known[identifier] : nil;
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory
                                                         inDomains:NSUserDomainMask].firstObject;
    NSString *prepared = [caches URLByAppendingPathComponent:
        [NSString stringWithFormat:@"DNYT-player-ejs9tv-%@.js", identifier]].path;
    if (stored != nil && [NSFileManager.defaultManager fileExistsAtPath:prepared]) {
        *timestamp = stored.integerValue;
        return YES;
    }
    // The TV build of the player script: the main one breaks the challenge solver for some
    // accounts ("addOnDisposeCallback is not a function"), as yt-dlp found.
    NSString *source = nil;
    for (NSString *variant in @[@"tv-player-ias.vflset/tv-player-ias.js", @"player_ias.vflset/en_US/base.js"]) {
        NSString *address = [NSString stringWithFormat:@"https://www.youtube.com/s/player/%@/%@", identifier, variant];
        NSData *js = DNYTTVFetch([NSURLRequest requestWithURL:[NSURL URLWithString:address]], NULL);
        source = js ? [[NSString alloc] initWithData:js encoding:NSUTF8StringEncoding] : nil;
        if (source.length > 100000) break;
        source = nil;
    }
    NSString *value = DNYTTVFirstMatch(source, @"(?:signatureTimestamp|sts)\\s*:\\s*(\\d{5})");
    if (source.length == 0) return NO;
    *playerJS = source;
    *timestamp = value.integerValue;
    NSMutableDictionary *updated = [known isKindOfClass:NSDictionary.class] ? [known mutableCopy] : [NSMutableDictionary dictionary];
    if (updated.count > 8) [updated removeAllObjects];
    updated[identifier] = @(value.integerValue);
    DNYTSetPreferenceObject(DNYTTVTimestampKey, updated);
    return YES;
}

// Videos whose TV fetch is on a retry right now (the first try was refused).
static NSMutableSet<NSString *> *DNYTTVRetryingVideos;

BOOL DNYTTVFetchRetrying(NSString *videoID) {
    @synchronized (DNYTTVRetryingVideos) { return [DNYTTVRetryingVideos containsObject:videoID]; }
}

static void DNYTTVSetRetrying(NSString *videoID, BOOL retrying) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ DNYTTVRetryingVideos = [NSMutableSet set]; });
    @synchronized (DNYTTVRetryingVideos) {
        if (retrying) [DNYTTVRetryingVideos addObject:videoID];
        else [DNYTTVRetryingVideos removeObject:videoID];
    }
}

void DNYTTVFetchPlayerResponse(NSString *videoID, void (^completion)(id _Nullable response,
                                                                      NSString * _Nullable visitor,
                                                                      NSError * _Nullable error)) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *(^failure)(NSString *) = ^NSError *(NSString *message) {
            DNYTDownloadLog(@"tv", @"video=%@ %@", videoID, message);
            return [NSError errorWithDomain:@"DNYTTVClient" code:1
                                   userInfo:@{NSLocalizedDescriptionKey: message}];
        };
        NSString *playerID = nil, *playerJS = nil;
        NSInteger timestamp = 0;
        if (!DNYTTVPlayer(&playerID, &playerJS, &timestamp)) {
            completion(nil, nil, failure(@"player script unavailable"));
            return;
        }
        id response = nil;
        NSString *visitor = nil;
        NSString *reason = nil;
        NSString *agent = DNYTTVUserAgent;
        // Attempts, each only when the last refusal calls for it:
        //   PS4 with the cached visitor ID
        //   bot check     -> PS4 with a fresh visitor ID (the old one was flagged), then signed in with
        //                    the app's own account (what the check asks for), then Wii U
        //   other refusal -> Wii U: YouTube serves each TV device separately
        //   age, sign-in or members only -> PS4 signed in with the app's own account
        BOOL freshVisitorTried = NO, wiiTried = NO, signedInTried = NO;
        NSString *authHeader = nil;
        for (NSInteger attempt = 0; attempt < 5 && response == nil; attempt++) {
            if (attempt > 0) {
                NSString *text = reason.lowercaseString ?: @"";
                const BOOL bot = [text containsString:@"bot"];
                const BOOL gated = !bot && ([text containsString:@"age"] || [text containsString:@"sign in"] ||
                                            [text containsString:@"member"] || [text containsString:@"login"]);
                if (bot && !freshVisitorTried) {
                    freshVisitorTried = YES;
                    visitor = DNYTTVVisitor(YES);
                    agent = DNYTTVUserAgent;
                } else if ((bot || gated) && !signedInTried &&
                           (authHeader = DNYTYouTubeAuthHeader()).length != 0) {
                    signedInTried = YES;
                    agent = DNYTTVUserAgent;
                } else if (gated && !signedInTried) {
                    DNYTDownloadLog(@"tv", @"video=%@ signed-in retry skipped: not signed in", videoID);
                    break;
                } else if (!gated && !wiiTried) {
                    wiiTried = YES;
                    authHeader = nil;
                    agent = DNYTTVWiiUUserAgent;
                } else {
                    break;
                }
                DNYTTVSetRetrying(videoID, YES);
                DNYTDownloadLog(@"tv", @"video=%@ retry %@", videoID,
                                  authHeader ? @"signed in" : agent == DNYTTVWiiUUserAgent ? @"as Wii U" : @"fresh visitor");
            } else {
                visitor = DNYTTVVisitor(NO);
            }
            NSMutableDictionary *body = [@{
                @"context": DNYTTVContext(visitor), @"videoId": videoID,
                @"contentCheckOk": @YES, @"racyCheckOk": @YES} mutableCopy];
            if (timestamp != 0) {
                body[@"playbackContext"] = @{@"contentPlaybackContext": @{
                    @"html5Preference": @"HTML5_PREF_WANTS", @"signatureTimestamp": @(timestamp)}};
            }
            NSMutableURLRequest *request = DNYTTVRequest(@"player?alt=proto", body, visitor);
            [request setValue:agent forHTTPHeaderField:@"User-Agent"];
            if (authHeader.length != 0) [request setValue:authHeader forHTTPHeaderField:@"Authorization"];
            NSInteger status = 0;
            NSData *proto = DNYTTVFetch(request, &status);
            Class responseClass = NSClassFromString(@"YTIPlayerResponse");
            id parsed = responseClass && proto.length
                ? ((id (*)(id, SEL, id, NSError **))objc_msgSend)([responseClass alloc],
                    NSSelectorFromString(@"initWithData:error:"), proto, NULL) : nil;
            id streaming = [parsed valueForKey:@"streamingData"];
            NSString *serverURL = [streaming valueForKey:@"serverAbrStreamingURL"];
            if ([serverURL isKindOfClass:NSString.class] && serverURL.length != 0) {
                response = parsed;
                if (attempt > 0) {
                    DNYTDownloadLog(@"tv", @"video=%@ retry worked (%@)", videoID,
                                      authHeader ? @"signed in" : agent == DNYTTVWiiUUserAgent ? @"Wii U" : @"fresh visitor");
                }
            } else {
                id playability = [parsed valueForKey:@"playabilityStatus"];
                NSString *why = [playability valueForKey:@"reason"];
                reason = [why isKindOfClass:NSString.class] && why.length != 0 ? why : nil;
                if (reason == nil) reason = [NSString stringWithFormat:@"http=%ld", (long)status];
                id code = nil;
                @try { code = [playability valueForKey:@"status"]; } @catch (__unused NSException *exception) {}
                DNYTDownloadLog(@"tv", @"video=%@ refused%@ status=%@ http=%ld: %@", videoID,
                                  authHeader.length != 0 ? @" signed in" : @"", code ?: @"?", (long)status, reason);
            }
        }
        if (response != nil) {
            objc_setAssociatedObject(response, &DNYTTVAgentKey, agent, OBJC_ASSOCIATION_COPY);
            if (authHeader.length != 0) objc_setAssociatedObject(response, &DNYTTVSignedInKey, @YES, OBJC_ASSOCIATION_RETAIN);
        }
        if (response == nil) reason = [@"no stream reason=" stringByAppendingString:reason ?: @"none"];
        if (response == nil) {
            completion(nil, nil, failure(reason ?: @"no response"));
            DNYTTVSetRetrying(videoID, NO);
            return;
        }
        id streaming = [response valueForKey:@"streamingData"];
        NSString *serverURL = [streaming valueForKey:@"serverAbrStreamingURL"];
        NSString *solved = DNYTSolveURLParameterN(playerID, playerJS, serverURL);
        if ([solved isEqualToString:serverURL] && [serverURL containsString:@"&n="]) {
            completion(nil, nil, failure(@"n challenge unsolved"));
            DNYTTVSetRetrying(videoID, NO);
            return;
        }
        [streaming setValue:solved forKey:@"serverAbrStreamingURL"];
        completion(response, visitor, nil);
        // Only now: the URL above still had to be solved after the retry worked, and the player
        // gave up in that gap when this was cleared earlier.
        DNYTTVSetRetrying(videoID, NO);
    });
}
