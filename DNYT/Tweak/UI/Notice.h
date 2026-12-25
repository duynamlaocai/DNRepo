#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class UIView;

FOUNDATION_EXPORT void DNYTShowNotice(NSString *message);
FOUNDATION_EXPORT BOOL DNYTApplyGlassBackground(UIView *view, BOOL dark);
FOUNDATION_EXPORT BOOL DNYTShowYouTubeDialog(NSString *title,
                                                NSString *message);
FOUNDATION_EXPORT BOOL DNYTShowYouTubeConfirmation(
    NSString *title,
    NSString *message,
    NSString *actionTitle,
    dispatch_block_t action
);

NS_ASSUME_NONNULL_END
