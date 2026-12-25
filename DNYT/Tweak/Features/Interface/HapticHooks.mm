#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString * const DNYTHapticsDisabledKey = @"DNYT.Preference.App.HapticsDisabled";
static NSMutableDictionary<NSString *, NSValue *> *DNYTHapticOriginals;

static IMP DNYTHapticOriginal(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTHapticsDisabledKey)) return NULL;
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        NSString *key = [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(selector)];
        IMP original = (IMP)[DNYTHapticOriginals[key] pointerValue];
        if (original != NULL) return original;
    }
    return NULL;
}

static void DNYTHapticPlain(id receiver, SEL selector) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL))original)(receiver, selector);
}

static void DNYTHapticIntensity(id receiver, SEL selector, CGFloat intensity) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, CGFloat))original)(receiver, selector, intensity);
}

static void DNYTHapticLocation(id receiver, SEL selector, CGPoint location) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, CGPoint))original)(receiver, selector, location);
}

static void DNYTHapticIntensityLocation(id receiver, SEL selector, CGFloat intensity, CGPoint location) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, CGFloat, CGPoint))original)(receiver, selector, intensity, location);
    }
}

static void DNYTHapticType(id receiver, SEL selector, NSInteger type) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) ((void (*)(id, SEL, NSInteger))original)(receiver, selector, type);
}

static void DNYTHapticTypeLocation(id receiver, SEL selector, NSInteger type, CGPoint location) {
    IMP original = DNYTHapticOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, NSInteger, CGPoint))original)(receiver, selector, type, location);
    }
}

static BOOL DNYTInstallHapticHook(NSString *className, NSString *selectorName, IMP replacement) {
    IMP original = NULL;
    if (!DNYTInstallInstanceHook(className, selectorName, replacement, &original) || original == NULL) {
        return NO;
    }
    DNYTHapticOriginals[[NSString stringWithFormat:@"%@|%@", className, selectorName]] =
        [NSValue valueWithPointer:(const void *)original];
    return YES;
}

void DNYTInstallHapticHooks(void) {
    if (DNYTHapticOriginals == nil) DNYTHapticOriginals = [NSMutableDictionary dictionary];
    NSString *impact = @"UIImpactFeedbackGenerator";
    NSString *selection = @"UISelectionFeedbackGenerator";
    NSString *notification = @"UINotificationFeedbackGenerator";
    NSString *canvas = @"UICanvasFeedbackGenerator";
    BOOL impactPlain = DNYTInstallHapticHook(impact, @"impactOccurred", (IMP)DNYTHapticPlain);
    BOOL impactIntensity = DNYTInstallHapticHook(impact, @"impactOccurredWithIntensity:",
                                                   (IMP)DNYTHapticIntensity);
    BOOL impactLocation = DNYTInstallHapticHook(impact, @"impactOccurredAtLocation:",
                                                  (IMP)DNYTHapticLocation);
    BOOL impactBoth = DNYTInstallHapticHook(impact, @"impactOccurredWithIntensity:atLocation:",
                                              (IMP)DNYTHapticIntensityLocation);
    BOOL selectionPlain = DNYTInstallHapticHook(selection, @"selectionChanged", (IMP)DNYTHapticPlain);
    BOOL selectionLocation = DNYTInstallHapticHook(selection, @"selectionChangedAtLocation:",
                                                     (IMP)DNYTHapticLocation);
    BOOL notificationPlain = DNYTInstallHapticHook(notification, @"notificationOccurred:",
                                                     (IMP)DNYTHapticType);
    BOOL notificationLocation = DNYTInstallHapticHook(notification, @"notificationOccurred:atLocation:",
                                                        (IMP)DNYTHapticTypeLocation);
    BOOL canvasAlignment = DNYTInstallHapticHook(canvas, @"alignmentOccurredAtLocation:",
                                                   (IMP)DNYTHapticLocation);
    BOOL canvasPath = DNYTInstallHapticHook(canvas, @"pathCompletedAtLocation:", (IMP)DNYTHapticLocation);
    DNYTDownloadLog(@"haptics", @"hooks impact=%d/%d/%d/%d selection=%d/%d notification=%d/%d canvas=%d/%d",
                      impactPlain, impactIntensity, impactLocation, impactBoth, selectionPlain, selectionLocation,
                      notificationPlain, notificationLocation, canvasAlignment, canvasPath);
}
