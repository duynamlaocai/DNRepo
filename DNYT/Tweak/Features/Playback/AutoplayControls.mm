#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTOpenPausedKey =
    @"DNYT.Preference.Playback.OpenPaused";
static NSString *const DNYTAutoplayOffKey =
    @"DNYT.Preference.Playback.AutoplayDisabled";

static IMP OriginalPlayAutoplay;
static IMP OriginalTriggerPendingAutoplay;
static IMP OriginalAdvanceToNext;
static IMP OriginalShouldAutonav;
static IMP OriginalSetWatchTransitionStartup;
static IMP OriginalInsertOrUpdateSingle;
static IMP OriginalSetSingleWatchTransition;


static NSString *DNYTLastPausedVideo;

static NSTimeInterval DNYTLastTouchTime;
static NSTimeInterval DNYTUserNextTime;
static NSString *DNYTUserNextOrigin;
static IMP OriginalSendEvent;


static int DNYTTransitionInt(id transition, NSString *name);

static void DNYTPauseNow(id player) {
    if (player == nil) return;
    SEL pause = NSSelectorFromString(@"pause");
    if (![player respondsToSelector:pause]) return;
    ((void (*)(id, SEL))objc_msgSend)(player, pause);
}

void DNYTOpenPausedVideoActivated(id player) {
    DNYTApplyPreferredCaptionLanguage(player);
    if (!DNYTFeatureEnabled(DNYTOpenPausedKey)) return;
    NSString *videoID = nil;
    SEL getter = NSSelectorFromString(@"currentVideoID");
    if ([player respondsToSelector:getter]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, getter);
        if ([value isKindOfClass:NSString.class]) videoID = value;
    }
    if (videoID.length != 0 &&
        [videoID isEqualToString:DNYTLastPausedVideo]) {
        return;
    }
    DNYTLastPausedVideo = [videoID copy];

    __weak id weakPlayer = player;
    DNYTPauseNow(player);
    const double delays[] = { 0.0, 0.15, 0.4, 0.8, 1.4 };
    for (size_t index = 0; index < sizeof(delays) / sizeof(delays[0]); index++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delays[index] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DNYTPauseNow(weakPlayer);
        });
    }
}

static BOOL DNYTAutoplaySuppressed(void) {
    return DNYTFeatureEnabled(DNYTAutoplayOffKey);
}

static void DNYTPlayAutoplay(id receiver, SEL selector) {
    if (DNYTAutoplaySuppressed()) return;
    if (OriginalPlayAutoplay != NULL) {
        ((void (*)(id, SEL))OriginalPlayAutoplay)(receiver, selector);
    }
}

static void DNYTTriggerPendingAutoplay(id receiver, SEL selector) {
    if (DNYTAutoplaySuppressed()) return;
    if (OriginalTriggerPendingAutoplay != NULL) {
        ((void (*)(id, SEL))OriginalTriggerPendingAutoplay)(receiver, selector);
    }
}

static void DNYTAdvanceToNext(id receiver, SEL selector, BOOL autoplay,
                                BOOL internalTransition, id unplayableVideoID) {
    if (DNYTAutoplaySuppressed() && autoplay) return;
    if (OriginalAdvanceToNext != NULL) {
        ((void (*)(id, SEL, BOOL, BOOL, id))OriginalAdvanceToNext)(
            receiver, selector, autoplay, internalTransition, unplayableVideoID);
    }
}








static BOOL DNYTShouldAutonav(id receiver, SEL selector) {
    if (DNYTAutoplaySuppressed()) return NO;
    return OriginalShouldAutonav != NULL
        ? ((BOOL (*)(id, SEL))OriginalShouldAutonav)(receiver, selector) : NO;
}


static int DNYTTransitionInt(id transition, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![transition respondsToSelector:selector]) return -999;
    return ((int (*)(id, SEL))objc_msgSend)(transition, selector);
}





// Seconds since the last touch event (a large value before any touch).
NSTimeInterval DNYTSecondsSinceTouch(void) {
    return DNYTLastTouchTime != 0 ? CACurrentMediaTime() - DNYTLastTouchTime : 1e9;
}

static void DNYTSendEvent(id receiver, SEL selector, UIEvent *event) {
    if (event.type == UIEventTypeTouches) {
        DNYTLastTouchTime = CACurrentMediaTime();
    }
    if (OriginalSendEvent != NULL) {
        ((void (*)(id, SEL, id))OriginalSendEvent)(receiver, selector, event);
    }
}

static const int DNYTAutoAdvanceSource = 6;
static const NSTimeInterval DNYTUserNextWindow = 2.0;
static const NSTimeInterval DNYTTouchGraceWindow = 0.6;

static void DNYTNoteUserNextRequiringTouch(NSString *origin,
                                            BOOL requiresTouch) {
    const NSTimeInterval now = CACurrentMediaTime();
    if (requiresTouch &&
        (DNYTLastTouchTime == 0 || now - DNYTLastTouchTime > 1.5)) {
        return;
    }
    DNYTUserNextTime = now;
    DNYTUserNextOrigin = origin;
}

static void DNYTNoteUserNext(NSString *origin) {
    DNYTNoteUserNextRequiringTouch(origin, NO);
}

static BOOL DNYTShouldDropTransition(id transition) {
    if (transition == nil) return NO;
    const int source = DNYTTransitionInt(transition, @"watchEndpointSource");
    const NSTimeInterval now = CACurrentMediaTime();
    const NSTimeInterval sinceTouch =
        DNYTLastTouchTime != 0 ? now - DNYTLastTouchTime : -1;
    const NSTimeInterval sinceUserNext =
        DNYTUserNextTime != 0 ? now - DNYTUserNextTime : -1;

    const BOOL userAsked =
        (sinceUserNext >= 0 && sinceUserNext <= DNYTUserNextWindow) ||
        (sinceTouch >= 0 && sinceTouch <= DNYTTouchGraceWindow);
    return DNYTAutoplaySuppressed() &&
        source == DNYTAutoAdvanceSource && !userAsked;
}

static void DNYTSetWatchTransitionStartup(id receiver, SEL selector,
                                            id transition, BOOL onAppStartup) {
    if (!onAppStartup &&
        DNYTShouldDropTransition(transition)) {
        return;
    }
    if (OriginalSetWatchTransitionStartup != NULL) {
        ((void (*)(id, SEL, id, BOOL))OriginalSetWatchTransitionStartup)(
            receiver, selector, transition, onAppStartup);
    }
}

static void DNYTInsertOrUpdateSingle(id receiver, SEL selector,
                                       id transition) {
    if (DNYTShouldDropTransition(transition)) return;
    if (OriginalInsertOrUpdateSingle != NULL) {
        ((void (*)(id, SEL, id))OriginalInsertOrUpdateSingle)(
            receiver, selector, transition);
    }
}

static void DNYTSetSingleWatchTransition(id receiver, SEL selector,
                                           id transition) {
    if (DNYTShouldDropTransition(transition)) return;
    if (OriginalSetSingleWatchTransition != NULL) {
        ((void (*)(id, SEL, id))OriginalSetSingleWatchTransition)(
            receiver, selector, transition);
    }
}

static IMP OriginalUserNext[8];

static long long DNYTUserNextRemote(id receiver, SEL selector, id command) {
    DNYTNoteUserNext(@"remoteNextTrack");
    return OriginalUserNext[7] != NULL
        ? ((long long (*)(id, SEL, id))OriginalUserNext[7])(receiver, selector,
                                                            command)
        : 0;
}

static void DNYTUserNextSender0(id receiver, SEL selector, id sender) {
    DNYTNoteUserNext(@"overlayNext");
    if (OriginalUserNext[0] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[0])(receiver, selector, sender);
    }
}

static void DNYTUserNextSender1(id receiver, SEL selector, id sender) {
    DNYTNoteUserNext(@"controlsNext");
    if (OriginalUserNext[1] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[1])(receiver, selector, sender);
    }
}

static void DNYTUserNextVoid5(id receiver, SEL selector) {
    DNYTNoteUserNext(@"playerBarNext");
    if (OriginalUserNext[5] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[5])(receiver, selector);
    }
}

static void DNYTUserNextVoid6(id receiver, SEL selector) {
    DNYTNoteUserNext(@"lockscreenNext");
    if (OriginalUserNext[6] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[6])(receiver, selector);
    }
}

static void DNYTUserNextVoid2(id receiver, SEL selector) {
    DNYTNoteUserNext(@"miniplayerNext");
    if (OriginalUserNext[2] != NULL) {
        ((void (*)(id, SEL))OriginalUserNext[2])(receiver, selector);
    }
}

static void DNYTUserNextPanel(id receiver, SEL selector,
                                unsigned long long index) {
    DNYTNoteUserNextRequiringTouch(@"panelSelect", YES);
    if (OriginalUserNext[3] != NULL) {
        ((void (*)(id, SEL, unsigned long long))OriginalUserNext[3])(
            receiver, selector, index);
    }
}

static void DNYTUserNextEndpoint(id receiver, SEL selector, id endpoint) {
    DNYTNoteUserNext(@"nextFromEndpoint");
    if (OriginalUserNext[4] != NULL) {
        ((void (*)(id, SEL, id))OriginalUserNext[4])(receiver, selector,
                                                     endpoint);
    }
}

// Videos playing in the feed while scrolling or when a finger rests on a
// thumbnail (YouTube's "Playback in feeds").
static NSString *const DNYTFeedPreviewsKey = @"DNYT.Preference.Feed.InlinePlaybackDisabled";
static IMP OriginalInlineMutedEnabled;
static IMP OriginalInlineMutedPlaybackEnabled;

static BOOL DNYTInlineMutedEnabled(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTFeedPreviewsKey)) return NO;
    return OriginalInlineMutedEnabled != NULL &&
        ((BOOL (*)(id, SEL))OriginalInlineMutedEnabled)(receiver, selector);
}

static BOOL DNYTInlineMutedPlaybackEnabled(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTFeedPreviewsKey)) return NO;
    return OriginalInlineMutedPlaybackEnabled != NULL &&
        ((BOOL (*)(id, SEL))OriginalInlineMutedPlaybackEnabled)(receiver, selector);
}

// Volume up on a muted feed preview turns its sound on. YouTube gates that
// behind a config flag; with this on the flag reads NO and the buttons only
// change the volume.
static NSString *const DNYTPreviewsMutedKey = @"DNYT.Preference.Feed.PreviewsStayMuted";
static IMP OriginalHomeUnmuteOnVolumeUp;

static BOOL DNYTHomeUnmuteOnVolumeUp(id receiver, SEL selector) {
    if (DNYTFeatureEnabled(DNYTPreviewsMutedKey)) return NO;
    return OriginalHomeUnmuteOnVolumeUp != NULL &&
        ((BOOL (*)(id, SEL))OriginalHomeUnmuteOnVolumeUp)(receiver, selector);
}

void DNYTInstallAutoplayHooks(void) {
    DNYTInstallInstanceHook(@"YTColdConfig", @"homeClientIosEnableUnmutedImpOnVolumeUp",
                              (IMP)DNYTHomeUnmuteOnVolumeUp, &OriginalHomeUnmuteOnVolumeUp);
    DNYTInstallInstanceHook(@"YTHotConfig", @"isInlineMutedEnabled",
                              (IMP)DNYTInlineMutedEnabled, &OriginalInlineMutedEnabled);
    DNYTInstallInstanceHook(@"YTInlineMutedPlaybackContainerController", @"isInlineMutedPlayBackEnabled",
                              (IMP)DNYTInlineMutedPlaybackEnabled, &OriginalInlineMutedPlaybackEnabled);
    DNYTInstallInstanceHook(@"YTWatchFlowController", @"playAutoplay",
                              (IMP)DNYTPlayAutoplay, &OriginalPlayAutoplay);
    DNYTInstallInstanceHook(@"YTQueueController", @"triggerPendingAutoplay",
                              (IMP)DNYTTriggerPendingAutoplay,
                              &OriginalTriggerPendingAutoplay);
    DNYTInstallInstanceHook(
        @"YTQueueController",
        @"advanceToNextWithAutoplay:isPlaybackControllerInternalTransition:"
         "unplayableVideoID:",
        (IMP)DNYTAdvanceToNext, &OriginalAdvanceToNext);
    DNYTInstallInstanceHook(@"YTWatchPlaybackController",
                              @"shouldAutonavToNextVideo",
                              (IMP)DNYTShouldAutonav, &OriginalShouldAutonav);

    NSString *const layer = @"YTWatchLayerViewController";
    DNYTInstallInstanceHook(layer, @"setWatchTransition:onAppStartup:",
                              (IMP)DNYTSetWatchTransitionStartup,
                              &OriginalSetWatchTransitionStartup);
    DNYTInstallInstanceHook(layer, @"insertOrUpdateSingleWatchTransition:",
                              (IMP)DNYTInsertOrUpdateSingle,
                              &OriginalInsertOrUpdateSingle);
    DNYTInstallInstanceHook(layer, @"setSingleWatchTransition:",
                              (IMP)DNYTSetSingleWatchTransition,
                              &OriginalSetSingleWatchTransition);
    DNYTInstallInstanceHook(@"UIApplication", @"sendEvent:",
                              (IMP)DNYTSendEvent, &OriginalSendEvent);

    DNYTInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"didPressNext:",
        (IMP)DNYTUserNextSender0, &OriginalUserNext[0]);
    DNYTInstallInstanceHook(
        @"YTMainAppControlsOverlayView", @"didPressNext:",
        (IMP)DNYTUserNextSender1, &OriginalUserNext[1]);
    DNYTInstallInstanceHook(
        @"YTWatchFloatingMiniplayerViewController", @"didTapNext",
        (IMP)DNYTUserNextVoid2, &OriginalUserNext[2]);
    DNYTInstallInstanceHook(
        @"YTPlaylistPanelController", @"didSelectEntryAtIndex:",
        (IMP)DNYTUserNextPanel, &OriginalUserNext[3]);
    DNYTInstallInstanceHook(
        @"YTWatchPreviousController",
        @"handleNextButtonWithFromNavigationEndpoint:",
        (IMP)DNYTUserNextEndpoint, &OriginalUserNext[4]);
    DNYTInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"didPressPlayerBarNext",
        (IMP)DNYTUserNextVoid5, &OriginalUserNext[5]);
    DNYTInstallInstanceHook(
        @"YTWatchController", @"didPressNextTrackLockscreenButton",
        (IMP)DNYTUserNextVoid6, &OriginalUserNext[6]);
    DNYTInstallInstanceHook(
        @"YTRemoteCommandHandler", @"handleNextTrackCommand:",
        (IMP)DNYTUserNextRemote, &OriginalUserNext[7]);
}
