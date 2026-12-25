#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import "DuoKit.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>

static NSString *const DNYTAutoFullscreenKey = @"DNYT.Preference.Player.AutoFullscreen";
static NSString *const DNYTExitFullscreenKey = @"DNYT.Preference.Player.ExitFullscreenAtEnd";
static NSString *const DNYTPortraitFullscreenKey = @"DNYT.Preference.Player.PortraitFullscreen";

// Time to let the watch page finish opening or resizing before toggling fullscreen.
static const NSTimeInterval DNYTFullscreenSettleDelay = 0.6;
// The Duo's outer screen is 466x678pt, the inner one 951x669pt.
static const CGFloat DNYTDuoClosedMaxSide = 800.0;

static NSString *DNYTFullscreenEnteredVideo;
static NSString *DNYTFullscreenExitedVideo;

static IMP OriginalAllowedFullscreenOrientations;
static IMP OriginalWatchSupportedOrientations;
static IMP OriginalLegacyUpdateOrientations;
static IMP OriginalRequestFullscreenGeometry;
static IMP OriginalCompleteFullscreenPresentation;
static IMP OriginalWatchTransitionToSize;

static UIInterfaceOrientation DNYTPreferredFullscreenOrientation(void) {
    if (!DNYTMasterEnabled()) return UIInterfaceOrientationUnknown;

    id value = DNYTPreferenceObject(DNYTFullscreenOrientationKey);
    if ([value isEqual:@(DNYTFullscreenOrientationLeft)]) return UIInterfaceOrientationLandscapeLeft;
    if ([value isEqual:@(DNYTFullscreenOrientationRight)]) return UIInterfaceOrientationLandscapeRight;
    return UIInterfaceOrientationUnknown;
}

static UIInterfaceOrientationMask DNYTFullscreenMask(UIInterfaceOrientation orientation) {
    return (UIInterfaceOrientationMask)(1UL << orientation);
}

static UIInterfaceOrientationMask DNYTConstrainFullscreenLandscape(UIInterfaceOrientationMask mask) {
    if (!(mask & UIInterfaceOrientationMaskLandscape)) return mask;

    UIInterfaceOrientation preferred = DNYTPreferredFullscreenOrientation();
    if (preferred == UIInterfaceOrientationUnknown) return mask;
    return (mask & ~UIInterfaceOrientationMaskLandscape) | DNYTFullscreenMask(preferred);
}

// Keep YouTube's choice (vertical videos stay portrait) and only pick the
// landscape side. Portrait Fullscreen lets any video stay upright: YouTube's
// own swipe up then goes fullscreen without forcing a rotation.
static UIInterfaceOrientationMask DNYTAllowedFullscreenOrientations(id receiver, SEL selector) {
    UIInterfaceOrientationMask mask =
        ((UIInterfaceOrientationMask (*)(id, SEL))OriginalAllowedFullscreenOrientations)(receiver, selector);
    if (DNYTFeatureEnabled(DNYTPortraitFullscreenKey)) mask |= UIInterfaceOrientationMaskAllButUpsideDown;
    return DNYTConstrainFullscreenLandscape(mask);
}

static BOOL DNYTWatchIsFullscreen(id receiver) {
    SEL selector = NSSelectorFromString(@"isWatchFullScreen");
    return [receiver respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static BOOL DNYTWatchHasLensOverlay(id receiver) {
    Ivar lens = class_getInstanceVariable(object_getClass(receiver), "_lensPostCaptureViewController");
    return lens != NULL && ivar_getTypeEncoding(lens)[0] == '@' && object_getIvar(receiver, lens) != nil;
}

static UIInterfaceOrientationMask DNYTWatchSupportedOrientations(id receiver, SEL selector) {
    UIInterfaceOrientationMask mask =
        ((UIInterfaceOrientationMask (*)(id, SEL))OriginalWatchSupportedOrientations)(receiver, selector);
    // The watch layer also handles fullscreen without presenting a separate controller.
    if ((mask == UIInterfaceOrientationMaskLandscape || DNYTWatchIsFullscreen(receiver)) &&
        !DNYTWatchHasLensOverlay(receiver)) {
        return DNYTConstrainFullscreenLandscape(mask);
    }
    return mask;
}

static void DNYTLegacyUpdateOrientations(id receiver, SEL selector, UIInterfaceOrientation orientation) {
    if (UIInterfaceOrientationIsLandscape(orientation)) {
        UIInterfaceOrientation preferred = DNYTPreferredFullscreenOrientation();
        if (preferred != UIInterfaceOrientationUnknown) orientation = preferred;
    }
    ((void (*)(id, SEL, UIInterfaceOrientation))OriginalLegacyUpdateOrientations)(receiver, selector, orientation);
}

static void DNYTRequestFullscreenGeometry(id receiver, SEL selector, UIInterfaceOrientationMask mask,
                                           void (^errorHandler)(NSError *)) {
    ((void (*)(id, SEL, UIInterfaceOrientationMask, void (^)(NSError *)))OriginalRequestFullscreenGeometry)(
        receiver, selector, DNYTConstrainFullscreenLandscape(mask), errorHandler);
}

static void DNYTCompleteFullscreenPresentation(UIViewController *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalCompleteFullscreenPresentation)(receiver, selector);
    UIInterfaceOrientation preferred = DNYTPreferredFullscreenOrientation();
    if (preferred == UIInterfaceOrientationUnknown || !DNYTWatchIsFullscreen(receiver) ||
        DNYTWatchHasLensOverlay(receiver)) return;

    if (@available(iOS 16.0, *)) {
        // YouTube can skip its geometry request when the scene is already in landscape.
        // Only the side: a vertical video in portrait fullscreen stays portrait.
        UIWindowScene *scene = receiver.viewIfLoaded.window.windowScene;
        if (scene == nil || scene.interfaceOrientation == preferred ||
            !UIInterfaceOrientationIsLandscape(scene.interfaceOrientation)) return;
        DNYTDebugLog(@"fullscreen", @"turning to side %ld from %ld", (long)preferred,
                       (long)scene.interfaceOrientation);

        [receiver setNeedsUpdateOfSupportedInterfaceOrientations];
        UIWindowSceneGeometryPreferencesIOS *geometry = [[UIWindowSceneGeometryPreferencesIOS alloc]
            initWithInterfaceOrientations:DNYTFullscreenMask(preferred)];
        [scene requestGeometryUpdateWithPreferences:geometry errorHandler:^(NSError *error) {
            DNYTDebugLog(@"fullscreen", @"preferred landscape request failed: %@", error.localizedDescription);
        }];
    }
}

static id DNYTFullscreenGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static double DNYTFullscreenDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return 0.0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *DNYTFullscreenVideoID(id player) {
    id value = DNYTFullscreenGet(player, @"currentVideoID");
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Only the watch page player, not feed previews or Shorts.
static id DNYTMainOverlay(id player) {
    id overlay = DNYTFullscreenGet(player, @"activeVideoPlayerOverlay");
    Class main = NSClassFromString(@"YTMainAppVideoPlayerOverlayViewController");
    return main != Nil && [overlay isKindOfClass:main] ? overlay : nil;
}

static BOOL DNYTPlayerIsFullscreen(id overlay) {
    SEL selector = NSSelectorFromString(@"isFullscreen");
    return [overlay respondsToSelector:selector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(overlay, selector);
}

// The miniplayer and a backgrounded app shouldn't jump into fullscreen.
static BOOL DNYTPlayerOnScreen(id player) {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return NO;
    UIView *view = [player isKindOfClass:UIViewController.class] ? ((UIViewController *)player).view : nil;
    UIWindow *window = view.window;
    if (window == nil || view.hidden || CGRectIsEmpty(window.bounds)) return NO;
    CGRect frame = [view convertRect:view.bounds toView:window];
    return CGRectGetWidth(frame) >= CGRectGetWidth(window.bounds) * 0.5;
}

// The overlay has the toggle on new versions, the player on older ones.
static void DNYTToggleFullscreen(id player, NSString *stage) {
    SEL toggle = NSSelectorFromString(@"didPressToggleFullscreen");
    id overlay = DNYTMainOverlay(player);
    id target = [overlay respondsToSelector:toggle] ? overlay
        : [player respondsToSelector:toggle] ? player : nil;
    if (target == nil) {
        DNYTDebugLog(@"fullscreen", @"%@ toggle unavailable", stage);
        return;
    }
    ((void (*)(id, SEL))objc_msgSend)(target, toggle);
    DNYTDebugLog(@"fullscreen", @"%@ toggled on %@", stage, NSStringFromClass([target class]));
}

static BOOL DNYTDuoWindowIsClosed(CGSize size) {
    return MAX(size.width, size.height) < DNYTDuoClosedMaxSide;
}

// iPhone Duo closed: the app runs on the small outer screen. The option keeps
// videos upright on it.
static BOOL DNYTDuoClosed(id player) {
    if (!DUOIsDuo() || !DNYTFeatureEnabled(@"DNYT.Preference.Player.AutoFullscreenDuoOpenOnly")) return NO;
    UIWindow *window = [player isKindOfClass:UIView.class] ? ((UIView *)player).window : nil;
    if (window == nil && [player respondsToSelector:@selector(view)]) window = ((UIViewController *)player).view.window;
    if (window == nil) return NO;
    const CGSize size = window.bounds.size;
    return DNYTDuoWindowIsClosed(size);
}

void DNYTFullscreenVideoActivated(id player) {
    if (!DNYTFeatureEnabled(DNYTAutoFullscreenKey) || DNYTMainOverlay(player) == nil) return;
    NSString *videoID = DNYTFullscreenVideoID(player);
    if (videoID.length == 0 || [videoID isEqualToString:DNYTFullscreenEnteredVideo]) return;
    DNYTFullscreenEnteredVideo = [videoID copy];
    __weak id weakPlayer = player;
    // wait for the watch page to finish opening
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(DNYTFullscreenSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strong = weakPlayer;
        id overlay = DNYTMainOverlay(strong);
        if (overlay == nil || ![DNYTFullscreenVideoID(strong) isEqualToString:videoID]) return;
        if (DNYTPlayerIsFullscreen(overlay)) return;
        if (!DNYTPlayerOnScreen(strong)) {
            DNYTDebugLog(@"fullscreen", @"auto skipped video=%@ not on screen", videoID);
            return;
        }
        if (DNYTDuoClosed(strong)) {
            DNYTDebugLog(@"fullscreen", @"auto skipped video=%@ Duo closed", videoID);
            return;
        }
        DNYTToggleFullscreen(strong, @"auto");
    });
}

// Unfolding the Duo resizes the window from the outer screen to the inner one without
// starting a video, so the check at activation never runs again. The player either
// drops out of fullscreen or is left minimized; put it back into fullscreen.
static void DNYTWatchTransitionToSize(UIViewController *receiver, SEL selector, CGSize size,
                                        id<UIViewControllerTransitionCoordinator> coordinator) {
    UIWindow *window = receiver.viewIfLoaded.window;
    const BOOL unfolding = DUOIsDuo() && DNYTFeatureEnabled(@"DNYT.Preference.Player.FullscreenOnUnfold") &&
        window != nil && DNYTDuoWindowIsClosed(window.bounds.size) && !DNYTDuoWindowIsClosed(size);
    id player = unfolding ? DNYTSponsorActiveController() : nil;
    id overlay = DNYTMainOverlay(player);
    // Only a video the viewer was watching: fullscreen, or open on the watch page (not the miniplayer).
    const BOOL wasFullscreen = overlay != nil && DNYTPlayerIsFullscreen(overlay);
    const BOOL wasWatching = overlay != nil && (wasFullscreen || DNYTPlayerOnScreen(player));

    ((void (*)(id, SEL, CGSize, id))OriginalWatchTransitionToSize)(receiver, selector, size, coordinator);
    if (!wasWatching) return;

    NSString *videoID = DNYTFullscreenVideoID(player);
    __weak id weakPlayer = player;
    // wait for the resize to settle, since YouTube rebuilds the player for the new size
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(DNYTFullscreenSettleDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strong = weakPlayer;
        id current = DNYTMainOverlay(strong);
        if (current == nil || ![DNYTFullscreenVideoID(strong) isEqualToString:videoID]) return;
        if (DNYTPlayerIsFullscreen(current)) return;
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
        DNYTToggleFullscreen(strong, @"unfold");
    });
}

static BOOL DNYTLoopOn(void) {
    return DNYTFeatureEnabled(DNYTLoopKey) &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"defaultLoop_enabled"];
}

@interface DNYTFullscreenObserver : NSObject
@end

@implementation DNYTFullscreenObserver

- (void)timeChanged:(NSNotification *)notification {
    if (!DNYTFeatureEnabled(DNYTExitFullscreenKey)) return;
    id player = notification.object;
    id overlay = DNYTMainOverlay(player);
    if (overlay == nil) return;
    const double time = [notification.userInfo[@"time"] doubleValue];
    const double total = DNYTFullscreenDouble(player, @"currentVideoTotalMediaTime");
    if (total <= 1.0 || time < total - 0.35) return;
    NSString *videoID = DNYTFullscreenVideoID(player);
    if (videoID.length == 0 || [videoID isEqualToString:DNYTFullscreenExitedVideo]) return;
    DNYTFullscreenExitedVideo = [videoID copy];
    if (!DNYTPlayerIsFullscreen(overlay) || DNYTLoopOn() || DNYTQueueVideoIsLive(videoID, player)) return;
    DNYTToggleFullscreen(player, @"end");
}

@end

void DNYTInstallFullscreenHooks(void) {
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone) {
        NSString *watchLayer = @"YTWatchLayerViewController";
        DNYTInstallInstanceHook(@"YTWatchViewController", @"allowedFullScreenOrientations",
                                  (IMP)DNYTAllowedFullscreenOrientations, &OriginalAllowedFullscreenOrientations);
        DNYTInstallInstanceHook(watchLayer, @"supportedInterfaceOrientations",
                                  (IMP)DNYTWatchSupportedOrientations, &OriginalWatchSupportedOrientations);
        DNYTInstallInstanceHook(watchLayer, @"updateSupportedInterfaceOrientations:",
                                  (IMP)DNYTLegacyUpdateOrientations, &OriginalLegacyUpdateOrientations);
        DNYTInstallInstanceHook(watchLayer, @"requestGeometryUpdateWithInterfaceOrientationMask:errorHandler:",
                                  (IMP)DNYTRequestFullscreenGeometry, &OriginalRequestFullscreenGeometry);
        DNYTInstallInstanceHook(watchLayer, @"didCompleteFullscreenPresentAnimation",
                                  (IMP)DNYTCompleteFullscreenPresentation, &OriginalCompleteFullscreenPresentation);
        if (DUOIsDuo()) {
            DNYTInstallInstanceHook(watchLayer, @"viewWillTransitionToSize:withTransitionCoordinator:",
                                      (IMP)DNYTWatchTransitionToSize, &OriginalWatchTransitionToSize);
        }
    }

    static DNYTFullscreenObserver *observer;
    observer = [DNYTFullscreenObserver new];
    [NSNotificationCenter.defaultCenter addObserver:observer
                                           selector:@selector(timeChanged:)
                                               name:@"DNYTPlaybackTimeDidChange"
                                             object:nil];
}
