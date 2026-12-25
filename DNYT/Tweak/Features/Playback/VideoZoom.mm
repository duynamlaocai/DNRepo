#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <string.h>

static IMP DNYTZoomOrigBegin;
static IMP DNYTZoomOrigZoom;
static IMP DNYTZoomOrigEnd;
static IMP DNYTZoomOrigMaxState;
static IMP DNYTZoomOrigLayout;
static BOOL DNYTZoomReleasing;
static BOOL DNYTZoomResyncPending;
static const double DNYTZoomUnlimitedMax = 50.0;

static NSInteger DNYTZoomMode(void) {
    id stored = DNYTPreferenceObject(@"DNYT.Preference.Playback.VideoZoom");
    return [stored respondsToSelector:@selector(integerValue)] ? [stored integerValue] : 0;
}

static double DNYTZoomDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return NAN;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

static void DNYTZoomSetDouble(id object, NSString *name, double value) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return;
    ((void (*)(id, SEL, double))objc_msgSend)(object, selector, value);
}

static void DNYTZoomCall(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return;
    ((void (*)(id, SEL))objc_msgSend)(object, selector);
}

static double DNYTZoomFillFactor(id controller) {
    static Ivar ivar;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Ivar found = class_getInstanceVariable(object_getClass(controller), "_snappedZoomFactor");
        const char *type = found != NULL ? ivar_getTypeEncoding(found) : NULL;
        if (type != NULL && strcmp(type, "d") == 0) ivar = found;
    });
    if (ivar == NULL) return NAN;
    return *(double *)((uint8_t *)(__bridge void *)controller + ivar_getOffset(ivar));
}

static void DNYTZoomBegin(id self, SEL _cmd, CGPoint point) {
    if (DNYTZoomMode() == 2) {
        DNYTZoomSetDouble(self, @"setMaxFreeZoomFactor:", DNYTZoomUnlimitedMax);
        DNYTZoomSetDouble(self, @"setMaxFreeZoomLimit:", DNYTZoomUnlimitedMax * 1.2);
    }
    ((void (*)(id, SEL, CGPoint))DNYTZoomOrigBegin)(self, _cmd, point);
}

static void DNYTZoomDidZoom(id self, SEL _cmd, double zoom, BOOL twoFinger) {
    // Off: pinching does nothing.
    if (DNYTZoomMode() == 3) return;
    if (zoom > 1.0 && DNYTZoomMode() == 1) {
        const double fill = DNYTZoomFillFactor(self);
        const double current = DNYTZoomDouble(self, @"videoZoomFactor");
        if (fill >= 1.0 && current > 0.0) {
            if (current >= fill) {
                zoom = 1.0;
            } else if (current * zoom > fill) {
                zoom = fill / current;
            }
        }
    }
    ((void (*)(id, SEL, double, BOOL))DNYTZoomOrigZoom)(self, _cmd, zoom, twoFinger);
}

static void DNYTZoomEnd(id self, SEL _cmd) {
    DNYTZoomReleasing = YES;
    ((void (*)(id, SEL))DNYTZoomOrigEnd)(self, _cmd);
    DNYTZoomReleasing = NO;
}

static void DNYTZoomMaxState(id self, SEL _cmd) {
    if (DNYTZoomMode() != 2 || !DNYTZoomReleasing) {
        ((void (*)(id, SEL))DNYTZoomOrigMaxState)(self, _cmd);
        return;
    }
    const double current = DNYTZoomDouble(self, @"videoZoomFactor");
    if (current <= DNYTZoomUnlimitedMax) return;
    DNYTZoomSetDouble(self, @"setVideoZoomFactor:", DNYTZoomUnlimitedMax);
    DNYTZoomSetDouble(self, @"updateRenderingViewFrameWithAnimationDuration:", 0.25);
}

static void DNYTZoomLayout(id self, SEL _cmd, int layout) {
    ((void (*)(id, SEL, int))DNYTZoomOrigLayout)(self, _cmd, layout);
    if (DNYTZoomDouble(self, @"videoZoomFactor") <= 1.001 || DNYTZoomResyncPending) return;
    DNYTZoomResyncPending = YES;
    __weak id weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTZoomResyncPending = NO;
        id strongSelf = weakSelf;
        if (strongSelf == nil) return;
        DNYTZoomCall(strongSelf, @"resetVideoFrameToOriginalState");
    });
}

void DNYTInstallVideoZoomHooks(void) {
    NSString *zoomClass = @"YTVideoFreeZoomOverlayController";
    DNYTInstallInstanceHook(zoomClass, @"freeZoomViewPinchDidBeginAtPoint:",
                              (IMP)DNYTZoomBegin, &DNYTZoomOrigBegin);
    DNYTInstallInstanceHook(zoomClass, @"freeZoomViewDidZoom:isTwoFingerZoom:",
                              (IMP)DNYTZoomDidZoom, &DNYTZoomOrigZoom);
    DNYTInstallInstanceHook(zoomClass, @"freeZoomViewPinchDidEnd",
                              (IMP)DNYTZoomEnd, &DNYTZoomOrigEnd);
    DNYTInstallInstanceHook(zoomClass, @"resetVideoFrameToMaxFreeState",
                              (IMP)DNYTZoomMaxState, &DNYTZoomOrigMaxState);
    DNYTInstallInstanceHook(zoomClass, @"freeZoomViewDidSetPlayerViewLayout:",
                              (IMP)DNYTZoomLayout, &DNYTZoomOrigLayout);
}
