#import "../DNYT.h"
#import "../Runtime/Preferences.h"

#import <UIKit/UIKit.h>

static NSString *const DNYTExtraDimKey = @"DNYT.Preference.Appearance.ExtraDim";
static UIWindow *DNYTDimWindow;

// The dim window sits above the app, so iOS asks it for orientation and
// status bar. Pass those through to the app's own window.
static UIViewController *DNYTAppViewController(UIWindow *dimWindow) {
    UIWindow *appWindow = nil;
    for (UIWindow *window in dimWindow.windowScene.windows) {
        if (window == dimWindow || window.hidden || window.rootViewController == nil) continue;
        if (window.isKeyWindow) { appWindow = window; break; }
        if (appWindow == nil) appWindow = window;
    }
    UIViewController *controller = appWindow.rootViewController;
    while (controller.presentedViewController != nil &&
           !controller.presentedViewController.isBeingDismissed) {
        controller = controller.presentedViewController;
    }
    return controller;
}

@interface DNYTDimWindowController : UIViewController
@end

@implementation DNYTDimWindowController
- (UIViewController *)dnyt_appController {
    return DNYTAppViewController(self.view.window);
}
- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIViewController *app = [self dnyt_appController];
    return app != nil ? app.supportedInterfaceOrientations : UIInterfaceOrientationMaskAll;
}
- (BOOL)shouldAutorotate {
    UIViewController *app = [self dnyt_appController];
    return app != nil ? app.shouldAutorotate : YES;
}
- (UIViewController *)childViewControllerForStatusBarHidden {
    return [self dnyt_appController];
}
- (UIViewController *)childViewControllerForStatusBarStyle {
    return [self dnyt_appController];
}
- (UIViewController *)childViewControllerForHomeIndicatorAutoHidden {
    return [self dnyt_appController];
}
@end

@interface DNYTDimOverlayWindow : UIWindow
@end

@implementation DNYTDimOverlayWindow
- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}
- (BOOL)_canBecomeKeyWindow {
    return NO;
}
@end

static UIWindowScene *DNYTActiveScene(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)scene;
    }
    return nil;
}

static void DNYTUpdateExtraDim(void) {
    double percent = DNYTMasterEnabled() ? [DNYTPreferenceObject(DNYTExtraDimKey) doubleValue] : 0.0;
    CGFloat alpha = (CGFloat)MAX(0.0, MIN(85.0, percent)) / 100.0;
    if (alpha <= 0.001) {
        DNYTDimWindow.hidden = YES;
        return;
    }
    UIWindowScene *scene = DNYTActiveScene();
    if (scene == nil) return;
    if (DNYTDimWindow == nil || DNYTDimWindow.windowScene != scene) {
        DNYTDimWindow = [[DNYTDimOverlayWindow alloc] initWithWindowScene:scene];
        DNYTDimWindow.rootViewController = [DNYTDimWindowController new];
        DNYTDimWindow.rootViewController.view.backgroundColor = UIColor.clearColor;
        DNYTDimWindow.windowLevel = UIWindowLevelStatusBar + 100.0;
        DNYTDimWindow.userInteractionEnabled = NO;
    }
    DNYTDimWindow.backgroundColor = [UIColor colorWithWhite:0.0 alpha:alpha];
    DNYTDimWindow.hidden = NO;
}

__attribute__((constructor)) static void DNYTInstallExtraDim(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification,
                                       DNYTPreferencesDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                        usingBlock:^(__unused NSNotification *note) {
            DNYTUpdateExtraDim();
        }];
    }
}
