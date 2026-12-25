#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../Settings/DNYTDownloadsController.h"
#import "../../UI/Assets.h"
#import "../Interface/NavigationVisibility.h"
#import "../Downloads/DownloadLog.h"
#import "DuoKit.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// YouTube's tab bar: YTPivotBarView, or since 21.51 always YTFloatingPivotBarView (an inset,
// floating bar with its own glass). The two are separate classes with the same API.
static Class DNYTFloatingPivotClass(void) {
    static Class floating;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ floating = NSClassFromString(@"YTFloatingPivotBarView"); });
    return floating;
}

static BOOL DNYTIsFloatingPivotBar(UIView *view) {
    Class floating = DNYTFloatingPivotClass();
    return floating != Nil && [view isKindOfClass:floating];
}

BOOL DNYTIsPivotBarView(UIView *view) {
    static Class classic;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ classic = NSClassFromString(@"YTPivotBarView"); });
    return view != nil && ((classic != Nil && [view isKindOfClass:classic]) || DNYTIsFloatingPivotBar(view));
}

// The classic bar built in place of the floating one when the tab bar is Off (see
// DNYTFloatingAllocWithZone).
static const void *DNYTClassicForOffKey = &DNYTClassicForOffKey;
// Where the floating bar rests on screen (its top, with the screen height it was measured at).
static const void *DNYTFloatingRestAssociation = &DNYTFloatingRestAssociation;

// A hook on both bars calls the original of whichever class it's on.
#define DNYTPivotOriginal(receiver, name) (DNYTIsFloatingPivotBar(receiver) ? name##Floating : name)

static IMP OriginalSetPivotRenderer;
static IMP OriginalSetFloatingPivotRenderer;
static IMP OriginalPivotItemLayout;
static IMP OriginalPivotItemSetSelected;
static IMP OriginalPivotItemTraitChanged;
static IMP OriginalPivotLabelSetHidden;
static IMP OriginalPivotLabelSetAlpha;
static IMP OriginalPivotButtonLayout;
static IMP OriginalPivotBarLayout;
static IMP OriginalPivotBarLayoutFloating;
static IMP OriginalPivotControllerAppear;
static IMP OriginalSetDefaultSelectedPivot;
static BOOL DNYTStartupNative;
static IMP OriginalPivotBarStyleColors;
static IMP OriginalPivotBarSetBackgroundStyle;
static IMP OriginalPivotBarSetBackgroundStyleFloating;
static IMP OriginalAppViewDidLoad;
static IMP OriginalBrowseViewDidLoad;
static IMP OriginalBrowseResponseViewDidLoad;
static IMP OriginalWrapperViewDidLoad;
static const void *DNYTDownloadsAssociation = &DNYTDownloadsAssociation;
static const void *DNYTTabAssociation = &DNYTTabAssociation;
static const void *DNYTTabSelectedAssociation = &DNYTTabSelectedAssociation;
static const void *DNYTTabDragOutAssociation = &DNYTTabDragOutAssociation;
static const void *DNYTBuiltTabAssociation = &DNYTBuiltTabAssociation;

static id DNYTValue(id receiver, NSString *selectorName);

// YouTube's own icon type for Subscriptions, so it draws the tab like its others.
static NSInteger DNYTSubscriptionsIconType(void) {
    static NSInteger value = -1;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class iconClass = NSClassFromString(@"YTIIcon");
        id descriptor = [iconClass respondsToSelector:@selector(descriptor)]
            ? ((id (*)(id, SEL))objc_msgSend)(iconClass, @selector(descriptor)) : nil;
        SEL fieldSelector = NSSelectorFromString(@"fieldWithName:");
        id field = [descriptor respondsToSelector:fieldSelector]
            ? ((id (*)(id, SEL, id))objc_msgSend)(descriptor, fieldSelector, @"iconType") : nil;
        id enumDescriptor = DNYTValue(field, @"enumDescriptor");
        SEL lookup = NSSelectorFromString(@"getValue:forEnumTextFormatName:");
        if (![enumDescriptor respondsToSelector:lookup]) return;
        for (NSString *name in @[@"TAB_SUBSCRIPTIONS_CAIRO", @"TAB_SUBSCRIPTIONS"]) {
            int32_t found = 0;
            if (((BOOL (*)(id, SEL, int32_t *, id))objc_msgSend)(enumDescriptor, lookup, &found, name)) {
                value = found;
                break;
            }
        }
    });
    return value;
}
static BOOL DNYTStencilRendering;
static NSString * const DNYTPivotIdentifier = @"FEDNYT";
static NSInteger const DNYTExtraIconTag = 0x59414349;
static NSInteger const DNYTExtraLabelTag = 0x5941434A;
static BOOL DNYTStartupApplied;
static NSString *DNYTFirstVisiblePivot;

static BOOL DNYTNavigationRefreshScheduled;

static id DNYTValue(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    return receiver != nil && [receiver respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, selector)
        : nil;
}

static void DNYTSetValue(id receiver, NSString *selectorName, id value) {
    SEL selector = NSSelectorFromString(selectorName);
    if (receiver != nil && [receiver respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(receiver, selector, value);
    }
}

static id DNYTNew(NSString *className) {
    Class cls = NSClassFromString(className);
    return cls == Nil ? nil : [[cls alloc] init];
}

static id DNYTMakePivotItem(void) {
    Class rendererClass = NSClassFromString(@"YTIPivotBarRenderer");
    SEL factory = NSSelectorFromString(@"pivotSupportedRenderersWithBrowseId:title:iconType:");
    if (rendererClass != Nil && [rendererClass respondsToSelector:factory]) {
        id renderer = ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
            rendererClass,
            factory,
            DNYTPivotIdentifier,
            @"DNYT",
            77
        );
        id item = DNYTValue(renderer, @"pivotBarItemRenderer");
        if (item != nil) {
            DNYTSetValue(item, @"setPivotIdentifier:", DNYTPivotIdentifier);
        }
        if (renderer != nil) {
            return renderer;
        }
    }
    id browseEndpoint = DNYTNew(@"YTIBrowseEndpoint");
    id command = DNYTNew(@"YTICommand");
    id itemRenderer = DNYTNew(@"YTIPivotBarItemRenderer");
    id supportedRenderer = DNYTNew(@"YTIPivotBarSupportedRenderers");
    Class formattedClass = NSClassFromString(@"YTIFormattedString");
    SEL formattedSelector = NSSelectorFromString(@"formattedStringWithString:");
    if (browseEndpoint == nil || command == nil || itemRenderer == nil ||
        supportedRenderer == nil || formattedClass == Nil ||
        ![formattedClass respondsToSelector:formattedSelector]) {
        return nil;
    }

    DNYTSetValue(browseEndpoint, @"setBrowseId:", DNYTPivotIdentifier);
    DNYTSetValue(command, @"setBrowseEndpoint:", browseEndpoint);
    DNYTSetValue(itemRenderer, @"setPivotIdentifier:", DNYTPivotIdentifier);
    DNYTSetValue(itemRenderer, @"setNavigationEndpoint:", command);
    id title = ((id (*)(id, SEL, id))objc_msgSend)(
        formattedClass,
        formattedSelector,
        @"DNYT"
    );
    DNYTSetValue(itemRenderer, @"setTitle:", title);

    id icon = DNYTValue(itemRenderer, @"icon");
    SEL iconSelector = NSSelectorFromString(@"setIconType:");
    if ([icon respondsToSelector:iconSelector]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(icon, iconSelector, 77);
    }
    DNYTSetValue(
        supportedRenderer,
        @"setPivotBarItemRenderer:",
        itemRenderer
    );
    return supportedRenderer;
}

static id DNYTMakeBrowsePivotItem(NSString *browseID,
                                    NSString *title,
                                    NSInteger iconType) {
    Class rendererClass = NSClassFromString(@"YTIPivotBarRenderer");
    SEL factory = NSSelectorFromString(@"pivotSupportedRenderersWithBrowseId:title:iconType:");
    if (rendererClass != Nil && [rendererClass respondsToSelector:factory]) {
        id renderer = ((id (*)(id, SEL, id, id, NSInteger))objc_msgSend)(
            rendererClass, factory, browseID, title, iconType
        );
        id item = DNYTValue(renderer, @"pivotBarItemRenderer");
        if (item != nil) {
            DNYTSetValue(item, @"setPivotIdentifier:", browseID);
        }
        if (renderer != nil) {
            return renderer;
        }
    }
    id browseEndpoint = DNYTNew(@"YTIBrowseEndpoint");
    id command = DNYTNew(@"YTICommand");
    id itemRenderer = DNYTNew(@"YTIPivotBarItemRenderer");
    id supportedRenderer = DNYTNew(@"YTIPivotBarSupportedRenderers");
    Class formattedClass = NSClassFromString(@"YTIFormattedString");
    SEL formattedSelector = NSSelectorFromString(@"formattedStringWithString:");
    if (browseEndpoint == nil || command == nil || itemRenderer == nil ||
        supportedRenderer == nil || formattedClass == Nil ||
        ![formattedClass respondsToSelector:formattedSelector]) {
        return nil;
    }
    DNYTSetValue(browseEndpoint, @"setBrowseId:", browseID);
    DNYTSetValue(command, @"setBrowseEndpoint:", browseEndpoint);
    DNYTSetValue(itemRenderer, @"setPivotIdentifier:", browseID);
    DNYTSetValue(itemRenderer, @"setNavigationEndpoint:", command);
    id icon = DNYTValue(itemRenderer, @"icon");
    SEL setIconType = NSSelectorFromString(@"setIconType:");
    if ([icon respondsToSelector:setIconType]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(icon, setIconType, iconType);
    }
    id formatted = ((id (*)(id, SEL, id))objc_msgSend)(
        formattedClass, formattedSelector, title
    );
    DNYTSetValue(itemRenderer, @"setTitle:", formatted);
    DNYTSetValue(supportedRenderer, @"setPivotBarItemRenderer:", itemRenderer);
    return supportedRenderer;
}

static NSInteger DNYTInteger(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    return receiver != nil && [receiver respondsToSelector:selector]
        ? ((NSInteger (*)(id, SEL))objc_msgSend)(receiver, selector)
        : 0;
}

static NSString *DNYTBrowseIdentifier(UIViewController *controller) {
    id endpoint = DNYTValue(controller, @"navigationEndpoint");
    if (endpoint == nil) {
        endpoint = DNYTValue(controller, @"navEndpoint");
    }
    if (endpoint == nil) {
        @try {
            endpoint = [controller valueForKey:@"_navEndpoint"];
        } @catch (__unused NSException *exception) {
        }
    }
    id browseEndpoint = DNYTValue(endpoint, @"browseEndpoint");
    if (browseEndpoint == nil &&
        [endpoint respondsToSelector:NSSelectorFromString(@"browseId")]) {
        browseEndpoint = endpoint;
    }
    return DNYTValue(browseEndpoint, @"browseId");
}

static void DNYTAttachDownloads(UIViewController *controller) {
    if (!DNYTMasterEnabled() ||
        ![DNYTBrowseIdentifier(controller) isEqualToString:DNYTPivotIdentifier] ||
        objc_getAssociatedObject(controller, DNYTDownloadsAssociation) != nil) {
        return;
    }
    DNYTDownloadsController *downloads = [DNYTDownloadsController new];
    [controller addChildViewController:downloads];
    downloads.view.frame = controller.view.bounds;
    downloads.view.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    [controller.view addSubview:downloads.view];
    [downloads didMoveToParentViewController:controller];
    objc_setAssociatedObject(controller,
                             DNYTDownloadsAssociation,
                             downloads,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DNYTTryAttachDownloads(UIViewController *controller) {
    DNYTAttachDownloads(controller);
    if (objc_getAssociatedObject(controller, DNYTDownloadsAssociation) == nil) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTAttachDownloads(controller);
        });
    }
}

static void DNYTAppViewDidLoad(UIViewController *receiver, SEL selector) {
    if (OriginalAppViewDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalAppViewDidLoad)(receiver, selector);
    }
    DNYTTryAttachDownloads(receiver);
}

static void DNYTBrowseViewDidLoad(UIViewController *receiver, SEL selector) {
    if (OriginalBrowseViewDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalBrowseViewDidLoad)(receiver, selector);
    }
    DNYTTryAttachDownloads(receiver);
}

static void DNYTBrowseResponseViewDidLoad(UIViewController *receiver,
                                            SEL selector) {
    if (OriginalBrowseResponseViewDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalBrowseResponseViewDidLoad)(receiver, selector);
    }
    DNYTTryAttachDownloads(receiver);
}

static void DNYTWrapperViewDidLoad(UIViewController *receiver, SEL selector) {
    if (OriginalWrapperViewDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalWrapperViewDidLoad)(receiver, selector);
    }
    DNYTTryAttachDownloads(receiver);
}

static id DNYTTabValue(id receiver, NSArray<NSString *> *selectors) {
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if ([receiver respondsToSelector:selector]) {
            id value = ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
            if (value != nil) {
                return value;
            }
        }
    }
    return nil;
}

static NSString *DNYTTabToken(id item) {
    for (NSString *selectorName in @[
        @"pivotIdentifier",
        @"tabIdentifier",
        @"browseId"
    ]) {
        id value = DNYTTabValue(item, @[selectorName]);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            return [value lowercaseString];
        }
    }
    NSArray<NSString *> *activeRenderers =
        DNYTInteger(item, @"hasPivotBarItemRenderer") != 0
            ? @[@"pivotBarItemRenderer"]
            : (DNYTInteger(item, @"hasPivotBarIconOnlyItemRenderer") != 0
                ? @[@"pivotBarIconOnlyItemRenderer"]
                : @[@"pivotBarItemRenderer", @"pivotBarIconOnlyItemRenderer"]);
    for (NSString *rendererName in activeRenderers) {
        id nested = DNYTTabValue(item, @[rendererName]);
        if (nested != nil && nested != item) {
            NSString *token = DNYTTabToken(nested);
            if (token.length != 0) {
                return token;
            }
        }
    }
    id renderer = DNYTTabValue(item, @[@"renderer"]);
    if (renderer != nil && renderer != item) {
        NSString *token = DNYTTabToken(renderer);
        if (token.length != 0) {
            return token;
        }
    }
    id endpoint = DNYTTabValue(item, @[@"navigationEndpoint", @"endpoint"]);
    id browseEndpoint = DNYTTabValue(endpoint, @[@"browseEndpoint"]);
    id browseID = DNYTTabValue(browseEndpoint ?: endpoint, @[@"browseId"]);
    if ([browseID isKindOfClass:NSString.class] && [browseID length] != 0) {
        return [browseID lowercaseString];
    }
    id identifier = DNYTTabValue(item, @[@"identifier"]);
    return [identifier isKindOfClass:NSString.class]
        ? [identifier lowercaseString]
        : @"";
}

static NSMutableDictionary<NSString *, NSString *> *DNYTStartupIdentifiers;

static NSString *DNYTRawTabIdentifier(id item, NSUInteger depth) {
    if (item == nil || depth > 3) return nil;
    for (NSString *name in @[@"pivotIdentifier", @"tabIdentifier", @"browseId"]) {
        id value = DNYTTabValue(item, @[name]);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            return value;
        }
    }
    for (NSString *name in @[@"pivotBarItemRenderer", @"pivotBarIconOnlyItemRenderer",
                             @"renderer", @"navigationEndpoint", @"endpoint",
                             @"browseEndpoint"]) {
        id nested = DNYTTabValue(item, @[name]);
        if (nested == nil || nested == item) continue;
        NSString *found = DNYTRawTabIdentifier(nested, depth + 1);
        if (found.length != 0) return found;
    }
    return nil;
}

static void DNYTNoteStartupIdentifier(NSString *canonical, id item) {
    if (canonical.length == 0) return;
    NSString *identifier = DNYTRawTabIdentifier(item, 0);
    if (identifier.length == 0) return;
    if (DNYTStartupIdentifiers == nil) {
        DNYTStartupIdentifiers = [NSMutableDictionary dictionary];
    }
    if ([DNYTStartupIdentifiers[canonical] isEqualToString:identifier]) return;
    DNYTStartupIdentifiers[canonical] = identifier;
    [NSUserDefaults.standardUserDefaults
        setObject:DNYTStartupIdentifiers.allKeys
           forKey:@"DNYT.Preference.Tabs.Known"];
}

// The playlist picked for the Playlist tab, as a browse id (VL + playlist id).
static NSString *DNYTCustomPlaylistBrowseID(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"DNYT.Preference.Tabs.CustomPlaylist"];
    if (![stored isKindOfClass:NSString.class] || [stored length] == 0) return nil;
    return [@"VL" stringByAppendingString:stored];
}

// Playlist ids are random letters, so match the Playlist tab exactly and
// before the other tabs' substring checks.
static BOOL DNYTIsCustomPlaylistToken(NSString *token) {
    NSString *browseID = DNYTCustomPlaylistBrowseID();
    return browseID != nil && [token isEqualToString:browseID.lowercaseString];
}

static NSString *DNYTHideKeyForToken(NSString *token) {
    if (DNYTIsCustomPlaylistToken(token)) return @"DNYT.Preference.Tabs.Hidden.CustomPlaylist";
    if ([token containsString:@"uc-9-kytw8zkzndhqj6fgpwq"] ||
        [token containsString:@"music_home"]) {
        return @"DNYT.Preference.Tabs.Hidden.Music";
    }
    if ([token containsString:@"uc4r8dwomoi7cawx8_ljqhig"] ||
        [token containsString:@"trending_live"]) {
        return @"DNYT.Preference.Tabs.Hidden.Live";
    }
    if ([token containsString:@"ucopncn46ubxvtpkmrmu4abg"] ||
        [token containsString:@"gaming"]) {
        return @"DNYT.Preference.Tabs.Hidden.Gaming";
    }
    if ([token containsString:@"ucyfdidrxbb8qhf0nx7iooyw"] ||
        [token containsString:@"news"]) {
        return @"DNYT.Preference.Tabs.Hidden.News";
    }
    if ([token containsString:@"fecommunity"] ||
        [token containsString:@"communit"] ||
        [token containsString:@"post"]) {
        return @"DNYT.Preference.Tabs.Hidden.Posts";
    }
    if ([token containsString:@"ucegdi0xixxz-qjofpf4jskw"] ||
        [token containsString:@"sports"]) {
        return @"DNYT.Preference.Tabs.Hidden.Sports";
    }
    if ([token containsString:@"uctfrv9o2ahqozjjynzrv-xg"] ||
        [token containsString:@"learning"]) {
        return @"DNYT.Preference.Tabs.Hidden.Learning";
    }
    if ([token containsString:@"ucrpq4p1ql_hg8rkxikm1moq"] ||
        [token containsString:@"fashion"]) {
        return @"DNYT.Preference.Tabs.Hidden.Fashion";
    }
    if ([token containsString:@"feplaylist_aggregation"] ||
        [token containsString:@"playlist_aggregation"]) {
        return @"DNYT.Preference.Tabs.Hidden.Playlists";
    }
    if ([token containsString:@"festorefront"]) return @"DNYT.Preference.Tabs.Hidden.Movies";
    if ([token containsString:@"fecourses"]) return @"DNYT.Preference.Tabs.Hidden.Courses";
    if ([token containsString:@"femini_app_destination"]) return @"DNYT.Preference.Tabs.Hidden.Playables";
    if ([token containsString:@"fehype_leaderboard"]) return @"DNYT.Preference.Tabs.Hidden.Hype";
    if ([token containsString:@"fehistory"] ||
        [token isEqualToString:@"history"]) {
        return @"DNYT.Preference.Tabs.Hidden.History";
    }
    if ([token containsString:@"fenotifications_inbox"] ||
        [token containsString:@"notifications_inbox"]) {
        return @"DNYT.Preference.Tabs.Hidden.Notifs";
    }
    if ([token isEqualToString:@"vlwl"] ||
        [token containsString:@"watch_later"]) {
        return @"DNYT.Preference.Tabs.Hidden.WatchLater";
    }
    if ([token containsString:@"short"]) {
        return @"DNYT.Preference.Tabs.Hidden.Shorts";
    }
    if ([token containsString:@"subscription"]) {
        return @"DNYT.Preference.Tabs.Hidden.Subscriptions";
    }
    if ([token containsString:@"library"] ||
        [token containsString:@"you_tab"] ||
        [token isEqualToString:@"you"]) {
        return @"DNYT.Preference.Tabs.Hidden.Library";
    }
    if ([token containsString:@"create"] ||
        [token containsString:@"upload"] ||
        [token containsString:@"plus"]) {
        return @"DNYT.Preference.Tabs.Hidden.Create";
    }
    if ([token containsString:@"home"] ||
        [token containsString:@"what_to_watch"]) {
        return @"DNYT.Preference.Tabs.Hidden.Home";
    }
    return nil;
}

static NSString *DNYTCanonicalTabToken(NSString *token) {
    if (DNYTIsCustomPlaylistToken(token)) return @"customplaylist";
    if ([token containsString:@"uc-9-kytw8zkzndhqj6fgpwq"] ||
        [token containsString:@"music_home"]) {
        return @"music";
    }
    if ([token containsString:@"uc4r8dwomoi7cawx8_ljqhig"] ||
        [token containsString:@"trending_live"]) {
        return @"live";
    }
    if ([token containsString:@"ucopncn46ubxvtpkmrmu4abg"] ||
        [token containsString:@"gaming"]) {
        return @"gaming";
    }
    if ([token containsString:@"ucyfdidrxbb8qhf0nx7iooyw"] ||
        [token containsString:@"news"]) {
        return @"news";
    }
    if ([token containsString:@"fecommunity"] ||
        [token containsString:@"communit"] ||
        [token containsString:@"post"]) {
        return @"posts";
    }
    if ([token containsString:@"ucegdi0xixxz-qjofpf4jskw"] ||
        [token containsString:@"sports"]) {
        return @"sports";
    }
    if ([token containsString:@"uctfrv9o2ahqozjjynzrv-xg"] ||
        [token containsString:@"learning"]) {
        return @"learning";
    }
    if ([token containsString:@"ucrpq4p1ql_hg8rkxikm1moq"] ||
        [token containsString:@"fashion"]) {
        return @"fashion";
    }
    if ([token containsString:@"feplaylist_aggregation"] ||
        [token containsString:@"playlist_aggregation"]) {
        return @"playlists";
    }
    if ([token containsString:@"festorefront"]) return @"movies";
    if ([token containsString:@"fecourses"]) return @"courses";
    if ([token containsString:@"femini_app_destination"]) return @"playables";
    if ([token containsString:@"fehype_leaderboard"]) return @"hype";
    if ([token containsString:@"fehistory"] ||
        [token isEqualToString:@"history"]) {
        return @"history";
    }
    if ([token containsString:@"fenotifications_inbox"] ||
        [token containsString:@"notifications_inbox"]) {
        return @"notifications";
    }
    if ([token isEqualToString:@"vlwl"] ||
        [token containsString:@"watch_later"]) {
        return @"watchlater";
    }
    if ([token containsString:@"short"] || [token containsString:@"reel"]) {
        return @"shorts";
    }
    if ([token containsString:@"subscription"]) {
        return @"subscriptions";
    }
    if ([token containsString:@"library"] ||
        [token containsString:@"you_tab"] ||
        [token isEqualToString:@"you"]) {
        return @"you";
    }
    if ([token containsString:@"create"] ||
        [token containsString:@"upload"] ||
        [token containsString:@"plus"]) {
        return @"create";
    }
    if ([token containsString:@"home"] ||
        [token containsString:@"what_to_watch"]) {
        return @"home";
    }
    return token;
}

static NSArray *DNYTTabItems(id renderer, NSString **setterName) {
    NSArray<NSString *> *getters = @[
        @"itemsArray",
        @"items",
        @"pivotBarItemsArray",
        @"pivotBarItems"
    ];
    NSArray<NSString *> *setters = @[
        @"setItemsArray:",
        @"setItems:",
        @"setPivotBarItemsArray:",
        @"setPivotBarItems:"
    ];
    for (NSUInteger index = 0; index < getters.count; index++) {
        id value = DNYTTabValue(renderer, @[getters[index]]);
        if ([value isKindOfClass:NSArray.class]) {
            if (setterName != NULL) {
                *setterName = setters[index];
            }
            return value;
        }
    }
    return nil;
}

static NSInteger DNYTTabOrderIndex(NSString *token, NSArray *order) {
    NSString *canonical = DNYTCanonicalTabToken(token);
    for (NSUInteger index = 0; index < order.count; index++) {
        id value = order[index];
        if (![value isKindOfClass:NSString.class]) continue;
        NSString *entry = [value lowercaseString];
        if ([canonical isEqualToString:entry] ||
            [canonical isEqualToString:DNYTCanonicalTabToken(entry)]) {
            return (NSInteger)index;
        }
    }
    for (NSUInteger index = 0; index < order.count; index++) {
        id value = order[index];
        if (![value isKindOfClass:NSString.class]) continue;
        if ([token containsString:[value lowercaseString]]) return (NSInteger)index;
    }
    return NSIntegerMax;
}

static void DNYTSetTabTitle(id target, NSString *text) {
    Class formattedClass = NSClassFromString(@"YTIFormattedString");
    SEL formattedSelector = NSSelectorFromString(@"formattedStringWithString:");
    id value = text;
    if (formattedClass != Nil && [formattedClass respondsToSelector:formattedSelector]) {
        value = ((id (*)(id, SEL, id))objc_msgSend)(
            formattedClass,
            formattedSelector,
            text
        );
    }
    SEL selector = NSSelectorFromString(@"setTitle:");
    if ([target respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(target, selector, value);
    }
}

static void DNYTApplyTabName(id item, NSString *token) {
    NSDictionary *names =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:@"DNYT.Preference.Tabs.Names"];
    NSString *canonical = DNYTCanonicalTabToken(token);
    NSString *replacement = names[token] ?: names[canonical];
    // The tab editor saves the You tab's name under "library" (#343).
    if (replacement == nil && [canonical isEqualToString:@"you"]) replacement = names[@"library"];
    if (![replacement isKindOfClass:NSString.class] || replacement.length == 0) {
        return;
    }
    // Only touch the renderer that's set. Reading an unset one makes an empty
    // renderer, and setting its title replaces the real tab with a blank one.
    id target = item;
    if (DNYTInteger(item, @"hasPivotBarItemRenderer") != 0) {
        target = DNYTTabValue(item, @[@"pivotBarItemRenderer"]);
    } else if (DNYTInteger(item, @"hasPivotBarIconOnlyItemRenderer") != 0) {
        return; // icon-only tabs have no title
    }
    if (target == nil) return;
    DNYTSetTabTitle(target, replacement);
}

static BOOL DNYTTabFieldSet(id message, NSString *field) {
    NSString *suffix = [[field substringToIndex:1].uppercaseString stringByAppendingString:[field substringFromIndex:1]];
    SEL has = NSSelectorFromString([@"has" stringByAppendingString:suffix]);
    return ![message respondsToSelector:has] || ((BOOL (*)(id, SEL))objc_msgSend)(message, has);
}

static NSString *DNYTTabSetter(NSString *field) {
    return [NSString stringWithFormat:@"set%@%@:", [field substringToIndex:1].uppercaseString,
                                      [field substringFromIndex:1]];
}

static int32_t DNYTOneofCase(id message, NSString *oneof) {
    SEL selector = NSSelectorFromString([oneof stringByAppendingString:@"OneOfCase"]);
    return [message respondsToSelector:selector] ? ((int32_t (*)(id, SEL))objc_msgSend)(message, selector) : 0;
}

static const int32_t DNYTIconOnlyItemCase = 318370163;

static id DNYTLabeledTab(id item) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden") ||
        DNYTOneofCase(item, @"items") != DNYTIconOnlyItemCase) {
        return item;
    }
    id iconOnly = DNYTValue(item, @"pivotBarIconOnlyItemRenderer");
    id label = DNYTValue(DNYTValue(DNYTValue(iconOnly, @"accessibility"), @"accessibilityData"), @"label");
    id renderer = DNYTNew(@"YTIPivotBarItemRenderer");
    id supported = DNYTNew(@"YTIPivotBarSupportedRenderers");
    if (![label isKindOfClass:NSString.class] || [label length] == 0 || renderer == nil || supported == nil) {
        return item;
    }
    for (NSString *field in @[@"pivotIdentifier", @"targetId", @"navigationEndpoint", @"accessibility",
                              @"presentationStyle", @"trackingParams", @"progressIndicator",
                              @"onSelected", @"onDeselected", @"indicator", @"onLongPress"]) {
        if (DNYTTabFieldSet(iconOnly, field)) {
            DNYTSetValue(renderer, DNYTTabSetter(field), DNYTValue(iconOnly, field));
        }
    }
    NSString *image = @{@5: @"icon", @10: @"thumbnail", @16: @"avatar"}[@(DNYTOneofCase(iconOnly, @"image"))];
    if (image != nil) {
        DNYTSetValue(renderer, DNYTTabSetter(image), DNYTValue(iconOnly, image));
    }
    for (NSString *field in @[@"navigationType", @"notificationSelectionBehavior", @"isDisabled"]) {
        SEL getter = NSSelectorFromString(field);
        SEL setter = NSSelectorFromString(DNYTTabSetter(field));
        if (![iconOnly respondsToSelector:getter] || ![renderer respondsToSelector:setter] ||
            !DNYTTabFieldSet(iconOnly, field)) {
            continue;
        }
        if ([field isEqualToString:@"isDisabled"]) {
            BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(iconOnly, getter);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(renderer, setter, value);
        } else {
            int32_t value = ((int32_t (*)(id, SEL))objc_msgSend)(iconOnly, getter);
            ((void (*)(id, SEL, int32_t))objc_msgSend)(renderer, setter, value);
        }
    }
    DNYTSetTabTitle(renderer, label);
    DNYTSetValue(supported, @"setPivotBarItemRenderer:", renderer);
    return supported;
}

static void DNYTFillEmptyTabTitle(id item) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden")) return;
    id renderer = DNYTValue(item, @"pivotBarItemRenderer");
    if (renderer == nil) return;
    id title = DNYTValue(DNYTValue(renderer, @"title"), @"stringWithFormattingRemoved");
    if ([title isKindOfClass:NSString.class] && [title length] != 0) return;
    id label = DNYTValue(DNYTValue(DNYTValue(renderer, @"accessibility"), @"accessibilityData"), @"label");
    if (![label isKindOfClass:NSString.class] || [label length] == 0) return;
    DNYTSetTabTitle(renderer, label);
}

static BOOL DNYTIsDownloadTab(id item) {
    NSString *token = DNYTTabToken(item);
    if ([token containsString:@"dnyt"]) {
        return YES;
    }
    NSString *identifier = DNYTRawTabIdentifier(item, 0);
    if (identifier.length != 0) {
        return [[identifier lowercaseString] containsString:@"dnyt"];
    }
    NSString *description = [[item description] lowercaseString];
    return [description containsString:@"fednyt"] ||
        [description containsString:@"dnyt"];
}

static UIView *DNYTSelectedPivotItem(UIView *bar);
static NSString *DNYTPivotItemIdentifier(UIView *item);
static NSArray<UIView *> *DNYTSortedPivotItems(UIView *bar);

static void DNYTSetPivotRenderer(id receiver, SEL selector, id renderer) {
    if (renderer != nil) {
        NSString *setterName = nil;
        NSArray *items = DNYTTabItems(renderer, &setterName);
        if (items != nil) {
            NSMutableArray *filtered = [NSMutableArray array];
            BOOL hasDownloadTab = NO;
            for (id item in items) {
                id candidate = item;
                NSString *token = DNYTTabToken(candidate);
                if (DNYTIsDownloadTab(candidate)) {
                    BOOL duplicate = hasDownloadTab;
                    hasDownloadTab = YES;
                    DNYTNoteStartupIdentifier(@"dnyt", candidate);
                    if (!duplicate && DNYTMasterEnabled() &&
                        ![NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.Tabs.Hidden.DNYTTab"]) {
                        [filtered addObject:candidate];
                    }
                    continue;
                }
                NSString *hideKey = DNYTHideKeyForToken(token);
                DNYTNoteStartupIdentifier(DNYTCanonicalTabToken(token), candidate);
                if (DNYTMasterEnabled() && hideKey != nil &&
                    [NSUserDefaults.standardUserDefaults boolForKey:hideKey]) {
                    continue;
                }
                if (DNYTMasterEnabled()) {
                    candidate = DNYTLabeledTab(candidate);
                    DNYTApplyTabName(candidate, token);
                }
                [filtered addObject:candidate];
            }

            NSMutableArray<NSDictionary *> *extraTabs = [@[
                @{@"token": @"music", @"id": @"UC-9-kyTW8ZkZNDHQJ6FgpwQ",
                  @"title": @"Music", @"key": @"DNYT.Preference.Tabs.Hidden.Music", @"icon": @1001},
                @{@"token": @"live", @"id": @"UC4R8DWoMoI7CAwX8_LjQHig",
                  @"title": @"Live", @"key": @"DNYT.Preference.Tabs.Hidden.Live", @"icon": @1002},
                @{@"token": @"gaming", @"id": @"UCOpNcN46UbXVtpKMrmU4Abg",
                  @"title": @"Gaming", @"key": @"DNYT.Preference.Tabs.Hidden.Gaming", @"icon": @1003},
                @{@"token": @"news", @"id": @"UCYfdidRxbB8Qhf0Nx7ioOYw",
                  @"title": @"News", @"key": @"DNYT.Preference.Tabs.Hidden.News", @"icon": @1004},
                @{@"token": @"sports", @"id": @"UCEgdi0XIXXZ-qJOFPf4JSKw",
                  @"title": @"Sports", @"key": @"DNYT.Preference.Tabs.Hidden.Sports", @"icon": @1005},
                @{@"token": @"learning", @"id": @"UCtFRv9O2AHqOZjjynzrv-xg",
                  @"title": @"Learning", @"key": @"DNYT.Preference.Tabs.Hidden.Learning", @"icon": @1006},
                @{@"token": @"fashion", @"id": @"UCrpQ4p1Ql_hG8rKXIKM1MOQ",
                  @"title": @"Fashion", @"key": @"DNYT.Preference.Tabs.Hidden.Fashion", @"icon": @1007},
                @{@"token": @"playlists", @"id": @"FEplaylist_aggregation",
                  @"title": @"Playlists", @"key": @"DNYT.Preference.Tabs.Hidden.Playlists", @"icon": @1008},
                @{@"token": @"history", @"id": @"FEhistory",
                  @"title": @"History", @"key": @"DNYT.Preference.Tabs.Hidden.History", @"icon": @1009},
                @{@"token": @"notifications", @"id": @"FEnotifications_inbox",
                  @"title": @"Notifs", @"key": @"DNYT.Preference.Tabs.Hidden.Notifs", @"icon": @1010},
                @{@"token": @"watchlater", @"id": @"VLWL",
                  @"title": @"WLater", @"key": @"DNYT.Preference.Tabs.Hidden.WatchLater", @"icon": @1011},
                @{@"token": @"posts", @"id": @"FEpost_home",
                  @"title": @"Posts", @"key": @"DNYT.Preference.Tabs.Hidden.Posts", @"icon": @1012},
                @{@"token": @"movies", @"id": @"FEstorefront",
                  @"title": @"Movies", @"key": @"DNYT.Preference.Tabs.Hidden.Movies", @"icon": @1015},
                @{@"token": @"courses", @"id": @"FEcourses_destination",
                  @"title": @"Courses", @"key": @"DNYT.Preference.Tabs.Hidden.Courses", @"icon": @1016},
                @{@"token": @"playables", @"id": @"FEmini_app_destination",
                  @"title": @"Playables", @"key": @"DNYT.Preference.Tabs.Hidden.Playables", @"icon": @1017},
                @{@"token": @"hype", @"id": @"FEhype_leaderboard",
                  @"title": @"Charts", @"key": @"DNYT.Preference.Tabs.Hidden.Hype", @"icon": @1018},
                @{@"token": @"subscriptions", @"id": @"FEsubscriptions",
                  @"title": DNYTLocalized(@"Subscriptions"),
                  @"key": @"DNYT.Preference.Tabs.Hidden.Subscriptions",
                  @"icon": @(DNYTSubscriptionsIconType() > 0 ? DNYTSubscriptionsIconType() : 1013)}
            ] mutableCopy];
            NSString *playlistBrowseID = DNYTCustomPlaylistBrowseID();
            if (playlistBrowseID != nil) {
                [extraTabs addObject:@{@"token": @"customplaylist", @"id": playlistBrowseID,
                    @"title": @"Playlist", @"key": @"DNYT.Preference.Tabs.Hidden.CustomPlaylist", @"icon": @1014}];
            }
            NSMutableSet<NSString *> *present = [NSMutableSet set];
            for (id item in filtered) {
                [present addObject:DNYTCanonicalTabToken(DNYTTabToken(item))];
            }
            NSDictionary *customNames =
                [NSUserDefaults.standardUserDefaults dictionaryForKey:@"DNYT.Preference.Tabs.Names"];
            for (NSDictionary *entry in extraTabs) {
                NSString *token = entry[@"token"];
                if ([NSUserDefaults.standardUserDefaults boolForKey:entry[@"key"]] ||
                    [present containsObject:token]) {
                    continue;
                }
                NSString *title = customNames[token] ?: entry[@"title"];
                id item = DNYTMakeBrowsePivotItem(entry[@"id"],
                                                     title,
                                                     [entry[@"icon"] integerValue]);
                if (item != nil) {
                    id itemRenderer = DNYTValue(item, @"pivotBarItemRenderer");
                    if (itemRenderer != nil) {
                        objc_setAssociatedObject(itemRenderer, DNYTBuiltTabAssociation, @YES,
                                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    }
                    DNYTNoteStartupIdentifier(token, item);
                    [filtered addObject:item];
                    [present addObject:token];
                }
            }

            if (DNYTMasterEnabled() && !hasDownloadTab &&
                ![NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.Tabs.Hidden.DNYTTab"]) {
                id downloadItem = DNYTMakePivotItem();
                if (downloadItem != nil) {
                    DNYTNoteStartupIdentifier(@"dnyt", downloadItem);
                    [filtered addObject:downloadItem];
                }
            }

            if (DNYTMasterEnabled()) {
                for (id item in filtered) {
                    if (![DNYTCanonicalTabToken(DNYTTabToken(item)) isEqualToString:@"create"]) {
                        DNYTFillEmptyTabTitle(item);
                    }
                }
            }

            NSArray *order =
                [NSUserDefaults.standardUserDefaults arrayForKey:@"DNYT.Preference.Tabs.Order"];
            if (DNYTMasterEnabled() && order.count != 0) {
                [filtered sortUsingComparator:^NSComparisonResult(id left, id right) {
                    NSInteger leftIndex =
                        DNYTTabOrderIndex(DNYTTabToken(left), order);
                    NSInteger rightIndex =
                        DNYTTabOrderIndex(DNYTTabToken(right), order);
                    if (leftIndex == rightIndex) {
                        return NSOrderedSame;
                    }
                    return leftIndex < rightIndex
                        ? NSOrderedAscending
                        : NSOrderedDescending;
                }];
            }

            NSMutableArray<NSString *> *finalTokens = [NSMutableArray array];
            for (id item in filtered) {
                NSString *token = DNYTTabToken(item);
                [finalTokens addObject:[NSString stringWithFormat:@"%@=%ld", DNYTCanonicalTabToken(token),
                    (long)DNYTTabOrderIndex(token, order ?: @[])]];
            }
            DNYTDebugLog(@"tabbar", @"order %@ final %@", [order componentsJoinedByString:@","],
                           [finalTokens componentsJoinedByString:@","]);
            NSString *firstIdentifier = filtered.count != 0 ? DNYTRawTabIdentifier(filtered.firstObject, 0) : nil;
            if (firstIdentifier.length != 0) DNYTFirstVisiblePivot = [firstIdentifier copy];
            SEL setter = NSSelectorFromString(setterName);
            if ([items isKindOfClass:NSMutableArray.class]) {
                [(NSMutableArray *)items setArray:filtered];
            } else if ([renderer respondsToSelector:setter]) {
                ((void (*)(id, SEL, id))objc_msgSend)(renderer, setter, filtered);
            }
        }
    }

    static Class floatingClass;
    if (floatingClass == Nil) floatingClass = NSClassFromString(@"YTFloatingPivotBarView");
    BOOL floating = floatingClass != Nil && [receiver isKindOfClass:floatingClass];
    if (floating) {
        NSArray *tabs = renderer != nil ? DNYTTabItems(renderer, NULL) : nil;
        DNYTDebugLog(@"tabbar", @"floating bar renderer tabs=%lu", (unsigned long)tabs.count);
    }
    IMP original = floating ? OriginalSetFloatingPivotRenderer : OriginalSetPivotRenderer;
    // A new tab list makes the bar mark its first tab selected for a moment, and with the tabs
    // reordered that's another tab (the highlight ran to it and back on launch). The page showing
    // hasn't changed, so the tab that was selected stays selected.
    NSString *selectedBefore = [receiver isKindOfClass:UIView.class]
        ? DNYTPivotItemIdentifier(DNYTSelectedPivotItem((UIView *)receiver)) : nil;
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, renderer);
    }
    if (selectedBefore.length != 0 && [receiver isKindOfClass:UIView.class]) {
        UIView *bar = (UIView *)receiver;
        UIView *now = DNYTSelectedPivotItem(bar);
        if (![DNYTPivotItemIdentifier(now) isEqualToString:selectedBefore]) {
            UIView *keep = nil;
            for (UIView *item in DNYTSortedPivotItems(bar)) {
                if ([DNYTPivotItemIdentifier(item) isEqualToString:selectedBefore]) keep = item;
            }
            SEL setSelected = @selector(setSelected:);
            if (keep != nil && [keep respondsToSelector:setSelected] && [now respondsToSelector:setSelected]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(now, setSelected, NO);
                ((void (*)(id, SEL, BOOL))objc_msgSend)(keep, setSelected, YES);
            }
        }
    }
}

static id DNYTItemRenderer(UIView *view);

static BOOL DNYTItemFlag(UIView *item, const char *name) {
    Ivar flag = class_getInstanceVariable(object_getClass(item), name);
    return flag != NULL && strcmp(ivar_getTypeEncoding(flag), @encode(BOOL)) == 0 &&
        *(BOOL *)((uint8_t *)(__bridge void *)item + ivar_getOffset(flag));
}

static IMP OriginalIsIconsOnly;

static BOOL DNYTIsIconsOnly(id receiver, SEL selector) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden")) return NO;
    return OriginalIsIconsOnly != NULL && ((BOOL (*)(id, SEL))OriginalIsIconsOnly)(receiver, selector);
}

static BOOL DNYTYouTubeDropsTabTitle(UIView *item) {
    if (!DNYTItemFlag(item, "_enableIconOnlyBottomNav") && !DNYTItemFlag(item, "_enableIconOnlyOfflinePivotBar")) {
        return NO;
    }
    id renderer = DNYTItemRenderer(item);
    if (renderer == nil) return NO;
    id title = DNYTValue(DNYTValue(renderer, @"title"), @"stringWithFormattingRemoved");
    return ![title isKindOfClass:NSString.class] || [title length] == 0;
}

static BOOL DNYTYouTubeHidesTabLabels(UIView *item) {
    if (DNYTYouTubeDropsTabTitle(item)) return YES;
    SEL getter = NSSelectorFromString(@"hideLabel");
    if ([item respondsToSelector:getter] && ((BOOL (*)(id, SEL))objc_msgSend)(item, getter)) return YES;
    SEL barGetter = NSSelectorFromString(@"hideItemLabels");
    for (UIView *bar = item.superview; bar != nil; bar = bar.superview) {
        if ([bar respondsToSelector:barGetter]) return ((BOOL (*)(id, SEL))objc_msgSend)(bar, barGetter);
    }
    return NO;
}

static BOOL DNYTTabLabelsHidden(UIView *item) {
    BOOL hidden = DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden");
    static Class floatingClass;
    if (floatingClass == Nil) floatingClass = NSClassFromString(@"YTFloatingPivotBarView");
    SEL getter = NSSelectorFromString(@"hideLabel");
    SEL setter = NSSelectorFromString(@"setHideLabel:");
    if (floatingClass == Nil || ![item respondsToSelector:getter] || ![item respondsToSelector:setter]) {
        return hidden || DNYTYouTubeHidesTabLabels(item);
    }
    UIView *bar = item.superview;
    while (bar != nil && ![bar isKindOfClass:floatingClass]) bar = bar.superview;
    if (bar == nil) return hidden || DNYTYouTubeHidesTabLabels(item);
    if (((BOOL (*)(id, SEL))objc_msgSend)(item, getter) != hidden) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setter, hidden);
        [item setNeedsLayout];
    }
    return hidden || DNYTYouTubeDropsTabTitle(item);
}

static void DNYTSetLabelsHidden(UIView *view, BOOL hidden) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UILabel.class]) {
            subview.hidden = hidden;
            subview.alpha = hidden ? 0.0 : 1.0;
        }
        DNYTSetLabelsHidden(subview, hidden);
    }
}

static BOOL DNYTInsidePivotItem(UIView *view) {
    for (UIView *current = view.superview; current != nil; current = current.superview) {
        if ([NSStringFromClass(current.class) containsString:@"PivotBarItemView"]) {
            return YES;
        }
    }
    return NO;
}

static UIView *DNYTPivotItemAncestor(UIView *view) {
    for (UIView *current = view.superview; current != nil; current = current.superview) {
        if ([NSStringFromClass(current.class) containsString:@"PivotBarItemView"]) {
            return current;
        }
    }
    return nil;
}

static void DNYTPivotLabelSetHidden(UILabel *receiver,
                                      SEL selector,
                                      BOOL hidden) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden") &&
        DNYTInsidePivotItem(receiver)) {
        hidden = YES;
    }
    if (OriginalPivotLabelSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalPivotLabelSetHidden)(
            receiver, selector, hidden
        );
    }
}

static void DNYTPivotLabelSetAlpha(UILabel *receiver,
                                     SEL selector,
                                     CGFloat alpha) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Tabs.LabelsHidden") &&
        DNYTInsidePivotItem(receiver)) {
        alpha = 0.0;
    }
    if (OriginalPivotLabelSetAlpha != NULL) {
        ((void (*)(id, SEL, CGFloat))OriginalPivotLabelSetAlpha)(
            receiver, selector, alpha
        );
    }
}

static UIImageView *DNYTFindImageView(UIView *view);

static BOOL DNYTContainsLabel(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) return YES;
    for (UIView *child in view.subviews) {
        if (DNYTContainsLabel(child)) return YES;
    }
    return NO;
}

static void DNYTCollectIconCandidates(UIView *view,
                                        UIView *root,
                                        NSMutableArray<UIView *> *candidates) {
    if (view != root && ![view isKindOfClass:UILabel.class]) {
        NSString *name = NSStringFromClass(view.class).lowercaseString;
        CGFloat width = CGRectGetWidth(view.bounds);
        CGFloat height = CGRectGetHeight(view.bounds);
        BOOL iconClass = [view isKindOfClass:UIImageView.class] ||
            [name containsString:@"icon"] || [name containsString:@"image"];
        BOOL iconSize = width >= 12.0 && height >= 12.0 &&
            width <= 64.0 && height <= 64.0;
        if ((view.tag == 0x59414345 || view.tag == DNYTExtraIconTag ||
             iconClass) && iconSize) {
            [candidates addObject:view];
        }
    }
    for (UIView *child in view.subviews) {
        DNYTCollectIconCandidates(child, root, candidates);
    }
}

static UIView *DNYTIconContainer(UIView *candidate, UIView *root) {
    UIView *container = candidate;
    while (container.superview != nil && container.superview != root) {
        UIView *parent = container.superview;
        if (DNYTContainsLabel(parent) ||
            CGRectGetWidth(parent.bounds) > 80.0 ||
            CGRectGetHeight(parent.bounds) > 80.0) {
            break;
        }
        container = parent;
    }
    return container;
}

static void DNYTCenterPivotIcon(UIView *view, BOOL centered) {
    if (!centered) return;
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    DNYTCollectIconCandidates(view, view, candidates);
    UIView *candidate = nil;
    CGFloat bestScore = CGFLOAT_MAX;
    CGPoint rootCenter = CGPointMake(CGRectGetMidX(view.bounds),
                                     CGRectGetMidY(view.bounds));
    for (UIView *item in candidates) {
        CGPoint center = [item.superview convertPoint:item.center toView:view];
        CGFloat score = fabs(center.x - rootCenter.x) +
            fabs(CGRectGetWidth(item.bounds) - 24.0) * 0.25 +
            (item.hidden ? 100.0 : 0.0);
        if (item.tag == 0x59414345 || item.tag == DNYTExtraIconTag) {
            score -= 1000.0;
        }
        if (score < bestScore) {
            bestScore = score;
            candidate = item;
        }
    }
    UIView *iconView = candidate == nil ? nil : DNYTIconContainer(candidate, view);
    if (iconView == nil || iconView.superview == nil) return;
    CGPoint target = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds),
                                                     CGRectGetMidY(view.bounds))
                                toView:iconView.superview];
    iconView.center = target;
}

static UILabel *DNYTFindNativeLabel(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) {
        return (view.tag == 0x59414347 || view.tag == DNYTExtraLabelTag)
            ? nil : (UILabel *)view;
    }
    for (UIView *subview in view.subviews) {
        UILabel *label = DNYTFindNativeLabel(subview);
        if (label != nil) {
            return label;
        }
    }
    return nil;
}

static const void *DNYTNativeTextColorAssociation = &DNYTNativeTextColorAssociation;

// YouTube recolors its own tab labels when the bar changes style (the Shorts
// tab turns it dark), so follow the hidden native label's color when it has one.
static UIColor *DNYTNativeTabColor(UIView *view) {
    UILabel *nativeLabel = DNYTFindNativeLabel(view);
    if (nativeLabel == nil) return nil;
    UIColor *color = objc_getAssociatedObject(nativeLabel, DNYTNativeTextColorAssociation) ?:
        nativeLabel.textColor;
    CGFloat alpha = 0.0;
    if (![color getWhite:NULL alpha:&alpha] &&
        ![color getRed:NULL green:NULL blue:NULL alpha:&alpha]) return nil;
    return alpha > 0.2 ? color : nil;
}

static UIImageView *DNYTFindImageView(UIView *view);
static BOOL DNYTPivotItemSelected(UIView *item);
static NSString *DNYTPivotItemIdentifier(UIView *item);
static void DNYTCollectPivotItems(UIView *view, NSMutableArray<UIView *> *items);

static UIColor *DNYTTabForegroundColor(UIView *view) {
    // YouTube's label is only a guide while labels show: hidden, YouTube leaves it white even in
    // light mode.
    if (DNYTTabLabelsHidden(view)) {
        // Nothing of YouTube's to follow: the bar's own text color (dark on the Shorts bar too,
        // which YouTube switches to dark), not a guess from what's behind the tab.
        return [UIColor.labelColor resolvedColorWithTraitCollection:view.traitCollection];
    }
    UIColor *native = DNYTNativeTabColor(view);
    if (native != nil) return native;
    for (UIView *current = view.superview; current != nil; current = current.superview) {
        UIColor *color = [current.backgroundColor
            resolvedColorWithTraitCollection:view.traitCollection];
        CGFloat red = 0.0;
        CGFloat green = 0.0;
        CGFloat blue = 0.0;
        CGFloat alpha = 0.0;
        if ([color getRed:&red green:&green blue:&blue alpha:&alpha] &&
            alpha > 0.2) {
            CGFloat luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
            return luminance < 0.5 ? UIColor.whiteColor : UIColor.blackColor;
        }
    }
    return [UIColor.labelColor
        resolvedColorWithTraitCollection:view.traitCollection];
}

static UIImageView *DNYTFindImageView(UIView *view) {
    if ([view isKindOfClass:UIImageView.class]) {
        return (view.tag == 0x59414345 || view.tag == DNYTExtraIconTag)
            ? nil : (UIImageView *)view;
    }
    for (UIView *subview in view.subviews) {
        UIImageView *imageView = DNYTFindImageView(subview);
        if (imageView != nil) {
            return imageView;
        }
    }
    return nil;
}

static BOOL DNYTViewIsVisible(UIView *view) {
    if (view.window == nil) {
        return NO;
    }
    for (UIView *current = view; current != nil; current = current.superview) {
        if (current.hidden || current.alpha < 0.01) {
            return NO;
        }
    }
    return YES;
}

static UIView *DNYTFindDownloadsRoot(UIView *view) {
    if ([view.accessibilityIdentifier isEqualToString:@"DNYTDownloadsRoot"]) {
        return view;
    }
    for (UIView *subview in view.subviews) {
        UIView *result = DNYTFindDownloadsRoot(subview);
        if (result != nil) {
            return result;
        }
    }
    return nil;
}

static BOOL DNYTDownloadsAreVisible(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIView *root = DNYTFindDownloadsRoot(window);
            if (root != nil && DNYTViewIsVisible(root)) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL DNYTNativeTabRows(UIView *view, CGRect *iconFrame, CGRect *labelFrame) {
    for (UIView *sibling in view.superview.subviews) {
        if (sibling == view || ![NSStringFromClass(sibling.class) containsString:@"PivotBarItemView"]) {
            continue;
        }
        UIButton *button = DNYTValue(sibling, @"navigationButton");
        if (![button isKindOfClass:UIButton.class]) continue;
        UILabel *label = button.titleLabel;
        UIImageView *image = button.imageView;
        if (label.hidden || label.alpha < 0.01 || label.text.length == 0 || CGRectIsEmpty(label.frame) ||
            image == nil || image.hidden || CGRectIsEmpty(image.frame)) {
            continue;
        }
        // Measure the rows inside the sibling tab, not relative to this one:
        // tabs share a size, but on a vertical tab bar (iPhone Duo) they are
        // stacked, so converting to this tab would shift by the tab offset.
        *iconFrame = [button convertRect:image.frame toView:sibling];
        *labelFrame = [button convertRect:label.frame toView:sibling];
        return YES;
    }
    return NO;
}

static void DNYTLayoutTabIconAndLabel(UIView *view, UIView *icon, UILabel *label, BOOL hideLabel) {
    CGFloat width = CGRectGetWidth(view.bounds);
    CGFloat height = CGRectGetHeight(view.bounds);
    CGFloat size = 24.0;
    CGFloat labelHeight = ceil(label.font.lineHeight);
    CGFloat iconY = hideLabel ? (height - size) * 0.5 : (height - size - 2.0 - labelHeight) * 0.5;
    CGFloat labelY = iconY + size + 2.0;
    CGRect nativeIcon = CGRectZero;
    CGRect nativeLabel = CGRectZero;
    if (!hideLabel && DNYTNativeTabRows(view, &nativeIcon, &nativeLabel)) {
        iconY = CGRectGetMidY(nativeIcon) - size * 0.5;
        labelY = CGRectGetMinY(nativeLabel);
        labelHeight = CGRectGetHeight(nativeLabel);
    }
    icon.frame = CGRectMake((width - size) * 0.5, iconY, size, size);
    label.frame = CGRectMake(0.0, labelY, width, labelHeight);
}

static void DNYTRestorePivotItem(UIView *view,
                                   UILabel *nativeLabel,
                                   BOOL hideLabel) {
    [[view viewWithTag:0x59414347] removeFromSuperview];
    [[view viewWithTag:0x59414345] removeFromSuperview];
    objc_setAssociatedObject(view,
                             DNYTTabAssociation,
                             nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (nativeLabel != nil) {
        nativeLabel.hidden = hideLabel;
        nativeLabel.alpha = 1.0;
    }
    UIImageView *nativeImageView = DNYTFindImageView(view);
    if (nativeImageView != nil) {
        nativeImageView.hidden = NO;
    }
}

static void DNYTApplyDownloadIcon(UIView *view) {
    UILabel *nativeLabel = DNYTFindNativeLabel(view);
    NSString *token = DNYTTabToken(view);
    NSString *text = nativeLabel.text ?: @"";
    BOOL exactIdentifier = [token isEqualToString:@"fednyt"];
    BOOL exactLabel = [text caseInsensitiveCompare:@"DNYT"] == NSOrderedSame;
    BOOL associated = [objc_getAssociatedObject(
        view,
        DNYTTabAssociation
    ) boolValue];
    BOOL definiteOther = (token.length != 0 && !exactIdentifier) ||
        (text.length != 0 && !exactLabel);
    BOOL hideLabel = DNYTTabLabelsHidden(view);
    if (definiteOther) {
        DNYTRestorePivotItem(view, nativeLabel, hideLabel);
        return;
    }
    BOOL recognized = exactIdentifier || exactLabel || associated;
    if (!recognized) {
        return;
    }
    objc_setAssociatedObject(view,
                             DNYTTabAssociation,
                             @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIImageView *nativeImageView = DNYTFindImageView(view);
    UIColor *tabColor = DNYTTabForegroundColor(view);
    UILabel *label = (UILabel *)[view viewWithTag:0x59414347];
    if (nativeLabel != nil) {
        nativeLabel.text = @"";
        nativeLabel.hidden = YES;
        nativeLabel.alpha = 0.0;
    }
    if (label == nil) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.tag = 0x59414347;
        label.text = @"DNYT";
        label.font = nativeLabel.font ?: [UIFont systemFontOfSize:10.0];
        label.textAlignment = NSTextAlignmentCenter;
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth |
            UIViewAutoresizingFlexibleTopMargin;
        [view addSubview:label];
    }
    label.textColor = tabColor;
    label.hidden = hideLabel;
    label.alpha = 1.0;
    BOOL selected = [objc_getAssociatedObject(
        view,
        DNYTTabSelectedAssociation
    ) boolValue];
    SEL selectedSelector = NSSelectorFromString(@"isSelected");
    if ([view respondsToSelector:selectedSelector]) {
        selected = selected ||
            ((BOOL (*)(id, SEL))objc_msgSend)(view, selectedSelector);
    }
    selected = selected ||
        ((view.accessibilityTraits & UIAccessibilityTraitSelected) != 0) ||
        DNYTDownloadsAreVisible();
    if ([objc_getAssociatedObject(view, DNYTTabDragOutAssociation) boolValue]) selected = NO;
    UIImage *image = DNYTDownloadTabImage(selected);
    UIImageView *imageView = (UIImageView *)[view viewWithTag:0x59414345];
    if (imageView == nil) {
        imageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        imageView.tag = 0x59414345;
        imageView.contentMode = UIViewContentModeScaleAspectFit;
        imageView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
            UIViewAutoresizingFlexibleRightMargin |
            UIViewAutoresizingFlexibleBottomMargin;
        [view addSubview:imageView];
    }
    if (nativeImageView != nil && nativeImageView != imageView) {
        nativeImageView.hidden = YES;
    }
    imageView.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    imageView.tintColor = tabColor;
    imageView.hidden = NO;
    DNYTLayoutTabIconAndLabel(view, imageView, label, hideLabel);
}

static NSDictionary *DNYTExtraTabIcon(NSString *token) {
    static NSDictionary *icons;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        icons = @{
            @"music": @[@"yt_outline_music_24pt_3x_Normal",
                         @"music_24pt_3x_Normal",
                         @"music.note", @"music.note"],
            @"live": @[@"live_24pt_3x_Normal", @"ic_youtube_live_3x_Normal",
                        @"dot.radiowaves.left.and.right",
                        @"dot.radiowaves.left.and.right"],
            @"gaming": @[@"gaming_24pt_3x_Normal",
                          @"gaming_24pt_3x_Normal_fill",
                          @"gamecontroller", @"gamecontroller.fill"],
            @"news": @[@"news_24pt_3x_Normal", @"news_24pt_3x_Normal",
                        @"newspaper", @"newspaper.fill"],
            @"sports": @[@"G_sport", @"G_sport_fill",
                          @"trophy", @"trophy.fill"],
            @"learning": @[@"G_Learning", @"G_Learning_fill",
                            @"graduationcap", @"graduationcap.fill"],
            @"fashion": @[@"fashion_24pt_3x_Normal",
                           @"fashion_24pt_3x_Normal",
                           @"tshirt", @"tshirt.fill"],
            @"playlists": @[@"playlist", @"playlist_fill",
                             @"music.note.list", @"music.note.list"],
            @"history": @[@"history", @"history_fill",
                           @"clock.arrow.circlepath",
                           @"clock.arrow.circlepath"],
            @"notifications": @[@"ic_notifications_none_3x_Normal",
                                 @"ic_notifications_3x_Normal",
                                 @"bell", @"bell.fill"],
            @"customplaylist": @[@"playlist", @"playlist_fill",
                                  @"list.bullet.rectangle", @"list.bullet.rectangle.fill"],
            @"watchlater": @[@"clock_24pt_3x_Normal",
                              @"yt_fill_clock_24pt_3x_Normal",
                              @"clock", @"clock.fill"],
            @"posts": @[@"", @"",
                         @"bubble.left.and.bubble.right",
                         @"bubble.left.and.bubble.right.fill"],
            @"movies": @[@"", @"", @"film", @"film.fill"],
            @"courses": @[@"", @"", @"book.closed", @"book.closed.fill"],
            @"playables": @[@"", @"", @"puzzlepiece", @"puzzlepiece.fill"],
            @"hype": @[@"", @"", @"chart.bar", @"chart.bar.fill"],
            @"subscriptions": @[@"youtube_outline/subscriptions_cairo_24pt", @"youtube_fill/subscriptions_cairo_24pt",
                                 @"rectangle.stack", @"rectangle.stack.fill"]
        };
    });
    NSArray *values = icons[token];
    return values == nil ? nil : @{
        @"normalAsset": values[0],
        @"selectedAsset": values[1],
        @"normalSymbol": values[2],
        @"selectedSymbol": values[3]
    };
}

static BOOL DNYTPivotItemSelected(UIView *view) {
    if ([objc_getAssociatedObject(view, DNYTTabDragOutAssociation) boolValue]) return NO;
    BOOL selected = [objc_getAssociatedObject(
        view,
        DNYTTabSelectedAssociation
    ) boolValue];
    SEL selector = NSSelectorFromString(@"isSelected");
    if ([view respondsToSelector:selector]) {
        selected = selected ||
            ((BOOL (*)(id, SEL))objc_msgSend)(view, selector);
    }
    return selected ||
        ((view.accessibilityTraits & UIAccessibilityTraitSelected) != 0);
}

static id DNYTItemRenderer(UIView *view) {
    id renderer = nil;
    @try {
        renderer = [view valueForKey:@"renderer"];
    } @catch (__unused NSException *exception) {
    }
    return renderer;
}

static BOOL DNYTIsBuiltTab(id renderer) {
    if (renderer == nil) return NO;
    id nested = DNYTValue(renderer, @"pivotBarItemRenderer");
    return objc_getAssociatedObject(renderer, DNYTBuiltTabAssociation) != nil ||
        (nested != nil && objc_getAssociatedObject(nested, DNYTBuiltTabAssociation) != nil);
}

static void DNYTApplyExtraTabIcon(UIView *view) {
    NSString *token = DNYTCanonicalTabToken(DNYTTabToken(view));
    id renderer = token.length == 0 || [token isEqualToString:@"subscriptions"]
        ? DNYTItemRenderer(view) : nil;
    if (token.length == 0) token = DNYTCanonicalTabToken(DNYTTabToken(renderer));
    NSDictionary *config = DNYTExtraTabIcon(token);
    if (config == nil) {
        UILabel *nativeLabel = DNYTFindNativeLabel(view);
        NSString *hint = [[NSString stringWithFormat:@"%@ %@ %@ %@",
            nativeLabel.text ?: @"", view.accessibilityLabel ?: @"",
            view.accessibilityIdentifier ?: @"", view.description ?: @""] lowercaseString];
        NSDictionary *aliases = @{
            @"music": @[@"music"],
            @"live": @[@"live"],
            @"gaming": @[@"gaming"],
            @"news": @[@"news"],
            @"sports": @[@"sports"],
            @"learning": @[@"learning"],
            @"fashion": @[@"fashion"],
            @"playlists": @[@"playlists", @"playlist"],
            @"history": @[@"history"],
            @"notifications": @[@"notifs", @"notifications"],
            @"watchlater": @[@"wlater", @"watch later"],
            @"posts": @[@"posts", @"post"],
            @"movies": @[@"movies", @"storefront"],
            @"courses": @[@"courses"],
            @"playables": @[@"playables", @"mini_app"],
            @"hype": @[@"hype", @"charts"]
        };
        for (NSString *candidate in aliases) {
            for (NSString *alias in aliases[candidate]) {
                if ([hint containsString:alias]) {
                    token = candidate;
                    config = DNYTExtraTabIcon(token);
                    break;
                }
            }
            if (config != nil) break;
        }
    }
    if ([token isEqualToString:@"subscriptions"] &&
        (!DNYTIsBuiltTab(renderer) || DNYTSubscriptionsIconType() > 0)) {
        config = nil;
    }
    if (config == nil) {
        [[view viewWithTag:DNYTExtraIconTag] removeFromSuperview];
        [[view viewWithTag:DNYTExtraLabelTag] removeFromSuperview];
        return;
    }
    UIImageView *nativeImage = DNYTFindImageView(view);
    if (nativeImage != nil) {
        nativeImage.hidden = YES;
    }
    UIImageView *icon = (UIImageView *)[view viewWithTag:DNYTExtraIconTag];
    if (icon == nil) {
        icon = [[UIImageView alloc] initWithFrame:CGRectZero];
        icon.tag = DNYTExtraIconTag;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.userInteractionEnabled = NO;
        [view addSubview:icon];
    }
    BOOL selected = DNYTPivotItemSelected(view);
    NSString *asset = config[selected ? @"selectedAsset" : @"normalAsset"];
    NSString *symbol = config[selected ? @"selectedSymbol" : @"normalSymbol"];
    UIImage *image = DNYTAssetImage(asset, nil) ?:
        DNYTYouTubeImage(asset.length != 0 ? @[asset] : @[], symbol);
    if (image == nil) {
        image = [UIImage systemImageNamed:@"circle"];
    }
    icon.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    icon.tintColor = DNYTTabForegroundColor(view);
    icon.hidden = NO;
    BOOL hideLabel = DNYTTabLabelsHidden(view);
    UILabel *nativeLabel = DNYTFindNativeLabel(view);
    UILabel *label = (UILabel *)[view viewWithTag:DNYTExtraLabelTag];
    NSString *title = nativeLabel.text.length != 0
        ? nativeLabel.text : label.text;
    UIFont *font = nativeLabel.font ?: label.font;
    if (nativeLabel != nil) {
        nativeLabel.text = @"";
        nativeLabel.hidden = YES;
        nativeLabel.alpha = 0.0;
    }
    if (label == nil) {
        label = [[UILabel alloc] initWithFrame:CGRectZero];
        label.tag = DNYTExtraLabelTag;
        label.textAlignment = NSTextAlignmentCenter;
        label.userInteractionEnabled = NO;
        [view addSubview:label];
    }
    label.text = title;
    label.font = font ?: [UIFont systemFontOfSize:10.0];
    label.textColor = icon.tintColor;
    label.hidden = hideLabel;
    label.alpha = hideLabel ? 0.0 : 1.0;
    DNYTLayoutTabIconAndLabel(view, icon, label, hideLabel);
}

static NSString *const DNYTTintModeKey = @"DNYT.Preference.Tabs.SelectedTint";
static NSString *const DNYTTintColorKey = @"DNYT.Preference.Tabs.SelectedTintColor";
static const void *DNYTNativeIconAssociation = &DNYTNativeIconAssociation;
static IMP OriginalPivotLabelSetTextColor;
static NSInteger DNYTTintMode;
static UIColor *DNYTTintColor;

static NSString *DNYTPivotItemIdentifier(UIView *item);
static UIImageView *DNYTFindPhotoView(UIView *view);

static BOOL DNYTRefreshTabTint(void) {
    NSInteger mode = [DNYTPreferenceObject(DNYTTintModeKey) integerValue];
    id stored = DNYTPreferenceObject(DNYTTintColorKey);
    NSString *value = [[([stored isKindOfClass:NSString.class] ? stored : @"#0A84FF")
        stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    unsigned int rgb = 0x0A84FF;
    if (value.length == 6) [[NSScanner scannerWithString:value] scanHexInt:&rgb];
    UIColor *color = [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                                     green:((rgb >> 8) & 0xFF) / 255.0
                                      blue:(rgb & 0xFF) / 255.0
                                     alpha:1.0];
    BOOL changed = mode != DNYTTintMode || ![color isEqual:DNYTTintColor];
    DNYTTintMode = mode;
    DNYTTintColor = color;
    return changed;
}

static void DNYTSetLabelColor(UILabel *label, UIColor *color) {
    if (color == nil || [label.textColor isEqual:color]) return;
    if (OriginalPivotLabelSetTextColor != NULL) {
        ((void (*)(id, SEL, id))OriginalPivotLabelSetTextColor)(label, @selector(setTextColor:), color);
    } else {
        label.textColor = color;
    }
}

static void DNYTApplyTabTint(UIView *item);

static void DNYTPivotLabelSetTextColor(UILabel *receiver, SEL selector, UIColor *color) {
    if (DNYTTintMode != 0) {
        UIView *item = DNYTPivotItemAncestor(receiver);
        if (item != nil) {
            objc_setAssociatedObject(receiver, DNYTNativeTextColorAssociation, color,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (DNYTPivotItemSelected(item)) color = DNYTTintColor;
        }
    }
    if (OriginalPivotLabelSetTextColor != NULL) {
        ((void (*)(id, SEL, id))OriginalPivotLabelSetTextColor)(receiver, selector, color);
    }
    if (receiver.tag == 0x59414347 || receiver.tag == DNYTExtraLabelTag) return;
    UIView *item = DNYTPivotItemAncestor(receiver);
    if (item == nil) return;
    UIView *downloadIcon = [item viewWithTag:0x59414345];
    UIView *extraIcon = [item viewWithTag:DNYTExtraIconTag];
    if (downloadIcon == nil && extraIcon == nil) return;
    UIColor *tabColor = DNYTTabForegroundColor(item);
    downloadIcon.tintColor = tabColor;
    extraIcon.tintColor = tabColor;
    ((UILabel *)[item viewWithTag:0x59414347]).textColor = tabColor;
    ((UILabel *)[item viewWithTag:DNYTExtraLabelTag]).textColor = tabColor;
    if (DNYTTintMode != 0) DNYTApplyTabTint(item);
}

static void DNYTCollectLabels(UIView *view, NSMutableArray<UILabel *> *labels) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UILabel.class]) [labels addObject:(UILabel *)subview];
        DNYTCollectLabels(subview, labels);
    }
}

static void DNYTApplyTabTint(UIView *item) {
    BOOL tinted = DNYTTintMode != 0 && DNYTPivotItemSelected(item);
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    DNYTCollectLabels(item, labels);
    for (UILabel *label in labels) {
        UIColor *native = objc_getAssociatedObject(label, DNYTNativeTextColorAssociation);
        if (DNYTTintMode == 0) {
            if (native == nil) continue;
            objc_setAssociatedObject(label, DNYTNativeTextColorAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            DNYTSetLabelColor(label, native);
            continue;
        }
        if (native == nil && label.textColor != nil && ![label.textColor isEqual:DNYTTintColor]) {
            native = label.textColor;
            objc_setAssociatedObject(label, DNYTNativeTextColorAssociation, native,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        DNYTSetLabelColor(label, tinted ? DNYTTintColor : native);
    }
    BOOL avatar = [DNYTPivotItemIdentifier(item) isEqualToString:@"FElibrary"] &&
        DNYTFindPhotoView(item) != nil;
    BOOL tintIcon = tinted && DNYTTintMode == 2 && !avatar;
    for (NSNumber *tag in @[@0x59414345, @(DNYTExtraIconTag)]) {
        UIView *custom = [item viewWithTag:tag.integerValue];
        if (tintIcon && [custom isKindOfClass:UIImageView.class]) custom.tintColor = DNYTTintColor;
    }
    UIImageView *icon = DNYTFindImageView(item);
    NSArray *native = icon != nil ? objc_getAssociatedObject(icon, DNYTNativeIconAssociation) : nil;
    if (native == nil) return;
    objc_setAssociatedObject(icon, DNYTNativeIconAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (icon.image == native[1]) icon.image = native[0];
    icon.tintColor = native[2];
}

static IMP OriginalIconTintSelected;

static UIColor *DNYTIconTintSelected(UIView *receiver, SEL selector) {
    if (DNYTTintMode == 2 && ![DNYTPivotItemIdentifier(receiver) isEqualToString:@"FElibrary"]) {
        return DNYTTintColor;
    }
    return OriginalIconTintSelected == NULL ? nil
        : ((id (*)(id, SEL))OriginalIconTintSelected)(receiver, selector);
}

static void DNYTRestyleSelectedTab(UIView *item) {
    SEL setter = NSSelectorFromString(@"setSelected:");
    if (!DNYTPivotItemSelected(item) || ![item respondsToSelector:setter]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setter, YES);
}

static void DNYTApplyPivotItemPresentation(UIView *view) {
    BOOL hideLabels = DNYTTabLabelsHidden(view);
    DNYTSetLabelsHidden(view, hideLabels);
    DNYTApplyDownloadIcon(view);
    DNYTApplyExtraTabIcon(view);
    DNYTCenterPivotIcon(view, hideLabels);
    DNYTApplyTabTint(view);
}

static void DNYTPivotButtonLayout(UIView *receiver, SEL selector) {
    if (OriginalPivotButtonLayout != NULL) {
        ((void (*)(id, SEL))OriginalPivotButtonLayout)(receiver, selector);
    }
    if (DNYTTintMode != 0) {
        UIView *tintItem = DNYTPivotItemAncestor(receiver);
        if (tintItem != nil) DNYTApplyTabTint(tintItem);
    }
    UIView *item = DNYTPivotItemAncestor(receiver);
    if (item == nil || CGRectIsEmpty(item.bounds) || !DNYTTabLabelsHidden(item)) return;
    DNYTSetLabelsHidden(receiver, YES);
    UIImageView *icon = nil;
    for (UIView *child in receiver.subviews) {
        if (![child isKindOfClass:UIImageView.class] || child.hidden ||
            CGRectGetWidth(child.bounds) < 12.0 ||
            CGRectGetHeight(child.bounds) < 12.0) {
            continue;
        }
        icon = (UIImageView *)child;
        break;
    }
    if (icon == nil) return;
    CGPoint target = [item convertPoint:CGPointMake(CGRectGetMidX(item.bounds),
                                                    CGRectGetMidY(item.bounds))
                                  toView:receiver];
    icon.center = target;
}

static BOOL DNYTContainsCreateText(NSString *value) {
    NSString *text = value.lowercaseString;
    return [text containsString:@"create"] ||
        [text containsString:@"upload"] ||
        [text containsString:@"add video"];
}

static void DNYTHideCreateViews(UIView *view) {
    BOOL hideCreate = [NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.Tabs.Hidden.Create"];
    for (UIView *subview in view.subviews) {
        NSString *label = subview.accessibilityLabel;
        NSString *identifier = subview.accessibilityIdentifier;
        NSString *className = NSStringFromClass(subview.class);
        if (hideCreate &&
            (DNYTContainsCreateText(label) ||
             DNYTContainsCreateText(identifier) ||
             DNYTContainsCreateText(className))) {
            subview.hidden = YES;
            subview.userInteractionEnabled = NO;
        }
        DNYTHideCreateViews(subview);
    }
}

static NSString * const DNYTTabBarGlassModeKey = @"DNYT.Preference.Tabs.GlassMode";

// 0 Default, 1 DNYT, 2 YouTube Glass, 3 Off, 4 DNYT Compact (reported as 1).
NSInteger DNYTTabBarGlassMode(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id value = [defaults objectForKey:DNYTTabBarGlassModeKey];
    if ([value respondsToSelector:@selector(integerValue)]) return [value integerValue] == 4 ? 1 : [value integerValue];
    return [defaults boolForKey:@"DNYT.Preference.Tabs.Glass"] ? 1 : 0;
}

// The DNYT bar at about the height of YouTube's own glass bar.
static BOOL DNYTTabBarCompact(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:DNYTTabBarGlassModeKey];
    return [value respondsToSelector:@selector(integerValue)] && [value integerValue] == 4;
}

BOOL DNYTTabBarOwnGlass(void) {
    return DNYTTabBarGlassMode() == 1;
}

static IMP DNYTOrigYouTubeGlass;
static IMP DNYTOrigYouTubeGlassImpl;
static IMP DNYTOrigGlassAvailable;
static IMP DNYTOrigGlassCompute;
static IMP DNYTOrigPivotGlassEffect;
static IMP DNYTOrigPivotGlassEffectStyle;

static BOOL DNYTForcedYouTubeGlass(IMP original, id receiver, SEL selector) {
    NSInteger mode = DNYTTabBarGlassMode();
    BOOL value = original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
    DNYTDebugLog(@"glass", @"%@ %@ original=%d mode=%ld", NSStringFromClass(object_getClass(receiver)),
                   NSStringFromSelector(selector), value, (long)mode);
    if (mode == 2) return YES;
    if (mode == 1 || mode == 3) return NO;
    return value;
}

static BOOL DNYTYouTubeGlass(id receiver, SEL selector) {
    return DNYTForcedYouTubeGlass(DNYTOrigYouTubeGlass, receiver, selector);
}

static BOOL DNYTYouTubeGlassImpl(id receiver, SEL selector) {
    return DNYTForcedYouTubeGlass(DNYTOrigYouTubeGlassImpl, receiver, selector);
}

static BOOL DNYTGlassAvailableValue(IMP original, id receiver, SEL selector) {
    BOOL value = original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
    DNYTDebugLog(@"glass", @"M3CLiquidGlass %@ original=%d", NSStringFromSelector(selector), value);
    if (DNYTTabBarGlassMode() == 2 && NSClassFromString(@"UIGlassEffect") != Nil) return YES;
    return value;
}

static BOOL DNYTGlassAvailable(id receiver, SEL selector) {
    return DNYTGlassAvailableValue(DNYTOrigGlassAvailable, receiver, selector);
}

static BOOL DNYTGlassCompute(id receiver, SEL selector) {
    return DNYTGlassAvailableValue(DNYTOrigGlassCompute, receiver, selector);
}

static id DNYTPivotGlassValue(id value, SEL selector) {
    NSInteger mode = DNYTTabBarGlassMode();
    DNYTDebugLog(@"glass", @"YTPivotBarView %@ effect=%@ mode=%ld", NSStringFromSelector(selector),
                   value != nil ? NSStringFromClass([value class]) : @"nil", (long)mode);
    return mode == 1 || mode == 3 ? nil : value;
}

static id DNYTPivotGlassEffect(id receiver, SEL selector) {
    id value = ((id (*)(id, SEL))DNYTOrigPivotGlassEffect)(receiver, selector);
    return DNYTPivotGlassValue(value, selector);
}

static id DNYTPivotGlassEffectStyle(id receiver, SEL selector, NSInteger style) {
    id value = ((id (*)(id, SEL, NSInteger))DNYTOrigPivotGlassEffectStyle)(receiver, selector, style);
    return DNYTPivotGlassValue(value, selector);
}

static IMP DNYTOrigFloatyBars;
static IMP DNYTOrigFloatyBarsImpl;
static IMP DNYTOrigFloatingStyle;
static IMP DNYTOrigFloatingStyleImpl;
static IMP DNYTOrigPivotSetFloatingStyle;

static BOOL DNYTFloatyValue(IMP original, id receiver, SEL selector) {
    BOOL value = original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
    NSInteger mode = DNYTTabBarGlassMode();
    DNYTDebugLog(@"glass", @"%@ %@ original=%d mode=%ld", NSStringFromClass(object_getClass(receiver)),
                   NSStringFromSelector(selector), value, (long)mode);
    if (mode == 2) return YES;
    if (mode == 1 || mode == 3) return NO;
    return value;
}

static BOOL DNYTFloatyBars(id receiver, SEL selector) {
    return DNYTFloatyValue(DNYTOrigFloatyBars, receiver, selector);
}

static BOOL DNYTFloatyBarsImpl(id receiver, SEL selector) {
    return DNYTFloatyValue(DNYTOrigFloatyBarsImpl, receiver, selector);
}

static long long DNYTFloatingStyleValue(IMP original, id receiver, SEL selector) {
    long long value = original != NULL ? ((long long (*)(id, SEL))original)(receiver, selector) : 0;
    NSInteger mode = DNYTTabBarGlassMode();
    DNYTDebugLog(@"glass", @"%@ %@ original=%lld mode=%ld", NSStringFromClass(object_getClass(receiver)),
                   NSStringFromSelector(selector), value, (long)mode);
    if (mode == 2) return 2;
    if (mode == 1 || mode == 3) return 0;
    return value;
}

static long long DNYTFloatingStyle(id receiver, SEL selector) {
    return DNYTFloatingStyleValue(DNYTOrigFloatingStyle, receiver, selector);
}

static long long DNYTFloatingStyleImpl(id receiver, SEL selector) {
    return DNYTFloatingStyleValue(DNYTOrigFloatingStyleImpl, receiver, selector);
}

static void DNYTPivotSetFloatingStyle(id receiver, SEL selector, long long style) {
    NSInteger mode = DNYTTabBarGlassMode();
    if ((mode == 1 || mode == 3) && style == 2) style = 0;
    ((void (*)(id, SEL, long long))DNYTOrigPivotSetFloatingStyle)(receiver, selector, style);
}

static BOOL DNYTMethodTypesMatch(Class cls, NSString *selector, BOOL meta, const char *prefix) {
    Method method = meta ? class_getClassMethod(cls, NSSelectorFromString(selector))
                         : class_getInstanceMethod(cls, NSSelectorFromString(selector));
    const char *types = method != NULL ? method_getTypeEncoding(method) : NULL;
    return types != NULL && strncmp(types, prefix, strlen(prefix)) == 0;
}

static IMP DNYTOrigInfoDictionary;
static IMP DNYTOrigInfoObject;
static NSString * const DNYTDesignCompatibilityKey = @"UIDesignRequiresCompatibility";

// Lets YouTube run above 60 Hz on ProMotion screens (iOS caps iPhone apps without this key).
static NSString * const DNYTFrameRateKey = @"CADisableMinimumFrameDurationOnPhone";
static BOOL DNYTStripDesignCompatibility;
static BOOL DNYTUnlockFrameRate;

static NSDictionary *DNYTInfoDictionary(NSBundle *self, SEL _cmd) {
    NSDictionary *info = ((id (*)(id, SEL))DNYTOrigInfoDictionary)(self, _cmd);
    if (self != NSBundle.mainBundle) return info;
    BOOL design = DNYTStripDesignCompatibility && info[DNYTDesignCompatibilityKey] != nil;
    BOOL frames = DNYTUnlockFrameRate && ![info[DNYTFrameRateKey] boolValue];
    if (!design && !frames) return info;
    NSMutableDictionary *copy = [info mutableCopy];
    if (design) [copy removeObjectForKey:DNYTDesignCompatibilityKey];
    if (frames) copy[DNYTFrameRateKey] = @YES;
    return copy;
}

static id DNYTInfoObject(NSBundle *self, SEL _cmd, NSString *key) {
    if (self == NSBundle.mainBundle) {
        if (DNYTStripDesignCompatibility && [key isEqualToString:DNYTDesignCompatibilityKey]) return nil;
        if (DNYTUnlockFrameRate && [key isEqualToString:DNYTFrameRateKey]) return @YES;
    }
    return ((id (*)(id, SEL, id))DNYTOrigInfoObject)(self, _cmd, key);
}

static void DNYTInstallInfoHooks(void) {
    static BOOL installed;
    if (installed) return;
    installed = YES;
    DNYTInstallInstanceHook(@"NSBundle", @"infoDictionary",
        (IMP)DNYTInfoDictionary, &DNYTOrigInfoDictionary);
    DNYTInstallInstanceHook(@"NSBundle", @"objectForInfoDictionaryKey:",
        (IMP)DNYTInfoObject, &DNYTOrigInfoObject);
}

// Before Core Animation first reads the key.
__attribute__((constructor)) static void DNYTInstallProMotion(void) {
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.App.ProMotion"]) return;
    DNYTUnlockFrameRate = YES;
    id info = (__bridge id)CFBundleGetInfoDictionary(CFBundleGetMainBundle());
    BOOL set = NO;
    if ([info respondsToSelector:@selector(setObject:forKey:)]) {
        @try {
            [info setObject:@YES forKey:DNYTFrameRateKey];
            set = YES;
        } @catch (__unused NSException *exception) {
        }
    }
    DNYTInstallInfoHooks();
    DNYTDownloadLog(@"promotion", @"frame rate key set=%d", set);
}

__attribute__((constructor)) static void DNYTInstallLiquidGlassDesign(void) {
    BOOL config = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfig"),
        @"mainAppCoreClientIos27EnableLiquidGlass", NO, "B16") &&
        DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIos27EnableLiquidGlass",
            (IMP)DNYTYouTubeGlass, &DNYTOrigYouTubeGlass);
    BOOL impl = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfigMainAppCoreClientImpl"),
        @"ios27EnableLiquidGlass", NO, "B16") &&
        DNYTInstallInstanceHook(@"YTColdConfigMainAppCoreClientImpl", @"ios27EnableLiquidGlass",
            (IMP)DNYTYouTubeGlassImpl, &DNYTOrigYouTubeGlassImpl);
    BOOL available = DNYTMethodTypesMatch(NSClassFromString(@"M3CLiquidGlass"),
        @"isLiquidGlassAvailable", YES, "B16") &&
        DNYTInstallClassHook(@"M3CLiquidGlass", @"isLiquidGlassAvailable",
            (IMP)DNYTGlassAvailable, &DNYTOrigGlassAvailable);
    BOOL compute = DNYTMethodTypesMatch(NSClassFromString(@"M3CLiquidGlass"),
        @"computeIsLiquidGlassAvailable", YES, "B16") &&
        DNYTInstallClassHook(@"M3CLiquidGlass", @"computeIsLiquidGlassAvailable",
            (IMP)DNYTGlassCompute, &DNYTOrigGlassCompute);
    BOOL effect = DNYTMethodTypesMatch(NSClassFromString(@"YTPivotBarView"), @"liquidGlassEffect", NO, "@16") &&
        DNYTInstallInstanceHook(@"YTPivotBarView", @"liquidGlassEffect",
            (IMP)DNYTPivotGlassEffect, &DNYTOrigPivotGlassEffect);
    BOOL effectStyle = DNYTMethodTypesMatch(NSClassFromString(@"YTPivotBarView"),
        @"liquidGlassEffectForPageStyle:", NO, "@24") &&
        DNYTInstallInstanceHook(@"YTPivotBarView", @"liquidGlassEffectForPageStyle:",
            (IMP)DNYTPivotGlassEffectStyle, &DNYTOrigPivotGlassEffectStyle);
    BOOL floaty = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfig"),
        @"mainAppCoreClientIosEnablePositionedFloatyBars", NO, "B16") &&
        DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosEnablePositionedFloatyBars",
            (IMP)DNYTFloatyBars, &DNYTOrigFloatyBars);
    BOOL floatyImpl = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfigMainAppCoreClientImpl"),
        @"iosEnablePositionedFloatyBars", NO, "B16") &&
        DNYTInstallInstanceHook(@"YTColdConfigMainAppCoreClientImpl", @"iosEnablePositionedFloatyBars",
            (IMP)DNYTFloatyBarsImpl, &DNYTOrigFloatyBarsImpl);
    BOOL floatStyle = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfig"),
        @"mainAppCoreClientIosFloatingBarStyle", NO, "q16") &&
        DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosFloatingBarStyle",
            (IMP)DNYTFloatingStyle, &DNYTOrigFloatingStyle);
    BOOL floatStyleImpl = DNYTMethodTypesMatch(NSClassFromString(@"YTColdConfigMainAppCoreClientImpl"),
        @"iosFloatingBarStyle", NO, "q16") &&
        DNYTInstallInstanceHook(@"YTColdConfigMainAppCoreClientImpl", @"iosFloatingBarStyle",
            (IMP)DNYTFloatingStyleImpl, &DNYTOrigFloatingStyleImpl);
    BOOL pivotStyle = DNYTMethodTypesMatch(NSClassFromString(@"YTPivotBarView"), @"setFloatingBarStyle:", NO, "v24") &&
        DNYTInstallInstanceHook(@"YTPivotBarView", @"setFloatingBarStyle:",
            (IMP)DNYTPivotSetFloatingStyle, &DNYTOrigPivotSetFloatingStyle);
    DNYTDownloadLog(@"glass", @"youtube glass hooks config=%d impl=%d available=%d compute=%d effect=%d style=%d "
                      "floaty=%d/%d floatStyle=%d/%d pivotStyle=%d mode=%ld",
                      config, impl, available, compute, effect, effectStyle, floaty, floatyImpl, floatStyle,
                      floatStyleImpl, pivotStyle, (long)DNYTTabBarGlassMode());
    if (NSClassFromString(@"UIGlassEffect") == Nil) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL any = DNYTTabBarGlassMode() == 1 || DNYTTabBarGlassMode() == 2;
    for (NSString *key in @[@"DNYT.Preference.Glass.TopBar",
                            @"DNYT.Preference.Glass.Menus", @"DNYT.Preference.Glass.Notices",
                            @"DNYT.Preference.Glass.Player"]) {
        if ([defaults boolForKey:key]) any = YES;
    }
    if (!any) return;
    id info = (__bridge id)CFBundleGetInfoDictionary(CFBundleGetMainBundle());
    if ([info respondsToSelector:@selector(removeObjectForKey:)]) {
        @try {
            [info removeObjectForKey:DNYTDesignCompatibilityKey];
        } @catch (__unused NSException *exception) {
        }
    }
    DNYTStripDesignCompatibility = YES;
    DNYTInstallInfoHooks();
}

static const void *DNYTPivotBarSolidAssociation = &DNYTPivotBarSolidAssociation;
static const void *DNYTPivotBarGlassAssociation = &DNYTPivotBarGlassAssociation;
static const void *DNYTPivotBarPillAssociation = &DNYTPivotBarPillAssociation;
static const void *DNYTPivotBarLensAssociation = &DNYTPivotBarLensAssociation;
static const void *DNYTPivotBarMagnifyAssociation = &DNYTPivotBarMagnifyAssociation;
static const void *DNYTPivotBarHoleAssociation = &DNYTPivotBarHoleAssociation;
static const void *DNYTPivotBarPressTimeAssociation = &DNYTPivotBarPressTimeAssociation;
static const void *DNYTPivotBarFadedAssociation = &DNYTPivotBarFadedAssociation;

// The stretch's touch glow takes the shape of the view it's on. On the bar (a plain rectangle,
// wider than the pill on iPad) that showed as a square slab around the pill, so skip it there.
static void (*OriginalFlexShowGlow)(id, SEL, CGPoint);
static void DNYTFlexShowGlow(id self, SEL _cmd, CGPoint point) {
    UIView *view = [(id<UIInteraction>)self view];
    if (DNYTIsPivotBarView(view)) return;
    OriginalFlexShowGlow(self, _cmd, point);
}
static void DNYTSkipBarFlexGlow(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class flex = NSClassFromString(@"_UIFlexInteraction");
        Method method = flex ? class_getInstanceMethod(flex, NSSelectorFromString(@"showGlowAt:")) : NULL;
        if (method == NULL) return;
        OriginalFlexShowGlow = (void (*)(id, SEL, CGPoint))method_getImplementation(method);
        method_setImplementation(method, (IMP)DNYTFlexShowGlow);
    });
}

static BOOL DNYTViewContainsPivotItem(UIView *view) {
    static Class itemClass;
    if (itemClass == Nil) itemClass = NSClassFromString(@"YTPivotBarItemView");
    if (itemClass != Nil && [view isKindOfClass:itemClass]) return YES;
    for (UIView *subview in view.subviews) {
        if (DNYTViewContainsPivotItem(subview)) return YES;
    }
    return NO;
}

static void DNYTCollectPivotItems(UIView *view, NSMutableArray<UIView *> *items) {
    static Class itemClass;
    if (itemClass == Nil) itemClass = NSClassFromString(@"YTPivotBarItemView");
    if (itemClass != Nil && [view isKindOfClass:itemClass]) {
        [items addObject:view];
        return;
    }
    for (UIView *subview in view.subviews) DNYTCollectPivotItems(subview, items);
}

static NSHashTable<UIView *> *DNYTPivotFadedViews(UIView *bar) {
    NSHashTable *faded = objc_getAssociatedObject(bar, DNYTPivotBarFadedAssociation);
    if (faded == nil) {
        faded = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(bar, DNYTPivotBarFadedAssociation, faded,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return faded;
}

static UIVisualEffect *DNYTMakeGlassEffect(BOOL interactive) {
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, interactive ? 1 : 0)
        : [effectClass new];
    SEL interactiveSelector = NSSelectorFromString(@"setInteractive:");
    if (interactive && [effect respondsToSelector:interactiveSelector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactiveSelector, YES);
    }
    return effect;
}


// The bar's own glass: the regular style, so it follows the user's Liquid Glass tint setting, made
// interactive for the squash-and-stretch (DNYTMakeGlassEffect(YES) would make it clear glass).
static UIVisualEffect *DNYTMakeBarGlassEffect(void) {
    UIVisualEffect *effect = DNYTMakeGlassEffect(NO);
    SEL interactiveSelector = NSSelectorFromString(@"setInteractive:");
    if ([effect respondsToSelector:interactiveSelector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(effect, interactiveSelector, YES);
    }
    return effect;
}

static UIView *DNYTSelectedPivotItem(UIView *bar) {
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    DNYTCollectPivotItems(bar, items);
    for (UIView *item in items) {
        if ([objc_getAssociatedObject(item, DNYTTabSelectedAssociation) boolValue]) return item;
    }
    return nil;
}

static id DNYTPivotControllerForView(UIView *view);

// The highlighted item, but only if it is the tab YouTube is really showing.
// With a tab hidden (like Shorts opened from a shelf), YouTube can be on that
// tab while the bar still highlights Home. A tap on Home must then switch
// tabs instead of being treated as a tap on the current tab (#231).
static UIView *DNYTCurrentPivotItem(UIView *bar) {
    UIView *selected = DNYTSelectedPivotItem(bar);
    if (selected == nil) return nil;
    id controller = DNYTPivotControllerForView(bar);
    SEL current = NSSelectorFromString(@"selectedPivotIdentifier");
    if (![controller respondsToSelector:current]) return selected;
    id identifier = ((id (*)(id, SEL))objc_msgSend)(controller, current);
    NSString *itemIdentifier = DNYTPivotItemIdentifier(selected);
    if (![identifier isKindOfClass:NSString.class] || [identifier length] == 0 || itemIdentifier == nil) return selected;
    if ([identifier caseInsensitiveCompare:itemIdentifier] == NSOrderedSame) return selected;
    DNYTDebugLog(@"tabbar", @"showing %@ but bar highlights %@", identifier, itemIdentifier);
    return nil;
}

static NSArray<UIView *> *DNYTSortedPivotItems(UIView *bar) {
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    DNYTCollectPivotItems(bar, items);
    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *item in items) {
        if (!item.hidden && CGRectGetWidth(item.bounds) > 0.0) [visible addObject:item];
    }
    [visible sortUsingComparator:^NSComparisonResult(UIView *left, UIView *right) {
        CGFloat a = CGRectGetMinX([left convertRect:left.bounds toView:bar]);
        CGFloat b = CGRectGetMinX([right convertRect:right.bounds toView:bar]);
        return a < b ? NSOrderedAscending : (a > b ? NSOrderedDescending : NSOrderedSame);
    }];
    return visible;
}

// Matches UIKit's own Liquid Glass tab bar (measured on iOS 27): buttons are 94pt wide, one every
// 86pt (so neighbours overlap by 8pt), 4pt in from the pill's ends; the selection lens is exactly one
// button. When that doesn't fit the pill (5 tabs on a phone), the step shrinks and the button stays
// 1.12 steps wide, e.g. 77pt buttons every 68.75pt in a 360pt pill.
static void DNYTTabGeometry(CGRect glass, NSUInteger count, CGFloat *start, CGFloat *step, CGFloat *overlap) {
    const CGFloat room = CGRectGetWidth(glass) - 8.0;
    CGFloat pitch = 86.0, spill = 8.0;
    if (count > 1 && 86.0 * (CGFloat)(count - 1) + 94.0 > room + 0.5) {
        pitch = room / ((CGFloat)count - 1.0 + 1.12);
        spill = pitch * 0.12;
    } else if (count > 0 && 86.0 * (CGFloat)(count - 1) + 94.0 < room - 0.5) {
        // The pill is wider than the tabs need (e.g. iPad): spread them like before.
        pitch = (room - 8.0) / (CGFloat)count;
    }
    if (start) *start = CGRectGetMinX(glass) + 4.0;
    if (step) *step = pitch;
    if (overlap) *overlap = spill;
}

static CGRect DNYTPillFrameForItem(UIView *bar, UIVisualEffectView *glass, UIView *item) {
    NSArray<UIView *> *sorted = DNYTSortedPivotItems(bar);
    NSUInteger index = [sorted indexOfObject:item];
    CGRect itemFrame = [item convertRect:item.bounds toView:bar];
    CGFloat inset = 4.0;
    CGFloat left = CGRectGetMinX(itemFrame) + 2.0;
    CGFloat right = CGRectGetMaxX(itemFrame) - 2.0;
    if (index != NSNotFound) {
        CGFloat start = 0.0, step = 0.0, overlap = 0.0;
        DNYTTabGeometry(glass.frame, sorted.count, &start, &step, &overlap);
        left = start + step * (CGFloat)index;
        right = left + step + overlap;
    }
    left = MAX(left, CGRectGetMinX(glass.frame) + inset);
    right = MIN(right, CGRectGetMaxX(glass.frame) - inset);
    return CGRectMake(left, CGRectGetMinY(glass.frame) + inset,
                      MAX(right - left, 20.0), CGRectGetHeight(glass.frame) - inset * 2.0);
}

static void DNYTLayoutItemsInGlass(UIView *bar, CGRect glassFrame) {
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    DNYTCollectPivotItems(bar, items);
    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *item in items) {
        if (!item.hidden && CGRectGetWidth(item.bounds) > 0.0) [visible addObject:item];
    }
    if (visible.count == 0) return;
    [visible sortUsingComparator:^NSComparisonResult(UIView *left, UIView *right) {
        CGFloat a = CGRectGetMinX([left convertRect:left.bounds toView:bar]);
        CGFloat b = CGRectGetMinX([right convertRect:right.bounds toView:bar]);
        return a < b ? NSOrderedAscending : (a > b ? NSOrderedDescending : NSOrderedSame);
    }];
    CGFloat start = 0.0, slot = 0.0, overlap = 0.0;
    DNYTTabGeometry(glassFrame, visible.count, &start, &slot, &overlap);
    for (NSUInteger index = 0; index < visible.count; index++) {
        UIView *item = visible[index];
        if (item.superview == nil) continue;
        CGRect current = [item convertRect:item.bounds toView:bar];
        CGRect target = CGRectMake(start + overlap * 0.5 + slot * index,
                                   CGRectGetMidY(glassFrame) - CGRectGetHeight(current) * 0.5,
                                   slot, CGRectGetHeight(current));
        CGRect local = [bar convertRect:target toView:item.superview];
        if (!CGRectEqualToRect(CGRectIntegral(item.frame), CGRectIntegral(local))) {
            item.frame = local;
        }
    }
}

// Icon-only tabs keep their renderer under iconOnlyItemRenderer.
static id DNYTPivotItemAnyRenderer(UIView *item) {
    id renderer = nil;
    @try {
        renderer = [item valueForKey:@"renderer"];
    } @catch (__unused NSException *exception) {
    }
    if (renderer != nil) return renderer;
    @try {
        renderer = [item valueForKey:@"iconOnlyItemRenderer"];
    } @catch (__unused NSException *exception) {
    }
    return renderer;
}

void DNYTSelectPivotItem(UIView *item) {
    id controller = nil;
    id renderer = nil;
    @try {
        controller = [item valueForKey:@"delegate"];
        renderer = [item valueForKey:@"renderer"];
    } @catch (__unused NSException *exception) {
    }
    NSString *identifier = nil;
    @try {
        identifier = [DNYTPivotItemAnyRenderer(item) valueForKey:@"pivotIdentifier"];
    } @catch (__unused NSException *exception) {
    }
    SEL tap = NSSelectorFromString(@"didTapItemWithRenderer:");
    if (renderer != nil && [controller respondsToSelector:tap]) {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, tap, renderer);
        return;
    }
    SEL select = NSSelectorFromString(@"selectItemWithPivotIdentifier:");
    if ([identifier isKindOfClass:NSString.class] && identifier.length != 0 &&
        [controller respondsToSelector:select]) {
        ((void (*)(id, SEL, id))objc_msgSend)(controller, select, identifier);
        return;
    }
    SEL buttonSelector = NSSelectorFromString(@"navigationButton");
    UIControl *button = [item respondsToSelector:buttonSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(item, buttonSelector) : nil;
    if ([button isKindOfClass:UIControl.class]) {
        [button sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
}

static UIColor *DNYTPillColor(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark
            ? [UIColor colorWithWhite:0.0 alpha:0.4]
            : [UIColor colorWithWhite:0.0 alpha:0.08];
    }];
}

static UIView *DNYTPivotItemsContainer(UIView *bar) {
    for (UIView *subview in bar.subviews) {
        if (DNYTViewContainsPivotItem(subview)) return subview;
    }
    return nil;
}

static void DNYTLensSetObject(id lens, NSString *name, id value) {
    SEL selector = NSSelectorFromString(name);
    if ([lens respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(lens, selector, value);
    }
}

static void DNYTLensSetInteger(id lens, NSString *name, NSInteger value) {
    SEL selector = NSSelectorFromString(name);
    if ([lens respondsToSelector:selector]) {
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(lens, selector, value);
    }
}

static void DNYTLensSetBool(id lens, NSString *name, BOOL value) {
    SEL selector = NSSelectorFromString(name);
    if ([lens respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(lens, selector, value);
    }
}

static UIView *DNYTMakeSystemLens(UIView *bar) {
    Class lensClass = NSClassFromString(@"_UILiquidLensView");
    SEL initSelector = NSSelectorFromString(@"initWithRestingBackground:");
    if (lensClass == Nil || ![lensClass instancesRespondToSelector:initSelector]) return nil;
    Class selectionClass = NSClassFromString(@"_UITabSelectionView");
    BOOL native = selectionClass != Nil && [selectionClass isSubclassOfClass:UIView.class];
    UIView *resting = native ? [selectionClass new] : [UIView new];
    if (!native) resting.backgroundColor = DNYTPillColor();
    UIView *lens = ((id (*)(id, SEL, id))objc_msgSend)([lensClass alloc], initSelector, resting);
    if (![lens isKindOfClass:UIView.class]) return nil;
    DNYTLensSetObject(lens, @"setLiftedContainerView:", bar);
    DNYTLensSetInteger(lens, @"setLiftedContentMode:", 1);
    DNYTLensSetInteger(lens, @"setStyle:", 1);
    DNYTLensSetBool(lens, @"setWarpsContentBelow:", YES);
    if (!native) {
        @try {
            [lens setValue:DNYTPillColor() forKey:@"restingBackgroundColor"];
        } @catch (__unused NSException *exception) {
        }
    }
    lens.userInteractionEnabled = YES;
    return lens;
}

static BOOL DNYTIsSystemLens(UIView *view) {
    Class lensClass = NSClassFromString(@"_UILiquidLensView");
    return lensClass != Nil && [view isKindOfClass:lensClass];
}

static void DNYTTrackLens(UIView *lens, CFTimeInterval seconds);
static void DNYTLowerWhenArrived(UIView *lens, CGPoint target, id token, dispatch_block_t lower);

static void DNYTLensSpring(NSTimeInterval response, CGFloat bounce, CGFloat velocity, dispatch_block_t animations) {
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState |
        UIViewAnimationOptionAllowUserInteraction;
    SEL spring = NSSelectorFromString(@"animateWithSpringDuration:bounce:initialSpringVelocity:delay:options:animations:completion:");
    if ([UIView respondsToSelector:spring]) {
        ((void (*)(id, SEL, NSTimeInterval, CGFloat, CGFloat, NSTimeInterval, UIViewAnimationOptions, id, id))objc_msgSend)(
            UIView.class, spring, response, bounce, velocity, 0.0, options, animations, nil);
    } else {
        [UIView animateWithDuration:response delay:0.0 usingSpringWithDamping:1.0 - bounce
              initialSpringVelocity:velocity options:options animations:animations completion:nil];
    }
}

static const void *DNYTPivotBarExpandedAssociation = &DNYTPivotBarExpandedAssociation;

static const void *DNYTPivotBarMinimizedAssociation = &DNYTPivotBarMinimizedAssociation;
static const void *DNYTPivotBarMiniAppliedAssociation = &DNYTPivotBarMiniAppliedAssociation;
static const void *DNYTPivotBarMiniMaskAssociation = &DNYTPivotBarMiniMaskAssociation;
static NSString *const DNYTMinimizeKey = @"DNYT.Preference.Tabs.GlassMinimize";
static __weak UIView *DNYTMinimizeBar;
static BOOL DNYTMinimizeEnabled;
static CGFloat DNYTMinimizeProgress;

static BOOL DNYTBarMinimized(UIView *bar) {
    return bar != nil && [objc_getAssociatedObject(bar, DNYTPivotBarMinimizedAssociation) boolValue];
}


static NSString *DNYTPivotItemIdentifier(UIView *item);

// A Short opened from Home or a channel plays without the Shorts tab being
// selected; the bar should still look and behave as it does on that tab.
static __weak UIViewController *DNYTVisibleReelRoot;

static BOOL DNYTShortsOnScreen(UIView *bar) {
    UIViewController *reel = DNYTVisibleReelRoot;
    if (reel.isViewLoaded && reel.view.window != nil && reel.view.window == bar.window) return YES;
    UIView *selected = DNYTSelectedPivotItem(bar);
    return selected != nil && [DNYTPivotItemIdentifier(selected) isEqualToString:@"FEshorts"];
}

static void DNYTRefreshBarForShorts(void) {
    UIView *bar = DNYTMinimizeBar;
    [bar setNeedsLayout];
    [bar layoutIfNeeded];
}

static IMP OriginalReelRootWillAppear;
static void DNYTReelRootWillAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    ((void (*)(id, SEL, BOOL))OriginalReelRootWillAppear)(receiver, selector, animated);
    DNYTVisibleReelRoot = receiver;
    DNYTRefreshBarForShorts();
}

static NSString *DNYTClearStuckBarAnimations(UIView *bar);

static UIView *DNYTFindPivotBar(UIView *root) {
    if (root == nil) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    for (NSUInteger visited = 0; queue.count != 0 && visited < 4000; visited++) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (DNYTIsPivotBarView(view)) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static IMP OriginalReelRootDidDisappear;
static void DNYTReelRootDidDisappear(UIViewController *receiver, SEL selector, BOOL animated) {
    ((void (*)(id, SEL, BOOL))OriginalReelRootDidDisappear)(receiver, selector, animated);
    if (DNYTVisibleReelRoot == receiver) DNYTVisibleReelRoot = nil;
    DNYTRefreshBarForShorts();
    // Swiping straight back out of a Short can leave the bar's switch to the
    // Shorts look running forever: it stays black, or its icons stay white in
    // Light Mode. Once the Short is gone, end whatever is still running. The
    // stuck animation can land a little late, so look a few times. Not before 1s:
    // YouTube's own switch back to the normal bar is still running before that,
    // and cutting it off left the glass dark in Light Mode (#384).
    for (NSNumber *delay in @[@1.0, @2.0, @3.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *bar = DNYTMinimizeBar;
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if (bar != nil) break;
                if ([scene isKindOfClass:UIWindowScene.class]) bar = DNYTFindPivotBar(((UIWindowScene *)scene).keyWindow);
            }
            if (bar == nil || DNYTShortsOnScreen(bar)) return;
            NSString *cleared = DNYTClearStuckBarAnimations(bar);
            if (cleared == nil) return;
            [bar setNeedsLayout];
            DNYTDebugLog(@"tabbar", @"cleared bar animations %.2fs after leaving a Short (%@)",
                           delay.doubleValue, cleared);
        });
    }
}

static void DNYTBarSpring(NSTimeInterval response, CGFloat damping, NSTimeInterval delay,
                            dispatch_block_t animations, void (^completion)(BOOL)) {
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState |
        UIViewAnimationOptionAllowUserInteraction;
    SEL spring = NSSelectorFromString(@"animateWithSpringDuration:bounce:initialSpringVelocity:delay:options:animations:completion:");
    if ([UIView respondsToSelector:spring]) {
        ((void (*)(id, SEL, NSTimeInterval, CGFloat, CGFloat, NSTimeInterval, UIViewAnimationOptions, id, id))objc_msgSend)(
            UIView.class, spring, response, 1.0 - damping, 0.0, delay, options, animations, completion);
    } else {
        [UIView animateWithDuration:response * 1.5 delay:delay usingSpringWithDamping:damping
              initialSpringVelocity:0.0 options:options animations:animations completion:completion];
    }
}

static void DNYTSetBarScale(UIView *bar, CGFloat scale, NSTimeInterval response, CGFloat damping) {
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    CATransform3D transform = CATransform3DIdentity;
    if (glass != nil && fabs(scale - 1.0) > 0.0001) {
        CGFloat dx = CGRectGetMidX(glass.frame) - CGRectGetMidX(bar.bounds);
        CGFloat dy = CGRectGetMidY(glass.frame) - CGRectGetMidY(bar.bounds);
        transform = CATransform3DTranslate(transform, dx, dy, 0.0);
        transform = CATransform3DScale(transform, scale, scale, 1.0);
        transform = CATransform3DTranslate(transform, -dx, -dy, 0.0);
    }
    CALayer *layer = bar.layer;
    if (CATransform3DEqualToTransform(layer.sublayerTransform, transform)) return;
    CALayer *shown = layer.presentationLayer ?: layer;
    CATransform3D from = shown.sublayerTransform;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.sublayerTransform = transform;
    [CATransaction commit];
    if (response <= 0.0) {
        [layer removeAnimationForKey:@"dnyt.scale"];
        return;
    }
    CASpringAnimation *animation = [CASpringAnimation animationWithKeyPath:@"sublayerTransform"];
    animation.mass = 1.0;
    animation.stiffness = pow(2.0 * M_PI / response, 2.0);
    animation.damping = 4.0 * M_PI * damping / response;
    animation.fromValue = [NSValue valueWithCATransform3D:from];
    animation.toValue = [NSValue valueWithCATransform3D:transform];
    animation.duration = animation.settlingDuration;
    [layer addAnimation:animation forKey:@"dnyt.scale"];
}

static const void *DNYTPivotBarMiniIconAssociation = &DNYTPivotBarMiniIconAssociation;
static const void *DNYTPivotBarMiniIconRectAssociation = &DNYTPivotBarMiniIconRectAssociation;
static NSTimeInterval DNYTMiniMaskResponse;
static CGFloat DNYTMiniMaskDamping;

static void DNYTSpringLayer(CALayer *layer, NSString *key, id from, id to, NSTimeInterval response, CGFloat damping) {
    CASpringAnimation *animation = [CASpringAnimation animationWithKeyPath:key];
    animation.mass = 1.0;
    animation.stiffness = pow(2.0 * M_PI / response, 2.0);
    animation.damping = 4.0 * M_PI * damping / response;
    animation.fromValue = from;
    animation.toValue = to;
    animation.duration = animation.settlingDuration;
    [layer addAnimation:animation forKey:[@"dnyt." stringByAppendingString:key]];
}

static void DNYTInstallMiniMask(UIView *bar) {
    UIView *container = DNYTPivotItemsContainer(bar);
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    if (container == nil || glass == nil) return;
    CALayer *mask = objc_getAssociatedObject(bar, DNYTPivotBarMiniMaskAssociation);
    if (mask == nil) {
        mask = [CALayer layer];
        mask.backgroundColor = UIColor.blackColor.CGColor;
        mask.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(bar, DNYTPivotBarMiniMaskAssociation, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (container.layer.mask == mask) return;
    CGRect frame = [bar convertRect:glass.frame toView:container];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [mask removeAllAnimations];
    mask.bounds = CGRectMake(0, 0, CGRectGetWidth(frame), CGRectGetHeight(frame));
    mask.position = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    mask.cornerRadius = CGRectGetHeight(frame) * 0.5;
    container.layer.mask = mask;
    [CATransaction commit];
}

static void DNYTUpdateMiniMask(UIView *bar, CGRect glassFrame) {
    CALayer *mask = objc_getAssociatedObject(bar, DNYTPivotBarMiniMaskAssociation);
    UIView *container = DNYTPivotItemsContainer(bar);
    if (mask == nil || container == nil || container.layer.mask != mask) return;
    CGRect frame = [bar convertRect:glassFrame toView:container];
    CGRect bounds = CGRectMake(0, 0, CGRectGetWidth(frame), CGRectGetHeight(frame));
    CGPoint position = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    CGFloat radius = CGRectGetHeight(frame) * 0.5;
    if (CGRectEqualToRect(mask.bounds, bounds) && CGPointEqualToPoint(mask.position, position)) return;
    CALayer *shown = mask.presentationLayer ?: mask;
    CGRect fromBounds = shown.bounds;
    CGPoint fromPosition = shown.position;
    CGFloat fromRadius = shown.cornerRadius;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.bounds = bounds;
    mask.position = position;
    mask.cornerRadius = radius;
    [CATransaction commit];
    if (DNYTMiniMaskResponse <= 0.0) return;
    DNYTSpringLayer(mask, @"bounds", [NSValue valueWithCGRect:fromBounds], [NSValue valueWithCGRect:bounds],
                      DNYTMiniMaskResponse, DNYTMiniMaskDamping);
    DNYTSpringLayer(mask, @"position", [NSValue valueWithCGPoint:fromPosition], [NSValue valueWithCGPoint:position],
                      DNYTMiniMaskResponse, DNYTMiniMaskDamping);
    DNYTSpringLayer(mask, @"cornerRadius", @(fromRadius), @(radius), DNYTMiniMaskResponse, DNYTMiniMaskDamping);
}

static void DNYTRemoveMiniMask(UIView *bar) {
    CALayer *mask = objc_getAssociatedObject(bar, DNYTPivotBarMiniMaskAssociation);
    UIView *container = DNYTPivotItemsContainer(bar);
    if (mask != nil && container.layer.mask == mask) container.layer.mask = nil;
}

static UIImage *DNYTRenderItemIcon(UIView *item, CGRect *iconRect) {
    CGSize size = item.bounds.size;
    CGFloat scale = item.window.screen.scale ?: 3.0;
    size_t width = (size_t)ceil(size.width * scale);
    size_t height = (size_t)ceil(size.height * scale);
    if (width == 0 || height == 0) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (context == NULL) return nil;
    CGContextTranslateCTM(context, 0.0, (CGFloat)height);
    CGContextScaleCTM(context, scale, -scale);
    NSMutableArray<UILabel *> *labels = [NSMutableArray array];
    DNYTCollectLabels(item, labels);
    NSMutableArray<NSNumber *> *opacity = [NSMutableArray array];
    for (UILabel *label in labels) {
        [opacity addObject:@(label.layer.opacity)];
        label.layer.opacity = 0.0;
    }
    CGFloat alpha = item.alpha;
    item.layer.opacity = 1.0;
    [item.layer renderInContext:context];
    item.layer.opacity = (float)alpha;
    for (NSUInteger index = 0; index < labels.count; index++) {
        labels[index].layer.opacity = opacity[index].floatValue;
    }
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(context);
    size_t minX = width, minY = height, maxX = 0, maxY = 0;
    for (size_t y = 0; y < height; y++) {
        for (size_t x = 0; x < width; x++) {
            if (pixels[(y * width + x) * 4 + 3] < 24) continue;
            minX = MIN(minX, x); maxX = MAX(maxX, x);
            minY = MIN(minY, y); maxY = MAX(maxY, y);
        }
    }
    CGImageRef full = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (full == NULL || maxX < minX || maxY < minY) {
        if (full != NULL) CGImageRelease(full);
        return nil;
    }
    CGRect pixelsRect = CGRectMake(minX, minY, maxX - minX + 1, maxY - minY + 1);
    CGImageRef cropped = CGImageCreateWithImageInRect(full, pixelsRect);
    CGImageRelease(full);
    if (cropped == NULL) return nil;
    UIImage *image = [UIImage imageWithCGImage:cropped scale:scale orientation:UIImageOrientationUp];
    CGImageRelease(cropped);
    if (iconRect != NULL) {
        *iconRect = CGRectMake(pixelsRect.origin.x / scale, pixelsRect.origin.y / scale,
                               pixelsRect.size.width / scale, pixelsRect.size.height / scale);
    }
    return image;
}

static UIImageView *DNYTMiniIcon(UIView *bar) {
    UIImageView *icon = objc_getAssociatedObject(bar, DNYTPivotBarMiniIconAssociation);
    if (icon == nil) {
        icon = [UIImageView new];
        icon.userInteractionEnabled = NO;
        icon.hidden = YES;
        objc_setAssociatedObject(bar, DNYTPivotBarMiniIconAssociation, icon, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return icon;
}

static CGPoint DNYTMiniIconHome(UIView *bar, UIView *glass, UIView *selected) {
    NSValue *stored = objc_getAssociatedObject(bar, DNYTPivotBarMiniIconRectAssociation);
    CGRect rect = stored != nil ? stored.CGRectValue : selected.bounds;
    CGRect inBar = [selected convertRect:rect toView:bar];
    return CGPointMake(CGRectGetMidX(inBar) - CGRectGetMinX(glass.frame),
                       CGRectGetMidY(inBar) - CGRectGetMinY(glass.frame));
}

static void DNYTApplyMiniAlpha(UIView *bar, BOOL minimized) {
    BOOL applied = [objc_getAssociatedObject(bar, DNYTPivotBarMiniAppliedAssociation) boolValue];
    if (applied == minimized) return;
    objc_setAssociatedObject(bar, DNYTPivotBarMiniAppliedAssociation, minimized ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *selected = DNYTSelectedPivotItem(bar);
    UIView *pill = objc_getAssociatedObject(bar, DNYTPivotBarPillAssociation);
    pill.alpha = minimized ? 0.0 : 1.0;
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        if (item != selected) item.alpha = minimized ? 0.0 : 1.0;
    }
}

static void DNYTRestoreMiniIcon(UIView *bar) {
    UIImageView *icon = objc_getAssociatedObject(bar, DNYTPivotBarMiniIconAssociation);
    if (icon != nil) icon.hidden = YES;
    for (UIView *item in DNYTSortedPivotItems(bar)) item.alpha = 1.0;
}

static void DNYTSetBarMinimized(UIView *bar, BOOL minimized) {
    if (bar == nil || DNYTBarMinimized(bar) == minimized) return;
    UIView *selected = DNYTSelectedPivotItem(bar);
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    if (minimized && (selected == nil || glass == nil || DNYTShortsOnScreen(bar))) return;
    if (minimized) {
        CGRect rect = CGRectZero;
        UIImage *image = DNYTRenderItemIcon(selected, &rect);
        if (image == nil) return;
        objc_setAssociatedObject(bar, DNYTPivotBarMiniIconRectAssociation, [NSValue valueWithCGRect:rect],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIImageView *icon = DNYTMiniIcon(bar);
        UIView *host = ((UIVisualEffectView *)glass).contentView;
        if (icon.superview != host) [host addSubview:icon];
        [host bringSubviewToFront:icon];
        [UIView performWithoutAnimation:^{
            icon.image = image;
            icon.bounds = CGRectMake(0, 0, CGRectGetWidth(rect), CGRectGetHeight(rect));
            icon.center = DNYTMiniIconHome(bar, glass, selected);
            icon.alpha = 1.0;
            icon.hidden = NO;
            selected.alpha = 0.0;
        }];
    }
    objc_setAssociatedObject(bar, DNYTPivotBarMinimizedAssociation, minimized ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTMinimizeProgress = minimized ? 1.0 : 0.0;
    DNYTSetBarScale(bar, 1.0, 0.3, 0.8);
    DNYTInstallMiniMask(bar);
    __weak UIView *weakBar = bar;
    NSTimeInterval response = minimized ? 0.36 : 0.3;
    DNYTMiniMaskResponse = response;
    DNYTMiniMaskDamping = 0.72;
    DNYTBarSpring(response, 0.72, 0.0, ^{
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    }, ^(__unused BOOL finished) {
        UIView *strongBar = weakBar;
        if (strongBar != nil && !DNYTBarMinimized(strongBar)) DNYTRestoreMiniIcon(strongBar);
    });
    DNYTMiniMaskResponse = 0.0;
    UIImageView *miniIcon = objc_getAssociatedObject(bar, DNYTPivotBarMiniIconAssociation);
    DNYTBarSpring(minimized ? 0.42 : 0.36, minimized ? 0.76 : 0.72, 0.05, ^{
        DNYTApplyMiniAlpha(bar, minimized);
        if (!minimized) {
            selected.alpha = 1.0;
            miniIcon.alpha = 0.0;
        }
    }, ^(__unused BOOL finished) {
        UIView *strongBar = weakBar;
        if (strongBar != nil && !DNYTBarMinimized(strongBar)) DNYTRemoveMiniMask(strongBar);
    });
}

static void DNYTSetBarExpanded(UIView *bar, BOOL expanded) {
    if (bar == nil || [objc_getAssociatedObject(bar, DNYTPivotBarExpandedAssociation) boolValue] == expanded) return;
    objc_setAssociatedObject(bar, DNYTPivotBarExpandedAssociation, expanded ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *lens = objc_getAssociatedObject(bar, DNYTPivotBarPillAssociation);
    if (lens != nil) DNYTTrackLens(lens, 0.7);
    DNYTLensSpring(0.4, expanded ? 0.5 : 0.25, 0.0, ^{
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    });
}

static void DNYTSetSystemLensLifted(UIView *lens, BOOL lifted, BOOL animated,
                                      dispatch_block_t animations, dispatch_block_t done) {
    DNYTTrackLens(lens, 0.8);
    SEL selector = NSSelectorFromString(@"setLifted:animated:alongsideAnimations:completion:");
    if (![lens respondsToSelector:selector]) {
        [UIView animateWithDuration:0.3 animations:animations completion:^(__unused BOOL finished) {
            if (done != nil) done();
        }];
        return;
    }
    void (^completion)(BOOL) = ^(__unused BOOL finished) {
        if (done != nil) done();
    };
    ((void (*)(id, SEL, BOOL, BOOL, id, id))objc_msgSend)(lens, selector, lifted, animated,
        animations, completion);
}

static NSArray<UIView *> *DNYTSortedPivotItems(UIView *bar);

// The tab under a lens frame given in the lens's superview (the one it's leaving on a switch).
static UIView *DNYTPivotItemNearPillFrame(UIView *bar, UIView *pill, CGRect frame) {
    UIView *host = pill.superview ?: bar;
    CGFloat x = CGRectGetMidX([host convertRect:frame toView:bar]);
    UIView *best = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        CGFloat distance = fabs(CGRectGetMidX([item.superview convertRect:item.frame toView:bar]) - x);
        if (distance < bestDistance) {
            bestDistance = distance;
            best = item;
        }
    }
    return best;
}

// Lowers the lens to size and center, then runs done. animated: UIKit's own lowering (the lens
// melting back into the resting pill). Otherwise a quick shrink, then lowered without animation.
static void DNYTLowerLens(UIView *lens, CGSize size, CGPoint center, id token, BOOL animated,
                            dispatch_block_t extra, dispatch_block_t done) {
    dispatch_block_t place = ^{
        lens.bounds = CGRectMake(0, 0, size.width, size.height);
        lens.center = center;
        if (extra != nil) extra();
    };
    if (animated) {
        DNYTSetSystemLensLifted(lens, NO, YES, place, done);
        return;
    }
    DNYTLensSpring(0.25, 0.0, 0.0, place);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (objc_getAssociatedObject(lens, DNYTPivotBarFadedAssociation) != token) return;
        DNYTSetSystemLensLifted(lens, NO, NO, place, done);
    });
}

static void DNYTUpdateGlassPill(UIView *bar, UIVisualEffectView *glass) {
    UIView *pill = objc_getAssociatedObject(bar, DNYTPivotBarPillAssociation);
    if (pill == nil) {
        pill = DNYTMakeSystemLens(bar);
        if (pill == nil) {
            pill = [UIView new];
            pill.userInteractionEnabled = NO;
            pill.layer.cornerCurve = kCACornerCurveContinuous;
            pill.backgroundColor = DNYTPillColor();
        }
        objc_setAssociatedObject(bar, DNYTPivotBarPillAssociation, pill,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL dragging = objc_getAssociatedObject(pill, DNYTPivotBarFadedAssociation) != nil;
    if (dragging) return;
    if (DNYTIsSystemLens(pill)) {
        UIView *host = glass.contentView;
        if (pill.superview != host) {
            [pill removeFromSuperview];
            host.clipsToBounds = NO;
            [host addSubview:pill];
            DNYTLensSetObject(pill, @"setLiftedContainerView:", host);
            for (UIView *subview in bar.subviews.copy) {
                if ([NSStringFromClass(subview.class) containsString:@"DestOutView"]) [subview removeFromSuperview];
            }
        }
    } else if (pill.superview != bar) {
        [pill removeFromSuperview];
        [bar insertSubview:pill aboveSubview:glass];
    } else {
        [bar insertSubview:pill aboveSubview:glass];
    }
    UIView *selected = DNYTSelectedPivotItem(bar);
    if (selected == nil) {
        pill.hidden = YES;
        return;
    }
    CGRect target = DNYTPillFrameForItem(bar, glass, selected);
    BOOL systemLens = DNYTIsSystemLens(pill);
    if (systemLens) target = [bar convertRect:target toView:pill.superview];
    CGRect current = pill.frame;
    if (systemLens) {
        current = CGRectMake(pill.center.x - CGRectGetWidth(pill.bounds) * 0.5,
                             pill.center.y - CGRectGetHeight(pill.bounds) * 0.5,
                             CGRectGetWidth(pill.bounds), CGRectGetHeight(pill.bounds));
    }
    BOOL moved = fabs(CGRectGetMidX(current) - CGRectGetMidX(target)) > 1.0 ||
        fabs(CGRectGetMidY(current) - CGRectGetMidY(target)) > 1.0 ||
        fabs(CGRectGetWidth(current) - CGRectGetWidth(target)) > 1.0 ||
        fabs(CGRectGetHeight(current) - CGRectGetHeight(target)) > 1.0;
    BOOL animate = !pill.hidden && !CGRectIsEmpty(current) && moved;
    pill.hidden = NO;
    if (!systemLens) pill.layer.cornerRadius = CGRectGetHeight(target) * 0.5;
    if (systemLens && !moved) return;
    if (systemLens && (!animate || fabs(CGRectGetMidX(current) - CGRectGetMidX(target)) < 12.0)) {
        [UIView performWithoutAnimation:^{
            pill.bounds = CGRectMake(0, 0, CGRectGetWidth(target), CGRectGetHeight(target));
            pill.center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        }];
    } else if (animate && systemLens) {
        id token = [NSObject new];
        objc_setAssociatedObject(pill, DNYTPivotBarFadedAssociation, token,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGPoint center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        CGRect lifted = CGRectMake(0, 0, CGRectGetWidth(target) + 16.0, CGRectGetHeight(target) + 16.0);
        __weak UIView *weakPill = pill;
        __weak UIView *weakBar = bar;
        __weak UIVisualEffectView *weakGlass = glass;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *settled = weakPill;
            if (settled != nil && objc_getAssociatedObject(settled, DNYTPivotBarFadedAssociation) == token) {
                objc_setAssociatedObject(settled, DNYTPivotBarFadedAssociation, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                UIView *strongBar = weakBar;
                UIVisualEffectView *strongGlass = weakGlass;
                if (strongBar != nil && strongGlass != nil) DNYTUpdateGlassPill(strongBar, strongGlass);
            }
        });
        CGPoint start = pill.center;
        UIView *previousItem = DNYTPivotItemNearPillFrame(bar, pill, current);
        BOOL shortsSwitch = [DNYTPivotItemIdentifier(selected) isEqualToString:@"FEshorts"] ||
            [DNYTPivotItemIdentifier(previousItem) isEqualToString:@"FEshorts"];
        DNYTSetSystemLensLifted(pill, YES, YES, ^{
            pill.bounds = lifted;
            pill.center = start;
        }, nil);
        DNYTLensSpring(0.4, 0.15, 0.0, ^{ pill.center = center; });
        DNYTLowerWhenArrived(pill, center, token, ^{
            UIView *strongPill = weakPill;
            if (strongPill == nil ||
                objc_getAssociatedObject(strongPill, DNYTPivotBarFadedAssociation) != token) return;
            // Switching into or out of Shorts turns the bar dark or light and recolors the tabs;
            // the raised lens shows its own image of them until it lowers, so lower quickly there.
            UIView *strongBar0 = weakBar;
            BOOL themeFlip = shortsSwitch || (strongBar0 != nil && DNYTShortsOnScreen(strongBar0));
            DNYTLowerLens(strongPill, target.size, center, token, !themeFlip, nil, ^{
                UIView *lens = weakPill;
                if (lens != nil && objc_getAssociatedObject(lens, DNYTPivotBarFadedAssociation) == token) {
                    objc_setAssociatedObject(lens, DNYTPivotBarFadedAssociation, nil,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    UIView *strongBar = weakBar;
                    UIVisualEffectView *strongGlass = weakGlass;
                    if (strongBar != nil && strongGlass != nil) DNYTUpdateGlassPill(strongBar, strongGlass);
                }
            });
        });
    } else if (animate) {
        [UIView animateWithDuration:0.35 delay:0.0 usingSpringWithDamping:0.8
              initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState
                         animations:^{ pill.frame = target; } completion:nil];
    } else {
        pill.frame = target;
    }
}

@interface DNYTGlassSlideHandler : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) BOOL lifted;
@property (nonatomic, assign) CGPoint startPoint;
@property (nonatomic, assign) CGFloat restingWidth;
@property (nonatomic, assign) CFTimeInterval pressStart;
@property (nonatomic, assign) CFTimeInterval lastMove;
@property (nonatomic, assign) CGFloat lastX;
@property (nonatomic, assign) CGFloat velocityX;
@property (nonatomic, assign) CGFloat anchorX;
@property (nonatomic, weak) UIView *touchedItem;
@property (nonatomic, weak) UIControl *heldButton;
// While dragging: the tab that was selected when the drag began, and the one drawn selected now.
@property (nonatomic, weak) UIView *dragHomeItem;
@property (nonatomic, weak) UIView *dragShownItem;
@property (nonatomic, assign) NSUInteger pressID;
+ (instancetype)sharedHandler;
- (void)handlePress:(UILongPressGestureRecognizer *)gesture;
- (void)attachMagnifierToLens:(UIView *)lens bar:(UIView *)bar;
@end

static NSString *DNYTPivotItemIdentifier(UIView *item) {
    id renderer = DNYTPivotItemAnyRenderer(item);
    id identifier = nil;
    @try {
        identifier = [renderer valueForKey:@"pivotIdentifier"];
    } @catch (__unused NSException *exception) {
    }
    return [identifier isKindOfClass:NSString.class] && [identifier length] != 0 ? identifier : nil;
}

static UIImageView *DNYTFindPhotoView(UIView *view) {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:UIImageView.class] && !subview.hidden) {
            UIImage *image = ((UIImageView *)subview).image;
            if (image != nil && image.renderingMode != UIImageRenderingModeAlwaysTemplate &&
                CGRectGetWidth(subview.bounds) >= 12.0) {
                return (UIImageView *)subview;
            }
        }
        UIImageView *found = DNYTFindPhotoView(subview);
        if (found != nil) return found;
    }
    return nil;
}

static UIImageView *DNYTAvatarView(UIView *bar) {
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        id renderer = nil;
        @try {
            renderer = [item valueForKey:@"renderer"];
        } @catch (__unused NSException *exception) {
        }
        id identifier = nil;
        @try {
            identifier = [renderer valueForKey:@"pivotIdentifier"];
        } @catch (__unused NSException *exception) {
        }
        if ([identifier isEqual:@"FElibrary"]) return DNYTFindPhotoView(item);
    }
    return nil;
}

static const void *DNYTStencilSlicesAssociation = &DNYTStencilSlicesAssociation;

static UIView *DNYTItemContaining(UIView *view, UIView *bar) {
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        if ([view isDescendantOfView:item]) return item;
    }
    return nil;
}

static void DNYTSyncStencilSlices(UIView *copy) {
    NSMapTable<UIView *, UIView *> *slices = objc_getAssociatedObject(copy, DNYTStencilSlicesAssociation);
    if (slices.count == 0) return;
    [UIView performWithoutAnimation:^{
        for (UIView *item in slices) {
            UIView *slice = [slices objectForKey:item];
            if (item.superview == nil) continue;
            CALayer *shown = item.layer.presentationLayer ?: item.layer;
            CGRect frame = [item.superview convertRect:shown.frame toView:copy];
            slice.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
        }
    }];
}

static void DNYTSyncLensMask(UIView *lens) {
    UIView *copy = objc_getAssociatedObject(lens, DNYTPivotBarMagnifyAssociation);
    if (copy == nil || lens.superview == nil) return;
    DNYTSyncStencilSlices(copy);
    UIView *mask = copy.maskView;
    if (mask == nil) {
        mask = [UIView new];
        mask.backgroundColor = UIColor.blackColor;
        mask.layer.cornerCurve = kCACornerCurveContinuous;
        copy.maskView = mask;
    }
    CALayer *shown = lens.layer.presentationLayer ?: lens.layer;
    CGRect lensFrame = shown.frame;
    CGRect frame = [lens.superview convertRect:lensFrame toView:copy];
    mask.frame = frame;
    mask.layer.cornerRadius = CGRectGetHeight(frame) * 0.5;
    UIView *items = objc_getAssociatedObject(lens, DNYTPivotBarHoleAssociation);
    if (items == nil) return;
    CAShapeLayer *hole = [items.layer.mask isKindOfClass:CAShapeLayer.class] ? (CAShapeLayer *)items.layer.mask : nil;
    if (hole == nil) {
        hole = [CAShapeLayer layer];
        hole.fillRule = kCAFillRuleEvenOdd;
        items.layer.mask = hole;
    }
    CGRect lensRect = CGRectInset([lens.superview convertRect:lensFrame toView:items], 4.0, 4.0);
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:CGRectInset(items.bounds, -200.0, -200.0)];
    [path appendPath:[UIBezierPath bezierPathWithRoundedRect:lensRect cornerRadius:CGRectGetHeight(lensRect) * 0.5]];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    hole.frame = items.bounds;
    hole.path = path.CGPath;
    [CATransaction commit];
}

@interface DNYTLensTracker : NSObject
@property(nonatomic, weak) UIView *lens;
@property(nonatomic, strong) CADisplayLink *link;
@property(nonatomic, assign) CFTimeInterval until;
@property(nonatomic, copy) dispatch_block_t pendingLower;
@property(nonatomic, assign) CGPoint lowerTarget;
@property(nonatomic, weak) id lowerToken;
@end

@implementation DNYTLensTracker

- (void)tick {
    UIView *lens = self.lens;
    if (lens == nil || CACurrentMediaTime() > self.until) {
        [self.link invalidate];
        self.link = nil;
        if (lens != nil) DNYTSyncLensMask(lens);
        return;
    }
    DNYTSyncLensMask(lens);
    [self checkArrival];
}

- (void)checkArrival {
    UIView *lens = self.lens;
    if (lens == nil || self.pendingLower == nil) return;
    CGPoint shown = (lens.layer.presentationLayer ?: lens.layer).position;
    if (fabs(shown.x - self.lowerTarget.x) >= 8.0) return;
    dispatch_block_t lower = self.pendingLower;
    self.pendingLower = nil;
    if (objc_getAssociatedObject(lens, DNYTPivotBarFadedAssociation) == self.lowerToken) lower();
}

@end

static const void *DNYTLensTrackerAssociation = &DNYTLensTrackerAssociation;

static void DNYTTrackLens(UIView *lens, CFTimeInterval seconds) {
    if (lens == nil) return;
    DNYTLensTracker *tracker = objc_getAssociatedObject(lens, DNYTLensTrackerAssociation);
    if (tracker == nil) {
        tracker = [DNYTLensTracker new];
        tracker.lens = lens;
        objc_setAssociatedObject(lens, DNYTLensTrackerAssociation, tracker, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    tracker.until = MAX(tracker.until, CACurrentMediaTime() + seconds);
    if (tracker.link == nil) {
        tracker.link = [CADisplayLink displayLinkWithTarget:tracker selector:@selector(tick)];
        [tracker.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    }
}

static void DNYTLowerWhenArrived(UIView *lens, CGPoint target, id token, dispatch_block_t lower) {
    if (lens == nil) return;
    DNYTTrackLens(lens, 1.0);
    DNYTLensTracker *tracker = objc_getAssociatedObject(lens, DNYTLensTrackerAssociation);
    tracker.pendingLower = lower;
    tracker.lowerTarget = target;
    tracker.lowerToken = token;
    __weak DNYTLensTracker *weakTracker = tracker;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DNYTLensTracker *strongTracker = weakTracker;
        if (strongTracker.pendingLower == nil || strongTracker.pendingLower != lower) return;
        strongTracker.pendingLower = nil;
        UIView *strongLens = strongTracker.lens;
        if (strongLens != nil && objc_getAssociatedObject(strongLens, DNYTPivotBarFadedAssociation) == token) lower();
    });
}

static void DNYTClearLensHole(UIView *lens) {
    UIView *items = objc_getAssociatedObject(lens, DNYTPivotBarHoleAssociation);
    items.layer.mask = nil;
    objc_setAssociatedObject(lens, DNYTPivotBarHoleAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIView *DNYTScrubTarget(UIView *bar, CGPoint point, UIEvent *event);
static UIView *DNYTInlinePlayerBar(UIView *bar);

// Draws a tab as selected or not without selecting it: YouTube's own setter only, so our
// selection tracking, Duo and layout hooks don't see it. Like UIKit's bar, a drag shows the tab
// under the lens as selected (filled icon, avatar ring) and every other tab, the real one included,
// as not selected.
static void DNYTShowPivotItemSelected(UIView *item, BOOL selected) {
    if (item == nil || OriginalPivotItemSetSelected == NULL) return;
    ((void (*)(id, SEL, BOOL))OriginalPivotItemSetSelected)(item, NSSelectorFromString(@"setSelected:"), selected);
    objc_setAssociatedObject(item, DNYTTabDragOutAssociation, selected ? nil : @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTApplyPivotItemPresentation(item);
}

@implementation DNYTGlassSlideHandler

+ (instancetype)sharedHandler {
    static DNYTGlassSlideHandler *handler;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ handler = [DNYTGlassSlideHandler new]; });
    return handler;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    UIView *bar = gesture.view;
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    if (glass == nil) return NO;
    if (DNYTBarMinimized(bar)) {
        DNYTSetBarMinimized(bar, NO);
        return NO;
    }
    CGPoint point = [gesture locationInView:bar];
    if (!CGRectContainsPoint(glass.frame, point)) return NO;
    UIView *scrub = DNYTScrubTarget(bar, point, nil);
    if (scrub != nil && scrub != DNYTInlinePlayerBar(bar)) return NO;
    UIView *touched = [self pivotItemNearX:point.x inView:bar bar:bar];
    if (touched != nil && DNYTPivotItemIdentifier(touched) == nil) return NO;
    gesture.cancelsTouchesInView = touched == nil || touched != DNYTCurrentPivotItem(bar);
    return YES;
}



- (UIVisualEffectView *)lensForBar:(UIView *)bar {
    UIVisualEffectView *lens = objc_getAssociatedObject(bar, DNYTPivotBarLensAssociation);
    if (lens == nil) {
        lens = [[UIVisualEffectView alloc] initWithEffect:DNYTMakeGlassEffect(YES)];
        lens.userInteractionEnabled = NO;
        lens.layer.cornerCurve = kCACornerCurveContinuous;
        lens.clipsToBounds = YES;
        objc_setAssociatedObject(bar, DNYTPivotBarLensAssociation, lens,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (lens.superview != bar) [bar addSubview:lens];
    [bar bringSubviewToFront:lens];
    return lens;
}

- (UIView *)pivotItemNearX:(CGFloat)x inView:(UIView *)view bar:(UIView *)bar {
    NSArray<UIView *> *sorted = DNYTSortedPivotItems(bar);
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    if (sorted.count == 0 || glass == nil) return nil;
    CGFloat barX = [view convertPoint:CGPointMake(x, 0.0) toView:bar].x;
    CGFloat start = 0.0, slot = 0.0, overlap = 0.0;
    DNYTTabGeometry(glass.frame, sorted.count, &start, &slot, &overlap);
    NSInteger index = slot > 0.0 ? (NSInteger)floor((barX - start - overlap * 0.5) / slot) : 0;
    index = MAX(0, MIN((NSInteger)sorted.count - 1, index));
    return sorted[(NSUInteger)index];
}

- (UIControl *)buttonForItem:(UIView *)item {
    SEL buttonSelector = NSSelectorFromString(@"navigationButton");
    if (![item respondsToSelector:buttonSelector]) return nil;
    UIControl *button = ((id (*)(id, SEL))objc_msgSend)(item, buttonSelector);
    return [button isKindOfClass:UIControl.class] ? button : nil;
}

- (UIView *)stencilForItems:(UIView *)items {
    CGSize size = items.bounds.size;
    CGFloat scale = items.window.screen.scale ?: 3.0;
    size_t width = (size_t)ceil(size.width * scale);
    size_t height = (size_t)ceil(size.height * scale);
    if (width == 0 || height == 0) return nil;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (context == NULL) return nil;
    CGContextTranslateCTM(context, 0.0, (CGFloat)height);
    CGContextScaleCTM(context, scale, -scale);
    NSMutableArray<UIView *> *flipped = [NSMutableArray array];
    SEL setSelected = NSSelectorFromString(@"setSelected:");
    DNYTStencilRendering = YES;
    UIView *bar = items.superview;
    UIImageView *avatar = DNYTAvatarView(bar);
    BOOL avatarHidden = avatar.hidden;
    avatar.hidden = YES;
    NSMutableArray<UIView *> *draggedOut = [NSMutableArray array];
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        if ([objc_getAssociatedObject(item, DNYTTabDragOutAssociation) boolValue]) {
            objc_setAssociatedObject(item, DNYTTabDragOutAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [draggedOut addObject:item];
        }
    }
    // Tabs a drag drew unselected are still selected underneath: fill them through YouTube's own
    // setter, which leaves our record of the real selection alone.
    NSMutableArray<UIView *> *redrawn = [NSMutableArray array];
    for (UIView *item in draggedOut) {
        if (OriginalPivotItemSetSelected == NULL || ![item respondsToSelector:setSelected]) continue;
        ((void (*)(id, SEL, BOOL))OriginalPivotItemSetSelected)(item, setSelected, YES);
        DNYTApplyPivotItemPresentation(item);
        [item layoutIfNeeded];
        [redrawn addObject:item];
    }
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        if ([redrawn containsObject:item]) continue;
        if (DNYTPivotItemSelected(item) || ![item respondsToSelector:setSelected]) continue;
        ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setSelected, YES);
        [item layoutIfNeeded];
        [flipped addObject:item];
    }
    CALayer *hole = items.layer.mask;
    items.layer.mask = nil;
    [items.layer renderInContext:context];
    items.layer.mask = hole;
    for (UIView *item in flipped) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(item, setSelected, NO);
        [item layoutIfNeeded];
    }
    for (UIView *item in draggedOut) {
        objc_setAssociatedObject(item, DNYTTabDragOutAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *item in redrawn) {
        ((void (*)(id, SEL, BOOL))OriginalPivotItemSetSelected)(item, setSelected, NO);
        DNYTApplyPivotItemPresentation(item);
        [item layoutIfNeeded];
    }
    avatar.hidden = avatarHidden;
    DNYTStencilRendering = NO;
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(context);
    double total = 0.0;
    double weight = 0.0;
    for (size_t index = 0; index < width * height; index++) {
        uint8_t *pixel = pixels + index * 4;
        if (pixel[3] < 128) continue;
        uint8_t peak = MAX(pixel[0], MAX(pixel[1], pixel[2]));
        total += (double)peak / (double)pixel[3];
        weight += 1.0;
    }
    BOOL brightIcons = weight == 0.0 || total / weight > 0.5;
    BOOL keepColor = DNYTTintMode != 0;
    for (size_t index = 0; !keepColor && index < width * height; index++) {
        uint8_t *pixel = pixels + index * 4;
        uint8_t alpha = pixel[3];
        uint8_t level = 0;
        if (alpha > 0) {
            CGFloat color = (CGFloat)MAX(pixel[0], MAX(pixel[1], pixel[2])) / (CGFloat)alpha;
            CGFloat contrast = brightIcons ? color : 1.0 - color;
            CGFloat ratio = MAX(0.0, MIN(1.0, (contrast - 0.5) / 0.35));
            level = (uint8_t)(ratio * (CGFloat)alpha);
        }
        pixel[0] = level;
        pixel[1] = level;
        pixel[2] = level;
        pixel[3] = level;
    }
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (image == NULL) return nil;
    UIView *view = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, size.width, size.height)];
    UIColor *tint = brightIcons ? UIColor.whiteColor : UIColor.blackColor;
    NSMapTable<UIView *, UIView *> *slices = [NSMapTable weakToStrongObjectsMapTable];
    CGRect whole = CGRectMake(0.0, 0.0, size.width, size.height);
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        CGRect frame = CGRectIntersection([item convertRect:item.bounds toView:items], whole);
        if (CGRectIsNull(frame) || CGRectIsEmpty(frame)) continue;
        CGRect pixels = CGRectMake(floor(frame.origin.x * scale), floor(frame.origin.y * scale),
                                   ceil(frame.size.width * scale), ceil(frame.size.height * scale));
        CGImageRef piece = CGImageCreateWithImageInRect(image, pixels);
        if (piece == NULL) continue;
        UIImageView *slice = [[UIImageView alloc] initWithImage:
            [[UIImage imageWithCGImage:piece scale:scale orientation:UIImageOrientationUp]
                imageWithRenderingMode:keepColor ? UIImageRenderingModeAlwaysOriginal
                                                 : UIImageRenderingModeAlwaysTemplate]];
        CGImageRelease(piece);
        slice.frame = CGRectMake(pixels.origin.x / scale, pixels.origin.y / scale,
                                 pixels.size.width / scale, pixels.size.height / scale);
        slice.tintColor = tint;
        [view addSubview:slice];
        [slices setObject:slice forKey:item];
    }
    CGImageRelease(image);
    if (avatar != nil && !avatarHidden && avatar.image != nil && avatar.window != nil) {
        CGRect face = [avatar convertRect:avatar.bounds toView:items];
        CGFloat radius = MIN(avatar.layer.cornerRadius, MIN(face.size.width, face.size.height) * 0.5);
        if (radius <= 0.0) radius = MIN(face.size.width, face.size.height) * 0.5;
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = scale;
        // The lens copy draws every tab selected, so the avatar gets YouTube's selected ring:
        // the photo a little smaller with a ring around it.
        UIColor *ringColor = brightIcons ? UIColor.whiteColor : UIColor.blackColor;
        UIImage *photo = [[[UIGraphicsImageRenderer alloc] initWithSize:face.size format:format]
            imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
            CGRect full = CGRectMake(0.0, 0.0, face.size.width, face.size.height);
            const CGFloat line = 1.5, gap = 1.5;
            [ringColor setStroke];
            UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectInset(full, line * 0.5, line * 0.5)];
            ring.lineWidth = line;
            [ring stroke];
            CGRect bounds = CGRectInset(full, line + gap, line + gap);
            [[UIBezierPath bezierPathWithRoundedRect:bounds cornerRadius:MAX(0.0, radius - line - gap)] addClip];
            CGSize source = avatar.image.size;
            CGFloat fill = source.width > 0.0 && source.height > 0.0
                ? MAX(bounds.size.width / source.width, bounds.size.height / source.height) : 1.0;
            CGSize drawn = CGSizeMake(source.width * fill, source.height * fill);
            [avatar.image drawInRect:CGRectMake(bounds.origin.x + (bounds.size.width - drawn.width) * 0.5,
                                                bounds.origin.y + (bounds.size.height - drawn.height) * 0.5,
                                                drawn.width, drawn.height)];
        }];
        UIImageView *photoSlice = [[UIImageView alloc] initWithImage:photo];
        photoSlice.frame = face;
        [view addSubview:photoSlice];
        UIView *owner = DNYTItemContaining(avatar, bar);
        if (owner != nil) {
            UIView *holder = [slices objectForKey:owner];
            if (holder != nil) {
                photoSlice.frame = [view convertRect:face toView:holder];
                [holder addSubview:photoSlice];
            }
        }
    }
    objc_setAssociatedObject(view, DNYTStencilSlicesAssociation, slices, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return view;
}

- (void)attachMagnifierToLens:(UIView *)lens bar:(UIView *)bar {
    UIView *old = objc_getAssociatedObject(lens, DNYTPivotBarMagnifyAssociation);
    [old removeFromSuperview];
    UIView *items = DNYTPivotItemsContainer(bar);
    UIView *copy = [self stencilForItems:items];
    if (copy == nil || lens.superview == nil) return;
    copy.userInteractionEnabled = NO;
    copy.frame = [items convertRect:items.bounds toView:lens.superview];
    [lens.superview insertSubview:copy atIndex:0];
    DNYTLensSetObject(lens, @"setLiftedContentView:", copy);
    objc_setAssociatedObject(lens, DNYTPivotBarMagnifyAssociation, copy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(lens, DNYTPivotBarHoleAssociation, items, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTSyncLensMask(lens);
}

- (void)liftLens:(UIView *)lens bar:(UIView *)bar size:(CGSize)size center:(CGPoint)center {
    DNYTSetBarExpanded(bar, YES);
    NSUInteger pressID = self.pressID;
    __weak UIView *weakLens = lens;
    __weak UIView *weakBar = bar;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *strongLens = weakLens;
        if (strongLens == nil || weakBar == nil || !self.lifted || self.pressID != pressID) return;
        [self attachMagnifierToLens:strongLens bar:weakBar];
    });
    UIView *old = objc_getAssociatedObject(lens, DNYTPivotBarMagnifyAssociation);
    [old removeFromSuperview];
    UIView *items = DNYTPivotItemsContainer(bar);
    UIView *copy = [self stencilForItems:items];
    if (copy != nil && lens.superview != nil) {
        copy.userInteractionEnabled = NO;
        copy.frame = [items convertRect:items.bounds toView:lens.superview];
        [lens.superview insertSubview:copy atIndex:0];
        DNYTLensSetObject(lens, @"setLiftedContentView:", copy);
        objc_setAssociatedObject(lens, DNYTPivotBarMagnifyAssociation, copy,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(lens, DNYTPivotBarHoleAssociation, items,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTSyncLensMask(lens);
    }
    self.lifted = YES;
    DNYTSetSystemLensLifted(lens, YES, YES, ^{
        lens.bounds = CGRectMake(0, 0, size.width, size.height);
        DNYTSyncLensMask(lens);
    }, nil);
    DNYTLensSpring(0.4, 0.15, 0.0, ^{ lens.center = center; });
}

- (void)handleSystemLens:(UIView *)lens gesture:(UILongPressGestureRecognizer *)gesture
                     bar:(UIView *)bar glass:(UIView *)glass {
    UIView *host = lens.superview ?: bar;
    CGPoint point = [gesture locationInView:bar];
    // Mid-drag the real tab is drawn unselected, so go by the one noted when the drag began.
    UIView *selectedNow = (gesture.state != UIGestureRecognizerStateBegan ? self.dragHomeItem : nil)
        ?: DNYTSelectedPivotItem(bar);
    CGRect restingFrame = selectedNow != nil
        ? [bar convertRect:DNYTPillFrameForItem(bar, (UIVisualEffectView *)glass, selectedNow) toView:host]
        : lens.frame;
    CGFloat lensWidth = self.lifted ? self.restingWidth : CGRectGetWidth(restingFrame);
    CGFloat width = lensWidth + 16.0;
    CGFloat height = CGRectGetHeight(restingFrame) + 16.0;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        UIView *grabbed = [self pivotItemNearX:point.x inView:bar bar:bar];
        CGRect slot = grabbed != nil ? DNYTPillFrameForItem(bar, (UIVisualEffectView *)glass, grabbed) : CGRectNull;
        self.anchorX = CGRectIsNull(slot) || CGRectGetWidth(slot) <= 0.0
            ? 0.5 : MAX(0.0, MIN(1.0, (point.x - CGRectGetMinX(slot)) / CGRectGetWidth(slot)));
    }
    CGFloat anchor = self.anchorX;
    CGFloat clamped = MAX(CGRectGetMinX(glass.frame) + lensWidth * anchor,
                          MIN(point.x, CGRectGetMaxX(glass.frame) - lensWidth * (1.0 - anchor)));
    CGFloat centerX = clamped - lensWidth * anchor + lensWidth * 0.5;
    CGPoint center = [bar convertPoint:CGPointMake(centerX, CGRectGetMidY(glass.frame)) toView:host];
    CFTimeInterval now = CACurrentMediaTime();
    if (gesture.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(lens, DNYTPivotBarFadedAssociation, [NSObject new],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        self.pressStart = now;
        self.lastMove = now;
        self.lastX = point.x;
        self.velocityX = 0.0;
        self.startPoint = point;
        self.dragging = NO;
        self.lifted = NO;
        self.restingWidth = CGRectGetWidth(restingFrame);
        self.dragHomeItem = selectedNow;
        self.dragShownItem = selectedNow;
        self.touchedItem = [self pivotItemNearX:point.x inView:bar bar:bar];
        self.heldButton = nil;
        self.pressID += 1;
        UIView *selected = DNYTSelectedPivotItem(bar);
        BOOL same = self.touchedItem == selected;
        for (UIView *subview in bar.subviews.copy) {
            if ([NSStringFromClass(subview.class) containsString:@"DestOutView"]) [subview removeFromSuperview];
        }
        (void)same;
        if (self.touchedItem != nil) {
            [self liftLens:lens bar:bar size:CGSizeMake(width, height) center:center];
        }
        return;
    }
    if (gesture.state == UIGestureRecognizerStateChanged) {
        CFTimeInterval step = now - self.lastMove;
        if (step > 0.001) {
            CGFloat instant = (point.x - self.lastX) / step;
            self.velocityX = instant * 0.6 + self.velocityX * 0.4;
            self.lastX = point.x;
            self.lastMove = now;
        }
        if (!self.dragging && fabs(point.x - self.startPoint.x) > 4.0) {
            self.dragging = YES;
            if (!gesture.cancelsTouchesInView) {
                self.heldButton = [self buttonForItem:self.touchedItem];
            }
            if (!self.lifted) {
                [self liftLens:lens bar:bar size:CGSizeMake(width, height) center:center];
                return;
            }
        }
        if (!self.lifted) return;
        DNYTLensSpring(0.2, 0.15, 0.0, ^{ lens.center = center; });
        DNYTTrackLens(lens, 0.4);
        if (self.dragging) {
            UIView *under = [self pivotItemNearX:centerX inView:bar bar:bar];
            if (under != nil && DNYTPivotItemIdentifier(under) == nil) under = nil;
            if (under != self.dragShownItem) {
                DNYTShowPivotItemSelected(self.dragShownItem, NO);
                DNYTShowPivotItemSelected(under, YES);
                self.dragShownItem = under;
            }
        }
        return;
    }
    if (gesture.state != UIGestureRecognizerStateEnded &&
        gesture.state != UIGestureRecognizerStateCancelled) {
        return;
    }
    BOOL dragging = self.dragging;
    self.pressID += 1;
    DNYTSetBarExpanded(bar, NO);
    UIView *homeItem = self.dragHomeItem;
    if (self.dragShownItem != homeItem) {
        // Put the drawn selection back; picking a new tab below then selects it the normal way.
        DNYTShowPivotItemSelected(self.dragShownItem, NO);
        objc_setAssociatedObject(self.dragShownItem, DNYTTabDragOutAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTShowPivotItemSelected(homeItem, YES);
    }
    self.dragShownItem = homeItem;
    UIView *draggedFrom = self.touchedItem;
    // Every tab the lens passed was drawn unselected; draw them as they really are again, the
    // one held mid-drag (YouTube selected it meanwhile) included. The tab the drag began on
    // waits a moment so it doesn't flash back before the lens lowers.
    for (UIView *item in DNYTSortedPivotItems(bar)) {
        if (item == draggedFrom) continue;
        if (![objc_getAssociatedObject(item, DNYTTabDragOutAssociation) boolValue]) continue;
        BOOL real = [objc_getAssociatedObject(item, DNYTTabSelectedAssociation) boolValue];
        DNYTShowPivotItemSelected(item, real);
        objc_setAssociatedObject(item, DNYTTabDragOutAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTApplyPivotItemPresentation(item);
    }
    if ([objc_getAssociatedObject(draggedFrom, DNYTTabDragOutAssociation) boolValue]) {
        // A drag begun before this runs takes over; its own end puts this tab right.
        NSUInteger endedPress = self.pressID;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.pressID != endedPress) return;
            if (![objc_getAssociatedObject(draggedFrom, DNYTTabDragOutAssociation) boolValue]) return;
            BOOL real = [objc_getAssociatedObject(draggedFrom, DNYTTabSelectedAssociation) boolValue];
            DNYTShowPivotItemSelected(draggedFrom, real);
            objc_setAssociatedObject(draggedFrom, DNYTTabDragOutAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            DNYTApplyPivotItemPresentation(draggedFrom);
        });
    }
    UIControl *heldButton = self.heldButton;
    self.heldButton = nil;
    if (!self.lifted) {
        BOOL bump = !dragging && gesture.state == UIGestureRecognizerStateEnded &&
            self.touchedItem != nil && self.touchedItem == DNYTCurrentPivotItem(bar);
        if (!bump) {
            objc_setAssociatedObject(lens, DNYTPivotBarFadedAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UIView *tapped = self.touchedItem;
            if (gesture.state == UIGestureRecognizerStateEnded && tapped != nil &&
                DNYTPivotItemIdentifier(tapped) != nil && tapped != DNYTCurrentPivotItem(bar)) {
                DNYTSelectPivotItem(tapped);
            }
            return;
        }
        id bumpToken = [NSObject new];
        objc_setAssociatedObject(lens, DNYTPivotBarFadedAssociation, bumpToken,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGRect resting = restingFrame;
        CGPoint middle = CGPointMake(CGRectGetMidX(resting), CGRectGetMidY(resting));
        __weak UIView *weakBump = lens;
        DNYTSetSystemLensLifted(lens, YES, YES, ^{
            lens.bounds = CGRectMake(0, 0, CGRectGetWidth(resting) + 14.0, CGRectGetHeight(resting) + 10.0);
            lens.center = middle;
        }, nil);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *bumped = weakBump;
            if (bumped == nil || objc_getAssociatedObject(bumped, DNYTPivotBarFadedAssociation) != bumpToken) return;
            DNYTSetSystemLensLifted(bumped, NO, YES, ^{
                bumped.bounds = CGRectMake(0, 0, CGRectGetWidth(resting), CGRectGetHeight(resting));
                bumped.center = middle;
            }, nil);
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *bumped = weakBump;
            if (bumped != nil && objc_getAssociatedObject(bumped, DNYTPivotBarFadedAssociation) == bumpToken) {
                objc_setAssociatedObject(bumped, DNYTPivotBarFadedAssociation, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        });
        return;
    }
    self.lifted = NO;
    id token = [NSObject new];
    objc_setAssociatedObject(lens, DNYTPivotBarFadedAssociation, token,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *nearest = dragging ? [self pivotItemNearX:point.x inView:bar bar:bar] : self.touchedItem;
    if (gesture.state == UIGestureRecognizerStateCancelled) nearest = homeItem ?: DNYTSelectedPivotItem(bar);
    if (nearest != nil && DNYTPivotItemIdentifier(nearest) == nil) nearest = DNYTSelectedPivotItem(bar);
    CGRect target = nearest != nil
        ? [bar convertRect:DNYTPillFrameForItem(bar, (UIVisualEffectView *)glass, nearest) toView:host]
        : lens.frame;
    __weak UIView *weakLens = lens;
    CGPoint slide = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
    DNYTLensSpring(0.4, 0.15, 0.0, ^{
        lens.center = slide;
        DNYTSyncLensMask(lens);
    });
    // The copy this drag drew; a drag begun before this lens lowers draws its own.
    __weak UIView *endedCopy = objc_getAssociatedObject(lens, DNYTPivotBarMagnifyAssociation);
    DNYTLowerWhenArrived(lens, slide, token, ^{
        UIView *lowering = weakLens;
        if (lowering == nil || objc_getAssociatedObject(lowering, DNYTPivotBarFadedAssociation) != token) return;
        // Keep the magnified tabs in the lens while it lowers, as UIKit does; dropping them first
        // left only the lens's dark background, which squished visibly as the lens shrank.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIView *settled = weakLens;
            if (settled != nil && objc_getAssociatedObject(settled, DNYTPivotBarFadedAssociation) == token) {
                objc_setAssociatedObject(settled, DNYTPivotBarFadedAssociation, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        });
        // Ending on or leaving Shorts flips the bar's colors (see the tap path): lower quickly.
        BOOL themeFlip = [DNYTPivotItemIdentifier(nearest) isEqualToString:@"FEshorts"] ||
            [DNYTPivotItemIdentifier(homeItem) isEqualToString:@"FEshorts"];
        DNYTLowerLens(lowering, target.size, slide, token, !themeFlip, ^{ DNYTSyncLensMask(lowering); }, ^{
                UIView *strongLens = weakLens;
                if (strongLens == nil) return;
                // A new drag that began while this lens lowered owns the copy and hole now:
                // hiding them here would leave that drag with whole tabs snapping selected.
                // A tap draws no copy, so this one still comes down then.
                id current = objc_getAssociatedObject(strongLens, DNYTPivotBarFadedAssociation);
                UIView *copy = objc_getAssociatedObject(strongLens, DNYTPivotBarMagnifyAssociation);
                if (copy != nil && copy != endedCopy) {
                    DNYTDebugLog(@"tabbar", @"lens lowered after a new drag began, kept its copy");
                    return;
                }
                copy.hidden = YES;
                DNYTClearLensHole(strongLens);
                if (current == token) {
                    objc_setAssociatedObject(strongLens, DNYTPivotBarFadedAssociation, nil,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
            });
    });
    if (gesture.state == UIGestureRecognizerStateEnded && nearest != nil &&
        nearest != DNYTCurrentPivotItem(bar)) {
        if (heldButton != nil) {
            __weak UIView *weakNearest = nearest;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIView *pick = weakNearest;
                if (pick != nil && pick != DNYTCurrentPivotItem(bar)) DNYTSelectPivotItem(pick);
            });
        } else {
            DNYTSelectPivotItem(nearest);
        }
    }
}

- (CGFloat)lensCenterForPoint:(CGPoint)point bar:(UIView *)bar glass:(UIView *)glass width:(CGFloat)width {
    return MAX(CGRectGetMinX(glass.frame) + width * 0.35,
               MIN(point.x, CGRectGetMaxX(glass.frame) - width * 0.35));
}

- (void)handlePress:(UILongPressGestureRecognizer *)gesture {
    UIView *bar = gesture.view;
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    UIView *pill = objc_getAssociatedObject(bar, DNYTPivotBarPillAssociation);
    if (glass == nil || pill == nil) return;
    if (DNYTIsSystemLens(pill)) {
        [self handleSystemLens:pill gesture:gesture bar:bar glass:glass];
        return;
    }
    UIVisualEffectView *lens = [self lensForBar:bar];
    CGPoint point = [gesture locationInView:bar];
    CGFloat width = MAX(CGRectGetWidth(pill.frame), 80.0) + 26.0;
    CGFloat height = CGRectGetHeight(glass.frame) + 18.0;
    CGFloat centerX = [self lensCenterForPoint:point bar:bar glass:glass width:width];
    CGPoint center = CGPointMake(centerX, CGRectGetMidY(glass.frame));
    if (gesture.state == UIGestureRecognizerStateBegan) {
        objc_setAssociatedObject(pill, DNYTPivotBarFadedAssociation, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        lens.bounds = pill.bounds.size.width > 0 ? pill.bounds : CGRectMake(0, 0, width, height);
        lens.center = pill.frame.size.width > 0
            ? CGPointMake(CGRectGetMidX(pill.frame), CGRectGetMidY(pill.frame)) : center;
        lens.layer.cornerRadius = CGRectGetHeight(lens.bounds) * 0.5;
        lens.alpha = 0.0;
        lens.hidden = NO;
        [UIView animateWithDuration:0.3 delay:0.0 usingSpringWithDamping:0.7
              initialSpringVelocity:0.5 options:UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            lens.alpha = 1.0;
            lens.bounds = CGRectMake(0, 0, width, height);
            lens.layer.cornerRadius = height * 0.5;
            lens.center = center;
            pill.alpha = 0.0;
        } completion:nil];
        return;
    }
    if (gesture.state == UIGestureRecognizerStateChanged) {
        [UIView animateWithDuration:0.12 delay:0.0
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionCurveEaseOut
                         animations:^{ lens.center = center; } completion:nil];
        return;
    }
    if (gesture.state != UIGestureRecognizerStateEnded &&
        gesture.state != UIGestureRecognizerStateCancelled) {
        return;
    }
    objc_setAssociatedObject(pill, DNYTPivotBarFadedAssociation, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray<UIView *> *items = [NSMutableArray array];
    DNYTCollectPivotItems(bar, items);
    UIView *nearest = nil;
    CGFloat best = CGFLOAT_MAX;
    for (UIView *item in items) {
        if (item.hidden || CGRectGetWidth(item.bounds) <= 0.0) continue;
        CGFloat distance = fabs(CGRectGetMidX([item convertRect:item.bounds toView:bar]) - lens.center.x);
        if (distance < best) {
            best = distance;
            nearest = item;
        }
    }
    CGRect target = nearest != nil
        ? DNYTPillFrameForItem(bar, (UIVisualEffectView *)glass, nearest) : pill.frame;
    pill.frame = target;
    pill.layer.cornerRadius = CGRectGetHeight(target) * 0.5;
    [UIView animateWithDuration:0.32 delay:0.0 usingSpringWithDamping:0.8
          initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        lens.bounds = CGRectMake(0, 0, target.size.width, target.size.height);
        lens.layer.cornerRadius = target.size.height * 0.5;
        lens.center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        lens.alpha = 0.0;
        pill.alpha = 1.0;
    } completion:^(BOOL finished) {
        if (finished) lens.hidden = YES;
    }];
    if (gesture.state == UIGestureRecognizerStateEnded && nearest != nil &&
        nearest != DNYTSelectedPivotItem(bar)) {
        DNYTSelectPivotItem(nearest);
    }
}

@end

static void DNYTInstallGlassSlide(UIView *bar) {
    for (UIGestureRecognizer *recognizer in bar.gestureRecognizers) {
        if (recognizer.delegate == [DNYTGlassSlideHandler sharedHandler]) return;
    }
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc]
        initWithTarget:[DNYTGlassSlideHandler sharedHandler] action:@selector(handlePress:)];
    press.minimumPressDuration = 0.0;
    press.allowableMovement = CGFLOAT_MAX;
    press.cancelsTouchesInView = NO;
    press.delaysTouchesEnded = NO;
    press.delegate = [DNYTGlassSlideHandler sharedHandler];
    [bar addGestureRecognizer:press];
}

BOOL DNYTLiquidGlassAvailable(void) {
    return NSClassFromString(@"UIGlassEffect") != Nil;
}

static BOOL DNYTViewLooksLikeScrubber(UIView *view, NSUInteger depth) {
    NSString *name = NSStringFromClass(view.class).lowercaseString;
    for (NSString *word in @[@"scrub", @"progress", @"playerbar", @"slider", @"seek", @"timebar"]) {
        if ([name containsString:word]) return YES;
    }
    if (depth == 0) return NO;
    for (UIView *subview in view.subviews) {
        if (DNYTViewLooksLikeScrubber(subview, depth - 1)) return YES;
    }
    return NO;
}

static UIView *DNYTInlinePlayerBar(UIView *bar) {
    Class playerBarClass = NSClassFromString(@"YTInlinePlayerBarContainerView");
    if (playerBarClass == Nil || objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation) == nil) return nil;
    for (UIView *child in bar.subviews) {
        if ([child isKindOfClass:playerBarClass] && !child.hidden && child.alpha > 0.01 &&
            child.userInteractionEnabled && child.window != nil) {
            return child;
        }
    }
    return nil;
}

static UIView *DNYTScrubTarget(UIView *bar, CGPoint point, UIEvent *event) {
    UIView *playerBar = DNYTInlinePlayerBar(bar);
    if (playerBar == nil) return nil;
    CGPoint local = [bar convertPoint:point toView:playerBar];
    if (CGRectContainsPoint(playerBar.bounds, local)) return [playerBar hitTest:local withEvent:event];
    UIView *glass = objc_getAssociatedObject(bar, DNYTPivotBarGlassAssociation);
    if (point.y >= CGRectGetMinY(glass.frame) + 12.0) return nil;
    Class gestureClass = NSClassFromString(@"YTInlineScrubGestureView");
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:playerBar];
    while (queue.count != 0) {
        UIView *node = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (gestureClass != Nil && [node isKindOfClass:gestureClass] && !node.hidden && node.userInteractionEnabled) {
            CGPoint inside = [bar convertPoint:point toView:node];
            return CGRectContainsPoint(node.bounds, inside) ? node : nil;
        }
        [queue addObjectsFromArray:node.subviews];
    }
    return nil;
}

static IMP OriginalPivotBarPointInside;
static IMP OriginalPivotBarPointInsideFloating;
static IMP OriginalPivotBarHitTest;
static IMP OriginalPivotBarHitTestFloating;

static BOOL DNYTPivotBarPointInside(UIView *receiver, SEL selector, CGPoint point, UIEvent *event) {
    IMP insideOriginal = DNYTPivotOriginal(receiver, OriginalPivotBarPointInside);
    BOOL inside = insideOriginal != NULL &&
        ((BOOL (*)(id, SEL, CGPoint, id))insideOriginal)(receiver, selector, point, event);
    if (DNYTBarMinimized(receiver)) {
        UIView *glass = objc_getAssociatedObject(receiver, DNYTPivotBarGlassAssociation);
        return glass != nil && CGRectContainsPoint(CGRectInset(glass.frame, -6.0, -6.0), point);
    }
    if (inside) return YES;
    UIView *playerBar = DNYTInlinePlayerBar(receiver);
    return playerBar != nil && CGRectContainsPoint(playerBar.frame, point);
}

// Any stuck animation left on the bar or its tabs (four levels down) is removed,
// except the glass lens's own; which one gets stuck depends on the tab setup.
// Returns what was removed.
static NSString *DNYTClearStuckBarAnimations(UIView *bar) {
    NSMutableArray<NSString *> *removed = [NSMutableArray array];
    NSMutableArray<NSArray *> *queue = [NSMutableArray arrayWithObject:@[bar, @0]];
    while (queue.count != 0) {
        UIView *view = queue.firstObject[0];
        NSInteger depth = [queue.firstObject[1] integerValue];
        [queue removeObjectAtIndex:0];
        for (NSString *key in view.layer.animationKeys) {
            // The glass lens keeps its own animations running all the time.
            if ([key hasPrefix:@"_UI"] || [NSStringFromClass(view.class) containsString:@"LiquidLens"]) continue;
            // Only stuck ones: paused (a back swipe's transition left frozen part way) or past
            // their end. One still running is YouTube's own switch back to the normal bar,
            // and cutting it off left the glass dark in Light Mode (#384).
            CAAnimation *animation = [view.layer animationForKey:key];
            const CFTimeInterval now = [view.layer convertTime:CACurrentMediaTime() fromLayer:nil];
            const BOOL paused = animation.speed == 0.0f || view.layer.speed == 0.0f;
            const BOOL overdue = animation.duration > 0.0 && animation.repeatCount == 0.0f &&
                now > animation.beginTime + animation.duration + 0.5;
            if (!paused && !overdue) continue;
            [removed addObject:[NSString stringWithFormat:@"%@.%@", NSStringFromClass(view.class), key]];
            [view.layer removeAnimationForKey:key];
        }
        if (depth >= 4) continue;
        for (UIView *child in view.subviews) [queue addObject:@[child, @(depth + 1)]];
    }
    return removed.count != 0 ? [removed componentsJoinedByString:@", "] : nil;
}

static UIView *DNYTPivotBarHitTest(UIView *receiver, SEL selector, CGPoint point, UIEvent *event) {
    if (DNYTBarMinimized(receiver)) {
        UIView *glass = objc_getAssociatedObject(receiver, DNYTPivotBarGlassAssociation);
        return glass != nil && CGRectContainsPoint(CGRectInset(glass.frame, -6.0, -6.0), point) ? receiver : nil;
    }
    UIView *scrub = DNYTScrubTarget(receiver, point, event);
    if (scrub != nil && scrub != DNYTInlinePlayerBar(receiver)) return scrub;
    if (!CGRectContainsPoint(receiver.bounds, point)) return nil;
    IMP hitOriginal = DNYTPivotOriginal(receiver, OriginalPivotBarHitTest);
    UIView *hit = hitOriginal == NULL ? nil
        : ((id (*)(id, SEL, CGPoint, id))hitOriginal)(receiver, selector, point, event);
    // Swiping right out of a Short can leave an animation from that transition
    // running forever on the bar, and every tab tap then lands on the bar itself
    // and goes nowhere (until the app goes to the background, which ends it).
    // Clear the stale animations and look again.
    NSString *cleared = hit == receiver && event.type == UIEventTypeTouches
        ? DNYTClearStuckBarAnimations(receiver) : nil;
    if (cleared != nil) {
        hit = ((id (*)(id, SEL, CGPoint, id))hitOriginal)(receiver, selector, point, event);
        DNYTDebugLog(@"tabbar", @"cleared stuck bar animations (%@), hit=%@", cleared, NSStringFromClass(hit.class));
    }
    return hit;
}

static CGFloat const DNYTMinimizeDistance = 64.0;
static BOOL DNYTMinimizeActive;
static __weak UIScrollView *DNYTMinimizeScroll;
static CGFloat DNYTMinimizeLastOffset;
static const void *DNYTMinimizePanAssociation = &DNYTMinimizePanAssociation;

static BOOL DNYTMinimizeEligible(UIScrollView *scrollView, UIView *bar) {
    UIWindow *window = bar.window;
    if (window == nil || scrollView.window != window || bar.hidden || bar.alpha < 0.01) return NO;
    if (CGRectGetHeight(scrollView.bounds) < CGRectGetHeight(window.bounds) * 0.4) return NO;
    CGFloat range = scrollView.contentSize.height + scrollView.adjustedContentInset.top +
        scrollView.adjustedContentInset.bottom - CGRectGetHeight(scrollView.bounds);
    if (range < DNYTMinimizeDistance * 1.5) return NO;
    if (!CGRectIntersectsRect([bar convertRect:bar.bounds toView:window], window.bounds)) return NO;
    UIView *selected = DNYTSelectedPivotItem(bar);
    return selected != nil && !DNYTShortsOnScreen(bar);
}

static void DNYTApplyMinimizeProgress(UIView *bar, CGFloat progress, BOOL tracking) {
    DNYTMinimizeProgress = progress;
    CGFloat scale = (progress <= 0.0 || progress >= 1.0) ? 1.0 : 1.0 - progress * 0.05;
    if (tracking) DNYTSetBarScale(bar, scale, 0.1, 0.8);
    else DNYTSetBarScale(bar, scale, 0.3, 0.8);
}

@interface DNYTMinimizePanTracker : NSObject
@end

@implementation DNYTMinimizePanTracker

- (void)pan:(UIPanGestureRecognizer *)pan {
    UIScrollView *scrollView = (UIScrollView *)pan.view;
    UIView *bar = DNYTMinimizeBar;
    if (!DNYTMinimizeEnabled || bar == nil || ![scrollView isKindOfClass:UIScrollView.class]) return;
    if (pan.state == UIGestureRecognizerStateBegan) {
        if (!DNYTMinimizeEligible(scrollView, bar)) return;
        DNYTMinimizeActive = YES;
        DNYTMinimizeScroll = scrollView;
        DNYTMinimizeLastOffset = scrollView.contentOffset.y;
        return;
    }
    if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled &&
        pan.state != UIGestureRecognizerStateFailed) return;
    if (!DNYTMinimizeActive || DNYTMinimizeScroll != scrollView) return;
    DNYTMinimizeActive = NO;
    BOOL minimized = DNYTBarMinimized(bar);
    CGFloat progress = DNYTMinimizeProgress;
    CGFloat velocity = -[pan velocityInView:scrollView].y;
    if (pan.state == UIGestureRecognizerStateEnded && fabs(velocity) > 50.0) {
        CGFloat rate = scrollView.decelerationRate;
        CGFloat travel = velocity / 1000.0 * rate / MAX(0.0001, 1.0 - rate);
        CGFloat minY = -scrollView.adjustedContentInset.top;
        CGFloat maxY = MAX(minY, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom -
                                 CGRectGetHeight(scrollView.bounds));
        CGFloat target = MAX(minY, MIN(maxY, scrollView.contentOffset.y + travel));
        progress += (target - scrollView.contentOffset.y) / DNYTMinimizeDistance;
        if (target <= minY + 0.5) progress = 0.0;
    }
    if (progress >= 1.0) {
        if (minimized) DNYTApplyMinimizeProgress(bar, 1.0, NO);
        else DNYTSetBarMinimized(bar, YES);
    } else if (minimized) {
        DNYTSetBarMinimized(bar, NO);
    } else {
        DNYTApplyMinimizeProgress(bar, 0.0, NO);
    }
}

@end

static IMP OriginalScrollSetContentOffset;

static NSUInteger DNYTShortsClipGeneration;

static NSArray<UIView *> *DNYTShortsClipViews(UIScrollView *pager) {
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:pager];
    for (UIView *view = pager.superview.superview.superview; view != nil && views.count < 3; view = view.superview) {
        if ([view isKindOfClass:NSClassFromString(@"YTAppView")]) break;
        if (view.clipsToBounds) [views addObject:view];
    }
    return views;
}

static const void *DNYTShortsClipViewsAssociation = &DNYTShortsClipViewsAssociation;
static const void *DNYTShortsCoverAssociation = &DNYTShortsCoverAssociation;

static UIView *DNYTShortsCover(UIScrollView *pager, NSArray<UIView *> *views, BOOL create) {
    UIView *cover = objc_getAssociatedObject(pager, DNYTShortsCoverAssociation);
    if (cover != nil || !create) return cover;
    UIView *outer = views.lastObject;
    if (outer == nil || outer.window == nil) return nil;
    CGRect frame = [outer convertRect:outer.bounds toView:nil];
    CGFloat below = CGRectGetHeight(outer.window.bounds) - CGRectGetMaxY(frame);
    if (below <= 0.5) return nil;
    cover = [[UIView alloc] initWithFrame:CGRectMake(0.0, CGRectGetHeight(outer.bounds), CGRectGetWidth(outer.bounds), below)];
    cover.backgroundColor = UIColor.blackColor;
    cover.userInteractionEnabled = NO;
    cover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleTopMargin;
    [outer addSubview:cover];
    UIView *backing = [[UIView alloc] initWithFrame:[outer.superview convertRect:cover.frame fromView:outer]];
    backing.backgroundColor = UIColor.blackColor;
    backing.userInteractionEnabled = NO;
    backing.autoresizingMask = cover.autoresizingMask;
    [outer.superview insertSubview:backing belowSubview:outer];
    objc_setAssociatedObject(cover, DNYTShortsCoverAssociation, backing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(pager, DNYTShortsCoverAssociation, cover, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return cover;
}

static void DNYTFadeShortsCover(UIView *cover, CGFloat alpha, void (^completion)(BOOL finished)) {
    [UIView animateWithDuration:0.2 delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ cover.alpha = alpha; }
                     completion:completion];
}

static void DNYTSetShortsClipping(UIScrollView *pager, BOOL clips) {
    NSArray<UIView *> *views = objc_getAssociatedObject(pager, DNYTShortsClipViewsAssociation);
    if (!clips) {
        if (views == nil) {
            views = DNYTShortsClipViews(pager);
            objc_setAssociatedObject(pager, DNYTShortsClipViewsAssociation, views, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        UIView *cover = DNYTShortsCover(pager, views, YES);
        cover.alpha = 1.0;
        for (UIView *view in views) view.clipsToBounds = NO;
        if (cover != nil) DNYTFadeShortsCover(cover, 0.0, nil);
        return;
    }
    UIView *cover = DNYTShortsCover(pager, views, NO);
    void (^reclip)(void) = ^{
        for (UIView *view in views) view.clipsToBounds = YES;
        [(UIView *)objc_getAssociatedObject(cover, DNYTShortsCoverAssociation) removeFromSuperview];
        [cover removeFromSuperview];
        objc_setAssociatedObject(pager, DNYTShortsCoverAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(pager, DNYTShortsClipViewsAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    };
    if (cover == nil) {
        reclip();
        return;
    }
    NSUInteger generation = DNYTShortsClipGeneration;
    __weak UIScrollView *weakPager = pager;
    DNYTFadeShortsCover(cover, 1.0, ^(__unused BOOL finished) {
        UIScrollView *strongPager = weakPager;
        if (strongPager == nil || generation != DNYTShortsClipGeneration ||
            strongPager.isDragging || strongPager.isDecelerating) return;
        reclip();
    });
}

static void DNYTScheduleShortsReclip(UIScrollView *pager, NSUInteger generation) {
    __weak UIScrollView *weakPager = pager;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *strongPager = weakPager;
        if (strongPager == nil || generation != DNYTShortsClipGeneration) return;
        if (strongPager.isDragging || strongPager.isDecelerating) {
            DNYTScheduleShortsReclip(strongPager, generation);
            return;
        }
        DNYTSetShortsClipping(strongPager, YES);
    });
}

static void DNYTShortsSeeThrough(UIScrollView *receiver) {
    static Class pagerClass;
    static Class rootClass;
    if (pagerClass == Nil) {
        pagerClass = NSClassFromString(@"YTAsyncCollectionView");
        rootClass = NSClassFromString(@"YTReelWatchRootView");
    }
    if (pagerClass == Nil || rootClass == Nil || [receiver class] != pagerClass) return;
    if (![receiver.superview.superview isKindOfClass:rootClass]) return;
    if (!receiver.isDragging && !receiver.isDecelerating) return;
    UIView *cover = objc_getAssociatedObject(receiver, DNYTShortsCoverAssociation);
    if (cover != nil && cover.layer.presentationLayer.opacity > 0.01 && cover.alpha > 0.0) {
        DNYTFadeShortsCover(cover, 0.0, nil);
    }
    if (objc_getAssociatedObject(receiver, DNYTShortsClipViewsAssociation) == nil) {
        DNYTSetShortsClipping(receiver, NO);
        static BOOL logged;
        if (!logged) {
            logged = YES;
            NSMutableArray *names = [NSMutableArray array];
            for (UIView *view in objc_getAssociatedObject(receiver, DNYTShortsClipViewsAssociation))
                [names addObject:[NSString stringWithFormat:@"%@%@", NSStringFromClass(view.class),
                                  NSStringFromCGRect([view convertRect:view.bounds toView:nil])]];
            DNYTDownloadLog(@"glass", @"shorts unclip %@", [names componentsJoinedByString:@" < "]);
        }
    }
    DNYTScheduleShortsReclip(receiver, ++DNYTShortsClipGeneration);
}

static void DNYTScrollSetContentOffset(UIScrollView *receiver, SEL selector, CGPoint offset) {
    if (OriginalScrollSetContentOffset != NULL) {
        ((void (*)(id, SEL, CGPoint))OriginalScrollSetContentOffset)(receiver, selector, offset);
    }
    DNYTShortsSeeThrough(receiver);
    if (!DNYTMinimizeEnabled) return;
    UIView *bar = DNYTMinimizeBar;
    if (bar == nil) return;
    if (objc_getAssociatedObject(receiver, DNYTMinimizePanAssociation) == nil && receiver.isTracking) {
        static DNYTMinimizePanTracker *tracker;
        if (tracker == nil) tracker = [DNYTMinimizePanTracker new];
        objc_setAssociatedObject(receiver, DNYTMinimizePanAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [receiver.panGestureRecognizer addTarget:tracker action:@selector(pan:)];
        if (DNYTMinimizeEligible(receiver, bar)) {
            DNYTMinimizeActive = YES;
            DNYTMinimizeScroll = receiver;
            DNYTMinimizeLastOffset = receiver.contentOffset.y;
        }
        return;
    }
    if (receiver != DNYTMinimizeScroll) return;
    CGFloat y = receiver.contentOffset.y;
    BOOL minimized = DNYTBarMinimized(bar);
    if (y <= -receiver.adjustedContentInset.top + 0.5) {
        DNYTMinimizeLastOffset = y;
        if (minimized) DNYTSetBarMinimized(bar, NO);
        else if (DNYTMinimizeProgress > 0.0) DNYTApplyMinimizeProgress(bar, 0.0, receiver.isTracking);
        return;
    }
    if (!DNYTMinimizeActive || !receiver.isTracking) return;
    CGFloat delta = y - DNYTMinimizeLastOffset;
    DNYTMinimizeLastOffset = y;
    if (fabs(delta) < 0.01) return;
    CGFloat progress = DNYTMinimizeProgress + delta / DNYTMinimizeDistance;
    progress = MAX(minimized ? 0.01 : 0.0, MIN(1.0, progress));
    if (!minimized && progress >= 1.0) {
        DNYTMinimizeActive = NO;
        DNYTSetBarMinimized(bar, YES);
        return;
    }
    DNYTApplyMinimizeProgress(bar, progress, YES);
}

static IMP OriginalHidePivotBarOnScroll;
static IMP OriginalUpdatePivotBarVisibility;

static BOOL DNYTHidePivotBarOnScroll(id receiver, SEL selector) {
    if (DNYTMinimizeEnabled || DNYTFeatureEnabled(@"DNYT.Preference.Tabs.KeepVisible")) return NO;
    return OriginalHidePivotBarOnScroll != NULL &&
        ((BOOL (*)(id, SEL))OriginalHidePivotBarOnScroll)(receiver, selector);
}

static void DNYTUpdatePivotBarVisibility(id receiver, SEL selector, UIScrollView *scrollView,
                                           CGFloat offsetY, BOOL atBottom) {
    if (DNYTMinimizeEnabled || DNYTFeatureEnabled(@"DNYT.Preference.Tabs.KeepVisible")) return;
    if (OriginalUpdatePivotBarVisibility != NULL) {
        ((void (*)(id, SEL, id, CGFloat, BOOL))OriginalUpdatePivotBarVisibility)(
            receiver, selector, scrollView, offsetY, atBottom);
    }
}

static const void *DNYTShortsBackdropAssociation = &DNYTShortsBackdropAssociation;

static void DNYTApplyShortsBackdrop(UIView *bar, BOOL shorts) {
    UIView *host = bar.superview;
    if (host == nil) return;
    id saved = objc_getAssociatedObject(host, DNYTShortsBackdropAssociation);
    if (shorts) {
        if (saved == nil) {
            objc_setAssociatedObject(host, DNYTShortsBackdropAssociation, host.backgroundColor ?: (id)NSNull.null,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        host.backgroundColor = UIColor.blackColor;
    } else if (saved != nil) {
        host.backgroundColor = saved == NSNull.null ? nil : saved;
        objc_setAssociatedObject(host, DNYTShortsBackdropAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL DNYTApplyPivotBarGlass(UIView *receiver, UIView *blur) {
    const BOOL floating = DNYTIsFloatingPivotBar(receiver);
    UIVisualEffectView *glass = objc_getAssociatedObject(receiver, DNYTPivotBarGlassAssociation);
    BOOL wanted = DNYTTabBarOwnGlass() &&
        DNYTLiquidGlassAvailable();
    if (!wanted) {
        if (glass != nil) {
            [glass removeFromSuperview];
            [(UIView *)objc_getAssociatedObject(receiver, DNYTPivotBarPillAssociation) removeFromSuperview];
            [(UIView *)objc_getAssociatedObject(receiver, DNYTPivotBarLensAssociation) removeFromSuperview];
            objc_setAssociatedObject(receiver, DNYTPivotBarLensAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(receiver, DNYTPivotBarPillAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(receiver, DNYTPivotBarGlassAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            blur.hidden = NO;
            for (UIView *view in DNYTPivotFadedViews(receiver).allObjects) view.alpha = 1.0;
            [DNYTPivotFadedViews(receiver) removeAllObjects];
        }
        return NO;
    }
    if (glass == nil) {
        glass = [[UIVisualEffectView alloc] initWithEffect:DNYTMakeBarGlassEffect()];
        glass.userInteractionEnabled = NO;
        // Interactive glass squashes and stretches under the finger through a flex interaction.
        // Our tabs sit beside the glass, not in it, so move that interaction to the whole bar:
        // touches on any tab then stretch the bar (glass, icons and lens together) like UIKit's.
        __weak UIVisualEffectView *weakGlass = glass;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIVisualEffectView *pillGlass = weakGlass;
            UIView *bar = pillGlass.superview;
            if (bar == nil) return;
            DNYTSkipBarFlexGlow();
            for (id<UIInteraction> interaction in pillGlass.interactions.copy) {
                if (![NSStringFromClass([(NSObject *)interaction class]) containsString:@"Flex"]) continue;
                [pillGlass removeInteraction:interaction];
                [bar addInteraction:interaction];
            }
        });
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = NO;
        objc_setAssociatedObject(receiver, DNYTPivotBarGlassAssociation, glass,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    blur.hidden = YES;
    NSHashTable<UIView *> *faded = DNYTPivotFadedViews(receiver);
    UIView *ownPill = objc_getAssociatedObject(receiver, DNYTPivotBarPillAssociation);
    UIView *ownLens = objc_getAssociatedObject(receiver, DNYTPivotBarLensAssociation);
    for (UIView *sibling in receiver.subviews) {
        if (sibling == glass || sibling == ownPill || sibling == ownLens) continue;
        if (DNYTViewContainsPivotItem(sibling)) {
            sibling.opaque = NO;
            sibling.backgroundColor = UIColor.clearColor;
            // The floating bar keeps its selected-tab pill beside the tabs: ours replaces it.
            if (floating) {
                for (UIView *inner in sibling.subviews) {
                    if (DNYTViewContainsPivotItem(inner) || inner.alpha <= 0.0) continue;
                    inner.alpha = 0.0;
                    [faded addObject:inner];
                }
            }
        } else if (sibling.alpha > 0.0 && !DNYTViewLooksLikeScrubber(sibling, 3) &&
                   (CGRectGetHeight(sibling.frame) >= CGRectGetHeight(receiver.bounds) * 0.6 ||
                    CGRectGetHeight(sibling.frame) <= 1.5)) {
            sibling.alpha = 0.0;
            [faded addObject:sibling];
        }
    }
    receiver.backgroundColor = UIColor.clearColor;
    receiver.layer.backgroundColor = UIColor.clearColor.CGColor;
    receiver.opaque = NO;
    if (glass.superview != receiver) {
        [glass removeFromSuperview];
        [receiver insertSubview:glass atIndex:0];
    } else {
        [receiver sendSubviewToBack:glass];
    }
    // YouTube's strip along the bottom ("You're Incognito", offline, back
    // online) sits over the bar's lower part; keep the glass above it.
    CGFloat covered = 0.0;
    for (UIView *sibling in receiver.superview.subviews) {
        if (sibling.hidden || sibling.alpha < 0.01 ||
            ![NSStringFromClass(sibling.class) isEqualToString:@"YTSlimStatusBarView"]) continue;
        CGRect strip = [sibling convertRect:sibling.bounds toView:receiver];
        // Only while the strip is on screen over the bar's lower part. With
        // the watch page open both slide off screen and the glass must too.
        UIWindow *window = receiver.window;
        CGRect onScreen = window != nil ? [sibling convertRect:sibling.bounds toView:nil] : CGRectNull;
        if (window == nil || CGRectGetMinY(onScreen) >= CGRectGetHeight(window.bounds) - 1.0) continue;
        if (CGRectGetHeight(strip) > 0.0 && CGRectGetMinY(strip) > 0.0 &&
            CGRectGetMinY(strip) < CGRectGetHeight(receiver.bounds)) {
            covered = MAX(covered, CGRectGetHeight(receiver.bounds) - CGRectGetMinY(strip));
        }
    }
    CGFloat itemHeight = CGRectGetHeight(receiver.bounds) - MAX(receiver.safeAreaInsets.bottom, covered);
    CGFloat extra = 7.0;
    CGFloat glassHeight = MAX(itemHeight, 44.0) + extra * 2.0;
    CGFloat glassTop = covered > 0.0
        ? CGRectGetHeight(receiver.bounds) - covered - glassHeight - 4.0
        : MIN(0.0, CGRectGetHeight(receiver.bounds) - glassHeight - 4.0);
    // The floating bar already sits above the home indicator: grow it evenly around its middle.
    if (DNYTTabBarCompact()) {
        // Same bottom edge, about as tall as YouTube's own glass bar.
        glassTop += 10.0;
        glassHeight -= 10.0;
    }
    BOOL expanded = [objc_getAssociatedObject(receiver, DNYTPivotBarExpandedAssociation) boolValue];
    NSUInteger tabs = 0;
    for (UIView *item in DNYTSortedPivotItems(receiver)) {
        if (!item.hidden && CGRectGetWidth(item.bounds) > 0.0) tabs += 1;
    }
    CGFloat barWidth = CGRectGetWidth(receiver.bounds);
    CGFloat margin = expanded ? 14.0 : 21.0;
    CGFloat glassWidth = barWidth - margin * 2.0;
    CGRect screen = (receiver.window.screen ?: UIScreen.mainScreen).bounds;
    CGFloat shortSide = MIN(CGRectGetWidth(screen), CGRectGetHeight(screen));
    if (shortSide > 0.0) glassWidth = MIN(glassWidth, shortSide - margin * 2.0);
    if (tabs > 0) {
        // Only as wide as the tabs need at the system tab bar's spacing (one every 86pt), like
        // iOS's own bar on iPad; on a phone that's wider than the screen, so nothing changes there.
        // Grow by the same amount as a full-width bar when pressed.
        CGFloat grow = expanded ? (21.0 - 14.0) * 2.0 : 0.0;
        glassWidth = MIN(glassWidth, 86.0 * (CGFloat)tabs + 16.0 + grow);
    }
    CGRect frame = CGRectMake((barWidth - glassWidth) * 0.5, glassTop, glassWidth, glassHeight);
    UIView *current = DNYTSelectedPivotItem(receiver);
    BOOL darkBar = current != nil && DNYTShortsOnScreen(receiver);
    DNYTMinimizeEnabled = DNYTFeatureEnabled(DNYTMinimizeKey);
    DNYTMinimizeBar = receiver;
    BOOL minimized = DNYTBarMinimized(receiver);
    if (minimized && (!DNYTMinimizeEnabled || darkBar || current == nil)) {
        objc_setAssociatedObject(receiver, DNYTPivotBarMinimizedAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        minimized = NO;
        DNYTApplyMiniAlpha(receiver, NO);
        DNYTRestoreMiniIcon(receiver);
        DNYTRemoveMiniMask(receiver);
    }
    if (!DNYTMinimizeEnabled || darkBar) {
        DNYTMinimizeProgress = 0.0;
        DNYTSetBarScale(receiver, 1.0, 0.0, 1.0);
    }
    CGRect fullFrame = frame;
    CGFloat circle = MIN(48.0, glassHeight);
    if (minimized) {
        frame = CGRectMake(28.0, CGRectGetMidY(frame) - circle * 0.5, circle, circle);
    }
    receiver.clipsToBounds = NO;
    receiver.layer.masksToBounds = NO;
    glass.frame = frame;
    glass.layer.cornerRadius = CGRectGetHeight(frame) * 0.5;
    DNYTUpdateMiniMask(receiver, frame);
    DNYTApplyShortsBackdrop(receiver, darkBar);
    UIUserInterfaceStyle style = darkBar ? UIUserInterfaceStyleDark : UIUserInterfaceStyleUnspecified;
    if (glass.overrideUserInterfaceStyle != UIUserInterfaceStyleUnspecified) {
        glass.overrideUserInterfaceStyle = UIUserInterfaceStyleUnspecified;
    }
    if (!DNYTStencilRendering && current != nil && receiver.overrideUserInterfaceStyle != style) {
        receiver.overrideUserInterfaceStyle = style;
        for (UIView *item in DNYTSortedPivotItems(receiver)) DNYTApplyPivotItemPresentation(item);
    }
    glass.alpha = 1.0;
    DNYTLayoutItemsInGlass(receiver, fullFrame);
    UIImageView *miniIcon = objc_getAssociatedObject(receiver, DNYTPivotBarMiniIconAssociation);
    if (miniIcon != nil && !miniIcon.hidden && current != nil) {
        miniIcon.center = minimized ? CGPointMake(CGRectGetWidth(frame) * 0.5, CGRectGetHeight(frame) * 0.5)
                                    : DNYTMiniIconHome(receiver, glass, current);
    }
    if (!minimized) DNYTUpdateGlassPill(receiver, glass);
    DNYTInstallGlassSlide(receiver);
    return YES;
}

static IMP OriginalSearchOptOutFrostedPivot;

static BOOL DNYTSearchOptOutFrostedPivot(__unused id receiver, __unused SEL selector) {
    return NO;
}

NSInteger DNYTFrostedTabBarMode(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"DNYT.Preference.Tabs.Frosted"];
    if ([stored respondsToSelector:@selector(integerValue)]) return MAX(0, MIN(2, [stored integerValue]));
    return DNYTFeatureEnabled(@"DNYT.Preference.Tabs.FrostedHidden") ? 2 : 0;
}

static IMP OriginalFrostedPermitted;

static BOOL DNYTFrostedPermitted(id receiver, SEL selector) {
    NSInteger mode = DNYTMasterEnabled() ? DNYTFrostedTabBarMode() : 0;
    if (DNYTLiquidGlassAvailable() && DNYTTabBarOwnGlass()) return YES;
    if (mode == 1) return YES;
    if (mode == 2) return NO;
    return OriginalFrostedPermitted != NULL && ((BOOL (*)(id, SEL))OriginalFrostedPermitted)(receiver, selector);
}

static NSString *DNYTColorText(UIColor *color) {
    if (color == nil) return @"nil";
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) return @"?";
    return [NSString stringWithFormat:@"%.2f,%.2f,%.2f,%.2f", red, green, blue, alpha];
}

static NSString *DNYTPivotItemColors(UIView *item) {
    if (item == nil) return @"-";
    UIImageView *icon = DNYTFindImageView(item);
    UILabel *label = DNYTFindNativeLabel(item);
    return [NSString stringWithFormat:@"%@ icon=%@ label=%@", DNYTPivotItemIdentifier(item) ?: @"?",
            DNYTColorText(icon.tintColor), DNYTColorText(label.textColor)];
}

static void DNYTLogPivotState(UIView *receiver) {
    if (receiver.window == nil || !DNYTDebugLogsEnabled()) return;
    UIView *selected = DNYTSelectedPivotItem(receiver);
    UIView *other = nil;
    for (UIView *item in DNYTSortedPivotItems(receiver)) {
        if (item != selected && !item.hidden) {
            other = item;
            break;
        }
    }
    UIVisualEffectView *glass = objc_getAssociatedObject(receiver, DNYTPivotBarGlassAssociation);
    NSString *selectedID = DNYTPivotItemIdentifier(selected);
    NSString *state = [NSString stringWithFormat:
        @"tab=%@ shorts=%d glass=%d glassFrame=%@ minimized=%d alpha=%.2f hidden=%d bg=%@ style=%ld trait=%ld "
        @"backdrop=%@ pill=%@ selected[%@] other[%@]",
        selectedID ?: @"none", [selectedID isEqualToString:@"FEshorts"], glass.superview == receiver,
        glass.superview == receiver ? NSStringFromCGRect(glass.frame) : @"-", DNYTBarMinimized(receiver),
        receiver.alpha, receiver.hidden, DNYTColorText(receiver.backgroundColor),
        (long)receiver.overrideUserInterfaceStyle, (long)receiver.traitCollection.userInterfaceStyle,
        DNYTColorText(receiver.superview.backgroundColor), DNYTColorText(DNYTPillColor()),
        DNYTPivotItemColors(selected), DNYTPivotItemColors(other)];
    static NSString *lastState;
    if ([state isEqualToString:lastState]) return;
    lastState = state;
    DNYTDebugLog(@"tabbar", @"%@", state);
}

static void DNYTApplyPivotBarBackgroundInner(UIView *receiver);

static void DNYTApplyPivotBarBackground(UIView *receiver) {
    DNYTApplyPivotBarBackgroundInner(receiver);
    DNYTLogPivotState(receiver);
}

static void DNYTApplyPivotBarBackgroundInner(UIView *receiver) {
    if (DNYTRefreshTabTint()) {
        for (UIView *item in DNYTSortedPivotItems(receiver)) {
            DNYTRestyleSelectedTab(item);
            DNYTApplyPivotItemPresentation(item);
        }
    }
    SEL blurSelector = NSSelectorFromString(@"blurView");
    UIView *blur = [receiver respondsToSelector:blurSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, blurSelector)
        : nil;
    if (DNYTApplyPivotBarGlass(receiver, blur)) return;
    BOOL applied = [objc_getAssociatedObject(
        receiver, DNYTPivotBarSolidAssociation) boolValue];
    if (!DNYTMasterEnabled() || DNYTFrostedTabBarMode() != 2) {
        if (!applied) return;
        blur.hidden = NO;
        receiver.backgroundColor = UIColor.clearColor;
        receiver.opaque = NO;
        objc_setAssociatedObject(receiver, DNYTPivotBarSolidAssociation,
                                 nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) {
        style = receiver.window.traitCollection.userInterfaceStyle;
    }
    UIColor *solid = style == UIUserInterfaceStyleDark
        ? UIColor.blackColor
        : UIColor.whiteColor;
    blur.hidden = YES;
    for (UIView *sibling in receiver.subviews) {
        if (sibling != blur && [sibling isKindOfClass:UIVisualEffectView.class]) {
            sibling.hidden = YES;
        }
    }
    receiver.backgroundColor = solid;
    receiver.opaque = YES;
    objc_setAssociatedObject(receiver, DNYTPivotBarSolidAssociation,
                             @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DNYTRefreshPivotBarsInView(UIView *view) {
    if (DNYTIsPivotBarView(view)) {
        DNYTApplyPivotBarBackground(view);
        return;
    }
    for (UIView *subview in view.subviews) {
        DNYTRefreshPivotBarsInView(subview);
    }
}

void DNYTRefreshPivotBarBackground(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) DNYTRefreshPivotBarsInView(window);
        }
    }
}

static void DNYTPivotBarStyleColors(UIView *receiver, SEL selector) {
    if (OriginalPivotBarStyleColors != NULL) {
        ((void (*)(id, SEL))OriginalPivotBarStyleColors)(receiver, selector);
    }
    DNYTApplyPivotBarBackground(receiver);
}

static void DNYTPivotBarSetBackgroundStyle(UIView *receiver, SEL selector,
                                             int style) {
    IMP original = DNYTPivotOriginal(receiver, OriginalPivotBarSetBackgroundStyle);
    if (original != NULL) ((void (*)(id, SEL, int))original)(receiver, selector, style);
    DNYTApplyPivotBarBackground(receiver);
}

static NSString *DNYTStartupTabToken(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    id stored = [defaults objectForKey:@"DNYT.Preference.Tabs.Startup"];
    if ([stored isKindOfClass:NSString.class]) return stored;
    NSArray<NSString *> *legacy = @[@"", @"explore", @"subscriptions",
                                    @"shorts", @"library"];
    NSInteger index = [stored respondsToSelector:@selector(integerValue)]
        ? [stored integerValue] : 0;
    NSString *token = (index > 0 && index < (NSInteger)legacy.count)
        ? legacy[(NSUInteger)index] : @"";
    [defaults setObject:token forKey:@"DNYT.Preference.Tabs.Startup"];
    return token;
}

static NSString *DNYTStartupPivotIdentifier(NSString *token) {
    if (token.length == 0) return nil;
    NSDictionary<NSString *, NSString *> *known = @{
        @"home": @"FEwhat_to_watch",
        @"explore": @"FEexplore",
        @"subscriptions": @"FEsubscriptions",
        @"shorts": @"FEshorts",
        @"library": @"FElibrary",
        @"you": @"FElibrary"
    };
    NSString *identifier = known[token];
    if (identifier.length != 0) return identifier;
    return DNYTStartupIdentifiers[token];
}

static NSString *DNYTWantedStartupPivot(void) {
    NSString *identifier = DNYTStartupPivotIdentifier(DNYTStartupTabToken());
    if (identifier.length != 0) return identifier;
    if (DNYTMasterEnabled() &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.Tabs.Hidden.Home"] &&
        DNYTFirstVisiblePivot.length != 0 && ![DNYTFirstVisiblePivot isEqualToString:@"FEwhat_to_watch"]) {
        return DNYTFirstVisiblePivot;
    }
    return nil;
}

static __weak id DNYTPivotBarControllerRef;

static id DNYTPivotControllerForView(UIView *view) {
    if (DNYTPivotBarControllerRef != nil) return DNYTPivotBarControllerRef;
    SEL lookup = NSSelectorFromString(@"pivotBarItemForIdentifier:");
    UIResponder *responder = view;
    while (responder != nil) {
        if ([responder respondsToSelector:lookup]) {
            DNYTPivotBarControllerRef = responder;
            return responder;
        }
        responder = responder.nextResponder;
    }
    return nil;
}

static BOOL DNYTNavigateToPivot(id controller, NSString *identifier) {
    if (controller == nil || identifier.length == 0) return NO;
    SEL lookup = NSSelectorFromString(@"pivotBarItemForIdentifier:");
    SEL tap = NSSelectorFromString(@"didTapItemWithRenderer:");
    if (![controller respondsToSelector:lookup] ||
        ![controller respondsToSelector:tap]) {
        return NO;
    }
    id item = ((id (*)(id, SEL, id))objc_msgSend)(controller, lookup, identifier);
    if (item == nil) return NO;
    ((void (*)(id, SEL, id))objc_msgSend)(controller, tap, item);
    return YES;
}

static BOOL DNYTStartupNavigated;

static void DNYTApplyStartupTab(UIView *receiver) {
    if (DNYTStartupApplied) return;
    NSString *identifier = DNYTWantedStartupPivot();
    if (identifier.length == 0) {
        if (DNYTFirstVisiblePivot.length != 0) DNYTStartupApplied = YES;
        return;
    }
    static NSTimeInterval firstSeen = 0.0;
    const NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (firstSeen == 0.0) firstSeen = now;
    if (now - firstSeen > 8.0) {
        DNYTStartupApplied = YES;
        return;
    }

    id controller = DNYTPivotControllerForView(receiver);

    id target = controller ?: receiver;
    SEL current = NSSelectorFromString(@"selectedPivotIdentifier");
    if ([target respondsToSelector:current]) {
        id selected = ((id (*)(id, SEL))objc_msgSend)(target, current);
        // Already switched to it by tapping it below: done. Running the Home
        // workaround after a real switch breaks tab switching for good.
        if (DNYTStartupNavigated && [selected isKindOfClass:NSString.class] &&
            [selected caseInsensitiveCompare:identifier] == NSOrderedSame) {
            DNYTStartupApplied = YES;
            return;
        }
        // Home hidden: YouTube files its launch Home page under whichever tab
        // it starts on. Point it at Home first, then switch, so that tab gets
        // its own page. Only before our first switch.
        if ([selected isKindOfClass:NSString.class] && !DNYTStartupNavigated &&
            [NSUserDefaults.standardUserDefaults boolForKey:@"DNYT.Preference.Tabs.Hidden.Home"]) {
            SEL selectItem = NSSelectorFromString(@"selectItemWithPivotIdentifier:");
            SEL setSelected = NSSelectorFromString(@"setSelectedPivotIdentifier:");
            if ([controller respondsToSelector:selectItem])
                ((void (*)(id, SEL, id))objc_msgSend)(controller, selectItem, @"FEwhat_to_watch");
            if ([controller respondsToSelector:setSelected])
                ((void (*)(id, SEL, id))objc_msgSend)(controller, setSelected, @"FEwhat_to_watch");
            @try {
                [controller setValue:@"FEwhat_to_watch" forKey:@"_pivotIdentifier"];
            } @catch (__unused NSException *exception) {
            }
            DNYTStartupNavigated = DNYTNavigateToPivot(controller, identifier);
            if ([selected caseInsensitiveCompare:identifier] == NSOrderedSame || !DNYTStartupNavigated) {
                DNYTStartupApplied = YES;
            }
            return;
        }
        if ([selected isKindOfClass:NSString.class] &&
            [selected caseInsensitiveCompare:identifier] == NSOrderedSame) {
            DNYTStartupApplied = YES;
            return;
        }
    }

    if (DNYTNavigateToPivot(controller, identifier)) {
        DNYTStartupNavigated = YES;
        return;
    }

    SEL select = NSSelectorFromString(@"selectItemWithPivotIdentifier:");
    if ([target respondsToSelector:select]) {
        ((void (*)(id, SEL, id))objc_msgSend)(target, select, identifier);
    }
}

static void DNYTSetDefaultSelectedPivot(id receiver, SEL selector, id identifier) {
    NSString *wanted = DNYTStartupPivotIdentifier(DNYTStartupTabToken());
    if (wanted.length != 0 && !DNYTStartupApplied) {
        DNYTStartupNative = YES;
        identifier = wanted;
    }
    if (OriginalSetDefaultSelectedPivot != NULL) {
        ((void (*)(id, SEL, id))OriginalSetDefaultSelectedPivot)(receiver, selector,
                                                                identifier);
    }
}

static void DNYTScheduleStartupTab(id controller) {
    if (DNYTStartupApplied) return;
    if (DNYTWantedStartupPivot().length == 0 && DNYTFirstVisiblePivot.length != 0) {
        DNYTStartupApplied = YES;
        return;
    }
    static BOOL scheduled = NO;
    if (scheduled) return;
    scheduled = YES;
    const double delay = DNYTStartupNative ? 0.0 : 0.35;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        scheduled = NO;
        SEL pivotView = NSSelectorFromString(@"pivotBarView");
        UIView *view = [controller respondsToSelector:pivotView]
            ? ((id (*)(id, SEL))objc_msgSend)(controller, pivotView)
            : nil;
        DNYTApplyStartupTab(view);
        if (!DNYTStartupApplied) DNYTScheduleStartupTab(controller);
    });
}

static void DNYTPivotControllerAppear(id receiver, SEL selector, BOOL animated) {
    if (OriginalPivotControllerAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalPivotControllerAppear)(receiver, selector,
                                                                animated);
    }
    DNYTPivotBarControllerRef = receiver;
    DNYTScheduleStartupTab(receiver);
}

static void DNYTPivotBarLayout(UIView *receiver, SEL selector) {
    IMP original = DNYTPivotOriginal(receiver, OriginalPivotBarLayout);
    if (original != NULL) ((void (*)(id, SEL))original)(receiver, selector);
    DNYTHideCreateViews(receiver);
    DNYTApplyPivotBarBackground(receiver);
}

static void DNYTPivotItemLayout(UIView *receiver, SEL selector) {
    if (OriginalPivotItemLayout != NULL) {
        ((void (*)(id, SEL))OriginalPivotItemLayout)(receiver, selector);
    }
    DNYTApplyPivotItemPresentation(receiver);
}

void DNYTDuoTabsSelectionChanged(UIView *item);

static void DNYTPivotItemSetSelected(UIView *receiver,
                                       SEL selector,
                                       BOOL selected) {
    BOOL wasSelected = [objc_getAssociatedObject(receiver, DNYTTabSelectedAssociation) boolValue];
    // Mid-drag the lens draws every tab but the one under it unselected. YouTube re-selecting a
    // tab then (a page it switched to finishing its load) is noted but drawn once the drag ends.
    BOOL draggedOut = [objc_getAssociatedObject(receiver, DNYTTabDragOutAssociation) boolValue];
    BOOL drawn = selected && !(draggedOut && !DNYTStencilRendering);
    if (selected && !drawn) DNYTDebugLog(@"tabbar", @"held selection mid-drag");
    if (OriginalPivotItemSetSelected != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalPivotItemSetSelected)(
            receiver, selector, drawn
        );
    }
    objc_setAssociatedObject(receiver,
                             DNYTTabSelectedAssociation,
                             @(selected),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTApplyPivotItemPresentation(receiver);
    DNYTDuoTabsSelectionChanged(receiver);
    if (DNYTStencilRendering) return;
    if (selected) {
        UIView *bar = receiver.superview;
        while (bar != nil && !DNYTIsPivotBarView(bar)) {
            bar = bar.superview;
        }
        if (!wasSelected) DNYTSetBarMinimized(bar, NO);
        [bar setNeedsLayout];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTApplyPivotItemPresentation(receiver);
    });
}

static void DNYTPivotItemTraitChanged(UIView *receiver,
                                        SEL selector,
                                        UITraitCollection *previous) {
    if (OriginalPivotItemTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalPivotItemTraitChanged)(
            receiver, selector, previous
        );
    }
    DNYTApplyPivotItemPresentation(receiver);
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTApplyPivotItemPresentation(receiver);
    });
    if (DNYTFeatureEnabled(DNYTOLEDKey) &&
        !DNYTNavigationRefreshScheduled) {
        DNYTNavigationRefreshScheduled = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTNavigationRefreshScheduled = NO;
            DNYTRefreshNavigationAppearance();
        });
    }
}

// The glass sits above YouTube's bottom strip (incognito, offline, sleep
// timer), so lay it out again when the strip comes or goes, or the bar moves.
static IMP OriginalSlimStatusLayout;
static IMP OriginalSlimStatusMoveToWindow;
static IMP OriginalPivotSetFrame;
static IMP OriginalPivotSetFrameFloating;
static IMP OriginalPivotSetCenter;
static IMP OriginalPivotSetCenterFloating;

static void DNYTRelayoutPivotBesideStrip(UIView *strip) {
    for (UIView *sibling in strip.superview.subviews) {
        if (DNYTIsPivotBarView(sibling)) [sibling setNeedsLayout];
    }
}

static BOOL DNYTHasStripBeside(UIView *bar) {
    for (UIView *sibling in bar.superview.subviews) {
        if ([NSStringFromClass(sibling.class) isEqualToString:@"YTSlimStatusBarView"]) return YES;
    }
    return NO;
}

static void DNYTSlimStatusLayout(UIView *receiver, SEL selector) {
    if (OriginalSlimStatusLayout != NULL) ((void (*)(id, SEL))OriginalSlimStatusLayout)(receiver, selector);
    DNYTRelayoutPivotBesideStrip(receiver);
}

static void DNYTSlimStatusMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalSlimStatusMoveToWindow != NULL) ((void (*)(id, SEL))OriginalSlimStatusMoveToWindow)(receiver, selector);
    DNYTRelayoutPivotBesideStrip(receiver);
}

// YouTube places the bar it asked for (the floating one) inset and above the home indicator. The
// classic bar built for Off goes full width with its 49pt of tabs just above the home indicator and
// reaches the screen's bottom edge, the way it sat before 21.51. Moves YouTube makes (hiding the bar
// on scroll) carry over by the same amount.
static CGRect DNYTClassicOffFrame(UIView *bar, CGRect frame) {
    if (objc_getAssociatedObject(bar, DNYTClassicForOffKey) == nil || bar.superview == nil) return frame;
    UIView *host = bar.superview;
    CGFloat safe = bar.window != nil ? bar.window.safeAreaInsets.bottom : host.safeAreaInsets.bottom;
    CGFloat height = 49.0 + safe;
    return CGRectMake(0.0, CGRectGetMaxY(frame) - 49.0, CGRectGetWidth(host.bounds), height);
}

// With the DNYT glass, YouTube's floating bar (inset, floating above the home indicator, a different
// size on each device) takes the old bar's place instead: full width, its 49pt of tabs just above
// the home indicator area, reaching the screen's bottom edge. The glass, lens and touches then work
// from exactly the geometry they did before 21.51. YouTube moving the bar (to hide it on scroll or
// for the watch page) carries over in proportion, measured from where it rests.
static CGRect DNYTFloatingOwnGlassFrame(UIView *bar, CGRect frame) {
    if (!DNYTIsFloatingPivotBar(bar) || bar.superview == nil || !DNYTTabBarOwnGlass() ||
        !DNYTLiquidGlassAvailable()) return frame;
    UIView *host = bar.superview;
    const CGFloat hostHeight = CGRectGetHeight(host.bounds);
    CGFloat safe = bar.window != nil ? bar.window.safeAreaInsets.bottom : host.safeAreaInsets.bottom;
    const CGFloat height = 49.0 + safe;
    // YouTube's bar fully below the bottom edge is hidden (fullscreen, the watch page), so ours is
    // too. A size change (rotating, fullscreen with rotation locked) can show the bar there first,
    // so only a bar that's on screen teaches where it rests.
    if (CGRectGetMinY(frame) >= hostHeight - 0.5) {
        return CGRectMake(0.0, hostHeight + (CGRectGetMinY(frame) - hostHeight), CGRectGetWidth(host.bounds), height);
    }
    // Where the bar rests, per host height (each orientation): the first frame where it's fully on
    // screen, which is where YouTube puts it before any animation. Not the highest point it reaches
    // (YouTube's spring overshoots that coming back from the miniplayer) and not where it stops
    // (a pause mid-swipe would teach a spot near the bottom).
    NSMutableDictionary<NSNumber *, NSNumber *> *rests = objc_getAssociatedObject(bar, DNYTFloatingRestAssociation);
    if (![rests isKindOfClass:NSMutableDictionary.class]) {
        rests = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(bar, DNYTFloatingRestAssociation, rests, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSNumber *hostKey = @(round(hostHeight));
    const BOOL fullyShown = CGRectGetMaxY(frame) <= hostHeight + 0.5;
    if (rests[hostKey] == nil && fullyShown) {
        rests[hostKey] = @(CGRectGetMinY(frame));
        DNYTDebugLog(@"tabbar", @"floating bar rests at y=%.0f in a %.0fpt tall host", CGRectGetMinY(frame), hostHeight);
    }
    // Not learned yet (only seen partly off screen): assume it rests just above the bottom edge.
    const CGFloat restY = rests[hostKey] != nil ? rests[hostKey].doubleValue : hostHeight - CGRectGetHeight(frame);
    // Scaled so that when YouTube's bar is fully off screen (its top at the host's bottom), so is ours.
    // Never scaled up from a tiny distance: a wrong rest can't throw the bar across the screen.
    const CGFloat travel = MAX(hostHeight - restY, CGRectGetHeight(frame));
    const CGFloat offset = (CGRectGetMinY(frame) - restY) * height / travel;
    return CGRectMake(0.0, hostHeight - height + offset, CGRectGetWidth(host.bounds), height);
}

static void DNYTPivotSetFrame(UIView *receiver, SEL selector, CGRect frame) {
    frame = DNYTFloatingOwnGlassFrame(receiver, DNYTClassicOffFrame(receiver, frame));
    BOOL moved = !CGRectEqualToRect(receiver.frame, frame);
    ((void (*)(id, SEL, CGRect))DNYTPivotOriginal(receiver, OriginalPivotSetFrame))(receiver, selector, frame);
    if (moved && DNYTHasStripBeside(receiver)) [receiver setNeedsLayout];
}

static void DNYTPivotSetCenter(UIView *receiver, SEL selector, CGPoint center) {
    BOOL moved = !CGPointEqualToPoint(receiver.center, center);
    ((void (*)(id, SEL, CGPoint))DNYTPivotOriginal(receiver, OriginalPivotSetCenter))(receiver, selector, center);
    if (moved && DNYTHasStripBeside(receiver)) [receiver setNeedsLayout];
}


// The red dot on tabs with new content (like Subscriptions).
static IMP OriginalTabDotLayout;
static IMP OriginalTabDotSetHidden;

static BOOL DNYTTabDotsHidden(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Tabs.DotsHidden");
}

static void DNYTTabDotSetHidden(UIView *receiver, SEL selector, BOOL hidden) {
    if (OriginalTabDotSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalTabDotSetHidden)(receiver, selector,
                                                           hidden || DNYTTabDotsHidden());
    }
}

static void DNYTTabDotLayout(UIView *receiver, SEL selector) {
    if (OriginalTabDotLayout != NULL) ((void (*)(id, SEL))OriginalTabDotLayout)(receiver, selector);
    if (DNYTTabDotsHidden() && !receiver.hidden) receiver.hidden = YES;
}

// Off on 21.51+: YouTube always builds the floating bar (YTFloatingPivotBarView). The classic flat
// bar (YTPivotBarView) is still in the app with the same API, so Off has YouTube build that one.
static IMP DNYTOrigFloatingAllocWithZone;

static id DNYTFloatingAllocWithZone(id cls, SEL selector, struct _NSZone *zone) {
    Class classic = NSClassFromString(@"YTPivotBarView");
    if (classic != Nil && cls == DNYTFloatingPivotClass()) {
        DNYTDebugLog(@"tabbar", @"Off: building the classic bar");
        id bar = ((id (*)(id, SEL, struct _NSZone *))DNYTOrigFloatingAllocWithZone)(classic, selector, zone);
        if (bar != nil) objc_setAssociatedObject(bar, DNYTClassicForOffKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return bar;
    }
    return ((id (*)(id, SEL, struct _NSZone *))DNYTOrigFloatingAllocWithZone)(cls, selector, zone);
}

// What YouTube asks of the floating bar that the classic one doesn't have: answered with nothing
// (zero, nil, no-op) instead of crashing, and logged once each.
static IMP DNYTOrigClassicSignature;
static IMP DNYTOrigClassicForward;

static NSMethodSignature *DNYTClassicSignature(id self, SEL _cmd, SEL selector) {
    Class floating = DNYTFloatingPivotClass();
    if (floating != Nil && [floating instancesRespondToSelector:selector]) {
        return [floating instanceMethodSignatureForSelector:selector];
    }
    return ((NSMethodSignature *(*)(id, SEL, SEL))DNYTOrigClassicSignature)(self, _cmd, selector);
}

static void DNYTClassicForward(id self, SEL _cmd, NSInvocation *invocation) {
    Class floating = DNYTFloatingPivotClass();
    if (floating != Nil && [floating instancesRespondToSelector:invocation.selector]) {
        static NSMutableSet<NSString *> *logged;
        if (logged == nil) logged = [NSMutableSet set];
        NSString *name = NSStringFromSelector(invocation.selector);
        if (![logged containsObject:name]) {
            [logged addObject:name];
            DNYTDebugLog(@"tabbar", @"Off: classic bar skipped %@", name);
        }
        return;
    }
    ((void (*)(id, SEL, NSInvocation *))DNYTOrigClassicForward)(self, _cmd, invocation);
}

static void DNYTInstallClassicBarForOff(void) {
    // On the iPhone Duo the floating bar is YouTube's side column, left as YouTube draws it.
    if (DUOIsDuo()) return;
    if (DNYTTabBarGlassMode() != 3 || DNYTFloatingPivotClass() == Nil ||
        NSClassFromString(@"YTPivotBarView") == Nil) return;
    BOOL alloc = DNYTInstallClassHook(@"YTFloatingPivotBarView", @"allocWithZone:",
                                        (IMP)DNYTFloatingAllocWithZone, &DNYTOrigFloatingAllocWithZone);
    BOOL signature = DNYTInstallInstanceHook(@"YTPivotBarView", @"methodSignatureForSelector:",
                                               (IMP)DNYTClassicSignature, &DNYTOrigClassicSignature);
    BOOL forward = DNYTInstallInstanceHook(@"YTPivotBarView", @"forwardInvocation:",
                                             (IMP)DNYTClassicForward, &DNYTOrigClassicForward);
    DNYTDebugLog(@"tabbar", @"Off: classic bar hooks alloc=%d signature=%d forward=%d", alloc, signature, forward);
}

void DNYTInstallTabBarHooks(void) {
    DNYTInstallClassicBarForOff();
    DNYTInstallInstanceHook(@"YTAppReelWatchRootViewController", @"viewWillAppear:",
                              (IMP)DNYTReelRootWillAppear, &OriginalReelRootWillAppear);
    DNYTInstallInstanceHook(@"YTAppReelWatchRootViewController", @"viewDidDisappear:",
                              (IMP)DNYTReelRootDidDisappear, &OriginalReelRootDidDisappear);
    DNYTInstallInstanceHook(@"YTSlimStatusBarView", @"layoutSubviews",
                              (IMP)DNYTSlimStatusLayout, &OriginalSlimStatusLayout);
    DNYTInstallInstanceHook(@"YTSlimStatusBarView", @"didMoveToWindow",
                              (IMP)DNYTSlimStatusMoveToWindow, &OriginalSlimStatusMoveToWindow);
    DNYTInstallInstanceHook(@"YTPivotBarView", @"setFrame:",
                              (IMP)DNYTPivotSetFrame, &OriginalPivotSetFrame);
    DNYTInstallInstanceHook(@"YTPivotBarView", @"setCenter:",
                              (IMP)DNYTPivotSetCenter, &OriginalPivotSetCenter);
    DNYTRefreshTabTint();
    DNYTInstallClassHook(@"YTFloatingBarExperiment",
                           @"isIconsOnly",
                           (IMP)DNYTIsIconsOnly,
                           &OriginalIsIconsOnly);
    DNYTInstallInstanceHook(@"YTPivotBarItemView",
                              @"iconTintColorSelected",
                              (IMP)DNYTIconTintSelected,
                              &OriginalIconTintSelected);
    DNYTInstallInstanceHook(@"UILabel",
                              @"setTextColor:",
                              (IMP)DNYTPivotLabelSetTextColor,
                              &OriginalPivotLabelSetTextColor);
    DNYTInstallInstanceHook(@"UILabel",
                              @"setHidden:",
                              (IMP)DNYTPivotLabelSetHidden,
                              &OriginalPivotLabelSetHidden);
    DNYTInstallInstanceHook(@"UILabel",
                              @"setAlpha:",
                              (IMP)DNYTPivotLabelSetAlpha,
                              &OriginalPivotLabelSetAlpha);
    DNYTInstallInstanceHook(@"YTQTMButton",
                              @"layoutSubviews",
                              (IMP)DNYTPivotButtonLayout,
                              &OriginalPivotButtonLayout);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"setRenderer:",
                              (IMP)DNYTSetPivotRenderer,
                              &OriginalSetPivotRenderer);
    Method floatingSetter = class_getInstanceMethod(NSClassFromString(@"YTFloatingPivotBarView"),
                                                    @selector(setRenderer:));
    const char *floatingTypes = floatingSetter != NULL ? method_getTypeEncoding(floatingSetter) : NULL;
    BOOL floatingHooked = floatingTypes != NULL && strncmp(floatingTypes, "v24@0:8@16", 10) == 0 &&
        DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"setRenderer:",
                                  (IMP)DNYTSetPivotRenderer, &OriginalSetFloatingPivotRenderer);
    DNYTDownloadLog(@"tabbar", @"floating bar hook=%d types=%s", floatingHooked, floatingTypes ?: "-");
    DNYTInstallInstanceHook(@"YTPivotBarItemView",
                              @"layoutSubviews",
                              (IMP)DNYTPivotItemLayout,
                              &OriginalPivotItemLayout);
    DNYTInstallInstanceHook(@"YTPivotBarItemView",
                              @"setSelected:",
                              (IMP)DNYTPivotItemSetSelected,
                              &OriginalPivotItemSetSelected);
    DNYTInstallInstanceHook(@"YTPivotBarIndicatorView", @"layoutSubviews",
                              (IMP)DNYTTabDotLayout, &OriginalTabDotLayout);
    DNYTInstallInstanceHook(@"YTPivotBarIndicatorView", @"setHidden:",
                              (IMP)DNYTTabDotSetHidden, &OriginalTabDotSetHidden);
    DNYTInstallInstanceHook(@"YTPivotBarItemView",
                              @"traitCollectionDidChange:",
                              (IMP)DNYTPivotItemTraitChanged,
                              &OriginalPivotItemTraitChanged);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"layoutSubviews",
                              (IMP)DNYTPivotBarLayout,
                              &OriginalPivotBarLayout);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"pointInside:withEvent:",
                              (IMP)DNYTPivotBarPointInside,
                              &OriginalPivotBarPointInside);
    // Keep Tab Bar Visible works with any tab bar; the glass bar's Shrink uses it too.
    DNYTInstallInstanceHook(@"YTScrollableNavigationController",
                              @"hidePivotBarOnScroll",
                              (IMP)DNYTHidePivotBarOnScroll,
                              &OriginalHidePivotBarOnScroll);
    DNYTInstallInstanceHook(@"YTScrollableNavigationController",
                              @"updatePivotBarVisibilityForScrollView:contentOffsetY:isAtBottom:",
                              (IMP)DNYTUpdatePivotBarVisibility,
                              &OriginalUpdatePivotBarVisibility);
    if (DNYTTabBarOwnGlass() && DNYTLiquidGlassAvailable()) {
        DNYTInstallInstanceHook(@"UIScrollView",
                                  @"setContentOffset:",
                                  (IMP)DNYTScrollSetContentOffset,
                                  &OriginalScrollSetContentOffset);
        DNYTInstallInstanceHook(@"YTSearchResultsViewController",
                                  @"optOutOfFrostedPivotBar",
                                  (IMP)DNYTSearchOptOutFrostedPivot,
                                  &OriginalSearchOptOutFrostedPivot);
    }
    DNYTInstallInstanceHook(@"YTPivotBarViewController",
                              @"isFrostedPivotBarPermitted",
                              (IMP)DNYTFrostedPermitted,
                              &OriginalFrostedPermitted);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"hitTest:withEvent:",
                              (IMP)DNYTPivotBarHitTest,
                              &OriginalPivotBarHitTest);
    // The same hooks on the floating bar YouTube uses since 21.51. Not on the iPhone Duo, where the
    // floating bar is YouTube's side column (or the system tab bar mirrors it, DuoTabBar.mm).
    if (DNYTFloatingPivotClass() != Nil && !DUOIsDuo()) {
        BOOL floatingLayout = DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"layoutSubviews",
            (IMP)DNYTPivotBarLayout, &OriginalPivotBarLayoutFloating);
        BOOL floatingInside = DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"pointInside:withEvent:",
            (IMP)DNYTPivotBarPointInside, &OriginalPivotBarPointInsideFloating);
        BOOL floatingHit = DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"hitTest:withEvent:",
            (IMP)DNYTPivotBarHitTest, &OriginalPivotBarHitTestFloating);
        BOOL floatingFrame = DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"setFrame:",
            (IMP)DNYTPivotSetFrame, &OriginalPivotSetFrameFloating);
        BOOL floatingCenter = DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"setCenter:",
            (IMP)DNYTPivotSetCenter, &OriginalPivotSetCenterFloating);
        BOOL floatingStyle = DNYTMethodTypesMatch(DNYTFloatingPivotClass(), @"setBackgroundStyle:", NO, "v20") &&
            DNYTInstallInstanceHook(@"YTFloatingPivotBarView", @"setBackgroundStyle:",
                (IMP)DNYTPivotBarSetBackgroundStyle, &OriginalPivotBarSetBackgroundStyleFloating);
        DNYTDebugLog(@"tabbar", @"floating bar hooks layout=%d inside=%d hit=%d frame=%d center=%d style=%d",
                       floatingLayout, floatingInside, floatingHit, floatingFrame, floatingCenter, floatingStyle);
    }
    DNYTInstallInstanceHook(@"YTPivotBarViewController",
                              @"viewDidAppear:",
                              (IMP)DNYTPivotControllerAppear,
                              &OriginalPivotControllerAppear);
    DNYTInstallInstanceHook(@"YTAppPivotBarController",
                              @"setDefaultSelectedPivotIdentifier:",
                              (IMP)DNYTSetDefaultSelectedPivot,
                              &OriginalSetDefaultSelectedPivot);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"styleBackgroundColors",
                              (IMP)DNYTPivotBarStyleColors,
                              &OriginalPivotBarStyleColors);
    DNYTInstallInstanceHook(@"YTPivotBarView",
                              @"setBackgroundStyle:",
                              (IMP)DNYTPivotBarSetBackgroundStyle,
                              &OriginalPivotBarSetBackgroundStyle);
    DNYTInstallInstanceHook(@"YTAppViewController",
                              @"viewDidLoad",
                              (IMP)DNYTAppViewDidLoad,
                              &OriginalAppViewDidLoad);
    DNYTInstallInstanceHook(@"YTBrowseViewController",
                              @"viewDidLoad",
                              (IMP)DNYTBrowseViewDidLoad,
                              &OriginalBrowseViewDidLoad);
    DNYTInstallInstanceHook(@"YTBrowseResponseViewController",
                              @"viewDidLoad",
                              (IMP)DNYTBrowseResponseViewDidLoad,
                              &OriginalBrowseResponseViewDidLoad);
    DNYTInstallInstanceHook(@"YTWrapperFlatViewController",
                              @"viewDidLoad",
                              (IMP)DNYTWrapperViewDidLoad,
                              &OriginalWrapperViewDidLoad);
}
