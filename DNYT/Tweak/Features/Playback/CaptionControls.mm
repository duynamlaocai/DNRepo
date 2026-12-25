#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalSetActiveCaptionTrack;
static IMP OriginalSetSingleVideoCaptionTrack;
static IMP OriginalSetCaptionError;
static IMP OriginalSetLocalCaptionTrack;
static IMP OriginalSetMDXCaptionTrack;
static BOOL DNYTHasRememberedSource;
static NSMutableSet<NSString *> *DNYTAppliedKeys;
static NSMutableDictionary<NSString *, NSNumber *> *DNYTRestoredAt;
static const NSTimeInterval DNYTRestoreWindow = 4.0;
static NSMutableSet<NSString *> *DNYTFailedKeys;
static NSString *DNYTLastAppliedKey;

static BOOL DNYTCaptionKeyFailed(NSString *key) {
    if (key.length == 0 || DNYTFailedKeys == nil) return NO;
    @synchronized (DNYTFailedKeys) {
        return [DNYTFailedKeys containsObject:key];
    }
}

static void DNYTNoteCaptionFailure(NSString *key) {
    if (key.length == 0) return;
    if (DNYTFailedKeys == nil) {
        DNYTFailedKeys = [NSMutableSet set];
    }
    @synchronized (DNYTFailedKeys) {
        if (DNYTFailedKeys.count >= 128) {
            [DNYTFailedKeys removeAllObjects];
        }
        [DNYTFailedKeys addObject:key];
    }
}

static NSString *DNYTCurrentVideoID(id player) {
    SEL selector = NSSelectorFromString(@"currentVideoID");
    if (![player respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(player, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}
static NSTimeInterval DNYTCaptionBackoffUntil;

static __weak id DNYTRememberedTrack;
static NSString *DNYTRememberedVSSID;
static NSString *DNYTRememberedLanguage;
static long long DNYTRememberedSource;
static BOOL DNYTHasRememberedTrack;
static NSString *DNYTChosenVideoID;
static NSString *const DNYTCaptionsUserOffKey = @"DNYT.State.CaptionsUserOff";

static NSString *DNYTCaptionString(id track, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (track == nil || ![track respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(track, selector);
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id DNYTCaptionValueForKey(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (receiver == nil || ![receiver respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static void DNYTRememberTrack(id track, long long source) {
    DNYTRememberedTrack = track;
    DNYTRememberedVSSID = [DNYTCaptionString(track, @"VSSID") copy];
    DNYTRememberedLanguage = [DNYTCaptionString(track, @"languageCode") copy];
    DNYTRememberedSource = source;
    DNYTHasRememberedSource = YES;
    DNYTHasRememberedTrack = YES;
}

static void DNYTSetActiveCaptionTrack(id receiver,
                                        SEL selector,
                                        id track,
                                        long long source) {
    DNYTDownloadLog(@"caption", @"app set track=%@ source=%lld class=%@",
                      DNYTCaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (track == nil && source == 4) {
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:DNYTCaptionsUserOffKey];
    } else if (track != nil && source != 3) {
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:DNYTCaptionsUserOffKey];
    }
    if (track != nil) {
        DNYTRememberTrack(track, source);
    } else {
        DNYTHasRememberedTrack = NO;
        DNYTRememberedTrack = nil;
        DNYTRememberedVSSID = nil;
        DNYTRememberedLanguage = nil;
    }
    if (OriginalSetActiveCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetActiveCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void DNYTSetSingleVideoCaptionTrack(id receiver,
                                             SEL selector,
                                             id track,
                                             long long source) {
    DNYTDownloadLog(@"caption", @"single set track=%@ source=%lld class=%@",
                      DNYTCaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (track != nil) {
        DNYTRememberTrack(track, source);
    }
    if (OriginalSetSingleVideoCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetSingleVideoCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void DNYTSetCaptionError(id receiver, SEL selector, id error) {
    if (error != nil) {
        NSError *value = [error isKindOfClass:NSError.class] ? error : nil;
        DNYTDownloadLog(@"caption",
                          @"ERROR domain=%@ code=%ld desc=%@ class=%@",
                          value.domain ?: @"?", (long)value.code,
                          value.localizedDescription ?: [error description],
                          NSStringFromClass(object_getClass(receiver)));
        if (value.code == 429) {
            DNYTNoteCaptionFailure(DNYTLastAppliedKey);
            DNYTCaptionBackoffUntil = CACurrentMediaTime() + 30;
            DNYTDownloadLog(@"caption",
                              @"429 cooldown 30s blamed=%@",
                              DNYTLastAppliedKey ?: @"nil");
        }
    }
    if (OriginalSetCaptionError != NULL) {
        ((void (*)(id, SEL, id))OriginalSetCaptionError)(receiver, selector,
                                                        error);
    }
}

static void DNYTSetLocalCaptionTrack(id receiver, SEL selector, id track,
                                       long long source) {
    DNYTDownloadLog(@"caption", @"local set track=%@ source=%lld class=%@",
                      DNYTCaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (OriginalSetLocalCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetLocalCaptionTrack)(
            receiver, selector, track, source);
    }
}

static void DNYTSetMDXCaptionTrack(id receiver, SEL selector, id track,
                                     long long source) {
    DNYTDownloadLog(@"caption", @"mdx set track=%@ source=%lld class=%@",
                      DNYTCaptionString(track, @"languageCode") ?: @"nil",
                      source, NSStringFromClass(object_getClass(receiver)));
    if (OriginalSetMDXCaptionTrack != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalSetMDXCaptionTrack)(
            receiver, selector, track, source);
    }
}

static id DNYTMatchingTrack(id player) {
    id video = DNYTCaptionValueForKey(player, @"activeVideo");
    id available = DNYTCaptionValueForKey(video, @"availableCaptionTracks")
        ?: DNYTCaptionValueForKey(player, @"availableCaptionTracks");
    if (![available isKindOfClass:NSArray.class]) return DNYTRememberedTrack;
    for (id track in (NSArray *)available) {
        NSString *vssID = DNYTCaptionString(track, @"VSSID");
        if (DNYTRememberedVSSID.length != 0 &&
            [vssID isEqualToString:DNYTRememberedVSSID]) {
            return track;
        }
    }
    for (id track in (NSArray *)available) {
        NSString *language = DNYTCaptionString(track, @"languageCode");
        if (DNYTRememberedLanguage.length != 0 &&
            [language isEqualToString:DNYTRememberedLanguage]) {
            return track;
        }
    }
    return DNYTRememberedTrack;
}


static NSString *const DNYTPreferredLanguageKey =
    @"DNYT.Preference.Playback.CaptionLanguage";

static NSString *DNYTTrackLanguage(id track) {
    id value = DNYTCaptionValueForKey(track, @"languageCode");
    return [value isKindOfClass:NSString.class] ? value : nil;
}

void DNYTApplyPreferredCaptionLanguage(id player) {
    if (DNYTCaptionsMode() == 2) return;
    NSString *preferred = [NSUserDefaults.standardUserDefaults
        stringForKey:DNYTPreferredLanguageKey];
    if (preferred.length == 0) return;

    id video = DNYTCaptionValueForKey(player, @"activeVideo");
    id available = DNYTCaptionValueForKey(video, @"availableCaptionTracks")
        ?: DNYTCaptionValueForKey(player, @"availableCaptionTracks");
    if (![available isKindOfClass:NSArray.class] || [available count] == 0) {
        return;
    }
    id active = DNYTCaptionValueForKey(video, @"activeCaptionTrack");
    if (active != nil &&
        [NSUserDefaults.standardUserDefaults boolForKey:DNYTCaptionsUserOffKey]) {
        // captions are showing again, so the user turned them back on
        [NSUserDefaults.standardUserDefaults setBool:NO forKey:DNYTCaptionsUserOffKey];
        DNYTDebugLog(@"caption", @"captions back on, clearing off flag");
    }
    if (active != nil &&
        [DNYTTrackLanguage(active) hasPrefix:preferred]) {
        return;
    }
    if (active == nil && DNYTCaptionsMode() != 1 &&
        [NSUserDefaults.standardUserDefaults boolForKey:DNYTCaptionsUserOffKey]) {
        DNYTDebugLog(@"caption", @"skip, user turned captions off");
        __weak id weakPlayer = player;
        const double delays[] = { 2.0, 5.0 };
        for (size_t index = 0; index < 2; index++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[index] * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                id strong = weakPlayer;
                id current = DNYTCaptionValueForKey(strong, @"activeVideo");
                if (DNYTCaptionValueForKey(current, @"activeCaptionTrack") != nil) {
                    DNYTApplyPreferredCaptionLanguage(strong);
                }
            });
        }
        return;
    }

    if (DNYTCaptionBackoffUntil != 0 &&
        CACurrentMediaTime() < DNYTCaptionBackoffUntil) {
        return;
    }

    NSString *videoID = nil;
    SEL videoIDSel = NSSelectorFromString(@"currentVideoID");
    if ([player respondsToSelector:videoIDSel]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, videoIDSel);
        if ([value isKindOfClass:NSString.class]) videoID = value;
    }
    NSString *appliedKey = videoID.length != 0
        ? [NSString stringWithFormat:@"%@|%@", videoID, preferred] : nil;
    if (DNYTAppliedKeys == nil) {
        DNYTAppliedKeys = [NSMutableSet set];
    }
    if (appliedKey != nil && [DNYTAppliedKeys containsObject:appliedKey]) {
        return;
    }
    if (DNYTCaptionKeyFailed(appliedKey)) {
        DNYTDownloadLog(@"caption", @"skip known-failed %@", appliedKey);
        return;
    }

    id exact = nil;
    NSInteger exactRank = NSIntegerMax;
    id prefix = nil;
    NSMutableArray<NSString *> *vssList = [NSMutableArray array];
    for (id track in (NSArray *)available) {
        NSString *code = DNYTTrackLanguage(track);
        if (code.length == 0) continue;
        NSString *vss = DNYTCaptionString(track, @"VSSID") ?: @"";
        if ([code caseInsensitiveCompare:preferred] == NSOrderedSame) {
            [vssList addObject:vss.length != 0 ? vss : @"-"];
            NSInteger rank = 2;
            if ([vss hasPrefix:@"."]) {
                rank = 0;
            } else if ([vss hasPrefix:@"a."]) {
                rank = 1;
            }
            if (rank < exactRank) {
                exactRank = rank;
                exact = track;
            }
            continue;
        }
        if (prefix == nil && [code.lowercaseString
                hasPrefix:preferred.lowercaseString]) {
            prefix = track;
        }
    }
    if (vssList.count > 1) {
        DNYTDownloadLog(@"caption", @"candidates %@ picked rank=%ld",
                          [vssList componentsJoinedByString:@","],
                          (long)exactRank);
    }
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    for (id track in (NSArray *)available) {
        [codes addObject:DNYTTrackLanguage(track) ?: @"?"];
    }
    DNYTDownloadLog(@"caption",
                      @"apply preferred=%@ count=%lu tracks=%@ active=%@ "
                       "haveSource=%d source=%lld",
                      preferred, (unsigned long)[available count],
                      [codes componentsJoinedByString:@","],
                      DNYTTrackLanguage(active) ?: @"nil",
                      DNYTHasRememberedSource, DNYTRememberedSource);

    id chosen = exact ?: prefix;
    if (chosen == nil) {
        DNYTDownloadLog(@"caption",
                          @"no usable track for %@ translatedOnly=%@",
                          preferred,
                          vssList.count != 0
                            ? [vssList componentsJoinedByString:@","] : @"-");
        return;
    }
    SEL setter = NSSelectorFromString(@"setActiveCaptionTrack:source:");
    if (![player respondsToSelector:setter]) return;
    if (appliedKey != nil) {
        if (DNYTAppliedKeys.count >= 64) {
            [DNYTAppliedKeys removeAllObjects];
        }
        [DNYTAppliedKeys addObject:appliedKey];
        DNYTLastAppliedKey = appliedKey;
    }
    const long long applySource = 3;
    ((void (*)(id, SEL, id, long long))objc_msgSend)(
        player, setter, chosen, applySource);
    DNYTDownloadLog(@"caption",
                      @"applied preferred=%@ chosen=%@ vss=%@ exact=%d "
                       "source=%lld video=%@",
                      preferred, DNYTTrackLanguage(chosen) ?: @"?",
                      DNYTCaptionString(chosen, @"VSSID") ?: @"-",
                      exact != nil, applySource,
                      videoID ?: @"?");
}

void DNYTCaptionsSnapshot(id player) {
    id video = DNYTCaptionValueForKey(player, @"activeVideo");
    id active = DNYTCaptionValueForKey(video, @"activeCaptionTrack");
    if (active != nil) {
        DNYTRememberTrack(active, DNYTRememberedSource);
    }
    DNYTChosenVideoID = active != nil && DNYTCaptionsChosen(video)
        ? [DNYTCurrentVideoID(player) copy] : nil;
}

void DNYTCaptionsRestore(id player) {
    if (!DNYTHasRememberedTrack) return;
    // Always Off: only captions the user turned on for this same video.
    if (DNYTCaptionsMode() == 2 &&
        ![DNYTCurrentVideoID(player) isEqualToString:DNYTChosenVideoID]) return;
    if (DNYTCaptionBackoffUntil != 0 &&
        CACurrentMediaTime() < DNYTCaptionBackoffUntil) {
        return;
    }
    id video = DNYTCaptionValueForKey(player, @"activeVideo");
    if (DNYTCaptionValueForKey(video, @"activeCaptionTrack") != nil) return;

    id track = DNYTMatchingTrack(player);
    if (track == nil) return;

    NSString *videoID = DNYTCurrentVideoID(player);
    NSString *language = DNYTCaptionString(track, @"languageCode") ?: @"?";
    NSString *restoreKey = videoID.length != 0
        ? [NSString stringWithFormat:@"%@|%@", videoID, language] : nil;
    if (DNYTRestoredAt == nil) {
        DNYTRestoredAt = [NSMutableDictionary dictionary];
    }
    const NSTimeInterval now = CACurrentMediaTime();
    NSNumber *lastRestore = restoreKey != nil ? DNYTRestoredAt[restoreKey] : nil;
    if (lastRestore != nil && now - lastRestore.doubleValue < DNYTRestoreWindow) {
        return;
    }
    if (DNYTCaptionKeyFailed(restoreKey)) return;

    SEL setter = NSSelectorFromString(@"setActiveCaptionTrack:source:");
    if (![player respondsToSelector:setter]) return;
    if (restoreKey != nil) {
        if (DNYTRestoredAt.count >= 64) {
            [DNYTRestoredAt removeAllObjects];
        }
        DNYTRestoredAt[restoreKey] = @(now);
        DNYTLastAppliedKey = restoreKey;
    }
    ((void (*)(id, SEL, id, long long))objc_msgSend)(
        player, setter, track, DNYTRememberedSource);
    DNYTDownloadLog(@"fix", @"captions restored %@ video=%@", language,
                      videoID ?: @"?");
}

void DNYTInstallCaptionHooks(void) {
    BOOL pvc = DNYTInstallInstanceHook(@"YTPlayerViewController",
                                        @"setActiveCaptionTrack:source:",
                                        (IMP)DNYTSetActiveCaptionTrack,
                                        &OriginalSetActiveCaptionTrack);
    BOOL svc = DNYTInstallInstanceHook(
        @"YTSingleVideoController", @"setActiveCaptionTrack:source:",
        (IMP)DNYTSetSingleVideoCaptionTrack,
        &OriginalSetSingleVideoCaptionTrack);
    BOOL err = DNYTInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"setCaptionError:",
        (IMP)DNYTSetCaptionError, &OriginalSetCaptionError);
    BOOL loc = DNYTInstallInstanceHook(
        @"YTLocalPlaybackController", @"setActiveCaptionTrack:source:",
        (IMP)DNYTSetLocalCaptionTrack, &OriginalSetLocalCaptionTrack);
    BOOL mdx = DNYTInstallInstanceHook(
        @"MDXPlaybackController", @"setActiveCaptionTrack:source:",
        (IMP)DNYTSetMDXCaptionTrack, &OriginalSetMDXCaptionTrack);
    DNYTDownloadLog(@"caption",
                      @"hooks pvc=%d single=%d error=%d local=%d mdx=%d",
                      pvc, svc, err, loc, mdx);
}
