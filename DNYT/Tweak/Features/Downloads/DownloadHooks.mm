#import "../Interface/AiSList.h"
#import "DownloadCoordinator.h"
#import "DownloadLog.h"
#import "SABRDownloader.h"
#import "StreamResolver.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../Runtime/Localization.h"
#import "../../UI/OverlayButtonHost.h"
#import "../../UI/Assets.h"
#import <objc/message.h>
#import <objc/runtime.h>

UIImage *DNYTDownloadGlyphImage(void) {
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:22.0
                                                        weight:UIImageSymbolWeightMedium];
    UIImage *image = [DNYTDownloadTabImage(NO)
        imageByApplyingSymbolConfiguration:configuration];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static IMP OriginalSetPlayerResponse;
static IMP OriginalSetPoToken;
static IMP OriginalMintWithVideoID;
static IMP OriginalMakePlayerRequest;
static IMP OriginalMakePlaybackRequest;
static IMP OriginalMakePrefetchPlayerRequest;
static IMP OriginalFactoryRequest;
static IMP OriginalFactoryRequestExtended;
static IMP OriginalOnesieRequest;
static IMP OriginalOnesieRequestAsync;
static IMP OriginalOnesieRequestCompletion;
static IMP OriginalHAMBuildURLRequest;
static id DNYTLastPlayerService;
static id DNYTLastPlayerRequest;
static id DNYTLastPlaybackRequest;
static id DNYTLastPlayerFactory;
static id DNYTLastRequestProperties;
static NSMutableDictionary<NSString *, NSArray *> *DNYTPlayerRequests;
static NSMutableDictionary<NSString *, id> *DNYTPlaybackRequests;
static NSInteger DNYTPlayerHookAttempts;
static NSString *DNYTLastCapturedVideoID;
id DNYTLatestPlayerAuthorization;

NSString *DNYTLastVideoID(void) {
    return [DNYTLastCapturedVideoID copy];
}
static NSString *DNYTRequestVideoID(id request);
static void DNYTPersistPlayerRequest(id request);
static BOOL DNYTUsingRestoredRequest;
static id DNYTCopyObject(id object);

static NSURLRequest *DNYTURLRequestFromObject(id object) {
    if ([object isKindOfClass:NSURLRequest.class]) return object;
    SEL builder = NSSelectorFromString(@"buildURLRequest");
    if ([object respondsToSelector:builder]) {
        id result = ((id (*)(id, SEL))objc_msgSend)(object, builder);
        if ([result isKindOfClass:NSURLRequest.class]) return result;
    }
    return nil;
}

@interface DNYTOnesieSessionState : NSObject
@property(nonatomic, strong) id factory;
@property(nonatomic, strong) id playerRequest;
@property(nonatomic, strong, nullable) id authorization;
@property(nonatomic, strong) id dataLoader;
@property(nonatomic, strong) id context;
@property(nonatomic, strong) id cryptor;
@property(nonatomic, copy) NSString *videoID;
@property(nonatomic, assign) NSInteger observedRequestNumber;
@property(nonatomic, assign) NSInteger nextRequestNumber;
@property(nonatomic, assign) BOOL asynchronous;
@property(nonatomic, strong) NSDate *capturedAt;
@end

@implementation DNYTOnesieSessionState
@end

static NSMutableDictionary<NSString *, DNYTOnesieSessionState *> *
    DNYTOnesieSessions;
static DNYTOnesieSessionState *DNYTLastOnesieSession;

static void DNYTPruneOnesieSessions(void) {
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-900.0];
    NSMutableArray<NSString *> *expired = [NSMutableArray array];
    for (NSString *key in DNYTOnesieSessions) {
        DNYTOnesieSessionState *state = DNYTOnesieSessions[key];
        if ([state.capturedAt compare:cutoff] == NSOrderedAscending) {
            [expired addObject:key];
        }
    }
    [DNYTOnesieSessions removeObjectsForKeys:expired];
    if (DNYTOnesieSessions.count <= 16) return;
    NSArray<NSString *> *keys = [DNYTOnesieSessions keysSortedByValueUsingComparator:
        ^NSComparisonResult(DNYTOnesieSessionState *left,
                            DNYTOnesieSessionState *right) {
            return [left.capturedAt compare:right.capturedAt];
        }];
    NSUInteger removeCount = DNYTOnesieSessions.count - 16;
    [DNYTOnesieSessions removeObjectsForKeys:
        [keys subarrayWithRange:NSMakeRange(0, removeCount)]];
}

static void DNYTCaptureOnesieSession(id factory,
                                       id playerRequest,
                                       id authorization,
                                       id dataLoader,
                                       id context,
                                       id cryptor,
                                       NSInteger requestNumber,
                                       BOOL asynchronous) {
    if (factory == nil || playerRequest == nil || dataLoader == nil ||
        context == nil || cryptor == nil) {
        return;
    }
    NSString *videoID = DNYTRequestVideoID(playerRequest);
    if (videoID.length == 0) videoID = DNYTLastCapturedVideoID;
    DNYTOnesieSessionState *state = [DNYTOnesieSessionState new];
    state.factory = factory;
    state.playerRequest = DNYTCopyObject(playerRequest);
    state.authorization = DNYTCopyObject(authorization);
    if (authorization != nil) DNYTLatestPlayerAuthorization = authorization;
    state.dataLoader = dataLoader;
    state.context = context;
    state.cryptor = cryptor;
    state.videoID = videoID ?: @"";
    state.observedRequestNumber = requestNumber;
    state.nextRequestNumber = requestNumber + 1;
    state.asynchronous = asynchronous;
    state.capturedAt = NSDate.date;
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTOnesieSessions == nil) {
            DNYTOnesieSessions = [NSMutableDictionary dictionary];
        }
        DNYTLastOnesieSession = state;
        if (videoID.length != 0) DNYTOnesieSessions[videoID] = state;
        DNYTPruneOnesieSessions();
    }
}

static DNYTOnesieSessionState *DNYTOnesieSessionForVideo(
    NSString *videoID) {
    @synchronized (DNYTSABRDownloader.class) {
        DNYTPruneOnesieSessions();
        DNYTOnesieSessionState *state = DNYTOnesieSessions[videoID];
        if (state != nil) return state;
        if (DNYTLastOnesieSession.videoID.length == 0 ||
            [DNYTLastOnesieSession.videoID isEqualToString:videoID]) {
            return DNYTLastOnesieSession;
        }
        return nil;
    }
}

BOOL DNYTHasNativeOnesieSession(NSString *videoID) {
    return DNYTOnesieSessionForVideo(videoID) != nil;
}

void DNYTBuildNativeOnesieRequest(
    NSString *videoID,
    DNYTNativeRequestCompletion completion) {
    DNYTOnesieSessionState *state = DNYTOnesieSessionForVideo(videoID);
    if (state == nil) {
        completion(nil, NSNotFound, [NSError errorWithDomain:@"DNYTOnesie"
            code:1 userInfo:@{NSLocalizedDescriptionKey:
                @"No native Onesie session is available."}]);
        return;
    }
    NSInteger requestNumber = 0;
    @synchronized (DNYTSABRDownloader.class) {
        requestNumber = MAX(state.nextRequestNumber,
            state.observedRequestNumber + 1);
        state.nextRequestNumber = requestNumber + 1;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (state.asynchronous && OriginalOnesieRequestAsync != NULL) {
            void (^nativeCompletion)(id, NSError *) = ^(id result, NSError *error) {
                NSURLRequest *request = DNYTURLRequestFromObject(result);
                if (request != nil) DNYTSABRSetNativeRequest(request);
                completion(request, requestNumber, error);
            };
            ((void (*)(id, SEL, id, id, id, id, id, NSInteger, id))
                OriginalOnesieRequestAsync)(
                    state.factory,
                    NSSelectorFromString(
                        @"onesieRequestForPlayerRequest:authorization:dataLoader:"
                         "context:cryptor:requestNumber:completionHandler:"),
                    DNYTCopyObject(state.playerRequest), state.authorization,
                    state.dataLoader, state.context, state.cryptor,
                    requestNumber, nativeCompletion);
            return;
        }
        if (OriginalOnesieRequest != NULL) {
            NSError *error = nil;
            id result = ((id (*)(id, SEL, id, id, id, id, NSInteger, NSError **))
                OriginalOnesieRequest)(
                    state.factory,
                    NSSelectorFromString(
                        @"onesieRequestForPlayerRequest:dataLoader:context:"
                         "cryptor:requestNumber:error:"),
                    DNYTCopyObject(state.playerRequest), state.dataLoader,
                    state.context, state.cryptor, requestNumber, &error);
            NSURLRequest *request = DNYTURLRequestFromObject(result);
            if (request != nil) DNYTSABRSetNativeRequest(request);
            completion(request, requestNumber, error);
            return;
        }
        completion(nil, requestNumber, [NSError errorWithDomain:@"DNYTOnesie"
            code:2 userInfo:@{NSLocalizedDescriptionKey:
                @"YouTube's native Onesie factory is unavailable."}]);
    });
}

// Newer YouTube versions renamed this to MLOnesieRequestFactoryImpl.
static NSString *DNYTOnesieFactoryClass(void) {
    return NSClassFromString(@"MLOnesieRequestFactoryImpl") != Nil ? @"MLOnesieRequestFactoryImpl"
                                                                    : @"MLOnesieRequestFactory";
}

static id DNYTOnesieRequest(id receiver,
                              SEL selector,
                              id playerRequest,
                              id dataLoader,
                              id context,
                              id cryptor,
                              NSInteger requestNumber,
                              NSError **error) {
    if (DNYTPlaybackFixMode() == 2) {
        if (error != NULL) {
            *error = [NSError errorWithDomain:@"DNYTHLS" code:1
                userInfo:@{NSLocalizedDescriptionKey: @"Onesie is off for HLS streams."}];
        }
        return nil;
    }
    id result = OriginalOnesieRequest != NULL
        ? ((id (*)(id, SEL, id, id, id, id, NSInteger, NSError **))OriginalOnesieRequest)(
            receiver, selector, playerRequest, dataLoader, context, cryptor,
            requestNumber, error)
        : nil;
    NSURLRequest *builtRequest = DNYTURLRequestFromObject(result);
    if (builtRequest != nil) {
        NSURLRequest *request = builtRequest;
        DNYTSABRSetNativeRequest(request);
    }
    DNYTCaptureOnesieSession(receiver, playerRequest, nil, dataLoader,
        context, cryptor, requestNumber, NO);
    return result;
}

static void DNYTOnesieRequestAsync(id receiver,
                                     SEL selector,
                                     id playerRequest,
                                     id authorization,
                                     id dataLoader,
                                     id context,
                                     id cryptor,
                                     NSInteger requestNumber,
                                     void (^completion)(id, NSError *)) {
    if (DNYTPlaybackFixMode() == 2) {
        if (completion != nil) {
            completion(nil, [NSError errorWithDomain:@"DNYTHLS" code:1
                userInfo:@{NSLocalizedDescriptionKey: @"Onesie is off for HLS streams."}]);
        }
        return;
    }
    void (^wrapped)(id, NSError *) = ^(id result, NSError *error) {
        NSURLRequest *builtRequest = DNYTURLRequestFromObject(result);
        if (builtRequest != nil) {
            NSURLRequest *request = builtRequest;
            DNYTSABRSetNativeRequest(request);
        }
        DNYTCaptureOnesieSession(receiver, playerRequest, authorization,
            dataLoader, context, cryptor, requestNumber, YES);
        if (completion != nil) completion(result, error);
    };
    if (OriginalOnesieRequestAsync != NULL) {
        ((void (*)(id, SEL, id, id, id, id, id, NSInteger, id))OriginalOnesieRequestAsync)(
            receiver, selector, playerRequest, authorization, dataLoader, context,
            cryptor, requestNumber, wrapped);
    }
}

static void DNYTOnesieRequestCompletion(id receiver,
                                          SEL selector,
                                          id request,
                                          id error) {
    NSURLRequest *builtRequest = DNYTURLRequestFromObject(request);
    if (builtRequest != nil) {
        NSURLRequest *URLRequest = builtRequest;
        DNYTSABRSetNativeRequest(URLRequest);
    }
    if (OriginalOnesieRequestCompletion != NULL) {
        ((void (*)(id, SEL, id, id))OriginalOnesieRequestCompletion)(
            receiver, selector, request, error);
    }
}

static id DNYTHAMBuildURLRequest(id receiver, SEL selector) {
    id result = OriginalHAMBuildURLRequest != NULL
        ? ((id (*)(id, SEL))OriginalHAMBuildURLRequest)(receiver, selector)
        : nil;
    if ([result isKindOfClass:NSURLRequest.class]) {
        NSURLRequest *request = result;
        NSString *host = request.URL.host.lowercaseString;
        if ([host containsString:@"googlevideo.com"] &&
            [request.HTTPMethod.uppercaseString isEqualToString:@"POST"]) {
            NSData *rawBody = nil;
            SEL bodySelector = NSSelectorFromString(@"HTTPBody");
            if ([receiver respondsToSelector:bodySelector]) {
                rawBody = ((id (*)(id, SEL))objc_msgSend)(receiver, bodySelector);
            }
            NSMutableURLRequest *nativeRequest = [request mutableCopy];
            if ([rawBody isKindOfClass:NSData.class] && rawBody.length != 0) {
                nativeRequest.HTTPBody = rawBody;
                [nativeRequest setValue:nil forHTTPHeaderField:@"Content-Encoding"];
            }
            DNYTSABRSetNativeRequest(nativeRequest);
            if (DNYTTVPlaybackEnabled()) return DNYTTVRewriteStreamRequest(request, rawBody);
        }
    }
    return result;
}

static id DNYTGetValue(id object, NSArray<NSString *> *keys) {
    if (object == nil) return nil;
    for (NSString *key in keys) {
        SEL selector = NSSelectorFromString(key);
        if ([object respondsToSelector:selector]) {
            id value = ((id (*)(id, SEL))objc_msgSend)(object, selector);
            if (value != nil) return value;
        }
        @try {
            id value = [object valueForKey:key];
            if (value != nil) return value;
        } @catch (__unused NSException *exception) {
        }
    }
    return nil;
}

static BOOL DNYTSetValue(id object, NSString *key, id value) {
    if (object == nil || key.length == 0) return NO;
    NSString *first = [[key substringToIndex:1] uppercaseString];
    NSString *setterName = [NSString stringWithFormat:@"set%@%@:", first,
        [key substringFromIndex:1]];
    SEL setter = NSSelectorFromString(setterName);
    if ([object respondsToSelector:setter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(object, setter, value);
        return YES;
    }
    @try {
        [object setValue:value forKey:key];
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static id DNYTCopyObject(id object) {
    if ([object respondsToSelector:@selector(copyWithZone:)]) {
        return [object copy];
    }
    return object;
}

static NSString *DNYTRequestVideoID(id request) {
    id value = DNYTGetValue(request, @[@"videoId", @"videoID", @"videoIdString"]);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static void DNYTCaptureService(id receiver, id request) {
    NSString *videoID = DNYTRequestVideoID(request);
    if (videoID.length != 0) DNYTLastCapturedVideoID = videoID;
    DNYTSABRSetCurrentVideoID(videoID);
    id requestCopy = DNYTCopyObject(request);
    @synchronized (DNYTSABRDownloader.class) {
        DNYTLastPlayerService = receiver;
        DNYTLastPlayerRequest = requestCopy;
        DNYTUsingRestoredRequest = NO;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            DNYTPersistPlayerRequest(requestCopy ?: request);
        });
        if (DNYTPlayerRequests == nil) DNYTPlayerRequests = [NSMutableDictionary dictionary];
        if (videoID.length != 0) {
            DNYTPlayerRequests[videoID] = @[receiver, requestCopy ?: request];
        }
    }
}

static NSMutableDictionary<NSString *, id> *DNYTPlayerResponses;
static NSMutableArray<NSString *> *DNYTPlayerResponseOrder;

static NSString *DNYTResponseVideoID(id response) {
    if (response == nil) return nil;
    id details = DNYTGetValue(response, @[@"videoDetails"]);
    id value = DNYTGetValue(details != nil ? details : response,
                              @[@"videoId", @"videoID", @"videoIdString"]);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

__attribute__((unused))
static void DNYTReportStreamingData(id response) {
    static NSUInteger logged = 0;
    if (response == nil || logged >= 2) return;
    SEL selector = NSSelectorFromString(@"streamingData");
    if (![response respondsToSelector:selector]) {
        DNYTDownloadLog(@"spoof", @"player response has no streamingData (%@)",
                          NSStringFromClass([response class]));
        logged++;
        return;
    }
    id streaming = ((id (*)(id, SEL))objc_msgSend)(response, selector);
    if (streaming == nil) {
        DNYTDownloadLog(@"spoof", @"player response streamingData nil");
        logged++;
        return;
    }
    logged++;
    NSString *text = [[streaming description]
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    while ([text containsString:@"  "]) {
        text = [text stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    }
    const NSUInteger limit = 1500;
    for (NSUInteger offset = 0; offset < text.length && offset < limit * 3;
         offset += limit) {
        const NSUInteger length = MIN(limit, text.length - offset);
        DNYTDownloadLog(@"spoof", @"streaming[%lu] %@",
                          (unsigned long)(offset / limit),
                          [text substringWithRange:NSMakeRange(offset, length)]);
    }
}

static void DNYTCachePlayerResponse(id response) {
    if (response == nil) return;
    NSString *videoID =
        [DNYTStreamResolver videoIDFromPlayerResponse:response];
    if (videoID.length == 0) videoID = DNYTResponseVideoID(response);
    if (videoID.length == 0) return;
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTPlayerResponses == nil) {
            DNYTPlayerResponses = [NSMutableDictionary dictionary];
            DNYTPlayerResponseOrder = [NSMutableArray array];
        }
        if (DNYTPlayerResponses[videoID] == nil) {
            [DNYTPlayerResponseOrder addObject:videoID];
        }
        DNYTPlayerResponses[videoID] = response;
        while (DNYTPlayerResponseOrder.count > 8) {
            NSString *oldest = DNYTPlayerResponseOrder.firstObject;
            [DNYTPlayerResponseOrder removeObjectAtIndex:0];
            [DNYTPlayerResponses removeObjectForKey:oldest];
        }
    }
}

void DNYTStorePlayerResponse(NSString *videoID, id response) {
    if (videoID.length == 0 || response == nil) return;
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTPlayerResponses == nil) {
            DNYTPlayerResponses = [NSMutableDictionary dictionary];
            DNYTPlayerResponseOrder = [NSMutableArray array];
        }
        if (DNYTPlayerResponses[videoID] == nil) {
            [DNYTPlayerResponseOrder addObject:videoID];
        }
        DNYTPlayerResponses[videoID] = response;
        while (DNYTPlayerResponseOrder.count > 8) {
            NSString *oldest = DNYTPlayerResponseOrder.firstObject;
            [DNYTPlayerResponseOrder removeObjectAtIndex:0];
            [DNYTPlayerResponses removeObjectForKey:oldest];
        }
    }
}

id DNYTCachedPlayerResponse(NSString *videoID) {
    if (videoID.length == 0) return nil;
    id original = DNYTHLSOriginalResponse(videoID);
    if (original != nil) return original;
    @synchronized (DNYTSABRDownloader.class) {
        return DNYTPlayerResponses[videoID];
    }
}

static id DNYTObservedResponseBlock(id responseBlock) {
    if (responseBlock == nil) return nil;
    void (^original)(id, void *) = responseBlock;
    return [^(id playerResponse, void *cacheContext) {
        DNYTCachePlayerResponse(playerResponse);
        original(playerResponse, cacheContext);
    } copy];
}

static void DNYTMakePlayerRequest(id receiver,
                                    SEL selector,
                                    id request,
                                    id responseBlock,
                                    id errorBlock) {
    DNYTCaptureService(receiver, request);
    if (DNYTTVPlaybackEnabled()) DNYTTVPrefetch(DNYTRequestVideoID(request));
    if (OriginalMakePlayerRequest != NULL) {
        ((void (*)(id, SEL, id, id, id))OriginalMakePlayerRequest)(
            receiver, selector, request,
            DNYTObservedResponseBlock(responseBlock), errorBlock
        );
    }
}

static id DNYTMakePlaybackRequest(id receiver,
                                    SEL selector,
                                    id request,
                                    id responseBlock,
                                    id errorBlock) {
    DNYTCaptureService(receiver, request);
    if (DNYTTVPlaybackEnabled()) DNYTTVPrefetch(DNYTRequestVideoID(request));
    @synchronized (DNYTSABRDownloader.class) {
        DNYTLastPlaybackRequest = DNYTCopyObject(request);
        NSString *videoID = DNYTRequestVideoID(request);
        if (DNYTPlaybackRequests == nil) {
            DNYTPlaybackRequests = [NSMutableDictionary dictionary];
        }
        if (videoID.length != 0) {
            DNYTPlaybackRequests[videoID] = DNYTCopyObject(request);
        }
    }
    return OriginalMakePlaybackRequest != NULL
        ? ((id (*)(id, SEL, id, id, id))OriginalMakePlaybackRequest)(
            receiver, selector, request,
            DNYTObservedResponseBlock(responseBlock), errorBlock)
        : nil;
}

static void DNYTMakePrefetchPlayerRequest(id receiver,
                                            SEL selector,
                                            id request,
                                            id responseBlock,
                                            id errorBlock) {
    DNYTCaptureService(receiver, request);
    if (OriginalMakePrefetchPlayerRequest != NULL) {
        ((void (*)(id, SEL, id, id, id))OriginalMakePrefetchPlayerRequest)(
            receiver, selector, request, responseBlock, errorBlock
        );
    }
}

static void DNYTCaptureFactory(id receiver, id request, id properties, id result) {
    NSString *videoID = DNYTRequestVideoID(request);
    if (videoID.length != 0) DNYTLastCapturedVideoID = videoID;
    DNYTSABRSetCurrentVideoID(videoID);
    @synchronized (DNYTSABRDownloader.class) {
        DNYTLastPlayerFactory = receiver;
        DNYTLastPlayerRequest = DNYTCopyObject(request);
        DNYTUsingRestoredRequest = NO;
        id persistCopy = DNYTLastPlayerRequest;
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
            DNYTPersistPlayerRequest(persistCopy);
        });
        DNYTLastRequestProperties = properties;
        if (videoID.length != 0 && DNYTLastPlayerService != nil) {
            if (DNYTPlayerRequests == nil) {
                DNYTPlayerRequests = [NSMutableDictionary dictionary];
            }
            DNYTPlayerRequests[videoID] = @[
                DNYTLastPlayerService, DNYTCopyObject(request)
            ];
            if (DNYTLastPlaybackRequest != nil) {
                if (DNYTPlaybackRequests == nil) {
                    DNYTPlaybackRequests = [NSMutableDictionary dictionary];
                }
                DNYTPlaybackRequests[videoID] =
                    DNYTCopyObject(DNYTLastPlaybackRequest);
            }
        }
    }
    static BOOL dumped = YES;
    if (!dumped) {
        dumped = YES;
        for (NSArray *pair in @[@[@"request", request ?: [NSNull null]],
                                @[@"result", result ?: [NSNull null]]]) {
            id value = pair[1];
            if (value == [NSNull null]) continue;
            NSString *text = [[value description]
                stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            while ([text containsString:@"  "]) {
                text = [text stringByReplacingOccurrencesOfString:@"  "
                                                       withString:@" "];
            }
            const NSUInteger limit = 1800;
            for (NSUInteger offset = 0; offset < text.length && offset < limit * 3;
                 offset += limit) {
                const NSUInteger length = MIN(limit, text.length - offset);
                DNYTDownloadLog(@"spoof", @"%@[%lu] %@", pair[0],
                                  (unsigned long)(offset / limit),
                                  [text substringWithRange:NSMakeRange(offset, length)]);
            }
        }
    }
}

static id DNYTFactoryRequest(id receiver, SEL selector, id request, id properties) {
    DNYTSABRSetCurrentVideoID(DNYTRequestVideoID(request));
    id result = OriginalFactoryRequest != NULL
        ? ((id (*)(id, SEL, id, id))OriginalFactoryRequest)(receiver, selector, request, properties)
        : nil;
    DNYTCaptureFactory(receiver, request, properties, result);
    return result;
}

static id DNYTFactoryRequestExtended(id receiver,
                                       SEL selector,
                                       id request,
                                       id properties,
                                       BOOL relaxation,
                                       id cacheToken,
                                       BOOL skipCache) {
    DNYTSABRSetCurrentVideoID(DNYTRequestVideoID(request));
    id result = OriginalFactoryRequestExtended != NULL
        ? ((id (*)(id, SEL, id, id, BOOL, id, BOOL))OriginalFactoryRequestExtended)(
            receiver, selector, request, properties, relaxation, cacheToken, skipCache)
        : nil;
    DNYTCaptureFactory(receiver, request, properties, result);
    return result;
}

static id DNYTLastInnerTubeContext;
static IMP OriginalContextShort;
static IMP OriginalContextMedium;
static IMP OriginalContextLong;

static void DNYTCaptureContext(id context) {
    if (context == nil) return;
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTLastInnerTubeContext == nil) {
        }
        DNYTLastInnerTubeContext = context;
    }
}

static id DNYTContextShort(id receiver, SEL selector, id pageID,
                             BOOL incognito, int criticality, id tracking,
                             BOOL sendIdentifier, long long serviceType) {
    id result = OriginalContextShort == NULL ? nil :
        ((id (*)(id, SEL, id, BOOL, int, id, BOOL, long long))OriginalContextShort)(
            receiver, selector, pageID, incognito, criticality, tracking,
            sendIdentifier, serviceType);
    DNYTCaptureContext(result);
    return result;
}

static id DNYTContextMedium(id receiver, SEL selector, id pageID,
                              BOOL incognito, int criticality, id tracking,
                              BOOL sendIdentifier, id nonce, id jars,
                              id attestation, long long serviceType) {
    id result = OriginalContextMedium == NULL ? nil :
        ((id (*)(id, SEL, id, BOOL, int, id, BOOL, id, id, id, long long))
            OriginalContextMedium)(receiver, selector, pageID, incognito,
                criticality, tracking, sendIdentifier, nonce, jars,
                attestation, serviceType);
    DNYTCaptureContext(result);
    return result;
}

static id DNYTContextLong(id receiver, SEL selector, id pageID,
                            BOOL incognito, int criticality, id tracking,
                            BOOL sendIdentifier, id nonce, id jars,
                            id attestation, id reauth, long long serviceType,
                            BOOL isPrefetch) {
    id result = OriginalContextLong == NULL ? nil :
        ((id (*)(id, SEL, id, BOOL, int, id, BOOL, id, id, id, id, long long, BOOL))
            OriginalContextLong)(receiver, selector, pageID, incognito,
                criticality, tracking, sendIdentifier, nonce, jars, attestation,
                reauth, serviceType, isPrefetch);
    DNYTCaptureContext(result);
    return result;
}

static IMP OriginalPlayerServiceInit;

static id DNYTPlayerServiceInit(id receiver, SEL selector) {
    id result = OriginalPlayerServiceInit == NULL ? receiver :
        ((id (*)(id, SEL))OriginalPlayerServiceInit)(receiver, selector);
    if (result != nil) {
        @synchronized (DNYTSABRDownloader.class) {
            if (DNYTLastPlayerService == nil) {
                DNYTLastPlayerService = result;
            }
        }
    }
    return result;
}

static void DNYTInstallPlayerServiceHook(void) {
    DNYTInstallInstanceHook(@"YTPlayerService", @"init",
                              (IMP)DNYTPlayerServiceInit,
                              &OriginalPlayerServiceInit);
    DNYTInstallInstanceHook(@"YTAccountScopedInnerTubeContextFactory",
        @"contextWithPageID:isIncognitoActive:criticality:clickTrackingInfo:sendDeviceIdentifier:serviceType:",
        (IMP)DNYTContextShort, &OriginalContextShort);
    DNYTInstallInstanceHook(@"YTAccountScopedInnerTubeContextFactory",
        @"contextWithPageID:isIncognitoActive:criticality:clickTrackingInfo:sendDeviceIdentifier:clientScreenNonce:consistencyTokenJars:attestationResponseData:serviceType:",
        (IMP)DNYTContextMedium, &OriginalContextMedium);
    DNYTInstallInstanceHook(@"YTAccountScopedInnerTubeContextFactory",
        @"contextWithPageID:isIncognitoActive:criticality:clickTrackingInfo:sendDeviceIdentifier:clientScreenNonce:consistencyTokenJars:attestationResponseData:reauthProofToken:serviceType:isPrefetch:",
        (IMP)DNYTContextLong, &OriginalContextLong);
    BOOL serviceInstalled = DNYTInstallInstanceHook(
        @"YTPlayerService",
        @"makePlayerRequest:responseBlock:errorBlock:",
        (IMP)DNYTMakePlayerRequest,
        &OriginalMakePlayerRequest
    );
    BOOL playbackInstalled = DNYTInstallInstanceHook(
        @"YTPlayerService",
        @"makePlaybackRequest:responseBlock:errorBlock:",
        (IMP)DNYTMakePlaybackRequest,
        &OriginalMakePlaybackRequest
    );
    BOOL prefetchInstalled = DNYTInstallInstanceHook(
        @"YTPlayerService",
        @"makePrefetchPlayerRequest:responseBlock:errorBlock:",
        (IMP)DNYTMakePrefetchPlayerRequest,
        &OriginalMakePrefetchPlayerRequest
    );
    BOOL factoryInstalled = DNYTInstallInstanceHook(
        @"YTPlayerRequestFactoryImpl",
        @"requestForPlayerWithPlayerRequest:URLRequestProperties:",
        (IMP)DNYTFactoryRequest,
        &OriginalFactoryRequest
    );
    BOOL extendedInstalled = DNYTInstallInstanceHook(
        @"YTPlayerRequestFactoryImpl",
        @"requestForPlayerWithPlayerRequest:URLRequestProperties:enablePlayerResponseCacheKeyRelaxation:playerResponseCacheToken:skipInnertubeCacheLookup:",
        (IMP)DNYTFactoryRequestExtended,
        &OriginalFactoryRequestExtended
    );
    BOOL onesieInstalled = DNYTInstallInstanceHook(
        DNYTOnesieFactoryClass(),
        @"onesieRequestForPlayerRequest:dataLoader:context:cryptor:requestNumber:error:",
        (IMP)DNYTOnesieRequest,
        &OriginalOnesieRequest
    );
    BOOL onesieAsyncInstalled = DNYTInstallInstanceHook(
        DNYTOnesieFactoryClass(),
        @"onesieRequestForPlayerRequest:authorization:dataLoader:context:cryptor:requestNumber:completionHandler:",
        (IMP)DNYTOnesieRequestAsync,
        &OriginalOnesieRequestAsync
    );
    BOOL onesieCompletionInstalled = DNYTInstallInstanceHook(
        @"MLOnesieUMPFetcherTask",
        @"onRequestFactoryCompletionWithRequest:error:",
        (IMP)DNYTOnesieRequestCompletion,
        &OriginalOnesieRequestCompletion
    );
    BOOL HAMRequestInstalled = DNYTInstallInstanceHook(
        @"HAMDataLoadRequest",
        @"buildURLRequest",
        (IMP)DNYTHAMBuildURLRequest,
        &OriginalHAMBuildURLRequest
    );
    if (serviceInstalled && playbackInstalled && prefetchInstalled &&
        factoryInstalled && extendedInstalled && onesieInstalled &&
        onesieAsyncInstalled && onesieCompletionInstalled && HAMRequestInstalled) {
        DNYTDownloadLog(@"reload", @"player path hooked");
        return;
    }
    DNYTPlayerHookAttempts += 1;
    if (DNYTPlayerHookAttempts >= 30) {
        DNYTDownloadLog(@"reload", @"player path unavailable service=%d playback=%d prefetch=%d factory=%d extended=%d onesie=%d async=%d completion=%d ham=%d",
            serviceInstalled, playbackInstalled, prefetchInstalled,
            factoryInstalled, extendedInstalled, onesieInstalled,
            onesieAsyncInstalled, onesieCompletionInstalled, HAMRequestInstalled);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
        dispatch_get_main_queue(), ^{ DNYTInstallPlayerServiceHook(); });
}

void DNYTPreparePlayerWithRoute(NSString *videoID,
                                  BOOL forcePlayerRoute,
                                  DNYTPlayerReloadCompletion completion) {
    id service = nil;
    id request = nil;
    id playbackRequest = nil;
    @synchronized (DNYTSABRDownloader.class) {
        NSArray *pair = DNYTPlayerRequests[videoID];
        service = pair.count > 0 ? pair[0] : nil;
        request = pair.count > 1 ? pair[1] : nil;
        playbackRequest = DNYTPlaybackRequests[videoID];
        if (service == nil &&
            [DNYTRequestVideoID(DNYTLastPlayerRequest) isEqualToString:videoID]) {
            service = DNYTLastPlayerService;
            request = DNYTLastPlayerRequest;
            playbackRequest = DNYTLastPlaybackRequest;
        }
    }
    if (service == nil || request == nil) {
        NSError *error = [NSError errorWithDomain:@"DNYTPlayerPrepare" code:1
            userInfo:@{NSLocalizedDescriptionKey:
                @"YouTube has not created a player request for this video."}];
        completion(nil, error);
        return;
    }
    if (forcePlayerRoute) playbackRequest = nil;
    DNYTSABRSetCurrentVideoID(videoID);
    DNYTDownloadLog(@"prepare", @"native request video=%@ route=%@", videoID,
        playbackRequest != nil && OriginalMakePlaybackRequest != NULL
            ? @"playback" : @"player");
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^response)(id, id) = ^(id playerResponse, __unused id cacheContext) {
            completion(DNYTHLSOriginalResponse(videoID) ?: playerResponse, nil);
        };
        void (^failure)(NSError *) = ^(NSError *error) {
            completion(nil, error);
        };
        if (playbackRequest != nil && OriginalMakePlaybackRequest != NULL) {
            ((id (*)(id, SEL, id, id, id))OriginalMakePlaybackRequest)(
                service,
                NSSelectorFromString(@"makePlaybackRequest:responseBlock:errorBlock:"),
                DNYTCopyObject(playbackRequest), response, failure);
        } else if (OriginalMakePlayerRequest != NULL) {
            ((void (*)(id, SEL, id, id, id))OriginalMakePlayerRequest)(
                service,
                NSSelectorFromString(@"makePlayerRequest:responseBlock:errorBlock:"),
                DNYTCopyObject(request), response, failure);
        } else {
            NSError *error = [NSError errorWithDomain:@"DNYTPlayerPrepare" code:2
                userInfo:@{NSLocalizedDescriptionKey:
                    @"YouTube's player service is unavailable."}];
            completion(nil, error);
        }
    });
}

void DNYTPreparePlayer(NSString *videoID,
                         DNYTPlayerReloadCompletion completion) {
    DNYTPreparePlayerWithRoute(videoID, NO, completion);
}

static NSURL *DNYTRequestSeedURL(void) {
    return [DNYTApplicationSupportDirectory()
        URLByAppendingPathComponent:@"player-request.pb"];
}

static void DNYTPersistPlayerRequest(id request) {
    static NSTimeInterval lastWrite;
    NSTimeInterval now = NSDate.date.timeIntervalSinceReferenceDate;
    if (now - lastWrite < 60.0) return;
    if (![request respondsToSelector:NSSelectorFromString(@"data")]) {
        return;
    }
    NSData *encoded = ((id (*)(id, SEL))objc_msgSend)(
        request, NSSelectorFromString(@"data"));
    if (![encoded isKindOfClass:NSData.class] || encoded.length == 0) return;
    lastWrite = now;
    [encoded writeToURL:DNYTRequestSeedURL() atomically:YES];
}

NSString *DNYTPlayerOnBehalfOfUser(void) {
    id request = nil;
    @synchronized (DNYTSABRDownloader.class) {
        request = DNYTLastPlayerRequest;
    }
    if (request == nil) return nil;
    @try {
        id value = [request valueForKeyPath:@"context.user.onBehalfOfUser"];
        return [value isKindOfClass:NSString.class] && [value length] != 0 ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

void DNYTDiscardRestoredRequest(void) {
    BOOL restored = NO;
    @synchronized (DNYTSABRDownloader.class) {
        restored = DNYTUsingRestoredRequest;
        if (restored) {
            DNYTLastPlayerRequest = nil;
            DNYTUsingRestoredRequest = NO;
        }
    }
    if (!restored) return;
    [NSFileManager.defaultManager removeItemAtURL:DNYTRequestSeedURL()
                                            error:NULL];
    DNYTDownloadLog(@"resolve", @"discarded stale player request seed");
}

void DNYTRestorePlayerRequest(void) {
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTLastPlayerRequest != nil) return;
    }
    NSData *encoded = [NSData dataWithContentsOfURL:DNYTRequestSeedURL()];
    if (encoded.length == 0) return;
    Class requestClass = NSClassFromString(@"YTIPlayerRequest");
    SEL parse = NSSelectorFromString(@"parseFromData:error:");
    if (requestClass == Nil || ![requestClass respondsToSelector:parse]) return;
    NSError *error = nil;
    id restored = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
        requestClass, parse, encoded, &error);
    if (restored == nil) {
        DNYTDownloadLog(@"resolve", @"request seed parse failed error=%@",
            error.localizedDescription ?: @"unknown");
        return;
    }
    @synchronized (DNYTSABRDownloader.class) {
        DNYTLastPlayerRequest = restored;
        DNYTUsingRestoredRequest = YES;
    }
    DNYTDownloadLog(@"resolve", @"restored player request bytes=%lu",
        (unsigned long)encoded.length);
}

static IMP OriginalOfflineVideoExecute;
static IMP OriginalOfflineVideoExecuteCompletion;

static __weak UIView *DNYTMenuSourceView;

static void DNYTCaptureMenuSource(id view) {
    if ([view isKindOfClass:UIView.class]) {
        DNYTMenuSourceView = view;
    }
}

static IMP OriginalShowMenuCompletion;
static IMP OriginalShowMenuSkipCompletion;
static IMP OriginalActionsForRenderersLog;

static void DNYTShowMenuCompletion(id receiver, SEL selector, id renderer,
                                     id view, id entry, id block, BOOL cancel,
                                     BOOL log, id responder, id completion) {
    DNYTCaptureMenuSource(view);
    if (OriginalShowMenuCompletion == NULL) return;
    DNYTPrepareNativeMenu(view);
    ((void (*)(id, SEL, id, id, id, id, BOOL, BOOL, id, id))
        OriginalShowMenuCompletion)(receiver, selector, renderer, view, entry,
                                    block, cancel, log, responder, completion);
    DNYTPrepareNativeMenu(nil);
}

static void DNYTShowMenuSkipCompletion(id receiver, SEL selector, id renderer,
                                         id view, id entry, id block,
                                         BOOL cancel, BOOL log, BOOL skip,
                                         id responder, id completion) {
    DNYTCaptureMenuSource(view);
    if (OriginalShowMenuSkipCompletion == NULL) return;
    DNYTPrepareNativeMenu(view);
    ((void (*)(id, SEL, id, id, id, id, BOOL, BOOL, BOOL, id, id))
        OriginalShowMenuSkipCompletion)(receiver, selector, renderer, view,
                                        entry, block, cancel, log, skip,
                                        responder, completion);
    DNYTPrepareNativeMenu(nil);
}

static NSString *DNYTMenuItemIcon(id renderer) {
    NSString *text = nil;
    @try {
        text = [renderer description];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    NSRange range = [text rangeOfString:@"icon_type: "];
    if (range.location == NSNotFound) return nil;
    NSUInteger start = NSMaxRange(range);
    NSUInteger end = start;
    while (end < text.length) {
        unichar character = [text characterAtIndex:end];
        if (!((character >= 'A' && character <= 'Z') || character == '_' || (character >= '0' && character <= '9'))) break;
        end++;
    }
    return end > start ? [text substringWithRange:NSMakeRange(start, end - start)] : nil;
}

static id DNYTFilteredMenuRenderers(id renderers) {
    if (![renderers isKindOfClass:NSArray.class] || [renderers count] == 0) return renderers;
    NSDictionary<NSString *, NSString *> *hidden = @{
        @"CAST_ICON": @"DNYT.Preference.Menu.CastHidden",
        @"QUEUE_PLAY_NEXT": @"DNYT.Preference.Menu.PlayNextHidden",
        @"QUEUE_PLAY_LAST": @"DNYT.Preference.Menu.PlayLastHidden",
        @"ADD_TO_REMOTE_QUEUE": @"DNYT.Preference.Menu.PlayLastHidden",
        @"FLAG": @"DNYT.Preference.Menu.ReportHidden",
        @"ADD_TO_WATCH_LATER": @"DNYT.Preference.Menu.WatchLaterHidden",
        @"BOOKMARK_BORDER": @"DNYT.Preference.Menu.SaveHidden",
        @"OFFLINE_ADD": @"DNYT.Preference.Menu.DownloadHidden",
        @"SHARE_ARROW": @"DNYT.Preference.Menu.ShareHidden",
        @"HIDE": @"DNYT.Preference.Menu.NotInterestedHidden",
        @"PERSON_CIRCLE_SLASH": @"DNYT.Preference.Menu.DontRecommendHidden",
        @"OUTLINE_YOUTUBE_MUSIC": @"DNYT.Preference.Menu.YouTubeMusicHidden"
    };
    BOOL any = NO;
    for (NSString *key in [NSSet setWithArray:hidden.allValues]) {
        if (DNYTFeatureEnabled(key)) any = YES;
    }
    if (!any) return renderers;
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:[renderers count]];
    for (id renderer in (NSArray *)renderers) {
        NSString *key = hidden[DNYTMenuItemIcon(renderer) ?: @""];
        if (key != nil && DNYTFeatureEnabled(key)) continue;
        [kept addObject:renderer];
    }
    return kept.count == [renderers count] ? renderers : kept;
}

static id DNYTActionsForRenderersLog(id receiver, SEL selector, id renderers,
                                       id view, id entry, BOOL log,
                                       id responder) {
    id allRenderers = renderers;
    renderers = DNYTFilteredMenuRenderers(renderers);
    DNYTQueuePrepareMenuRenderers(renderers);
    DNYTCaptureMenuSource(view);
    if (OriginalActionsForRenderersLog == NULL) return nil;
    id actions = ((id (*)(id, SEL, id, id, id, BOOL, id))OriginalActionsForRenderersLog)(
        receiver, selector, renderers, view, entry, log, responder);
    DNYTRouteSpeedMenuItem(renderers, actions, view, responder);
    DNYTQueueWrapMenuActions(renderers, actions);
    return DNYTAiSListAppendMenuAction(allRenderers, actions);
}

static UIView *DNYTOverflowButtonInside(UIView *root) {
    if (root == nil || root.window == nil) return nil;
    NSString *identifier = root.accessibilityIdentifier.lowercaseString ?: @"";
    if ([identifier containsString:@"menu"] ||
        [identifier containsString:@"overflow"] ||
        [identifier containsString:@"action_button"]) {
        CGRect frame = root.bounds;
        if (CGRectGetWidth(frame) > 8.0 && CGRectGetWidth(frame) < 80.0 &&
            CGRectGetHeight(frame) > 8.0) {
            return root;
        }
    }
    for (UIView *child in root.subviews) {
        UIView *found = DNYTOverflowButtonInside(child);
        if (found != nil) return found;
    }
    return nil;
}

static NSString *DNYTOfflineCommandVideoID(id command) {
    for (NSString *name in @[@"offlineVideoEndpoint", @"offlineVideoCommand"]) {
        id endpoint = DNYTGetValue(command, @[name]);
        id value = DNYTGetValue(endpoint, @[@"videoId", @"videoID"]);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            return value;
        }
    }
    id direct = DNYTGetValue(command, @[@"videoId", @"videoID"]);
    if ([direct isKindOfClass:NSString.class] && [direct length] != 0) {
        return direct;
    }
    NSString *dump = nil;
    @try {
        dump = [command description];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    if (dump.length == 0) return nil;
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression
            regularExpressionWithPattern:
                @"video_?[Ii]d:\\s*\"([A-Za-z0-9_-]{11})\""
                                 options:0
                                   error:NULL];
    });
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (match != nil) {
        return [dump substringWithRange:[match rangeAtIndex:1]];
    }
    static NSRegularExpression *packed;
    static dispatch_once_t packedToken;
    dispatch_once(&packedToken, ^{
        packed = [NSRegularExpression
            regularExpressionWithPattern:@"\\\\n\\\\013([A-Za-z0-9_-]{11})"
                                 options:0
                                   error:NULL];
    });
    NSTextCheckingResult *packedMatch = [packed firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (packedMatch != nil) {
        return [dump substringWithRange:[packedMatch rangeAtIndex:1]];
    }
    DNYTDownloadLog(@"feed", @"no video id in command dump=%@",
        dump.length > 300 ? [dump substringToIndex:300] : dump);
    return nil;
}

static BOOL DNYTHandleFeedDownload(id command, id view, id sender) {
    const NSInteger placement = DNYTDownloadPlacement();
    NSString *videoID = DNYTOfflineCommandVideoID(command);
    UIView *anchor = [view isKindOfClass:UIView.class] ? view : nil;
    if (anchor.window == nil && [sender isKindOfClass:UIView.class]) {
        anchor = sender;
    }
    if (anchor.window == nil) {
        id senderView = DNYTGetValue(sender, @[@"view", @"contentView", @"cell", @"_cell"]);
        if ([senderView respondsToSelector:@selector(contentView)] &&
            ![senderView isKindOfClass:UIView.class]) {
            senderView = DNYTGetValue(senderView, @[@"contentView"]);
        }
        if ([senderView isKindOfClass:UIView.class]) {
            UIView *cell = senderView;
            UIView *overflow = DNYTOverflowButtonInside(cell);
            anchor = overflow ?: cell;
        }
    }
    if (anchor.window == nil && DNYTMenuSourceView.window != nil) {
        anchor = DNYTMenuSourceView;
    }
    if (placement != 2 && placement != 3) return NO;
    if (videoID.length == 0) return NO;
    DNYTShowNotice(DNYTLocalized(@"Preparing download"));
    DNYTResolvePlayerResponse(videoID, ^(id response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (response == nil) {
                DNYTDownloadLog(@"feed", @"resolve failed video=%@ error=%@",
                    videoID, error.localizedDescription ?: @"unknown");
                DNYTShowNotice(DNYTLocalized(@"Download unavailable"));
                return;
            }
            [DNYTDownloadCoordinator.sharedCoordinator
                showDownloadMenuForResponse:response
                                 sourceView:anchor];
        });
    });
    return YES;
}

static void DNYTOfflineVideoExecute(id receiver, SEL selector, id command,
                                      id entry, id view, id sender) {
    if (DNYTHandleFeedDownload(command, view, sender)) return;
    if (OriginalOfflineVideoExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalOfflineVideoExecute)(
        receiver, selector, command, entry, view, sender);
}

static IMP OriginalLegacyOfflineVideoExecute;

static void DNYTLegacyOfflineVideoExecute(id receiver, SEL selector, id command,
                                            id entry, id view, id sender) {
    if (DNYTHandleFeedDownload(command, view, sender)) return;
    if (OriginalLegacyOfflineVideoExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalLegacyOfflineVideoExecute)(
        receiver, selector, command, entry, view, sender);
}

static void DNYTOfflineVideoExecuteCompletion(id receiver, SEL selector,
                                                id command, id entry, id view,
                                                id sender, id block) {
    if (DNYTHandleFeedDownload(command, view, sender)) return;
    if (OriginalOfflineVideoExecuteCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))OriginalOfflineVideoExecuteCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

void DNYTInstallFeedDownloadHooks(void) {
    DNYTInstallInstanceHook(@"YTMenuController",
        @"showMenuWithMenuRenderer:fromView:entry:dismissalBlock:addCancelAction:shouldLogItems:firstResponder:completion:",
        (IMP)DNYTShowMenuCompletion, &OriginalShowMenuCompletion);
    DNYTInstallInstanceHook(@"YTMenuController",
        @"showMenuWithMenuRenderer:fromView:entry:dismissalBlock:addCancelAction:shouldLogItems:skipCollapsedState:firstResponder:completion:",
        (IMP)DNYTShowMenuSkipCompletion, &OriginalShowMenuSkipCompletion);
    DNYTInstallInstanceHook(@"YTMenuController",
        @"actionsForRenderers:fromView:entry:shouldLogItems:firstResponder:",
        (IMP)DNYTActionsForRenderersLog, &OriginalActionsForRenderersLog);
    BOOL a = DNYTInstallInstanceHook(@"YTOfflineVideoEndpointCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTOfflineVideoExecute, &OriginalOfflineVideoExecute);
    BOOL b = DNYTInstallInstanceHook(@"YTOfflineVideoEndpointCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:completionBlock:",
        (IMP)DNYTOfflineVideoExecuteCompletion,
        &OriginalOfflineVideoExecuteCompletion);
    BOOL legacy = NO;
    if (!a) {
        legacy = DNYTInstallInstanceHook(@"YTOfflineVideoEndpointCommandHandler",
            @"executeWithCommand:entry:fromView:sender:",
            (IMP)DNYTLegacyOfflineVideoExecute, &OriginalLegacyOfflineVideoExecute);
    }
    DNYTDownloadLog(@"feed", @"hooks execute=%d completion=%d legacy=%d", a, b, legacy);
}

BOOL DNYTPlaybackTemplateReady(void) {
    @synchronized (DNYTSABRDownloader.class) {
        if (DNYTLastPlayerRequest == nil) return NO;
        if (DNYTLastPlayerService != nil) return YES;
    }
    return NSClassFromString(@"YTPlayerService") != Nil;
}

void DNYTResolvePlayerResponse(NSString *videoID,
                                 DNYTPlayerReloadCompletion completion) {
    if (videoID.length == 0) {
        completion(nil, [NSError errorWithDomain:@"DNYTPlayerResolve" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"No video identifier."}]);
        return;
    }
    id cached = DNYTCachedPlayerResponse(videoID);
    if (cached != nil) {
        DNYTDownloadLog(@"resolve", @"cached video=%@", videoID);
        completion(cached, nil);
        return;
    }
    id service = nil;
    id sourceRequest = nil;
    @synchronized (DNYTSABRDownloader.class) {
        NSArray *pair = DNYTPlayerRequests[videoID];
        if (pair.count > 1) {
            service = pair[0];
            sourceRequest = pair[1];
        } else {
            service = DNYTLastPlayerService;
            sourceRequest = DNYTLastPlayerRequest;
        }
    }
    if (service == nil) {
        Class serviceClass = NSClassFromString(@"YTPlayerService");
        if (serviceClass != Nil) {
            @try {
                service = [[serviceClass alloc] init];
            } @catch (__unused NSException *exception) {
                service = nil;
            }
            DNYTDownloadLog(@"resolve", @"constructed player service=%d",
                service != nil);
            if (service != nil) {
                @synchronized (DNYTSABRDownloader.class) {
                    if (DNYTLastPlayerService == nil) {
                        DNYTLastPlayerService = service;
                    }
                }
            }
        }
    }
    if (sourceRequest == nil && DNYTLastInnerTubeContext != nil) {
        id built = [NSClassFromString(@"YTIPlayerRequest") new];
        if (DNYTSetValue(built, @"context",
                           DNYTCopyObject(DNYTLastInnerTubeContext))) {
            sourceRequest = built;
        }
    }
    if (service == nil || sourceRequest == nil || OriginalMakePlayerRequest == NULL) {
        completion(nil, [NSError errorWithDomain:@"DNYTPlayerResolve" code:2
            userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:
                    @"No player request template (service=%d context=%d).",
                    service != nil, DNYTLastInnerTubeContext != nil]}]);
        return;
    }
    id request = DNYTCopyObject(sourceRequest);
    if (!DNYTSetValue(request, @"videoId", videoID)) {
        completion(nil, [NSError errorWithDomain:@"DNYTPlayerResolve" code:3
            userInfo:@{NSLocalizedDescriptionKey:
                @"YouTube's player request could not be retargeted."}]);
        return;
    }
    DNYTSetValue(request, @"playlistId", @"");
    DNYTSetValue(request, @"params", @"");
    DNYTSetValue(request, @"playlistIndex", @0);
    id playback = DNYTGetValue(request, @[@"playbackContext"]);
    id contentPlayback = DNYTGetValue(playback, @[@"contentPlaybackContext"]);
    DNYTSetValue(contentPlayback, @"currentUrl", @"");
    DNYTSetValue(contentPlayback, @"referer", @"");
    DNYTDownloadLog(@"resolve", @"request video=%@", videoID);
    dispatch_async(dispatch_get_main_queue(), ^{
        ((void (*)(id, SEL, id, id, id))OriginalMakePlayerRequest)(
            service,
            NSSelectorFromString(@"makePlayerRequest:responseBlock:errorBlock:"),
            request,
            ^(id receivedResponse, __unused id cacheContext) {
                id playerResponse = DNYTHLSOriginalResponse(videoID) ?: receivedResponse;
                NSString *resolved = nil;
                id details = DNYTGetValue(playerResponse, @[@"videoDetails"]);
                id value = DNYTGetValue(details, @[@"videoId", @"videoID"]);
                if ([value isKindOfClass:NSString.class]) resolved = value;
                id streaming = DNYTGetValue(playerResponse, @[@"streamingData"]);
                if (streaming == nil) {
                    id nested = DNYTGetValue(playerResponse, @[@"playerData"]);
                    streaming = DNYTGetValue(nested, @[@"streamingData"]);
                }
                id ustreamer = DNYTGetValue(streaming,
                    @[@"mediaUstreamerRequestConfig"]);
                id config = DNYTGetValue(ustreamer,
                    @[@"videoPlaybackUstreamerConfig"]);
                DNYTDownloadLog(@"resolve",
                    @"response video=%@ resolved=%@ streaming=%d ustreamer=%d config=%d",
                    videoID, resolved ?: @"none", streaming != nil,
                    ustreamer != nil, config != nil);
                if (playerResponse != nil) {
                    DNYTStorePlayerResponse(videoID, playerResponse);
                }
                completion(playerResponse, nil);
            },
            ^(NSError *error) {
                DNYTDownloadLog(@"resolve", @"error video=%@ error=%@",
                    videoID, error.localizedDescription ?: @"unknown");
                completion(nil, error);
            });
    });
}

void DNYTReloadPlayer(NSString * _Nullable videoID,
                        NSString *token,
                        DNYTPlayerReloadCompletion completion) {
    id service = nil;
    id request = nil;
    id playbackRequest = nil;
    @synchronized (DNYTSABRDownloader.class) {
        NSArray *pair = videoID.length != 0 ? DNYTPlayerRequests[videoID] : nil;
        service = pair.count > 0 ? pair[0] : DNYTLastPlayerService;
        request = pair.count > 1 ? pair[1] : DNYTLastPlayerRequest;
        playbackRequest = DNYTLastPlaybackRequest;
    }
    if ((OriginalMakePlayerRequest == NULL && OriginalMakePlaybackRequest == NULL) ||
        service == nil || request == nil || token.length == 0) {
        NSError *error = [NSError errorWithDomain:@"DNYTPlayerReload" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"No matching YouTube player request is available."}];
        completion(nil, error);
        return;
    }
    id mutableRequest = DNYTCopyObject(request);
    id playback = DNYTCopyObject(DNYTGetValue(mutableRequest, @[@"playbackContext"]));
    if (playback == nil) playback = [NSClassFromString(@"YTIPlaybackContext") new];
    id params = [NSClassFromString(@"YTIReloadPlaybackParams") new];
    id reload = [NSClassFromString(@"YTIReloadPlaybackContext") new];
    BOOL configured = DNYTSetValue(params, @"token", token) &&
        DNYTSetValue(reload, @"reloadPlaybackParams", params) &&
        DNYTSetValue(playback, @"reloadPlaybackContext", reload) &&
        DNYTSetValue(mutableRequest, @"playbackContext", playback);
    if (!configured) {
        NSError *error = [NSError errorWithDomain:@"DNYTPlayerReload" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"YouTube's reload request could not be configured."}];
        completion(nil, error);
        return;
    }
    id routedRequest = nil;
    if (playbackRequest != nil && OriginalMakePlaybackRequest != NULL) {
        Class playbackClass = NSClassFromString(@"YTPlaybackRequest");
        SEL initializer = NSSelectorFromString(
            @"initWithProtoRequest:URLRequestProperties:CPN:QOEController:latencyLogger:streamingWatchEnabled:enablePlayerResponseCacheKeyRelaxation:playerResponseCacheToken:streamingWatchHandlers:");
        id allocated = [playbackClass alloc];
        if ([allocated respondsToSelector:initializer]) {
            BOOL streaming = ((BOOL (*)(id, SEL))objc_msgSend)(
                playbackRequest, NSSelectorFromString(@"streamingWatchEnabled"));
            BOOL relaxation = ((BOOL (*)(id, SEL))objc_msgSend)(
                playbackRequest, NSSelectorFromString(@"enablePlayerResponseCacheKeyRelaxation"));
            routedRequest = ((id (*)(id, SEL, id, id, id, id, id, BOOL, BOOL, id, id))objc_msgSend)(
                allocated,
                initializer,
                mutableRequest,
                DNYTGetValue(playbackRequest, @[@"URLRequestProperties"]),
                DNYTGetValue(playbackRequest, @[@"CPN"]),
                DNYTGetValue(playbackRequest, @[@"QOEController"]),
                DNYTGetValue(playbackRequest, @[@"latencyLogger"]),
                streaming,
                relaxation,
                DNYTGetValue(playbackRequest, @[@"playerResponseCacheToken"]),
                DNYTGetValue(playbackRequest, @[@"streamingWatchHandlers"])
            );
        }
    }
    DNYTDownloadLog(@"reload", @"native request video=%@ token=%lu route=%@",
        videoID ?: @"unknown", (unsigned long)token.length,
        routedRequest != nil ? @"playback" : @"player");
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^response)(id, id) = ^(id playerResponse, __unused id cacheContext) {
            DNYTDownloadLog(@"reload", @"native response video=%@ class=%@",
                videoID ?: @"unknown", NSStringFromClass([playerResponse class]));
            completion(playerResponse, nil);
        };
        void (^failure)(NSError *) = ^(NSError *error) {
            DNYTDownloadLog(@"reload", @"native error video=%@ error=%@",
                videoID ?: @"unknown", error.localizedDescription ?: @"unknown");
            completion(nil, error);
        };
        if (routedRequest != nil && OriginalMakePlaybackRequest != NULL) {
            ((id (*)(id, SEL, id, id, id))OriginalMakePlaybackRequest)(
                service, NSSelectorFromString(@"makePlaybackRequest:responseBlock:errorBlock:"),
                routedRequest, response, failure
            );
        } else {
            ((void (*)(id, SEL, id, id, id))OriginalMakePlayerRequest)(
                service, NSSelectorFromString(@"makePlayerRequest:responseBlock:errorBlock:"),
                mutableRequest, response, failure
            );
        }
    });
}

static id DNYTMintWithVideoID(id receiver, SEL selector, id videoID) {
    if ([videoID isKindOfClass:NSString.class]) DNYTSABRSetCurrentVideoID(videoID);
    id result = nil;
    if (OriginalMintWithVideoID != NULL) {
        result = ((id (*)(id, SEL, id))OriginalMintWithVideoID)(receiver, selector, videoID);
    }
    DNYTSABRSetPoToken(result);
    if ([videoID isKindOfClass:NSString.class]) {
        static NSMutableArray<NSString *> *logged;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ logged = [NSMutableArray array]; });
        BOOL fresh = NO;
        @synchronized (logged) {
            if (![logged containsObject:videoID]) {
                [logged addObject:videoID];
                if (logged.count > 30) [logged removeObjectAtIndex:0];
                fresh = YES;
            }
        }
        if (fresh) {
            DNYTDownloadLog(@"token", @"video=%@ potoken=%lu", videoID,
                              (unsigned long)DNYTSABRPoTokenLength());
        }
    }
    return result;
}

static void DNYTSetPlayerResponse(id receiver,
                                    SEL selector,
                                    id playerResponse,
                                    id cpn) {
    if (OriginalSetPlayerResponse != NULL) {
        ((void (*)(id, SEL, id, id))OriginalSetPlayerResponse)(
            receiver, selector, playerResponse, cpn
        );
    }
    DNYTDownloadCoordinator.sharedCoordinator.playerResponse = playerResponse;
}

static void DNYTSetPoToken(id receiver, SEL selector, NSData *token) {
    if (OriginalSetPoToken != NULL) {
        ((void (*)(id, SEL, id))OriginalSetPoToken)(receiver, selector, token);
    }
    DNYTSABRSetPoToken(token);
}

void DNYTInstallDownloadHooks(void) {
    DNYTInstallInstanceHook(@"YTProofOfOriginTokenManager",
                              @"mintWithVideoID:",
                              (IMP)DNYTMintWithVideoID,
                              &OriginalMintWithVideoID);
    DNYTInstallInstanceHook(@"YTIServiceIntegrityDimensions",
                              @"setPoToken:",
                              (IMP)DNYTSetPoToken,
                              &OriginalSetPoToken);
    DNYTInstallPlayerServiceHook();
    DNYTInstallInstanceHook(DNYTOnesieFactoryClass(),
                              @"onesieRequestForPlayerRequest:dataLoader:context:cryptor:requestNumber:error:",
                              (IMP)DNYTOnesieRequest,
                              &OriginalOnesieRequest);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"setPlayerResponse:CPN:",
                              (IMP)DNYTSetPlayerResponse,
                              &OriginalSetPlayerResponse);


    DNYTRegisterOverlayConfigurator(@"downloads", ^(UIView *overlay, UIStackView *stack) {
        (void)overlay;
        UIButton *button = DNYTOverlayButton(
            stack,
            @"DNYT Download",
            @"arrow.down.circle.fill",
            DNYTDownloadCoordinator.sharedCoordinator,
            @selector(showDownloadMenuFromButton:)
        );
        [button setImage:DNYTDownloadGlyphImage()
                forState:UIControlStateNormal];
        const NSInteger placement = DNYTDownloadPlacement();
        button.hidden = placement != 1 && placement != 3;
    });
}
