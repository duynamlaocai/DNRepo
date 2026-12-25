#import <UIKit/UIKit.h>
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../../UI/OverlayButtonHost.h"
#import "../../UI/Notice.h"
#import "../../Runtime/Localization.h"
#import "AudioTrackChoice.h"

#import <objc/message.h>
#import <objc/runtime.h>

// Smaller player, Shorts and comments options that each come down to one or
// two YouTube methods.

static BOOL DNYTOn(NSString *key) {
    return DNYTFeatureEnabled([@"DNYT.Preference." stringByAppendingString:key]);
}

static id DNYTGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return object != nil && [object respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

#pragma mark - Fullscreen title

static IMP OriginalTitleViewHidden;

static BOOL DNYTTitleViewHidden(id receiver, SEL selector) {
    if (DNYTOn(@"Player.FullscreenTitleHidden")) return YES;
    return ((BOOL (*)(id, SEL))OriginalTitleViewHidden)(receiver, selector);
}

#pragma mark - Time left

// 0: YouTube decides (tap to switch), 1: always time left, 2: never.
static NSInteger DNYTTimeLeftMode(void) {
    return [DNYTPreferenceObject(@"DNYT.Preference.Overlay.TimeLeft") integerValue];
}

static IMP OriginalSetShowsTimeLeft;

static void DNYTSetShowsTimeLeft(id receiver, SEL selector, BOOL show) {
    NSInteger mode = DNYTTimeLeftMode();
    if (mode == 1) show = YES;
    if (mode == 2) show = NO;
    ((void (*)(id, SEL, BOOL))OriginalSetShowsTimeLeft)(receiver, selector, show);
}

static IMP OriginalSetActiveSingleVideo;

static void DNYTSetActiveSingleVideo(id receiver, SEL selector, id video) {
    ((void (*)(id, SEL, id))OriginalSetActiveSingleVideo)(receiver, selector, video);
    if (DNYTTimeLeftMode() != 1) return;
    id bar = DNYTGet(receiver, @"playerBar");
    SEL setter = NSSelectorFromString(@"setShouldDisplayTimeRemaining:");
    if ([bar respondsToSelector:setter]) ((void (*)(id, SEL, BOOL))objc_msgSend)(bar, setter, YES);
}

#pragma mark - Chapter snapping

static IMP OriginalScrubToChapter;

static void DNYTScrubToChapter(id receiver, SEL selector, id bar, CGFloat time, BOOL snap) {
    if (DNYTOn(@"Player.ChapterSnapDisabled")) snap = NO;
    ((void (*)(id, SEL, id, CGFloat, BOOL))OriginalScrubToChapter)(receiver, selector, bar, time, snap);
}

#pragma mark - Audio track

// Dubbed videos start in your language. Audio Track plays the video's own audio or a
// language of your choice instead, and Skip Auto-Dubs never lets YouTube's auto-dub play.
// The video is loaded with the right track, so nothing else is heard first. If the player
// still selects another one, it is switched. A track picked by hand stays until the video
// is closed.
static NSString *const DNYTAudioTrackKey = @"DNYT.Preference.Playback.AudioTrack";

static BOOL DNYTAudioActive(void) {
    return DNYTFeatureEnabled(DNYTMasterEnabledKey) &&
        ([DNYTPreferenceObject(DNYTAudioTrackKey) integerValue] != DNYTAudioChoice::Default ||
         DNYTOn(@"Playback.AutoDubsSkipped"));
}

static BOOL DNYTAudioFlag(id track, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [track respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(track, selector);
}

static NSString *DNYTAudioIdentifier(id track) {
    NSString *identifier = DNYTGet(track, @"id_p");
    return [identifier isKindOfClass:NSString.class] ? identifier : @"";
}

static NSInteger DNYTAudioIndex(NSArray *tracks, NSString *identifier) {
    if (identifier.length == 0) return -1;
    for (NSUInteger i = 0; i < tracks.count; i++) {
        if ([DNYTAudioIdentifier(tracks[i]) isEqualToString:identifier]) return (NSInteger)i;
    }
    return -1;
}

// The index of the track the settings ask for, or -1 to leave what plays.
static int DNYTAudioTarget(NSArray *tracks, NSInteger playing, BOOL starting) {
    std::vector<DNYTAudioChoice::Track> choices;
    for (id track in tracks) {
        choices.push_back({DNYTAudioIdentifier(track).UTF8String ?: "", (bool)DNYTAudioFlag(track, @"isAutoDubbed")});
    }
    NSString *language = DNYTPreferenceObject(@"DNYT.Preference.Playback.AudioLanguage");
    if (![language isKindOfClass:NSString.class] || language.length == 0) language = DNYTYouTubeRequestLanguage();
    const auto mode = (DNYTAudioChoice::Mode)[DNYTPreferenceObject(DNYTAudioTrackKey) integerValue];
    return (starting ? DNYTAudioChoice::chooseStart : DNYTAudioChoice::choose)(
        choices, (int)playing, mode, language.UTF8String ?: "", DNYTOn(@"Playback.AutoDubsSkipped"));
}

// The last track picked by hand, and the video it was picked in. YouTube makes a new object
// each time a video is opened and keeps it when the player reloads, so opening the video
// again starts over.
static __weak id DNYTAudioPickedVideo;
static NSString *DNYTAudioPickedTrack;

// `media` is an MLVideo.
static NSString *DNYTAudioMediaID(id media) {
    NSString *identifier = DNYTGet(media, @"ID");
    return [identifier isKindOfClass:NSString.class] ? identifier : @"";
}

static NSString *DNYTAudioVideoID(id video) {
    return DNYTAudioMediaID(DNYTGet(DNYTGet(DNYTGet(video, @"videoData"), @"playbackData"), @"video"));
}

#pragma mark Before the video loads

static NSArray *DNYTAudioTracksOfMedia(id media) {
    id data = DNYTGet(DNYTGet(media, @"streamingData"), @"streamingData");
    NSArray *formats = DNYTGet(data, @"adaptiveFormatsArray");
    NSMutableArray *tracks = [NSMutableArray array];
    if (![formats isKindOfClass:NSArray.class]) return tracks;
    for (id format in formats) {
        id track = DNYTGet(format, @"audioTrack");
        NSString *identifier = DNYTAudioIdentifier(track);
        if (identifier.length != 0 && DNYTAudioIndex(tracks, identifier) < 0) [tracks addObject:track];
    }
    return tracks;
}

static id DNYTAudioStartTrack(id playerItem, id video) {
    if (!DNYTAudioActive()) return nil;
    id media = DNYTGet(playerItem, @"video");
    NSArray *tracks = DNYTAudioTracksOfMedia(media);
    if (tracks.count < 2) return nil;
    NSInteger target = -1;
    if (video != nil && video == DNYTAudioPickedVideo) {
        target = DNYTAudioIndex(tracks, DNYTAudioPickedTrack);
    } else {
        NSInteger expected = -1;
        for (NSUInteger i = 0; i < tracks.count && expected < 0; i++) {
            if (DNYTAudioFlag(tracks[i], @"audioIsDefault")) expected = (NSInteger)i;
        }
        target = DNYTAudioTarget(tracks, expected, YES);
    }
    return target >= 0 ? tracks[(NSUInteger)target] : nil;
}

// Set while YouTube builds the constraint a video is loaded with.
static thread_local __unsafe_unretained id DNYTAudioStarting;

static IMP OriginalAudioConstraintInit;
static IMP OriginalAudioInitialConstraints;
static IMP OriginalAudioQueueConstraints;

static id DNYTAudioConstraintInit(id receiver, SEL selector, id track, id quality, NSInteger reason, BOOL DRC) {
    if (DNYTAudioStarting != nil) track = DNYTAudioStarting;
    return ((id (*)(id, SEL, id, id, NSInteger, BOOL))OriginalAudioConstraintInit)(
        receiver, selector, track, quality, reason, DRC);
}

// `video` is nil for one loaded ahead of time. `settings` say if Stable Volume (DRC) is on.
static void DNYTAudioStart(id playerItem, id video, id settings, void (^original)(void)) {
    id track = DNYTAudioStartTrack(playerItem, video);
    DNYTAudioStarting = track;
    original();
    DNYTAudioStarting = nil;
    if (track == nil) return;
    NSString *identifier = DNYTAudioIdentifier(track);
    id constraint = DNYTGet(playerItem, @"audioFormatConstraint");
    BOOL set = [DNYTAudioIdentifier(DNYTGet(constraint, @"audioTrack")) isEqualToString:identifier];
    // YouTube builds no constraint when it has nothing to ask for. This is the one it builds
    // itself for a track alone: no quality config and reason 1.
    Class type = NSClassFromString(@"MLAudioFormatConstraint");
    SEL init = NSSelectorFromString(@"initWithAudioTrack:audioQualityConfig:formatSelectionReason:DRCEnabled:");
    SEL setter = NSSelectorFromString(@"setAudioFormatConstraint:");
    if (!set && constraint == nil && [type instancesRespondToSelector:init] && [playerItem respondsToSelector:setter]) {
        id made = ((id (*)(id, SEL, id, id, NSInteger, BOOL))objc_msgSend)(
            [type alloc], init, track, nil, 1, DNYTAudioFlag(settings, @"DRCEnabled"));
        ((void (*)(id, SEL, id))objc_msgSend)(playerItem, setter, made);
        set = YES;
    }
    DNYTDebugLog(@"audio", @"start %@ with %@ set=%d constraint=%@ quality=%@",
                   DNYTAudioMediaID(DNYTGet(playerItem, @"video")), identifier, set,
                   constraint == nil ? @"ours" : @"YouTube's",
                   DNYTGet(constraint, @"audioQualityConfig") == nil ? @"nil" : @"given");
}

static void DNYTAudioInitialConstraints(id receiver, SEL selector) {
    DNYTAudioStart(DNYTGet(receiver, @"playerItem"), receiver, DNYTGet(receiver, @"mediaStickySettings"), ^{
        ((void (*)(id, SEL))OriginalAudioInitialConstraints)(receiver, selector);
    });
}

// The next video in a queue, loaded ahead of time.
static void DNYTAudioQueueConstraints(id receiver, SEL selector, id playerItem, id settings) {
    DNYTAudioStart(playerItem, nil, settings, ^{
        ((void (*)(id, SEL, id, id))OriginalAudioQueueConstraints)(receiver, selector, playerItem, settings);
    });
}

#pragma mark While the video plays

@interface DNYTAudioState : NSObject {
@public
    DNYTAudioChoice::Progress progress;
}
@property(nonatomic, strong) id playing; // YTIAudioTrack the player last selected
@property(nonatomic, assign) BOOL scheduled;
@end

@implementation DNYTAudioState
@end

static const void *DNYTAudioStateKey = &DNYTAudioStateKey;
static BOOL DNYTAudioSwitching;

static DNYTAudioState *DNYTAudioStateFor(id controller) {
    DNYTAudioState *state = objc_getAssociatedObject(controller, DNYTAudioStateKey);
    if (state == nil) {
        state = [DNYTAudioState new];
        objc_setAssociatedObject(controller, DNYTAudioStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return state;
}

static id DNYTAudioIvar(id controller, NSString *name) {
    @try {
        return [controller valueForKey:name];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DNYTAudioCheckSoon(id controller, NSTimeInterval delay);

static void DNYTAudioCheck(id controller) {
    if (!DNYTAudioActive()) return;
    DNYTAudioState *state = DNYTAudioStateFor(controller);
    NSArray *tracks = DNYTAudioIvar(controller, @"_availableAudioTracks");
    SEL switcher = NSSelectorFromString(@"switchToAudioTrack:source:");
    if (![tracks isKindOfClass:NSArray.class] || tracks.count < 2 || ![controller respondsToSelector:switcher]) return;
    id video = DNYTAudioIvar(controller, @"_video");
    if (video != nil && video == DNYTAudioPickedVideo) state->progress.pickedByHand = true;

    // The selection can come before this controller listens, so ask the video first.
    id track = DNYTGet(DNYTGet(video, @"selectedAudioFormat"), @"audioTrack") ?: state.playing;
    const NSInteger playing = DNYTAudioIndex(tracks, DNYTAudioIdentifier(track));
    const int target = DNYTAudioTarget(tracks, playing, NO);
    NSString *wanted = target >= 0 ? DNYTAudioIdentifier(tracks[(NSUInteger)target]) : @"";
    NSString *constrained = DNYTAudioIdentifier(DNYTGet(DNYTGet(video, @"audioFormatConstraint"), @"audioTrack"));
    // A TV does not say what it is set to: ask it once.
    const BOOL accepted = ![video respondsToSelector:NSSelectorFromString(@"audioFormatConstraint")] ||
        [constrained isEqualToString:wanted];
    if (DNYTAudioChoice::nextStep(state->progress, playing >= 0, target, accepted) != DNYTAudioChoice::Request) return;

    DNYTDebugLog(@"audio", @"switch %@ from %@ to %@, constraint %@, request %d", DNYTAudioVideoID(video),
                   DNYTAudioIdentifier(track), wanted, constrained, state->progress.requests);
    DNYTAudioSwitching = YES;
    ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(controller, switcher, tracks[(NSUInteger)target], 0);
    DNYTAudioSwitching = NO;
    DNYTAudioCheckSoon(controller, 0.7);
}

// Never from inside the player's own callbacks.
static void DNYTAudioCheckSoon(id controller, NSTimeInterval delay) {
    DNYTAudioState *state = DNYTAudioStateFor(controller);
    if (delay == 0.0) {
        if (state.scheduled) return;
        state.scheduled = YES;
    }
    __weak id weakController = controller;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (delay == 0.0) state.scheduled = NO;
        id strong = weakController;
        if (strong != nil && DNYTAudioStateFor(strong) == state) DNYTAudioCheck(strong);
    });
}

static void DNYTAudioPicked(id video, id track) {
    if (video == nil) return;
    DNYTAudioPickedVideo = video;
    DNYTAudioPickedTrack = [DNYTAudioIdentifier(track) copy];
    DNYTDebugLog(@"audio", @"picked by hand: %@ in %@", DNYTAudioPickedTrack, DNYTAudioVideoID(video));
}

// The newer audio menu goes to the player directly. 1 is a pick by hand.
static IMP OriginalAudioPlayerSetTrack;

static void DNYTAudioPlayerSetTrack(id receiver, SEL selector, id track, NSInteger source) {
    if (source == 1 && !DNYTAudioSwitching) DNYTAudioPicked(DNYTGet(receiver, @"activeVideo"), track);
    ((void (*)(id, SEL, id, NSInteger))OriginalAudioPlayerSetTrack)(receiver, selector, track, source);
}

// The track controller, under its name now (0) and its older one (1).
static IMP OriginalAudioSetActiveVideo[2];
static IMP OriginalAudioSetFormats[2];
static IMP OriginalAudioFormatsChanged[2];
static IMP OriginalAudioFormatSelected[2];
static IMP OriginalAudioSwitchTrack[2];

template <int Kind>
static void DNYTAudioSetActiveVideo(id receiver, SEL selector, id video) {
    // YouTube also calls this again for the same video, and then does nothing.
    id current = DNYTAudioIvar(receiver, @"_video");
    if (video == nil || current != video) {
        objc_setAssociatedObject(receiver, DNYTAudioStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    ((void (*)(id, SEL, id))OriginalAudioSetActiveVideo[Kind])(receiver, selector, video);
    if (video != nil) DNYTAudioCheckSoon(receiver, 0.0);
}

template <int Kind>
static void DNYTAudioSetFormats(id receiver, SEL selector, id formats) {
    ((void (*)(id, SEL, id))OriginalAudioSetFormats[Kind])(receiver, selector, formats);
    DNYTAudioCheckSoon(receiver, 0.0);
}

template <int Kind>
static void DNYTAudioFormatsChanged(id receiver, SEL selector, id video, id formats) {
    ((void (*)(id, SEL, id, id))OriginalAudioFormatsChanged[Kind])(receiver, selector, video, formats);
    DNYTAudioCheckSoon(receiver, 0.0);
}

template <int Kind>
static void DNYTAudioFormatSelected(id receiver, SEL selector, id video, id format) {
    ((void (*)(id, SEL, id, id))OriginalAudioFormatSelected[Kind])(receiver, selector, video, format);
    id current = DNYTAudioIvar(receiver, @"_video");
    id track = DNYTGet(format, @"audioTrack");
    if (track == nil || (current != nil && current != video)) return;
    DNYTAudioStateFor(receiver).playing = track;
    DNYTAudioCheckSoon(receiver, 0.0);
}

template <int Kind>
static void DNYTAudioSwitchTrack(id receiver, SEL selector, id track, NSInteger source) {
    DNYTDebugLog(@"audio", @"track switch source=%ld %@ on %@", (long)source,
                   DNYTAudioSwitching ? @"(ours)" : @"(not ours)", NSStringFromClass([receiver class]));
    // 1 is a pick by hand. YouTube's own switches, such as 2 for videos made of several, are not.
    if (!DNYTAudioSwitching && source == 1) {
        DNYTAudioStateFor(receiver)->progress.pickedByHand = true;
        DNYTAudioPicked(DNYTAudioIvar(receiver, @"_video"), track);
    }
    ((void (*)(id, SEL, id, NSInteger))OriginalAudioSwitchTrack[Kind])(receiver, selector, track, source);
}

template <int Kind>
static void DNYTInstallAudioController(NSString *name) {
    DNYTInstallInstanceHook(name, @"setActiveVideo:", (IMP)DNYTAudioSetActiveVideo<Kind>,
                              &OriginalAudioSetActiveVideo[Kind]);
    DNYTInstallInstanceHook(name, @"setUserSelectableFormats:", (IMP)DNYTAudioSetFormats<Kind>,
                              &OriginalAudioSetFormats[Kind]);
    DNYTInstallInstanceHook(name, @"singleVideo:selectableAudioFormatsDidChange:", (IMP)DNYTAudioFormatsChanged<Kind>,
                              &OriginalAudioFormatsChanged[Kind]);
    DNYTInstallInstanceHook(name, @"singleVideo:didSelectAudioFormat:", (IMP)DNYTAudioFormatSelected<Kind>,
                              &OriginalAudioFormatSelected[Kind]);
    DNYTInstallInstanceHook(name, @"switchToAudioTrack:source:", (IMP)DNYTAudioSwitchTrack<Kind>,
                              &OriginalAudioSwitchTrack[Kind]);
}

static void DNYTInstallAudioTrack(void) {
    DNYTInstallInstanceHook(@"MLAudioFormatConstraint",
                              @"initWithAudioTrack:audioQualityConfig:formatSelectionReason:DRCEnabled:",
                              (IMP)DNYTAudioConstraintInit, &OriginalAudioConstraintInit);
    DNYTInstallInstanceHook(@"YTSingleVideoController", @"setInitialAudioAndVideoConstraints",
                              (IMP)DNYTAudioInitialConstraints, &OriginalAudioInitialConstraints);
    DNYTInstallClassHook(@"YTQueuePlayerUtil", @"setInitialFormatConstraintsOnPlayerItem:withMediaStickySettings:",
                           (IMP)DNYTAudioQueueConstraints, &OriginalAudioQueueConstraints);
    DNYTInstallInstanceHook(@"YTPlayerViewController", @"setAudioTrack:source:",
                              (IMP)DNYTAudioPlayerSetTrack, &OriginalAudioPlayerSetTrack);
    DNYTInstallAudioController<0>(@"YTAudioTrackSwitchControllerImpl");
    DNYTInstallAudioController<1>(@"YTAudioTrackSwitchController");
}

#pragma mark - Shorts

static IMP OriginalReelTopBarMove;
static IMP OriginalReelTopBarSetHidden;

// What YouTube last asked for, so turning Remove Top Bar off can show the bar again right away.
static const void *DNYTReelTopBarWantsHiddenKey = &DNYTReelTopBarWantsHiddenKey;
static NSHashTable<UIView *> *DNYTReelTopBars;

static void DNYTApplyReelTopBar(UIView *bar) {
    BOOL wanted = [objc_getAssociatedObject(bar, DNYTReelTopBarWantsHiddenKey) boolValue];
    ((void (*)(id, SEL, BOOL))OriginalReelTopBarSetHidden)(bar, @selector(setHidden:),
                                                           wanted || DNYTOn(@"Shorts.TopBarHidden"));
}

static void DNYTReelTopBarMove(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalReelTopBarMove)(receiver, selector);
    if (receiver.window == nil) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        DNYTReelTopBars = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:DNYTPreferencesDidChangeNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (![note.userInfo[@"key"] isEqual:@"DNYT.Preference.Shorts.TopBarHidden"]) return;
            for (UIView *bar in DNYTReelTopBars.allObjects) DNYTApplyReelTopBar(bar);
        }];
    });
    [DNYTReelTopBars addObject:receiver];
    DNYTApplyReelTopBar(receiver);
}

static void DNYTReelTopBarSetHidden(id receiver, SEL selector, BOOL hidden) {
    objc_setAssociatedObject(receiver, DNYTReelTopBarWantsHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))OriginalReelTopBarSetHidden)(receiver, selector,
                                                           hidden || DNYTOn(@"Shorts.TopBarHidden"));
}

// "Add a comment" box some Shorts show along the bottom.
static IMP OriginalSetBottomActionBar;

static void DNYTSetBottomActionBar(id receiver, SEL selector, id view) {
    if (DNYTOn(@"Shorts.CommentBoxHidden")) return;
    ((void (*)(id, SEL, id))OriginalSetBottomActionBar)(receiver, selector, view);
}

#pragma mark - Comments header

static IMP OriginalPanelHeaderLayout;

static void DNYTPanelHeaderLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalPanelHeaderLayout)(receiver, selector);
    if (DNYTOn(@"Comments.InfoHidden")) {
        UIView *info = DNYTGet(receiver, @"informationButton");
        if ([info isKindOfClass:UIView.class]) info.hidden = YES;
    }
    if (DNYTOn(@"Comments.SortHidden")) {
        UIView *sort = DNYTGet(receiver, @"sortFilterMenuButton");
        if ([sort isKindOfClass:UIView.class]) sort.hidden = YES;
    }
    if (DNYTOn(@"Comments.CommunityHidden")) {
        for (UIView *button in receiver.subviews) {
            if (![NSStringFromClass(button.class) isEqualToString:@"YTQTMButton"]) continue;
            id renderer = nil;
            @try {
                renderer = [button valueForKey:@"_buttonRenderer"];
            } @catch (__unused NSException *exception) {
                continue;
            }
            if ([[renderer description] containsString:@"FEcommunity_page"]) button.hidden = YES;
        }
    }
}

#pragma mark - Mute, Share and Copy Link buttons

void DNYTShareLinkNatively(NSURL *URL, UIView *source);

static UIViewController *DNYTControllerOf(UIView *view, NSString *className) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        if ([NSStringFromClass(responder.class) isEqualToString:className]) return (UIViewController *)responder;
        if ([responder isKindOfClass:UIViewController.class]) {
            for (UIViewController *parent = (UIViewController *)responder; parent != nil; parent = parent.parentViewController) {
                if ([NSStringFromClass(parent.class) isEqualToString:className]) return parent;
            }
        }
    }
    return nil;
}

static id DNYTPlayerFor(UIView *view) {
    return DNYTControllerOf(view, @"YTPlayerViewController");
}

static const void *DNYTMutedKey = &DNYTMutedKey;

// Muted by our button: kept on the player, as YouTube has no getter for it.
static BOOL DNYTPlayerMuted(id player) {
    return player != nil && [objc_getAssociatedObject(player, DNYTMutedKey) boolValue];
}

static void DNYTSetMuteIcon(UIButton *button, BOOL muted) {
    UIImage *image = [UIImage systemImageNamed:muted ? @"speaker.slash.fill" : @"speaker.wave.2.fill"];
    [button setImage:image forState:UIControlStateNormal];
}

@interface DNYTPlayerExtraTarget : NSObject
+ (instancetype)shared;
@end

@implementation DNYTPlayerExtraTarget

+ (instancetype)shared {
    static DNYTPlayerExtraTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [DNYTPlayerExtraTarget new]; });
    return target;
}

- (void)mute:(UIButton *)button {
    id player = DNYTPlayerFor(button);
    SEL setter = NSSelectorFromString(@"setMuted:");
    if (![player respondsToSelector:setter]) return;
    BOOL muted = !DNYTPlayerMuted(player);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(player, setter, muted);
    id video = DNYTGet(player, @"activeVideo");
    if ([video respondsToSelector:setter]) ((void (*)(id, SEL, BOOL))objc_msgSend)(video, setter, muted);
    objc_setAssociatedObject(player, DNYTMutedKey, @(muted), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTSetMuteIcon(button, muted);
    SEL getter = NSSelectorFromString(@"isMuted");
    DNYTDebugLog(@"mute", @"set %d video=%@ reads=%d", muted, NSStringFromClass([video class]),
                   [video respondsToSelector:getter] ? ((BOOL (*)(id, SEL))objc_msgSend)(video, getter) : -1);
}

- (void)share:(UIButton *)button {
    // The iOS share sheet: the player's own share only offers Copy Link.
    NSString *videoID = DNYTGet(DNYTPlayerFor(button), @"currentVideoID");
    DNYTDebugLog(@"share", @"button video=%@", videoID);
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) return;
    DNYTShareLinkNatively([NSURL URLWithString:[@"https://youtu.be/" stringByAppendingString:videoID]], button);
}

- (void)copyLink:(UIButton *)button {
    id player = DNYTPlayerFor(button);
    NSString *videoID = DNYTGet(player, @"currentVideoID");
    if (![videoID isKindOfClass:NSString.class] || videoID.length == 0) return;
    double time = 0.0;
    SEL timeSelector = NSSelectorFromString(@"currentVideoMediaTime");
    if ([player respondsToSelector:timeSelector]) time = ((double (*)(id, SEL))objc_msgSend)(player, timeSelector);
    NSString *link = time >= 1.0
        ? [NSString stringWithFormat:@"https://youtu.be/%@?t=%ld", videoID, (long)time]
        : [NSString stringWithFormat:@"https://youtu.be/%@", videoID];
    UIPasteboard.generalPasteboard.string = link;
    DNYTShowNotice(DNYTLocalized(@"Link copied"));
}

@end

static void DNYTRegisterExtraButtons(void) {
    DNYTRegisterOverlayConfigurator(@"mute", ^(UIView *overlay, UIStackView *stack) {
        UIButton *button = DNYTOverlayButton(stack, @"DNYT Mute", @"speaker.wave.2.fill",
                                               DNYTPlayerExtraTarget.shared, @selector(mute:));
        button.hidden = !DNYTOn(@"Player.MuteButton");
        if (!button.hidden) DNYTSetMuteIcon(button, DNYTPlayerMuted(DNYTPlayerFor(overlay)));
    });
    DNYTRegisterOverlayConfigurator(@"share", ^(__unused UIView *overlay, UIStackView *stack) {
        UIButton *button = DNYTOverlayButton(stack, @"DNYT Share", @"square.and.arrow.up",
                                               DNYTPlayerExtraTarget.shared, @selector(share:));
        button.hidden = !DNYTOn(@"Player.ShareButton");
    });
    DNYTRegisterOverlayConfigurator(@"copylink", ^(__unused UIView *overlay, UIStackView *stack) {
        UIButton *button = DNYTOverlayButton(stack, @"DNYT Copy Link", @"link",
                                               DNYTPlayerExtraTarget.shared, @selector(copyLink:));
        button.hidden = !DNYTOn(@"Player.CopyLinkButton");
    });
}

#pragma mark - Hints and top bar

// Disable Hints: YouTube's own "hints disabled" setting, kept on.
static IMP DNYTHintOriginals[6];

#define DNYT_HINT_GETTER(index) \
    static BOOL DNYTHintsDisabled##index(id receiver, SEL selector) { \
        if (DNYTOn(@"General.HintsDisabled")) return YES; \
        return ((BOOL (*)(id, SEL))DNYTHintOriginals[index])(receiver, selector); \
    }
#define DNYT_HINT_SETTER(index) \
    static void DNYTSetHintsDisabled##index(id receiver, SEL selector, BOOL value) { \
        ((void (*)(id, SEL, BOOL))DNYTHintOriginals[index])(receiver, selector, \
            value || DNYTOn(@"General.HintsDisabled")); \
    }
DNYT_HINT_GETTER(0)
DNYT_HINT_GETTER(1)
DNYT_HINT_GETTER(2)
DNYT_HINT_SETTER(3)
DNYT_HINT_SETTER(4)
DNYT_HINT_SETTER(5)

#pragma mark - Install

void DNYTInstallPlayerExtrasHooks(void) {
    DNYTRegisterExtraButtons();
    NSArray<NSString *> *settingsClasses = @[@"YTSettings", @"YTSettingsImpl", @"YTUserDefaults"];
    IMP getters[3] = {(IMP)DNYTHintsDisabled0, (IMP)DNYTHintsDisabled1, (IMP)DNYTHintsDisabled2};
    IMP setters[3] = {(IMP)DNYTSetHintsDisabled3, (IMP)DNYTSetHintsDisabled4, (IMP)DNYTSetHintsDisabled5};
    for (NSUInteger index = 0; index < 3; index++) {
        DNYTInstallInstanceHook(settingsClasses[index], @"areHintsDisabled", getters[index], &DNYTHintOriginals[index]);
        DNYTInstallInstanceHook(settingsClasses[index], @"setHintsDisabled:", setters[index], &DNYTHintOriginals[index + 3]);
    }
    DNYTInstallInstanceHook(@"YTMainAppControlsOverlayView", @"titleViewHidden",
                              (IMP)DNYTTitleViewHidden, &OriginalTitleViewHidden);
    DNYTInstallInstanceHook(@"YTInlinePlayerBarContainerView", @"setShouldDisplayTimeRemaining:",
                              (IMP)DNYTSetShowsTimeLeft, &OriginalSetShowsTimeLeft);
    DNYTInstallInstanceHook(@"YTPlayerBarController", @"setActiveSingleVideo:",
                              (IMP)DNYTSetActiveSingleVideo, &OriginalSetActiveSingleVideo);
    DNYTInstallInstanceHook(@"YTInlinePlayerBarContainerView",
                              @"inlinePlayerBarView:didScrubToChapteredTime:shouldSnap:",
                              (IMP)DNYTScrubToChapter, &OriginalScrubToChapter);
    DNYTInstallAudioTrack();
    DNYTInstallInstanceHook(@"YTReelTopBarView", @"didMoveToWindow",
                              (IMP)DNYTReelTopBarMove, &OriginalReelTopBarMove);
    DNYTInstallInstanceHook(@"YTReelTopBarView", @"setHidden:",
                              (IMP)DNYTReelTopBarSetHidden, &OriginalReelTopBarSetHidden);
    DNYTInstallInstanceHook(@"YTReelWatchRootView", @"setBottomActionBarView:",
                              (IMP)DNYTSetBottomActionBar, &OriginalSetBottomActionBar);
    DNYTInstallInstanceHook(@"YTEngagementPanelHeaderView", @"layoutSubviews",
                              (IMP)DNYTPanelHeaderLayout, &OriginalPanelHeaderLayout);
}
