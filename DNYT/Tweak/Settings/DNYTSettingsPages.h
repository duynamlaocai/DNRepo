#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT UIViewController *DNYTMakeSettingsPage(NSString *pageID);
// Clear table and rows, so whatever is behind the page shows through.
FOUNDATION_EXPORT void DNYTSetSettingsPageClear(UIViewController *controller);
FOUNDATION_EXPORT NSArray<NSDictionary *> *DNYTSettingsMenu(void);
FOUNDATION_EXPORT UIViewController *DNYTMakePlayerControlsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeSponsorBlockController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeTabBarOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeOverlayOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeStreamingOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeNavigationOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeShortsOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeGlassOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeMiscOptionsController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeGestureOptionsController(void);
FOUNDATION_EXPORT void DNYTStartupDestinations(
    NSArray<NSString *> * _Nullable * _Nullable titles,
    NSArray<NSString *> * _Nullable * _Nullable values);
FOUNDATION_EXPORT UIViewController *DNYTMakeStartupPickerController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeWiFiQualityController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeCellularQualityController(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeCreditsController(void);
FOUNDATION_EXPORT NSString *DNYTPickerSummary(NSString *key,
                                                NSArray<NSString *> *titles,
                                                NSArray *values,
                                                NSUInteger defaultIndex);
FOUNDATION_EXPORT void DNYTShowRestartNotice(UIViewController *controller);
FOUNDATION_EXPORT BOOL DNYTPreferenceNeedsRestart(NSString *key);
typedef void (^DNYTChoiceHandler)(NSUInteger index);
FOUNDATION_EXPORT void DNYTPresentSelectionMenu(UIViewController *presenter,
                                                  UIView *sourceView,
                                                  NSString *title,
                                                  NSArray<NSString *> *titles,
                                                  NSUInteger selectedIndex,
                                                  DNYTChoiceHandler handler);
FOUNDATION_EXPORT void DNYTPresentChoiceMenu(UIViewController *presenter,
                                               UIView *sourceView,
                                               NSString *title,
                                               NSArray<NSString *> *titles,
                                               NSArray *values,
                                               NSString *key,
                                               NSUInteger defaultIndex,
                                               DNYTChoiceHandler handler);

FOUNDATION_EXPORT NSArray<NSDictionary *> *DNYTAllPageDefinitions(void);
FOUNDATION_EXPORT UIViewController *DNYTMakeSettingsResultsController(
    NSArray<NSArray<NSDictionary *> *> *sections,
    NSArray<NSString *> *sectionTitles);
FOUNDATION_EXPORT void DNYTUpdateSettingsResultsController(
    UIViewController *controller,
    NSArray<NSArray<NSDictionary *> *> *sections,
    NSArray<NSString *> *sectionTitles);

NS_ASSUME_NONNULL_END
