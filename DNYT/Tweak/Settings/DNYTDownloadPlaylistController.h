#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class DNYTDownloadPlaylist;

FOUNDATION_EXPORT void DNYTPromptForText(UIViewController *presenter, NSString *title,
                                           NSString *_Nullable text, NSString *actionTitle,
                                           void (^completion)(NSString *text));

// One saved playlist inside the Downloads tab: play, reorder, remove and add.
@interface DNYTDownloadPlaylistController : UIViewController
- (instancetype)initWithPlaylist:(DNYTDownloadPlaylist *)playlist;
@property(nonatomic, copy, nullable) void (^playHandler)(NSArray<NSURL *> *queue, NSInteger index,
                                                         NSString *title);
@property(nonatomic, copy, nullable) dispatch_block_t closeHandler;
@end

NS_ASSUME_NONNULL_END
