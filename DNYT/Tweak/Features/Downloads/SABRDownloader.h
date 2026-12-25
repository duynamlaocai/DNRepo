#import <Foundation/Foundation.h>

@class DNYTStreamOption;

NS_ASSUME_NONNULL_BEGIN

typedef void (^DNYTSABRProgress)(double audioProgress,
                                  double videoProgress,
                                  int64_t audioBytes,
                                  int64_t videoBytes,
                                  NSInteger mediaPhase);
typedef void (^DNYTSABRCompletion)(NSURL * _Nullable videoURL,
                                    NSURL * _Nullable audioURL,
                                    NSError * _Nullable error);
typedef void (^DNYTPlayerReloadCompletion)(id _Nullable playerResponse,
                                             NSError * _Nullable error);
typedef void (^DNYTNativeRequestCompletion)(
    NSURLRequest * _Nullable request,
    NSInteger requestNumber,
    NSError * _Nullable error);

FOUNDATION_EXPORT void DNYTSABRSetPoToken(id _Nullable token);
FOUNDATION_EXPORT void DNYTSABRSetStandaloneClient(NSString *identifier,
    NSData * _Nullable clientInfo, NSDictionary<NSString *, NSString *> * _Nullable headers);
FOUNDATION_EXPORT NSString *_Nullable DNYTSABRPoTokenString(void);
FOUNDATION_EXPORT NSUInteger DNYTSABRPoTokenLength(void);
FOUNDATION_EXPORT void DNYTSABRSetNativeHeaders(
    NSDictionary<NSString *, NSString *> *headers);
FOUNDATION_EXPORT void DNYTSABRSetNativeRequest(NSURLRequest *request);
FOUNDATION_EXPORT void DNYTSABRSetCurrentVideoID(NSString * _Nullable videoID);
FOUNDATION_EXPORT id _Nullable DNYTCachedPlayerResponse(NSString *videoID);
FOUNDATION_EXPORT void DNYTStorePlayerResponse(NSString *videoID, id response);
FOUNDATION_EXPORT NSString * _Nullable DNYTSABRCurrentVideoIDValue(void);
FOUNDATION_EXPORT NSUInteger DNYTPurgeDownloadScratch(BOOL includeActive);
FOUNDATION_EXPORT void DNYTPreparePlayerWithRoute(NSString *videoID,
                                                    BOOL forcePlayerRoute,
                                                    DNYTPlayerReloadCompletion completion);
FOUNDATION_EXPORT void DNYTPreparePlayer(NSString *videoID,
                                           DNYTPlayerReloadCompletion completion);
FOUNDATION_EXPORT BOOL DNYTPlaybackTemplateReady(void);
FOUNDATION_EXPORT void DNYTSABRRestoreSeed(void);
FOUNDATION_EXPORT void DNYTRestorePlayerRequest(void);
FOUNDATION_EXPORT void DNYTInstallFeedDownloadHooks(void);
FOUNDATION_EXPORT void DNYTDiscardRestoredRequest(void);
FOUNDATION_EXPORT void DNYTResolvePlayerResponse(
    NSString *videoID,
    DNYTPlayerReloadCompletion completion);
FOUNDATION_EXPORT void DNYTReloadPlayer(NSString * _Nullable videoID,
                                         NSString *token,
                                         DNYTPlayerReloadCompletion completion);
FOUNDATION_EXPORT BOOL DNYTHasNativeOnesieSession(NSString *videoID);
FOUNDATION_EXPORT void DNYTBuildNativeOnesieRequest(
    NSString *videoID,
    DNYTNativeRequestCompletion completion);

@interface DNYTSABRTask : NSObject
- (void)cancel;
// Stops after the request in flight; nothing is torn down, so resume re-downloads nothing.
- (void)pause;
- (void)resume;
@end

@interface DNYTSABRDownloader : NSObject

+ (DNYTSABRTask *)downloadPlayerResponse:(id)playerResponse
                   videoOption:(DNYTStreamOption *)videoOption
                   audioOption:(DNYTStreamOption *)audioOption
                     audioOnly:(BOOL)audioOnly
                       videoID:(NSString *)videoID
                     identifier:(NSString *)identifier
                      progress:(nullable DNYTSABRProgress)progress
                    completion:(DNYTSABRCompletion)completion;

@end

NS_ASSUME_NONNULL_END
