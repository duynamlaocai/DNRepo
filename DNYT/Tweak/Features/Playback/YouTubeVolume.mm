// YouTube's own volume, separate from the phone's. The player's audio objects
// get their volume multiplied by this level, so it can go quieter than the
// phone or louder than 100%. The level is saved, and only applies while a
// gesture side is set to YouTube Volume Boost.
#import "YouTubeVolume.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import <AVFoundation/AVFoundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const DNYTYouTubeVolumeLevelKey = @"DNYT.Preference.Gestures.YouTubeVolumeLevel";
static const NSInteger DNYTYouTubeVolumeAction = 5;

static double DNYTYouTubeVolumeLevel = 1.0;
static BOOL DNYTYouTubeVolumeOn;
static NSHashTable *DNYTYouTubeVolumeTargets;
static const void *DNYTYouTubeVolumeBaseKey = &DNYTYouTubeVolumeBaseKey;

static IMP OriginalRendererSetVolume;
static IMP OriginalPlayerSetVolume;
static IMP OriginalRendererInit;
static IMP OriginalPlayerInit;
static IMP OriginalPlayerInitWithItem;
static IMP OriginalSynchronizerAddRenderer;

double DNYTYouTubeVolumeMax(void) {
    double max = [DNYTPreferenceObject(@"DNYT.Preference.Gestures.YouTubeVolumeMax") doubleValue];
    return max >= 1.0 ? MIN(8.0, max) : 4.0;
}

double DNYTYouTubeVolume(void) {
    return DNYTYouTubeVolumeLevel;
}

static BOOL DNYTYouTubeVolumeGestureOn(void) {
    return [DNYTPreferenceObject(@"DNYT.Preference.Gestures.LeftAction") integerValue] == DNYTYouTubeVolumeAction ||
        [DNYTPreferenceObject(@"DNYT.Preference.Gestures.RightAction") integerValue] == DNYTYouTubeVolumeAction;
}

// The multiplier actually used on the player: 100% while the gesture is off.
static double DNYTYouTubeVolumeEffective(void) {
    return DNYTYouTubeVolumeOn ? DNYTYouTubeVolumeLevel : 1.0;
}

static IMP DNYTYouTubeVolumeOriginal(id target) {
    return [target isKindOfClass:AVPlayer.class] ? OriginalPlayerSetVolume : OriginalRendererSetVolume;
}

static float DNYTYouTubeVolumeBase(id target) {
    NSNumber *base = objc_getAssociatedObject(target, DNYTYouTubeVolumeBaseKey);
    return base != nil ? base.floatValue : 1.0f;
}

static void DNYTYouTubeVolumeApply(id target) {
    IMP original = DNYTYouTubeVolumeOriginal(target);
    if (original == NULL) return;
    float volume = (float)(DNYTYouTubeVolumeBase(target) * DNYTYouTubeVolumeEffective());
    ((void (*)(id, SEL, float))original)(target, @selector(setVolume:), volume);
}

static void DNYTYouTubeVolumeTrack(id target) {
    if (target == nil) return;
    @synchronized (DNYTYouTubeVolumeTargets) {
        if ([DNYTYouTubeVolumeTargets containsObject:target]) return;
        [DNYTYouTubeVolumeTargets addObject:target];
    }
    // A player made after the level changed starts at the level too.
    if (DNYTYouTubeVolumeEffective() != 1.0) {
        dispatch_async(dispatch_get_main_queue(), ^{ DNYTYouTubeVolumeApply(target); });
    }
}

static void DNYTYouTubeVolumeApplyAll(void) {
    NSArray *targets;
    @synchronized (DNYTYouTubeVolumeTargets) {
        targets = DNYTYouTubeVolumeTargets.allObjects;
    }
    for (id target in targets) DNYTYouTubeVolumeApply(target);
    DNYTDebugLog(@"ytvolume", @"level %.0f%% on=%d on %lu players",
                   DNYTYouTubeVolumeLevel * 100.0, DNYTYouTubeVolumeOn, (unsigned long)targets.count);
}

void DNYTSetYouTubeVolume(double level) {
    level = MIN(DNYTYouTubeVolumeMax(), MAX(0.0, level));
    if (fabs(level - DNYTYouTubeVolumeLevel) < 0.001) return;
    DNYTYouTubeVolumeLevel = level;
    // Saved straight to defaults so a swipe doesn't post a change per step.
    [NSUserDefaults.standardUserDefaults setDouble:level forKey:DNYTYouTubeVolumeLevelKey];
    DNYTYouTubeVolumeApplyAll();
}

static void DNYTYouTubeVolumeRefresh(BOOL apply) {
    BOOL on = DNYTYouTubeVolumeGestureOn();
    double level = MIN(DNYTYouTubeVolumeMax(), DNYTYouTubeVolumeLevel);
    if (on == DNYTYouTubeVolumeOn && fabs(level - DNYTYouTubeVolumeLevel) < 0.001) return;
    DNYTYouTubeVolumeOn = on;
    DNYTYouTubeVolumeLevel = level;
    if (apply) DNYTYouTubeVolumeApplyAll();
}

static void DNYTRendererSetVolume(id self, SEL _cmd, float volume) {
    objc_setAssociatedObject(self, DNYTYouTubeVolumeBaseKey, @(volume), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTYouTubeVolumeTrack(self);
    ((void (*)(id, SEL, float))OriginalRendererSetVolume)(self, _cmd, (float)(volume * DNYTYouTubeVolumeEffective()));
}

static void DNYTPlayerSetVolume(id self, SEL _cmd, float volume) {
    objc_setAssociatedObject(self, DNYTYouTubeVolumeBaseKey, @(volume), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTYouTubeVolumeTrack(self);
    ((void (*)(id, SEL, float))OriginalPlayerSetVolume)(self, _cmd, (float)(volume * DNYTYouTubeVolumeEffective()));
}

static id DNYTRendererInit(id self, SEL _cmd) {
    id result = ((id (*)(id, SEL))OriginalRendererInit)(self, _cmd);
    DNYTYouTubeVolumeTrack(result);
    return result;
}

static id DNYTPlayerInit(id self, SEL _cmd) {
    id result = ((id (*)(id, SEL))OriginalPlayerInit)(self, _cmd);
    DNYTYouTubeVolumeTrack(result);
    return result;
}

static id DNYTPlayerInitWithItem(id self, SEL _cmd, id item) {
    id result = ((id (*)(id, SEL, id))OriginalPlayerInitWithItem)(self, _cmd, item);
    DNYTYouTubeVolumeTrack(result);
    return result;
}

static void DNYTSynchronizerAddRenderer(id self, SEL _cmd, id renderer) {
    ((void (*)(id, SEL, id))OriginalSynchronizerAddRenderer)(self, _cmd, renderer);
    if ([renderer isKindOfClass:AVSampleBufferAudioRenderer.class]) DNYTYouTubeVolumeTrack(renderer);
}

void DNYTInstallYouTubeVolumeHooks(void) {
    DNYTYouTubeVolumeTargets = [NSHashTable weakObjectsHashTable];
    id saved = [NSUserDefaults.standardUserDefaults objectForKey:DNYTYouTubeVolumeLevelKey];
    if ([saved isKindOfClass:NSNumber.class]) DNYTYouTubeVolumeLevel = MAX(0.0, [saved doubleValue]);
    DNYTYouTubeVolumeRefresh(NO);
    [NSNotificationCenter.defaultCenter addObserverForName:DNYTPreferencesDidChangeNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        DNYTYouTubeVolumeRefresh(YES);
    }];
    DNYTInstallInstanceHook(@"AVSampleBufferAudioRenderer", @"setVolume:",
                              (IMP)DNYTRendererSetVolume, &OriginalRendererSetVolume);
    DNYTInstallInstanceHook(@"AVSampleBufferAudioRenderer", @"init",
                              (IMP)DNYTRendererInit, &OriginalRendererInit);
    DNYTInstallInstanceHook(@"AVSampleBufferRenderSynchronizer", @"addRenderer:",
                              (IMP)DNYTSynchronizerAddRenderer, &OriginalSynchronizerAddRenderer);
    DNYTInstallInstanceHook(@"AVPlayer", @"setVolume:",
                              (IMP)DNYTPlayerSetVolume, &OriginalPlayerSetVolume);
    DNYTInstallInstanceHook(@"AVPlayer", @"init",
                              (IMP)DNYTPlayerInit, &OriginalPlayerInit);
    DNYTInstallInstanceHook(@"AVPlayer", @"initWithPlayerItem:",
                              (IMP)DNYTPlayerInitWithItem, &OriginalPlayerInitWithItem);
}
