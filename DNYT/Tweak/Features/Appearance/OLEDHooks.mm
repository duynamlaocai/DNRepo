#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Interface/NavigationVisibility.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSMutableDictionary<NSString *, NSValue *> *DNYTOLEDOriginals;
static IMP OriginalActionSheetDidAppear;
static IMP OriginalActionSheetWillAppear;
static IMP OriginalActionSheetDidLayout;
static IMP OriginalAppTraitChanged;
static IMP OriginalAppStatusBarStyle;

static NSValue *DNYTOLEDValue(IMP implementation) {
    return [NSValue value:&implementation withObjCType:@encode(IMP)];
}

static IMP DNYTOLEDImplementation(NSValue *value) {
    IMP implementation = NULL;
    [value getValue:&implementation];
    return implementation;
}

static NSString *DNYTOLEDOriginalKey(id receiver, SEL selector) {
    BOOL classMethod = object_isClass(receiver);
    Class cls = classMethod ? receiver : [receiver class];
    return [NSString stringWithFormat:@"%@|%@|%@",
            classMethod ? @"+" : @"-",
            NSStringFromClass(cls),
            NSStringFromSelector(selector)];
}

static UIColor *DNYTOLEDColor(id receiver, SEL selector) {
    IMP original = DNYTOLEDImplementation(
        DNYTOLEDOriginals[DNYTOLEDOriginalKey(receiver, selector)]
    );
    UIColor *base = original == NULL
        ? nil
        : ((id (*)(id, SEL))original)(receiver, selector);
    if (!DNYTFeatureEnabled(DNYTOLEDKey)) return base;
    // light mode: leave YouTube's colors alone
    if (!DNYTOLEDActive(nil)) return base;
    __weak id weakReceiver = receiver;
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        if (DNYTOLEDActive(traits)) return UIColor.blackColor;
        id target = weakReceiver;
        UIColor *current = target == nil || original == NULL
            ? base
            : ((id (*)(id, SEL))original)(target, selector);
        return current == nil ? [UIColor.systemBackgroundColor
            resolvedColorWithTraitCollection:traits]
            : [current resolvedColorWithTraitCollection:traits];
    }];
}

static void DNYTRefreshStatusBars(UIViewController *controller) {
    if (controller == nil) return;
    [controller setNeedsStatusBarAppearanceUpdate];
    if ([controller isKindOfClass:UINavigationController.class]) {
        DNYTRefreshStatusBars(((UINavigationController *)controller).visibleViewController);
    } else if ([controller isKindOfClass:UITabBarController.class]) {
        DNYTRefreshStatusBars(((UITabBarController *)controller).selectedViewController);
    }
    DNYTRefreshStatusBars(controller.presentedViewController);
}

static NSInteger DNYTAppStatusBarStyle(UIViewController *receiver,
                                         SEL selector) {
    NSInteger original = OriginalAppStatusBarStyle == NULL
        ? UIStatusBarStyleDefault
        : ((NSInteger (*)(id, SEL))OriginalAppStatusBarStyle)(receiver, selector);
    if (!DNYTFeatureEnabled(DNYTOLEDKey)) return original;
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    NSInteger result = style == UIUserInterfaceStyleDark
        ? UIStatusBarStyleLightContent
        : UIStatusBarStyleDarkContent;
    return result;
}

static void DNYTAppTraitChanged(UIViewController *receiver,
                                  SEL selector,
                                  UITraitCollection *previous) {
    if (OriginalAppTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalAppTraitChanged)(receiver, selector, previous);
    }
    if (previous != nil &&
        ![receiver.traitCollection
            hasDifferentColorAppearanceComparedToTraitCollection:previous]) return;
    if (!DNYTFeatureEnabled(DNYTOLEDKey)) return;
    [receiver setNeedsStatusBarAppearanceUpdate];
    [receiver.view setNeedsLayout];
    DNYTRefreshNavigationAppearance();
    dispatch_async(dispatch_get_main_queue(), ^{
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class] ||
                scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                DNYTRefreshStatusBars(window.rootViewController);
                [window setNeedsLayout];
            }
        }
        DNYTRefreshNavigationAppearance();
    });
}

static void DNYTInstallColorHook(NSString *className,
                                   NSString *selectorName,
                                   BOOL classMethod) {
    IMP original = NULL;
    BOOL installed = classMethod
        ? DNYTInstallClassHook(className,
                                selectorName,
                                (IMP)DNYTOLEDColor,
                                &original)
        : DNYTInstallInstanceHook(className,
                                   selectorName,
                                   (IMP)DNYTOLEDColor,
                                   &original);
    if (!installed || original == NULL) return;
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@",
                     classMethod ? @"+" : @"-",
                     className,
                     selectorName];
    if (DNYTOLEDOriginals[key] == nil) {
        DNYTOLEDOriginals[key] = DNYTOLEDValue(original);
    }
}

static void DNYTCollectQualityLabels(UIView *view,
                                       NSMutableArray<UILabel *> *labels) {
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        NSString *text = label.text ?: @"";
        NSRegularExpression *pattern = [NSRegularExpression
            regularExpressionWithPattern:@"^\\s*\\d{3,4}p(?:60)?" options:0 error:nil];
        if ([text localizedCaseInsensitiveContainsString:@"quality"] ||
            [pattern firstMatchInString:text options:0
                range:NSMakeRange(0, text.length)] != nil) {
            [labels addObject:label];
        }
    }
    for (UIView *child in view.subviews) {
        DNYTCollectQualityLabels(child, labels);
    }
}

static UIView *DNYTCommonAncestor(NSArray<UIView *> *views, UIView *limit) {
    UIView *candidate = views.firstObject;
    while (candidate != nil && candidate != limit.superview) {
        BOOL containsAll = YES;
        for (UIView *view in views) {
            if (view != candidate && ![view isDescendantOfView:candidate]) {
                containsAll = NO;
                break;
            }
        }
        if (containsAll) return candidate;
        candidate = candidate.superview;
    }
    return nil;
}

static void DNYTBlackenQualitySurface(UIView *view) {
    if ([view isKindOfClass:UIVisualEffectView.class]) {
        UIVisualEffectView *effect = (UIVisualEffectView *)view;
        effect.effect = nil;
        effect.contentView.backgroundColor = UIColor.blackColor;
    }
    UIColor *background = view.backgroundColor;
    CGFloat alpha = background == nil ? 0.0 : CGColorGetAlpha(background.CGColor);
    if (alpha > 0.01 || [view isKindOfClass:UITableView.class] ||
        [view isKindOfClass:UICollectionView.class]) {
        view.backgroundColor = UIColor.blackColor;
    }
    if ([view isKindOfClass:UILabel.class]) {
        ((UILabel *)view).textColor = UIColor.whiteColor;
    }
    for (UIView *child in view.subviews) {
        DNYTBlackenQualitySurface(child);
    }
}

// The sheet's own dark gray surface: opaque, neutral and dark. Filled buttons (white in dark
// mode), highlighted rows and thumbnails aren't, so they keep their colors.
static BOOL DNYTIsDarkGraySurface(UIColor *color, UITraitCollection *traits) {
    if (color == nil) return NO;
    color = [color resolvedColorWithTraitCollection:traits];
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0, white = 0.0;
    if ([color getRed:&red green:&green blue:&blue alpha:&alpha]) {
        if (fabs(red - green) > 0.04 || fabs(green - blue) > 0.04) return NO;
        white = (red + green + blue) / 3.0;
    } else if (![color getWhite:&white alpha:&alpha]) {
        return NO;
    }
    return alpha > 0.9 && white > 0.01 && white < 0.25;
}

static void DNYTBlackenELMSurface(UIView *view,
                                    CGFloat minimumWidth,
                                    CGFloat minimumHeight) {
    if ([NSStringFromClass(view.class) isEqualToString:@"_ASDisplayView"] &&
        CGRectGetWidth(view.bounds) >= minimumWidth &&
        CGRectGetHeight(view.bounds) >= minimumHeight &&
        DNYTIsDarkGraySurface(view.backgroundColor, view.traitCollection)) {
        view.backgroundColor = UIColor.blackColor;
        @try {
            id node = [view valueForKey:@"asyncdisplaykit_node"];
            [node setValue:UIColor.blackColor forKey:@"backgroundColor"];
        } @catch (__unused NSException *exception) {
        }
    }
    for (UIView *child in view.subviews) {
        DNYTBlackenELMSurface(child, minimumWidth, minimumHeight);
    }
}

static void DNYTStyleELM(UIViewController *controller) {
    if (!DNYTOLEDActive(controller.traitCollection)) return;
    if (DNYTLiquidGlassAvailable() &&
        DNYTFeatureEnabled(@"DNYT.Preference.Glass.Menus")) return;
    UIView *root = controller.view;
    DNYTBlackenELMSurface(root, MIN(CGRectGetWidth(root.bounds) * 0.9, 280.0), 40.0);
}

static void DNYTStyleLegacyQualitySurface(UIViewController *controller) {
    if (!DNYTOLEDActive(controller.traitCollection)) return;
    if (DNYTLiquidGlassAvailable() &&
        DNYTFeatureEnabled(@"DNYT.Preference.Glass.Menus")) return;
    UIView *root = controller.view;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray<UILabel *> *labels = [NSMutableArray array];
        DNYTCollectQualityLabels(root, labels);
        NSUInteger qualityRows = 0;
        for (UILabel *label in labels) {
            if ([label.text rangeOfString:@"p"].location != NSNotFound) qualityRows++;
        }
        if (qualityRows < 2) return;
        UIView *surface = DNYTCommonAncestor(labels, root);
        if (surface == nil || surface == root) return;
        surface.backgroundColor = UIColor.blackColor;
        DNYTBlackenQualitySurface(surface);
    });
}

static void DNYTActionSheetWillAppear(id receiver, SEL selector, BOOL animated) {
    if (OriginalActionSheetWillAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalActionSheetWillAppear)(
            receiver, selector, animated);
    }
    if (![receiver isKindOfClass:UIViewController.class]) return;
    DNYTStyleELM(receiver);
}

static void DNYTActionSheetDidLayout(id receiver, SEL selector) {
    if (OriginalActionSheetDidLayout != NULL) {
        ((void (*)(id, SEL))OriginalActionSheetDidLayout)(receiver, selector);
    }
    if (![receiver isKindOfClass:UIViewController.class]) return;
    DNYTStyleELM(receiver);
}

static void DNYTActionSheetDidAppear(id receiver, SEL selector, BOOL animated) {
    if (OriginalActionSheetDidAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalActionSheetDidAppear)(
            receiver, selector, animated);
    }
    if (![receiver isKindOfClass:UIViewController.class]) return;
    DNYTStyleLegacyQualitySurface(receiver);
}

void DNYTInstallOLEDHooks(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        DNYTOLEDOriginals = [NSMutableDictionary dictionary];
    });

    for (NSString *selector in @[@"black0", @"black1", @"black2", @"black3", @"black4"]) {
        DNYTInstallColorHook(@"YTColor", selector, YES);
    }

    NSArray<NSString *> *paletteSelectors = @[
        @"baseBackground",
        @"brandBackgroundPrimary",
        @"brandBackgroundSecondary",
        @"brandBackgroundSolid",
        @"brandSurfaceContainer",
        @"brandSurfaceContainerHigh",
        @"brandSurfaceContainerHighest",
        @"raisedBackground",
        @"staticBrandBlack",
        @"generalBackgroundA",
        @"generalBackgroundB",
        @"generalBackgroundC",
        @"menuBackground",
        @"dialogBackgroundColor",
        @"elevatedBackgroundColor"
    ];
    for (NSString *selector in paletteSelectors) {
        DNYTInstallColorHook(@"YTCommonColorPalette", selector, NO);
        DNYTInstallColorHook(@"YTCommonColorPalette", selector, YES);
    }

    DNYTInstallInstanceHook(@"YTActionSheetDialogViewController",
                              @"viewWillAppear:",
                              (IMP)DNYTActionSheetWillAppear,
                              &OriginalActionSheetWillAppear);
    DNYTInstallInstanceHook(@"YTActionSheetDialogViewController",
                              @"viewDidLayoutSubviews",
                              (IMP)DNYTActionSheetDidLayout,
                              &OriginalActionSheetDidLayout);
    DNYTInstallInstanceHook(@"YTActionSheetDialogViewController",
                              @"viewDidAppear:",
                              (IMP)DNYTActionSheetDidAppear,
                              &OriginalActionSheetDidAppear);
    DNYTInstallInstanceHook(@"YTAppViewController",
                              @"traitCollectionDidChange:",
                              (IMP)DNYTAppTraitChanged,
                              &OriginalAppTraitChanged);
    DNYTInstallInstanceHook(@"YTAppViewController",
                              @"preferredStatusBarStyle",
                              (IMP)DNYTAppStatusBarStyle,
                              &OriginalAppStatusBarStyle);
}
