#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalTopMoveToWindow;
static IMP OriginalTopMoveToSuperview;
static IMP OriginalTopLayout;
static IMP OriginalTopPointInside;
static IMP OriginalTopDidAddSubview;
static IMP OriginalTopSetFrame;
static IMP OriginalHeaderLayout;
static IMP OriginalMultiSearchLayout;
static IMP OriginalSettingsLayout;
static IMP OriginalNavigationBarLayout;
static IMP OriginalSetHidesShared;
static IMP OriginalSetLeftItems;
static IMP OriginalSetRightItems;
static IMP OriginalSetLeftItem;
static IMP OriginalSetRightItem;
static IMP OriginalMultiSearchMoveToWindow;
static IMP OriginalHeaderMoveToWindow;

static const void *DNYTTopGlassAssociation = &DNYTTopGlassAssociation;
static const void *DNYTSearchBoxGlassAssociation = &DNYTSearchBoxGlassAssociation;
static const void *DNYTSearchBarGlassAssociation = &DNYTSearchBarGlassAssociation;
static const void *DNYTSearchBackGlassAssociation = &DNYTSearchBackGlassAssociation;
static const void *DNYTHeaderGlassAssociation = &DNYTHeaderGlassAssociation;
static const void *DNYTHeaderTouchedAssociation = &DNYTHeaderTouchedAssociation;
static const void *DNYTSettingsTouchedAssociation = &DNYTSettingsTouchedAssociation;
static const void *DNYTPillGlassAssociation = &DNYTPillGlassAssociation;
static const void *DNYTLeftGlassAssociation = &DNYTLeftGlassAssociation;
static const void *DNYTLeftRestGlassAssociation = &DNYTLeftRestGlassAssociation;
static const void *DNYTWrapGlassAssociation = &DNYTWrapGlassAssociation;
static const void *DNYTSideGlassAssociation = &DNYTSideGlassAssociation;
static const void *DNYTSideButtonsAssociation = &DNYTSideButtonsAssociation;




static BOOL DNYTGlassChromeEnabled(void) {
    return DNYTLiquidGlassAvailable() && DNYTFeatureEnabled(@"DNYT.Preference.Glass.TopBar");
}

// Top Bar Buttons: Grouped (1, and YES from before it was a picker) is one pill around the
// buttons, Individual (2) gives each button its own glass circle.
static BOOL DNYTGlassChromeSeparate(void) {
    return DNYTGlassChromeEnabled() &&
        [DNYTPreferenceObject(@"DNYT.Preference.Glass.TopBar") integerValue] == 2;
}

static UIVisualEffectView *DNYTChromeGlass(UIView *owner, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(owner, key);
    if (glass != nil) return glass;
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
        : [effectClass new];
    glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.backgroundColor = UIColor.clearColor;
    glass.clipsToBounds = YES;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    objc_setAssociatedObject(owner, key, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return glass;
}

static const void *DNYTTouchesMovedAssociation = &DNYTTouchesMovedAssociation;


static void DNYTRemoveChromeGlass(UIView *owner, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(owner, key);
    [glass removeFromSuperview];
}

static void DNYTPlaceBehind(UIVisualEffectView *glass, UIView *view, CGRect frame) {
    UIView *host = view.superview;
    if (host == nil) return;
    if (glass.superview != host) {
        [glass removeFromSuperview];
        [host insertSubview:glass belowSubview:view];
    } else {
        NSUInteger glassIndex = [host.subviews indexOfObjectIdenticalTo:glass];
        NSUInteger viewIndex = [host.subviews indexOfObjectIdenticalTo:view];
        if (glassIndex == NSNotFound || viewIndex == NSNotFound || glassIndex + 1 != viewIndex) {
            [host insertSubview:glass belowSubview:view];
        }
    }
    glass.frame = frame;
    glass.layer.cornerRadius = MIN(CGRectGetHeight(frame) * 0.5, 24.0);
}

static void DNYTCollectControls(UIView *view, NSMutableArray<UIView *> *controls) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIControl.class]) {
            [controls addObject:subview];
            continue;
        }
        DNYTCollectControls(subview, controls);
    }
}

@interface DNYTTapProbe : NSObject
+ (instancetype)shared;
@end

@implementation DNYTTapProbe
+ (instancetype)shared {
    static DNYTTapProbe *probe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ probe = [DNYTTapProbe new]; });
    return probe;
}
- (void)forward:(UITapGestureRecognizer *)recognizer {
    UIView *glass = recognizer.view;
    UIControl *control = (UIControl *)glass.superview;
    if (![control isKindOfClass:UIControl.class] || !control.enabled) {
        return;
    }
    [control sendActionsForControlEvents:UIControlEventTouchUpInside];
}

@end

static BOOL DNYTNativeButtons(void) {
    id value = DNYTPreferenceObject(@"DNYT.Preference.Glass.NativeButtons");
    return value == nil || [value boolValue];
}

static void DNYTRestoreButtonsForKey(UIView *container, const void *key) {
    UIVisualEffectView *glass = objc_getAssociatedObject(container, key);
    if (glass.superview != container) return;
    for (UIView *subview in glass.contentView.subviews.copy) {
        // DNYT's copy only lives in the glass; the original shows again.
        if (subview.tag == 0x59544B51) {
            [subview removeFromSuperview];
            continue;
        }
        [container addSubview:subview];
    }
}

static void DNYTRestoreButtons(UIView *container) {
    DNYTRestoreButtonsForKey(container, DNYTTopGlassAssociation);
}

static void DNYTQuietButtonsIn(UIView *view);

static CGFloat DNYTResultsSearchHeight(UIView *container) {
    UIView *header = container.superview;
    while (header != nil && ![NSStringFromClass(header.class) isEqualToString:@"YTHeaderView"]) header = header.superview;
    if (header == nil) return 0.0;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:header];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 200) {
        UIView *node = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([NSStringFromClass(node.class) isEqualToString:@"YTSearchBarView"]) {
            return node.hidden || node.window == nil ? 0.0 : CGRectGetHeight(node.bounds);
        }
        [queue addObjectsFromArray:node.subviews];
    }
    return 0.0;
}

// DNYT's own top bar button (the playlist download) lives next to
// YouTube's row; the row's glass pill stretches over it so they share one pill.
static UIView *DNYTTopGlassCompanion(UIView *container) {
    for (UIView *sibling in container.superview.subviews) {
        if (sibling == container || sibling.hidden || sibling.alpha <= 0.01) continue;
        if (sibling.tag == 0x59544B50 || [sibling viewWithTag:0x59544B50] != nil) return sibling;
    }
    return nil;
}

// YouTube's buttons sit inside the glass, so they stretch and move with it.
// DNYT's button belongs to another bar, so a copy of it goes inside the
// glass and the original stays as an invisible placeholder for the layout.
static const void *DNYTCompanionMirrorAssociation = &DNYTCompanionMirrorAssociation;

static void DNYTMirrorCompanion(UIView *companion, UIVisualEffectView *glass) {
    UIButton *source = companion.tag == 0x59544B50 && [companion isKindOfClass:UIButton.class]
        ? (UIButton *)companion : (UIButton *)[companion viewWithTag:0x59544B50];
    if (![source isKindOfClass:UIButton.class]) return;
    UIButton *mirror = objc_getAssociatedObject(companion, DNYTCompanionMirrorAssociation);
    if (mirror == nil) {
        mirror = [UIButton buttonWithType:UIButtonTypeSystem];
        mirror.tag = 0x59544B51;
        for (id target in source.allTargets) {
            for (NSString *action in [source actionsForTarget:target
                                              forControlEvent:UIControlEventTouchUpInside]) {
                [mirror addTarget:target action:NSSelectorFromString(action)
                 forControlEvents:UIControlEventTouchUpInside];
            }
        }
        objc_setAssociatedObject(companion, DNYTCompanionMirrorAssociation, mirror,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    mirror.accessibilityLabel = source.accessibilityLabel;
    mirror.tintColor = source.tintColor;
    [mirror setImage:[source imageForState:UIControlStateNormal] forState:UIControlStateNormal];
    if (mirror.superview != glass.contentView) [glass.contentView addSubview:mirror];
    mirror.frame = [companion convertRect:companion.bounds toView:glass.contentView];
    source.alpha = 0.0;
    companion.userInteractionEnabled = NO;
    source.userInteractionEnabled = NO;
}

// Individual: a glass circle (a capsule for wider ones, like Accounts) around each button.
// The button sits inside its glass, so both stretch together when it's pressed.
static const void *DNYTSeparateGlassAssociation = &DNYTSeparateGlassAssociation;
static const NSInteger DNYTSeparateGlassTag = 0x59544B53;

static NSMapTable<UIView *, UIVisualEffectView *> *DNYTSeparateGlasses(UIView *container, BOOL create) {
    NSMapTable *table = objc_getAssociatedObject(container, DNYTSeparateGlassAssociation);
    if (table == nil && create) {
        table = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(container, DNYTSeparateGlassAssociation, table, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return table;
}

// Takes the glass away and puts its button back where it was.
static void DNYTUnwrapSeparateGlass(UIView *glassView) {
    UIVisualEffectView *glass = (UIVisualEffectView *)glassView;
    UIView *host = glass.superview;
    for (UIView *item in glass.contentView.subviews.copy) {
        CGRect frame = item.frame;
        if (host != nil) [host insertSubview:item aboveSubview:glass];
        else [item removeFromSuperview];
        item.frame = frame;
    }
    [glass removeFromSuperview];
}

static void DNYTRemoveSeparateGlass(UIView *container) {
    if (container == nil) return;
    for (UIView *subview in container.subviews.copy) {
        if (subview.tag == DNYTSeparateGlassTag && [subview isKindOfClass:UIVisualEffectView.class]) {
            DNYTUnwrapSeparateGlass(subview);
        }
    }
    [DNYTSeparateGlasses(container, NO) removeAllObjects];
}

static void DNYTPlaceSeparateGlass(UIView *owner, UIView *item) {
    NSMapTable<UIView *, UIVisualEffectView *> *table = DNYTSeparateGlasses(owner, YES);
    UIVisualEffectView *glass = [table objectForKey:item];
    if (glass == nil) {
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
        UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
            ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
            : [effectClass new];
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactive, YES);
        }
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.clipsToBounds = NO;
        glass.tag = DNYTSeparateGlassTag;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        [table setObject:glass forKey:item];
    }
    // The content keeps the row's coordinates, so YouTube can keep placing its buttons as usual.
    const CGRect frame = item.frame;
    if (glass.superview != owner) [owner addSubview:glass];
    if (item.superview != glass.contentView) {
        [glass.contentView addSubview:item];
        item.frame = frame;
    }
    // As tall as the bar's buttons usually are, centered on the button; wider ones keep their width.
    const CGFloat side = MIN(MAX(CGRectGetHeight(frame), 36.0), 44.0);
    const CGFloat width = MAX(side, CGRectGetWidth(frame) > side + 8.0 ? CGRectGetWidth(frame) : side);
    const CGRect target = CGRectMake(CGRectGetMidX(frame) - width * 0.5, CGRectGetMidY(frame) - side * 0.5,
                                     width, side);
    if (!CGRectEqualToRect(glass.frame, target)) glass.frame = target;
    glass.layer.cornerRadius = side * 0.5;
    CGRect content = glass.contentView.bounds;
    if (!CGPointEqualToPoint(content.origin, target.origin)) {
        content.origin = target.origin;
        glass.contentView.bounds = content;
    }
    DNYTQuietButtonsIn(glass.contentView);
}

static void DNYTApplySeparateGlass(UIView *container) {
    NSMapTable<UIView *, UIVisualEffectView *> *table = DNYTSeparateGlasses(container, YES);
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    for (UIView *subview in container.subviews) {
        const BOOL ours = subview.tag == DNYTSeparateGlassTag && [subview isKindOfClass:UIVisualEffectView.class];
        for (UIView *item in ours ? ((UIVisualEffectView *)subview).contentView.subviews : @[subview]) {
            if (item.tag == 0x59544B51 || item.hidden || item.alpha <= 0.01 || CGRectIsEmpty(item.bounds)) continue;
            [items addObject:item];
        }
    }
    // Glass left behind by a button that's gone or hidden.
    for (UIView *item in table.keyEnumerator.allObjects) {
        if (![items containsObject:item]) {
            DNYTUnwrapSeparateGlass([table objectForKey:item]);
            [table removeObjectForKey:item];
        }
    }
    for (UIView *item in items) DNYTPlaceSeparateGlass(container, item);
    // Glass whose button was freed.
    for (UIView *subview in container.subviews.copy) {
        if (subview.tag == DNYTSeparateGlassTag && [subview isKindOfClass:UIVisualEffectView.class] &&
            ((UIVisualEffectView *)subview).contentView.subviews.count == 0) {
            [subview removeFromSuperview];
        }
    }
    container.backgroundColor = UIColor.clearColor;
}

static void DNYTApplyNativeGlass(UIView *container, const void *key) {
    if (DNYTGlassChromeSeparate()) {
        // Coming from Pill: put the buttons back out of its glass first.
        DNYTRestoreButtonsForKey(container, key);
        DNYTRemoveChromeGlass(container, key);
        DNYTApplySeparateGlass(container);
        // DNYT's own button next to the row gets one too.
        UIView *companion = key == DNYTTopGlassAssociation ? DNYTTopGlassCompanion(container) : nil;
        if (companion != nil) {
            UIView *source = companion.tag == 0x59544B50 ? companion : [companion viewWithTag:0x59544B50];
            if (source != nil) {
                source.alpha = 1.0;
                source.userInteractionEnabled = YES;
                companion.userInteractionEnabled = YES;
                DNYTPlaceSeparateGlass(companion == source ? companion.superview : companion, source);
            }
        }
        return;
    }
    DNYTRemoveSeparateGlass(container);
    if (key == DNYTTopGlassAssociation) DNYTRemoveSeparateGlass(DNYTTopGlassCompanion(container));
    UIVisualEffectView *glass = DNYTChromeGlass(container, key);
    if (glass.superview != container) {
        [glass removeFromSuperview];
        UIVisualEffect *effect = glass.effect;
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            glass.effect = copy;
        }
        [container insertSubview:glass atIndex:0];
    }
    glass.userInteractionEnabled = YES;
    glass.clipsToBounds = NO;
    CGRect target = container.bounds;
    CGFloat compact = DNYTResultsSearchHeight(container);
    if (compact > 20.0 && compact < CGRectGetHeight(target) - 1.0) {
        CGFloat inset = (CGRectGetHeight(target) - compact) * 0.5;
        target = CGRectInset(target, inset, inset);
    }
    UIView *companion = key == DNYTTopGlassAssociation ? DNYTTopGlassCompanion(container) : nil;
    if (companion != nil) {
        CGRect extra = [companion convertRect:companion.bounds toView:container];
        CGFloat minX = MIN(CGRectGetMinX(target), CGRectGetMinX(extra));
        CGFloat maxX = MAX(CGRectGetMaxX(target), CGRectGetMaxX(extra));
        target = CGRectMake(minX, CGRectGetMinY(target), maxX - minX, CGRectGetHeight(target));
    }
    for (UIView *subview in container.subviews.copy) {
        if (subview == glass) continue;
        CGRect frame = subview.frame;
        [glass.contentView addSubview:subview];
        subview.frame = frame;
    }
    glass.frame = target;
    glass.layer.cornerRadius = CGRectGetHeight(target) * 0.5;
    CGRect content = glass.contentView.bounds;
    if (!CGPointEqualToPoint(content.origin, target.origin)) {
        content.origin = target.origin;
        glass.contentView.bounds = content;
    }
    CGFloat rowHeight = CGRectGetHeight(container.bounds);
    for (UIView *subview in glass.contentView.subviews) {
        CGRect frame = subview.frame;
        CGFloat centeredY = (rowHeight - CGRectGetHeight(frame)) * 0.5;
        if (CGRectGetHeight(frame) < rowHeight && fabs(CGRectGetMinY(frame) - centeredY) > 0.5) {
            frame.origin.y = centeredY;
            subview.frame = frame;
        }
    }
    container.backgroundColor = UIColor.clearColor;
    if (companion != nil) DNYTMirrorCompanion(companion, glass);
    DNYTQuietButtonsIn(glass.contentView);
}

static void DNYTApplyNativeTopGlass(UIView *container) {
    DNYTApplyNativeGlass(container, DNYTTopGlassAssociation);
}

UIView *DNYTMakeSettingsGlass(void) {
    if (!DNYTLiquidGlassAvailable() || !DNYTTabBarOwnGlass()) return nil;
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0)
        : [effectClass new];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:effect];
    glass.userInteractionEnabled = NO;
    glass.clipsToBounds = YES;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return glass;
}

void DNYTApplyTopNavigationGlass(UIView *container) {
    if (!DNYTGlassChromeEnabled() || container.window == nil || container.superview == nil ||
        CGRectIsEmpty(container.bounds)) {
        DNYTRestoreButtons(container);
        DNYTRemoveChromeGlass(container, DNYTTopGlassAssociation);
        DNYTRemoveSeparateGlass(container);
        DNYTRemoveSeparateGlass(DNYTTopGlassCompanion(container));
        return;
    }
    NSMutableArray<UIView *> *controls = [NSMutableArray array];
    DNYTCollectControls(container, controls);
    CGRect area = controls.count != 0 ? container.bounds : CGRectNull;
    if (CGRectIsNull(area)) {
        DNYTRemoveChromeGlass(container, DNYTTopGlassAssociation);
        return;
    }
    if (DNYTNativeButtons()) {
        DNYTApplyNativeTopGlass(container);
        return;
    }
    area = CGRectInset(area, -6.0, -4.0);
    area = CGRectIntersection(area, container.bounds);
    CGFloat height = MAX(44.0, CGRectGetHeight(area));
    CGFloat width = MAX(height, CGRectGetWidth(area));
    CGRect local = CGRectMake(CGRectGetMidX(area) - width * 0.5, CGRectGetMidY(area) - height * 0.5,
                              width, height);
    UIVisualEffectView *glass = DNYTChromeGlass(container, DNYTTopGlassAssociation);
    if (CGAffineTransformIsIdentity(glass.transform)) {
        DNYTPlaceBehind(glass, container, [container convertRect:local toView:container.superview]);
    }
    UIView *screen = container.superview;
    while (screen != nil && ![screen.nextResponder isKindOfClass:UIViewController.class]) screen = screen.superview;
    container.backgroundColor = UIColor.clearColor;
}












static void DNYTPlaceCircle(UIView *owner, const void *key, UIView *button, UIView *host) {
    UIVisualEffectView *glass = DNYTChromeGlass(owner, key);
    if (glass.superview != host) {
        [glass removeFromSuperview];
        UIView *branch = button;
        while (branch.superview != nil && branch.superview != host) branch = branch.superview;
        if (branch.superview == host) [host insertSubview:glass belowSubview:branch];
        else [host insertSubview:glass atIndex:0];
    }
    CGRect buttonFrame = [button convertRect:button.bounds toView:host];
    CGFloat side = 36.0;
    CGRect frame = CGRectMake(CGRectGetMidX(buttonFrame) - side * 0.5,
                              CGRectGetMidY(buttonFrame) - side * 0.5, side, side);
    if (host == owner) {
        CGRect safe = UIEdgeInsetsInsetRect(host.bounds, host.safeAreaInsets);
        if (!CGRectIsEmpty(safe) && CGRectGetMinY(frame) < CGRectGetMinY(safe)) {
            frame.origin.y = CGRectGetMinY(safe);
        }
    }
    glass.hidden = NO;
    if (CGAffineTransformIsIdentity(glass.transform)) {
        glass.frame = frame;
        glass.layer.cornerRadius = side * 0.5;
    }
    if (button.superview == host) [host insertSubview:glass belowSubview:button];
}




static BOOL DNYTButtonHasContent(UIButton *button) {
    if (button.hidden || button.alpha <= 0.01) return NO;
    if (button.currentImage != nil || button.currentTitle.length != 0 || button.currentBackgroundImage != nil) {
        return YES;
    }
    for (UIView *subview in button.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIImageView.class]) {
            if (((UIImageView *)subview).image != nil) return YES;
            continue;
        }
        if ([subview isKindOfClass:UILabel.class]) {
            if (((UILabel *)subview).text.length != 0) return YES;
            continue;
        }
        return YES;
    }
    return NO;
}

static void DNYTCollectHeaderButtons(UIView *view, NSMutableArray<UIButton *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        CGSize size = subview.bounds.size;
        if ([subview isKindOfClass:UIButton.class] && size.width <= 64.0 && size.height <= 64.0 &&
            DNYTButtonHasContent((UIButton *)subview)) {
            [buttons addObject:(UIButton *)subview];
            continue;
        }
        DNYTCollectHeaderButtons(subview, buttons);
    }
}

// A pushed page's left row holds a back button and, on You, the Accounts pill. One glass
// around both drew the pill inside a wider pill, so each gets its own glass, the way iOS
// separates bar items.
static UIVisualEffectView *DNYTInteractiveRowGlass(UIView *row, const void *key) {
    UIVisualEffectView *glass = DNYTChromeGlass(row, key);
    if (glass.superview != row) {
        [glass removeFromSuperview];
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([glass.effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [glass.effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            glass.effect = copy;
        }
        [row insertSubview:glass atIndex:0];
    }
    glass.userInteractionEnabled = YES;
    glass.clipsToBounds = NO;
    return glass;
}

static void DNYTFitRowGlass(UIVisualEffectView *glass, NSArray<UIView *> *items) {
    CGRect target = CGRectNull;
    for (UIView *item in items) {
        if (item.superview != glass.contentView) {
            CGRect frame = [item.superview convertRect:item.frame toView:glass.superview];
            [glass.contentView addSubview:item];
            item.frame = frame;
        }
        target = CGRectUnion(target, item.frame);
    }
    if (CGRectIsNull(target)) return;
    glass.frame = target;
    glass.layer.cornerRadius = CGRectGetHeight(target) * 0.5;
    CGRect content = glass.contentView.bounds;
    content.origin = target.origin;
    glass.contentView.bounds = content;
    DNYTQuietButtonsIn(glass.contentView);
}

// YES when the row was split; NO leaves it to the single glass.
static BOOL DNYTApplySplitLeftGlass(UIView *row) {
    UIVisualEffectView *first = objc_getAssociatedObject(row, DNYTLeftGlassAssociation);
    UIVisualEffectView *rest = objc_getAssociatedObject(row, DNYTLeftRestGlassAssociation);
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    for (UIView *host in @[row, first.contentView ?: row, rest.contentView ?: row]) {
        if (host == row && [items count] != 0) continue;
        for (UIView *subview in host.subviews) {
            if (subview == first || subview == rest || subview.tag == 0x59544B51) continue;
            if (![items containsObject:subview]) [items addObject:subview];
        }
    }
    UIView *back = nil;
    NSMutableArray<UIView *> *others = [NSMutableArray array];
    for (UIView *item in items) {
        if (item.hidden || item.alpha <= 0.01 || CGRectIsEmpty(item.bounds)) continue;
        if (back == nil && [item.accessibilityIdentifier containsString:@"back.button"]) back = item;
        else [others addObject:item];
    }
    if (back == nil || others.count == 0) {
        // Not a back button plus more: put the second glass's items back for the single glass.
        if (rest.superview == row) {
            for (UIView *subview in rest.contentView.subviews.copy) {
                CGRect frame = [rest.contentView convertRect:subview.frame toView:row];
                [row addSubview:subview];
                subview.frame = frame;
            }
            [rest removeFromSuperview];
        }
        return NO;
    }
    DNYTFitRowGlass(DNYTInteractiveRowGlass(row, DNYTLeftGlassAssociation), @[back]);
    DNYTFitRowGlass(DNYTInteractiveRowGlass(row, DNYTLeftRestGlassAssociation), others);
    row.backgroundColor = UIColor.clearColor;
    return YES;
}

static void DNYTUpdateHeader(UIView *header) {
    UIVisualEffectView *existing = objc_getAssociatedObject(header, DNYTHeaderGlassAssociation);
    if (!DNYTGlassChromeEnabled() || header.window == nil || CGRectIsEmpty(header.bounds)) {
        if (objc_getAssociatedObject(header, DNYTHeaderTouchedAssociation) == nil) return;
        objc_setAssociatedObject(header, DNYTHeaderTouchedAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [existing removeFromSuperview];
        NSMutableArray<UIView *> *rows = [NSMutableArray array];
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:header];
        while (queue.count != 0) {
            UIView *node = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([NSStringFromClass(node.class) isEqualToString:@"YTLeftNavigationButtons"]) [rows addObject:node];
            else [queue addObjectsFromArray:node.subviews];
        }
        for (UIView *row in rows) {
            DNYTRestoreButtonsForKey(row, DNYTLeftGlassAssociation);
            DNYTRemoveChromeGlass(row, DNYTLeftGlassAssociation);
            DNYTRestoreButtonsForKey(row, DNYTLeftRestGlassAssociation);
            DNYTRemoveChromeGlass(row, DNYTLeftRestGlassAssociation);
            DNYTRemoveSeparateGlass(row);
        }
        return;
    }
    objc_setAssociatedObject(header, DNYTHeaderTouchedAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray<UIButton *> *buttons = [NSMutableArray array];
    DNYTCollectHeaderButtons(header, buttons);
    CGFloat width = CGRectGetWidth(header.bounds);
    UIButton *best = nil;
    CGFloat bestMinX = CGFLOAT_MAX;
    for (UIButton *button in buttons) {
        CGRect frame = [header convertRect:button.bounds fromView:button];
        if (CGRectGetMidX(frame) >= width * 0.5 || CGRectGetMinX(frame) > width * 0.28) continue;
        if (CGRectGetMinX(frame) < bestMinX) {
            bestMinX = CGRectGetMinX(frame);
            best = button;
        }
    }
    if (best == nil) {
        existing.hidden = YES;
        return;
    }
    UIView *row = best.superview;
    while (row != nil && row != header && ![NSStringFromClass(row.class) isEqualToString:@"YTLeftNavigationButtons"]) {
        row = row.superview;
    }
    if (DNYTNativeButtons() && row != nil && row != header) {
        [existing removeFromSuperview];
        if (DNYTGlassChromeSeparate()) {
            // Undo the split's two glasses, then one glass per button.
            const void *splitKeys[] = {DNYTLeftGlassAssociation, DNYTLeftRestGlassAssociation};
            for (const void *key : splitKeys) {
                UIVisualEffectView *glass = objc_getAssociatedObject(row, key);
                if (glass.superview == row) {
                    for (UIView *subview in glass.contentView.subviews.copy) {
                        CGRect frame = [glass.contentView convertRect:subview.frame toView:row];
                        [row addSubview:subview];
                        subview.frame = frame;
                    }
                }
                [glass removeFromSuperview];
            }
            DNYTApplySeparateGlass(row);
        } else {
            DNYTRemoveSeparateGlass(row);
            if (!DNYTApplySplitLeftGlass(row)) DNYTApplyNativeGlass(row, DNYTLeftGlassAssociation);
        }
        return;
    }
    DNYTPlaceCircle(header, DNYTHeaderGlassAssociation, best, header);
}

static void DNYTHeaderLayout(UIView *receiver, SEL selector) {
    if (OriginalHeaderLayout != NULL) ((void (*)(id, SEL))OriginalHeaderLayout)(receiver, selector);
    DNYTUpdateHeader(receiver);
}

static void DNYTHeaderMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalHeaderMoveToWindow != NULL) ((void (*)(id, SEL))OriginalHeaderMoveToWindow)(receiver, selector);
    if (receiver.window != nil) {
        dispatch_async(dispatch_get_main_queue(), ^{ DNYTUpdateHeader(receiver); });
    }
}

static const void *DNYTInsideGlassAssociation = &DNYTInsideGlassAssociation;
static const void *DNYTMirrorAssociation = &DNYTMirrorAssociation;
static const void *DNYTMirroredIconAssociation = &DNYTMirroredIconAssociation;

static UIImageView *DNYTFindIcon(UIView *view, UIView *skip) {
    for (UIView *subview in view.subviews) {
        if (subview == skip || subview.hidden) continue;
        if ([subview isKindOfClass:UIImageView.class] && ((UIImageView *)subview).image != nil &&
            !CGRectIsEmpty(subview.bounds)) {
            return (UIImageView *)subview;
        }
        UIImageView *found = DNYTFindIcon(subview, skip);
        if (found != nil) return found;
    }
    return nil;
}

static BOOL DNYTMirrorIcon(UIView *button, UIVisualEffectView *glass) {
    UIImageView *icon = objc_getAssociatedObject(button, DNYTMirroredIconAssociation);
    if (icon == nil || icon.superview == nil || ![icon isDescendantOfView:button]) {
        icon = DNYTFindIcon(button, glass);
        objc_setAssociatedObject(button, DNYTMirroredIconAssociation, icon, OBJC_ASSOCIATION_ASSIGN);
    }
    UIImageView *mirror = objc_getAssociatedObject(button, DNYTMirrorAssociation);
    if (icon == nil) {
        [mirror removeFromSuperview];
        return NO;
    }
    if (mirror == nil) {
        mirror = [UIImageView new];
        mirror.userInteractionEnabled = NO;
        objc_setAssociatedObject(button, DNYTMirrorAssociation, mirror, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (mirror.superview != glass.contentView) [glass.contentView addSubview:mirror];
    mirror.image = icon.image;
    mirror.tintColor = icon.tintColor;
    mirror.contentMode = icon.contentMode;
    mirror.frame = [icon convertRect:icon.bounds toView:glass.contentView];
    icon.alpha = 0.0;
    return YES;
}

static const void *DNYTQuietButtonAssociation = &DNYTQuietButtonAssociation;
static IMP OriginalQTMSetBackground;
static IMP OriginalQTMTouchesBegan;

static BOOL DNYTButtonIsQuiet(UIView *button) {
    return DNYTGlassChromeEnabled() && objc_getAssociatedObject(button, DNYTQuietButtonAssociation) != nil;
}

static void DNYTHideButtonFeedback(UIView *button) {
    for (NSString *key in @[@"_touchFeedbackView", @"_inkView", @"_hitTargetBorderView"]) {
        id view = nil;
        @try { view = [button valueForKey:key]; } @catch (__unused NSException *exception) {}
        if ([view isKindOfClass:UIView.class]) {
            ((UIView *)view).hidden = YES;
            ((UIView *)view).alpha = 0.0;
        }
    }
}

static void DNYTQuietSystemButton(UIView *button) {
    if (![button isKindOfClass:UIButton.class]) return;
    for (UIView *subview in button.subviews) {
        if (![NSStringFromClass(subview.class) isEqualToString:@"_UISystemBackgroundView"]) continue;
        subview.hidden = NO;
        subview.alpha = 1.0;
        for (UIView *fill in subview.subviews) {
            CGFloat alpha = fill.backgroundColor != nil ? CGColorGetAlpha(fill.backgroundColor.CGColor) : 0.0;
            if (alpha > 0.0 || fill.layer.borderWidth > 0.0) fill.alpha = 0.0;
        }
    }
}

static void DNYTQuietButton(UIView *button) {
    static Class qtmClass;
    if (qtmClass == Nil) qtmClass = NSClassFromString(@"YTLightweightQTMButton");
    DNYTQuietSystemButton(button);
    if (qtmClass == Nil || ![button isKindOfClass:qtmClass]) return;
    objc_setAssociatedObject(button, DNYTQuietButtonAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTHideButtonFeedback(button);
    SEL enabled = NSSelectorFromString(@"setEnabledBackgroundColor:");
    if ([button respondsToSelector:enabled]) {
        ((void (*)(id, SEL, id))objc_msgSend)(button, enabled, UIColor.clearColor);
    }
    button.backgroundColor = UIColor.clearColor;
    button.layer.backgroundColor = UIColor.clearColor.CGColor;
}

static void DNYTQuietButtonsIn(UIView *view) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UIButton.class]) DNYTQuietButton(subview);
        DNYTQuietButtonsIn(subview);
    }
}

static void DNYTQTMSetBackground(UIView *receiver, SEL selector, UIColor *color) {
    if (DNYTButtonIsQuiet(receiver)) color = UIColor.clearColor;
    if (OriginalQTMSetBackground != NULL) ((void (*)(id, SEL, id))OriginalQTMSetBackground)(receiver, selector, color);
}

static BOOL DNYTInNavigationBar(UIView *view) {
    for (UIView *current = view.superview; current != nil; current = current.superview) {
        if ([current isKindOfClass:UINavigationBar.class]) return YES;
    }
    return NO;
}

// YouTube colors the area behind the clock with a plain view on top of the bar's buttons, which
// cut off the top of a stretched one. Under the buttons it still covers the page scrolling below.
// Its layout puts the view back on top every time, so lower the layer instead of moving it.
static void DNYTNavigationBarLayout(UIView *bar, SEL selector) {
    if (OriginalNavigationBarLayout != NULL) ((void (*)(id, SEL))OriginalNavigationBarLayout)(bar, selector);
    if (!DNYTGlassChromeEnabled()) return;
    for (UIView *view in bar.subviews) {
        if (view.class != UIView.class || view.subviews.count != 0) continue;
        if (CGRectGetMinY(view.frame) > -1.0 || fabs(CGRectGetMaxY(view.frame)) > 1.0) continue;
        view.layer.zPosition = -1.0;
    }
}

static void DNYTQTMTouchesBegan(UIView *receiver, SEL selector, NSSet *touches, UIEvent *event) {
    if (OriginalQTMTouchesBegan != NULL) {
        ((void (*)(id, SEL, id, id))OriginalQTMTouchesBegan)(receiver, selector, touches, event);
    }
    // The bar already puts glass around its own buttons (the X in Settings), so YouTube's
    // press circle would show as a second one inside it.
    if (DNYTGlassChromeEnabled() && !DNYTButtonIsQuiet(receiver) && DNYTInNavigationBar(receiver)) {
        DNYTQuietButton(receiver);
    }
    if (DNYTButtonIsQuiet(receiver)) DNYTHideButtonFeedback(receiver);
}

static BOOL DNYTInsideGlassView(UIView *view, UIView *stop) {
    for (UIView *current = view.superview; current != nil && current != stop; current = current.superview) {
        if ([current isKindOfClass:UIVisualEffectView.class]) return YES;
    }
    return NO;
}

static void DNYTGlassInsideButton(UIView *button, CGFloat side) {
    DNYTQuietButton(button);
    if ([button.superview isKindOfClass:NSClassFromString(@"_UIVisualEffectContentView")]) {
        return;
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(button, DNYTInsideGlassAssociation);
    if (glass == nil) {
        glass = DNYTChromeGlass(button, DNYTInsideGlassAssociation);
        UIVisualEffect *effect = glass.effect;
        SEL interactive = NSSelectorFromString(@"setInteractive:");
        if ([effect respondsToSelector:interactive]) {
            UIVisualEffect *copy = [effect copy];
            ((void (*)(id, SEL, BOOL))objc_msgSend)(copy, interactive, YES);
            glass.effect = copy;
        }
        glass.userInteractionEnabled = YES;
        glass.clipsToBounds = YES;
        if ([button isKindOfClass:UIControl.class]) {
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:DNYTTapProbe.shared
                                                                                  action:@selector(forward:)];
            tap.cancelsTouchesInView = NO;
            [glass addGestureRecognizer:tap];
        }
    }
    if (glass.superview != button) [button insertSubview:glass atIndex:0];
    else [button sendSubviewToBack:glass];
    CGRect bounds = button.bounds;
    glass.frame = CGRectMake(CGRectGetMidX(bounds) - side * 0.5, CGRectGetMidY(bounds) - side * 0.5, side, side);
    glass.layer.cornerRadius = side * 0.5;
    glass.hidden = NO;
    button.clipsToBounds = NO;
    DNYTMirrorIcon(button, glass);
}

static void DNYTClearInsideGlass(UIView *button) {
    UIView *glass = objc_getAssociatedObject(button, DNYTInsideGlassAssociation);
    [glass removeFromSuperview];
    UIImageView *icon = objc_getAssociatedObject(button, DNYTMirroredIconAssociation);
    icon.alpha = 1.0;
}

static void DNYTCollectButtons(UIView *view, NSMutableArray<UIView *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        if ([subview isKindOfClass:UIButton.class]) {
            [buttons addObject:subview];
            continue;
        }
        DNYTCollectButtons(subview, buttons);
    }
}

static void DNYTUpdateMultiSearch(UIView *field) {
    UIView *pill = field.superview;
    UIView *strip = pill.superview;
    if (pill == nil || strip == nil) return;
    if (!DNYTGlassChromeEnabled() || field.window == nil || CGRectIsEmpty(pill.bounds)) {
        DNYTRemoveChromeGlass(pill, DNYTPillGlassAssociation);
        return;
    }
    UIVisualEffectView *glass = DNYTChromeGlass(pill, DNYTPillGlassAssociation);
    if (glass.superview != pill) [pill insertSubview:glass atIndex:0];
    else [pill sendSubviewToBack:glass];
    glass.frame = pill.bounds;
    glass.layer.cornerRadius = pill.layer.cornerRadius > 0.0 ? pill.layer.cornerRadius : CGRectGetHeight(pill.bounds) * 0.5;
    pill.backgroundColor = UIColor.clearColor;
    pill.layer.backgroundColor = UIColor.clearColor.CGColor;
    CGRect pillFrame = [pill convertRect:pill.bounds toView:strip];
    NSHashTable<UIView *> *known = objc_getAssociatedObject(strip, DNYTSideButtonsAssociation);
    for (UIView *button in known) {
        UIView *wrap = objc_getAssociatedObject(button, DNYTWrapGlassAssociation);
        if (wrap != nil && !button.hidden && button.alpha > 0.01) wrap.hidden = NO;
    }
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    for (UIView *subview in strip.subviews) {
        if (subview == pill || subview.hidden || subview.alpha <= 0.01) continue;
        if ([subview isKindOfClass:UIButton.class]) [buttons addObject:subview];
        else DNYTCollectButtons(subview, buttons);
    }
    NSUInteger rightSide = 0;
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:strip];
        if (CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0 && CGRectGetWidth(frame) <= 64.0) rightSide++;
    }
    NSHashTable<UIView *> *previous = objc_getAssociatedObject(strip, DNYTSideButtonsAssociation);
    NSHashTable<UIView *> *current = [NSHashTable weakObjectsHashTable];
    for (UIView *button in buttons) {
        CGRect frame = [button convertRect:button.bounds toView:strip];
        BOOL beside = CGRectGetMaxX(frame) <= CGRectGetMinX(pillFrame) + 2.0 ||
            CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0;
        BOOL small = CGRectGetWidth(frame) <= 64.0 && CGRectGetHeight(frame) <= 64.0;
        if (!beside || !small) continue;
        BOOL grouped = CGRectGetMinX(frame) >= CGRectGetMaxX(pillFrame) - 2.0 && rightSide > 1;
        if (grouped || DNYTInsideGlassView(button, strip)) {
            DNYTClearInsideGlass(button);
            DNYTQuietButton(button);
            continue;
        }
        DNYTGlassInsideButton(button, CGRectGetHeight(pillFrame));
        DNYTRemoveChromeGlass(button, DNYTSideGlassAssociation);
        [current addObject:button];
    }
    for (UIView *button in previous) {
        if ([current containsObject:button]) continue;
        DNYTRemoveChromeGlass(button, DNYTSideGlassAssociation);
        UIView *wrap = objc_getAssociatedObject(button, DNYTWrapGlassAssociation);
        wrap.hidden = YES;
    }
    objc_setAssociatedObject(strip, DNYTSideButtonsAssociation, current, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static IMP OriginalSearchBarLayout;

static void DNYTSearchBarLayout(UIView *receiver, SEL selector) {
    if (OriginalSearchBarLayout != NULL) ((void (*)(id, SEL))OriginalSearchBarLayout)(receiver, selector);
    if (!DNYTGlassChromeEnabled() || CGRectIsEmpty(receiver.bounds)) {
        DNYTRemoveChromeGlass(receiver, DNYTSearchBarGlassAssociation);
        return;
    }
    UIVisualEffectView *glass = DNYTChromeGlass(receiver, DNYTSearchBarGlassAssociation);
    if (glass.superview != receiver) [receiver insertSubview:glass atIndex:0];
    else if (receiver.subviews.firstObject != glass) [receiver sendSubviewToBack:glass];
    glass.frame = receiver.bounds;
    glass.layer.cornerRadius = CGRectGetHeight(receiver.bounds) * 0.5;
    receiver.backgroundColor = UIColor.clearColor;
}

static void DNYTMultiSearchLayout(UIView *receiver, SEL selector) {
    if (OriginalMultiSearchLayout != NULL) ((void (*)(id, SEL))OriginalMultiSearchLayout)(receiver, selector);
    DNYTUpdateMultiSearch(receiver);
}

static void DNYTMultiSearchMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalMultiSearchMoveToWindow != NULL) {
        ((void (*)(id, SEL))OriginalMultiSearchMoveToWindow)(receiver, selector);
    }
    dispatch_async(dispatch_get_main_queue(), ^{ DNYTUpdateMultiSearch(receiver); });
}

static void DNYTCollectTopButtons(UIView *view, UIView *window, NSMutableArray<UIView *> *buttons) {
    for (UIView *subview in view.subviews) {
        if (subview.hidden || subview.alpha <= 0.01 || CGRectIsEmpty(subview.bounds)) continue;
        CGRect frame = [subview convertRect:subview.bounds toView:window];
        if (CGRectGetMinY(frame) > 140.0) continue;
        BOOL isButton = [subview isKindOfClass:UIButton.class]
            ? DNYTButtonHasContent((UIButton *)subview)
            : ([subview isKindOfClass:UIControl.class] && ![subview isKindOfClass:UITextField.class] &&
               ![subview isKindOfClass:UISearchBar.class] && subview.subviews.count != 0);
        if (isButton && CGRectGetWidth(frame) <= 64.0 && CGRectGetHeight(frame) <= 64.0 &&
            CGRectGetWidth(frame) >= 20.0) {
            [buttons addObject:subview];
            continue;
        }
        DNYTCollectTopButtons(subview, window, buttons);
    }
}

static void DNYTShareBarItems(UINavigationItem *item) {
    if (item == nil) return;
    NSMutableArray<UIBarButtonItem *> *items = [NSMutableArray array];
    [items addObjectsFromArray:item.leftBarButtonItems ?: @[]];
    [items addObjectsFromArray:item.rightBarButtonItems ?: @[]];
    if (item.backBarButtonItem != nil) [items addObject:item.backBarButtonItem];
    SEL getter = NSSelectorFromString(@"hidesSharedBackground");
    SEL setter = NSSelectorFromString(@"setHidesSharedBackground:");
    BOOL wanted = !DNYTGlassChromeEnabled();
    for (UIBarButtonItem *barItem in items) {
        if (![barItem respondsToSelector:getter] || ![barItem respondsToSelector:setter]) continue;
        BOOL before = ((BOOL (*)(id, SEL))objc_msgSend)(barItem, getter);
        if (before != wanted) ((void (*)(id, SEL, BOOL))objc_msgSend)(barItem, setter, wanted);
    }
}

static void DNYTUpdateSettingsButtons(UIViewController *controller) {
    UIView *window = controller.view.window;
    if (window == nil) return;
    BOOL enabled = DNYTGlassChromeEnabled();
    if (!enabled && objc_getAssociatedObject(controller, DNYTSettingsTouchedAssociation) == nil) return;
    objc_setAssociatedObject(controller, DNYTSettingsTouchedAssociation, enabled ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTShareBarItems(controller.navigationItem);
    UIViewController *top = controller.navigationController.topViewController;
    if (top != nil && top != controller) DNYTShareBarItems(top.navigationItem);
    NSMutableArray<UIView *> *roots = [NSMutableArray arrayWithObject:controller.view];
    UINavigationBar *bar = controller.navigationController.navigationBar;
    if (bar != nil && !bar.hidden) [roots addObject:bar];
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    for (UIView *root in roots) DNYTCollectTopButtons(root, window, buttons);
    for (UIView *button in buttons) {
        BOOL inBar = bar != nil && [button isDescendantOfView:bar];
        if (enabled && inBar) {
            DNYTClearInsideGlass(button);
            DNYTQuietButton(button);
        } else if (enabled) {
            DNYTGlassInsideButton(button, 36.0);
        } else {
            DNYTClearInsideGlass(button);
        }
    }
}

static void DNYTSettingsLayout(UIViewController *receiver, SEL selector) {
    if (OriginalSettingsLayout != NULL) ((void (*)(id, SEL))OriginalSettingsLayout)(receiver, selector);
    DNYTUpdateSettingsButtons(receiver);
}

static void DNYTBarItemSetHidesShared(UIBarButtonItem *receiver, SEL selector, BOOL hides) {
    BOOL applied = DNYTGlassChromeEnabled() ? NO : hides;
    if (hides && !applied) {
    }
    if (OriginalSetHidesShared != NULL) ((void (*)(id, SEL, BOOL))OriginalSetHidesShared)(receiver, selector, applied);
}

static void DNYTShareItems(NSArray<UIBarButtonItem *> *items) {
    if (!DNYTGlassChromeEnabled()) return;
    SEL setter = NSSelectorFromString(@"setHidesSharedBackground:");
    for (UIBarButtonItem *item in items) {
        if ([item respondsToSelector:setter]) ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setter, NO);
    }
}

static void DNYTSetLeftItems(UINavigationItem *receiver, SEL selector, NSArray *items, BOOL animated) {
    DNYTShareItems(items);
    if (OriginalSetLeftItems != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetLeftItems)(receiver, selector, items, animated);
}

static void DNYTSetRightItems(UINavigationItem *receiver, SEL selector, NSArray *items, BOOL animated) {
    DNYTShareItems(items);
    if (OriginalSetRightItems != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetRightItems)(receiver, selector, items, animated);
}

static void DNYTSetLeftItem(UINavigationItem *receiver, SEL selector, UIBarButtonItem *item, BOOL animated) {
    if (item != nil) DNYTShareItems(@[item]);
    if (OriginalSetLeftItem != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetLeftItem)(receiver, selector, item, animated);
}

static void DNYTSetRightItem(UINavigationItem *receiver, SEL selector, UIBarButtonItem *item, BOOL animated) {
    if (item != nil) DNYTShareItems(@[item]);
    if (OriginalSetRightItem != NULL) ((void (*)(id, SEL, id, BOOL))OriginalSetRightItem)(receiver, selector, item, animated);
}

static void DNYTTopRefreshSoon(UIView *container) {
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTApplyTopNavigationGlass(container);
    });
}

static void DNYTTopMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalTopMoveToWindow != NULL) ((void (*)(id, SEL))OriginalTopMoveToWindow)(receiver, selector);
    DNYTTopRefreshSoon(receiver);
}

// The row's buttons change after it first shows (coming back to the app,
// DNYT's playlist button); the pill is sized again on every layout so it
// never keeps an old size.
static void DNYTTopLayout(UIView *receiver, SEL selector) {
    if (selector != NULL && OriginalTopLayout != NULL) {
        ((void (*)(id, SEL))OriginalTopLayout)(receiver, selector);
    }
    static BOOL applying;
    if (receiver == nil || applying || receiver.window == nil) return;
    // Skip when neither the row nor DNYT's button beside it moved.
    UIView *companion = DNYTTopGlassCompanion(receiver);
    NSString *shape = [NSString stringWithFormat:@"%@|%@|%d",
        NSStringFromCGRect(receiver.bounds),
        companion == nil ? @"" : NSStringFromCGRect([companion convertRect:companion.bounds toView:receiver]),
        DNYTGlassChromeEnabled()];
    static const void *shapeKey = &shapeKey;
    if ([objc_getAssociatedObject(receiver, shapeKey) isEqualToString:shape] &&
        objc_getAssociatedObject(receiver, DNYTTopGlassAssociation) != nil) {
        return;
    }
    objc_setAssociatedObject(receiver, shapeKey, shape, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    applying = YES;
    DNYTApplyTopNavigationGlass(receiver);
    applying = NO;
}

// The glass stretches past the row over DNYT's button; touches there have
// to reach the glass and the button copy inside it.
static BOOL DNYTTopPointInside(UIView *receiver, SEL selector, CGPoint point, UIEvent *event) {
    BOOL inside = OriginalTopPointInside != NULL
        ? ((BOOL (*)(id, SEL, CGPoint, id))OriginalTopPointInside)(receiver, selector, point, event)
        : NO;
    if (inside) return YES;
    UIView *glass = objc_getAssociatedObject(receiver, DNYTTopGlassAssociation);
    return glass.superview == receiver && !glass.hidden && CGRectContainsPoint(glass.frame, point);
}

static void DNYTTopLayout(UIView *receiver, SEL selector);

// YouTube adds buttons to the row (the gear on the You tab) and resizes it
// after it first shows, without laying it out again.
static void DNYTTopDidAddSubview(UIView *receiver, SEL selector, UIView *subview) {
    if (OriginalTopDidAddSubview != NULL) {
        ((void (*)(id, SEL, id))OriginalTopDidAddSubview)(receiver, selector, subview);
    }
    if ([subview isKindOfClass:UIVisualEffectView.class]) return;
    __weak UIView *weakRow = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{ DNYTTopLayout(weakRow, NULL); });
}

static void DNYTTopSetFrame(UIView *receiver, SEL selector, CGRect frame) {
    CGSize before = receiver.bounds.size;
    if (OriginalTopSetFrame != NULL) ((void (*)(id, SEL, CGRect))OriginalTopSetFrame)(receiver, selector, frame);
    if (CGSizeEqualToSize(before, receiver.bounds.size)) return;
    __weak UIView *weakRow = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{ DNYTTopLayout(weakRow, NULL); });
}

static void DNYTTopMoveToSuperview(UIView *receiver, SEL selector) {
    if (OriginalTopMoveToSuperview != NULL) ((void (*)(id, SEL))OriginalTopMoveToSuperview)(receiver, selector);
    DNYTTopRefreshSoon(receiver);
}

__attribute__((constructor)) static void DNYTInstallGlassChrome(void) {
    if (!DNYTLiquidGlassAvailable()) return;
    DNYTInstallInstanceHook(@"YTLightweightQTMButton", @"setBackgroundColor:",
                              (IMP)DNYTQTMSetBackground, &OriginalQTMSetBackground);
    DNYTInstallInstanceHook(@"YTLightweightQTMButton", @"touchesBegan:withEvent:",
                              (IMP)DNYTQTMTouchesBegan, &OriginalQTMTouchesBegan);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"didMoveToWindow",
                              (IMP)DNYTTopMoveToWindow, &OriginalTopMoveToWindow);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"didMoveToSuperview",
                              (IMP)DNYTTopMoveToSuperview, &OriginalTopMoveToSuperview);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"layoutSubviews",
                              (IMP)DNYTTopLayout, &OriginalTopLayout);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"pointInside:withEvent:",
                              (IMP)DNYTTopPointInside, &OriginalTopPointInside);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"didAddSubview:",
                              (IMP)DNYTTopDidAddSubview, &OriginalTopDidAddSubview);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons", @"setFrame:",
                              (IMP)DNYTTopSetFrame, &OriginalTopSetFrame);
    if (!DNYTGlassChromeEnabled()) return;
    DNYTInstallInstanceHook(@"YTMultiLineSearchBarView", @"layoutSubviews",
                                           (IMP)DNYTMultiSearchLayout, &OriginalMultiSearchLayout);
    DNYTInstallInstanceHook(@"YTSearchBarView", @"layoutSubviews",
                              (IMP)DNYTSearchBarLayout, &OriginalSearchBarLayout);
    DNYTInstallInstanceHook(@"YTMultiLineSearchBarView", @"didMoveToWindow",
                              (IMP)DNYTMultiSearchMoveToWindow, &OriginalMultiSearchMoveToWindow);
    DNYTInstallInstanceHook(@"UIBarButtonItem", @"setHidesSharedBackground:",
                                            (IMP)DNYTBarItemSetHidesShared, &OriginalSetHidesShared);
    DNYTInstallInstanceHook(@"UINavigationItem", @"setLeftBarButtonItems:animated:",
                                               (IMP)DNYTSetLeftItems, &OriginalSetLeftItems);
    DNYTInstallInstanceHook(@"UINavigationItem", @"setRightBarButtonItems:animated:",
                                                (IMP)DNYTSetRightItems, &OriginalSetRightItems);
    DNYTInstallInstanceHook(@"UINavigationItem", @"setLeftBarButtonItem:animated:",
                                              (IMP)DNYTSetLeftItem, &OriginalSetLeftItem);
    DNYTInstallInstanceHook(@"UINavigationItem", @"setRightBarButtonItem:animated:",
                                               (IMP)DNYTSetRightItem, &OriginalSetRightItem);
    DNYTInstallInstanceHook(@"YTNavigationBar", @"layoutSubviews",
                              (IMP)DNYTNavigationBarLayout, &OriginalNavigationBarLayout);
    DNYTInstallInstanceHook(@"YTSettingsViewController", @"viewDidLayoutSubviews",
                                              (IMP)DNYTSettingsLayout, &OriginalSettingsLayout);
    DNYTInstallInstanceHook(@"YTHeaderView", @"layoutSubviews",
                                            (IMP)DNYTHeaderLayout, &OriginalHeaderLayout);
    DNYTInstallInstanceHook(@"YTHeaderView", @"didMoveToWindow",
                              (IMP)DNYTHeaderMoveToWindow, &OriginalHeaderMoveToWindow);
}
