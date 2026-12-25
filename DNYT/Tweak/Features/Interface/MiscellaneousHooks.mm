#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <mach-o/loader.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdlib.h>

static IMP OriginalAddInteraction;
static IMP OriginalSemanticContent;
static IMP OriginalSetSemanticContent;
static IMP OriginalCaptionControllerAlloc;
static NSMutableDictionary<NSString *, NSValue *> *DNYTMiscOriginals;
static const void *DNYTCaptionTracksAssociation =
    &DNYTCaptionTracksAssociation;
static const void *DNYTLastCaptionTrackAssociation =
    &DNYTLastCaptionTrackAssociation;
static const void *DNYTAppliedCaptionAssociation =
    &DNYTAppliedCaptionAssociation;
static NSHashTable *DNYTCaptionControllers;

static NSString *DNYTCaptionTrackKey(id track) {
    if (track == nil) {
        return nil;
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in @[@"languageCode", @"displayName", @"vssId",
                             @"kind"]) {
        @try {
            id value = [track valueForKey:key];
            if (value != nil) {
                [parts addObject:[value description]];
            }
        } @catch (__unused NSException *exception) {
        }
    }
    return parts.count != 0 ? [parts componentsJoinedByString:@"|"] :
        [NSString stringWithFormat:@"%p", (__bridge void *)track];
}

static BOOL DNYTCaptionRequestReceiver(id receiver, SEL selector) {
    NSString *className = NSStringFromClass([receiver class]).lowercaseString;
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    return [className containsString:@"request"] ||
        [className containsString:@"params"] ||
        [className containsString:@"config"] ||
        [name containsString:@"requested"] ||
        [name containsString:@"devicecaptions"] ||
        [name containsString:@"persistence"] ||
        [name containsString:@"respectdevice"] ||
        [name containsString:@"hiddenonstart"];
}

static NSString *DNYTMiscKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP DNYTMiscOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        IMP original = (IMP)[DNYTMiscOriginals[
            DNYTMiscKey(cls, selector)] pointerValue];
        if (original != NULL) {
            return original;
        }
    }
    return NULL;
}

static BOOL DNYTMiniPlayerEnabled(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Playback.KidsMiniPlayer");
}

static NSString *const DNYTLayoutIdiomKey = @"DNYT.Preference.App.LayoutIdiom";

static BOOL DNYTIdiomForced;
static UIUserInterfaceIdiom DNYTForcedIdiom;
static UIUserInterfaceIdiom DNYTRealIdiom;
static IMP OriginalDeviceIdiom;

typedef struct {
    uintptr_t start;
    uintptr_t end;
} DNYTTextRange;

static DNYTTextRange DNYTIdiomRanges[2];
static NSUInteger DNYTIdiomRangeCount;

static void DNYTAddTextRange(const struct mach_header *header) {
    if (header == NULL || DNYTIdiomRangeCount >= 2) return;
    unsigned long size = 0;
    const uint8_t *text = getsectiondata(
        (const struct mach_header_64 *)header, "__TEXT", "__text", &size);
    if (text == NULL || size == 0) return;
    DNYTIdiomRanges[DNYTIdiomRangeCount].start = (uintptr_t)text;
    DNYTIdiomRanges[DNYTIdiomRangeCount].end = (uintptr_t)text + size;
    DNYTIdiomRangeCount++;
}

static void DNYTComputeIdiomRanges(void) {
    DNYTAddTextRange(DNYTYouTubeBinary());
    Dl_info info;
    if (dladdr((const void *)&DNYTComputeIdiomRanges, &info) != 0) {
        DNYTAddTextRange((const struct mach_header *)info.dli_fbase);
    }
}

static inline BOOL DNYTCallerIsApp(uintptr_t caller) {
    for (NSUInteger index = 0; index < DNYTIdiomRangeCount; index++) {
        if (caller >= DNYTIdiomRanges[index].start &&
            caller < DNYTIdiomRanges[index].end) {
            return YES;
        }
    }
    return NO;
}

NSInteger DNYTRealUserInterfaceIdiom(void) {
    if (DNYTIdiomForced) {
        return (NSInteger)DNYTRealIdiom;
    }
    return (NSInteger)UIDevice.currentDevice.userInterfaceIdiom;
}

static UIUserInterfaceIdiom DNYTUserInterfaceIdiom(id receiver, SEL selector) {
    if (DNYTIdiomForced &&
        DNYTCallerIsApp((uintptr_t)__builtin_return_address(0))) {
        return DNYTForcedIdiom;
    }
    return OriginalDeviceIdiom != NULL
        ? ((UIUserInterfaceIdiom (*)(id, SEL))OriginalDeviceIdiom)(receiver,
                                                                   selector)
        : DNYTRealIdiom;
}

static void DNYTResolveForcedIdiom(void) {
    UIUserInterfaceIdiom actual = UIDevice.currentDevice.userInterfaceIdiom;
    id stored = DNYTPreferenceObject(DNYTLayoutIdiomKey);
    NSInteger choice = [stored respondsToSelector:@selector(integerValue)]
        ? [stored integerValue] : 0;
    if (choice == 0 &&
        DNYTFeatureEnabled(@"DNYT.Preference.App.iPadLayout")) {
        choice = 2;
    }
    UIUserInterfaceIdiom desired;
    if (choice == 1) {
        desired = UIUserInterfaceIdiomPhone;
    } else if (choice == 2) {
        desired = UIUserInterfaceIdiomPad;
    } else {
        return;
    }
    if (desired == actual) return;
    DNYTRealIdiom = actual;
    DNYTForcedIdiom = desired;
    DNYTIdiomForced = YES;
}

static BOOL DNYTForcedIsIPad(__unused id receiver, __unused SEL selector) {
    return DNYTForcedIdiom == UIUserInterfaceIdiomPad;
}

static void DNYTAddInteraction(UIView *receiver, SEL selector, id interaction) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.App.DragDropDisabled") &&
        ([interaction isKindOfClass:UIDragInteraction.class] ||
         [interaction isKindOfClass:UIDropInteraction.class])) {
        return;
    }
    if (OriginalAddInteraction != NULL) {
        ((void (*)(id, SEL, id))OriginalAddInteraction)(receiver, selector, interaction);
    }
}

static UISemanticContentAttribute DNYTSemanticContent(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.App.RTLDisabled")) {
        return UISemanticContentAttributeForceLeftToRight;
    }
    return OriginalSemanticContent != NULL
        ? ((UISemanticContentAttribute (*)(id, SEL))OriginalSemanticContent)(receiver, selector)
        : UISemanticContentAttributeUnspecified;
}

static void DNYTSetSemanticContent(id receiver,
                                     SEL selector,
                                     UISemanticContentAttribute value) {
    if (OriginalSetSemanticContent != NULL) {
        ((void (*)(id, SEL, UISemanticContentAttribute))OriginalSetSemanticContent)(
            receiver,
            selector,
            DNYTFeatureEnabled(@"DNYT.Preference.App.RTLDisabled")
                ? UISemanticContentAttributeForceLeftToRight
                : value
        );
    }
}

static BOOL DNYTMiniPlayerValue(id receiver, SEL selector) {
    if (DNYTMiniPlayerEnabled()) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        return !([name containsString:@"disable"] ||
                 [name containsString:@"unavailable"] ||
                 [name containsString:@"blocked"] ||
                 [name containsString:@"prevent"] ||
                 [name containsString:@"hide"] ||
                 [name containsString:@"onlywhenplaying"]);
    }
    IMP original = DNYTMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static BOOL DNYTMiniPlayerPauseOnlyValue(id receiver, SEL selector) {
    if (DNYTMiniPlayerEnabled()) {
        return NO;
    }
    IMP original = DNYTMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static BOOL DNYTAgeValue(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Content.AgeGateBypass")) {
        NSString *name = NSStringFromSelector(selector).lowercaseString;
        return [name containsString:@"verified"] ||
            [name containsString:@"allowed"];
    }
    IMP original = DNYTMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

NSInteger DNYTCaptionsMode(void) {
    if (!DNYTMasterEnabled()) return 0;
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"DNYT.Preference.Playback.CaptionsMode"];
    if ([stored respondsToSelector:@selector(integerValue)]) return MAX(0, MIN(2, [stored integerValue]));
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.CaptionsDisabled")) return 2;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.CaptionsAlwaysOn")) return 1;
    return 0;
}

static BOOL DNYTCaptionValue(id receiver, SEL selector) {
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    BOOL negative = [name containsString:@"disabled"] ||
        [name containsString:@"hidden"];
    if ((DNYTCaptionsMode() == 2) && DNYTCaptionRequestReceiver(receiver, selector)) {
        return negative;
    }
    if ((DNYTCaptionsMode() == 1)) {
        if (!DNYTCaptionRequestReceiver(receiver, selector)) {
            IMP original = DNYTMiscOriginal(receiver, selector);
            return original != NULL
                ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
        }
        if ([name containsString:@"respectdevicecaption"] ||
            [name containsString:@"hiddenonstart"]) {
            return NO;
        }
        return !negative;
    }
    IMP original = DNYTMiscOriginal(receiver, selector);
    return original != NULL ? ((BOOL (*)(id, SEL))original)(receiver, selector) : NO;
}

static void DNYTCaptionSetter(id receiver, SEL selector, BOOL enabled) {
    IMP original = DNYTMiscOriginal(receiver, selector);
    if (original == NULL) {
        return;
    }
    NSString *name = NSStringFromSelector(selector).lowercaseString;
    BOOL negative = [name containsString:@"disabled"] ||
        [name containsString:@"hidden"];
    BOOL value = enabled;
    if ((DNYTCaptionsMode() == 2) && DNYTCaptionRequestReceiver(receiver, selector)) {
        value = negative;
    } else if ((DNYTCaptionsMode() == 1) &&
               DNYTCaptionRequestReceiver(receiver, selector)) {
        value = !negative;
    }
    ((void (*)(id, SEL, BOOL))original)(receiver, selector, value);
}

static id DNYTFirstCaptionTrack(id tracks) {
    if ([tracks isKindOfClass:NSArray.class]) {
        return [tracks firstObject];
    }
    if ([tracks respondsToSelector:@selector(allObjects)]) {
        id objects = ((id (*)(id, SEL))objc_msgSend)(tracks,
                                                     @selector(allObjects));
        return [objects isKindOfClass:NSArray.class] ? [objects firstObject] : nil;
    }
    return nil;
}

static NSString *DNYTTrackText(id track, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![track respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(track, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id DNYTBestCaptionTrackForLanguage(NSArray *tracks, NSString *language) {
    if (language.length == 0) return nil;
    NSString *base = [[language.lowercaseString componentsSeparatedByCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@"-_"]] firstObject];
    id best = nil;
    NSInteger bestRank = NSIntegerMax;
    for (id track in tracks) {
        NSString *code = DNYTTrackText(track, @"languageCode").lowercaseString;
        if (code.length == 0) continue;
        NSString *codeBase = [[code componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"-_"]] firstObject];
        if (![code isEqualToString:language.lowercaseString] && ![codeBase isEqualToString:base]) continue;
        NSString *vss = DNYTTrackText(track, @"VSSID") ?: @"";
        NSInteger rank = [vss hasPrefix:@"."] ? 0 : ([vss hasPrefix:@"a."] ? 1 : 2);
        if (rank < bestRank) {
            bestRank = rank;
            best = track;
        }
    }
    return best;
}

static id DNYTPreferredCaptionTrack(id tracks) {
    id first = DNYTFirstCaptionTrack(tracks);
    if (first == nil) return nil;
    NSArray *list = [tracks isKindOfClass:NSArray.class] ? tracks
        : ([tracks respondsToSelector:@selector(allObjects)]
            ? ((id (*)(id, SEL))objc_msgSend)(tracks, @selector(allObjects)) : nil);
    if (![list isKindOfClass:NSArray.class]) return first;
    NSString *preferred = [NSUserDefaults.standardUserDefaults
        stringForKey:@"DNYT.Preference.Playback.CaptionLanguage"];
    id match = DNYTBestCaptionTrackForLanguage(list, preferred);
    for (NSString *language in NSLocale.preferredLanguages) {
        if (match != nil) break;
        match = DNYTBestCaptionTrackForLanguage(list, language);
    }
    if (match != nil) return match;
    for (id track in list) {
        if (![[DNYTTrackText(track, @"VSSID") ?: @"" lowercaseString] hasPrefix:@"t"]) return track;
    }
    return first;
}

static void DNYTScheduleCaptionSelection(id track) {
    if (track == nil || !(DNYTCaptionsMode() == 1)) {
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                  (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSString *key = DNYTCaptionTrackKey(track);
        NSArray *controllers = nil;
        @synchronized (DNYTCaptionControllers) {
            controllers = DNYTCaptionControllers.allObjects;
        }
        for (id controller in controllers) {
            NSString *applied = objc_getAssociatedObject(
                controller, DNYTAppliedCaptionAssociation);
            if ([applied isEqualToString:key]) {
                continue;
            }
            SEL selector = NSSelectorFromString(
                @"setSelectedCaptionTrack:selectionReason:");
            if (![controller respondsToSelector:selector]) {
                continue;
            }
            objc_setAssociatedObject(controller,
                DNYTAppliedCaptionAssociation, key,
                OBJC_ASSOCIATION_COPY_NONATOMIC);
            ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(
                controller, selector, track, 1);
        }
    });
}

static id DNYTCaptionControllerAlloc(id receiver, SEL selector, NSZone *zone) {
    id result = OriginalCaptionControllerAlloc != NULL
        ? ((id (*)(id, SEL, NSZone *))OriginalCaptionControllerAlloc)(
            receiver, selector, zone) : nil;
    if (result != nil) {
        @synchronized (DNYTCaptionControllers) {
            [DNYTCaptionControllers addObject:result];
        }
    }
    return result;
}

static id DNYTCaptionControllerInit(id receiver, SEL selector) {
    IMP original = DNYTMiscOriginal(receiver, selector);
    id result = original != NULL
        ? ((id (*)(id, SEL))original)(receiver, selector) : receiver;
    if (result != nil) {
        @synchronized (DNYTCaptionControllers) {
            [DNYTCaptionControllers addObject:result];
        }
    }
    return result;
}

static void DNYTCaptionTracksSetter(id receiver, SEL selector, id tracks) {
    IMP original = DNYTMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, tracks);
    }
    id track = DNYTPreferredCaptionTrack(tracks);
    id previousTrack = objc_getAssociatedObject(
        receiver, DNYTLastCaptionTrackAssociation);
    if (previousTrack != track) {
        objc_setAssociatedObject(receiver, DNYTLastCaptionTrackAssociation,
                                 track, OBJC_ASSOCIATION_ASSIGN);
        DNYTScheduleCaptionSelection(track);
    }
    if (track == nil) {
        return;
    }
    objc_setAssociatedObject(receiver,
                             DNYTCaptionTracksAssociation,
                             tracks,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DNYTCaptionTrackSetter(id receiver, SEL selector, id track) {
    IMP original = DNYTMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, track);
    }
}

static void DNYTCaptionSelectedTrackSetter(id receiver,
                                             SEL selector,
                                             id track,
                                             NSInteger reason) {
    IMP original = DNYTMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id, NSInteger))original)(receiver,
                                                      selector,
                                                      track,
                                                      reason);
    }
}

static void DNYTHUDMessage(id receiver, SEL selector, id message) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.App.HUDAlertsHidden")) {
        return;
    }
    NSString *text = nil;
    if ([message isKindOfClass:NSString.class]) {
        text = message;
    } else if ([message isKindOfClass:NSAttributedString.class]) {
        text = [(NSAttributedString *)message string];
    } else {
        for (NSString *name in @[@"text", @"message", @"title"]) {
            SEL valueSelector = NSSelectorFromString(name);
            if (![message respondsToSelector:valueSelector]) {
                continue;
            }
            id value = ((id (*)(id, SEL))objc_msgSend)(message,
                                                       valueSelector);
            if ([value isKindOfClass:NSString.class]) {
                text = value;
                break;
            }
            if ([value isKindOfClass:NSAttributedString.class]) {
                text = [(NSAttributedString *)value string];
                break;
            }
        }
    }
    NSString *lower = text.lowercaseString;
    if (DNYTMiniPlayerEnabled() &&
        [lower containsString:@"miniplayer"] &&
        [lower containsString:@"kids"]) {
        return;
    }
    IMP original = DNYTMiscOriginal(receiver, selector);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, message);
    }
}

static void DNYTStoreMiscOriginal(NSString *className,
                                    NSString *selectorName,
                                    IMP original) {
    Class cls = NSClassFromString(className);
    if (cls != Nil && original != NULL) {
        DNYTMiscOriginals[DNYTMiscKey(
            cls,
            NSSelectorFromString(selectorName)
        )] = [NSValue valueWithPointer:(const void *)original];
    }
}

static void DNYTInstallMiscBool(NSString *className,
                                  NSString *selectorName,
                                  IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 2) {
        return;
    }
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    if (type[0] != 'B' && type[0] != 'c') {
        return;
    }
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className, selectorName, replacement, &original)) {
        DNYTStoreMiscOriginal(className, selectorName, original);
    }
}

static void DNYTInstallMiscSetter(NSString *className,
                                    NSString *selectorName,
                                    IMP replacement) {
    Class cls = NSClassFromString(className);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(
        cls,
        NSSelectorFromString(selectorName)
    );
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return;
    }
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className, selectorName, replacement, &original)) {
        DNYTStoreMiscOriginal(className, selectorName, original);
    }
}

static void DNYTInstallMiscObjectSetter(NSString *className,
                                          NSString *selectorName,
                                          IMP replacement) {
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(cls, selector);
    if (method == NULL || method_getNumberOfArguments(method) != 3) {
        return;
    }
    char type[8] = {0};
    method_getArgumentType(method, 2, type, sizeof(type));
    if (type[0] != '@') {
        return;
    }
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className, selectorName,
                                  replacement, &original)) {
        DNYTStoreMiscOriginal(className, selectorName, original);
    }
}

static void DNYTInstallCaptionSelectedSetter(NSString *className) {
    NSString *selectorName = @"setSelectedCaptionTrack:selectionReason:";
    Class cls = NSClassFromString(className);
    SEL selector = NSSelectorFromString(selectorName);
    Method method = cls == Nil ? NULL : class_getInstanceMethod(cls, selector);
    if (method == NULL || method_getNumberOfArguments(method) != 4) {
        return;
    }
    char type[8] = {0};
    method_getArgumentType(method, 2, type, sizeof(type));
    if (type[0] != '@') {
        return;
    }
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className, selectorName,
                                  (IMP)DNYTCaptionSelectedTrackSetter,
                                  &original)) {
        DNYTStoreMiscOriginal(className, selectorName, original);
    }
}

static BOOL DNYTClassNameMatches(NSString *className,
                                   NSArray<NSString *> *tokens) {
    NSString *lower = className.lowercaseString;
    for (NSString *token in tokens) {
        if ([lower containsString:token]) {
            return YES;
        }
    }
    return NO;
}

static NSString *DNYTMiscDiscoveryCacheKey(void) {
    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    return [@"DNYTMiscHookTargets." stringByAppendingString:version];
}

static void DNYTApplyMiscDiscoveryTarget(NSString *target) {
    NSArray<NSString *> *parts = [target componentsSeparatedByString:@"|"];
    if (parts.count != 3) return;
    NSString *kind = parts[0];
    NSString *className = parts[1];
    NSString *selectorName = parts[2];
    if ([kind isEqualToString:@"mini"]) {
        DNYTInstallMiscBool(className, selectorName,
                              (IMP)DNYTMiniPlayerValue);
    } else if ([kind isEqualToString:@"miniPause"]) {
        DNYTInstallMiscBool(className, selectorName,
                              (IMP)DNYTMiniPlayerPauseOnlyValue);
    } else if ([kind isEqualToString:@"captionBool"]) {
        DNYTInstallMiscBool(className, selectorName,
                              (IMP)DNYTCaptionValue);
    } else if ([kind isEqualToString:@"captionSetter"]) {
        DNYTInstallMiscSetter(className, selectorName,
                                (IMP)DNYTCaptionSetter);
    } else if ([kind isEqualToString:@"captionTracks"]) {
        DNYTInstallMiscObjectSetter(className, selectorName,
                                      (IMP)DNYTCaptionTracksSetter);
    } else if ([kind isEqualToString:@"captionTrack"]) {
        DNYTInstallMiscObjectSetter(className, selectorName,
                                      (IMP)DNYTCaptionTrackSetter);
    } else if ([kind isEqualToString:@"captionSelected"]) {
        DNYTInstallCaptionSelectedSetter(className);
    }
}

static void DNYTApplyCachedMiscDiscovery(void) {
    NSArray<NSString *> *targets = [NSUserDefaults.standardUserDefaults
        arrayForKey:DNYTMiscDiscoveryCacheKey()];
    for (NSString *target in targets) {
        DNYTApplyMiscDiscoveryTarget(target);
    }
}

static void DNYTDiscoverMiscHooks(void) {
    NSSet<NSString *> *miniSelectors = [NSSet setWithArray:@[
        @"isPlayableInMiniPlayer", @"isPlayableInMiniplayer",
        @"miniplayerEnabled", @"isMiniplayerDisabled",
        @"miniPlayerDisabled", @"isMiniplayerUnavailable",
        @"enableIosFloatingMiniplayer", @"enableMiniPlayerOnlyWhenPlaying",
        @"disableMiniPlayerWhenPaused", @"disableIphoneMiniplayerTransitionFix",
        @"enableIosFloatingMiniplayerTransitionBugFix",
        @"enableMiniplayerErrorFix", @"enableMiniplayerChangesPostCairo",
        @"shouldOpenMiniplayerOnStateChange", @"shouldShowMiniPlayer",
        @"hasShouldShowMiniPlayer", @"hasDisplayMiniPlayer",
        @"hasMiniplayer", @"isMiniplayer", @"allowDockingForMiniplayer",
        @"blockedForKidsContent", @"hasBlockedForKidsContent"
    ]];
    NSSet<NSString *> *captionGetters = [NSSet setWithArray:@[
        @"captionsEnabled", @"areCaptionsEnabled", @"captionEnabled",
        @"isCaptionEnabled", @"closedCaptionsEnabled",
        @"closedCaptioningEnabled", @"captionsEnabledWhenAvailable",
        @"shouldShowCaptions", @"captionsActive", @"captionVisible",
        @"captionsVisible", @"captionsRequested", @"deviceCaptionsOn",
        @"captionsDisabled", @"captionsHidden",
        @"captionVisibilityPersistenceEnabled",
        @"captionLanguagePersistenceEnabled", @"respectDeviceCaptionSetting",
        @"inlinePlaybackCaptionHiddenOnStartEnabled"
    ]];
    NSSet<NSString *> *captionSetters = [NSSet setWithArray:@[
        @"setCaptionsEnabled:", @"setClosedCaptionsEnabled:",
        @"setCaptionEnabled:", @"setIsCaptionEnabled:",
        @"setCaptionsActive:", @"setCaptionVisible:",
        @"setCaptionsVisible:", @"setCaptionsRequested:",
        @"setDeviceCaptionsOn:", @"setCaptionsDisabled:",
        @"setCaptionsHidden:", @"setPersistentUserCaptionVisibility:",
        @"setUserPreferredCaptionVisibilityAsHidden:"
    ]];
    NSSet<NSString *> *trackLists = [NSSet setWithArray:@[
        @"setAvailableCaptionTracks:", @"setCaptionTrackArray:",
        @"setUserVisibleCaptionTracks:", @"setTracklistCaptionTracks:"
    ]];
    NSSet<NSString *> *trackSetters = [NSSet setWithArray:@[
        @"setActiveCaptionTrack:", @"setCaptionTrack:"
    ]];
    NSArray<NSString *> *miniTokens = @[
        @"mini", @"playability", @"playerresponse",
        @"watch", @"playerhotconfig", @"globalconfig"
    ];
    NSArray<NSString *> *captionTokens = @[
        @"caption", @"player", @"playback", @"watch", @"globalconfig"
    ];
    NSMutableOrderedSet<NSString *> *targets = [NSMutableOrderedSet orderedSet];
    for (NSString *className in DNYTAppClassNames()) {
        BOOL mini = DNYTClassNameMatches(className, miniTokens);
        BOOL caption = DNYTClassNameMatches(className, captionTokens);
        if (!mini && !caption) continue;
        Class cls = NSClassFromString(className);
        if (cls == Nil) continue;
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0;
             methodIndex < methodCount;
             methodIndex++) {
            NSString *selectorName = NSStringFromSelector(
                method_getName(methods[methodIndex])
            );
            NSString *kind = nil;
            if (mini && [selectorName isEqualToString:
                         @"isMiniplayerRendererPlaybackModePauseOnly"]) {
                kind = @"miniPause";
            } else if (mini && [miniSelectors containsObject:selectorName]) {
                kind = @"mini";
            } else if (caption &&
                       [captionGetters containsObject:selectorName]) {
                kind = @"captionBool";
            } else if (caption &&
                       [captionSetters containsObject:selectorName]) {
                kind = @"captionSetter";
            } else if (caption &&
                       [trackLists containsObject:selectorName]) {
                kind = @"captionTracks";
            } else if (caption &&
                       [trackSetters containsObject:selectorName]) {
                kind = @"captionTrack";
            } else if (caption && [selectorName isEqualToString:
                       @"setSelectedCaptionTrack:selectionReason:"]) {
                kind = @"captionSelected";
            }
            if (kind != nil) {
                [targets addObject:[NSString stringWithFormat:@"%@|%@|%@",
                    kind, className, selectorName]];
            }
        }
        free(methods);
    }

    NSArray<NSString *> *result = targets.array;
    [NSUserDefaults.standardUserDefaults setObject:result
                                    forKey:DNYTMiscDiscoveryCacheKey()];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSString *target in result) {
            DNYTApplyMiscDiscoveryTarget(target);
        }
    });
}

static IMP OriginalActiveCaptionTrackDidChange;

static const void *DNYTCaptionsChosenAssociation = &DNYTCaptionsChosenAssociation;

// The user turned captions on for this video in Always Off.
BOOL DNYTCaptionsChosen(id video) {
    return [objc_getAssociatedObject(video, DNYTCaptionsChosenAssociation) boolValue];
}

// Always Off: turn captions off on this video, unless the user turned them on
// for it. Source 4 is the one YouTube's CC button uses. Selecting no track,
// unlike toggleClosedCaptions, can't turn captions on.
static void DNYTKeepCaptionsOff(id video) {
    if (DNYTCaptionsMode() != 2 || DNYTCaptionsChosen(video)) return;
    SEL getter = NSSelectorFromString(@"activeCaptionTrack");
    SEL setter = NSSelectorFromString(@"setActiveCaptionTrack:source:");
    if (![video respondsToSelector:getter] || ![video respondsToSelector:setter]) return;
    if (((id (*)(id, SEL))objc_msgSend)(video, getter) == nil) return;
    ((void (*)(id, SEL, id, long long))objc_msgSend)(video, setter, nil, 4);
}

// YouTube tells the player when the active caption track changes, and why.
// Reason 1 is the user: the CC button or the captions menu. Anything else is
// YouTube turning captions on by itself (2 as the video loads, 4 when muted).
static void DNYTActiveCaptionTrackDidChange(id receiver, SEL selector, id video, id track, long long reason) {
    ((void (*)(id, SEL, id, id, long long))OriginalActiveCaptionTrackDidChange)(receiver, selector, video, track, reason);
    if (video == nil) return;
    if (reason == 1) {
        // In the other modes it can also be DNYT picking the caption language.
        const BOOL chosen = track != nil && DNYTCaptionsMode() == 2;
        objc_setAssociatedObject(video, DNYTCaptionsChosenAssociation, @(chosen),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (track == nil || DNYTCaptionsMode() != 2) return;
    __weak id weakVideo = video;
    dispatch_async(dispatch_get_main_queue(), ^{
        DNYTKeepCaptionsOff(weakVideo);
    });
}

// Captions that loaded before the video became active don't send a change.
void DNYTCaptionsVideoActivated(id player) {
    SEL selector = NSSelectorFromString(@"activeVideo");
    if (![player respondsToSelector:selector]) return;
    DNYTKeepCaptionsOff(((id (*)(id, SEL))objc_msgSend)(player, selector));
}

void DNYTInstallMiscellaneousHooks(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:@"DNYT.Preference.Playback.CaptionsMode"] == nil) {
        NSInteger legacy = [defaults boolForKey:@"DNYT.Preference.Playback.CaptionsDisabled"] ? 2
            : ([defaults boolForKey:@"DNYT.Preference.Playback.CaptionsAlwaysOn"] ? 1 : 0);
        if (legacy != 0) [defaults setInteger:legacy forKey:@"DNYT.Preference.Playback.CaptionsMode"];
    }
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController", @"singleVideo:activeCaptionTrackDidChange:reason:",
                              (IMP)DNYTActiveCaptionTrackDidChange, &OriginalActiveCaptionTrackDidChange);
    if (DNYTMiscOriginals == nil) {
        DNYTMiscOriginals = [NSMutableDictionary dictionary];
        DNYTCaptionControllers = [NSHashTable weakObjectsHashTable];
    }
    DNYTResolveForcedIdiom();
    if (DNYTIdiomForced) {
        DNYTComputeIdiomRanges();
        for (NSString *name in @[@"YTCommonUtils", @"OGLMetrics"]) {
            DNYTInstallClassHook(name, @"isIPad",
                                   (IMP)DNYTForcedIsIPad, NULL);
        }
        DNYTInstallInstanceHook(@"UIDevice", @"userInterfaceIdiom",
                                  (IMP)DNYTUserInterfaceIdiom,
                                  &OriginalDeviceIdiom);
    }
    DNYTInstallInstanceHook(@"UIView", @"addInteraction:",
                              (IMP)DNYTAddInteraction,
                              &OriginalAddInteraction);
    DNYTInstallInstanceHook(@"UIView", @"semanticContentAttribute",
                              (IMP)DNYTSemanticContent,
                              &OriginalSemanticContent);
    DNYTInstallInstanceHook(@"UIView", @"setSemanticContentAttribute:",
                              (IMP)DNYTSetSemanticContent,
                              &OriginalSetSemanticContent);
    NSArray<NSString *> *miniClasses = @[
        @"YTIPlayabilityStatus",
        @"YTPlayerResponse",
        @"YTIPlayerResponse",
        @"YTMiniplayerController"
    ];
    NSArray<NSString *> *miniSelectors = @[
        @"isPlayableInMiniPlayer",
        @"isPlayableInMiniplayer",
        @"miniplayerEnabled",
        @"isMiniplayerDisabled",
        @"miniPlayerDisabled",
        @"isMiniplayerUnavailable"
    ];
    for (NSString *className in miniClasses) {
        DNYTInstallMiscBool(className,
            @"isMiniplayerRendererPlaybackModePauseOnly",
            (IMP)DNYTMiniPlayerPauseOnlyValue);
        for (NSString *selectorName in miniSelectors) {
            DNYTInstallMiscBool(className, selectorName, (IMP)DNYTMiniPlayerValue);
        }
    }

    for (NSString *className in @[@"YTIPlayabilityStatus", @"YTPlayerResponse"] ) {
        for (NSString *selectorName in @[
            @"isAgeRestricted",
            @"requiresAgeVerification",
            @"shouldShowAgeGate",
            @"ageGateRequired",
            @"isAgeVerified",
            @"isAgeAllowed"
        ]) {
            DNYTInstallMiscBool(className, selectorName, (IMP)DNYTAgeValue);
        }
    }

    NSArray<NSString *> *captionClasses = @[
        @"YTPlayerViewController",
        @"YTLocalPlaybackController",
        @"YTMainAppVideoPlayerOverlayViewController",
        @"YTCaptionController"
    ];
    for (NSString *className in captionClasses) {
        for (NSString *selectorName in @[
            @"captionsEnabled",
            @"areCaptionsEnabled",
            @"isCaptionTrackSelected",
            @"closedCaptionsEnabled",
            @"captionsDisabled"
        ]) {
            DNYTInstallMiscBool(className, selectorName, (IMP)DNYTCaptionValue);
        }
        for (NSString *selectorName in @[
            @"setCaptionsEnabled:",
            @"setClosedCaptionsEnabled:"
        ]) {
            DNYTInstallMiscSetter(className, selectorName, (IMP)DNYTCaptionSetter);
        }
    }

    NSString *controllerClass = @"MLInnerTubeCaptionController";
    DNYTInstallClassHook(controllerClass, @"allocWithZone:",
                          (IMP)DNYTCaptionControllerAlloc,
                          &OriginalCaptionControllerAlloc);
    IMP controllerOriginal = NULL;
    if (DNYTInstallInstanceHook(controllerClass, @"init",
                                  (IMP)DNYTCaptionControllerInit,
                                  &controllerOriginal)) {
        DNYTStoreMiscOriginal(controllerClass, @"init",
                                controllerOriginal);
    }
    DNYTApplyCachedMiscDiscovery();
    static dispatch_once_t discoveryObserverToken;
    dispatch_once(&discoveryObserverToken, ^{
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
                        object:nil
                         queue:nil
                    usingBlock:^(__unused NSNotification *notification) {
            if ([NSUserDefaults.standardUserDefaults
                    arrayForKey:DNYTMiscDiscoveryCacheKey()].count != 0) {
                return;
            }
            static dispatch_once_t discoveryToken;
            dispatch_once(&discoveryToken, ^{
                for (NSNumber *delay in @[@0.5, @5.0]) {
                    dispatch_after(
                        dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                            DNYTDiscoverMiscHooks();
                        }
                    );
                }
            });
        }];
    });

    for (NSString *selectorName in @[@"showMessageMainThread:", @"showMessage:"]) {
        IMP original = NULL;
        if (DNYTInstallInstanceHook(@"GOOHUDManagerInternal",
                                      selectorName,
                                      (IMP)DNYTHUDMessage,
                                      &original)) {
            DNYTStoreMiscOriginal(@"GOOHUDManagerInternal", selectorName, original);
        }
    }
}
