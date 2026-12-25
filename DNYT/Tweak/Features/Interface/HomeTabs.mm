#import "../Downloads/DownloadLog.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalBrowseLoadResponse;
static IMP OriginalBrowseLoadInitialResponse;

static BOOL DNYTHomeBool(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSInteger DNYTHomeInt(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? (NSInteger)((int (*)(id, SEL))objc_msgSend)(object, selector) : -1;
}

static id DNYTHomeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void DNYTHomeSetBool(id object, NSString *name, BOOL value) {
    SEL selector = NSSelectorFromString(name);
    if ([object respondsToSelector:selector]) ((void (*)(id, SEL, BOOL))objc_msgSend)(object, selector, value);
}

static IMP OriginalFoxScrollableTabs;
static IMP OriginalFoxCollapsingTabs;
static IMP OriginalFoxIosCollapsingTabs;

static BOOL DNYTFoxTabsSeen;

// Home and Subscriptions tabs at the top of Home, which sit where the filter
// chips used to be.
BOOL DNYTHomeTabsLayoutActive(void) {
    return DNYTFoxTabsSeen && !DNYTFeatureEnabled(@"DNYT.Preference.Feed.HomeTabsHidden");
}

static BOOL DNYTFoxFlag(IMP original, id receiver, SEL selector) {
    BOOL value = original != NULL && ((BOOL (*)(id, SEL))original)(receiver, selector);
    if (value) DNYTFoxTabsSeen = YES;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Feed.HomeTabsHidden")) return NO;
    return value;
}

static BOOL DNYTFoxScrollableTabs(id receiver, SEL selector) {
    return DNYTFoxFlag(OriginalFoxScrollableTabs, receiver, selector);
}

static BOOL DNYTFoxCollapsingTabs(id receiver, SEL selector) {
    return DNYTFoxFlag(OriginalFoxCollapsingTabs, receiver, selector);
}

static BOOL DNYTFoxIosCollapsingTabs(id receiver, SEL selector) {
    return DNYTFoxFlag(OriginalFoxIosCollapsingTabs, receiver, selector);
}

static NSString *DNYTHomeTabBrowseID(id tab) {
    id renderer = DNYTHomeObject(tab, @"tabRenderer");
    id endpoint = DNYTHomeObject(DNYTHomeObject(renderer, @"endpoint"), @"browseEndpoint");
    id browseID = DNYTHomeObject(endpoint, @"browseId");
    return [browseID isKindOfClass:NSString.class] ? browseID : nil;
}

static id DNYTHomeNew(NSString *name) {
    Class cls = NSClassFromString(name);
    return cls != Nil ? [cls new] : nil;
}

static void DNYTHomeSet(id object, NSString *name, id value) {
    SEL selector = NSSelectorFromString(name);
    if (object != nil && value != nil && [object respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(object, selector, value);
    }
}

static id DNYTHomeExtension(NSString *className, NSInteger field) {
    static NSMutableDictionary *cache;
    NSString *key = [NSString stringWithFormat:@"%@|%ld", className, (long)field];
    if (cache[key] != nil) return cache[key] == NSNull.null ? nil : cache[key];
    if (cache == nil) cache = [NSMutableDictionary dictionary];
    id result = nil;
    Class registryClass = NSClassFromString(@"GoogleGlobalExtensionRegistry");
    Class target = NSClassFromString(className);
    SEL registrySel = NSSelectorFromString(@"extensionRegistry");
    SEL lookup = NSSelectorFromString(@"extensionForDescriptor:fieldNumber:");
    if (registryClass != Nil && target != Nil && [registryClass respondsToSelector:registrySel] &&
        [target respondsToSelector:@selector(descriptor)]) {
        id registry = ((id (*)(id, SEL))objc_msgSend)(registryClass, registrySel);
        id descriptor = ((id (*)(id, SEL))objc_msgSend)(target, @selector(descriptor));
        if ([registry respondsToSelector:lookup]) {
            result = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(registry, lookup, descriptor, field);
        }
    }
    cache[key] = result ?: NSNull.null;
    return result;
}

static id DNYTHomeWrap(NSString *className, NSInteger field, id value) {
    id extension = DNYTHomeExtension(className, field);
    id wrapper = DNYTHomeNew(className);
    SEL setter = NSSelectorFromString(@"setExtension:value:");
    if (extension == nil || wrapper == nil || value == nil || ![wrapper respondsToSelector:setter]) return nil;
    ((void (*)(id, SEL, id, id))objc_msgSend)(wrapper, setter, extension, value);
    return wrapper;
}

static id DNYTHomeReloadData(id tab) {
    id list = DNYTHomeObject(DNYTHomeObject(DNYTHomeObject(tab, @"tabRenderer"), @"content"), @"sectionListRenderer");
    for (id continuation in DNYTHomeObject(list, @"continuationsArray")) {
        id data = DNYTHomeObject(continuation, @"reloadContinuationData");
        if ([DNYTHomeObject(data, @"continuation") length] != 0) return data;
    }
    return nil;
}

static id DNYTHomeReloadCommand(id data) {
    id endpoint = DNYTHomeNew(@"YTIBrowseSectionListReloadEndpoint");
    id continuations = DNYTHomeNew(@"YTIBrowseSectionListReloadSupportedContinuations");
    if (data == nil || endpoint == nil || continuations == nil) return nil;
    DNYTHomeSet(continuations, @"setReloadContinuationData:", data);
    DNYTHomeSet(endpoint, @"setContinuation:", continuations);
    return DNYTHomeWrap(@"YTICommand", 120837120, endpoint);
}

static id DNYTHomeChip(NSString *title, NSInteger icon, id command, BOOL selected) {
    id chip = DNYTHomeNew(@"YTIChipCloudChipRenderer");
    if (chip == nil) return nil;
    id style = DNYTHomeNew(@"YTIChipCloudChipStyle");
    id styleDescriptor = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"YTIChipCloudChipStyle"), @selector(descriptor));
    id field = ((id (*)(id, SEL, id))objc_msgSend)(styleDescriptor, NSSelectorFromString(@"fieldWithName:"), @"styleType");
    id enumDescriptor = DNYTHomeObject(field, @"enumDescriptor");
    int32_t value = 0;
    SEL lookup = NSSelectorFromString(@"getValue:forEnumTextFormatName:");
    if ([enumDescriptor respondsToSelector:lookup] &&
        ((BOOL (*)(id, SEL, int32_t *, id))objc_msgSend)(enumDescriptor, lookup, &value, @"STYLE_HOME_FILTER")) {
        ((void (*)(id, SEL, int))objc_msgSend)(style, NSSelectorFromString(@"setStyleType:"), value);
        DNYTHomeSet(chip, @"setStyle:", style);
    }
    if (title.length != 0) {
        Class formatted = NSClassFromString(@"YTIFormattedString");
        SEL make = NSSelectorFromString(@"formattedStringWithString:");
        if ([formatted respondsToSelector:make]) {
            DNYTHomeSet(chip, @"setText:", ((id (*)(id, SEL, id))objc_msgSend)(formatted, make, title));
        }
    }
    if (icon > 0) {
        id image = DNYTHomeNew(@"YTIIcon");
        ((void (*)(id, SEL, int))objc_msgSend)(image, NSSelectorFromString(@"setIconType:"), (int)icon);
        DNYTHomeSet(chip, @"setIcon:", image);
    }
    DNYTHomeSet(chip, @"setNavigationEndpoint:", command);
    DNYTHomeSetBool(chip, @"setIsSelected:", selected);
    return DNYTHomeWrap(@"YTIRenderer", 91394224, chip);
}

static void DNYTHomeBuildChips(NSArray *tabs, id home) {
    id list = DNYTHomeObject(DNYTHomeObject(DNYTHomeObject(home, @"tabRenderer"), @"content"), @"sectionListRenderer");
    if (list == nil) return;
    id header = DNYTHomeObject(list, @"header");
    if (DNYTHomeBool(list, @"hasHeader") && DNYTHomeBool(header, @"hasFeedFilterChipBarRenderer")) return;
    id bar = DNYTHomeNew(@"YTIFeedFilterChipBarRenderer");
    NSMutableArray *contents = DNYTHomeObject(bar, @"contentsArray");
    if (![contents isKindOfClass:NSMutableArray.class]) return;
    id homeReload = nil;
    for (id continuation in DNYTHomeObject(list, @"continuationsArray")) {
        id data = DNYTHomeObject(continuation, @"reloadContinuationData");
        if ([DNYTHomeObject(data, @"continuation") length] != 0) homeReload = data;
    }
    for (id tab in tabs) {
        if (tab == home) continue;
        id renderer = DNYTHomeObject(tab, @"tabRenderer");
        if (!DNYTHomeBool(renderer, @"unselectable")) continue;
        id command = DNYTHomeObject(renderer, @"endpoint");
        NSInteger icon = DNYTHomeInt(renderer, @"tabIcon");
        if (command == nil || icon <= 0) continue;
        id chip = DNYTHomeChip(nil, icon, command, NO);
        if (chip != nil) [contents addObject:chip];
        Class dividerClass = DNYTHomeObject(DNYTHomeExtension(@"YTIRenderer", 325920579), @"msgClass");
        id divider = dividerClass != Nil ? DNYTHomeWrap(@"YTIRenderer", 325920579, [dividerClass new]) : nil;
        if (divider != nil) [contents addObject:divider];
    }
    NSString *homeTitle = DNYTHomeObject(DNYTHomeObject(home, @"tabRenderer"), @"title");
    id all = DNYTHomeChip(homeTitle.length != 0 ? homeTitle : @"All", 0, DNYTHomeReloadCommand(homeReload), YES);
    if (all != nil) [contents addObject:all];
    for (id tab in tabs) {
        if (tab == home) continue;
        id renderer = DNYTHomeObject(tab, @"tabRenderer");
        NSString *title = DNYTHomeObject(renderer, @"title");
        if (title.length == 0 || DNYTHomeBool(renderer, @"unselectable")) continue;
        id command = DNYTHomeReloadCommand(DNYTHomeReloadData(tab)) ?: DNYTHomeObject(renderer, @"endpoint");
        id chip = DNYTHomeChip(title, 0, command, NO);
        if (chip != nil) [contents addObject:chip];
    }
    DNYTDownloadLog(@"home", @"redesign chips=%lu", (unsigned long)contents.count);
    if (contents.count < 2) return;
    DNYTHomeSet(bar, @"setOnFiltersCleared:", DNYTHomeReloadCommand(homeReload));
    id newHeader = header ?: DNYTHomeNew(@"YTISectionListHeaderSupportedRenderers");
    DNYTHomeSet(newHeader, @"setFeedFilterChipBarRenderer:", bar);
    DNYTHomeSet(list, @"setHeader:", newHeader);
}

// Notes when Home comes with its Home and Subscriptions tabs. YouTube can turn
// that layout on from the server without the flags above.
static void DNYTNoteHomeTabs(id single) {
    NSArray *tabs = DNYTHomeObject(single, @"tabsArray");
    if (![tabs isKindOfClass:NSArray.class] || tabs.count < 2) return;
    for (id tab in tabs) {
        NSString *browseID = DNYTHomeTabBrowseID(tab);
        if ([browseID isEqualToString:@"FEwhat_to_watch"] ||
            [browseID isEqualToString:@"FEsubscriptions"]) {
            if (!DNYTFoxTabsSeen) DNYTDebugLog(@"topics", @"home tabs layout seen");
            DNYTFoxTabsSeen = YES;
            return;
        }
    }
}

static void DNYTTrimHomeTabsInRenderer(id single) {
    DNYTNoteHomeTabs(single);
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Feed.HomeTabsHidden")) return;
    NSMutableArray *tabs = DNYTHomeObject(single, @"tabsArray");
    if (![tabs isKindOfClass:NSMutableArray.class] || tabs.count < 2) return;
    id home = nil;
    BOOL subscriptions = NO;
    for (id tab in tabs) {
        NSString *browseID = DNYTHomeTabBrowseID(tab);
        if (home == nil && [browseID isEqualToString:@"FEwhat_to_watch"]) home = tab;
        if ([browseID isEqualToString:@"FEsubscriptions"]) subscriptions = YES;
    }
    if (home == nil && subscriptions) home = tabs.firstObject;
    if (home == nil) return;
    DNYTHomeBuildChips([tabs copy], home);
    [tabs setArray:@[home]];
    DNYTHomeSetBool(single, @"setHideTabBar:", YES);
    DNYTHomeSetBool(single, @"setDisableTabSwiping:", YES);
    DNYTHomeSetBool(DNYTHomeObject(home, @"tabRenderer"), @"setHasPresentationStyle:", NO);
}

static void DNYTTrimHomeTabs(id response) {
    DNYTTrimHomeTabsInRenderer(DNYTHomeObject(DNYTHomeObject(response, @"contents"),
                                                  @"singleColumnBrowseResultsRenderer"));
}

static IMP OriginalTabsLoadModel;
static IMP OriginalTabsLoadModelReload;
static IMP OriginalTabsUpdateModel;

static void DNYTTabsLoadModel(id receiver, SEL selector, id model) {
    DNYTTrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id))OriginalTabsLoadModel)(receiver, selector, model);
}

static void DNYTTabsLoadModelReload(id receiver, SEL selector, id model, BOOL reload) {
    DNYTTrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id, BOOL))OriginalTabsLoadModelReload)(receiver, selector, model, reload);
}

static void DNYTTabsUpdateModel(id receiver, SEL selector, id model, BOOL isDefault, BOOL reload) {
    DNYTTrimHomeTabsInRenderer(model);
    ((void (*)(id, SEL, id, BOOL, BOOL))OriginalTabsUpdateModel)(receiver, selector, model, isDefault, reload);
}

static void DNYTBrowseLoadResponse(id receiver, SEL selector, id response) {
    DNYTTrimHomeTabs(response);
    ((void (*)(id, SEL, id))OriginalBrowseLoadResponse)(receiver, selector, response);
}

static void DNYTBrowseLoadInitialResponse(id receiver, SEL selector, id response) {
    DNYTTrimHomeTabs(response);
    ((void (*)(id, SEL, id))OriginalBrowseLoadInitialResponse)(receiver, selector, response);
}

// Report an older app version on Home requests so the server sends the
// layout from before the redesign.
static NSString * const DNYTHomeSpoofVersion = @"21.33.6";
static IMP OriginalBrowseRequestWrite;
static IMP OriginalBrowseRequestSize;

static BOOL DNYTIsHomeContinuation(NSString *token) {
    if (![token isKindOfClass:NSString.class] || token.length == 0) return NO;
    NSString *base64 = [[token stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
        stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    base64 = [base64 stringByRemovingPercentEncoding] ?: base64;
    while (base64.length % 4 != 0) base64 = [base64 stringByAppendingString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:base64
                                                        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSData *needle = [@"FEwhat_to_watch" dataUsingEncoding:NSUTF8StringEncoding];
    return data.length != 0 && [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}

static NSData *DNYTDecodeToken(NSString *token) {
    if (![token isKindOfClass:NSString.class] || token.length < 8) return nil;
    NSString *base64 = [[token stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
        stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    base64 = [base64 stringByRemovingPercentEncoding] ?: base64;
    while (base64.length % 4 != 0) base64 = [base64 stringByAppendingString:@"="];
    return [[NSData alloc] initWithBase64EncodedString:base64 options:NSDataBase64DecodingIgnoreUnknownCharacters];
}

// Tokens nest base64 inside base64, so look in each decoded layer.
static BOOL DNYTTokenMatches(NSString *token, NSInteger depth, BOOL (^test)(NSData *layer)) {
    NSData *data = DNYTDecodeToken(token);
    if (data.length == 0) return NO;
    if (test(data)) return YES;
    if (depth <= 0) return NO;
    const unsigned char *raw = (const unsigned char *)data.bytes;
    NSUInteger start = NSNotFound;
    for (NSUInteger i = 0; i <= data.length; i++) {
        unsigned char c = i < data.length ? raw[i] : 0;
        BOOL b64 = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || c == '+' || c == '/' || c == '=' || c == '%';
        if (b64 && start == NSNotFound) start = i;
        if (!b64 && start != NSNotFound) {
            // A run can start with a few protobuf bytes that look like
            // base64, so try each of the four alignments.
            for (NSUInteger skip = 0; skip < 4 && i - start - skip >= 12; skip++) {
                NSString *run = [[NSString alloc] initWithBytes:raw + start + skip length:i - start - skip
                                                       encoding:NSASCIIStringEncoding];
                if (DNYTTokenMatches(run, depth - 1, test)) return YES;
            }
            start = NSNotFound;
        }
    }
    return NO;
}

static BOOL DNYTDataHas(NSData *data, NSData *needle) {
    return [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}

// Home's Live tab or chip loads Home filtered to live streams. Remove Live
// Videos from Home leaves that page alone since the user asked for them.
// Tabs name the filter (ATTRIBUTE_FILTER_TYPE_LIVE); the older chips send
// filter type 4 in a small message (12 02 08 04 1a).
static BOOL DNYTHomeLiveFilterOn;

BOOL DNYTHomeLiveFilterActive(void) {
    return DNYTHomeLiveFilterOn;
}

static BOOL DNYTIsLiveFilterLayer(NSData *layer) {
    static NSData *name, *chip;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        name = [@"ATTRIBUTE_FILTER_TYPE_LIVE" dataUsingEncoding:NSUTF8StringEncoding];
        const unsigned char bytes[] = {0x12, 0x02, 0x08, 0x04, 0x1a};
        chip = [NSData dataWithBytes:bytes length:sizeof(bytes)];
    });
    return DNYTDataHas(layer, name) || DNYTDataHas(layer, chip);
}

static void DNYTTrackHomeFilter(id request, id browseID) {
    static NSData *home, *mini;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        home = [@"FEwhat_to_watch" dataUsingEncoding:NSUTF8StringEncoding];
        mini = [@"FEmini_feed_what_to_watch" dataUsingEncoding:NSUTF8StringEncoding];
    });
    NSString *params = DNYTHomeObject(request, @"params");
    NSString *continuation = DNYTHomeObject(request, @"continuation");
    BOOL homeRequest = [browseID isKindOfClass:NSString.class] &&
        ([browseID isEqualToString:@"FEwhat_to_watch"] || [browseID isEqualToString:@"FEmini_feed_what_to_watch"]);
    if (!homeRequest) {
        homeRequest = DNYTTokenMatches(continuation, 0, ^BOOL(NSData *layer) {
            return DNYTDataHas(layer, home) || DNYTDataHas(layer, mini);
        });
    }
    if (!homeRequest) return;
    BOOL (^isLive)(NSData *) = ^BOOL(NSData *layer) { return DNYTIsLiveFilterLayer(layer); };
    const BOOL live = DNYTTokenMatches(params, 2, isLive) || DNYTTokenMatches(continuation, 3, isLive);
    DNYTHomeLiveFilterOn = live;
}

static void DNYTSpoofHomeRequest(id request) {
    id browseID = DNYTHomeObject(request, @"browseId");
    DNYTTrackHomeFilter(request, browseID);
    BOOL home = [browseID isKindOfClass:NSString.class] && [browseID isEqualToString:@"FEwhat_to_watch"];
    if (!home && DNYTIsHomeContinuation(DNYTHomeObject(request, @"continuation"))) home = YES;
    if (!home) return;
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Feed.HomeTabsHidden")) return;
    id context = DNYTHomeObject(request, @"context");
    NSString *version = DNYTHomeObject(DNYTHomeObject(context, @"client"), @"clientVersion");
    if (context == nil || [version isEqualToString:DNYTHomeSpoofVersion]) return;
    id copy = [context copy];
    DNYTHomeSet(DNYTHomeObject(copy, @"client"), @"setClientVersion:", DNYTHomeSpoofVersion);
    DNYTHomeSet(request, @"setContext:", copy);
}

static size_t DNYTBrowseRequestSize(id receiver, SEL selector) {
    DNYTSpoofHomeRequest(receiver);
    return ((size_t (*)(id, SEL))OriginalBrowseRequestSize)(receiver, selector);
}

static void DNYTBrowseRequestWrite(id receiver, SEL selector, id stream) {
    DNYTSpoofHomeRequest(receiver);
    ((void (*)(id, SEL, id))OriginalBrowseRequestWrite)(receiver, selector, stream);
}

static IMP OriginalRequestSetHeader;
static IMP OriginalRequestSetBody;

static BOOL DNYTIsSpoofedHomeBody(NSData *body) {
    if (body.length == 0) return NO;
    NSData *needle = [DNYTHomeSpoofVersion dataUsingEncoding:NSUTF8StringEncoding];
    return [body rangeOfData:needle options:0 range:NSMakeRange(0, body.length)].location != NSNotFound;
}

// Keep the version header in line with the spoofed request body.
static void DNYTMatchVersionHeader(NSMutableURLRequest *request) {
    if (![request.URL.path containsString:@"/browse"] || !DNYTIsSpoofedHomeBody(request.HTTPBody)) return;
    NSString *current = [request valueForHTTPHeaderField:@"X-Youtube-Client-Version"];
    if (current == nil || [current isEqualToString:DNYTHomeSpoofVersion]) return;
    ((void (*)(id, SEL, id, id))OriginalRequestSetHeader)(request, @selector(setValue:forHTTPHeaderField:),
                                                         DNYTHomeSpoofVersion, @"X-Youtube-Client-Version");
}

static void DNYTRequestSetHeader(NSMutableURLRequest *receiver, SEL selector, NSString *value, NSString *field) {
    ((void (*)(id, SEL, id, id))OriginalRequestSetHeader)(receiver, selector, value, field);
    if (![field isKindOfClass:NSString.class] ||
        [field caseInsensitiveCompare:@"X-Youtube-Client-Version"] != NSOrderedSame) return;
    DNYTMatchVersionHeader(receiver);
}

static void DNYTRequestSetBody(NSMutableURLRequest *receiver, SEL selector, NSData *body) {
    ((void (*)(id, SEL, id))OriginalRequestSetBody)(receiver, selector, body);
    DNYTMatchVersionHeader(receiver);
}

__attribute__((constructor)) static void DNYTInstallHomeTabs(void) {
    DNYTInstallInstanceHook(@"NSMutableURLRequest", @"setValue:forHTTPHeaderField:",
                              (IMP)DNYTRequestSetHeader, &OriginalRequestSetHeader);
    DNYTInstallInstanceHook(@"NSMutableURLRequest", @"setHTTPBody:",
                              (IMP)DNYTRequestSetBody, &OriginalRequestSetBody);
    Class browseRequest = NSClassFromString(@"YTIBrowseRequest");
    SEL write = NSSelectorFromString(@"writeToCodedOutputStream:");
    Method inherited = class_getInstanceMethod(browseRequest, write);
    const char *writeTypes = inherited != NULL ? method_getTypeEncoding(inherited) : NULL;
    if (writeTypes != NULL && strncmp(writeTypes, "v24@0:8@16", 10) == 0) {
        OriginalBrowseRequestWrite = method_getImplementation(inherited);
        if (!class_addMethod(browseRequest, write, (IMP)DNYTBrowseRequestWrite, writeTypes)) {
            OriginalBrowseRequestWrite = method_setImplementation(
                class_getInstanceMethod(browseRequest, write), (IMP)DNYTBrowseRequestWrite);
        }
    }
    SEL size = NSSelectorFromString(@"serializedSize");
    Method sizeMethod = class_getInstanceMethod(browseRequest, size);
    const char *sizeTypes = sizeMethod != NULL ? method_getTypeEncoding(sizeMethod) : NULL;
    if (OriginalBrowseRequestWrite != NULL && sizeTypes != NULL && strncmp(sizeTypes, "Q16@0:8", 7) == 0) {
        OriginalBrowseRequestSize = method_getImplementation(sizeMethod);
        if (!class_addMethod(browseRequest, size, (IMP)DNYTBrowseRequestSize, sizeTypes)) {
            OriginalBrowseRequestSize = method_setImplementation(
                class_getInstanceMethod(browseRequest, size), (IMP)DNYTBrowseRequestSize);
        }
    }
    DNYTInstallInstanceHook(@"YTBrowseViewController", @"loadWithResponse:",
                              (IMP)DNYTBrowseLoadResponse, &OriginalBrowseLoadResponse);
    DNYTInstallInstanceHook(@"YTBrowseViewController", @"loadWithInitialResponse:",
                              (IMP)DNYTBrowseLoadInitialResponse, &OriginalBrowseLoadInitialResponse);
    DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosEnableScrollableTabsInFox",
                              (IMP)DNYTFoxScrollableTabs, &OriginalFoxScrollableTabs);
    DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientEnableCollapsingTabsAfterDwellInFox",
                              (IMP)DNYTFoxCollapsingTabs, &OriginalFoxCollapsingTabs);
    DNYTInstallInstanceHook(@"YTColdConfig", @"mainAppCoreClientIosEnableCollapsingTabsAfterDwellInFox",
                              (IMP)DNYTFoxIosCollapsingTabs, &OriginalFoxIosCollapsingTabs);
    DNYTInstallInstanceHook(@"YTTabsViewController", @"loadWithModel:",
                              (IMP)DNYTTabsLoadModel, &OriginalTabsLoadModel);
    DNYTInstallInstanceHook(@"YTTabsViewController", @"loadWithModel:reloadContentViewControllers:",
                              (IMP)DNYTTabsLoadModelReload, &OriginalTabsLoadModelReload);
    DNYTInstallInstanceHook(@"YTTabsViewController", @"updateWithModel:isDefaultModel:reloadContentViewControllers:",
                              (IMP)DNYTTabsUpdateModel, &OriginalTabsUpdateModel);
}
