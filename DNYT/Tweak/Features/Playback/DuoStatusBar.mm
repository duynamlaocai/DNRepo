// iPhone Duo: the status items (camera, clock, Wi-Fi, Live Activities) sit at
// the top of the vertical bar column, and YouTube's watch page runs its video
// under them, so they cover the picture's top corner. While the watch page's
// video is under them, the watch page hides the status bar the way video apps
// do in full screen; the video keeps its full width and only the camera is
// left over it. Hiding the status bar does not change the window's safe area.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "DuoKit.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

NSString * const DNYTDuoStatusBarHiddenKey = @"DNYT.Preference.Player.DuoStatusBarHidden";

static BOOL DNYTStatusHidden;
// Where the status items end while they show. Hidden, only the camera is left
// and the area shrinks, which would otherwise bring the status bar back.
static CGFloat DNYTStatusBottom;

static UIViewController *DNYTWatchLayer(UIView *view) {
    Class watchClass = NSClassFromString(@"YTWatchLayerViewController");
    for (UIResponder *current = view; current != nil; current = current.nextResponder) {
        if (watchClass != Nil && [current isKindOfClass:watchClass]) return (UIViewController *)current;
    }
    return nil;
}

// Called from DuoDeskPlayer.mm's DNYTDuoPlayerLayout, which runs from
// NotchSafeVideo.mm's layoutSubviews hook on YTPlayerView (DNYT hooks a
// method once).
void DNYTDuoStatusBarPlayerLayout(UIView *player) {
    UIViewController *watch = DNYTWatchLayer(player);
    if (watch == nil) return;
    BOOL hide = NO;
    UIWindow *window = player.window;
    CGRect items = DNYTFeatureEnabled(DNYTDuoStatusBarHiddenKey) ? DUOStatusItemsFrame(window) : CGRectNull;
    if (!CGRectIsNull(items)) {
        if (!DNYTStatusHidden) DNYTStatusBottom = CGRectGetMaxY(items);
        CGRect video = [player convertRect:player.bounds toView:window];
        BOOL besideColumn = CGRectGetMaxX(video) > CGRectGetMinX(items) && CGRectGetMinX(video) < CGRectGetMaxX(items);
        hide = besideColumn && CGRectGetMinY(video) < DNYTStatusBottom && CGRectGetMaxY(video) > 0.0;
    }
    if (hide == DNYTStatusHidden) return;
    DNYTStatusHidden = hide;
    [UIView animateWithDuration:0.2 animations:^{
        [watch setNeedsStatusBarAppearanceUpdate];
        [window.rootViewController setNeedsStatusBarAppearanceUpdate];
    }];
}

static IMP DNYTOrigWatchStatusHidden;

static BOOL DNYTWatchStatusHidden(UIViewController *self, SEL _cmd) {
    if (DNYTStatusHidden) return YES;
    return ((BOOL (*)(id, SEL))DNYTOrigWatchStatusHidden)(self, _cmd);
}

void DNYTInstallDuoStatusBarHooks(void) {
    if (!DUOIsDuo()) return;
    DNYTInstallInstanceHook(@"YTWatchLayerViewController", @"prefersStatusBarHidden",
                              (IMP)DNYTWatchStatusHidden, &DNYTOrigWatchStatusHidden);
}
