#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Localization.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

// TV Streams: play videos from the TV client's stream. The player response gets the TV
// client's streaming data, and the player's stream requests are sent as the TV client.

static IMP DNYTTVOrigInitFull;
static IMP DNYTTVOrigInitShort;
static IMP DNYTTVOrigInitRental;

// Per stream (its URL's id= value): the visitor ID and user agent its TV response was fetched with.
static NSMutableDictionary<NSString *, NSDictionary *> *DNYTTVIdentities;
static NSDictionary *DNYTTVLastIdentity;

static NSString *DNYTTVStreamKey(NSURL *URL) {
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:URL resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqualToString:@"id"]) return item.value;
    }
    return nil;
}

BOOL DNYTTVPlaybackEnabled(void) {
    // Playback Fix > TV Streams; one Playback Fix mode at a time, so never alongside HLS.
    return DNYTPlaybackFixMode() == 3;
}

static id DNYTTVGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL DNYTTVSet(id object, NSString *name, id value) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(object, selector, value);
    return YES;
}

// How long opening a video may wait for the TV data before playing the normal stream instead.
static const double DNYTTVWaitLimit = 0.8;
// A fetch that YouTube's bot check sends through its retries takes longer: give it this much in all.
static const double DNYTTVRetryWaitLimit = 3.0;
static const double DNYTTVRescueWaitLimit = 5.0;

@interface DNYTTVEntry : NSObject
@property(nonatomic, strong) dispatch_group_t group;
@property(nonatomic, strong) id response;
@property(nonatomic, copy) NSString *visitor;
@property(nonatomic, copy) NSString *failure;
@property(nonatomic) CFAbsoluteTime started;
@property(nonatomic) double fetchMs;
@end
@implementation DNYTTVEntry
@end

static NSMutableDictionary<NSString *, DNYTTVEntry *> *DNYTTVEntries;

// The last video switched to the TV stream, and when: for the player error log.
static NSString *DNYTTVLastVideo;
static CFAbsoluteTime DNYTTVLastSwap;

NSString *DNYTTVLastSwappedVideo(double *secondsAgo) {
    if (DNYTTVLastVideo == nil) return nil;
    if (secondsAgo != NULL) *secondsAgo = CFAbsoluteTimeGetCurrent() - DNYTTVLastSwap;
    return DNYTTVLastVideo;
}

void DNYTTVPrefetch(NSString *videoID) {
    if (!DNYTTVPlaybackEnabled() || videoID.length == 0 || DNYTTVEntries == nil) return;
    DNYTTVEntry *entry = [DNYTTVEntry new];
    @synchronized (DNYTTVEntries) {
        DNYTTVEntry *existing = DNYTTVEntries[videoID];
        // Stream URLs last hours, but keep it fresh: refetch after 10 minutes or a failure.
        if (existing != nil && existing.failure == nil && CFAbsoluteTimeGetCurrent() - existing.started < 600.0) return;
        if (DNYTTVEntries.count > 30) [DNYTTVEntries removeAllObjects];
        entry.group = dispatch_group_create();
        entry.started = CFAbsoluteTimeGetCurrent();
        DNYTTVEntries[videoID] = entry;
    }
    dispatch_group_enter(entry.group);
    DNYTTVFetchPlayerResponse(videoID, ^(id response, NSString *visitor, NSError *error) {
        entry.response = response;
        entry.visitor = visitor;
        entry.failure = response == nil ? (error.localizedDescription ?: @"no response") : nil;
        entry.fetchMs = (CFAbsoluteTimeGetCurrent() - entry.started) * 1000.0;
        dispatch_group_leave(entry.group);
    });
}

static void DNYTTVSwap(id data) {
    if (!DNYTTVPlaybackEnabled() || data == nil) return;
    NSString *videoID = DNYTTVGet(DNYTTVGet(data, @"videoDetails"), @"videoId");
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) return;
    id streaming = DNYTTVGet(data, @"streamingData");
    NSString *server = DNYTTVGet(streaming, @"serverAbrStreamingURL");
    if ([server isKindOfClass:NSString.class] && [server containsString:@"c=TVHTML5"]) return;
    id playability = DNYTTVGet(data, @"playabilityStatus");
    SEL statusGetter = NSSelectorFromString(@"status");
    const int status = [playability respondsToSelector:statusGetter]
        ? ((int (*)(id, SEL))objc_msgSend)(playability, statusGetter) : -1;
    // YouTube refused this one (no stream, or not playable): worth waiting longer, since the
    // alternative is an error screen.
    // Playability status 0 is OK in this YouTube version (a normal playable video logs 0).
    const BOOL refused = ![server isKindOfClass:NSString.class] || server.length == 0 || status != 0;
    const CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    // Usually already fetched: it starts alongside YouTube's own player request.
    DNYTTVPrefetch(videoID);
    DNYTTVEntry *entry = nil;
    @synchronized (DNYTTVEntries) { entry = DNYTTVEntries[videoID]; }
    long timedOut = entry == nil ? 1
        : dispatch_group_wait(entry.group, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)((refused ? DNYTTVRescueWaitLimit : DNYTTVWaitLimit) * NSEC_PER_SEC)));
    if (timedOut != 0 && entry != nil && DNYTTVFetchRetrying(videoID) && !refused) {
        // Still working through the bot check's retries: without the TV stream the normal one
        // can stop part way through, so wait a little longer for it.
        const double left = DNYTTVRetryWaitLimit - (CFAbsoluteTimeGetCurrent() - start);
        if (left > 0.0) timedOut = dispatch_group_wait(entry.group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(left * NSEC_PER_SEC)));
        DNYTDownloadLog(@"tvplay", @"video=%@ waited longer for the retries: %@", videoID, timedOut ? @"still not ready" : @"ready");
    }
    // It may have finished right as the wait ran out.
    if (timedOut != 0 && entry != nil) timedOut = dispatch_group_wait(entry.group, DISPATCH_TIME_NOW);
    const double ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0;
    id tv = entry.response;
    NSString *visitor = entry.visitor;
    if (timedOut != 0 || tv == nil) {
        // Not ready in time: play the normal stream rather than freeze the app.
        DNYTDownloadLog(@"tvplay", @"video=%@ not ready after %.0fms, normal stream error=%@", videoID, ms,
                          timedOut ? @"still fetching" : entry.failure ?: @"none");
        return;
    }
    @synchronized (DNYTTVEntries) { [DNYTTVEntries removeObjectForKey:videoID]; }
    id tvStreaming = DNYTTVGet(tv, @"streamingData");
    id tvRequestConfig = DNYTTVGet(DNYTTVGet(DNYTTVGet(tv, @"playerConfig"), @"mediaCommonConfig"),
                                     @"mediaUstreamerRequestConfig");
    SEL hasConfig = NSSelectorFromString(@"hasPlayerConfig");
    if (refused && [data respondsToSelector:hasConfig] && !((BOOL (*)(id, SEL))objc_msgSend)(data, hasConfig)) {
        // A refused response can come without a player config at all: take the TV's.
        DNYTTVSet(data, @"setPlayerConfig:", DNYTTVGet(tv, @"playerConfig"));
    }
    id mediaCommon = DNYTTVGet(DNYTTVGet(data, @"playerConfig"), @"mediaCommonConfig");
    if (tvStreaming == nil || tvRequestConfig == nil || mediaCommon == nil) {
        DNYTDownloadLog(@"tvplay", @"video=%@ missing parts streaming=%d config=%d common=%d", videoID,
                          tvStreaming != nil, tvRequestConfig != nil, mediaCommon != nil);
        return;
    }
    const BOOL setStreaming = DNYTTVSet(data, @"setStreamingData:", tvStreaming);
    // A refused video also needs the TV's "playable" status, or the player still shows the error.
    if (refused) DNYTTVSet(data, @"setPlayabilityStatus:", DNYTTVGet(tv, @"playabilityStatus"));
    const BOOL setConfig = DNYTTVSet(mediaCommon, @"setMediaUstreamerRequestConfig:", tvRequestConfig);
    id swapped = DNYTTVGet(data, @"streamingData");
    SEL setOnesie = NSSelectorFromString(@"setHasOnesieStreamingURL:");
    if ([swapped respondsToSelector:setOnesie]) ((void (*)(id, SEL, BOOL))objc_msgSend)(swapped, setOnesie, NO);
    NSDictionary *identity = @{@"visitor": visitor ?: @"", @"agent": DNYTTVUserAgentForResponse(tv)};
    NSString *streamKey = DNYTTVStreamKey([NSURL URLWithString:DNYTTVGet(swapped, @"serverAbrStreamingURL")]);
    @synchronized (DNYTTVIdentities) {
        if (DNYTTVIdentities.count > 50) [DNYTTVIdentities removeAllObjects];
        if (streamKey.length != 0) DNYTTVIdentities[streamKey] = identity;
        DNYTTVLastIdentity = identity;
    }
    if (!setStreaming || !setConfig) {
        DNYTDownloadLog(@"tvplay", @"video=%@ swap incomplete streaming=%d config=%d", videoID, setStreaming, setConfig);
    }
    DNYTTVLastVideo = [videoID copy];
    DNYTTVLastSwap = CFAbsoluteTimeGetCurrent();
    // A number, not an object: read it as one.
    SEL expiresGetter = NSSelectorFromString(@"expiresInSeconds");
    NSString *expires = [tvStreaming respondsToSelector:expiresGetter]
        ? [NSString stringWithFormat:@"%lld", ((long long (*)(id, SEL))objc_msgSend)(tvStreaming, expiresGetter)] : nil;
    NSArray *formats = DNYTTVGet(tvStreaming, @"adaptiveFormatsArray");
    DNYTDownloadLog(@"tvplay", @"video=%@ playing TV stream%@ fetch=%.0fms wait=%.0fms formats=%lu expires=%@s",
                      videoID, refused ? @" (YouTube refused it)" : @"", entry.fetchMs, ms,
                      (unsigned long)([formats respondsToSelector:@selector(count)] ? formats.count : 0),
                      expires ?: @"?");
    // Which audio tracks the TV response has, the one YouTube made default marked with *.
    NSMutableOrderedSet<NSString *> *tracks = [NSMutableOrderedSet orderedSet];
    @try {
        for (id format in DNYTTVGet(tvStreaming, @"adaptiveFormatsArray") ?: @[]) {
            id track = [format respondsToSelector:NSSelectorFromString(@"hasAudioTrack")] &&
                ((BOOL (*)(id, SEL))objc_msgSend)(format, NSSelectorFromString(@"hasAudioTrack"))
                ? [format valueForKey:@"audioTrack"] : nil;
            if (track == nil) continue;
            NSString *name = [track valueForKey:@"displayName"];
            BOOL isDefault = [[track valueForKey:@"audioIsDefault"] boolValue];
            [tracks addObject:[NSString stringWithFormat:@"%@%@", name ?: @"?", isDefault ? @"*" : @""]];
        }
    } @catch (__unused NSException *exception) {
    }
    if (tracks.count > 1) {
        DNYTDownloadLog(@"tvplay", @"video=%@ hl=%@ audio=%@", videoID, DNYTYouTubeRequestLanguage(),
                          [tracks.array componentsJoinedByString:@", "]);
    }
}

static id DNYTTVInitFull(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                           id qoe, id key, id context, id latency, BOOL rental) {
    DNYTTVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, id, id, id, id, BOOL))DNYTTVOrigInitFull)(
        self, _cmd, data, date, offline, state, trailer, qoe, key, context, latency, rental);
}

static id DNYTTVInitShort(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer) {
    DNYTTVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL))DNYTTVOrigInitShort)(
        self, _cmd, data, date, offline, state, trailer);
}

static id DNYTTVInitRental(id self, SEL _cmd, id data, id date, id offline, id state, BOOL trailer,
                             BOOL rental) {
    DNYTTVSwap(data);
    return ((id (*)(id, SEL, id, id, id, id, BOOL, BOOL))DNYTTVOrigInitRental)(
        self, _cmd, data, date, offline, state, trailer, rental);
}

#pragma mark - Stream requests

static BOOL DNYTTVReadVarint(const uint8_t *bytes, NSUInteger length, NSUInteger *offset, uint64_t *value) {
    uint64_t result = 0;
    for (int shift = 0; shift < 64 && *offset < length; shift += 7) {
        const uint8_t byte = bytes[(*offset)++];
        result |= (uint64_t)(byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) {
            *value = result;
            return YES;
        }
    }
    return NO;
}

static void DNYTTVWriteVarint(NSMutableData *data, uint64_t value) {
    while (value >= 0x80) {
        const uint8_t byte = (uint8_t)(value | 0x80);
        [data appendBytes:&byte length:1];
        value >>= 7;
    }
    const uint8_t last = (uint8_t)value;
    [data appendBytes:&last length:1];
}

static void DNYTTVWriteBytes(NSMutableData *data, uint64_t field, NSData *value) {
    DNYTTVWriteVarint(data, (field << 3) | 2);
    DNYTTVWriteVarint(data, value.length);
    [data appendData:value];
}

// Calls block for each field with its raw bytes (key included). Returns NO if the data isn't a message.
static BOOL DNYTTVEachField(NSData *message, void (^block)(uint64_t field, uint8_t wire, NSData *raw, NSData *payload)) {
    const uint8_t *bytes = (const uint8_t *)message.bytes;
    const NSUInteger length = message.length;
    NSUInteger offset = 0;
    while (offset < length) {
        const NSUInteger start = offset;
        uint64_t key = 0;
        if (!DNYTTVReadVarint(bytes, length, &offset, &key)) return NO;
        const uint8_t wire = key & 7;
        NSData *payload = nil;
        if (wire == 0) {
            uint64_t ignored = 0;
            if (!DNYTTVReadVarint(bytes, length, &offset, &ignored)) return NO;
        } else if (wire == 1) {
            offset += 8;
        } else if (wire == 2) {
            uint64_t size = 0;
            if (!DNYTTVReadVarint(bytes, length, &offset, &size) || size > length - offset) return NO;
            payload = [message subdataWithRange:NSMakeRange(offset, (NSUInteger)size)];
            offset += (NSUInteger)size;
        } else if (wire == 5) {
            offset += 4;
        } else {
            return NO;
        }
        if (offset > length) return NO;
        block(key >> 3, wire, [message subdataWithRange:NSMakeRange(start, offset - start)], payload);
    }
    return YES;
}

static NSData *DNYTTVRewriteContext(NSData *context, NSUInteger *dropped) {
    NSMutableData *rebuilt = [NSMutableData data];
    DNYTTVWriteBytes(rebuilt, 1, DNYTTVClientInfo());
    BOOL ok = DNYTTVEachField(context, ^(uint64_t field, __unused uint8_t wire, NSData *raw, __unused NSData *payload) {
        if (field == 1 || field == 2) {
            *dropped += 1;
            return;
        }
        [rebuilt appendData:raw];
    });
    return ok ? rebuilt : nil;
}

static NSData *DNYTTVRewriteBody(NSData *body, NSString **summary) {
    NSMutableData *rebuilt = [NSMutableData data];
    __block BOOL sawContext = NO;
    __block BOOL failed = NO;
    __block NSUInteger dropped = 0;
    BOOL ok = DNYTTVEachField(body, ^(uint64_t field, uint8_t wire, NSData *raw, NSData *payload) {
        if (field == 19 && wire == 2) {
            NSData *context = DNYTTVRewriteContext(payload, &dropped);
            if (context == nil) {
                failed = YES;
                return;
            }
            sawContext = YES;
            DNYTTVWriteBytes(rebuilt, 19, context);
            return;
        }
        [rebuilt appendData:raw];
    });
    if (summary != NULL) *summary = [NSString stringWithFormat:@"ok=%d context=%d dropped=%lu", ok, sawContext, (unsigned long)dropped];
    return ok && sawContext && !failed ? rebuilt : nil;
}

static NSDictionary *DNYTTVIdentityFor(NSURL *URL) {
    NSString *key = DNYTTVStreamKey(URL);
    @synchronized (DNYTTVIdentities) {
        return (key.length != 0 ? DNYTTVIdentities[key] : nil) ?: DNYTTVLastIdentity;
    }
}

NSURLRequest *DNYTTVRewriteStreamRequest(NSURLRequest *request, NSData *rawBody) {
    if (!DNYTTVPlaybackEnabled() || request == nil) return request;
    NSString *URLString = request.URL.absoluteString;
    if (![URLString containsString:@"c=TVHTML5"] || ![request.HTTPMethod.uppercaseString isEqualToString:@"POST"]) {
        return request;
    }
    NSData *body = rawBody.length != 0 ? rawBody : request.HTTPBody;
    NSString *summary = nil;
    NSData *rewritten = body.length != 0 ? DNYTTVRewriteBody(body, &summary) : nil;
    if (rewritten == nil) {
        static NSUInteger logged;
        if (logged++ < 5) DNYTDownloadLog(@"tvplay", @"request not rewritten body=%lu %@", (unsigned long)body.length, summary ?: @"");
        return request;
    }
    static NSMutableSet<NSString *> *seenStreams;
    NSString *streamKey = DNYTTVStreamKey(request.URL) ?: @"?";
    @synchronized (DNYTTVIdentities) {
        if (seenStreams == nil || seenStreams.count > 50) seenStreams = [NSMutableSet set];
        if (![seenStreams containsObject:streamKey]) {
            [seenStreams addObject:streamKey];
            DNYTDownloadLog(@"tvplay", @"first stream request id=%@ identity=%@ %@", streamKey,
                              DNYTTVIdentityFor(request.URL) != nil ? @"yes" : @"no", summary ?: @"");
        }
    }
    NSMutableURLRequest *updated = [request mutableCopy];
    updated.HTTPBody = rewritten;
    [updated setValue:nil forHTTPHeaderField:@"Content-Encoding"];
    [updated setValue:nil forHTTPHeaderField:@"Authorization"];
    [updated setValue:nil forHTTPHeaderField:@"X-Goog-Api-Key"];
    NSDictionary *identity = DNYTTVIdentityFor(request.URL);
    NSDictionary *headers = DNYTTVHeaders(identity[@"visitor"]);
    for (NSString *key in headers) [updated setValue:headers[key] forHTTPHeaderField:key];
    if ([identity[@"agent"] length] != 0) [updated setValue:identity[@"agent"] forHTTPHeaderField:@"User-Agent"];
    return updated;
}

void DNYTInstallTVPlaybackHooks(void) {
    if (!DNYTTVPlaybackEnabled()) return;
    DNYTTVIdentities = [NSMutableDictionary dictionary];
    NSString *response = @"YTPlayerResponse";
    BOOL full = DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:QOEController:cacheKey:cacheContext:latencyLogger:offlineRentalActivated:",
        (IMP)DNYTTVInitFull, &DNYTTVOrigInitFull);
    BOOL shortInit = DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:",
        (IMP)DNYTTVInitShort, &DNYTTVOrigInitShort);
    BOOL rental = DNYTInstallInstanceHook(response,
        @"initWithPlayerData:responseDate:offlineStateDate:mutableState:trailer:offlineRentalActivated:",
        (IMP)DNYTTVInitRental, &DNYTTVOrigInitRental);
    if (!full && !shortInit && !rental) DNYTDownloadLog(@"tvplay", @"player response hooks not found");
    DNYTTVEntries = [NSMutableDictionary dictionary];
    // Warm up off the main thread a few seconds after launch: player script, challenge solver, visitor ID.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        DNYTTVFetchPlayerResponse(@"jNQXAC9IVRw", ^(__unused id response, __unused NSString *visitor,
                                                     __unused NSError *error) {});
    });
}
