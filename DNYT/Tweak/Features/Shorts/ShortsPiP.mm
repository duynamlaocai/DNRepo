#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DNYTDownloadPlayerController.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const DNYTShortsPiPKey = @"DNYT.Preference.Shorts.PiPDisabled";

static IMP DNYTShortsOrigAllowed;
static IMP DNYTShortsOrigEligible;
static IMP DNYTShortsOrigCanEnable;
static IMP DNYTOrigSetWatchViewLayout;

static NSString *const DNYTMiniplayerPiPKey = @"DNYT.Preference.Playback.MiniplayerPiPDisabled";
static __weak id DNYTWatchLayer;

static void DNYTSetWatchViewLayout(id self, SEL _cmd, long long layout) {
    ((void (*)(id, SEL, long long))DNYTOrigSetWatchViewLayout)(self, _cmd, layout);
    DNYTWatchLayer = self;
    DNYTDebugLog(@"pip", @"watch layout=%lld", layout);
}

// The watch page is collapsed into the miniplayer.
static BOOL DNYTMiniplayerBlocksPiP(void) {
    if (!DNYTFeatureEnabled(DNYTMiniplayerPiPKey)) return NO;
    id layer = DNYTWatchLayer;
    SEL expanded = NSSelectorFromString(@"isWatchExpanded");
    if (layer == nil || ![layer respondsToSelector:expanded]) return NO;
    BOOL blocked = !((BOOL (*)(id, SEL))objc_msgSend)(layer, expanded);
    DNYTDebugLog(@"pip", @"miniplayer block=%@", blocked ? @"YES" : @"NO");
    return blocked;
}

static id DNYTShortsPiPOwner(id controller) {
    Ivar ivar = class_getInstanceVariable(object_getClass(controller), "_delegate");
    if (ivar == NULL) return nil;
    const char *type = ivar_getTypeEncoding(ivar);
    if (type == NULL || type[0] != '@') return nil;
    return object_getIvar(controller, ivar);
}

static BOOL DNYTLibraryOwnsPiP(void) {
    DNYTDownloadPlaybackSession *session = DNYTDownloadPlaybackSession.existingSession;
    return session.currentURL != nil && session.player.rate != 0.0f;
}

BOOL DNYTPiPUserStartActive(void);

// "PiP Only With Button": nothing but the DNYT PiP button may start PiP.
// A PiP that is already open is left alone.
static BOOL DNYTPiPButtonOnlyBlocks(void) {
    if (!DNYTFeatureEnabled(DNYTPiPButtonOnlyKey)) return NO;
    BOOL blocked = !DNYTPiPUserStartActive();
    static BOOL lastBlocked;
    if (blocked != lastBlocked) {
        lastBlocked = blocked;
        DNYTDebugLog(@"pip", @"button-only block=%@", blocked ? @"YES" : @"NO");
    }
    return blocked;
}

static BOOL DNYTShortsBlocksPiP(id controller) {
    if (DNYTLibraryOwnsPiP()) return YES;
    if (DNYTPiPButtonOnlyBlocks()) return YES;
    if (DNYTMiniplayerBlocksPiP()) return YES;
    if (!DNYTFeatureEnabled(DNYTShortsPiPKey)) return NO;
    SEL parentSel = NSSelectorFromString(@"parentResponder");
    id current = DNYTShortsPiPOwner(controller);
    for (NSUInteger depth = 0; current != nil && depth < 10; depth++) {
        NSString *name = NSStringFromClass([current class]);
        if ([name containsString:@"Reel"] || [name containsString:@"Shorts"] ||
            DNYTPlayerIsShorts(current)) {
            return YES;
        }
        if (![current respondsToSelector:parentSel]) break;
        current = ((id (*)(id, SEL))objc_msgSend)(current, parentSel);
    }
    return NO;
}

// YouTube says no to PiP for free accounts outside the US; with DNYT PiP
// on, every video that isn't blocked above can use it.
static BOOL DNYTShortsAllowed(id self, SEL _cmd) {
    if (DNYTShortsBlocksPiP(self)) return NO;
    if (DNYTFeatureEnabled(DNYTPiPKey)) return YES;
    return ((BOOL (*)(id, SEL))DNYTShortsOrigAllowed)(self, _cmd);
}

static BOOL DNYTShortsEligible(id self, SEL _cmd) {
    if (DNYTShortsBlocksPiP(self)) return NO;
    BOOL eligible = ((BOOL (*)(id, SEL))DNYTShortsOrigEligible)(self, _cmd);
    if (!eligible && (DNYTFeatureEnabled(DNYTBackgroundPlaybackKey) || DNYTFeatureEnabled(DNYTPiPKey))) return YES;
    return eligible;
}

static BOOL DNYTShortsCanEnable(id self, SEL _cmd) {
    if (DNYTShortsBlocksPiP(self)) return NO;
    if (DNYTFeatureEnabled(DNYTPiPKey)) return YES;
    return ((BOOL (*)(id, SEL))DNYTShortsOrigCanEnable)(self, _cmd);
}

void DNYTInstallShortsPiPHooks(void) {
    NSString *pipClass = @"YTPlayerPIPController";
    DNYTInstallInstanceHook(pipClass, @"isPictureInPictureAllowed",
        (IMP)DNYTShortsAllowed, &DNYTShortsOrigAllowed);
    DNYTInstallInstanceHook(pipClass, @"isEligibleForPictureInPicture",
        (IMP)DNYTShortsEligible, &DNYTShortsOrigEligible);
    DNYTInstallInstanceHook(pipClass, @"canEnablePictureInPicture",
        (IMP)DNYTShortsCanEnable, &DNYTShortsOrigCanEnable);
    DNYTInstallInstanceHook(@"YTWatchLayerViewController", @"setWatchViewLayout:",
        (IMP)DNYTSetWatchViewLayout, &DNYTOrigSetWatchViewLayout);
}
