#import "../../DNYT.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalControlSendAction;
static NSMutableDictionary<NSString *, NSValue *> *DNYTStatusOriginals;
static BOOL DNYTCastBypass;

static BOOL DNYTIsCastControl(UIControl *control, SEL action, id target) {
    (void)target;
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@ %@",
        NSStringFromClass(control.class),
        control.accessibilityIdentifier ?: @"",
        control.accessibilityLabel ?: @"",
        NSStringFromSelector(action)]
        lowercaseString];
    return [token containsString:@"cast"] ||
        [token containsString:@"airplay"] ||
        [token containsString:@"routebutton"] ||
        [token containsString:@"mdx"];
}

static void DNYTControlSendAction(UIControl *receiver,
                                    SEL selector,
                                    SEL action,
                                    id target,
                                    UIEvent *event) {
    if (OriginalControlSendAction == NULL) {
        return;
    }
    BOOL castControl = DNYTIsCastControl(receiver, action, target);
    if (castControl) {
        DNYTStartCastDiscovery();
    }
    if (DNYTCastBypass ||
        !DNYTFeatureEnabled(@"DNYT.Preference.Navigation.CastConfirmation") ||
        !castControl) {
        ((void (*)(id, SEL, SEL, id, id))OriginalControlSendAction)(
            receiver, selector, action, target, event
        );
        return;
    }
    __weak UIControl *weakReceiver = receiver;
    __weak id weakTarget = target;
    BOOL shown = DNYTShowYouTubeConfirmation(
        DNYTLocalized(@"Connect to a device?"),
        DNYTLocalized(@"YouTube is about to open the Cast menu."),
        DNYTLocalized(@"Continue"),
        ^{
            UIControl *strongReceiver = weakReceiver;
            if (strongReceiver == nil) {
                return;
            }
            DNYTCastBypass = YES;
            ((void (*)(id, SEL, SEL, id, id))OriginalControlSendAction)(
                strongReceiver, selector, action, weakTarget, event
            );
            DNYTCastBypass = NO;
        }
    );
    if (!shown) {
        ((void (*)(id, SEL, SEL, id, id))OriginalControlSendAction)(
            receiver, selector, action, target, event
        );
    }
}

static NSString *DNYTStatusKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP DNYTStatusOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        IMP original = (IMP)[DNYTStatusOriginals[
            DNYTStatusKey(cls, selector)] pointerValue];
        if (original != NULL) {
            return original;
        }
    }
    return NULL;
}

static BOOL DNYTPrefersStatusHidden(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.StatusBarHidden")) {
        return YES;
    }
    NSString *name = NSStringFromClass([receiver class]).lowercaseString;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.StatusBarVisible") &&
        ([name containsString:@"player"] || [name containsString:@"watch"])) {
        return NO;
    }
    IMP original = DNYTStatusOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

void DNYTInstallNavigationBehaviorHooks(void) {
    if (DNYTStatusOriginals == nil) {
        DNYTStatusOriginals = [NSMutableDictionary dictionary];
    }
    DNYTInstallInstanceHook(@"UIControl",
                              @"sendAction:to:forEvent:",
                              (IMP)DNYTControlSendAction,
                              &OriginalControlSendAction);
    for (NSString *className in @[
        @"YTAppViewController",
        @"YTWatchViewController",
        @"YTWatchLayerViewController",
        @"YTPlayerViewController",
        @"YTMainAppVideoPlayerOverlayViewController",
        @"YTShortsPlayerViewController"
    ]) {
        IMP original = NULL;
        if (DNYTInstallInstanceHook(className,
                                      @"prefersStatusBarHidden",
                                      (IMP)DNYTPrefersStatusHidden,
                                      &original) && original != NULL) {
            Class cls = NSClassFromString(className);
            DNYTStatusOriginals[DNYTStatusKey(
                cls,
                NSSelectorFromString(@"prefersStatusBarHidden")
            )] = [NSValue valueWithPointer:(const void *)original];
        }
    }
}
