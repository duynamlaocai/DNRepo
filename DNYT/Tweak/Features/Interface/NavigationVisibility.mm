#import "OpenLink.h"
#import "NavigationVisibility.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>

static IMP OriginalHeaderLogoLayout;
static IMP OriginalLogoViewLayout;
static IMP OriginalHeaderLogoSetHidden;
static IMP OriginalLogoViewSetHidden;
static IMP OriginalYTImageSetHidden;
static IMP OriginalQTMButtonLayout;
static IMP OriginalQTMButtonSetHidden;
static IMP OriginalQTMButtonSetIdentifier;
static IMP OriginalQTMButtonDidMoveToWindow;
static IMP OriginalQTMButtonSetTint;
static IMP OriginalQTMButtonSetImage;
static IMP OriginalNavigationImageSetTint;
static IMP OriginalNavigationImageSetImage;
static IMP OriginalYTImageViewLayout;
static IMP OriginalMainWindowTraitChanged;
static IMP OriginalRightNavigationTraitChanged;
static NSMutableDictionary<NSString *, NSValue *> *DNYTNavigationOriginals;
static const void *DNYTNavigationHiddenAssociation = &DNYTNavigationHiddenAssociation;
static BOOL DNYTNavigationObserverInstalled;
static NSHashTable<UIView *> *DNYTNavigationOwners;
static UIUserInterfaceStyle DNYTNavigationStyle = UIUserInterfaceStyleUnspecified;

static void DNYTApplyNavigationWindows(void);
static void DNYTApplyNavigationSelectors(id owner);
static BOOL DNYTInsideRightNavigation(UIView *view);
static BOOL DNYTIsNavigationIcon(UIView *view);

static NSValue *DNYTNavigationIMPValue(IMP implementation) {
    return [NSValue value:&implementation withObjCType:@encode(IMP)];
}

static IMP DNYTNavigationIMP(NSValue *value) {
    IMP implementation = NULL;
    [value getValue:&implementation];
    return implementation;
}

static NSString *DNYTNavigationHookKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(selector)];
}

static IMP DNYTNavigationOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        NSValue *value = DNYTNavigationOriginals[
            DNYTNavigationHookKey(cls, selector)
        ];
        if (value != nil) return DNYTNavigationIMP(value);
    }
    return NULL;
}

static void DNYTSetNavigationHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityLabel hasPrefix:@"DNYT"] ||
        [view.accessibilityIdentifier hasPrefix:@"DNYT"]) {
        return;
    }
    NSNumber *baseline = objc_getAssociatedObject(
        view,
        DNYTNavigationHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     DNYTNavigationHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 DNYTNavigationHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL DNYTIsMessagesToken(NSString *token) {
    return [token containsString:@"id.connections.inbox.button"] ||
        [token containsString:@"connectionsinboxbutton"] ||
        [token containsString:@"connections_inbox"] ||
        [token containsString:@"messages_inbox"] ||
        [token containsString:@"messagebutton"] ||
        [token containsString:@"messages button"] ||
        [token containsString:@"chatbutton"] ||
        [token containsString:@"inboxbutton"];
}

static id DNYTNavigationButton(id receiver, SEL selector) {
    IMP original = DNYTNavigationOriginal(receiver, selector);
    id value = original == NULL
        ? nil
        : ((id (*)(id, SEL))original)(receiver, selector);
    if ([value isKindOfClass:UIView.class]) {
        NSString *selectorName = NSStringFromSelector(selector).lowercaseString;
        BOOL messages = DNYTIsMessagesToken(selectorName) ||
            [selectorName isEqualToString:@"connectionsbutton"] ||
            [selectorName isEqualToString:@"messagesbutton"] ||
            [selectorName isEqualToString:@"messagebutton"] ||
            [selectorName isEqualToString:@"chatbutton"] ||
            [selectorName isEqualToString:@"inboxbutton"];
        DNYTSetNavigationHidden(
            value,
            DNYTFeatureEnabled(messages
                ? @"DNYT.Preference.Navigation.MessagesHidden"
                : @"DNYT.Preference.Navigation.NotificationsHidden")
        );
    }
    return value;
}

static void DNYTInstallNavigationMethodHooks(void) {
    if (DNYTNavigationOriginals == nil) {
        DNYTNavigationOriginals = [NSMutableDictionary dictionary];
    }
    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"DNYTNavigationHookTargets." stringByAppendingString:version];
    NSDictionary<NSString *, NSValue *> *replacements = @{
        @"notificationButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"newNotificationButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"connectionsButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"messagesButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"messageButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"chatButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton),
        @"inboxButton":
            DNYTNavigationIMPValue((IMP)DNYTNavigationButton)
    };
    void (^applyTargets)(NSArray<NSString *> *) =
        ^(NSArray<NSString *> *targets) {
            for (NSString *target in targets) {
                NSArray<NSString *> *parts =
                    [target componentsSeparatedByString:@"|"];
                if (parts.count != 2) continue;
                Class cls = NSClassFromString(parts[0]);
                SEL selector = NSSelectorFromString(parts[1]);
                Method method = class_getInstanceMethod(cls, selector);
                NSValue *replacement = replacements[parts[1]];
                if (method == NULL || replacement == nil) continue;
                IMP hook = DNYTNavigationIMP(replacement);
                IMP original = method_getImplementation(method);
                if (original == hook) continue;
                DNYTNavigationOriginals[
                    DNYTNavigationHookKey(cls, selector)
                ] = DNYTNavigationIMPValue(original);
                method_setImplementation(method, hook);
            }
        };
    applyTargets([NSUserDefaults.standardUserDefaults arrayForKey:cacheKey]);
}

static void DNYTDiscoverNavigationMethodHooks(void) {
    NSSet<NSString *> *selectors = [NSSet setWithArray:@[
        @"notificationButton",
        @"newNotificationButton",
        @"connectionsButton",
        @"messagesButton",
        @"messageButton",
        @"chatButton",
        @"inboxButton"
    ]];
    NSMutableOrderedSet<NSString *> *targets = [NSMutableOrderedSet orderedSet];
    for (NSString *scanName in DNYTAppClassNames()) {
        Class cls = NSClassFromString(scanName);
        if (cls == Nil) continue;
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0; methodIndex < methodCount; methodIndex++) {
            Method method = methods[methodIndex];
            SEL selector = method_getName(method);
            NSString *selectorName = NSStringFromSelector(selector);
            if (![selectors containsObject:selectorName]) continue;
            [targets addObject:[NSString stringWithFormat:@"%@|%@",
                NSStringFromClass(cls), selectorName]];
        }
        free(methods);
    }

    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"DNYTNavigationHookTargets." stringByAppendingString:version];
    NSArray<NSString *> *result = targets.array;
    [NSUserDefaults.standardUserDefaults setObject:result forKey:cacheKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTInstallNavigationMethodHooks();
        DNYTApplyNavigationWindows();
    });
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

static BOOL DNYTNavigationShouldHide(UIView *view) {
    if (!DNYTIsNavigationIcon(view)) return NO;
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.AccountHidden") &&
        ([token containsString:@"account"] ||
         [token containsString:@"avatar"] ||
         [token containsString:@"profile"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.SearchHidden") &&
        [token containsString:@"search"]) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.CastHidden") &&
        ([token containsString:@"cast"] ||
         [token containsString:@"airplay"] ||
         [token containsString:@"routebutton"] ||
         DNYTMatchesAncestorButton(view, @"MDXButton"))) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.NotificationsHidden") &&
        ([token containsString:@"notification"] ||
         [token containsString:@"bell"])) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Navigation.MessagesHidden") &&
        DNYTInsideRightNavigation(view) && DNYTIsMessagesToken(token)) {
        return YES;
    }
    return NO;
}

static BOOL DNYTIsNavigationIcon(UIView *view) {
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if ([token containsString:@"account"] ||
        [token containsString:@"avatar"] ||
        [token containsString:@"profile"] ||
        [token containsString:@"logo"]) return NO;
    // Tab bar items (like a Notifications tab) aren't top bar buttons.
    if ([token containsString:@"pivotbar"]) return NO;
    for (UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview) {
        if ([NSStringFromClass(ancestor.class) containsString:@"PivotBar"]) return NO;
    }
    if ([token containsString:@"notification"] ||
        [token containsString:@"bell"] ||
        [token containsString:@"search"] ||
        [token containsString:@"cast"] ||
        [token containsString:@"airplay"] ||
        [token containsString:@"routebutton"] ||
        (DNYTInsideRightNavigation(view) && DNYTIsMessagesToken(token))) {
        return YES;
    }
    if (![view isKindOfClass:UIButton.class] &&
        ![view isKindOfClass:UIImageView.class]) return NO;
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        NSString *name = NSStringFromClass(ancestor.class).lowercaseString;
        if ([name containsString:@"rightnavigation"] ||
            [name containsString:@"headernavigation"] ||
            [name containsString:@"topbar"]) return YES;
    }
    return NO;
}

static UIColor *DNYTNavigationForeground(UIView *view) {
    if (DNYTInsideRightNavigation(view)) {
        UIUserInterfaceStyle style = DNYTNavigationStyle;
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.window.traitCollection.userInterfaceStyle;
        }
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.traitCollection.userInterfaceStyle;
        }
        return style == UIUserInterfaceStyleDark
            ? UIColor.whiteColor : UIColor.blackColor;
    }
    for (UIView *current = view.superview; current != nil;
         current = current.superview) {
        UIColor *resolved = [current.backgroundColor
            resolvedColorWithTraitCollection:view.traitCollection];
        CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
        if ([resolved getRed:&red green:&green blue:&blue alpha:&alpha] &&
            alpha > 0.5) {
            CGFloat luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
            return luminance < 0.5 ? UIColor.whiteColor : UIColor.blackColor;
        }
    }
    return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
        ? UIColor.whiteColor : UIColor.blackColor;
}

static BOOL DNYTInsideRightNavigation(UIView *view) {
    for (UIView *current = view; current != nil; current = current.superview) {
        if ([NSStringFromClass(current.class)
                isEqualToString:@"YTRightNavigationButtons"]) return YES;
    }
    return NO;
}

static void DNYTApplyNavigationTint(UIView *view, UIColor *color) {
    view.tintColor = color;
    if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        for (NSNumber *stateValue in @[@(UIControlStateNormal),
                                        @(UIControlStateHighlighted),
                                        @(UIControlStateSelected)]) {
            UIControlState state = (UIControlState)stateValue.unsignedIntegerValue;
            UIImage *image = [button imageForState:state];
            if (image != nil) {
                [button setImage:[image imageWithRenderingMode:
                    UIImageRenderingModeAlwaysTemplate] forState:state];
            }
        }
    } else if ([view isKindOfClass:UIImageView.class]) {
        UIImageView *imageView = (UIImageView *)view;
        if (imageView.image != nil) {
            imageView.image = [imageView.image imageWithRenderingMode:
                UIImageRenderingModeAlwaysTemplate];
        }
    }
    for (UIView *subview in view.subviews) {
        DNYTApplyNavigationTint(subview, color);
    }
}

static void DNYTApplyNavigationTree(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTRightNavigationButtons"]) {
        DNYTApplyNavigationSelectors(view);
    }
    DNYTSetNavigationHidden(view, DNYTNavigationShouldHide(view));
    if (DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTIsNavigationIcon(view)) {
        DNYTApplyNavigationTint(view, DNYTNavigationForeground(view));
    }
    for (UIView *subview in view.subviews) {
        DNYTApplyNavigationTree(subview);
    }
}

void DNYTRefreshNavigationAppearance(void) {
    if (!DNYTFeatureEnabled(DNYTOLEDKey)) return;
    DNYTApplyNavigationWindows();
    for (UIView *owner in DNYTNavigationOwners.allObjects) {
        DNYTApplyNavigationSelectors(owner);
    }
}

static void DNYTApplyNavigationWindows(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) DNYTApplyNavigationTree(window);
        }
    }
}

static UIView *DNYTNavigationValue(id owner, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if ([owner respondsToSelector:selector]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(owner, selector);
        if ([value isKindOfClass:UIView.class]) return value;
    }
    @try {
        id value = [owner valueForKey:name];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DNYTApplyNavigationSelectors(id owner) {
    NSDictionary<NSString *, NSArray<NSString *> *> *groups = @{
        @"DNYT.Preference.Navigation.NotificationsHidden": @[
            @"notificationButton", @"newNotificationButton",
            @"notificationBellButton", @"notificationBellView"
        ],
        @"DNYT.Preference.Navigation.MessagesHidden": @[
            @"connectionsButton", @"messagesButton", @"messageButton",
            @"chatButton", @"inboxButton"
        ],
        @"DNYT.Preference.Navigation.SearchHidden": @[@"searchButton"],
        @"DNYT.Preference.Navigation.CastHidden": @[@"castButton", @"MDXButton"],
        @"DNYT.Preference.Navigation.AccountHidden": @[@"accountButton", @"avatarButton"]
    };
    for (NSString *key in groups) {
        BOOL hidden = DNYTFeatureEnabled(key);
        for (NSString *name in groups[key]) {
            UIView *target = DNYTNavigationValue(owner, name);
            DNYTSetNavigationHidden(target, hidden);
            if (target != nil && !hidden &&
                DNYTFeatureEnabled(DNYTOLEDKey)) {
                DNYTApplyNavigationTint(
                    target, DNYTNavigationForeground(target));
            }
        }
    }
}

void DNYTApplyRightNavigationVisibility(UIView *view) {
    if (DNYTNavigationOwners == nil) {
        DNYTNavigationOwners = [NSHashTable weakObjectsHashTable];
    }
    [DNYTNavigationOwners addObject:view];
    DNYTApplyNavigationSelectors(view);
    DNYTAttachOpenLink(DNYTNavigationValue(view, @"searchButton"));
    DNYTApplyNavigationTree(view);
}

static void DNYTHeaderLogoLayout(UIView *receiver, SEL selector) {
    if (OriginalHeaderLogoLayout != NULL) {
        ((void (*)(id, SEL))OriginalHeaderLogoLayout)(receiver, selector);
    }
    DNYTSetNavigationHidden(
        receiver,
        DNYTFeatureEnabled(@"DNYT.Preference.Navigation.LogoHidden")
    );
}

static void DNYTLogoViewLayout(UIView *receiver, SEL selector) {
    if (OriginalLogoViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalLogoViewLayout)(receiver, selector);
    }
    DNYTSetNavigationHidden(
        receiver,
        DNYTFeatureEnabled(@"DNYT.Preference.Navigation.LogoHidden")
    );
}

static void DNYTHeaderLogoSetHidden(UIView *receiver,
                                      SEL selector,
                                      BOOL hidden) {
    if (hidden || !DNYTFeatureEnabled(
            @"DNYT.Preference.Navigation.LogoHidden")) {
        if (OriginalHeaderLogoSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalHeaderLogoSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
            receiver, selector, YES);
    }
}

static void DNYTLogoViewSetHidden(UIView *receiver,
                                    SEL selector,
                                    BOOL hidden) {
    if (hidden || !DNYTFeatureEnabled(
            @"DNYT.Preference.Navigation.LogoHidden")) {
        if (OriginalLogoViewSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalLogoViewSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
            receiver, selector, YES);
    }
}

static void DNYTYTImageSetHidden(UIView *receiver,
                                   SEL selector,
                                   BOOL hidden) {
    NSString *label = receiver.accessibilityLabel;
    if (hidden ||
        (![receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] &&
         !(label.length != 0 &&
           [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) ||
        !DNYTFeatureEnabled(@"DNYT.Preference.Navigation.LogoHidden")) {
        if (OriginalYTImageSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalYTImageSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
            receiver, selector, YES);
    }
}

// The setting that hides this top bar button, if any. Ids first, since
// labels change with the app language.
static NSString *DNYTQTMButtonHideKey(UIView *receiver) {
    NSString *identifier = receiver.accessibilityIdentifier.lowercaseString;
    NSString *label = receiver.accessibilityLabel.lowercaseString;
    if ([identifier isEqualToString:@"id.connections.inbox.button"] ||
        [label isEqualToString:@"messages"] ||
        [label isEqualToString:@"message"] ||
        [label isEqualToString:@"chat"] ||
        [label isEqualToString:@"inbox"]) {
        return @"DNYT.Preference.Navigation.MessagesHidden";
    }
    if ([identifier isEqualToString:@"id.ui.navigation.search.button"] ||
        [label isEqualToString:@"search"]) {
        return @"DNYT.Preference.Navigation.SearchHidden";
    }
    if ([label isEqualToString:@"notifications"] ||
        [label isEqualToString:@"notification"]) {
        return @"DNYT.Preference.Navigation.NotificationsHidden";
    }
    return nil;
}

static void DNYTQTMButtonLayout(UIView *receiver, SEL selector) {
    if (OriginalQTMButtonLayout != NULL) {
        ((void (*)(id, SEL))OriginalQTMButtonLayout)(receiver, selector);
    }
    NSString *key = DNYTQTMButtonHideKey(receiver);
    if (key != nil) DNYTSetNavigationHidden(receiver, DNYTFeatureEnabled(key));
    if (DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTIsNavigationIcon(receiver)) {
        DNYTApplyNavigationTint(receiver,
                                  DNYTNavigationForeground(receiver));
    }
}

// Some tabs (You) show their top bar buttons again after layout, so keep
// hidden buttons hidden here too.
static void DNYTQTMButtonSetHidden(UIView *receiver, SEL selector, BOOL hidden) {
    if (!hidden) {
        NSString *key = DNYTQTMButtonHideKey(receiver);
        if (key != nil && DNYTFeatureEnabled(key) &&
            DNYTInsideRightNavigation(receiver)) hidden = YES;
    }
    ((void (*)(id, SEL, BOOL))OriginalQTMButtonSetHidden)(receiver, selector, hidden);
}

// YouTube sets the id after the button is laid out, so check again then.
static void DNYTQTMButtonSetIdentifier(UIView *receiver, SEL selector, NSString *value) {
    ((void (*)(id, SEL, id))OriginalQTMButtonSetIdentifier)(receiver, selector, value);
    NSString *key = DNYTQTMButtonHideKey(receiver);
    if (key != nil && DNYTFeatureEnabled(key) && DNYTInsideRightNavigation(receiver)) {
        DNYTSetNavigationHidden(receiver, YES);
    }
}

static void DNYTQTMButtonDidMoveToWindow(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalQTMButtonDidMoveToWindow)(receiver, selector);
    if (receiver.window == nil) return;
    NSString *key = DNYTQTMButtonHideKey(receiver);
    if (key != nil && DNYTFeatureEnabled(key) && DNYTInsideRightNavigation(receiver)) {
        DNYTSetNavigationHidden(receiver, YES);
    }
}

static void DNYTQTMButtonSetTint(UIView *receiver,
                                   SEL selector,
                                   UIColor *color) {
    if (DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTInsideRightNavigation(receiver)) {
        color = DNYTNavigationForeground(receiver);
    }
    if (OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, selector, color);
    }
}

static void DNYTNavigationImageSetTint(UIView *receiver,
                                         SEL selector,
                                         UIColor *color) {
    if (DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTInsideRightNavigation(receiver)) {
        color = DNYTNavigationForeground(receiver);
    }
    if (OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, selector, color);
    }
}

static void DNYTQTMButtonSetImage(UIButton *receiver,
                                    SEL selector,
                                    UIImage *image,
                                    UIControlState state) {
    BOOL styled = DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalQTMButtonSetImage != NULL) {
        ((void (*)(id, SEL, id, UIControlState))OriginalQTMButtonSetImage)(
            receiver, selector, image, state);
    }
    if (styled && OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, @selector(setTintColor:),
            DNYTNavigationForeground(receiver));
    }
}

static void DNYTNavigationImageSetImage(UIImageView *receiver,
                                          SEL selector,
                                          UIImage *image) {
    BOOL styled = DNYTFeatureEnabled(DNYTOLEDKey) &&
        DNYTInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalNavigationImageSetImage != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetImage)(
            receiver, selector, image);
    }
    if (styled && OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, @selector(setTintColor:),
            DNYTNavigationForeground(receiver));
    }
}

static void DNYTMainWindowTraitChanged(UIWindow *receiver,
                                         SEL selector,
                                         UITraitCollection *previous) {
    if (OriginalMainWindowTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalMainWindowTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified ||
        style == previous.userInterfaceStyle) return;
    DNYTNavigationStyle = style;
    if (DNYTFeatureEnabled(DNYTOLEDKey)) {
        DNYTRefreshNavigationAppearance();
    }
}

static void DNYTRightNavigationTraitChanged(UIView *receiver,
                                              SEL selector,
                                              UITraitCollection *previous) {
    if (OriginalRightNavigationTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalRightNavigationTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style != UIUserInterfaceStyleUnspecified) {
        DNYTNavigationStyle = style;
    }
    if (DNYTFeatureEnabled(DNYTOLEDKey)) {
        DNYTApplyRightNavigationVisibility(receiver);
    }
}

static void DNYTYTImageViewLayout(UIView *receiver, SEL selector) {
    if (OriginalYTImageViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalYTImageViewLayout)(receiver, selector);
    }
    NSString *label = receiver.accessibilityLabel;
    if ([receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] ||
        (label.length != 0 &&
         [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) {
        DNYTSetNavigationHidden(
            receiver,
            DNYTFeatureEnabled(@"DNYT.Preference.Navigation.LogoHidden")
        );
    }
}

void DNYTInstallNavigationVisibilityHooks(void) {
    DNYTInstallNavigationMethodHooks();
    DNYTInstallInstanceHook(@"YTHeaderLogoView",
                              @"layoutSubviews",
                              (IMP)DNYTHeaderLogoLayout,
                              &OriginalHeaderLogoLayout);
    DNYTInstallInstanceHook(@"YTHeaderLogoView",
                              @"setHidden:",
                              (IMP)DNYTHeaderLogoSetHidden,
                              &OriginalHeaderLogoSetHidden);
    DNYTInstallInstanceHook(@"YTLogoView",
                              @"layoutSubviews",
                              (IMP)DNYTLogoViewLayout,
                              &OriginalLogoViewLayout);
    DNYTInstallInstanceHook(@"YTLogoView",
                              @"setHidden:",
                              (IMP)DNYTLogoViewSetHidden,
                              &OriginalLogoViewSetHidden);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"layoutSubviews",
                              (IMP)DNYTQTMButtonLayout,
                              &OriginalQTMButtonLayout);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"setHidden:",
                              (IMP)DNYTQTMButtonSetHidden,
                              &OriginalQTMButtonSetHidden);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"setAccessibilityIdentifier:",
                              (IMP)DNYTQTMButtonSetIdentifier,
                              &OriginalQTMButtonSetIdentifier);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"didMoveToWindow",
                              (IMP)DNYTQTMButtonDidMoveToWindow,
                              &OriginalQTMButtonDidMoveToWindow);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"setTintColor:",
                              (IMP)DNYTQTMButtonSetTint,
                              &OriginalQTMButtonSetTint);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"setImage:forState:",
                              (IMP)DNYTQTMButtonSetImage,
                              &OriginalQTMButtonSetImage);
    DNYTInstallInstanceHook(@"UIImageView",
                              @"setTintColor:",
                              (IMP)DNYTNavigationImageSetTint,
                              &OriginalNavigationImageSetTint);
    DNYTInstallInstanceHook(@"UIImageView",
                              @"setImage:",
                              (IMP)DNYTNavigationImageSetImage,
                              &OriginalNavigationImageSetImage);
    DNYTInstallInstanceHook(@"YTImageView",
                              @"layoutSubviews",
                              (IMP)DNYTYTImageViewLayout,
                              &OriginalYTImageViewLayout);
    DNYTInstallInstanceHook(@"YTImageView",
                              @"setHidden:",
                              (IMP)DNYTYTImageSetHidden,
                              &OriginalYTImageSetHidden);
    DNYTInstallInstanceHook(@"YTMainWindow",
                              @"traitCollectionDidChange:",
                              (IMP)DNYTMainWindowTraitChanged,
                              &OriginalMainWindowTraitChanged);
    DNYTInstallInstanceHook(@"YTRightNavigationButtons",
                              @"traitCollectionDidChange:",
                              (IMP)DNYTRightNavigationTraitChanged,
                              &OriginalRightNavigationTraitChanged);
    DNYTApplyNavigationWindows();
    if (!DNYTNavigationObserverInstalled) {
        DNYTNavigationObserverInstalled = YES;
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *notification) {
                NSString *version = NSBundle.mainBundle
                    .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
                NSString *cacheKey = [@"DNYTNavigationHookTargets."
                    stringByAppendingString:version];
                if ([NSUserDefaults.standardUserDefaults
                        arrayForKey:cacheKey].count == 0) {
                    static dispatch_once_t discoveryToken;
                    dispatch_once(&discoveryToken, ^{
                        dispatch_async(
                            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                                DNYTDiscoverNavigationMethodHooks();
                            }
                        );
                    });
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        DNYTApplyNavigationWindows();
                    });
            }];
    }
}
