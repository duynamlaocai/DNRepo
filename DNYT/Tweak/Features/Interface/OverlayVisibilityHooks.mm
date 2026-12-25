#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"

#import <objc/message.h>
#import "../Downloads/DownloadLog.h"
#import <objc/runtime.h>
extern "C" NSArray<NSString *> *DNYTFullscreenBarNames(void);
#import <math.h>

static const void *DNYTOverlayHiddenAssociation = &DNYTOverlayHiddenAssociation;
static const void *DNYTOverlayForcedAssociation = &DNYTOverlayForcedAssociation;
static const void *DNYTOverlayEnabledAssociation = &DNYTOverlayEnabledAssociation;
static const void *DNYTOverlayTransformAssociation = &DNYTOverlayTransformAssociation;
static const void *DNYTDoubleTapAssociation = &DNYTDoubleTapAssociation;
static const void *DNYTPrevNextParentAssociation = &DNYTPrevNextParentAssociation;
static const void *DNYTProductHiddenAssociation = &DNYTProductHiddenAssociation;
static const void *DNYTTimelyShelfProductAssociation = &DNYTTimelyShelfProductAssociation;
static const NSInteger DNYTTimelyShelfStateHidden = 2;
static IMP OriginalVideoOverlayLayout;
static IMP OriginalShouldHidePreviousButton;
static IMP OriginalShouldHideNextButton;
static IMP OriginalSetPreviousButtonEnabled;
static IMP OriginalSetNextButtonEnabled;
static IMP OriginalDidUpdatePlayerOverlayContent;
static IMP OriginalHasProductsInVideoOverlay;
static IMP OriginalProductsInVideoOverlay;
static IMP OriginalProductPillOverlayDidAddSubview;
static IMP OriginalProductPillControlsDidAddSubview;
static IMP OriginalTimelyShelfDidInsert;
static IMP OriginalTimelyShelfDidUpdate;
static IMP OriginalUpdateTimelyShelfOverlay;
static IMP OriginalUpdateTimelyShelfStateWith;
static IMP OriginalTimelyShelfFrame;
static IMP OriginalTimelyShelfHeightVC;
static IMP OriginalTimelyShelfHeightBar;
static IMP OriginalTimelyShelfHeightInput;
static IMP OriginalPlayerBarShouldShow;
static IMP OriginalAutonavShowEndscreen;
static IMP OriginalWatermarkNodeApply;
static const void *DNYTWatermarkNodeAssociation = &DNYTWatermarkNodeAssociation;

static NSUInteger DNYTProductHiddenCount = 0;

static void DNYTSweepProductViews(UIView *root, BOOL hide);
static void DNYTApplyProductVisibility(UIView *root);

static BOOL DNYTOverlayPreference(NSString *key) {
    return DNYTFeatureEnabled(key);
}

static NSString *DNYTOverlayToken(UIView *view) {
    return [[NSString stringWithFormat:@"%@ %@ %@",
             NSStringFromClass(view.class),
             view.accessibilityIdentifier ?: @"",
             view.accessibilityLabel ?: @""] lowercaseString];
}

static BOOL DNYTOverlayTokenMatches(NSString *token,
                                      NSArray<NSString *> *needles) {
    for (NSString *needle in needles) {
        if ([token containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *DNYTPreviousNextTokens(void) {
    return @[
        @"id.player.previous.button", @"id.player.next.button",
        @"previous.button", @"next.button",
        @"previousbutton", @"nextbutton", @"previous_button", @"next_button",
        @"previous button", @"next button", @"skipprevious", @"skipnext",
        @"replaynextbutton", @"replay_next_button"
    ];
}

static void DNYTSetPreviousNextContainerEnabled(UIView *view, BOOL enabled) {
    if (view == nil) return;
    NSDictionary *baseline = objc_getAssociatedObject(view,
                                                       DNYTPrevNextParentAssociation);
    if (!enabled) {
        if (baseline == nil) {
            baseline = @{@"interaction": @(view.userInteractionEnabled),
                         @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view, DNYTPrevNextParentAssociation,
                                     baseline, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.userInteractionEnabled = NO;
        view.alpha = 0.35;
    } else if (baseline != nil) {
        view.userInteractionEnabled = [baseline[@"interaction"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view, DNYTPrevNextParentAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void DNYTSetOverlayHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"DNYT"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        DNYTOverlayHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     DNYTOverlayHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 DNYTOverlayHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *DNYTOverlayIvarView(id owner, const char *ivarName) {
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), ivarName);
    return object_getIvar(owner, ivar);
}

static void DNYTApplyPreviousNextVisibility(id controlsOverlay, BOOL hidden) {
    DNYTSetOverlayHidden(
        DNYTOverlayIvarView(controlsOverlay, "_previousButtonView"), hidden);
    DNYTSetOverlayHidden(
        DNYTOverlayIvarView(controlsOverlay, "_nextButtonView"), hidden);
    DNYTSetOverlayHidden(
        DNYTOverlayIvarView(controlsOverlay, "_previousButtonViewFrostedGlassView"),
        hidden);
    DNYTSetOverlayHidden(
        DNYTOverlayIvarView(controlsOverlay, "_nextButtonViewFrostedGlassView"),
        hidden);
}

static BOOL DNYTIsDarkOverlayView(UIView *view) {
    UIView *root = view.superview;
    if (view.class != UIView.class ||
        ![NSStringFromClass(root.class)
            isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
        fabs(CGRectGetWidth(view.bounds) - CGRectGetWidth(root.bounds)) >= 2.0 ||
        fabs(CGRectGetHeight(view.bounds) - CGRectGetHeight(root.bounds)) >= 2.0) {
        return NO;
    }
    NSUInteger index = [root.subviews indexOfObjectIdenticalTo:view];
    if (index == NSNotFound || index + 1 >= root.subviews.count) return NO;
    return [NSStringFromClass(root.subviews[index + 1].class)
        isEqualToString:@"YTMainAppVideoOverlayAccessibilityGlassContainerView"];
}

static BOOL DNYTMatchesAncestorButton(UIView *view, NSString *accessor) {
    SEL selector = NSSelectorFromString(accessor);
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        if (![ancestor respondsToSelector:selector]) continue;
        UIView *button = ((id (*)(id, SEL))objc_msgSend)(ancestor, selector);
        if (![button isKindOfClass:UIView.class]) return NO;
        return button == view || [view isDescendantOfView:button];
    }
    return NO;
}

static BOOL DNYTOverlayShouldHide(UIView *view) {
    NSString *token = DNYTOverlayToken(view);
    if (DNYTOverlayPreference(@"DNYT.Preference.Overlay.DimmingRemoved") &&
        DNYTIsDarkOverlayView(view)) {
        return YES;
    }
    if (DNYTOverlayPreference(@"DNYT.Preference.Overlay.QuickActionsHidden") &&
        DNYTOverlayTokenMatches(token, @[
            @"quickaction", @"quick_action", @"actionbar", @"action_bar"
        ])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ContinueWatchingDisabled") &&
        DNYTOverlayTokenMatches(token, @[
            @"continuewatching", @"continue_watching"
        ])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.AutoplayHidden") &&
        DNYTOverlayTokenMatches(token, @[@"autoplay", @"autonav"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.CaptionsButtonHidden") &&
        DNYTOverlayTokenMatches(token, @[@"caption", @"subtitle", @"closedcaption"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.CastHidden") &&
        (DNYTOverlayTokenMatches(token, @[@"cast", @"airplay", @"routebutton"]) ||
         DNYTMatchesAncestorButton(view, @"playbackRouteButton"))) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.WatermarkHidden") &&
        DNYTOverlayTokenMatches(token, @[@"watermark", @"branding"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.InfoCardsHidden") &&
        DNYTOverlayTokenMatches(token, @[@"infocard", @"info_card", @"cardsbutton"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.EndScreenHidden") &&
        DNYTOverlayTokenMatches(token, @[@"endscreen", @"end_screen"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PlayPauseHidden") &&
        DNYTOverlayTokenMatches(token, @[@"playpause", @"play_pause"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.MoreButtonHidden") &&
        DNYTOverlayTokenMatches(token, @[@"overflowbutton", @"settingsbutton", @"morebutton"])) {
        return YES;
    }
    return NO;
}

static id DNYTProductOverlayModelValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return nil;
    @try {
        SEL selector = NSSelectorFromString(key);
        if ([object respondsToSelector:selector]) {
            return ((id (*)(id, SEL))objc_msgSend)(object, selector);
        }
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL DNYTProductOverlayBoolValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return NO;
    @try {
        return [[object valueForKey:key] boolValue];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL DNYTIsProductOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_product_in_video"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"product"]) {
        return YES;
    }
    return NO;
}

static BOOL DNYTIsTimelyShelfOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_timely_shelf"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"timely_shelf"]) {
        return YES;
    }
    return NO;
}

static BOOL DNYTProductPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    for (NSString *key in @[@"productsInVideoOverlayRenderer",
                            @"productsInVideoEntity",
                            @"productsInVideoEntityModel",
                            @"productCard",
                            @"shoppingAdInfoCardContentRenderer",
                            @"infoCardProduct"]) {
        if (DNYTProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (DNYTProductOverlayBoolValue(object, @"hasProductCard")) {
        return YES;
    }
    if (DNYTProductOverlayBoolValue(
            object, @"hasShoppingAdInfoCardContentRenderer")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"productsinvideo"] ||
         [classToken containsString:@"productinvideo"] ||
         [classToken containsString:@"infocardproduct"] ||
         [classToken containsString:@"shoppingadinfocard"])) {
        return YES;
    }
    return NO;
}

static BOOL DNYTTimelyShelfShoppingPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    if (DNYTProductPayloadMatches(object)) return YES;
    for (NSString *key in @[@"taggedProducts",
                            @"creatorProduct",
                            @"shoppingData"]) {
        if (DNYTProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (DNYTProductOverlayBoolValue(object, @"hasTaggedProducts")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"shopping"] ||
         [classToken containsString:@"taggedproduct"] ||
         [classToken containsString:@"creatorproduct"] ||
         [classToken containsString:@"merchandise"])) {
        return YES;
    }
    for (NSString *key in @[@"overlayIdentifier", @"elementIdentifier"]) {
        id raw = DNYTProductOverlayModelValue(object, key);
        if ([raw isKindOfClass:NSString.class] &&
            [[raw lowercaseString] containsString:@"shopping"]) {
            return YES;
        }
    }
    return NO;
}

static id DNYTTimelyShelfElementsRenderer(id overlay) {
    id controller =
        DNYTProductOverlayModelValue(overlay, @"elementsOverlayViewController");
    return DNYTProductOverlayModelValue(controller, @"renderer");
}

static BOOL DNYTTimelyShelfElementsShopping(id overlay) {
    NSData *data = DNYTProductOverlayModelValue(
        DNYTTimelyShelfElementsRenderer(overlay), @"data");
    if (![data isKindOfClass:NSData.class] || data.length == 0) return NO;
    NSData *marker =
        [@"shopping_timely_shelf" dataUsingEncoding:NSASCIIStringEncoding];
    return [data rangeOfData:marker
                     options:0
                       range:NSMakeRange(0, data.length)].location != NSNotFound;
}

BOOL DNYTProductOverlayMatches(id overlay) {
    if (overlay == nil) return NO;
    NSString *identifier =
        DNYTProductOverlayModelValue(overlay, @"overlayIdentifier");
    if ([identifier isKindOfClass:NSString.class] &&
        DNYTIsProductOverlayIdentifier(identifier)) {
        return YES;
    }
    if (DNYTProductPayloadMatches(overlay)) return YES;
    id renderer = DNYTProductOverlayModelValue(overlay, @"renderer");
    if (renderer == overlay) renderer = nil;
    NSString *rendererIdentifier = nil;
    if (renderer != nil) {
        rendererIdentifier =
            DNYTProductOverlayModelValue(renderer, @"overlayIdentifier");
        if ([rendererIdentifier isKindOfClass:NSString.class] &&
            DNYTIsProductOverlayIdentifier(rendererIdentifier)) {
            return YES;
        }
        if (DNYTProductPayloadMatches(renderer)) return YES;
    }
    BOOL timely =
        ([identifier isKindOfClass:NSString.class] &&
         DNYTIsTimelyShelfOverlayIdentifier(identifier)) ||
        ([rendererIdentifier isKindOfClass:NSString.class] &&
         DNYTIsTimelyShelfOverlayIdentifier(rendererIdentifier));
    if (timely &&
        (DNYTTimelyShelfShoppingPayloadMatches(overlay) ||
         (renderer != nil && DNYTTimelyShelfShoppingPayloadMatches(renderer)) ||
         DNYTTimelyShelfElementsShopping(overlay))) {
        return YES;
    }
    return NO;
}

static BOOL DNYTShouldDropProductOverlay(id overlay) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        DNYTProductOverlayMatches(overlay);
}

static void DNYTForwardProductOverlay(id receiver, SEL selector,
                                         id provider, id overlay,
                                         IMP original) {
    if (DNYTShouldDropProductOverlay(overlay)) return;
    if (original != NULL) {
        ((void (*)(id, SEL, id, id))original)(
            receiver, selector, provider, overlay);
    }
}

static void DNYTProductPillDidAddSubviewHook(UIView *receiver, SEL selector,
                                                UIView *subview) {
    static Class controlsClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controlsClass = NSClassFromString(@"YTMainAppControlsOverlayView");
    });
    IMP original = (controlsClass != Nil &&
                    [receiver isKindOfClass:controlsClass])
        ? OriginalProductPillControlsDidAddSubview
        : OriginalProductPillOverlayDidAddSubview;
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, subview);
    }
    DNYTApplyProductVisibility(subview);
}

static NSArray<NSString *> *DNYTProductPillTokens(void) {
    static NSArray<NSString *> *tokens;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tokens = @[
            @"product_in_video", @"products_in_video",
            @"tagged_product", @"creator_product",
            @"shopping", @"merchandise",
            @"products", @"tagged"
        ];
    });
    return tokens;
}

// "product" only as the start of a word: labels are localized, and Spanish
// "reproductor" (the player's gear is "Configuración del reproductor")
// would otherwise hide it.
static BOOL DNYTProductTokenHasBareProduct(NSString *token) {
    NSUInteger start = 0;
    while (start < token.length) {
        const NSRange found = [token rangeOfString:@"product" options:0
                                             range:NSMakeRange(start, token.length - start)];
        if (found.location == NSNotFound) return NO;
        start = NSMaxRange(found);
        if (found.location > 0 &&
            [NSCharacterSet.letterCharacterSet characterIsMember:[token characterAtIndex:found.location - 1]]) {
            continue;
        }
        NSString *rest = [token substringFromIndex:found.location];
        if ([rest hasPrefix:@"production"] || [rest hasPrefix:@"producer"] || [rest hasPrefix:@"productivity"]) continue;
        return YES;
    }
    return NO;
}

static BOOL DNYTViewLooksLikeProductPill(UIView *view) {
    if (view == nil) return NO;
    // YouTube's own player buttons are never product pills.
    NSString *identifier = view.accessibilityIdentifier;
    if ([identifier hasPrefix:@"id.player."] || [identifier hasPrefix:@"id.autoplay."] ||
        [identifier hasPrefix:@"id.mdx."]) {
        return NO;
    }
    NSString *token = DNYTOverlayToken(view);
    return DNYTOverlayTokenMatches(token, DNYTProductPillTokens()) ||
        DNYTProductTokenHasBareProduct(token);
}

static void DNYTProductHiddenCounted(UIView *view, BOOL willHide) {
    NSNumber *baseline = objc_getAssociatedObject(
        view, DNYTProductHiddenAssociation);
    if (willHide) {
        if (baseline == nil && !view.hidden) DNYTProductHiddenCount++;
    } else if (baseline != nil) {
        if (DNYTProductHiddenCount > 0) DNYTProductHiddenCount--;
    }
}

static BOOL DNYTProductTokenInString(NSString *string) {
    if (string.length == 0) return NO;
    NSString *token = [string lowercaseString];
    return DNYTOverlayTokenMatches(token, DNYTProductPillTokens()) ||
        DNYTProductTokenHasBareProduct(token);
}

static void DNYTProductSetHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"DNYT"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        DNYTProductHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     DNYTProductHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 DNYTProductHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *DNYTFindForeignTextExcept(UIView *view, UIView *skip,
                                               NSUInteger depth) {
    if (view == nil || view == skip || depth > 4) return nil;
    if (view.hidden) return nil;
    if (depth == 0) {
        if (!DNYTProductTokenInString(view.accessibilityLabel) &&
            view.accessibilityLabel.length > 1) {
            return view;
        }
    } else {
        if (DNYTProductTokenInString(view.accessibilityLabel)) {
            return nil;
        }
        if (view.accessibilityLabel.length > 1) return view;
    }
    if (depth > 0) {
        if ([view isKindOfClass:UILabel.class]) {
            if (!DNYTProductTokenInString(((UILabel *)view).text) &&
                ((UILabel *)view).text.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)view;
            if (!DNYTProductTokenInString(button.currentTitle) &&
                button.currentTitle.length > 1) {
                return view;
            }
            if (!DNYTProductTokenInString(button.accessibilityIdentifier) &&
                button.accessibilityIdentifier.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIControl.class]) {
            if (!DNYTProductTokenInString(view.accessibilityIdentifier) &&
                view.accessibilityIdentifier.length > 1) {
                return view;
            }
        }
    }
    for (UIView *subview in view.subviews) {
        UIView *found = DNYTFindForeignTextExcept(subview, skip, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void DNYTHideProductPill(UIView *pill, BOOL hide) {
    DNYTProductHiddenCounted(pill, hide);
    DNYTProductSetHidden(pill, hide);
    if (!hide) return;
    UIView *child = pill;
    for (NSUInteger level = 0; level < 4; level++) {
        UIView *parent = child.superview;
        if (parent == nil || parent == child) break;
        NSString *parentClass = NSStringFromClass(parent.class);
        if ([parentClass containsString:@"VideoPlayerOverlay"] ||
            [parentClass containsString:@"ControlsOverlay"]) {
            break;
        }
        CGFloat h = CGRectGetHeight(parent.bounds);
        if (h <= 0.5 || h > 320.0) {
            if (!DNYTViewLooksLikeProductPill(parent)) break;
        }
        if (DNYTFindForeignTextExcept(parent, child, 0) != nil) break;
        DNYTProductHiddenCounted(parent, YES);
        DNYTProductSetHidden(parent, YES);
        child = parent;
    }
    if (child.superview != nil) {
        [child.superview setNeedsLayout];
    }
}

static void DNYTSetOverlayForcedVisible(UIView *view, BOOL forced) {
    NSDictionary *baseline = objc_getAssociatedObject(
        view,
        DNYTOverlayForcedAssociation
    );
    if (forced) {
        if (baseline == nil) {
            baseline = @{@"hidden": @(view.hidden), @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view,
                                     DNYTOverlayForcedAssociation,
                                     baseline,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = NO;
        view.alpha = 1.0;
    } else if (baseline != nil) {
        view.hidden = [baseline[@"hidden"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view,
                                 DNYTOverlayForcedAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void DNYTApplyOverlayBehavior(UIView *view) {
    NSString *token = DNYTOverlayToken(view);
    BOOL playPause = DNYTOverlayTokenMatches(token, @[
        @"playpause", @"play_pause", @"playbackbutton"
    ]);
    BOOL control = [view isKindOfClass:UIControl.class] ||
        DNYTOverlayTokenMatches(token, @[@"control", @"button"]);
    BOOL force = (DNYTOverlayPreference(@"DNYT.Preference.Overlay.AlwaysShowPlayPause") && playPause) ||
        (DNYTOverlayPreference(@"DNYT.Preference.Overlay.AlwaysShowControls") && control);
    DNYTSetOverlayForcedVisible(view, force);

    BOOL previousNext = DNYTOverlayTokenMatches(
        token, DNYTPreviousNextTokens());
    BOOL disablePreviousNext = DNYTOverlayPreference(
        @"DNYT.Preference.Overlay.PreviousNextDisabled");
    if ([view isKindOfClass:UIControl.class]) {
        UIControl *controlView = (UIControl *)view;
        NSNumber *baseline = objc_getAssociatedObject(
            view,
            DNYTOverlayEnabledAssociation
        );
        if (disablePreviousNext && previousNext) {
            if (baseline == nil) {
                objc_setAssociatedObject(view,
                                         DNYTOverlayEnabledAssociation,
                                         @(controlView.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            controlView.enabled = NO;
            controlView.alpha = 0.35;
        } else if (baseline != nil) {
            controlView.enabled = baseline.boolValue;
            controlView.alpha = 1.0;
            objc_setAssociatedObject(view,
                                     DNYTOverlayEnabledAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (previousNext) {
        UIView *container = view.superview;
        if ([NSStringFromClass(container.class)
                containsString:@"TransportControlsButtonView"]) {
            DNYTSetPreviousNextContainerEnabled(container,
                                                   !disablePreviousNext);
        }
    }

    NSValue *transform = objc_getAssociatedObject(
        view,
        DNYTOverlayTransformAssociation
    );
    if (DNYTOverlayPreference(@"DNYT.Preference.Overlay.CompactPreviousNext") && previousNext) {
        if (transform == nil) {
            objc_setAssociatedObject(view,
                                     DNYTOverlayTransformAssociation,
                                     [NSValue valueWithCGAffineTransform:view.transform],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.transform = CGAffineTransformScale(
            transform != nil ? transform.CGAffineTransformValue : view.transform,
            0.78,
            0.78
        );
    } else if (transform != nil) {
        view.transform = transform.CGAffineTransformValue;
        objc_setAssociatedObject(view,
                                 DNYTOverlayTransformAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:UITapGestureRecognizer.class] ||
            ((UITapGestureRecognizer *)recognizer).numberOfTapsRequired < 2) {
            continue;
        }
        NSNumber *baseline = objc_getAssociatedObject(
            recognizer,
            DNYTDoubleTapAssociation
        );
        if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.DoubleTapDisabled")) {
            if (baseline == nil) {
                objc_setAssociatedObject(recognizer,
                                         DNYTDoubleTapAssociation,
                                         @(recognizer.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            recognizer.enabled = NO;
        } else if (baseline != nil) {
            recognizer.enabled = baseline.boolValue;
            objc_setAssociatedObject(recognizer,
                                     DNYTDoubleTapAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void DNYTApplyOverlayTree(UIView *view) {
    DNYTApplyOverlayBehavior(view);
    DNYTSetOverlayHidden(view, DNYTOverlayShouldHide(view));
    for (UIView *subview in view.subviews) {
        DNYTApplyOverlayTree(subview);
    }
}

static void DNYTApplyOverlaySelectors(id overlay) {
    NSDictionary<NSString *, NSString *> *selectors = @{
        @"autoplaySwitch": @"DNYT.Preference.Overlay.AutoplayHidden",
        @"autoplayButton": @"DNYT.Preference.Overlay.AutoplayHidden",
        @"captionsButton": @"DNYT.Preference.Overlay.CaptionsButtonHidden",
        @"closedCaptionsButton": @"DNYT.Preference.Overlay.CaptionsButtonHidden",
        @"castButton": @"DNYT.Preference.Overlay.CastHidden",
        @"playbackRouteButton": @"DNYT.Preference.Overlay.CastHidden",
        @"closedCaptionsOrSubtitlesButton": @"DNYT.Preference.Overlay.CaptionsButtonHidden",
        @"infoCardButton": @"DNYT.Preference.Overlay.InfoCardsHidden",
        @"watermarkView": @"DNYT.Preference.Overlay.WatermarkHidden",
        @"featuredChannelWatermarkImageView": @"DNYT.Preference.Overlay.WatermarkHidden",
        @"endscreenView": @"DNYT.Preference.Overlay.EndScreenHidden",
        @"creatorEndscreenView": @"DNYT.Preference.Overlay.EndScreenHidden",
        @"playPauseButton": @"DNYT.Preference.Overlay.PlayPauseHidden",
        @"overflowButton": @"DNYT.Preference.Overlay.MoreButtonHidden",
        @"settingsButton": @"DNYT.Preference.Overlay.MoreButtonHidden"
    };
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if (![overlay respondsToSelector:selector]) {
            continue;
        }
        id value = ((id (*)(id, SEL))objc_msgSend)(overlay, selector);
        if ([value isKindOfClass:UIView.class]) {
            DNYTSetOverlayHidden(value,
                                   DNYTFeatureEnabled(selectors[name]));
        }
    }
}

static void DNYTSweepProductViews(UIView *root, BOOL hide) {
    if (root == nil) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count != 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden &&
            objc_getAssociatedObject(view,
                                     DNYTProductHiddenAssociation) != nil) {
            if (!hide) {
                DNYTProductHiddenCounted(view, NO);
                DNYTProductSetHidden(view, NO);
            } else {
                continue;
            }
        }
        if (hide && DNYTViewLooksLikeProductPill(view)) {
            DNYTHideProductPill(view, YES);
            continue;
        }
        if (!hide &&
            objc_getAssociatedObject(view,
                                     DNYTProductHiddenAssociation) != nil) {
            DNYTProductHiddenCounted(view, NO);
            DNYTProductSetHidden(view, NO);
        }
        [stack addObjectsFromArray:view.subviews];
    }
}

static void DNYTApplyProductVisibility(UIView *root) {
    if (root == nil) return;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden")) {
        DNYTSweepProductViews(root, YES);
    } else if (DNYTProductHiddenCount > 0) {
        DNYTSweepProductViews(root, NO);
        if (DNYTProductHiddenCount > 0) {
            DNYTProductHiddenCount = 0;
        }
    }
}

BOOL DNYTProductIdentifierMatches(NSString *identifier) {
    if (identifier.length == 0) return NO;
    return DNYTProductTokenInString(identifier);
}

static id DNYTElementsValue(id object, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL DNYTNodeIsInVideoSubtitle(id node) {
    id controller = DNYTElementsValue(node, @"nodeController");
    for (NSUInteger depth = 0; controller != nil && depth < 8; depth++) {
        id component = DNYTElementsValue(controller, @"owningComponent");
        if (component != nil) {
            NSString *uri = [DNYTElementsValue(component, @"templateURI") description];
            return [uri hasPrefix:@"video_subtitle.eml"];
        }
        controller = DNYTElementsValue(controller, @"parent");
    }
    return NO;
}

static BOOL DNYTSubtitleSeparatorCharacter(unichar character, BOOL *bullet) {
    if (character == 0x2022 || character == 0x00B7) {
        *bullet = YES;
        return YES;
    }
    return [NSCharacterSet.whitespaceCharacterSet characterIsMember:character];
}

static NSArray<NSValue *> *DNYTSubtitleSeparators(NSString *string) {
    NSMutableArray<NSValue *> *separators = [NSMutableArray array];
    NSUInteger length = string.length;
    for (NSUInteger index = 0; index < length;) {
        BOOL bullet = NO;
        NSUInteger start = index;
        while (index < length &&
               DNYTSubtitleSeparatorCharacter([string characterAtIndex:index], &bullet)) {
            index++;
        }
        if (index == start) {
            index++;
            continue;
        }
        if (index - start >= 2 || bullet) {
            [separators addObject:[NSValue valueWithRange:NSMakeRange(start, index - start)]];
        }
    }
    return separators;
}

static BOOL DNYTIsProductCount(NSString *segment) {
    NSString *text = [segment lowercaseString];
    if (text.length == 0 ||
        ![NSCharacterSet.decimalDigitCharacterSet characterIsMember:[text characterAtIndex:0]] ||
        !DNYTProductTokenHasBareProduct(text)) {
        return NO;
    }
    NSArray<NSString *> *words = [text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet];
    return words.count <= 2;
}

NSAttributedString *DNYTSubtitleWithoutProductCount(id node, NSAttributedString *text) {
    if (![text isKindOfClass:NSAttributedString.class] || text.length == 0 ||
        [text.string rangeOfString:@"product"
                           options:NSCaseInsensitiveSearch].location == NSNotFound ||
        !DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden")) {
        return text;
    }
    NSString *string = text.string;
    NSArray<NSValue *> *separators = DNYTSubtitleSeparators(string);
    NSMutableArray<NSValue *> *pieces = [NSMutableArray array];
    NSMutableIndexSet *counts = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *gaps = [NSMutableIndexSet indexSet];
    NSUInteger start = 0;
    for (NSUInteger slot = 0; slot <= separators.count; slot++) {
        NSRange separator = slot < separators.count ? separators[slot].rangeValue
                                                    : NSMakeRange(string.length, 0);
        NSRange segment = NSMakeRange(start, separator.location - start);
        if (segment.length != 0) {
            if (DNYTIsProductCount([string substringWithRange:segment])) {
                [counts addIndex:pieces.count];
            }
            [pieces addObject:[NSValue valueWithRange:segment]];
        }
        if (separator.length != 0) {
            [gaps addIndex:pieces.count];
            [pieces addObject:[NSValue valueWithRange:separator]];
        }
        start = NSMaxRange(separator);
    }
    if (counts.count == 0 || !DNYTNodeIsInVideoSubtitle(node)) return text;

    NSMutableAttributedString *filtered = [NSMutableAttributedString new];
    BOOL leading = separators.count != 0 && separators.firstObject.rangeValue.location == 0;
    BOOL kept = NO;
    NSRange pending = NSMakeRange(NSNotFound, 0);
    for (NSUInteger index = 0; index < pieces.count; index++) {
        NSRange range = pieces[index].rangeValue;
        if ([gaps containsIndex:index]) {
            pending = range;
            continue;
        }
        if ([counts containsIndex:index]) continue;
        if (pending.location != NSNotFound && (kept || leading)) {
            [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
        }
        [filtered appendAttributedString:[text attributedSubstringFromRange:range]];
        kept = YES;
        pending = NSMakeRange(NSNotFound, 0);
    }
    BOOL trailing = separators.count != 0 &&
        NSMaxRange(separators.lastObject.rangeValue) == string.length;
    if (trailing && pending.location != NSNotFound && (kept || leading)) {
        [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
    }
    return filtered;
}

static IMP OriginalTextNodeSetNodeController;

static void DNYTTextNodeSetNodeController(id receiver, SEL selector, id controller) {
    if (OriginalTextNodeSetNodeController != NULL) {
        ((void (*)(id, SEL, id))OriginalTextNodeSetNodeController)(receiver, selector,
                                                                   controller);
    }
    NSAttributedString *text = DNYTElementsValue(receiver, @"attributedText");
    NSAttributedString *filtered = DNYTSubtitleWithoutProductCount(receiver, text);
    if (filtered != text) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            receiver, NSSelectorFromString(@"setAttributedText:"), filtered);
    }
}

BOOL DNYTViewIsInsidePlayerOverlay(UIView *view) {
    NSUInteger depth = 0;
    for (UIView *node = view; node != nil && depth < 12;
         node = node.superview, depth++) {
        NSString *className = NSStringFromClass(node.class);
        if ([className isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
            [className isEqualToString:@"YTMainAppControlsOverlayView"]) {
            return YES;
        }
    }
    return NO;
}

void DNYTHideProductSubtree(UIView *root) {
    if (root == nil || !DNYTViewIsInsidePlayerOverlay(root)) return;
    DNYTSweepProductViews(root, YES);
}

static void DNYTVideoOverlayLayout(UIView *receiver, SEL selector) {
    if (OriginalVideoOverlayLayout != NULL) {
        ((void (*)(id, SEL))OriginalVideoOverlayLayout)(receiver, selector);
    }
    DNYTApplyOverlaySelectors(receiver);
    DNYTApplyProductVisibility(receiver);
    if (DNYTOverlayPreference(@"DNYT.Preference.Overlay.DimmingRemoved")) {
        for (UIView *subview in receiver.subviews) {
            if (DNYTIsDarkOverlayView(subview)) {
                DNYTSetOverlayHidden(subview, YES);
            }
        }
    }
}

static void DNYTDidUpdatePlayerOverlayContent(id receiver, SEL selector,
                                                 id provider, id overlay) {
    DNYTForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalDidUpdatePlayerOverlayContent);
}

static BOOL DNYTHasProductsInVideoOverlay(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden")) return NO;
    return OriginalHasProductsInVideoOverlay != NULL &&
        ((BOOL (*)(id, SEL))OriginalHasProductsInVideoOverlay)(receiver, selector);
}

static id DNYTProductsInVideoOverlay(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden")) return nil;
    return OriginalProductsInVideoOverlay == NULL ? nil :
        ((id (*)(id, SEL))OriginalProductsInVideoOverlay)(receiver, selector);
}

static void DNYTTimelyShelfDidInsert(id receiver, SEL selector,
                                         id provider, id overlay) {
    DNYTForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidInsert);
}

static void DNYTTimelyShelfDidUpdate(id receiver, SEL selector,
                                        id provider, id overlay) {
    DNYTForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidUpdate);
}

static void DNYTUpdateTimelyShelfOverlay(id receiver, SEL selector,
                                            id overlay) {
    if (DNYTShouldDropProductOverlay(overlay)) {
        return;
    }
    if (OriginalUpdateTimelyShelfOverlay != NULL) {
        ((void (*)(id, SEL, id))OriginalUpdateTimelyShelfOverlay)(
            receiver, selector, overlay);
    }
}

static BOOL DNYTTimelyShelfOverlayIsProduct(id overlay) {
    if (overlay == nil) return NO;
    id renderer = DNYTTimelyShelfElementsRenderer(overlay);
    if (renderer == nil) return DNYTProductOverlayMatches(overlay);
    NSNumber *cached =
        objc_getAssociatedObject(renderer, DNYTTimelyShelfProductAssociation);
    if (cached == nil) {
        cached = @(DNYTProductOverlayMatches(overlay));
        objc_setAssociatedObject(renderer, DNYTTimelyShelfProductAssociation,
                                 cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return cached.boolValue;
}

static BOOL DNYTTimelyShelfShowsProduct(id manager) {
    if (manager == nil) return NO;
    id active =
        DNYTProductOverlayModelValue(manager, @"activeTimelyShelfOverlay");
    if (active != nil) return DNYTTimelyShelfOverlayIsProduct(active);
    if (DNYTProductOverlayBoolValue(manager,
                                      @"isIosMultipleTimelyShelvesEnabled")) {
        return NO;
    }
    NSDictionary *shelves =
        DNYTProductOverlayModelValue(manager, @"timelyShelfDictionary");
    if (![shelves isKindOfClass:NSDictionary.class]) return NO;
    for (id overlay in shelves.allValues) {
        if (DNYTTimelyShelfOverlayIsProduct(overlay)) return YES;
    }
    return NO;
}

static id DNYTTimelyShelfManagerForOwner(id owner) {
    SEL managerSelector = NSSelectorFromString(@"timelyShelfStateManager");
    if (![owner respondsToSelector:managerSelector] &&
        [owner respondsToSelector:@selector(delegate)]) {
        owner = ((id (*)(id, SEL))objc_msgSend)(owner, @selector(delegate));
    }
    if (![owner respondsToSelector:managerSelector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(owner, managerSelector);
}

static void DNYTUpdateTimelyShelfStateWith(id receiver, SEL selector,
                                              NSInteger state) {
    if (state != DNYTTimelyShelfStateHidden &&
        DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        DNYTTimelyShelfShowsProduct(receiver)) {
        state = DNYTTimelyShelfStateHidden;
    }
    if (OriginalUpdateTimelyShelfStateWith != NULL) {
        ((void (*)(id, SEL, NSInteger))OriginalUpdateTimelyShelfStateWith)(
            receiver, selector, state);
    }
}

static void DNYTTimelyShelfFrame(id receiver, SEL selector,
                                    id shelf, CGRect overlayBounds) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        DNYTTimelyShelfOverlayIsProduct(shelf)) {
        id view = DNYTProductOverlayModelValue(shelf, @"overlayView");
        if ([view isKindOfClass:UIView.class]) {
            UIView *shelfView = (UIView *)view;
            DNYTProductHiddenCounted(shelfView, YES);
            DNYTProductSetHidden(shelfView, YES);
            shelfView.frame = CGRectZero;
        }
        return;
    }
    if (OriginalTimelyShelfFrame != NULL) {
        ((void (*)(id, SEL, id, CGRect))OriginalTimelyShelfFrame)(
            receiver, selector, shelf, overlayBounds);
    }
}

static CGFloat DNYTTimelyShelfHeightHook(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        DNYTTimelyShelfShowsProduct(
            DNYTTimelyShelfManagerForOwner(receiver))) {
        return 0.0;
    }
    static Class barClass;
    static Class inputClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        barClass = NSClassFromString(@"YTPlayerBarController");
        inputClass = NSClassFromString(@"YTPlayerBarLayoutInput");
    });
    IMP original = OriginalTimelyShelfHeightVC;
    if (barClass != Nil && [receiver isKindOfClass:barClass]) {
        original = OriginalTimelyShelfHeightBar;
    } else if (inputClass != Nil && [receiver isKindOfClass:inputClass]) {
        original = OriginalTimelyShelfHeightInput;
    }
    return original == NULL ? 0.0 :
        ((CGFloat (*)(id, SEL))original)(receiver, selector);
}

static BOOL DNYTShouldHidePreviousButton(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PreviousNextHidden")) return YES;
    // seeking works without a previous video
    if (DNYTPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHidePreviousButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHidePreviousButton)(
            receiver, selector);
}

static BOOL DNYTShouldHideNextButton(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PreviousNextHidden")) return YES;
    if (DNYTPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHideNextButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHideNextButton)(
            receiver, selector);
}

static void DNYTSetPreviousButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetPreviousButtonEnabled)(
        receiver, selector, enabled || DNYTPreviousNextSeekSeconds() > 0);
    DNYTApplyPreviousNextVisibility(
        receiver,
        DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PreviousNextHidden"));
}

static void DNYTSetNextButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetNextButtonEnabled)(
        receiver, selector, enabled || DNYTPreviousNextSeekSeconds() > 0);
    DNYTApplyPreviousNextVisibility(
        receiver,
        DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PreviousNextHidden"));
}

static BOOL DNYTPlayerBarShouldShow(id receiver, SEL selector, id controller) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProgressAlwaysVisible")) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, id))OriginalPlayerBarShouldShow)(receiver, selector, controller);
}

static BOOL DNYTAutonavFlag(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static void DNYTAutonavShowEndscreen(id receiver, SEL selector) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Overlay.AutoplayPromptHidden")) {
        if (OriginalAutonavShowEndscreen != NULL) {
            ((void (*)(id, SEL))OriginalAutonavShowEndscreen)(receiver, selector);
        }
        return;
    }
    SEL delegateGetter = NSSelectorFromString(@"endscreenDelegate");
    id delegate = [receiver respondsToSelector:delegateGetter] ?
        ((id (*)(id, SEL))objc_msgSend)(receiver, delegateGetter) : nil;
    SEL play = NSSelectorFromString(@"playAutonav");
    if ((DNYTAutonavFlag(receiver, @"shouldAutonavInBackground") ||
         DNYTAutonavFlag(receiver, @"shouldStartCountdown")) &&
        !DNYTAutonavFlag(delegate, @"isVideoInSingleLoop") &&
        [receiver respondsToSelector:play]) {
        ((void (*)(id, SEL))objc_msgSend)(receiver, play);
    }
}

static void DNYTApplyWatermarkNode(id node) {
    BOOL hide = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.WatermarkHidden");
    if (!hide && objc_getAssociatedObject(node, DNYTWatermarkNodeAssociation) == nil) return;
    objc_setAssociatedObject(node, DNYTWatermarkNodeAssociation, hide ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(node, NSSelectorFromString(@"setHidden:"), hide);
}

static void DNYTWatermarkNodeApply(id receiver, SEL selector) {
    if (OriginalWatermarkNodeApply != NULL) {
        ((void (*)(id, SEL))OriginalWatermarkNodeApply)(receiver, selector);
    }
    SEL getter = NSSelectorFromString(@"accessibilityIdentifier");
    if (![receiver respondsToSelector:getter] ||
        ![receiver respondsToSelector:NSSelectorFromString(@"setHidden:")]) {
        return;
    }
    id identifier = ((id (*)(id, SEL))objc_msgSend)(receiver, getter);
    if (![identifier isKindOfClass:NSString.class] || ![identifier isEqualToString:@"watermark_image"]) return;
    if (NSThread.isMainThread) {
        DNYTApplyWatermarkNode(receiver);
        return;
    }
    __weak id weakNode = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        id node = weakNode;
        if (node != nil) DNYTApplyWatermarkNode(node);
    });
}

static NSString *const DNYTFullscreenActionsKey =
    @"DNYT.Preference.Overlay.FullscreenActionsHidden";

static CGFloat const DNYTFullscreenActionsReservedHeight = 34.0;

static IMP OriginalFullscreenActionsLayout;
static IMP OriginalFullscreenEngagementLayout;
static IMP OriginalFullscreenActionBarHeight;
static IMP OriginalFullscreenActionsSizeThatFits;
static void DNYTApplyHidden(UIView *view, NSString *key) {
    const BOOL hidden = DNYTFeatureEnabled(key);
    if (view.hidden != hidden) view.hidden = hidden;
}

// Fullscreen bar (under the progress bar): a pill of buttons on the left and
// More videos on the right, both built from Elements nodes. Hidden buttons are
// collapsed to zero width so the pill shrinks to the ones left.
typedef struct { NSInteger unit; CGFloat value; } DNYTDimension;
static const void *DNYTFullscreenCollapsedKey = &DNYTFullscreenCollapsedKey;
static const void *DNYTFullscreenWidthsKey = &DNYTFullscreenWidthsKey;

static id DNYTFullscreenGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return object != nil && [object respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void DNYTFullscreenRelayout(id node) {
    for (id current = node; current != nil; current = DNYTFullscreenGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}

static BOOL DNYTFullscreenCollapse(id node, BOOL collapse) {
    if (node == nil) return NO;
    if ([objc_getAssociatedObject(node, DNYTFullscreenCollapsedKey) boolValue] == collapse) return NO;
    id style = DNYTFullscreenGet(node, @"style");
    NSArray<NSString *> *names = @[@"width", @"minWidth", @"maxWidth"];
    if (collapse) {
        NSMutableArray *saved = [NSMutableArray array];
        for (NSString *name in names) {
            SEL getter = NSSelectorFromString(name);
            DNYTDimension value = {0, 0};
            if ([style respondsToSelector:getter]) {
                value = ((DNYTDimension (*)(id, SEL))objc_msgSend)(style, getter);
            }
            [saved addObject:[NSValue valueWithBytes:&value objCType:@encode(DNYTDimension)]];
        }
        objc_setAssociatedObject(node, DNYTFullscreenWidthsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSValue *> *saved = objc_getAssociatedObject(node, DNYTFullscreenWidthsKey);
    for (NSUInteger index = 0; index < names.count; index++) {
        NSString *name = names[index];
        SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:",
            [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]]);
        if (![style respondsToSelector:setter]) continue;
        DNYTDimension value = {1, 0};
        if (!collapse) {
            value = (DNYTDimension){0, 0};
            if (index < saved.count) [saved[index] getValue:&value];
        }
        ((void (*)(id, SEL, DNYTDimension))objc_msgSend)(style, setter, value);
    }
    SEL hidden = NSSelectorFromString(@"setHidden:");
    if ([node respondsToSelector:hidden]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, hidden, collapse);
    objc_setAssociatedObject(node, DNYTFullscreenCollapsedKey, @(collapse), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static NSString *DNYTFullscreenID(id node) {
    id value = DNYTFullscreenGet(node, @"accessibilityIdentifier");
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSArray *DNYTFullscreenChildren(id node) {
    NSArray *children = DNYTFullscreenGet(node, @"yogaChildren");
    return [children isKindOfClass:NSArray.class] ? children : @[];
}

// The bar's nodes:
//   root > wrapper > [pill, spacer, More videos]
//   pill > [glass, wrapper > like, wrapper > dislike, ..., wrapper > ⋯]
// Wrappers have no size of their own; each button is the one node inside.
static id DNYTFullscreenButton(id slot) {
    if (DNYTFullscreenID(slot).length != 0) return slot;
    for (id child in DNYTFullscreenChildren(slot)) {
        if (DNYTFullscreenID(child).length != 0) return child;
    }
    return nil;
}

static BOOL DNYTFullscreenIsPill(id group) {
    for (id slot in DNYTFullscreenChildren(group)) {
        if ([DNYTFullscreenID(DNYTFullscreenButton(slot)) isEqualToString:@"id.video.like.button"]) return YES;
    }
    return NO;
}

// Some bars have no Like button (iPad, some videos: just ⋯ and chat). Then the pill is the
// first group holding any of YouTube's bar buttons.
static BOOL DNYTFullscreenHasBarButton(id group) {
    static NSSet<NSString *> *ids;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ids = [NSSet setWithArray:@[@"id.video.like.button", @"id.video.dislike.button", @"id.video.add_to.button",
                                    @"id.video.share.button", @"id.player.chat.toggle.button", @"id.elements.button"]];
    });
    for (id slot in DNYTFullscreenChildren(group)) {
        NSString *identifier = DNYTFullscreenID(DNYTFullscreenButton(slot));
        if (identifier != nil && [ids containsObject:identifier]) return YES;
    }
    return NO;
}

static const void *DNYTFullscreenNameKey = &DNYTFullscreenNameKey;

// DNYT's buttons in the fullscreen zone, as [{id, width}] in their own
// order. Each gets a gap of that width in YouTube's pill, placed by the saved
// order (which names YouTube's buttons and ours), and OverlayButtonHost lays
// the button over it. The gap is a margin on the YouTube button next to it.
// Extra nodes in the pill never become real subnodes, and Texture crashes
// when it later inserts a button at a position counted with them.
NSArray<NSDictionary *> *DNYTFullscreenGroups = nil;

typedef struct {
    DNYTDimension top, left, bottom, right, start, end, horizontal, vertical, all;
} DNYTEdgeInsets;

static const void *DNYTFullscreenMarginKey = &DNYTFullscreenMarginKey;
static const void *DNYTFullscreenGapKey = &DNYTFullscreenGapKey;
static __weak id DNYTFullscreenLivePill;
// group id -> {slot, offset, width, gap, after}
static NSDictionary<NSString *, NSDictionary *> *DNYTFullscreenAnchors;

// Finds element's spot in a layout tree, relative to the tree's node.
static BOOL DNYTFindInLayout(id layout, id element, CGPoint origin, int depth, CGRect *frame) {
    if (layout == nil || depth > 6) return NO;
    for (id sublayout in DNYTFullscreenGet(layout, @"sublayouts")) {
        CGPoint position = ((CGPoint (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"position"));
        CGSize size = ((CGSize (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"size"));
        CGPoint at = CGPointMake(origin.x + (isfinite(position.x) ? position.x : 0.0),
                                 origin.y + (isfinite(position.y) ? position.y : 0.0));
        if (DNYTFullscreenGet(sublayout, @"layoutElement") == element) {
            *frame = (CGRect){at, size};
            return YES;
        }
        if (DNYTFindInLayout(sublayout, element, at, depth + 1, frame)) return YES;
    }
    return NO;
}

// Where the gap for one of our buttons is, in view's coordinates. It comes
// from the spot of the YouTube button it sits beside in the pill's last layout.
// YES when YouTube's fullscreen pill is mirrored (right-to-left languages): our groups then go
// into it in the opposite order, so each still sits in its own gap.
static BOOL DNYTFullscreenRTL;
// YouTube's ⋯ in the fullscreen bar (a Texture node): only its menu gets DNYT's ⋯ rows.
static __weak id DNYTFullscreenOverflowButton;
BOOL DNYTIsFullscreenOverflowSource(UIView *view) {
    id button = DNYTFullscreenOverflowButton;
    SEL loaded = NSSelectorFromString(@"isNodeLoaded");
    if (button == nil || view == nil || ![button respondsToSelector:loaded] ||
        !((BOOL (*)(id, SEL))objc_msgSend)(button, loaded)) return NO;
    UIView *own = DNYTFullscreenGet(button, @"view");
    if (![own isKindOfClass:UIView.class]) return NO;
    return view == own || [view isDescendantOfView:own];
}
BOOL DNYTFullscreenPillMirrored(void) { return DNYTFullscreenRTL; }

BOOL DNYTFullscreenGroupFrame(NSString *group, UIView *view, CGRect *frame) {
    NSDictionary *anchor = DNYTFullscreenAnchors[group];
    id pill = DNYTFullscreenLivePill;
    id slot = anchor[@"slot"];
    if (slot == nil || pill == nil || view == nil) return NO;
    SEL loaded = NSSelectorFromString(@"isNodeLoaded");
    if (![pill respondsToSelector:loaded] || !((BOOL (*)(id, SEL))objc_msgSend)(pill, loaded)) return NO;
    CALayer *layer = DNYTFullscreenGet(pill, @"layer");
    if (![layer isKindOfClass:CALayer.class]) return NO;
    BOOL inside = NO;
    for (CALayer *current = layer; current != nil; current = current.superlayer) {
        if (current == view.layer) { inside = YES; break; }
    }
    id layout = DNYTFullscreenGet(pill, @"calculatedLayout");
    CGRect local;
    if (!inside || !DNYTFindInLayout(layout, slot, CGPointZero, 0, &local)) return NO;
    const CGFloat width = [anchor[@"width"] doubleValue];
    const CGFloat offset = [anchor[@"offset"] doubleValue];
    if (width < 1.0) return NO;
    const BOOL after = [anchor[@"after"] boolValue];
    const CGFloat gap = [anchor[@"gap"] doubleValue];
    // A mirrored pill (right-to-left languages) runs from the right: the room before a button is
    // on its right, the room after the last one on its left.
    const CGFloat x = [anchor[@"rtl"] boolValue]
        ? (after ? CGRectGetMinX(local) - offset - width : CGRectGetMaxX(local) + gap - offset - width)
        : (after ? CGRectGetMaxX(local) + offset : CGRectGetMinX(local) - gap + offset);
    CGFloat midY = CGRectGetMidY(local);
    if (CGRectGetHeight(local) < 1.0 && layout != nil) {
        midY = ((CGSize (*)(id, SEL))objc_msgSend)(layout, NSSelectorFromString(@"size")).height / 2.0;
    }
    *frame = [layer convertRect:CGRectMake(x, midY - 24.0, width, 48.0) toLayer:view.layer];
    return YES;
}

// Adds our gap to the margin YouTube gave the button. Yoga uses start/end
// over left/right when they're set. Returns YES when it changed.
static BOOL DNYTSetSlotGap(id slot, CGFloat before, CGFloat after, BOOL rtl) {
    NSArray *applied = objc_getAssociatedObject(slot, DNYTFullscreenGapKey);
    NSArray *wanted = @[@(before), @(after), @(rtl && (before > 0.0 || after > 0.0))];
    if ([applied ?: @[@0.0, @0.0, @NO] isEqualToArray:wanted]) return NO;
    id style = DNYTFullscreenGet(slot, @"style");
    SEL getter = NSSelectorFromString(@"margin");
    SEL setter = NSSelectorFromString(@"setMargin:");
    if (![style respondsToSelector:getter] || ![style respondsToSelector:setter]) return NO;
    DNYTEdgeInsets margin;
    NSValue *saved = objc_getAssociatedObject(slot, DNYTFullscreenMarginKey);
    if (saved == nil) {
        margin = ((DNYTEdgeInsets (*)(id, SEL))objc_msgSend)(style, getter);
        objc_setAssociatedObject(slot, DNYTFullscreenMarginKey,
                                 [NSValue valueWithBytes:&margin objCType:@encode(DNYTEdgeInsets)],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        [saved getValue:&margin];
    }
    // Before and after in the pill's order: on a mirrored pill, without start/end, that's right and left.
    DNYTDimension *leading = margin.start.unit != 0 ? &margin.start : (rtl ? &margin.right : &margin.left);
    DNYTDimension *trailing = margin.end.unit != 0 ? &margin.end : (rtl ? &margin.left : &margin.right);
    if (before > 0.0) *leading = (DNYTDimension){1, (leading->unit == 1 ? leading->value : 0.0) + before};
    if (after > 0.0) *trailing = (DNYTDimension){1, (trailing->unit == 1 ? trailing->value : 0.0) + after};
    ((void (*)(id, SEL, DNYTEdgeInsets))objc_msgSend)(style, setter, margin);
    objc_setAssociatedObject(slot, DNYTFullscreenGapKey, wanted, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

// Puts YouTube's buttons in the saved order and gives ours their gaps. Buttons
// the order doesn't name keep their place after the named ones; ours not named
// go last. The reorder is done after the current layout pass. Returns YES when
// a gap changed.
static BOOL DNYTOrderFullscreenPill(id pill, NSArray *slots, NSArray<NSString *> *keys) {
    NSArray *children = DNYTFullscreenChildren(pill);
    NSArray *order = DNYTPreferenceObject(@"DNYT.Preference.Fullscreen.Order");
    if (![order isKindOfClass:NSArray.class]) order = @[];
    NSMutableDictionary<NSString *, NSNumber *> *widths = [NSMutableDictionary dictionary];
    for (NSDictionary *group in DNYTFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (identifier.length != 0 && [group[@"width"] doubleValue] > 0.0) widths[identifier] = group[@"width"];
    }
    NSMutableArray *sequence = [NSMutableArray array];
    for (id name in order) {
        if (![name isKindOfClass:NSString.class]) continue;
        id item = widths[name] != nil ? name : nil;
        if (item == nil && slots.count == keys.count) {
            NSUInteger index = [keys indexOfObject:name];
            if (index != NSNotFound) item = slots[index];
        }
        if (item != nil && ![sequence containsObject:item]) [sequence addObject:item];
    }
    // YouTube buttons the saved order doesn't name (e.g. live chat replay) go just before ⋯,
    // which YouTube always keeps last, instead of after it.
    NSUInteger overflowIndex = slots.count == keys.count ? [keys indexOfObject:@"Overflow"] : NSNotFound;
    id overflowSlot = overflowIndex != NSNotFound ? slots[overflowIndex] : nil;
    for (id slot in slots) {
        if ([sequence containsObject:slot]) continue;
        NSUInteger at = overflowSlot != nil ? [sequence indexOfObject:overflowSlot] : NSNotFound;
        if (at != NSNotFound) [sequence insertObject:slot atIndex:at];
        else [sequence addObject:slot];
    }
    for (NSDictionary *group in DNYTFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (widths[identifier] != nil && ![sequence containsObject:identifier]) [sequence addObject:identifier];
    }
    // Our groups run up to the next YouTube button, or after the last one.
    NSMutableDictionary<NSString *, NSDictionary *> *anchors = [NSMutableDictionary dictionary];
    NSMapTable *before = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray *sorted = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *pending = [NSMutableArray array];
    CGFloat run = 0.0;
    for (id item in sequence) {
        if ([item isKindOfClass:NSString.class]) {
            [pending addObject:@{@"id": item, @"offset": @(run)}];
            run += widths[item].doubleValue;
            continue;
        }
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": item, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @NO};
        }
        if (run > 0.0) [before setObject:@(run) forKey:item];
        [pending removeAllObjects];
        run = 0.0;
        [sorted addObject:item];
    }
    id last = sorted.lastObject;
    if (last != nil) {
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": last, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @YES};
        }
    }
    // A mirrored pill (right-to-left languages): its buttons run from the right in YouTube's last
    // layout, so our gaps and buttons go the other way too.
    BOOL rtl = UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGRect firstFrame, lastFrame;
    id layout = DNYTFullscreenGet(pill, @"calculatedLayout");
    if (sorted.count >= 2 && DNYTFindInLayout(layout, sorted.firstObject, CGPointZero, 0, &firstFrame) &&
        DNYTFindInLayout(layout, sorted.lastObject, CGPointZero, 0, &lastFrame) &&
        fabs(CGRectGetMidX(firstFrame) - CGRectGetMidX(lastFrame)) > 1.0) {
        rtl = CGRectGetMidX(firstFrame) > CGRectGetMidX(lastFrame);
    }
    DNYTFullscreenRTL = rtl;
    for (NSString *group in anchors.allKeys) {
        NSMutableDictionary *entry = [anchors[group] mutableCopy];
        entry[@"rtl"] = @(rtl);
        anchors[group] = entry;
    }
    BOOL changed = NO;
    for (id slot in slots) {
        changed |= DNYTSetSlotGap(slot, [[before objectForKey:slot] doubleValue],
                                    slot == last && pending.count != 0 ? run : 0.0, rtl);
    }
    DNYTFullscreenAnchors = anchors;

    // Everything else (the glass) keeps its side of the buttons.
    NSMutableArray *leading = [NSMutableArray array];
    NSMutableArray *trailing = [NSMutableArray array];
    BOOL seen = NO;
    for (id child in children) {
        if ([slots containsObject:child]) seen = YES;
        else [seen ? trailing : leading addObject:child];
    }
    NSMutableArray *next = [leading mutableCopy];
    [next addObjectsFromArray:sorted];
    [next addObjectsFromArray:trailing];
    if ([next isEqualToArray:children]) return changed;
    __weak id weakPill = pill;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongPill = weakPill;
        if (![DNYTFullscreenChildren(strongPill) isEqualToArray:children]) return;
        SEL set = NSSelectorFromString(@"setYogaChildren:");
        if (![strongPill respondsToSelector:set]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(strongPill, set, next);
        } @catch (NSException *exception) {
            DNYTDebugLog(@"fsbar", @"reorder threw %@", exception.reason);
            return;
        }
        DNYTFullscreenRelayout(strongPill);
    });
    return changed;
}

static void DNYTApplyFullscreenBar(UIView *bar) {
    id root = nil;
    for (UIView *subview in bar.subviews) {
        root = DNYTFullscreenGet(subview, @"keepalive_node");
        if (root != nil) break;
    }
    // Step through single-child wrappers to the row of groups.
    NSArray *groups = DNYTFullscreenChildren(root);
    for (NSUInteger step = 0; groups.count == 1 && step < 3; step++) {
        groups = DNYTFullscreenChildren(groups.firstObject);
    }
    id pill = nil;
    for (id group in groups) {
        if (DNYTFullscreenIsPill(group)) pill = group;
    }
    for (id group in groups) {
        if (pill != nil) break;
        if (DNYTFullscreenHasBarButton(group)) pill = group;
    }
    if (pill == nil) return;
    BOOL changed = NO;
    BOOL hideMore = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.MoreVideosHidden");
    for (id group in groups) {
        if (group == pill || DNYTFullscreenChildren(group).count == 0) continue;
        changed |= DNYTFullscreenCollapse(group, hideMore);
    }
    NSMutableArray *buttons = [NSMutableArray array];
    NSMutableArray *slots = [NSMutableArray array];
    for (id slot in DNYTFullscreenChildren(pill)) {
        id button = DNYTFullscreenButton(slot);
        if (button == nil) continue;
        [buttons addObject:button];
        [slots addObject:slot];
    }
    // Comments, Ask and ⋯ share an id; in YouTube's order Comments follows
    // dislike and ⋯ is last. Each button is named the first time it's seen,
    // before any reordering, and keeps that name.
    NSUInteger last = NSNotFound;
    for (NSUInteger index = 0; index < buttons.count; index++) {
        if ([DNYTFullscreenID(buttons[index]) isEqualToString:@"id.elements.button"]) last = index;
    }
    // When the response's bar was read, the shared-id buttons are named in
    // the order it listed them; that also works when Dislike isn't there.
    NSMutableArray<NSString *> *elementNames = [NSMutableArray array];
    for (NSString *name in DNYTFullscreenBarNames() ?: @[]) {
        if (![@[@"Like", @"Dislike", @"Save", @"Share", @"LiveChat"] containsObject:name]) {
            [elementNames addObject:[name isEqualToString:@"?"] ? @"" : name];
        }
    }
    NSUInteger elementCount = 0;
    for (id button in buttons) {
        if ([DNYTFullscreenID(button) isEqualToString:@"id.elements.button"]) elementCount++;
    }
    if (elementNames.count != elementCount) [elementNames removeAllObjects];
    NSUInteger elementIndex = 0;
    BOOL afterDislike = NO;
    NSUInteger shown = 0;
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSUInteger index = 0; index < buttons.count; index++) {
        id button = buttons[index];
        NSString *identifier = DNYTFullscreenID(button);
        NSString *key = objc_getAssociatedObject(button, DNYTFullscreenNameKey);
        if (key == nil) {
            if ([identifier isEqualToString:@"id.video.like.button"]) key = @"Like";
            else if ([identifier isEqualToString:@"id.video.dislike.button"]) key = @"Dislike";
            else if ([identifier isEqualToString:@"id.video.add_to.button"]) key = @"Save";
            else if ([identifier isEqualToString:@"id.video.share.button"]) key = @"Share";
            else if ([identifier isEqualToString:@"id.player.chat.toggle.button"]) key = @"LiveChat";
            else if ([identifier isEqualToString:@"id.elements.button"]) {
                key = elementIndex < elementNames.count ? elementNames[elementIndex]
                    : (afterDislike ? @"Comments" : (index == last ? @"Overflow" : @"Ask"));
            }
            if (key != nil) objc_setAssociatedObject(button, DNYTFullscreenNameKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        if ([identifier isEqualToString:@"id.elements.button"]) elementIndex++;
        if ([key isEqualToString:@"Overflow"]) DNYTFullscreenOverflowButton = button;
        [keys addObject:key ?: @""];
        afterDislike = [identifier isEqualToString:@"id.video.dislike.button"];
        BOOL hide = key != nil && DNYTFeatureEnabled(
            [NSString stringWithFormat:@"DNYT.Preference.Fullscreen.%@Hidden", key]);
        changed |= DNYTFullscreenCollapse(button, hide);
        if (slots[index] != button) changed |= DNYTFullscreenCollapse(slots[index], hide);
        if (!hide) shown++;
    }
    // Nothing left in the pill: hide its glass too, unless DNYT's buttons use it.
    changed |= DNYTFullscreenCollapse(pill, buttons.count != 0 && shown == 0 && DNYTFullscreenGroups.count == 0);
    DNYTFullscreenLivePill = pill;
    changed |= DNYTOrderFullscreenPill(pill, slots, keys);
    if (changed) DNYTFullscreenRelayout(root);
}

// Fullscreen's More videos cards wait below the screen until you swipe them up. For some
// accounts YouTube rests them a little higher, so their top peeks over the fullscreen button
// bar and covers its buttons. A peek of up to 40pt is pushed down below the bar; the push
// eases off over the next 40pt of a swipe, and cards pulled up further aren't touched.
// Only the contents move (sublayerTransform): YouTube's swipe reads the cards view's frame.
static __weak UIView *DNYTLiveFullscreenBar;
static IMP OriginalRelatedVideosLayout;
static const CGFloat DNYTCardsPeekLimit = 40.0;

static void DNYTKeepCardsBelowBar(UIView *related) {
    UIView *cards = related.subviews.firstObject;
    UIWindow *window = related.window;
    if (cards == nil || window == nil) return;
    UIView *bar = DNYTLiveFullscreenBar;
    CGFloat push = 0.0;
    if (bar.window == window && !bar.hidden) {
        // The cards' place as YouTube set it, without our push.
        CGRect laid = CGRectMake(cards.center.x - cards.bounds.size.width * 0.5,
                                 cards.center.y - cards.bounds.size.height * 0.5,
                                 cards.bounds.size.width, cards.bounds.size.height);
        CGFloat top = CGRectGetMinY([cards.superview convertRect:laid toView:nil]);
        CGFloat barBottom = MIN(CGRectGetMaxY([bar convertRect:bar.bounds toView:nil]), CGRectGetHeight(window.bounds));
        // Covering the bar by up to the limit: pushed fully; up to twice that: easing off.
        push = MAX(0.0, MIN(DNYTCardsPeekLimit, top - (barBottom - 2.0 * DNYTCardsPeekLimit)));
        if (top >= barBottom) push = 0.0;
    }
    CATransform3D shift = push > 0.0 ? CATransform3DMakeTranslation(0.0, push, 0.0) : CATransform3DIdentity;
    if (CATransform3DEqualToTransform(cards.layer.sublayerTransform, shift)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    cards.layer.sublayerTransform = shift;
    [CATransaction commit];
}

static void DNYTRelatedVideosLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalRelatedVideosLayout)(receiver, selector);
    DNYTKeepCardsBelowBar(receiver);
}

static void DNYTFullscreenActionsLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenActionsLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenActionsLayout)(receiver, selector);
    }
    DNYTApplyHidden(receiver, DNYTFullscreenActionsKey);
    DNYTLiveFullscreenBar = receiver;
    if (!receiver.hidden) {
        DNYTApplyFullscreenBar(receiver);
        DNYTFullscreenBarDidLayout(receiver);
    }
}

static void DNYTFullscreenEngagementLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenEngagementLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenEngagementLayout)(receiver, selector);
    }
    DNYTApplyHidden(receiver, DNYTFullscreenActionsKey);
}

static CGFloat DNYTFullscreenActionBarHeight(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTFullscreenActionsKey)) return 0.0;
    return ((CGFloat (*)(id, SEL))OriginalFullscreenActionBarHeight)(
        receiver, selector);
}

static CGSize DNYTFullscreenActionsSizeThatFits(id receiver, SEL selector,
                                                   CGSize size) {
    CGSize fitted = ((CGSize (*)(id, SEL, CGSize))
        OriginalFullscreenActionsSizeThatFits)(receiver, selector, size);
    if (!DNYTFeatureEnabled(DNYTFullscreenActionsKey)) return fitted;
    return CGSizeMake(fitted.width, DNYTFullscreenActionsReservedHeight);
}

static IMP OriginalCreatePanelNavigation;

// Products panels ("PAproduct_list") can open on their own when a video
// loads (the landscape and iPad sidebar). With Remove Products on, the
// panel isn't created.
static BOOL DNYTIsProductsPanelCommand(id command) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden")) return NO;
    NSString *text = [command description];
    return [text containsString:@"PAproduct_list"] || [text containsString:@"shopping_panel"];
}

static id DNYTCreatePanelNavigation(id self, SEL _cmd, id command, id parent, id delegate) {
    if (DNYTIsProductsPanelCommand(command)) {
        DNYTDebugLog(@"products", @"blocked products panel");
        return nil;
    }
    return ((id (*)(id, SEL, id, id, id))OriginalCreatePanelNavigation)(self, _cmd, command, parent, delegate);
}

void DNYTInstallOverlayVisibilityHooks(void) {
    DNYTInstallInstanceHook(@"YTEngagementPanelViewControllerManager",
                              @"createNavigationControllerWithRootShowCommand:parentResponder:delegate:",
                              (IMP)DNYTCreatePanelNavigation, &OriginalCreatePanelNavigation);
    DNYTInstallInstanceHook(@"ELMTextNode", @"__setNodeController:",
                              (IMP)DNYTTextNodeSetNodeController,
                              &OriginalTextNodeSetNodeController);
    DNYTInstallInstanceHook(@"YTFullscreenActionsView", @"layoutSubviews",
                              (IMP)DNYTFullscreenActionsLayout,
                              &OriginalFullscreenActionsLayout);
    DNYTInstallInstanceHook(@"YTRelatedVideosView", @"layoutSubviews",
                              (IMP)DNYTRelatedVideosLayout, &OriginalRelatedVideosLayout);
    DNYTInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"layoutSubviews",
                              (IMP)DNYTFullscreenEngagementLayout,
                              &OriginalFullscreenEngagementLayout);
    DNYTInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"actionBarHeight",
                              (IMP)DNYTFullscreenActionBarHeight,
                              &OriginalFullscreenActionBarHeight);
    DNYTInstallInstanceHook(@"YTFullscreenActionsView",
                              @"sizeThatFits:",
                              (IMP)DNYTFullscreenActionsSizeThatFits,
                              &OriginalFullscreenActionsSizeThatFits);
    DNYTRegisterOverlayConfigurator(@"visibility", ^(UIView *overlay,
                                                        UIStackView *stack) {
        for (UIView *subview in overlay.subviews) {
            if (subview != stack) {
                DNYTApplyOverlayTree(subview);
            }
        }
        DNYTApplyOverlaySelectors(overlay);
        DNYTApplyProductVisibility(overlay);
        DNYTApplyPreviousNextVisibility(
            overlay,
            DNYTFeatureEnabled(@"DNYT.Preference.Overlay.PreviousNextHidden"));
    });
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"layoutSubviews",
                              (IMP)DNYTVideoOverlayLayout,
                              &OriginalVideoOverlayLayout);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)DNYTDidUpdatePlayerOverlayContent,
                              &OriginalDidUpdatePlayerOverlayContent);
    DNYTInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"hasProductsInVideoOverlayRenderer",
                              (IMP)DNYTHasProductsInVideoOverlay,
                              &OriginalHasProductsInVideoOverlay);
    DNYTInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"productsInVideoOverlayRenderer",
                              (IMP)DNYTProductsInVideoOverlay,
                              &OriginalProductsInVideoOverlay);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"didAddSubview:",
                              (IMP)DNYTProductPillDidAddSubviewHook,
                              &OriginalProductPillOverlayDidAddSubview);
    DNYTInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"didAddSubview:",
                              (IMP)DNYTProductPillDidAddSubviewHook,
                              &OriginalProductPillControlsDidAddSubview);
    DNYTInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didInsertPlayerOverlay:",
                              (IMP)DNYTTimelyShelfDidInsert,
                              &OriginalTimelyShelfDidInsert);
    DNYTInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)DNYTTimelyShelfDidUpdate,
                              &OriginalTimelyShelfDidUpdate);
    DNYTInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfOverlay:",
                              (IMP)DNYTUpdateTimelyShelfOverlay,
                              &OriginalUpdateTimelyShelfOverlay);
    DNYTInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfState:",
                              (IMP)DNYTUpdateTimelyShelfStateWith,
                              &OriginalUpdateTimelyShelfStateWith);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"setTimelyShelfFrame:fromOverlayBounds:",
                              (IMP)DNYTTimelyShelfFrame,
                              &OriginalTimelyShelfFrame);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"timelyShelfHeight",
                              (IMP)DNYTTimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightVC);
    DNYTInstallInstanceHook(@"YTPlayerBarController",
                              @"timelyShelfHeight",
                              (IMP)DNYTTimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightBar);
    DNYTInstallInstanceHook(@"YTPlayerBarLayoutInput",
                              @"timelyShelfHeight",
                              (IMP)DNYTTimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightInput);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHidePreviousButton",
                              (IMP)DNYTShouldHidePreviousButton,
                              &OriginalShouldHidePreviousButton);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHideNextButton",
                              (IMP)DNYTShouldHideNextButton,
                              &OriginalShouldHideNextButton);
    DNYTInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setPreviousButtonEnabled:",
                              (IMP)DNYTSetPreviousButtonEnabled,
                              &OriginalSetPreviousButtonEnabled);
    DNYTInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setNextButtonEnabled:",
                              (IMP)DNYTSetNextButtonEnabled,
                              &OriginalSetNextButtonEnabled);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerBarControllerShouldShowPlayerBarView:",
                              (IMP)DNYTPlayerBarShouldShow,
                              &OriginalPlayerBarShouldShow);
    DNYTInstallInstanceHook(@"YTAutonavEndscreenController",
                              @"showEndscreen",
                              (IMP)DNYTAutonavShowEndscreen,
                              &OriginalAutonavShowEndscreen);
    DNYTInstallInstanceHook(@"ELMImageNode",
                              @"controllerDidApplyProperties",
                              (IMP)DNYTWatermarkNodeApply,
                              &OriginalWatermarkNodeApply);
}
