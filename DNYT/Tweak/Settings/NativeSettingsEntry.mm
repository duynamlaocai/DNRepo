#import "DNYTSettingsPages.h"
#import "DNYTSettingsSearch.h"
#import "../Runtime/Localization.h"
#import "DNYTRootOptionsController.h"
#import "DNYTDownloadsController.h"
#import "../Runtime/Hooking.h"
#import "../UI/Assets.h"
#import "../DNYT.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const NSUInteger DNYTNativeSettingsCategory = 0x796b6361;
static const NSUInteger DNYTNativeSettingsGroup = 0x796b6163;
static NSString *const DNYTInertIdentifier = @"DNYTInertItem";
static const NSInteger DNYTSearchFieldTag = 0x5954534B;
static const void *DNYTDeveloperHoldKey = &DNYTDeveloperHoldKey;
static const void *DNYTSettingIconImageKey = &DNYTSettingIconImageKey;
static IMP OriginalSettingsCategoryOrder;
static IMP OriginalUpdateSettingsSection;
static IMP OriginalOrderedSettingsGroups;
static IMP OriginalSettingsGroupTitle;
static IMP OriginalOrderedGroupCategories;
static IMP OriginalSettingsCellLayout;

typedef UIViewController * _Nonnull (^DNYTNativeBuilder)(void);

static NSArray<NSDictionary *> *DNYTNativeLayout(void) {
    NSMutableArray *layout = [NSMutableArray arrayWithArray:@[
        @{@"kind": @"search"},
        @{@"kind": @"row", @"title": @"Downloads & Library"}
    ]];
    for (NSDictionary *section in DNYTSettingsMenu()) {
        [layout addObject:@{@"kind": @"header", @"title": section[@"header"]}];
        for (NSDictionary *row in section[@"rows"]) {
            [layout addObject:@{@"kind": @"row", @"title": row[@"title"], @"id": row[@"id"]}];
        }
    }
    [layout addObjectsFromArray:@[
        @{@"kind": @"header", @"title": @"ABOUT"},
        @{@"kind": @"row", @"title": @"itzzace", @"developer": @YES},
        @{@"kind": @"footer"}
    ]];
    return layout;
}

static NSDictionary *DNYTNativeMenuRow(NSString *title) {
    for (NSDictionary *section in DNYTSettingsMenu()) {
        for (NSDictionary *row in section[@"rows"]) {
            if ([row[@"title"] isEqualToString:title]) return row;
        }
    }
    return nil;
}

static NSArray *DNYTSettingsCategoryOrder(id receiver, SEL selector) {
    NSArray *order = OriginalSettingsCategoryOrder == NULL ? @[] :
        ((id (*)(id, SEL))OriginalSettingsCategoryOrder)(receiver, selector);
    if ([order containsObject:@(DNYTNativeSettingsCategory)]) return order;
    NSMutableArray *updated = [order mutableCopy] ?: [NSMutableArray array];
    NSUInteger index = [updated indexOfObject:@1];
    [updated insertObject:@(DNYTNativeSettingsCategory)
                  atIndex:index == NSNotFound ? updated.count : index + 1];
    return updated;
}

static NSArray *DNYTOrderedSettingsGroups(id receiver, SEL selector) {
    NSArray *groups = OriginalOrderedSettingsGroups == NULL ? @[] :
        ((id (*)(id, SEL))OriginalOrderedSettingsGroups)(receiver, selector);
    Class groupClass = NSClassFromString(@"YTSettingsGroupData");
    SEL initializer = NSSelectorFromString(@"initWithGroupType:");
    if (groupClass == Nil || ![groupClass instancesRespondToSelector:initializer]) return groups;
    id group = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(
        [groupClass alloc], initializer, DNYTNativeSettingsGroup);
    if (group == nil) return groups;
    NSMutableArray *updated = [groups mutableCopy] ?: [NSMutableArray array];
    [updated insertObject:group atIndex:0];
    return updated;
}

static NSString *DNYTSettingsGroupTitle(id receiver, SEL selector, NSUInteger type) {
    if (type == DNYTNativeSettingsGroup) return @"DNYT";
    return OriginalSettingsGroupTitle == NULL ? nil :
        ((id (*)(id, SEL, NSUInteger))OriginalSettingsGroupTitle)(receiver, selector, type);
}

static NSArray *DNYTOrderedGroupCategories(id receiver, SEL selector, NSUInteger type) {
    if (type == DNYTNativeSettingsGroup) return @[@(DNYTNativeSettingsCategory)];
    return OriginalOrderedGroupCategories == NULL ? @[] :
        ((id (*)(id, SEL, NSUInteger))OriginalOrderedGroupCategories)(receiver, selector, type);
}

static NSString *DNYTNativeSettingsSubtitle(NSString *title) {
    NSString *value = DNYTNativeMenuRow(title)[@"detail"];
    if ([title isEqualToString:@"Downloads & Library"]) value = @"Saved video, audio, Shorts, imports and backups";
    if ([title isEqualToString:@"itzzace"]) value = @"Developer";
    return value != nil ? DNYTLocalized(value) : nil;
}

static UIImage *DNYTSettingIconStoredImage(id receiver) {
    return objc_getAssociatedObject(receiver, DNYTSettingIconImageKey);
}

static UIImage *DNYTTintedIcon(UIImage *image, UIColor *color) {
    if (image == nil) return nil;
    UIColor *fill = color ?: UIColor.labelColor;
    UIGraphicsImageRendererFormat *format =
        UIGraphicsImageRendererFormat.preferredFormat;
    format.opaque = NO;
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:image.size format:format];
    UIImage *tinted = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        CGRect bounds = CGRectMake(0.0, 0.0, image.size.width, image.size.height);
        [image drawInRect:bounds];
        [fill set];
        UIRectFillUsingBlendMode(bounds, kCGBlendModeSourceIn);
    }];
    return [tinted imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static id DNYTIconImageForStyle(id receiver, SEL selector, long long style) {
    (void)selector;
    (void)style;
    return DNYTTintedIcon(DNYTSettingIconStoredImage(receiver), nil);
}

static id DNYTIconImageForColor(id receiver, SEL selector, UIColor *color) {
    (void)selector;
    return DNYTTintedIcon(DNYTSettingIconStoredImage(receiver), color);
}

static id DNYTIconImageForSelected(id receiver, SEL selector, BOOL selected) {
    (void)selector;
    (void)selected;
    return DNYTTintedIcon(DNYTSettingIconStoredImage(receiver), nil);
}

static id DNYTIconImagePlain(id receiver, SEL selector) {
    (void)selector;
    return DNYTTintedIcon(DNYTSettingIconStoredImage(receiver), nil);
}

static Class DNYTSettingIconClass(void) {
    static Class iconClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class superclass = NSClassFromString(@"YTIIcon");
        if (superclass == Nil) return;
        iconClass = objc_allocateClassPair(superclass, "DNYTSettingIcon", 0);
        if (iconClass == Nil) return;
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithPageStyle:"),
                        (IMP)DNYTIconImageForStyle, "@24@0:8q16");
        class_addMethod(iconClass, NSSelectorFromString(@"delhiIconImageWithPageStyle:"),
                        (IMP)DNYTIconImageForStyle, "@24@0:8q16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithColor:"),
                        (IMP)DNYTIconImageForColor, "@24@0:8@16");
        class_addMethod(iconClass, NSSelectorFromString(@"newIconImageWithColor:"),
                        (IMP)DNYTIconImageForColor, "@24@0:8@16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageWithSelected:"),
                        (IMP)DNYTIconImageForSelected, "@20@0:8B16");
        class_addMethod(iconClass, NSSelectorFromString(@"delhiIconImageWithSelected:"),
                        (IMP)DNYTIconImageForSelected, "@20@0:8B16");
        class_addMethod(iconClass, NSSelectorFromString(@"iconImageForContextMenu"),
                        (IMP)DNYTIconImagePlain, "@16@0:8");
        objc_registerClassPair(iconClass);
    });
    return iconClass;
}

static UIImage *DNYTNativeSettingsIconImage(NSString *title) {
    if ([title isEqualToString:@"SponsorBlock"]) {
        return DNYTAssetImage(@"sponsorblock_shield_template", @"play.shield");
    }
    if ([title isEqualToString:@"Shorts"]) return DNYTShortsImage(NO);
    if ([title isEqualToString:@"Downloads & Library"]) {
        return DNYTDownloadTabImage(NO);
    }
    NSString *symbol = [title isEqualToString:@"itzzace"] ? @"person.crop.circle" : DNYTNativeMenuRow(title)[@"symbol"];
    return symbol.length != 0 ? [UIImage systemImageNamed:symbol] : nil;
}

static UIImage *DNYTSquaredIcon(UIImage *image) {
    if (image == nil) return nil;
    CGFloat side = MAX(image.size.width, image.size.height);
    if (side <= 0.0) return image;
    UIGraphicsImageRendererFormat *format =
        UIGraphicsImageRendererFormat.preferredFormat;
    format.opaque = NO;
    format.scale = image.scale;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                               format:format];
    UIImage *padded = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [image drawInRect:CGRectMake((side - image.size.width) / 2.0,
                                     (side - image.size.height) / 2.0,
                                     image.size.width, image.size.height)];
    }];
    return [padded imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static void DNYTApplyNativeSettingsIcon(id item, NSString *title) {
    SEL setSettingIcon = NSSelectorFromString(@"setSettingIcon:");
    if (item == nil || ![item respondsToSelector:setSettingIcon]) return;
    Class iconClass = DNYTSettingIconClass();
    UIImage *image = DNYTSquaredIcon(DNYTNativeSettingsIconImage(title));
    if (iconClass == Nil || image == nil) return;
    id icon = [iconClass new];
    objc_setAssociatedObject(icon, DNYTSettingIconImageKey, image,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id))objc_msgSend)(item, setSettingIcon, icon);
}

static id DNYTNativePlainItem(NSString *title, NSString *description) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    if (itemClass == Nil) return nil;
    SEL described = NSSelectorFromString(
        @"itemWithTitle:titleDescription:accessibilityIdentifier:detailTextBlock:"
         "selectBlock:");
    if (description != nil && [itemClass respondsToSelector:described]) {
        return ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
            itemClass, described, title, description,
            DNYTInertIdentifier, nil, nil);
    }
    SEL plain = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (![itemClass respondsToSelector:plain]) return nil;
    return ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        itemClass, plain, title, DNYTInertIdentifier, nil, nil);
}

static void DNYTMakeItemInert(id item) {
    if (item == nil) return;
    for (NSString *name in @[@"setInkEnabled:", @"setEnabled:", @"setSettingEnabled:"]) {
        SEL selector = NSSelectorFromString(name);
        if ([item respondsToSelector:selector]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(item, selector, NO);
        }
    }
}

@interface DNYTDeveloperHoldTarget : NSObject
@property(nonatomic, weak) UIView *cell;
@end

@implementation DNYTDeveloperHoldTarget

- (void)handleHold:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    UIResponder *responder = self.cell;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) {
        responder = responder.nextResponder;
    }
    UINavigationController *navigation =
        ((UIViewController *)responder).navigationController;
    if (navigation == nil) return;
    [navigation pushViewController:DNYTMakeDownloadLogController() animated:YES];
}

@end

static void DNYTSettingsCellLayout(id receiver, SEL selector) {
    if (OriginalSettingsCellLayout != NULL) {
        ((void (*)(id, SEL))OriginalSettingsCellLayout)(receiver, selector);
    }
    if (![receiver isKindOfClass:UIView.class]) return;
    UIView *cell = receiver;
    NSString *identifier = cell.accessibilityIdentifier;
    UIView *host = cell;
    if ([cell respondsToSelector:@selector(contentView)]) {
        UIView *content = ((UIView *(*)(id, SEL))objc_msgSend)(
            cell, @selector(contentView));
        if (content != nil) host = content;
    }
    UISearchBar *field = (UISearchBar *)[host viewWithTag:DNYTSearchFieldTag];
    if ([identifier isEqualToString:@"DNYTSearchItem"]) {
        if (field == nil) {
            field = [UISearchBar new];
            field.tag = DNYTSearchFieldTag;
            field.placeholder = DNYTLocalized(@"Search");
            field.searchBarStyle = UISearchBarStyleMinimal;
            field.userInteractionEnabled = NO;
            [host addSubview:field];
        }
        field.frame = CGRectInset(host.bounds, -8.0, 0.0);
        [host bringSubviewToFront:field];
        cell.userInteractionEnabled = YES;
        return;
    }
    if (field != nil) [field removeFromSuperview];
    if ([identifier isEqualToString:@"DNYTDeveloperItem"] &&
        objc_getAssociatedObject(cell, DNYTDeveloperHoldKey) == nil) {
        DNYTDeveloperHoldTarget *target = [DNYTDeveloperHoldTarget new];
        target.cell = cell;
        UILongPressGestureRecognizer *hold =
            [[UILongPressGestureRecognizer alloc] initWithTarget:target
                                                          action:@selector(handleHold:)];
        hold.minimumPressDuration = 4.0;
        [cell addGestureRecognizer:hold];
        objc_setAssociatedObject(cell, DNYTDeveloperHoldKey, target,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    cell.userInteractionEnabled = ![identifier isEqualToString:DNYTInertIdentifier];
}

static id DNYTNativeSearchRow(id settingsController) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    SEL plain = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (itemClass == Nil || ![itemClass respondsToSelector:plain]) return nil;
    __weak id weakController = settingsController;
    BOOL (^select)(id, NSUInteger) = ^BOOL(__unused id cell, __unused NSUInteger index) {
        id controller = weakController;
        if (![controller isKindOfClass:UIViewController.class]) return NO;
        DNYTPresentSettingsSearchOverlay(controller);
        return YES;
    };
    return ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        itemClass, plain, @" ", @"DNYTSearchItem", nil, [select copy]);
}

static id DNYTNativeSettingsItem(NSString *title,
                                   id settingsController,
                                   DNYTNativeBuilder builder) {
    Class itemClass = NSClassFromString(@"YTSettingsSectionItem");
    SEL selector = NSSelectorFromString(
        @"itemWithTitle:accessibilityIdentifier:detailTextBlock:selectBlock:");
    if (itemClass == Nil || ![itemClass respondsToSelector:selector]) return nil;
    NSString *(^detail)(void) = builder == nil
        ? (NSString *(^)(void))nil
        : ^NSString *{ return @"›"; };
    BOOL (^select)(id, NSUInteger) = builder == nil
        ? (BOOL (^)(id, NSUInteger))nil
        : ^BOOL(__unused id cell, __unused NSUInteger index) {
            UIViewController *controller = builder();
            if (controller == nil) return NO;
            SEL push = NSSelectorFromString(@"pushViewController:");
            if ([settingsController respondsToSelector:push]) {
                ((void (*)(id, SEL, id))objc_msgSend)(settingsController, push, controller);
                return YES;
            }
            UINavigationController *navigation =
                [settingsController isKindOfClass:UIViewController.class]
                    ? ((UIViewController *)settingsController).navigationController : nil;
            [navigation pushViewController:controller animated:YES];
            return navigation != nil;
        };
    SEL described = NSSelectorFromString(
        @"itemWithTitle:titleDescription:accessibilityIdentifier:detailTextBlock:"
         "selectBlock:");
    NSString *subtitle = DNYTNativeSettingsSubtitle(title);
    NSString *localizedTitle = DNYTLocalized(title);
    id item = nil;
    if (subtitle.length != 0 && [itemClass respondsToSelector:described]) {
        item = ((id (*)(id, SEL, id, id, id, id, id))objc_msgSend)(
            itemClass, described, localizedTitle, subtitle,
            @"DNYTNativeSettingsItem", detail, select);
    } else {
        item = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
            itemClass, selector, localizedTitle, @"DNYTNativeSettingsItem",
            detail, select);
    }
    DNYTApplyNativeSettingsIcon(item, title);
    return item;
}

static void DNYTUpdateNativeSettingsSection(id receiver, SEL selector,
                                              NSUInteger category, id entry) {
    if (category != DNYTNativeSettingsCategory) {
        if (OriginalUpdateSettingsSection != NULL) {
            ((void (*)(id, SEL, NSUInteger, id))OriginalUpdateSettingsSection)(
                receiver, selector, category, entry);
        }
        return;
    }

    id settingsController = nil;
    @try {
        settingsController = [receiver valueForKey:@"_settingsViewControllerDelegate"];
    } @catch (__unused NSException *exception) {
        return;
    }
    NSMutableDictionary<NSString *, DNYTNativeBuilder> *builders = [@{
        @"Downloads & Library": [^UIViewController *{
            DNYTDownloadsController *controller = [DNYTDownloadsController new];
            controller.hidesSettingsButton = YES;
            return controller;
        } copy],
        @"itzzace": [^UIViewController *{
            NSURL *URL = [NSURL URLWithString:@"https://github.com/duynamlaocai/DNRepo"];
            [UIApplication.sharedApplication openURL:URL options:@{}
                                   completionHandler:nil];
            return nil;
        } copy]
    } mutableCopy];
    for (NSDictionary *section in DNYTSettingsMenu()) {
        for (NSDictionary *row in section[@"rows"]) {
            NSString *pageID = row[@"id"];
            builders[row[@"title"]] = [^UIViewController *{ return DNYTMakeSettingsPage(pageID); } copy];
        }
    }

    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *definition in DNYTNativeLayout()) {
        NSString *kind = definition[@"kind"];
        NSString *title = definition[@"title"];
        id item = nil;
        if ([kind isEqualToString:@"search"]) {
            item = DNYTNativeSearchRow(settingsController);
        } else if ([kind isEqualToString:@"header"]) {
            item = DNYTNativePlainItem(nil, DNYTLocalized(title));
            DNYTMakeItemInert(item);
        } else if ([kind isEqualToString:@"footer"]) {
            NSString *info = [DNYTDeviceInformationText()
                stringByReplacingOccurrencesOfString:@"\n" withString:@"  •  "];
            item = DNYTNativePlainItem(nil, info);
            DNYTMakeItemInert(item);
        } else {
            item = DNYTNativeSettingsItem(title, settingsController, builders[title]);
            if ([definition[@"developer"] boolValue] && item != nil) {
                SEL setIdentifier = NSSelectorFromString(@"setAccessibilityIdentifier:");
                if ([item respondsToSelector:setIdentifier]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(
                        item, setIdentifier, @"DNYTDeveloperItem");
                }
            }
        }
        if (item != nil) [items addObject:item];
    }

    SEL modern = NSSelectorFromString(
        @"setSectionItems:forCategory:title:icon:titleDescription:headerHidden:");
    SEL legacy = NSSelectorFromString(
        @"setSectionItems:forCategory:title:titleDescription:headerHidden:");
    if ([settingsController respondsToSelector:modern]) {
        id icon = [NSClassFromString(@"YTIIcon") new];
        SEL setIconType = NSSelectorFromString(@"setIconType:");
        if ([icon respondsToSelector:setIconType]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(icon, setIconType, 44);
        }
        ((void (*)(id, SEL, id, NSUInteger, id, id, id, BOOL))objc_msgSend)(
            settingsController, modern, items, category, @"DNYT", icon, nil, NO);
    } else if ([settingsController respondsToSelector:legacy]) {
        ((void (*)(id, SEL, id, NSUInteger, id, id, BOOL))objc_msgSend)(
            settingsController, legacy, items, category, @"DNYT", nil, NO);
    }
}

void DNYTInstallNativeSettingsHooks(void) {
    DNYTInstallClassHook(@"YTAppSettingsPresentationData", @"settingsCategoryOrder",
                           (IMP)DNYTSettingsCategoryOrder,
                           &OriginalSettingsCategoryOrder);
    DNYTInstallInstanceHook(@"YTSettingsSectionItemManager",
                              @"updateSectionForCategory:withEntry:",
                              (IMP)DNYTUpdateNativeSettingsSection,
                              &OriginalUpdateSettingsSection);
    DNYTInstallInstanceHook(@"YTSettingsCell", @"layoutSubviews",
                              (IMP)DNYTSettingsCellLayout,
                              &OriginalSettingsCellLayout);
    DNYTInstallClassHook(@"YTAppSettingsGroupPresentationData", @"orderedGroups",
                           (IMP)DNYTOrderedSettingsGroups,
                           &OriginalOrderedSettingsGroups);
    DNYTInstallInstanceHook(@"YTSettingsGroupData", @"titleForSettingGroupType:",
                              (IMP)DNYTSettingsGroupTitle,
                              &OriginalSettingsGroupTitle);
    DNYTInstallInstanceHook(@"YTSettingsGroupData", @"orderedCategoriesForGroupType:",
                              (IMP)DNYTOrderedGroupCategories,
                              &OriginalOrderedGroupCategories);
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (NSUInteger attempt = 1; attempt <= 60; attempt++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(attempt * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                DNYTInstallNativeSettingsHooks();
            });
        }
    });
}
