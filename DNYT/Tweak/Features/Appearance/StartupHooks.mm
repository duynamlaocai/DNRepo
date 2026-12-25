#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSMutableDictionary<NSString *, NSValue *> *DNYTStartupOriginals;

static IMP DNYTStartupOriginal(id receiver, SEL selector) {
    for (Class cls = [receiver class]; cls != Nil; cls = class_getSuperclass(cls)) {
        NSString *key = [NSString stringWithFormat:@"%@|%@",
                         NSStringFromClass(cls),
                         NSStringFromSelector(selector)];
        NSValue *value = DNYTStartupOriginals[key];
        if (value == nil) continue;
        IMP implementation = NULL;
        [value getValue:&implementation];
        return implementation;
    }
    return NULL;
}

static void DNYTStartupBlacken(UIView *view) {
    if (view == nil) return;
    UIColor *background = view.backgroundColor;
    if (background != nil && CGColorGetAlpha(background.CGColor) > 0.01) {
        view.backgroundColor = UIColor.blackColor;
    }
    for (UIView *child in view.subviews) {
        DNYTStartupBlacken(child);
    }
}

static void DNYTStartupViewDidLoad(UIViewController *receiver,
                                     SEL selector) {
    IMP original = DNYTStartupOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL))original)(receiver, selector);
    }
    if (DNYTOLEDActive(receiver.traitCollection)) {
        receiver.view.backgroundColor = UIColor.blackColor;
        DNYTStartupBlacken(receiver.view);
        receiver.view.window.backgroundColor = UIColor.blackColor;
    }
}

static void DNYTFinishStartup(UIViewController *receiver) {
    SEL delegateSelector = NSSelectorFromString(@"delegate");
    id delegate = [receiver respondsToSelector:delegateSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, delegateSelector)
        : nil;
    SEL completionSelector = NSSelectorFromString(@"startupAnimationDidComplete");
    if ([delegate respondsToSelector:completionSelector]) {
        ((void (*)(id, SEL))objc_msgSend)(delegate, completionSelector);
        return;
    }
    SEL forceSelector =
        NSSelectorFromString(@"forceDismissStartupAnimationAnimated:");
    if ([delegate respondsToSelector:forceSelector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(delegate, forceSelector, NO);
        return;
    }
    [receiver dismissViewControllerAnimated:NO completion:nil];
}

static void DNYTStartupViewDidAppear(UIViewController *receiver,
                                       SEL selector,
                                       BOOL animated) {
    IMP original = DNYTStartupOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, BOOL))original)(receiver, selector, animated);
    }
    if (DNYTOLEDActive(receiver.traitCollection)) {
        receiver.view.backgroundColor = UIColor.blackColor;
        DNYTStartupBlacken(receiver.view);
        receiver.view.window.backgroundColor = UIColor.blackColor;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Appearance.LaunchAnimationDisabled")) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTFinishStartup(receiver);
        });
    }
}

static void DNYTInstallStartupHook(NSString *className,
                                     NSString *selectorName,
                                     IMP replacement) {
    IMP original = NULL;
    if (!DNYTInstallInstanceHook(className, selectorName,
                                   replacement, &original) ||
        original == NULL || original == replacement) {
        return;
    }
    DNYTStartupOriginals[
        [NSString stringWithFormat:@"%@|%@", className, selectorName]
    ] = [NSValue value:&original withObjCType:@encode(IMP)];
}

void DNYTInstallStartupHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        DNYTStartupOriginals = [NSMutableDictionary dictionary];
    });

    for (NSString *className in @[
        @"YTStartupAnimationViewController",
        @"YTRiveStartupAnimationViewController"
    ]) {
        DNYTInstallStartupHook(className, @"viewDidLoad",
                                 (IMP)DNYTStartupViewDidLoad);
        DNYTInstallStartupHook(className, @"viewDidAppear:",
                                 (IMP)DNYTStartupViewDidAppear);
    }
}
