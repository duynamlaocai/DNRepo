#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^DNYTDownloadCancelHandler)(NSString *identifier);
// Pauses (paused YES) or resumes a job; NO if it can't right now.
typedef BOOL (^DNYTDownloadPauseHandler)(NSString *identifier, BOOL paused);

FOUNDATION_EXPORT NSNotificationName const DNYTDownloadJobsDidChangeNotification;

@interface DNYTDownloadProgressView : NSObject
+ (instancetype)sharedView;
@property(nonatomic, copy, nullable) DNYTDownloadCancelHandler cancelHandler;
@property(nonatomic, copy, nullable) DNYTDownloadCancelHandler retryHandler;
@property(nonatomic, copy, nullable) DNYTDownloadPauseHandler pauseHandler;
@property(nonatomic, assign) BOOL suppressed;
- (NSArray<NSDictionary *> *)jobSnapshot;
- (void)cancelOrDismissJob:(NSString *)identifier;
- (void)retryJob:(NSString *)identifier;
- (void)togglePauseJob:(NSString *)identifier;
- (void)beginJob:(NSString *)identifier
           title:(NSString *)title
    thumbnailURL:(nullable NSURL *)thumbnailURL;
- (void)updateJob:(NSString *)identifier
            stage:(NSString *)stage
         progress:(double)progress
  downloadedBytes:(int64_t)downloadedBytes
       totalBytes:(int64_t)totalBytes;
- (void)finishJob:(NSString *)identifier
          success:(BOOL)success
          message:(NSString *)message;
@end

NS_ASSUME_NONNULL_END
