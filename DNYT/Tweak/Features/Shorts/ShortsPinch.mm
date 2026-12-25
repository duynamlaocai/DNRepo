#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTShortsPinchKey =
    @"DNYT.Preference.Shorts.PinchFullscreen";

static IMP OriginalDidPinch;
static IMP OriginalReelWillDisappear;

static BOOL DNYTShortsImmersive;

static id DNYTPinchSend(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static id DNYTAppViewController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIViewController *root = window.rootViewController;
            if ([root respondsToSelector:NSSelectorFromString(@"hidePivotBar")]) {
                return root;
            }
        }
    }
    return nil;
}

static const void *DNYTPinchAlphaKey = &DNYTPinchAlphaKey;

static void DNYTFadeOverlaySubviews(UIView *overlay, BOOL hidden) {
    for (UIView *subview in overlay.subviews) {
        if (hidden) {
            if (objc_getAssociatedObject(subview, DNYTPinchAlphaKey) == nil) {
                objc_setAssociatedObject(subview, DNYTPinchAlphaKey,
                                         @(subview.alpha),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            subview.alpha = 0.0;
        } else {
            NSNumber *saved = objc_getAssociatedObject(subview,
                                                       DNYTPinchAlphaKey);
            if (saved != nil) {
                subview.alpha = saved.doubleValue;
                objc_setAssociatedObject(subview, DNYTPinchAlphaKey, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

static void DNYTSettleOverlay(UIView *overlay) {
    if (overlay == nil) return;
    __weak UIView *weakOverlay = overlay;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *strong = weakOverlay;
        if (strong == nil) return;
        [strong setNeedsLayout];
        [strong layoutIfNeeded];
        for (UIView *subview in strong.subviews) {
            [subview setNeedsLayout];
            [subview layoutIfNeeded];
        }
    });
}

static UIView *DNYTReelOverlay(UIViewController *shorts) {
    id content = DNYTPinchSend(shorts, @"contentView") ?: shorts.view;
    id overlay = DNYTPinchSend(content, @"playbackOverlay");
    return [overlay isKindOfClass:UIView.class] ? overlay : nil;
}

static void DNYTSetShortsImmersive(BOOL immersive, UIViewController *shorts) {
    if (immersive == DNYTShortsImmersive) return;
    DNYTShortsImmersive = immersive;

    id app = DNYTAppViewController();
    SEL toggle = NSSelectorFromString(immersive ? @"hidePivotBar" : @"showPivotBar");
    if ([app respondsToSelector:toggle]) {
        ((void (*)(id, SEL))objc_msgSend)(app, toggle);
    }
    UIView *overlay = DNYTReelOverlay(shorts);
    if (overlay == nil) return;
    [UIView animateWithDuration:0.2 animations:^{
        DNYTFadeOverlaySubviews(overlay, immersive);
    } completion:^(BOOL finished) {
        (void)finished;
        if (!immersive) DNYTSettleOverlay(overlay);
    }];
}

static UIViewController *DNYTShortsControllerForPlayerView(id playerView) {
    id delegate = DNYTPinchSend(playerView, @"playerViewDelegate");
    id parent = DNYTPinchSend(delegate, @"parentViewController");
    if (![parent isKindOfClass:UIViewController.class]) return nil;
    Class shortsClass = NSClassFromString(@"YTShortsPlayerViewController");
    Class reelClass = NSClassFromString(@"YTReelPlayerViewController");
    if ((shortsClass != Nil && [parent isKindOfClass:shortsClass]) ||
        (reelClass != Nil && [parent isKindOfClass:reelClass])) {
        return parent;
    }
    return nil;
}

static void DNYTDidPinch(id receiver, SEL selector, id recognizer) {
    if (OriginalDidPinch != NULL) {
        ((void (*)(id, SEL, id))OriginalDidPinch)(receiver, selector, recognizer);
    }
    if (!DNYTFeatureEnabled(DNYTShortsPinchKey)) return;
    if (![recognizer isKindOfClass:UIPinchGestureRecognizer.class]) return;

    UIPinchGestureRecognizer *pinch = recognizer;
    if (pinch.state != UIGestureRecognizerStateChanged &&
        pinch.state != UIGestureRecognizerStateEnded) {
        return;
    }
    UIViewController *shorts = DNYTShortsControllerForPlayerView(receiver);
    if (shorts == nil) return;

    if (pinch.scale > 1.05) {
        DNYTSetShortsImmersive(YES, shorts);
    } else if (pinch.scale < 0.95) {
        DNYTSetShortsImmersive(NO, shorts);
    }
}

static void DNYTReelWillDisappear(id receiver, SEL selector, BOOL animated) {
    if (DNYTShortsImmersive) {
        DNYTShortsImmersive = NO;
        id app = DNYTAppViewController();
        SEL show = NSSelectorFromString(@"showPivotBar");
        if ([app respondsToSelector:show]) {
            ((void (*)(id, SEL))objc_msgSend)(app, show);
        }
        UIView *overlay = DNYTReelOverlay(receiver);
        if (overlay != nil) {
            DNYTFadeOverlaySubviews(overlay, NO);
            DNYTSettleOverlay(overlay);
        }
    }
    if (OriginalReelWillDisappear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalReelWillDisappear)(
            receiver, selector, animated);
    }
}

static IMP OriginalShowPivotBar;

static void DNYTShowPivotBar(id receiver, SEL selector) {
    if (DNYTShortsPivotShowBlocked()) {
        UIWindow *window = [receiver respondsToSelector:@selector(view)] ? [(UIViewController *)receiver view].window : nil;
        if (DNYTShortsContainerForView(window, window) != nil) {
            return;
        }
        DNYTSetShortsNewFullscreen(nil, NO);
        return;
    }
    if (OriginalShowPivotBar != NULL) ((void (*)(id, SEL))OriginalShowPivotBar)(receiver, selector);
}

static IMP OriginalReelRootWillDisappear;

static void DNYTReelRootWillDisappear(id receiver, SEL selector, BOOL animated) {
    if (DNYTShortsNewFullscreenActive()) {
        DNYTSetShortsNewFullscreen(nil, NO);
    }
    if (OriginalReelRootWillDisappear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalReelRootWillDisappear)(receiver, selector, animated);
    }
}

void DNYTInstallShortsPinchHooks(void) {
    DNYTInstallInstanceHook(@"YTAppViewController", @"showPivotBar",
                              (IMP)DNYTShowPivotBar, &OriginalShowPivotBar);
    DNYTInstallInstanceHook(@"YTReelWatchRootViewController", @"viewWillDisappear:",
                              (IMP)DNYTReelRootWillDisappear, &OriginalReelRootWillDisappear);
    DNYTInstallInstanceHook(@"YTPlayerView", @"didPinch:",
                              (IMP)DNYTDidPinch, &OriginalDidPinch);
    DNYTInstallInstanceHook(@"YTReelPlayerViewController",
                              @"viewWillDisappear:",
                              (IMP)DNYTReelWillDisappear,
                              &OriginalReelWillDisappear);
}
