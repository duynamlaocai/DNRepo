#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTQualityButtonKey = @"DNYT.Preference.Player.QualityButton";
static const void *DNYTQualityStyledAssociation = &DNYTQualityStyledAssociation;
static NSHashTable<UIButton *> *DNYTQualityButtons;
static IMP OriginalRedesignedDidSelectFormat;
static IMP OriginalOriginalDidSelectFormat;

static id DNYTQualityGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL DNYTQualityCompact(void) {
    return [DNYTPreferenceObject(@"DNYT.Preference.Player.QualityButtonStyle") integerValue] == 1;
}

static NSArray<NSString *> *DNYTQualityWords(NSString *label) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *word in [label componentsSeparatedByCharactersInSet:
             NSCharacterSet.whitespaceCharacterSet]) {
        if (word.length != 0) [words addObject:word];
    }
    return words;
}

static BOOL DNYTQualityIsPremium(NSString *label) {
    return [label rangeOfString:@"Premium" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

// Standard: "1080p60 HDR" -> "1080p60", "1080p Premium" -> "1080p+"
// Compact: "1080p60" -> "HD\n60", "2160p60 HDR" -> "4K\n60\nHDR", "1080p Premium" -> "HD+"
static NSString *DNYTShortQualityLabel(NSString *label) {
    NSArray<NSString *> *words = DNYTQualityWords(label);
    NSString *first = words.firstObject;
    if (first.length == 0) return nil;
    if (!DNYTQualityCompact()) {
        return DNYTQualityIsPremium(label) ? [first stringByAppendingString:@"+"] : first;
    }
    NSRange p = [first rangeOfString:@"p"];
    NSString *resolution = p.location == NSNotFound ? first : [first substringToIndex:p.location];
    NSString *fps = p.location == NSNotFound ? @"" : [first substringFromIndex:p.location + 1];
    NSString *name = @{@"2160": @"4K", @"1440": @"2K", @"1080": @"HD"}[resolution]
        ?: (p.location == NSNotFound ? first : [resolution stringByAppendingString:@"p"]);
    if (DNYTQualityIsPremium(label)) name = [name stringByAppendingString:@"+"];
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:name];
    if (fps.length != 0) [lines addObject:fps];
    for (NSUInteger index = 1; index < words.count && lines.count < 3; index++) {
        if (!DNYTQualityIsPremium(words[index])) [lines addObject:words[index]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// The last label from the quality switch, which keeps "Premium".
static NSString *DNYTQualityLastLabel;

// The quality of the stream that's playing right now.
static NSString *DNYTCurrentQualityLabel(UIView *overlay) {
    for (UIResponder *responder = overlay; responder != nil; responder = responder.nextResponder) {
        if (![NSStringFromClass(responder.class) isEqualToString:@"YTPlayerViewController"]) continue;
        id format = DNYTQualityGet(DNYTQualityGet(responder, @"activeVideo"), @"selectedVideoFormat");
        id label = DNYTQualityGet(format, @"qualityLabel");
        if (![label isKindOfClass:NSString.class]) return nil;
        NSString *last = DNYTQualityLastLabel;
        BOOL same = last.length != 0 &&
            [DNYTQualityWords(last).firstObject isEqualToString:DNYTQualityWords(label).firstObject];
        return same ? last : label;
    }
    return nil;
}

@interface DNYTQualityButtonTarget : NSObject
+ (instancetype)sharedTarget;
- (void)openQuality:(UIButton *)sender;
@end

@implementation DNYTQualityButtonTarget

+ (instancetype)sharedTarget {
    static DNYTQualityButtonTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        target = [DNYTQualityButtonTarget new];
    });
    return target;
}

// Opens YouTube's own quality menu, like the quality row in the settings sheet.
- (void)openQuality:(UIButton *)sender {
    SEL open = NSSelectorFromString(@"didPressVideoQuality:");
    for (UIResponder *responder = sender; responder != nil; responder = responder.nextResponder) {
        if ([responder respondsToSelector:open]) {
            ((void (*)(id, SEL, id))objc_msgSend)(responder, open, sender);
            return;
        }
    }
    DNYTDebugLog(@"quality", @"no responder for didPressVideoQuality:");
}

@end

static const void *DNYTQualityMinWidthAssociation = &DNYTQualityMinWidthAssociation;

static void DNYTStyleQualityButton(UIButton *button) {
    BOOL compact = DNYTQualityCompact();
    if (objc_getAssociatedObject(button, DNYTQualityStyledAssociation) == nil) {
        objc_setAssociatedObject(button, DNYTQualityStyledAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        button.titleLabel.adjustsFontSizeToFitWidth = NO;
        button.titleLabel.lineBreakMode = NSLineBreakByClipping;
        button.titleLabel.textAlignment = NSTextAlignmentCenter;
        // fit the text; the row used to squeeze it and cut "1080p+" to "1080"
        for (NSLayoutConstraint *constraint in button.constraints) {
            if (constraint.firstItem == button && constraint.firstAttribute == NSLayoutAttributeWidth &&
                constraint.relation == NSLayoutRelationEqual) constraint.active = NO;
        }
        NSLayoutConstraint *minimum = [button.widthAnchor constraintGreaterThanOrEqualToConstant:40.0];
        minimum.active = YES;
        objc_setAssociatedObject(button, DNYTQualityMinWidthAssociation, minimum, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    }
    button.titleLabel.font = [UIFont systemFontOfSize:compact ? 10.0 : 17.0 weight:UIFontWeightSemibold];
    button.titleLabel.numberOfLines = compact ? 3 : 1;
    NSLayoutConstraint *minimum = objc_getAssociatedObject(button, DNYTQualityMinWidthAssociation);
    minimum.constant = compact ? 24.0 : 40.0;
}

static void DNYTSetQualityTitle(UIButton *button, NSString *quality) {
    if ([quality isEqualToString:[button titleForState:UIControlStateNormal]]) return;
    [button setTitle:quality forState:UIControlStateNormal];
    [button setImage:quality.length != 0 ? nil
        : [UIImage systemImageNamed:@"slider.horizontal.3"
                  withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:21.0
                                                                                    weight:UIImageSymbolWeightMedium]]
            forState:UIControlStateNormal];
    DNYTOverlayButtonResized(button);
}

// The stream switched quality (Auto changing it, or a pick in the menu).
static void DNYTQualityDidSelectFormat(id receiver, SEL selector, id video, id format, IMP original) {
    if (original != NULL) ((void (*)(id, SEL, id, id))original)(receiver, selector, video, format);
    id label = DNYTQualityGet(format, @"qualityLabel");
    if (![label isKindOfClass:NSString.class] || !DNYTFeatureEnabled(DNYTQualityButtonKey)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTQualityLastLabel = [label copy];
        NSString *quality = DNYTShortQualityLabel(label);
        for (UIButton *button in DNYTQualityButtons.allObjects) {
            if (!button.hidden && button.window != nil) {
                DNYTStyleQualityButton(button);
                DNYTSetQualityTitle(button, quality);
            }
        }
    });
}

static void DNYTRedesignedDidSelectFormat(id receiver, SEL selector, id video, id format) {
    DNYTQualityDidSelectFormat(receiver, selector, video, format, OriginalRedesignedDidSelectFormat);
}

static void DNYTOriginalDidSelectFormat(id receiver, SEL selector, id video, id format) {
    DNYTQualityDidSelectFormat(receiver, selector, video, format, OriginalOriginalDidSelectFormat);
}

// YouTube keeps its quality sheet in _actionSheetController and only clears it when a row is
// picked. Closed any other way (Cancel, tapping outside, swiping down) it stays set, and
// shouldDisplayActionSheet then says no forever: the quality menu never opens again.
static IMP OriginalOriginalShowMenu;
static IMP OriginalRedesignedShowMenu;

static BOOL DNYTAnySheetShowing(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            for (UIViewController *top = window.rootViewController.presentedViewController; top != nil;
                 top = top.presentedViewController) {
                if (!top.isBeingDismissed && [NSStringFromClass(top.class) containsString:@"Sheet"]) return YES;
            }
        }
    }
    return NO;
}

static void DNYTClearStaleQualitySheet(id receiver) {
    Ivar ivar = class_getInstanceVariable(object_getClass(receiver), "_actionSheetController");
    if (ivar == NULL || object_getIvar(receiver, ivar) == nil || DNYTAnySheetShowing()) return;
    object_setIvar(receiver, ivar, nil);
    DNYTDebugLog(@"quality", @"cleared a quality sheet that was already closed");
}

static void DNYTOriginalShowMenu(id receiver, SEL selector, UIView *view) {
    DNYTClearStaleQualitySheet(receiver);
    if (OriginalOriginalShowMenu != NULL) ((void (*)(id, SEL, id))OriginalOriginalShowMenu)(receiver, selector, view);
}

static void DNYTRedesignedShowMenu(id receiver, SEL selector, UIView *view) {
    DNYTClearStaleQualitySheet(receiver);
    if (OriginalRedesignedShowMenu != NULL) ((void (*)(id, SEL, id))OriginalRedesignedShowMenu)(receiver, selector, view);
}

void DNYTInstallQualityButtonHooks(void) {
    DNYTInstallInstanceHook(@"YTVideoQualitySwitchOriginalController", @"showMenuFromView:",
                              (IMP)DNYTOriginalShowMenu, &OriginalOriginalShowMenu);
    DNYTInstallInstanceHook(@"YTVideoQualitySwitchRedesignedController", @"showMenuFromView:",
                              (IMP)DNYTRedesignedShowMenu, &OriginalRedesignedShowMenu);
    DNYTQualityButtons = [NSHashTable weakObjectsHashTable];
    DNYTInstallInstanceHook(@"YTVideoQualitySwitchRedesignedController", @"singleVideo:didSelectVideoFormat:",
                              (IMP)DNYTRedesignedDidSelectFormat, &OriginalRedesignedDidSelectFormat);
    DNYTInstallInstanceHook(@"YTVideoQualitySwitchOriginalController", @"singleVideo:didSelectVideoFormat:",
                              (IMP)DNYTOriginalDidSelectFormat, &OriginalOriginalDidSelectFormat);
    DNYTRegisterOverlayConfigurator(@"quality", ^(UIView *overlay, UIStackView *stack) {
        UIButton *button = DNYTOverlayButton(stack, @"DNYT Quality", @"slider.horizontal.3",
                                               DNYTQualityButtonTarget.sharedTarget,
                                               @selector(openQuality:));
        button.hidden = !DNYTFeatureEnabled(DNYTQualityButtonKey);
        if (button.hidden) return;
        DNYTStyleQualityButton(button);
        [DNYTQualityButtons addObject:button];
        // shows the icon until the stream has a quality
        NSString *label = DNYTCurrentQualityLabel(overlay);
        DNYTSetQualityTitle(button, label != nil ? DNYTShortQualityLabel(label) : nil);
    });
}
