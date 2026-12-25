#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class DNYTDownloadPlaybackSession;

@interface DNYTAudioPlayerController : UIViewController
- (instancetype)initWithSession:(DNYTDownloadPlaybackSession *)session;
@property(nonatomic, copy, nullable) dispatch_block_t minimizeHandler;
@end

NS_ASSUME_NONNULL_END
