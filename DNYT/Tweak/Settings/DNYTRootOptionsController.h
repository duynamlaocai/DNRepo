#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DNYTRootOptionsController : UIViewController
@end

FOUNDATION_EXPORT UINavigationController *DNYTMakeSettingsNavigationController(void);
// The Quick Setup page on its own, as a sheet, for first launch.
FOUNDATION_EXPORT UINavigationController *_Nullable DNYTMakeSetupNavigationController(void);
FOUNDATION_EXPORT void DNYTApplyAppearance(UIViewController *controller);
FOUNDATION_EXPORT UIViewController *DNYTMakeDownloadLogController(void);
FOUNDATION_EXPORT NSString *DNYTDeviceInformationText(void);
FOUNDATION_EXPORT BOOL DNYTOwnsNavigationController(
    UINavigationController *_Nullable navigation);

NS_ASSUME_NONNULL_END
