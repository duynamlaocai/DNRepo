#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <CoreGraphics/CoreGraphics.h>

static IMP OriginalLegacyQuality;
static IMP OriginalSetUserSelectableFormats;
static IMP OriginalDidLoadContentPlaybackData;
static IMP OriginalQualityHandleTap;
static NSMutableDictionary<NSString *, NSValue *> *DNYTStreamingOriginals;
static const void *DNYTRedesignedQualityControllerKey =
    &DNYTRedesignedQualityControllerKey;

static NSString *DNYTStreamingKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP DNYTStreamingOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        IMP value = (IMP)[DNYTStreamingOriginals[
            DNYTStreamingKey(cls, selector)] pointerValue];
        if (value != NULL) {
            return value;
        }
    }
    return NULL;
}

static BOOL DNYTLegacyQuality(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.LegacyQualityMenu")) {
        return NO;
    }
    return OriginalLegacyQuality != NULL
        ? ((BOOL (*)(id, SEL))OriginalLegacyQuality)(receiver, selector)
        : NO;
}

static id DNYTValue(id object, NSString *key) {
    if (object == nil || key.length == 0) {
        return nil;
    }
    @try {
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSArray<NSString *> *DNYTQualityLabels(void) {
    return @[@"", @"2160p60", @"2160p", @"1440p60", @"1440p",
             @"1080p60", @"1080p", @"720p60", @"720p", @"480p",
             @"360p", @"240p", @"144p"];
}

// AirPlay video, AirPlay audio or a mirrored screen.
static BOOL DNYTExternalPlayback(void) {
    if (UIScreen.screens.count > 1) return YES;
    for (AVAudioSessionPortDescription *output in
         AVAudioSession.sharedInstance.currentRoute.outputs) {
        if ([output.portType isEqualToString:AVAudioSessionPortAirPlay]) return YES;
    }
    return NO;
}

static NSInteger DNYTQualityIndex(void) {
    SCNetworkReachabilityRef reachability =
        SCNetworkReachabilityCreateWithName(NULL, "youtube.com");
    SCNetworkReachabilityFlags flags = 0;
    BOOL hasFlags = reachability != NULL &&
        SCNetworkReachabilityGetFlags(reachability, &flags);
    if (reachability != NULL) {
        CFRelease(reachability);
    }
    BOOL onCellular = hasFlags &&
        (flags & kSCNetworkReachabilityFlagsIsWWAN) != 0;
    BOOL onWiFi = !onCellular;
    NSString *key = onWiFi ? @"DNYT.Preference.Playback.WiFiQuality" : @"DNYT.Preference.Playback.CellularQuality";
    NSInteger count = (NSInteger)DNYTQualityLabels().count;
    // Low Power Mode, then AirPlay, then the network. -1 (Off) falls through.
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if (NSProcessInfo.processInfo.lowPowerModeEnabled) {
        [keys addObject:@"DNYT.Preference.Playback.LowPowerQuality"];
    }
    if (DNYTExternalPlayback()) {
        [keys addObject:onWiFi ? @"DNYT.Preference.Playback.AirPlayWiFiQuality"
                               : @"DNYT.Preference.Playback.AirPlayCellularQuality"];
    }
    [keys addObject:key];
    for (NSString *candidate in keys) {
        id value = DNYTPreferenceObject(candidate);
        NSInteger index = [value respondsToSelector:@selector(integerValue)]
            ? [value integerValue] : (candidate == key ? 0 : -1);
        if (index < 0 && candidate != key) continue;
        return index >= 0 && index < count ? index : 0;
    }
    return 0;
}

static NSInteger DNYTResolution(NSString *label) {
    NSScanner *scanner = [NSScanner scannerWithString:label ?: @""];
    NSInteger value = 0;
    return [scanner scanInteger:&value] ? value : 0;
}

static NSString *DNYTTargetQualityLabel(NSArray *formats, NSString *target) {
    NSString *nearest = nil;
    NSInteger nearestDistance = NSIntegerMax;
    NSInteger targetResolution = DNYTResolution(target);
    for (id format in formats) {
        id value = DNYTValue(format, @"qualityLabel");
        if (![value isKindOfClass:NSString.class]) {
            continue;
        }
        NSString *label = value;
        if ([label isEqualToString:target]) {
            return label;
        }
        if ([label rangeOfString:@"Premium"
                         options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        NSInteger resolution = DNYTResolution(label);
        NSInteger distance = labs(resolution - targetResolution);
        if (resolution > 0 && distance < nearestDistance) {
            nearest = label;
            nearestDistance = distance;
        }
    }
    return nearest;
}

static __weak id DNYTQualityController;

static void DNYTApplyPreferredQuality(id controller) {
    NSInteger index = DNYTQualityIndex();
    if (index == 0) {
        return;
    }
    id activeVideo = DNYTValue(controller, @"activeVideo");
    id formats = DNYTValue(activeVideo, @"selectableVideoFormats");
    if (![formats isKindOfClass:NSArray.class] || [formats count] == 0) {
        return;
    }
    NSString *label = DNYTTargetQualityLabel(formats, DNYTQualityLabels()[index]);
    Class constraintClass = NSClassFromString(
        @"MLQuickMenuVideoQualitySettingFormatConstraint");
    SEL initializer = NSSelectorFromString(
        @"initWithVideoQualitySetting:formatSelectionReason:qualityLabel:");
    SEL setter = NSSelectorFromString(@"setVideoFormatConstraint:");
    if (label.length == 0 || constraintClass == Nil ||
        ![activeVideo respondsToSelector:setter]) {
        return;
    }
    id allocated = [constraintClass alloc];
    if (![allocated respondsToSelector:initializer]) {
        return;
    }
    id constraint = ((id (*)(id, SEL, NSInteger, NSInteger, id))objc_msgSend)(
        allocated, initializer, 3, 2, label);
    if (constraint != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(activeVideo, setter, constraint);
    }
}

BOOL DNYTPlayerIsShorts(id player) {
    SEL parentSelector = NSSelectorFromString(@"parentViewController");
    id current = player;
    for (NSUInteger depth = 0; current != nil && depth < 6; depth++) {
        NSString *name = NSStringFromClass(object_getClass(current));
        if ([name containsString:@"Reel"] || [name containsString:@"Shorts"]) {
            return YES;
        }
        if (![current respondsToSelector:parentSelector]) break;
        current = ((id (*)(id, SEL))objc_msgSend)(current, parentSelector);
    }
    return NO;
}

void DNYTPiPVideoLoaded(id player, id playbackData); // PiPControls.mm

static void DNYTDidLoadContentPlaybackData(id receiver,
                                              SEL selector,
                                              id playbackController,
                                              id playbackData) {
    if (OriginalDidLoadContentPlaybackData != NULL) {
        ((void (*)(id, SEL, id, id))OriginalDidLoadContentPlaybackData)(
            receiver, selector, playbackController, playbackData);
    }
    if (playbackData != nil) DNYTPiPVideoLoaded(receiver, playbackData);
    if (playbackController == nil || playbackData == nil ||
        DNYTQualityIndex() == 0) {
        return;
    }
    if (DNYTPlayerIsShorts(receiver)) {
        return;
    }
    DNYTQualityController = receiver;
    __weak id weakReceiver = receiver;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        DNYTApplyPreferredQuality(weakReceiver);
    });
}

// AirPlay or Low Power Mode changed during a video.
static void DNYTQualityScenarioChanged(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        static NSInteger lastIndex = -1;
        NSInteger index = DNYTQualityIndex();
        if (index == lastIndex) return;
        BOOL first = lastIndex == -1;
        lastIndex = index;
        id controller = DNYTQualityController;
        if (!first && index != 0 && controller != nil) DNYTApplyPreferredQuality(controller);
    });
}

static void DNYTObserveQualityScenario(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[AVAudioSessionRouteChangeNotification,
                                      UIScreenDidConnectNotification,
                                      UIScreenDidDisconnectNotification,
                                      NSProcessInfoPowerStateDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:nil
                        usingBlock:^(__unused NSNotification *note) {
            DNYTQualityScenarioChanged();
        }];
    }
    DNYTQualityScenarioChanged();
}




static IMP OriginalAVEligibleForHDR;
static IMP OriginalAVAvailableHDRModes;

static BOOL DNYTCallerIsYouTube(const void *address) {
    const struct mach_header *youtube = DNYTYouTubeBinary();
    Dl_info info;
    return address != NULL && youtube != NULL &&
        dladdr(address, &info) != 0 && info.dli_fbase == youtube;
}

static BOOL DNYTHDRSuppressed(const void *caller) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Playback.HDRDisabled")) return NO;
    return DNYTCallerIsYouTube(caller);
}

static BOOL DNYTAVEligibleForHDR(id receiver, SEL selector) {
    if (DNYTHDRSuppressed(__builtin_return_address(0))) return NO;
    return OriginalAVEligibleForHDR != NULL
        ? ((BOOL (*)(id, SEL))OriginalAVEligibleForHDR)(receiver, selector) : NO;
}

static NSInteger DNYTAVAvailableHDRModes(id receiver, SEL selector) {
    if (DNYTHDRSuppressed(__builtin_return_address(0))) return 0;
    return OriginalAVAvailableHDRModes != NULL
        ? ((NSInteger (*)(id, SEL))OriginalAVAvailableHDRModes)(receiver, selector) : 0;
}


static NSArray *DNYTFormatsWithoutPremium(NSArray *formats) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Playback.PremiumQualityHidden") ||
        ![formats isKindOfClass:NSArray.class]) {
        return formats;
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (id format in formats) {
        id label = DNYTValue(format, @"qualityLabel");
        if ([label isKindOfClass:NSString.class] &&
            [label rangeOfString:@"Premium"
                         options:NSCaseInsensitiveSearch].location != NSNotFound) {
            continue;
        }
        [kept addObject:format];
    }
    return kept.count != 0 ? kept : formats;
}

static IMP OriginalRedesignedSetFormats;

static void DNYTRedesignedSetFormats(id receiver, SEL selector, NSArray *formats) {
    NSArray *selected = DNYTFormatsWithoutPremium(formats);
    if (OriginalRedesignedSetFormats != NULL) {
        ((void (*)(id, SEL, id))OriginalRedesignedSetFormats)(receiver, selector,
                                                              selected);
    }
}

static void DNYTSetUserSelectableFormats(id receiver,
                                            SEL selector,
                                            NSArray *formats) {
    NSArray *selectedFormats = formats;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.LegacyQualityMenu")) {
        id redesigned = objc_getAssociatedObject(
            receiver, DNYTRedesignedQualityControllerKey);
        if (redesigned == nil) {
            Class controllerClass = NSClassFromString(
                @"YTVideoQualitySwitchRedesignedController");
            SEL initializer = NSSelectorFromString(
                @"initWithServiceRegistryScope:parentResponder:");
            // YouTube's init now reads from the scope and throws on nil,
            // freeing the object while unwinding, so only call it with a
            // real scope from the responder chain.
            id responder = DNYTValue(receiver, @"parentResponder");
            id scope = nil;
            SEL scopeSelector = NSSelectorFromString(@"serviceRegistryScope");
            SEL parentSelector = NSSelectorFromString(@"parentResponder");
            for (id node = responder; node != nil && scope == nil;) {
                if ([node respondsToSelector:scopeSelector]) {
                    scope = ((id (*)(id, SEL))objc_msgSend)(node, scopeSelector);
                }
                node = [node respondsToSelector:parentSelector]
                    ? ((id (*)(id, SEL))objc_msgSend)(node, parentSelector) : nil;
            }
            if (scope != nil && controllerClass != Nil &&
                [controllerClass instancesRespondToSelector:initializer]) {
                redesigned = ((id (*)(id, SEL, id, id))objc_msgSend)(
                    [controllerClass alloc], initializer, scope, responder);
                objc_setAssociatedObject(receiver,
                    DNYTRedesignedQualityControllerKey,
                    redesigned,
                    OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            DNYTDebugLog(@"quality", @"classic menu scope=%@ controller=%d",
                           scope != nil ? NSStringFromClass([scope class]) : @"none",
                           redesigned != nil);
        }
        id video = DNYTValue(receiver, @"_video");
        if (redesigned != nil && video != nil) {
            @try {
                [redesigned setValue:video forKey:@"_video"];
            } @catch (__unused NSException *exception) {
            }
        }
        SEL restrictSelector = NSSelectorFromString(@"addRestrictedFormats:");
        if ([redesigned respondsToSelector:restrictSelector]) {
            id restricted = ((id (*)(id, SEL, id))objc_msgSend)(
                redesigned, restrictSelector, formats);
            if ([restricted isKindOfClass:NSArray.class]) {
                selectedFormats = restricted;
            }
        }
    }
    selectedFormats = DNYTFormatsWithoutPremium(selectedFormats);
    if (OriginalSetUserSelectableFormats != NULL) {
        ((void (*)(id, SEL, id))OriginalSetUserSelectableFormats)(
            receiver, selector, selectedFormats);
    }
}

static void DNYTQualityHandleTap(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.LegacyQualityMenu")) {
        id controller = DNYTValue(receiver, @"_controller");
        id node = DNYTValue(controller, @"node");
        SEL identifierSelector = NSSelectorFromString(@"accessibilityIdentifier");
        SEL labelSelector = NSSelectorFromString(@"accessibilityLabel");
        NSString *identifier = [node respondsToSelector:identifierSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, identifierSelector) : nil;
        NSString *label = [node respondsToSelector:labelSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, labelSelector) : nil;
        NSRegularExpression *quality = [NSRegularExpression
            regularExpressionWithPattern:@"\\d+p" options:0 error:nil];
        BOOL qualityRow = [identifier hasPrefix:
            @"id.elements.components.overflow_menu_item_"] &&
            [label isKindOfClass:NSString.class] &&
            [quality firstMatchInString:label options:0
                range:NSMakeRange(0, label.length)] != nil;
        SEL closestSelector = NSSelectorFromString(@"closestViewController");
        id sheet = qualityRow && [node respondsToSelector:closestSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(node, closestSelector) : nil;
        Class sheetClass = NSClassFromString(@"YTActionSheetDialogViewController");
        Class bottomSheetClass = NSClassFromString(@"YTBottomSheetController");
        SEL parentSelector = NSSelectorFromString(@"parentViewController");
        id parent = [sheet respondsToSelector:parentSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(sheet, parentSelector) : nil;
        if (sheetClass != Nil && bottomSheetClass != Nil &&
            [sheet isKindOfClass:sheetClass] && [parent isKindOfClass:bottomSheetClass]) {
            id delegate = DNYTValue(sheet, @"delegate");
            id overlay = DNYTValue(delegate, @"parentResponder");
            Class overlayClass = NSClassFromString(
                @"YTMainAppVideoPlayerOverlayViewController");
            SEL qualitySelector = NSSelectorFromString(@"didPressVideoQuality:");
            if (overlayClass != Nil && [overlay isKindOfClass:overlayClass] &&
                [overlay respondsToSelector:qualitySelector]) {
                __weak id weakOverlay = overlay;
                SEL dismissSelector = NSSelectorFromString(
                    @"dismissViewControllerAnimated:completion:");
                void (^completion)(void) = ^{
                    id strongOverlay = weakOverlay;
                    if ([strongOverlay respondsToSelector:qualitySelector]) {
                        ((void (*)(id, SEL, id))objc_msgSend)(
                            strongOverlay, qualitySelector, nil);
                    }
                };
                ((void (*)(id, SEL, BOOL, id))objc_msgSend)(
                    overlay, dismissSelector, YES, completion);
                return;
            }
        }
    }
    if (OriginalQualityHandleTap != NULL) {
        ((void (*)(id, SEL))OriginalQualityHandleTap)(receiver, selector);
    }
}

static BOOL DNYTAutoplayIsQueueConfig(id receiver) {
    NSString *name = NSStringFromClass(object_getClass(receiver));
    return [name containsString:@"QueueConfig"] ||
        [name containsString:@"GaplessPlaybackCoordinator"];
}

static BOOL DNYTAutoplayValue(id receiver, SEL selector) {
    const BOOL disabled =
        DNYTFeatureEnabled(@"DNYT.Preference.Playback.AutoplayDisabled");
    BOOL result;
    if (disabled) {
        result = NO;
    } else if (DNYTQueueHasItems() && DNYTQueueOwnsCurrentVideo() &&
               !DNYTAutoplayIsQueueConfig(receiver)) {
        result = NO;
    } else {
        IMP original = DNYTStreamingOriginal(receiver, selector);
        result = original != NULL
            ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
    }

    return result;
}

static void DNYTAutoplaySetter(id receiver, SEL selector, BOOL enabled) {
    IMP original = DNYTStreamingOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, BOOL))original)(
            receiver,
            selector,
            DNYTFeatureEnabled(@"DNYT.Preference.Playback.AutoplayDisabled") ? NO : enabled
        );
    }
}

static BOOL DNYTCellularQualityValue(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.HDOnCellular")) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        BOOL limiter = [name containsString:@"limit"] ||
            [name containsString:@"restrict"] ||
            [name containsString:@"datasaver"] ||
            [name containsString:@"data_saver"];
        return !limiter;
    }
    IMP original = DNYTStreamingOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

// YouTube's player config can carry hlsProxyConfig.condensedURLPrefix. When it
// does, the app adds cnd=<prefix> to every HLS media playlist request and gets
// back a condensed playlist whose segments are mlhls:// URLs. Each segment then
// goes receiver -> app -> redirect to googlevideo. Apple receivers follow that
// redirect. Roku's AirPlay receiver asks for the same segment again and again
// and never starts. With no prefix the app does not send cnd= and the playlist
// has plain https segment URLs.
static NSString *const DNYTAirPlayRokuFixKey = @"DNYT.Preference.Playback.AirPlayRokuFix";
static IMP OriginalCondensedURLPrefix;

static id DNYTCondensedURLPrefix(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTAirPlayRokuFixKey)) return nil;
    return OriginalCondensedURLPrefix != NULL
        ? ((id (*)(id, SEL))OriginalCondensedURLPrefix)(receiver, selector)
        : nil;
}

static IMP OriginalHasCondensedURLPrefix;

static BOOL DNYTHasCondensedURLPrefix(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTAirPlayRokuFixKey)) return NO;
    return OriginalHasCondensedURLPrefix != NULL
        ? ((BOOL (*)(id, SEL))OriginalHasCondensedURLPrefix)(receiver, selector)
        : NO;
}

static void DNYTStoreStreamingOriginal(NSString *className,
                                         NSString *selectorName,
                                         IMP original) {
    if (original == NULL) {
        return;
    }
    Class cls = NSClassFromString(className);
    if (cls != Nil) {
        DNYTStreamingOriginals[DNYTStreamingKey(cls,
            NSSelectorFromString(selectorName))] =
            [NSValue valueWithPointer:(const void *)original];
    }
}

static BOOL DNYTInstallBoolGetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 2) {
        return NO;
    }
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'B' && type[0] != 'c') {
        return NO;
    }
    IMP original = NULL;
    if (!DNYTInstallInstanceHook(className, selectorName, replacement, &original)) {
        return NO;
    }
    DNYTStoreStreamingOriginal(className, selectorName, original);
    return YES;
}

static BOOL DNYTInstallBoolSetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return NO;
    }
    IMP original = NULL;
    if (!DNYTInstallInstanceHook(className, selectorName, replacement, &original)) {
        return NO;
    }
    DNYTStoreStreamingOriginal(className, selectorName, original);
    return YES;
}

void DNYTInstallStreamingHooks(void) {
    if (DNYTStreamingOriginals == nil) {
        DNYTStreamingOriginals = [NSMutableDictionary dictionary];
    }
    DNYTInstallClassHook(@"AVPlayer", @"eligibleForHDRPlayback",
                           (IMP)DNYTAVEligibleForHDR, &OriginalAVEligibleForHDR);
    DNYTInstallClassHook(@"AVPlayer", @"availableHDRModes",
                           (IMP)DNYTAVAvailableHDRModes, &OriginalAVAvailableHDRModes);
    DNYTInstallInstanceHook(
        @"YTVideoQualitySwitchRedesignedController", @"setUserSelectableFormats:",
        (IMP)DNYTRedesignedSetFormats, &OriginalRedesignedSetFormats);
    DNYTInstallInstanceHook(@"YTIHlsProxyConfig", @"condensedURLPrefix",
                              (IMP)DNYTCondensedURLPrefix, &OriginalCondensedURLPrefix);
    DNYTInstallInstanceHook(@"YTIHlsProxyConfig", @"hasCondensedURLPrefix",
                              (IMP)DNYTHasCondensedURLPrefix, &OriginalHasCondensedURLPrefix);

    Class qualityClass = NSClassFromString(@"YTIMediaQualitySettingsHotConfig");
    Method qualityMethod = qualityClass == Nil ? NULL : class_getInstanceMethod(
        qualityClass,
        NSSelectorFromString(@"enableQuickMenuVideoQualitySettings")
    );
    if (qualityMethod != NULL) {
        DNYTInstallInstanceHook(@"YTIMediaQualitySettingsHotConfig",
                                  @"enableQuickMenuVideoQualitySettings",
                                  (IMP)DNYTLegacyQuality,
                                  &OriginalLegacyQuality);
    } else {
        DNYTAddInstanceMethod(@"YTIMediaQualitySettingsHotConfig",
                                @"enableQuickMenuVideoQualitySettings",
                                (IMP)DNYTLegacyQuality,
                                "B@:");
    }

    DNYTInstallInstanceHook(@"YTVideoQualitySwitchOriginalController",
                              @"setUserSelectableFormats:",
                              (IMP)DNYTSetUserSelectableFormats,
                              &OriginalSetUserSelectableFormats);
    DNYTInstallInstanceHook(@"YTPlayerViewController",
                              @"playbackController:didLoadContentPlaybackData:",
                              (IMP)DNYTDidLoadContentPlaybackData,
                              &OriginalDidLoadContentPlaybackData);
    DNYTObserveQualityScenario();
    DNYTInstallInstanceHook(@"ELMTouchCommandPropertiesHandler",
                              @"handleTap",
                              (IMP)DNYTQualityHandleTap,
                              &OriginalQualityHandleTap);

    NSArray<NSString *> *autoplayClasses = @[
        @"YTDefaultQueueConfig",
        @"YTGaplessPlaybackCoordinator",
        @"YTAdsControlFlowPlaybackCoordinator",
        @"YTSettings",
        @"YTSettingsImpl",
        @"YTUserDefaults",
        @"YTAutonavEndscreenController",
        @"YTMainAppVideoPlayerOverlayViewController",
        @"YTOverflowMenuView",
        @"YTOverflowMenuViewController",
        @"YTWatchFloatingMiniplayerViewController",
        @"YTWatchMiniBarViewController",
        @"YTAutoplayAutonavWatchFeedLayoutController",
        @"YTAutoplayAutonavController",
        @"YTAutonavController",
        @"YTLocalPlaybackController",
        @"YTPlayerViewController"
    ];
    NSArray<NSString *> *autoplayGetters = @[
        @"isAutonavEnabled",
        @"autonavEnabled",
        @"isAutoplayEnabled",
        @"autoplayEnabled",
        @"isAutoplayEnabledForContent",
        @"shouldAutoplay",
        @"shouldStartAutoplay"
    ];
    NSArray<NSString *> *autoplaySetters = @[
        @"setAutonavEnabled:",
        @"setAutoplayEnabled:",
        @"setIsAutoplayEnabled:"
    ];
    NSUInteger autoplayBound = 0;
    for (NSString *className in autoplayClasses) {
        if (NSClassFromString(className) == Nil) continue;
        for (NSString *selectorName in autoplayGetters) {
            if (DNYTInstallBoolGetter(className, selectorName,
                                        (IMP)DNYTAutoplayValue)) {
                autoplayBound++;
            }
        }
        for (NSString *selectorName in autoplaySetters) {
            if (DNYTInstallBoolSetter(className, selectorName,
                                        (IMP)DNYTAutoplaySetter)) {
                autoplayBound++;
            }
        }
    }
    DNYTDownloadLog(@"autoplay", @"bound %lu hooks",
                      (unsigned long)autoplayBound);

    NSArray<NSString *> *qualityClasses = @[
        @"YTUserDefaults",
        @"YTPlaybackConfig",
        @"YTIPlayerConfig",
        @"YTIMediaQualitySettingsHotConfig"
    ];
    NSArray<NSString *> *qualitySelectors = @[
        @"isHDOnCellularEnabled",
        @"allowHDOnCellular",
        @"allowsHDOnCellular",
        @"isHighDefinitionOnCellularEnabled",
        @"shouldLimitVideoQualityOnCellular",
        @"isDataSaverEnabled"
    ];
    for (NSString *className in qualityClasses) {
        for (NSString *selectorName in qualitySelectors) {
            DNYTInstallBoolGetter(className,
                                    selectorName,
                                    (IMP)DNYTCellularQualityValue);
        }
    }
}
