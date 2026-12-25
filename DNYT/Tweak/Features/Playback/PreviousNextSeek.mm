#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Previous and next skip back and forward instead of changing video.
static NSString *const DNYTPreviousNextSeekKey = @"DNYT.Preference.Overlay.PreviousNextSeek";
static const void *DNYTSeekOriginalImageAssociation = &DNYTSeekOriginalImageAssociation;
static const void *DNYTSeekAppliedImageAssociation = &DNYTSeekAppliedImageAssociation;
static NSMutableDictionary<NSString *, NSValue *> *DNYTSeekOriginals;

NSInteger DNYTPreviousNextSeekSeconds(void) {
    if (!DNYTMasterEnabled()) return 0;
    const NSInteger seconds = [DNYTPreferenceObject(DNYTPreviousNextSeekKey) integerValue];
    return seconds == 5 || seconds == 10 || seconds == 15 || seconds == 30 ? seconds : 0;
}

static id DNYTSeekGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static double DNYTSeekDouble(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return 0.0;
    return ((double (*)(id, SEL))objc_msgSend)(object, selector);
}

// The player behind an overlay view controller or overlay view.
static id DNYTSeekPlayer(id receiver) {
    for (id candidate = receiver; candidate != nil;) {
        if ([NSStringFromClass([candidate class]) isEqualToString:@"YTPlayerViewController"]) return candidate;
        id parent = DNYTSeekGet(candidate, @"parentViewController");
        if (parent == nil && [candidate isKindOfClass:UIResponder.class]) parent = [candidate nextResponder];
        candidate = parent;
    }
    return nil;
}

static void DNYTSeekBy(id receiver, NSInteger direction) {
    id player = DNYTSeekPlayer(receiver);
    SEL seek = NSSelectorFromString(@"seekToTime:");
    if (![player respondsToSelector:seek]) {
        DNYTDebugLog(@"prevnext", @"no player for %@", NSStringFromClass([receiver class]));
        return;
    }
    const double total = DNYTSeekDouble(player, @"currentVideoTotalMediaTime");
    double time = DNYTSeekDouble(player, @"currentVideoMediaTime") +
        (double)(direction * DNYTPreviousNextSeekSeconds());
    time = MAX(0.0, total > 1.0 ? MIN(total - 0.5, time) : time);
    ((void (*)(id, SEL, double))objc_msgSend)(player, seek, time);
    DNYTDebugLog(@"prevnext", @"seek %+ld to %.1f", (long)(direction * DNYTPreviousNextSeekSeconds()), time);
}

static IMP DNYTSeekOriginal(id receiver, SEL selector) {
    for (Class cls = [receiver class]; cls != Nil; cls = class_getSuperclass(cls)) {
        NSValue *value = DNYTSeekOriginals[[NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(selector)]];
        if (value != nil) return (IMP)value.pointerValue;
    }
    return NULL;
}

static void DNYTSeekPressed(id receiver, SEL selector, NSInteger direction, id argument, BOOL takesArgument) {
    if (DNYTPreviousNextSeekSeconds() > 0) {
        DNYTSeekBy(receiver, direction);
        return;
    }
    IMP original = DNYTSeekOriginal(receiver, selector);
    if (original == NULL) return;
    if (takesArgument) ((void (*)(id, SEL, id))original)(receiver, selector, argument);
    else ((void (*)(id, SEL))original)(receiver, selector);
}

static void DNYTSeekPreviousArg(id receiver, SEL selector, id argument) {
    DNYTSeekPressed(receiver, selector, -1, argument, YES);
}

static void DNYTSeekNextArg(id receiver, SEL selector, id argument) {
    DNYTSeekPressed(receiver, selector, 1, argument, YES);
}

static void DNYTSeekPrevious(id receiver, SEL selector) {
    DNYTSeekPressed(receiver, selector, -1, nil, NO);
}

static void DNYTSeekNext(id receiver, SEL selector) {
    DNYTSeekPressed(receiver, selector, 1, nil, NO);
}

static UIButton *DNYTSeekButtonIn(UIView *view) {
    if ([view isKindOfClass:UIButton.class]) return (UIButton *)view;
    for (UIView *subview in view.subviews) {
        UIButton *button = DNYTSeekButtonIn(subview);
        if (button != nil) return button;
    }
    return nil;
}

// gobackward.10 / goforward.10 while seeking, YouTube's own icons otherwise.
// YouTube can set its icon again at any time, so compare what is shown.
static void DNYTSeekStyleButton(UIView *container, BOOL forward) {
    UIButton *button = DNYTSeekButtonIn(container);
    if (button == nil) return;
    const NSInteger seconds = DNYTPreviousNextSeekSeconds();
    UIImage *current = [button imageForState:UIControlStateNormal];
    UIImage *applied = objc_getAssociatedObject(button, DNYTSeekAppliedImageAssociation);
    if (seconds == 0) {
        UIImage *saved = objc_getAssociatedObject(button, DNYTSeekOriginalImageAssociation);
        if (applied != nil && current == applied && saved != nil) {
            [button setImage:saved forState:UIControlStateNormal];
        }
        objc_setAssociatedObject(button, DNYTSeekOriginalImageAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(button, DNYTSeekAppliedImageAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    NSString *symbol = [NSString stringWithFormat:@"%@.%ld", forward ? @"goforward" : @"gobackward", (long)seconds];
    if (applied != nil && current == applied && [applied.accessibilityIdentifier isEqualToString:symbol]) return;
    if (current != nil && current != applied) {
        objc_setAssociatedObject(button, DNYTSeekOriginalImageAssociation, current, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    const CGFloat size = MAX(18.0, MIN(CGRectGetWidth(button.bounds), CGRectGetHeight(button.bounds)) * 0.5);
    UIImage *image = [[UIImage systemImageNamed:symbol withConfiguration:
        [UIImageSymbolConfiguration configurationWithPointSize:size weight:UIImageSymbolWeightSemibold]]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    if (image == nil) return;
    image.accessibilityIdentifier = symbol;
    [button setImage:image forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    objc_setAssociatedObject(button, DNYTSeekAppliedImageAssociation, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIView *DNYTSeekIvar(id owner, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), name);
    id value = ivar != NULL ? object_getIvar(owner, ivar) : nil;
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static void DNYTSeekHook(NSString *className, NSString *selector, IMP replacement) {
    IMP original = NULL;
    if (!DNYTInstallInstanceHook(className, selector, replacement, &original) || original == NULL) return;
    DNYTSeekOriginals[[NSString stringWithFormat:@"%@|%@", className, selector]] =
        [NSValue valueWithPointer:(void *)original];
    DNYTDebugLog(@"prevnext", @"hook %@ %@", className, selector);
}

void DNYTInstallPreviousNextSeekHooks(void) {
    DNYTSeekOriginals = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"YTMainAppVideoPlayerOverlayViewController", @"YTMainAppControlsOverlayView"]) {
        DNYTSeekHook(name, @"didPressPrevious:", (IMP)DNYTSeekPreviousArg);
        DNYTSeekHook(name, @"didPressNext:", (IMP)DNYTSeekNextArg);
        DNYTSeekHook(name, @"didPressPrevious", (IMP)DNYTSeekPrevious);
        DNYTSeekHook(name, @"didPressNext", (IMP)DNYTSeekNext);
    }
    DNYTRegisterOverlayConfigurator(@"prevnextseek", ^(UIView *overlay, __unused UIStackView *stack) {
        DNYTSeekStyleButton(DNYTSeekIvar(overlay, "_previousButtonView"), NO);
        DNYTSeekStyleButton(DNYTSeekIvar(overlay, "_nextButtonView"), YES);
    });
}
