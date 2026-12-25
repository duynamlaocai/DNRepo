#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdint.h>
#import <string.h>

static IMP OriginalShouldBlockUpgradeDialog;
static IMP OriginalAdShieldSignals;
static IMP OriginalAdShieldSignalsWithoutIDFA;
static IMP OriginalAdsDecorateContext;
static IMP OriginalAccountAdsDecorateContext;
static IMP OriginalPlayerAdsArray;
static IMP OriginalAdSlotsArray;
static IMP OriginalAdPlacementsArray;
static IMP OriginalAdBreakParams;
static IMP OriginalAdNextParams;
static IMP OriginalAdParams;
static IMP OriginalEnableSkippableAd;
static IMP OriginalMDXSessionImplAdPlaying;
static IMP OriginalIsPlayingAd;
static IMP OriginalIsPlayingAdSurvey;
static IMP OriginalIsPlayingAdIntro;
static IMP OriginalCreateAdsPlaybackCoordinator;
static IMP OriginalReelContentModel;
static IMP OriginalReelShouldDisplay;
static IMP OriginalCompanionAd;
static IMP OriginalHasCompanionAdRenderer;
static IMP OriginalHasAppPromoCompanionAdRenderer;
static IMP OriginalHasShoppingCompanionAdRenderer;
static const void *DNYTAdObjectAssociation = &DNYTAdObjectAssociation;
static const void *DNYTSectionContentsAssociation =
    &DNYTSectionContentsAssociation;
static const void *DNYTSectionContentCountAssociation =
    &DNYTSectionContentCountAssociation;
static IMP OriginalURLSessionTaskResume;

static const char * const DNYTAdMarkers[] = {
    "eml.ad",
    "eml_ad",
    "pagead/",
    "yt-ads-web-view-id",
    "compact_promoted",
    "grid_promoted",
    "promoted_sparkles",
    "promoted_discovery",
    "promoted_15_click",
    "promoted_native_text",
    ".promoted_video",
    "_promoted_video",
    "promoted_app_install",
    "promoted_text_banner",
    "shopping_ad_info_card",
    ".display_ad",
    "_display_ad",
    ".infeed_ad",
    "_infeed_ad",
    ".ad_slot",
    "_ad_slot",
    ".ad_badge",
    "_ad_badge",
    ".native_ad_badge",
    "_native_ad_badge",
    ".simple_ad_badge",
    "_simple_ad_badge",
    "YTIReelNonVideoAdsCustomData",
    "reelNonVideoAdsCustomData",
    "YTIReelNonVideoAdsCustomData_reelNonVideoAdsCustomData",
    "adsVideoWithContext",
    "ads_video_with_context",
    "shorts_ad",
    "shortsAd",
    "reel_ad",
    "reelAd"
};

typedef struct {
    int16_t next[128];
    int16_t fail;
    BOOL terminal;
} DNYTAdTrieNode;

static DNYTAdTrieNode DNYTAdTrie[512];
static int32_t DNYTAdTrieCount;

static void DNYTAdTrieReset(int32_t node) {
    for (NSUInteger byte = 0; byte < 128; byte++) {
        DNYTAdTrie[node].next[byte] = -1;
    }
    DNYTAdTrie[node].fail = 0;
    DNYTAdTrie[node].terminal = NO;
}

static void DNYTAdTrieInsert(const char *marker) {
    int32_t state = 0;
    for (const unsigned char *byte = (const unsigned char *)marker;
         *byte != '\0'; byte++) {
        if (*byte >= 128) return;
        if (DNYTAdTrie[state].next[*byte] < 0) {
            const int32_t capacity =
                (int32_t)(sizeof(DNYTAdTrie) / sizeof(DNYTAdTrie[0]));
            // Out of room: skip the rest of this marker instead of writing
            // past the table.
            if (DNYTAdTrieCount + 1 >= capacity) return;
            int32_t node = ++DNYTAdTrieCount;
            DNYTAdTrieReset(node);
            DNYTAdTrie[state].next[*byte] = (int16_t)node;
        }
        state = DNYTAdTrie[state].next[*byte];
    }
    DNYTAdTrie[state].terminal = YES;
}

static void DNYTAdTrieBuild(void) {
    DNYTAdTrieCount = 0;
    DNYTAdTrieReset(0);
    NSUInteger markerCount = sizeof(DNYTAdMarkers) / sizeof(DNYTAdMarkers[0]);
    for (NSUInteger marker = 0; marker < markerCount; marker++) {
        DNYTAdTrieInsert(DNYTAdMarkers[marker]);
    }

    int16_t queue[512];
    int32_t head = 0;
    int32_t tail = 0;
    for (NSUInteger byte = 0; byte < 128; byte++) {
        int16_t next = DNYTAdTrie[0].next[byte];
        if (next < 0) {
            DNYTAdTrie[0].next[byte] = 0;
        } else {
            queue[tail++] = next;
        }
    }
    while (head < tail) {
        int16_t state = queue[head++];
        int16_t failure = DNYTAdTrie[state].fail;
        DNYTAdTrie[state].terminal =
            DNYTAdTrie[state].terminal || DNYTAdTrie[failure].terminal;
        for (NSUInteger byte = 0; byte < 128; byte++) {
            int16_t next = DNYTAdTrie[state].next[byte];
            if (next < 0) {
                DNYTAdTrie[state].next[byte] =
                    DNYTAdTrie[failure].next[byte];
            } else {
                DNYTAdTrie[next].fail =
                    DNYTAdTrie[failure].next[byte];
                queue[tail++] = next;
            }
        }
    }
}

static BOOL DNYTAdBytes(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    int32_t state = 0;
    for (NSUInteger index = 0; index < length; index++) {
        uint8_t byte = bytes[index];
        if (byte >= 128) {
            state = 0;
            continue;
        }
        state = DNYTAdTrie[state].next[byte];
        if (DNYTAdTrie[state].terminal) return YES;
    }
    return NO;
}

static BOOL DNYTAdsHostMatches(NSString *host, NSString *suffix) {
    NSUInteger hostLength = host.length;
    NSUInteger suffixLength = suffix.length;
    if (hostLength < suffixLength) return NO;
    if (![host hasSuffix:suffix]) return NO;
    if (hostLength == suffixLength) return YES;
    return [host characterAtIndex:hostLength - suffixLength - 1] == '.';
}

static BOOL DNYTAdsHostIsBlocked(NSString *host) {
    if (host.length == 0) return NO;
    return DNYTAdsHostMatches(host, @"doubleclick.net") ||
        DNYTAdsHostMatches(host, @"googleadservices.com") ||
        DNYTAdsHostMatches(host, @"googlesyndication.com");
}

static BOOL DNYTAdsURLIsBlocked(NSURL *URL) {
    NSString *host = URL.host.lowercaseString;
    if (DNYTAdsHostIsBlocked(host)) return YES;
    if (DNYTAdsHostMatches(host, @"youtube.com") ||
        DNYTAdsHostMatches(host, @"google.com")) {
        NSString *path = URL.path.lowercaseString;
        return [path hasPrefix:@"/pagead/"] ||
            [path hasPrefix:@"/ads/"] ||
            [path hasPrefix:@"/api/stats/ads"];
    }
    return NO;
}

// AVFoundation download tasks (YouTube's offline downloads) throw on
// currentRequest, which crashed every launch while one was queued.
static NSURLRequest *DNYTTaskRequest(NSURLSessionTask *task) {
    static Class assetTask, aggregateTask;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        assetTask = NSClassFromString(@"AVAssetDownloadTask");
        aggregateTask = NSClassFromString(@"AVAggregateAssetDownloadTask");
    });
    if ((assetTask != Nil && [task isKindOfClass:assetTask]) ||
        (aggregateTask != Nil && [task isKindOfClass:aggregateTask])) return nil;
    @try {
        return task.currentRequest ?: task.originalRequest;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DNYTURLSessionTaskResume(NSURLSessionTask *task, SEL selector) {
    NSURLRequest *request = DNYTTaskRequest(task);
    if (DNYTShouldBlockPlaybackHeartbeat(request.URL) ||
        (DNYTFeatureEnabled(DNYTNoAdsKey) && DNYTAdsURLIsBlocked(request.URL))) {
        [task cancel];
        return;
    }
    if (OriginalURLSessionTaskResume != NULL) {
        ((void (*)(id, SEL))OriginalURLSessionTaskResume)(task, selector);
    }
}

static id DNYTCallObjectGetter(IMP implementation, id receiver, SEL selector) {
    return implementation == NULL
        ? nil
        : ((id (*)(id, SEL))implementation)(receiver, selector);
}

static BOOL DNYTCallBooleanGetter(IMP implementation, id receiver, SEL selector) {
    return implementation != NULL &&
        ((BOOL (*)(id, SEL))implementation)(receiver, selector);
}

static BOOL DNYTShouldBlockUpgradeDialog(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? YES
        : DNYTCallBooleanGetter(OriginalShouldBlockUpgradeDialog, receiver, selector);
}

static id DNYTEmptyDictionary(IMP original, id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? @{}
        : DNYTCallObjectGetter(original, receiver, selector);
}

static id DNYTAdShieldSignals(id receiver, SEL selector) {
    return DNYTEmptyDictionary(OriginalAdShieldSignals, receiver, selector);
}

static id DNYTAdShieldSignalsWithoutIDFA(id receiver, SEL selector) {
    return DNYTEmptyDictionary(OriginalAdShieldSignalsWithoutIDFA, receiver, selector);
}

static void DNYTAdsDecorateContext(id receiver, SEL selector, id context) {
    if (!DNYTFeatureEnabled(DNYTNoAdsKey) && OriginalAdsDecorateContext != NULL) {
        ((void (*)(id, SEL, id))OriginalAdsDecorateContext)(receiver, selector, context);
    }
}

static void DNYTAccountAdsDecorateContext(id receiver, SEL selector, id context) {
    if (!DNYTFeatureEnabled(DNYTNoAdsKey) &&
        OriginalAccountAdsDecorateContext != NULL) {
        ((void (*)(id, SEL, id))OriginalAccountAdsDecorateContext)(
            receiver,
            selector,
            context
        );
    }
}

static IMP OriginalAccountAdsDecorateService;
static IMP OriginalAdsDecorateService;

static void DNYTCallAdsDecorateService(IMP original,
                                         id receiver,
                                         SEL selector,
                                         id context,
                                         long long type) {
    if (!DNYTFeatureEnabled(DNYTNoAdsKey) && original != NULL) {
        ((void (*)(id, SEL, id, long long))original)(
            receiver,
            selector,
            context,
            type
        );
    }
}

static void DNYTAccountAdsDecorateService(id receiver,
                                            SEL selector,
                                            id context,
                                            long long type) {
    DNYTCallAdsDecorateService(OriginalAccountAdsDecorateService,
                                 receiver,
                                 selector,
                                 context,
                                 type);
}

static void DNYTAdsDecorateService(id receiver,
                                     SEL selector,
                                     id context,
                                     long long type) {
    DNYTCallAdsDecorateService(OriginalAdsDecorateService,
                                 receiver,
                                 selector,
                                 context,
                                 type);
}

static id DNYTPlayerAdsArray(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? [NSMutableArray array]
        : DNYTCallObjectGetter(OriginalPlayerAdsArray, receiver, selector);
}

static id DNYTAdSlotsArray(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? [NSMutableArray array]
        : DNYTCallObjectGetter(OriginalAdSlotsArray, receiver, selector);
}

static id DNYTAdPlacementsArray(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? [NSMutableArray array]
        : DNYTCallObjectGetter(OriginalAdPlacementsArray, receiver, selector);
}

static id DNYTNilParameter(IMP original, id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? nil
        : DNYTCallObjectGetter(original, receiver, selector);
}

static id DNYTAdBreakParams(id receiver, SEL selector) {
    return DNYTNilParameter(OriginalAdBreakParams, receiver, selector);
}

static id DNYTAdNextParams(id receiver, SEL selector) {
    return DNYTNilParameter(OriginalAdNextParams, receiver, selector);
}

static id DNYTAdParams(id receiver, SEL selector) {
    return DNYTNilParameter(OriginalAdParams, receiver, selector);
}

static BOOL DNYTEnableSkippableAd(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? YES
        : DNYTCallBooleanGetter(OriginalEnableSkippableAd, receiver, selector);
}

static void DNYTMDXSessionImplAdPlaying(id receiver,
                                          SEL selector,
                                          uintptr_t value) {
    if (!DNYTFeatureEnabled(DNYTNoAdsKey) &&
        OriginalMDXSessionImplAdPlaying != NULL) {
        ((void (*)(id, SEL, uintptr_t))OriginalMDXSessionImplAdPlaying)(
            receiver,
            selector,
            value
        );
    }
}

static BOOL DNYTNotPlayingAd(IMP original, id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? NO
        : DNYTCallBooleanGetter(original, receiver, selector);
}

static BOOL DNYTIsPlayingAd(id receiver, SEL selector) {
    return DNYTNotPlayingAd(OriginalIsPlayingAd, receiver, selector);
}

static BOOL DNYTIsPlayingAdSurvey(id receiver, SEL selector) {
    return DNYTNotPlayingAd(OriginalIsPlayingAdSurvey, receiver, selector);
}

static BOOL DNYTIsPlayingAdIntro(id receiver, SEL selector) {
    return DNYTNotPlayingAd(OriginalIsPlayingAdIntro, receiver, selector);
}

static id DNYTNoAdsPlaybackCoordinator(id receiver, SEL selector) {
    id coordinator = DNYTCallObjectGetter(
        OriginalCreateAdsPlaybackCoordinator,
        receiver,
        selector
    );
    return DNYTFeatureEnabled(DNYTNoAdsKey) ? nil : coordinator;
}

static id DNYTObjectValue(id object, NSString *selectorName) {
    if (object == nil) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL DNYTObjectHasAd(id object) {
    if (object == nil) return NO;
    NSNumber *cached = objc_getAssociatedObject(object, DNYTAdObjectAssociation);
    if (cached != nil) return cached.boolValue;
    SEL dataSelector = @selector(data);
    if (![object respondsToSelector:dataSelector]) return NO;
    id value = ((id (*)(id, SEL))objc_msgSend)(object, dataSelector);
    if (![value isKindOfClass:NSData.class]) return NO;
    BOOL ad = DNYTAdBytes(value);
    objc_setAssociatedObject(object, DNYTAdObjectAssociation, @(ad),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return ad;
}

static BOOL DNYTObjectBool(id object, NSString *selectorName) {
    if (object == nil) return NO;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return NO;
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL DNYTReelObjectLooksLikeAd(id object, NSUInteger depth) {
    if (object == nil || depth > 3) return NO;

    NSString *className = NSStringFromClass([object class]).lowercaseString;
    if ([className containsString:@"nonvideoad"] ||
        [className containsString:@"reelad"] ||
        [className containsString:@"adselection"] ||
        [className containsString:@"miniappad"]) {
        return YES;
    }

    for (NSString *selectorName in @[
        @"isAd", @"isAdVideo", @"isVideoAd", @"hasAdLoggingData"
    ]) {
        if (DNYTObjectBool(object, selectorName)) return YES;
    }

    SEL videoTypeSelector = NSSelectorFromString(@"videoType");
    if ([object respondsToSelector:videoTypeSelector]) {
        NSInteger videoType = ((NSInteger (*)(id, SEL))objc_msgSend)(
            object,
            videoTypeSelector
        );
        if (videoType == 3) return YES;
    }

    for (NSString *selectorName in @[
        @"adLoggingData",
        @"adSlotRenderer",
        @"reelNonVideoAdRenderer",
        @"nonVideoAdRenderer",
        @"sequenceItemAdSelectionRenderer"
    ]) {
        if (DNYTObjectValue(object, selectorName) != nil) return YES;
    }

    for (NSString *selectorName in @[
        @"reelModel", @"command", @"watchModel", @"parentWatchModel"
    ]) {
        id child = DNYTObjectValue(object, selectorName);
        if (child != object && DNYTReelObjectLooksLikeAd(child, depth + 1)) {
            return YES;
        }
    }
    return NO;
}

static BOOL DNYTReelShouldDisplay(id receiver, SEL selector) {
    BOOL shouldDisplay = OriginalReelShouldDisplay == NULL ||
        ((BOOL (*)(id, SEL))OriginalReelShouldDisplay)(receiver, selector);
    if (!shouldDisplay || !DNYTFeatureEnabled(DNYTNoAdsKey)) {
        return shouldDisplay;
    }
    if (DNYTObjectValue(receiver, @"nonVideoContentModel") != nil) {
        return NO;
    }
    return !DNYTReelObjectLooksLikeAd(receiver, 0);
}

static BOOL DNYTShortsAdBytes(NSData *data) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length;
    for (NSUInteger index = 0; index + 3 < length; index++) {
        if (bytes[index] != 0x82 || bytes[index + 1] != 0x01) continue;
        NSUInteger cursor = index + 2;
        NSUInteger size = 0;
        NSUInteger shift = 0;
        while (cursor < length && shift < 28) {
            uint8_t byte = bytes[cursor++];
            size |= (NSUInteger)(byte & 0x7f) << shift;
            if ((byte & 0x80) == 0) break;
            shift += 7;
        }
        if (size < 2 || cursor + size > length) continue;
        for (NSUInteger end = cursor + size; cursor + 1 < end; cursor++) {
            if (bytes[cursor] == 0x08 && bytes[cursor + 1] == 0x01) {
                return YES;
            }
        }
    }
    return NO;
}

static id DNYTReelContentModel(id receiver, SEL selector, id entry) {
    if (DNYTFeatureEnabled(DNYTNoAdsKey)) {
        NSData *data = ((id (*)(id, SEL))objc_msgSend)(entry, @selector(data));
        if (DNYTAdBytes(data) || DNYTShortsAdBytes(data)) {
            return nil;
        }
    }
    return ((id (*)(id, SEL, id))OriginalReelContentModel)(
        receiver,
        selector,
        entry
    );
}

// A feed section whose every item is an ad (or that is an ad itself).
BOOL DNYTSectionIsAllAds(id section) {
    if (section == nil || !DNYTFeatureEnabled(DNYTNoAdsKey)) return NO;
    SEL contentsSelector = @selector(contentsArray);
    NSArray *contents = [section respondsToSelector:contentsSelector]
        ? ((id (*)(id, SEL))objc_msgSend)(section, contentsSelector) : nil;
    if (![contents isKindOfClass:NSArray.class] || contents.count == 0) return DNYTObjectHasAd(section);
    for (id item in contents) {
        if (!DNYTObjectHasAd(item)) return NO;
    }
    return YES;
}

NSArray *DNYTFilterAdSections(NSArray *sections) {
    if (!DNYTFeatureEnabled(DNYTNoAdsKey) ||
        ![sections isKindOfClass:NSArray.class] || sections.count == 0) {
        return sections;
    }
    NSMutableIndexSet *drop = [NSMutableIndexSet indexSet];
    for (NSUInteger index = 0; index < sections.count; index++) {
        id section = sections[index];
        SEL contentsSelector = @selector(contentsArray);
        NSArray *contents = [section respondsToSelector:contentsSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(section, contentsSelector)
            : nil;
        if (![contents isKindOfClass:NSArray.class]) contents = nil;
        if (contents.count == 0) {
            if (DNYTObjectHasAd(section)) {
                [drop addIndex:index];
            }
            continue;
        }
        NSArray *processedContents = objc_getAssociatedObject(
            section, DNYTSectionContentsAssociation);
        NSNumber *processedCount = objc_getAssociatedObject(
            section, DNYTSectionContentCountAssociation);
        NSUInteger contentCount = contents.count;
        NSUInteger startIndex = 0;
        if (processedContents == contents && processedCount != nil) {
            NSUInteger previousCount = processedCount.unsignedIntegerValue;
            if (previousCount == contentCount) continue;
            if (previousCount < contentCount) startIndex = previousCount;
        }
        NSMutableIndexSet *contentDrop = nil;
        for (NSUInteger contentIndex = startIndex;
             contentIndex < contentCount; contentIndex++) {
            if (DNYTObjectHasAd(contents[contentIndex])) {
                if (contentDrop == nil) {
                    contentDrop = [NSMutableIndexSet indexSet];
                }
                [contentDrop addIndex:contentIndex];
            }
        }
        if (contentDrop.count != 0) {
            if (![contents isKindOfClass:NSMutableArray.class]) {
                if (contentDrop.count == contentCount) {
                    [drop addIndex:index];
                }
                objc_setAssociatedObject(section,
                                         DNYTSectionContentsAssociation,
                                         contents,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                objc_setAssociatedObject(section,
                                         DNYTSectionContentCountAssociation,
                                         @(contentCount),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                continue;
            }
            [(NSMutableArray *)contents removeObjectsAtIndexes:contentDrop];
        }
        objc_setAssociatedObject(section,
                                 DNYTSectionContentsAssociation,
                                 contents,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(section,
                                 DNYTSectionContentCountAssociation,
                                 @(contents.count),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (contents.count == 0) {
            [drop addIndex:index];
        }
    }
    if (drop.count == 0) {
        return sections;
    }
    NSMutableArray *filtered = [sections mutableCopy];
    [filtered removeObjectsAtIndexes:drop];
    return filtered;
}

static id DNYTNoCompanionAd(id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? nil
        : DNYTCallObjectGetter(OriginalCompanionAd, receiver, selector);
}

static BOOL DNYTNoCompanionFlag(IMP original, id receiver, SEL selector) {
    return DNYTFeatureEnabled(DNYTNoAdsKey)
        ? NO
        : DNYTCallBooleanGetter(original, receiver, selector);
}

static BOOL DNYTHasCompanionAdRenderer(id receiver, SEL selector) {
    return DNYTNoCompanionFlag(
        OriginalHasCompanionAdRenderer,
        receiver,
        selector
    );
}

static BOOL DNYTHasAppPromoCompanionAdRenderer(id receiver, SEL selector) {
    return DNYTNoCompanionFlag(
        OriginalHasAppPromoCompanionAdRenderer,
        receiver,
        selector
    );
}

static BOOL DNYTHasShoppingCompanionAdRenderer(id receiver, SEL selector) {
    return DNYTNoCompanionFlag(
        OriginalHasShoppingCompanionAdRenderer,
        receiver,
        selector
    );
}

static void DNYTInstallAdsDecorateServiceHook(NSString *className,
                                                IMP replacement,
                                                IMP *originalStorage) {
    Class cls = NSClassFromString(className);
    if (cls == Nil) return;

    Method method = class_getInstanceMethod(
        cls,
        NSSelectorFromString(@"decorateContext:serviceType:")
    );
    if (method == NULL) return;

    const char *types = method_getTypeEncoding(method);
    if (types == NULL || strcmp(types, "v32@0:8@16q24") != 0) {
        return;
    }

    DNYTInstallInstanceHook(className,
                              @"decorateContext:serviceType:",
                              replacement,
                              originalStorage);
}

void DNYTInstallAdsHooks(void) {
    DNYTAdTrieBuild();
    DNYTInstallInstanceHook(@"NSURLSessionTask",
                              @"resume",
                              (IMP)DNYTURLSessionTaskResume,
                              &OriginalURLSessionTaskResume);
    DNYTInstallInstanceHook(@"YTGlobalConfig",
                              @"shouldBlockUpgradeDialog",
                              (IMP)DNYTShouldBlockUpgradeDialog,
                              &OriginalShouldBlockUpgradeDialog);
    DNYTInstallClassHook(@"YTAdShieldUtils",
                           @"spamSignalsDictionary",
                           (IMP)DNYTAdShieldSignals,
                           &OriginalAdShieldSignals);
    DNYTInstallClassHook(@"YTAdShieldUtils",
                           @"spamSignalsDictionaryWithoutIDFA",
                           (IMP)DNYTAdShieldSignalsWithoutIDFA,
                           &OriginalAdShieldSignalsWithoutIDFA);
    DNYTInstallInstanceHook(@"YTAdsInnerTubeContextDecorator",
                              @"decorateContext:",
                              (IMP)DNYTAdsDecorateContext,
                              &OriginalAdsDecorateContext);
    // Renamed to ...Impl in YouTube 21.46.
    NSString *accountDecorator =
        NSClassFromString(@"YTAccountScopedAdsInnerTubeContextDecoratorImpl") != Nil
            ? @"YTAccountScopedAdsInnerTubeContextDecoratorImpl"
            : @"YTAccountScopedAdsInnerTubeContextDecorator";
    DNYTInstallInstanceHook(accountDecorator,
                              @"decorateContext:",
                              (IMP)DNYTAccountAdsDecorateContext,
                              &OriginalAccountAdsDecorateContext);
    DNYTInstallAdsDecorateServiceHook(
        accountDecorator,
        (IMP)DNYTAccountAdsDecorateService,
        &OriginalAccountAdsDecorateService
    );
    DNYTInstallAdsDecorateServiceHook(
        @"YTAdsInnerTubeContextDecoratorImpl",
        (IMP)DNYTAdsDecorateService,
        &OriginalAdsDecorateService
    );

    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"playerAdsArray",
                              (IMP)DNYTPlayerAdsArray,
                              &OriginalPlayerAdsArray);
    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"adSlotsArray",
                              (IMP)DNYTAdSlotsArray,
                              &OriginalAdSlotsArray);
    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"adPlacementsArray",
                              (IMP)DNYTAdPlacementsArray,
                              &OriginalAdPlacementsArray);
    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"adBreakParams",
                              (IMP)DNYTAdBreakParams,
                              &OriginalAdBreakParams);
    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"adNextParams",
                              (IMP)DNYTAdNextParams,
                              &OriginalAdNextParams);
    DNYTInstallInstanceHook(@"YTIPlayerResponse",
                              @"adParams",
                              (IMP)DNYTAdParams,
                              &OriginalAdParams);
    DNYTInstallInstanceHook(@"YTIClientMdxGlobalConfig",
                              @"enableSkippableAd",
                              (IMP)DNYTEnableSkippableAd,
                              &OriginalEnableSkippableAd);
    DNYTInstallInstanceHook(@"MDXSessionImpl",
                              @"adPlaying:",
                              (IMP)DNYTMDXSessionImplAdPlaying,
                              &OriginalMDXSessionImplAdPlaying);
    DNYTInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAd",
                              (IMP)DNYTIsPlayingAd,
                              &OriginalIsPlayingAd);
    DNYTInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAdSurvey",
                              (IMP)DNYTIsPlayingAdSurvey,
                              &OriginalIsPlayingAdSurvey);
    DNYTInstallInstanceHook(@"YTLocalPlaybackController",
                              @"isPlayingAdIntro",
                              (IMP)DNYTIsPlayingAdIntro,
                              &OriginalIsPlayingAdIntro);
    DNYTInstallInstanceHook(@"YTLocalPlaybackController",
                              @"createAdsPlaybackCoordinator",
                              (IMP)DNYTNoAdsPlaybackCoordinator,
                              &OriginalCreateAdsPlaybackCoordinator);
    DNYTInstallInstanceHook(@"YTReelDataSource",
                              @"makeContentModelForEntry:",
                              (IMP)DNYTReelContentModel,
                              &OriginalReelContentModel);
    DNYTInstallInstanceHook(@"YTReelContentModel",
                              @"shouldDisplay",
                              (IMP)DNYTReelShouldDisplay,
                              &OriginalReelShouldDisplay);
    DNYTInstallInstanceHook(@"YTIElementRenderer",
                              @"companionAd",
                              (IMP)DNYTNoCompanionAd,
                              &OriginalCompanionAd);
    DNYTInstallInstanceHook(@"YTIElementRenderer",
                              @"hasCompanionAdRenderer",
                              (IMP)DNYTHasCompanionAdRenderer,
                              &OriginalHasCompanionAdRenderer);
    DNYTInstallInstanceHook(@"YTIElementRenderer",
                              @"hasAppPromoCompanionAdRenderer",
                              (IMP)DNYTHasAppPromoCompanionAdRenderer,
                              &OriginalHasAppPromoCompanionAdRenderer);
    DNYTInstallInstanceHook(@"YTIElementRenderer",
                              @"hasShoppingCompanionAdRenderer",
                              (IMP)DNYTHasShoppingCompanionAdRenderer,
                              &OriginalHasShoppingCompanionAdRenderer);
}
