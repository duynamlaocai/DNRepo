#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"
#import "../Downloads/SABRDownloader.h"

#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>

// visionOS client identifiers from yt-dlp (Unlicense, public domain)
static NSString *const DNYTVisionClientName    = @"VISIONOS";
static NSString *const DNYTVisionClientVersion = @"1.02";
static NSString *const DNYTVisionDeviceMake    = @"Apple";
static NSString *const DNYTVisionDeviceModel   = @"RealityDevice17,1";
static NSString *const DNYTVisionOSName        = @"visionOS";
static NSString *const DNYTVisionOSVersion     = @"26.5.23O471";
static NSString *const DNYTVisionUserAgent     =
    @"Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 "
     "(KHTML, like Gecko) Version/26.0 Safari/605.1.15";

static const NSTimeInterval DNYTHLSCacheLifetime = 4.0 * 60.0 * 60.0;

static IMP DNYTHLSOrigInitFull;
static IMP DNYTHLSOrigInitShort;
static IMP DNYTHLSOrigInitRental;
static IMP DNYTHLSOrigParseString;
static IMP DNYTHLSOrigSetConstraint;
static IMP DNYTHLSOrigPlay;
static IMP DNYTHLSOrigPause;
static IMP DNYTHLSOrigScrubStart;
static IMP DNYTHLSOrigScrubEnd;

static NSMutableDictionary<NSString *, NSDictionary *> *DNYTHLSCache;
static NSMutableDictionary<NSString *, NSMutableArray *> *DNYTHLSPending;
static NSMutableDictionary<NSString *, id> *DNYTHLSOriginals;

static NSMutableDictionary<NSString *, NSString *> *DNYTHLSSources;
static NSMutableSet<NSString *> *DNYTHLSFallbacks;
static BOOL DNYTHLSInScrubStart;
static BOOL DNYTHLSScrubPaused;
static NSUInteger DNYTHLSScrubGeneration;

static BOOL DNYTHLSEnabled(void) {
    return DNYTPlaybackFixMode() == 2;
}

static id DNYTHLSGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL DNYTHLSBool(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static long long DNYTHLSInteger(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return LLONG_MIN;
    const char *type = [object methodSignatureForSelector:selector].methodReturnType;
    if (type[0] == 'i') return ((int (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'q' || type[0] == 'l') return ((long long (*)(id, SEL))objc_msgSend)(object, selector);
    if (type[0] == 'B' || type[0] == 'c') return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    return LLONG_MIN;
}

static NSDictionary *DNYTVisionContext(NSString *visitor) {
    NSMutableDictionary *client = [@{
        @"clientName": DNYTVisionClientName,
        @"clientVersion": DNYTVisionClientVersion,
        @"deviceMake": DNYTVisionDeviceMake,
        @"deviceModel": DNYTVisionDeviceModel,
        @"osName": DNYTVisionOSName,
        @"osVersion": DNYTVisionOSVersion,
        @"userAgent": DNYTVisionUserAgent,
        @"hl": DNYTYouTubeRequestLanguage(),
        @"gl": @"US"
    } mutableCopy];
    if (visitor.length != 0) client[@"visitorData"] = visitor;
    return @{@"client": client};
}

static NSMutableURLRequest *DNYTVisionRequest(NSString *path, NSDictionary *body, NSString *visitor) {
    NSURL *url = [NSURL URLWithString:[@"https://youtubei.googleapis.com/youtubei/v1/" stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 12;
    request.HTTPMethod = @"POST";
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:DNYTVisionUserAgent forHTTPHeaderField:@"User-Agent"];
    if (visitor.length != 0) [request setValue:visitor forHTTPHeaderField:@"X-Goog-Visitor-Id"];
    return request;
}

static NSString *DNYTVisionVisitor(void) {
    NSDictionary *cached = DNYTPreferenceObject(@"DNYT.Cache.DirectVisitor");
    NSString *value = [cached isKindOfClass:NSDictionary.class] ? cached[@"id"] : nil;
    if ([value isKindOfClass:NSString.class] && value.length != 0) return value;
    static NSString *fetched;
    if (fetched.length != 0) return fetched;
    __block NSString *visitor = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:DNYTVisionRequest(
        @"guide?prettyPrint=false&fields=responseContext.visitorData",
        @{@"context": DNYTVisionContext(nil)}, nil)
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id found = [json isKindOfClass:NSDictionary.class] ? json[@"responseContext"][@"visitorData"] : nil;
        if ([found isKindOfClass:NSString.class]) visitor = found;
        if (visitor == nil) {
            DNYTDownloadLog(@"hls", @"visitor failed http=%ld bytes=%lu error=%@",
                              [response isKindOfClass:NSHTTPURLResponse.class] ? (long)((NSHTTPURLResponse *)response).statusCode : 0L,
                              (unsigned long)data.length,
                              error != nil ? [NSString stringWithFormat:@"%@ %ld %@", error.domain, (long)error.code,
                                              error.localizedDescription] : @"none");
        }
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)));
    fetched = visitor;
    return visitor;
}

static NSString *DNYTHLSCachedURL(NSString *videoID) {
    @synchronized (DNYTHLSCache) {
        NSDictionary *entry = DNYTHLSCache[videoID];
        if (entry == nil) return nil;
        if (NSDate.date.timeIntervalSince1970 - [entry[@"time"] doubleValue] > DNYTHLSCacheLifetime) {
            [DNYTHLSCache removeObjectForKey:videoID];
            return nil;
        }
        return entry[@"url"];
    }
}

static void DNYTHLSFetchVisionThen(NSString *videoID, void (^done)(BOOL ready));

static void DNYTHLSFetchVision(NSString *videoID) {
    DNYTHLSFetchVisionThen(videoID, nil);
}

static void DNYTHLSFetchVisionThen(NSString *videoID, void (^done)(BOOL ready)) {
    @synchronized (DNYTHLSCache) {
        const BOOL cached = DNYTHLSCachedURL(videoID) != nil;
        if (cached) {
            if (done != nil) done(YES);
            return;
        }
        NSMutableArray *waiters = DNYTHLSPending[videoID];
        if (waiters != nil) {
            if (done != nil) [waiters addObject:[done copy]];
            return;
        }
        waiters = [NSMutableArray array];
        if (done != nil) [waiters addObject:[done copy]];
        DNYTHLSPending[videoID] = waiters;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *visitor = DNYTVisionVisitor();
        NSDictionary *body = @{
            @"context": DNYTVisionContext(visitor),
            @"videoId": videoID,
            @"contentCheckOk": @YES,
            @"racyCheckOk": @YES
        };
        [[NSURLSession.sharedSession dataTaskWithRequest:DNYTVisionRequest(@"player?prettyPrint=false", body, visitor)
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            NSDictionary *root = [json isKindOfClass:NSDictionary.class] ? json : @{};
            const NSInteger http = [response isKindOfClass:NSHTTPURLResponse.class]
                ? ((NSHTTPURLResponse *)response).statusCode : 0;
            NSDictionary *playability = [root[@"playabilityStatus"] isKindOfClass:NSDictionary.class]
                ? root[@"playabilityStatus"] : @{};
            NSDictionary *streaming = [root[@"streamingData"] isKindOfClass:NSDictionary.class]
                ? root[@"streamingData"] : @{};
            NSString *hls = [streaming[@"hlsManifestUrl"] isKindOfClass:NSString.class] ? streaming[@"hlsManifestUrl"] : nil;
            NSArray *waiters;
            @synchronized (DNYTHLSCache) {
                waiters = [DNYTHLSPending[videoID] copy];
                [DNYTHLSPending removeObjectForKey:videoID];
                if (hls.length != 0) {
                    DNYTHLSCache[videoID] = @{@"url": hls, @"time": @(NSDate.date.timeIntervalSince1970)};
                }
            }
            if (hls.length == 0) {
                // A missing status means the request itself failed (network,
                // proxy, non-JSON reply), not that YouTube refused the video.
                DNYTDownloadLog(@"hls", @"vision video=%@ playability=%@ reason=%@ http=%ld bytes=%lu visitor=%d error=%@",
                                  videoID, playability[@"status"] ?: @"-", playability[@"reason"] ?: @"-", (long)http,
                                  (unsigned long)data.length, visitor.length != 0,
                                  error != nil ? [NSString stringWithFormat:@"%@ %ld %@", error.domain, (long)error.code,
                                                  error.localizedDescription] : @"none");
            }
            for (void (^waiter)(BOOL) in waiters) waiter(hls.length != 0);
        }] resume];
    });
}

static NSString *DNYTHLSLastVideo;

BOOL DNYTHLSBeginFallback(NSString *videoID, void (^ready)(BOOL available)) {
    if (!DNYTHLSEnabled() || DNYTHLSSources == nil) return NO;
    @synchronized (DNYTHLSSources) {
        // the player has no video yet when the manifest fails on load
        if (videoID.length == 0) videoID = DNYTHLSLastVideo;
        if (videoID.length == 0) return NO;
        if (![DNYTHLSSources[videoID] isEqualToString:@"ios"]) return NO;
        if ([DNYTHLSFallbacks containsObject:videoID]) return YES;
        [DNYTHLSFallbacks addObject:videoID];
    }
    DNYTHLSFetchVisionThen(videoID, ^(BOOL available) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ready(available);
            @synchronized (DNYTHLSSources) {
                [DNYTHLSFallbacks removeObject:videoID];
            }
        });
    });
    return YES;
}

id DNYTHLSOriginalResponse(NSString *videoID) {
    if (videoID.length == 0 || DNYTHLSOriginals == nil) return nil;
    @synchronized (DNYTHLSOriginals) {
        return DNYTHLSOriginals[videoID];
    }
}

static void DNYTHLSKeepOriginal(NSString *videoID, id data) {
    if (![data respondsToSelector:@selector(copyWithZone:)]) return;
    id copy = [data copy];
    if (copy == nil) return;
    @synchronized (DNYTHLSOriginals) {
        if (DNYTHLSOriginals.count > 20) [DNYTHLSOriginals removeAllObjects];
        DNYTHLSOriginals[videoID] = copy;
    }
}

static void DNYTHLSSwap(id data) {
    if (!DNYTHLSEnabled() || data == nil) return;
    NSString *videoID = DNYTHLSGet(DNYTHLSGet(data, @"videoDetails"), @"videoId");
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) {
        DNYTDebugLog(@"hls", @"skip no video id class=%@", NSStringFromClass([data class]));
        return;
    }
    id streaming = DNYTHLSGet(data, @"streamingData");
    if (streaming == nil) {
        DNYTDebugLog(@"hls", @"skip video=%@ no streaming data", videoID);
        return;
    }
    if (DNYTHLSBool(streaming, @"isLivePlayback")) {
        DNYTDebugLog(@"hls", @"skip video=%@ live", videoID);
        return;
    }
    SEL setHLS = NSSelectorFromString(@"setHlsManifestURL:");
    SEL setSABR = NSSelectorFromString(@"setHasServerAbrStreamingURL:");
    SEL setOnesie = NSSelectorFromString(@"setHasOnesieStreamingURL:");
    if (![streaming respondsToSelector:setHLS] || ![streaming respondsToSelector:setSABR] ||
        ![streaming respondsToSelector:setOnesie]) {
        DNYTDebugLog(@"hls", @"skip video=%@ setters missing class=%@", videoID,
                       NSStringFromClass([streaming class]));
        return;
    }
    NSString *ios = DNYTHLSGet(streaming, @"hlsManifestURL");
    if (![ios isKindOfClass:NSString.class]) ios = nil;
    const NSUInteger token = DNYTSABRPoTokenLength();
    const BOOL untrusted = token > 0 && token < 100;
    DNYTHLSFetchVision(videoID);
    NSString *vision = DNYTHLSCachedURL(videoID);
    if (vision.length == 0 && (untrusted || ios.length == 0)) {
        const CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 1.5;
        while (vision.length == 0 && CFAbsoluteTimeGetCurrent() < deadline) {
            usleep(20000);
            vision = DNYTHLSCachedURL(videoID);
        }
    }
    DNYTDebugLog(@"hls", @"check video=%@ token=%lu ios=%d vision=%d", videoID, (unsigned long)token,
                   ios.length != 0, vision.length != 0);
    NSString *chosen = vision.length != 0 ? vision : ios;
    if (chosen.length == 0) {
        DNYTDownloadLog(@"hls", @"skip video=%@ no manifest", videoID);
        return;
    }
    DNYTHLSKeepOriginal(videoID, data);
    ((void (*)(id, SEL, id))objc_msgSend)(streaming, setHLS, chosen);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(streaming, setSABR, NO);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(streaming, setOnesie, NO);
    NSMutableArray *formats = DNYTHLSGet(streaming, @"adaptiveFormatsArray");
    if ([formats respondsToSelector:@selector(removeAllObjects)]) [formats removeAllObjects];
    @synchronized (DNYTHLSSources) {
        if (DNYTHLSSources.count > 50) [DNYTHLSSources removeAllObjects];
        DNYTHLSSources[videoID] = vision.length != 0 ? @"vision" : @"ios";
        DNYTHLSLastVideo = [videoID copy];
    }
    DNYTDownloadLog(@"hls", @"swap video=%@ source=%@", videoID, vision.length != 0 ? @"vision" : @"ios");
}

static id DNYTHLSInitFull(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                            id qoe, id key, id context, id latency, BOOL rental) {
    DNYTHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, id, id, id, id, BOOL))DNYTHLSOrigInitFull)(
        self, _cmd, data, date, offline, state, trailer, qoe, key, context, latency, rental);
}

static id DNYTHLSInitShort(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer) {
    DNYTHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL))DNYTHLSOrigInitShort)(
        self, _cmd, data, date, offline, state, trailer);
}

static id DNYTHLSInitRental(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                              BOOL rental) {
    DNYTHLSSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, BOOL))DNYTHLSOrigInitRental)(
        self, _cmd, data, date, offline, state, trailer, rental);
}

static BOOL DNYTHLSDeviceDecodesVP9(void) {
    static BOOL supported;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        supported = VTIsHardwareDecodeSupported('vp09');
        DNYTDownloadLog(@"hls", @"device vp9=%d", supported);
    });
    return supported;
}

static NSString *DNYTHLSFilterManifest(NSString *text) {
    if (![text containsString:@"vp09"] || DNYTHLSDeviceDecodesVP9()) return text;
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSUInteger dropped = 0, total = 0;
    BOOL skipNext = NO;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (skipNext) {
            skipNext = NO;
            if (![line hasPrefix:@"#"]) continue;
        }
        if ([line hasPrefix:@"#EXT-X-STREAM-INF"]) {
            total++;
            if ([line containsString:@"vp09"]) {
                dropped++;
                skipNext = YES;
                continue;
            }
        }
        [kept addObject:line];
    }
    if (dropped == 0 || dropped == total) return text;
    return [kept componentsJoinedByString:@"\n"];
}

static id DNYTHLSParseString(id self, SEL _cmd, NSString *string, NSError **error) {
    if (DNYTHLSEnabled() && [string isKindOfClass:NSString.class]) string = DNYTHLSFilterManifest(string);
    return ((id (*)(id, SEL, id, NSError **))DNYTHLSOrigParseString)(self, _cmd, string, error);
}

static BOOL DNYTHLSSameConstraint(id current, id incoming) {
    if (current == incoming) return YES;
    if (current == nil || incoming == nil) return NO;
    if ([current isEqual:incoming]) return YES;
    if ([current class] != [incoming class]) return NO;
    for (NSString *key in @[@"videoQualitySetting", @"stickyResolutionCap", @"disableTrack"]) {
        if (DNYTHLSInteger(current, key) != DNYTHLSInteger(incoming, key)) return NO;
    }
    id currentLabel = DNYTHLSGet(current, @"qualityLabel");
    id incomingLabel = DNYTHLSGet(incoming, @"qualityLabel");
    return currentLabel == incomingLabel || [currentLabel isEqual:incomingLabel];
}

static void DNYTHLSSetConstraint(id self, SEL _cmd, id constraint) {
    if (DNYTHLSSameConstraint(DNYTHLSGet(self, @"videoFormatConstraint"), constraint)) return;
    ((void (*)(id, SEL, id))DNYTHLSOrigSetConstraint)(self, _cmd, constraint);
}

static void DNYTHLSScrubStart(id self, SEL _cmd, BOOL bar) {
    DNYTHLSScrubPaused = NO;
    DNYTHLSScrubGeneration++;
    DNYTHLSInScrubStart = YES;
    ((void (*)(id, SEL, BOOL))DNYTHLSOrigScrubStart)(self, _cmd, bar);
    DNYTHLSInScrubStart = NO;
}

static void DNYTHLSScrubEnd(id self, SEL _cmd, BOOL bar, BOOL cancelled, int source) {
    ((void (*)(id, SEL, BOOL, BOOL, int))DNYTHLSOrigScrubEnd)(self, _cmd, bar, cancelled, source);
    if (!DNYTHLSScrubPaused) return;
    const NSUInteger generation = DNYTHLSScrubGeneration;
    __weak id weakOverlay = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id overlay = weakOverlay;
        if (overlay == nil || !DNYTHLSScrubPaused || generation != DNYTHLSScrubGeneration) return;
        DNYTHLSScrubPaused = NO;
        SEL play = NSSelectorFromString(@"didPressPlay:");
        if ([overlay respondsToSelector:play]) ((void (*)(id, SEL, id))objc_msgSend)(overlay, play, nil);
    });
}

static void DNYTHLSPlay(id self, SEL _cmd) {
    DNYTHLSScrubPaused = NO;
    ((void (*)(id, SEL))DNYTHLSOrigPlay)(self, _cmd);
}

static void DNYTHLSPause(id self, SEL _cmd, int reason) {
    if (DNYTHLSInScrubStart) DNYTHLSScrubPaused = YES;
    ((void (*)(id, SEL, int))DNYTHLSOrigPause)(self, _cmd, reason);
}

void DNYTInstallHLSPlaybackHooks(void) {
    if (!DNYTHLSEnabled()) return;
    DNYTDownloadLog(@"hls", @"enabled");
    DNYTHLSCache = [NSMutableDictionary dictionary];
    DNYTHLSPending = [NSMutableDictionary dictionary];
    DNYTHLSOriginals = [NSMutableDictionary dictionary];
    DNYTHLSSources = [NSMutableDictionary dictionary];
    DNYTHLSFallbacks = [NSMutableSet set];
    NSString *response = @"YTPlayerResponse";
    DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:QOEController:cacheKey:cacheContext:latencyLogger:offlineRentalActivated:",
        (IMP)DNYTHLSInitFull, &DNYTHLSOrigInitFull);
    DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:",
        (IMP)DNYTHLSInitShort, &DNYTHLSOrigInitShort);
    DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:offlineRentalActivated:",
        (IMP)DNYTHLSInitRental, &DNYTHLSOrigInitRental);
    DNYTInstallInstanceHook(@"MLHLSMasterPlaylistParser", @"parseFromString:error:",
        (IMP)DNYTHLSParseString, &DNYTHLSOrigParseString);
    DNYTInstallInstanceHook(@"MLAVPlayer", @"setVideoFormatConstraint:",
        (IMP)DNYTHLSSetConstraint, &DNYTHLSOrigSetConstraint);
    DNYTInstallInstanceHook(@"MLAVPlayer", @"play", (IMP)DNYTHLSPlay, &DNYTHLSOrigPlay);
    DNYTInstallInstanceHook(@"MLAVPlayer", @"pauseWithStoppageReason:",
        (IMP)DNYTHLSPause, &DNYTHLSOrigPause);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didStartPlayerBarScrubbingWithGestureOriginatingInPlayerBar:",
        (IMP)DNYTHLSScrubStart, &DNYTHLSOrigScrubStart);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didEndPlayerBarScrubbingWithGestureOriginatingInPlayerBar:withSeekCancelled:seekSource:",
        (IMP)DNYTHLSScrubEnd, &DNYTHLSOrigScrubEnd);
}
