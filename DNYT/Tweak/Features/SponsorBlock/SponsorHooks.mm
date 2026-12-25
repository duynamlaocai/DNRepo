#import "SponsorClient.h"
#import "SponsorPreferences.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"
#import "../../UI/Assets.h"
#import "../Interface/AiSList.h"

#import <QuartzCore/QuartzCore.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

static IMP OriginalDidActivateVideo;
static IMP OriginalSingleVideoTimeChanged;
static IMP OriginalMutatedVideoTimeChanged;
static IMP OriginalPlayerBarLayout;
static IMP OriginalMiniplayerBarLayout;

static const void *DNYTSponsorSegmentsAssociation = &DNYTSponsorSegmentsAssociation;
static const void *DNYTSponsorVideoAssociation = &DNYTSponsorVideoAssociation;
static const void *DNYTSponsorSkippedAssociation = &DNYTSponsorSkippedAssociation;
static const void *DNYTSponsorMarkerAssociation = &DNYTSponsorMarkerAssociation;
static const void *DNYTSponsorRenderedSegmentsAssociation = &DNYTSponsorRenderedSegmentsAssociation;
static const void *DNYTSponsorMarkerBoundsAssociation = &DNYTSponsorMarkerBoundsAssociation;
static const void *DNYTSponsorMarkerDurationAssociation = &DNYTSponsorMarkerDurationAssociation;
static __weak id DNYTCurrentSponsorController;
static const void *DNYTSponsorWhitelistedAssociation = &DNYTSponsorWhitelistedAssociation;
static const void *DNYTSponsorHandleAssociation = &DNYTSponsorHandleAssociation;
static NSString * const DNYTSponsorWhitelistKey = @"DNYT.Preference.SponsorBlock.Whitelist";
static NSHashTable<UIView *> *DNYTSponsorBars;
static BOOL DNYTSponsorTimeUpdatesEnabled;
static BOOL DNYTPlaybackTimeNotificationsNeeded;
static id DNYTPlaybackPreferenceObserver;

static void DNYTRefreshPlaybackTimePreferenceState(void) {
    DNYTSponsorTimeUpdatesEnabled =
        DNYTFeatureEnabled(DNYTSponsorBlockKey);
    DNYTPlaybackTimeNotificationsNeeded =
        DNYTFeatureEnabled(@"autoSkipShorts") ||
        DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LoopDisabled") ||
        DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LimitEnabled") ||
        DNYTFeatureEnabled(DNYTSpeedKey) ||
        DNYTFeatureEnabled(@"DNYT.Preference.Player.StartRate") ||
        DNYTFeatureEnabled(@"DNYT.Preference.Shorts.PlaybackRate") ||
        DNYTFeatureEnabled(DNYTSleepTimerKey) ||
        DNYTFeatureEnabled(@"DNYT.Preference.Playback.LocalQueue") ||
        DNYTFeatureEnabled(@"DNYT.Preference.Player.ExitFullscreenAtEnd");
}

static void DNYTPublishPlaybackTime(id receiver, double time) {
    if (!DNYTPlaybackTimeNotificationsNeeded) return;
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"DNYTPlaybackTimeDidChange"
        object:receiver
        userInfo:@{@"time": @(time)}];
}

static id DNYTObjectMessage(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (receiver == nil || ![receiver respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
}

static double DNYTDoubleMessage(id receiver, NSArray<NSString *> *selectorNames) {
    for (NSString *selectorName in selectorNames) {
        SEL selector = NSSelectorFromString(selectorName);
        if ([receiver respondsToSelector:selector]) {
            return ((double (*)(id, SEL))objc_msgSend)(receiver, selector);
        }
    }
    return 0.0;
}

static NSString *DNYTVideoIDFromObject(id object) {
    if ([object isKindOfClass:NSString.class]) {
        return object;
    }
    for (NSString *selector in @[@"videoID", @"videoId", @"currentVideoID", @"identifier"]) {
        id value = DNYTObjectMessage(object, selector);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            return value;
        }
    }
    id details = DNYTObjectMessage(object, @"videoDetails");
    if (details != nil && details != object) {
        return DNYTVideoIDFromObject(details);
    }
    return nil;
}

static BOOL DNYTSponsorFeedbackEnabled(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.SponsorBlock.AudioFeedback");
}

static NSString *DNYTSponsorCategoryTitle(NSString *category) {
    for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
        if ([definition[@"id"] isEqualToString:category]) return definition[@"title"];
    }
    return DNYTLocalized(@"Sponsor");
}

static UIViewController *DNYTTopController(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) {
                window = candidate;
                break;
            }
        }
    }
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController != nil) {
        controller = controller.presentedViewController;
    }
    if ([controller isKindOfClass:UINavigationController.class]) {
        controller = ((UINavigationController *)controller).visibleViewController;
    } else if ([controller isKindOfClass:UITabBarController.class]) {
        controller = ((UITabBarController *)controller).selectedViewController;
    }
    return controller;
}

static void DNYTSeekToTime(id controller, double time) {
    SEL selector = NSSelectorFromString(@"seekToTime:");
    if ([controller respondsToSelector:selector]) {
        ((void (*)(id, SEL, double))objc_msgSend)(controller, selector, time);
    }
}

static UIVisualEffectView *DNYTSponsorBannerGlass(UIView *banner) {
    for (UIView *subview in banner.subviews) {
        if ([subview isKindOfClass:UIVisualEffectView.class]) return (UIVisualEffectView *)subview;
    }
    return nil;
}

static const void *DNYTSponsorBannerExpired = &DNYTSponsorBannerExpired;

static void DNYTFadeOutSponsorBanner(UIView *banner) {
    if (banner == nil || banner.superview == nil) return;
    for (UIGestureRecognizer *gesture in banner.gestureRecognizers) {
        if (gesture.state == UIGestureRecognizerStateBegan || gesture.state == UIGestureRecognizerStateChanged) {
            objc_setAssociatedObject(banner, DNYTSponsorBannerExpired, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
    }
    UIVisualEffectView *glass = DNYTSponsorBannerGlass(banner);
    [UIView animateWithDuration:0.25 delay:0.0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseIn
                     animations:^{
        banner.alpha = 0.0;
        banner.transform = CGAffineTransformScale(banner.transform, 0.96, 0.96);
        glass.effect = nil;
    } completion:^(__unused BOOL finished) {
        [banner removeFromSuperview];
    }];
}

static void DNYTFadeInSponsorBanner(UIView *banner) {
    UIVisualEffectView *glass = DNYTSponsorBannerGlass(banner);
    UIVisualEffect *effect = glass.effect;
    [banner.superview layoutIfNeeded];
    banner.alpha = 0.0;
    banner.transform = CGAffineTransformMakeScale(0.96, 0.96);
    glass.effect = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 delay:0.0
                            options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            banner.alpha = 1.0;
            banner.transform = CGAffineTransformIdentity;
            glass.effect = effect;
        } completion:nil];
    });
}

@interface DNYTSponsorBannerSwipe : NSObject
+ (instancetype)shared;
- (void)panned:(UIPanGestureRecognizer *)pan;
@end

@implementation DNYTSponsorBannerSwipe
+ (instancetype)shared {
    static DNYTSponsorBannerSwipe *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [DNYTSponsorBannerSwipe new]; });
    return shared;
}
- (void)panned:(UIPanGestureRecognizer *)pan {
    UIView *banner = pan.view;
    CGPoint move = [pan translationInView:banner.superview];
    CGFloat dx = move.x;
    CGFloat dy = MAX(move.y, 0.0);
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        CGFloat distance = MAX(fabs(dx), dy);
        banner.transform = CGAffineTransformMakeTranslation(dx, dy);
        banner.alpha = MAX(0.2, 1.0 - distance / 160.0);
        return;
    }
    if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled) return;
    CGPoint velocity = [pan velocityInView:banner.superview];
    BOOL sideways = fabs(dx) > 70.0 || fabs(velocity.x) > 600.0;
    BOOL down = dy > 30.0 || velocity.y > 400.0;
    if (pan.state == UIGestureRecognizerStateEnded && (sideways || down)) {
        CGAffineTransform away = sideways
            ? CGAffineTransformMakeTranslation((dx < 0 ? -1.0 : 1.0) * banner.superview.bounds.size.width, dy)
            : CGAffineTransformMakeTranslation(dx, dy + 120.0);
        banner.userInteractionEnabled = NO;
        [UIView animateWithDuration:0.22 delay:0.0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            banner.transform = away;
            banner.alpha = 0.0;
        } completion:^(__unused BOOL finished) {
            [banner removeFromSuperview];
        }];
        return;
    }
    if ([objc_getAssociatedObject(banner, DNYTSponsorBannerExpired) boolValue]) {
        DNYTFadeOutSponsorBanner(banner);
        return;
    }
    [UIView animateWithDuration:0.35 delay:0.0 usingSpringWithDamping:0.75 initialSpringVelocity:0.0
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{
        banner.transform = CGAffineTransformIdentity;
        banner.alpha = 1.0;
    } completion:nil];
}
@end

static void DNYTAddSponsorBannerSwipe(UIView *banner) {
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:DNYTSponsorBannerSwipe.shared action:@selector(panned:)];
    pan.cancelsTouchesInView = YES;
    [banner addGestureRecognizer:pan];
}

@interface DNYTSponsorUndoTarget : NSObject
+ (instancetype)sharedTarget;
@property(nonatomic, weak) id controller;
@property(nonatomic, assign) double startTime;
@property(nonatomic, weak) UIView *banner;
- (void)unskip;
@end

@implementation DNYTSponsorUndoTarget
+ (instancetype)sharedTarget {
    static DNYTSponsorUndoTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTSponsorUndoTarget new]; });
    return target;
}
- (void)unskip {
    id controller = self.controller;
    if (controller != nil) {
        DNYTSeekToTime(controller, self.startTime);
    }
    DNYTFadeOutSponsorBanner(self.banner);
}
@end

static void DNYTShowSponsorSkippedHUD(id controller, double start, NSString *category) {
    NSInteger notificationMode = DNYTSponsorNotificationMode();
    if (notificationMode == 2) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = DNYTTopController();
        if (presenter.view.window == nil) {
            return;
        }
        DNYTSponsorUndoTarget *target = DNYTSponsorUndoTarget.sharedTarget;
        DNYTFadeOutSponsorBanner(target.banner);
        UIView *banner = [UIView new];
        banner.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
        banner.layer.cornerRadius = 12.0;
        banner.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *label = [UILabel new];
        label.text = [NSString stringWithFormat:@"%@ %@",
                      DNYTSponsorCategoryTitle(category),
                      DNYTLocalized(@"segment skipped")];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        UIButton *undo = [UIButton buttonWithType:UIButtonTypeSystem];
        [undo setTitle:DNYTLocalized(@"Unskip") forState:UIControlStateNormal];
        [undo setTitleColor:DNYTAccentColor() forState:UIControlStateNormal];
        undo.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        [undo addTarget:target action:@selector(unskip)
            forControlEvents:UIControlEventTouchUpInside];
        NSArray *views = notificationMode == 0 ? @[label, undo] : @[label];
        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:views];
        content.axis = UILayoutConstraintAxisHorizontal;
        content.alignment = UIStackViewAlignmentCenter;
        content.spacing = 18.0;
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [banner addSubview:content];
        DNYTApplyGlassBackground(banner, YES);
        [presenter.view addSubview:banner];
        UILayoutGuide *safe = presenter.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [banner.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            [banner.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-54.0],
            [banner.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-28.0],
            [content.topAnchor constraintEqualToAnchor:banner.topAnchor constant:11.0],
            [content.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor constant:16.0],
            [content.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor constant:-12.0],
            [content.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor constant:-11.0]
        ]];
        target.controller = controller;
        target.startTime = start;
        target.banner = banner;
        DNYTAddSponsorBannerSwipe(banner);
        DNYTFadeInSponsorBanner(banner);
        NSTimeInterval duration = notificationMode == 0
            ? DNYTSponsorUnskipAlertDuration()
            : DNYTSponsorSkipAlertDuration();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(duration * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (target.banner == banner) {
                    DNYTFadeOutSponsorBanner(banner);
                }
            });
    });
}

static void DNYTPerformSponsorSkip(id controller, double start, double end,
                                     NSString *category) {
    DNYTSeekToTime(controller, end);
    DNYTShowSponsorSkippedHUD(controller, start, category);
    if (DNYTSponsorFeedbackEnabled()) {
        AudioServicesPlaySystemSound(1057);
        UINotificationFeedbackGenerator *feedback =
            [UINotificationFeedbackGenerator new];
        [feedback notificationOccurred:UINotificationFeedbackTypeSuccess];
    }
}

@interface DNYTSponsorSkipTarget : NSObject
+ (instancetype)sharedTarget;
@property(nonatomic, weak) id controller;
@property(nonatomic, assign) double startTime;
@property(nonatomic, assign) double endTime;
@property(nonatomic, copy) NSString *category;
@property(nonatomic, weak) UIView *banner;
- (void)skip;
@end

@implementation DNYTSponsorSkipTarget
+ (instancetype)sharedTarget {
    static DNYTSponsorSkipTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTSponsorSkipTarget new]; });
    return target;
}
- (void)skip {
    id controller = self.controller;
    [self.banner removeFromSuperview];
    if (controller != nil) {
        DNYTPerformSponsorSkip(controller, self.startTime, self.endTime, self.category);
    }
}
@end

static void DNYTAskToSkipSponsor(id controller, double start, double end,
                                   NSString *category) {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *presenter = DNYTTopController();
        if (presenter.view.window == nil) {
            return;
        }
        DNYTSponsorSkipTarget *target = DNYTSponsorSkipTarget.sharedTarget;
        DNYTFadeOutSponsorBanner(target.banner);
        UIView *banner = [UIView new];
        banner.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
        banner.layer.cornerRadius = 12.0;
        banner.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *label = [UILabel new];
        label.text = [NSString stringWithFormat:@"%@ segment detected",
                      DNYTSponsorCategoryTitle(category)];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        UIButton *skip = [UIButton buttonWithType:UIButtonTypeSystem];
        [skip setTitle:DNYTLocalized(@"Skip") forState:UIControlStateNormal];
        [skip setTitleColor:DNYTAccentColor() forState:UIControlStateNormal];
        skip.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        [skip addTarget:target action:@selector(skip)
            forControlEvents:UIControlEventTouchUpInside];
        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[
            label, skip
        ]];
        content.axis = UILayoutConstraintAxisHorizontal;
        content.alignment = UIStackViewAlignmentCenter;
        content.spacing = 18.0;
        content.translatesAutoresizingMaskIntoConstraints = NO;
        [banner addSubview:content];
        DNYTApplyGlassBackground(banner, YES);
        [presenter.view addSubview:banner];
        UILayoutGuide *safe = presenter.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [banner.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            [banner.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-54.0],
            [banner.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-28.0],
            [content.topAnchor constraintEqualToAnchor:banner.topAnchor constant:11.0],
            [content.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor constant:16.0],
            [content.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor constant:-12.0],
            [content.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor constant:-11.0]
        ]];
        target.controller = controller;
        target.startTime = start;
        target.endTime = end;
        target.category = category;
        target.banner = banner;
        DNYTAddSponsorBannerSwipe(banner);
        DNYTFadeInSponsorBanner(banner);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(DNYTSponsorSkipAlertDuration() * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (target.banner == banner) {
                    DNYTFadeOutSponsorBanner(banner);
                }
            });
    });
}

static const void *DNYTSponsorMutedAssociation = &DNYTSponsorMutedAssociation;

// Mute instead of skip: the video is silent while inside a segment set to
// Mute, or one the community marked as mute, and comes back after it.
static void DNYTApplySponsorMute(id controller, double time, NSArray *segments) {
    BOOL inside = NO;
    for (NSDictionary *segment in segments) {
        NSString *category = [segment[@"category"] isKindOfClass:NSString.class] ? segment[@"category"] : @"sponsor";
        NSInteger behavior = DNYTSponsorCategoryBehavior(category);
        if (behavior == 2 || behavior == 3) continue;
        BOOL mute = behavior == 4 || [segment[@"action"] isEqual:@"mute"];
        if (!mute) continue;
        if (time >= [segment[@"start"] doubleValue] && time < [segment[@"end"] doubleValue]) {
            inside = YES;
            break;
        }
    }
    BOOL muted = [objc_getAssociatedObject(controller, DNYTSponsorMutedAssociation) boolValue];
    if (inside == muted) return;
    SEL setter = NSSelectorFromString(@"setMuted:");
    if (![controller respondsToSelector:setter]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, setter, inside);
    id video = [controller respondsToSelector:NSSelectorFromString(@"activeVideo")]
        ? [controller valueForKey:@"activeVideo"] : nil;
    if ([video respondsToSelector:setter]) ((void (*)(id, SEL, BOOL))objc_msgSend)(video, setter, inside);
    objc_setAssociatedObject(controller, DNYTSponsorMutedAssociation, inside ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTDebugLog(@"sponsor", @"%@ at %.1f", inside ? @"muted" : @"unmuted", time);
}

// Full Video Label: a notice when the whole video is one category (an ad,
// exclusive access...). Only for the watch player, not feed previews.
static void DNYTShowFullVideoLabel(id controller, NSArray *segments) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.SponsorBlock.FullVideoLabel")) return;
    BOOL watch = NO;
    UIViewController *player = [controller isKindOfClass:UIViewController.class] ? controller : nil;
    for (UIViewController *parent = player.parentViewController; parent != nil; parent = parent.parentViewController) {
        if ([NSStringFromClass(parent.class) hasPrefix:@"YTWatch"]) { watch = YES; break; }
    }
    if (!watch) return;
    for (NSDictionary *segment in segments) {
        if (![segment[@"action"] isEqual:@"full"]) continue;
        NSString *title = segment[@"category"];
        for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
            if ([definition[@"id"] isEqualToString:title]) title = definition[@"title"];
        }
        DNYTShowNotice([NSString stringWithFormat:@"%@: %@", DNYTLocalized(@"Whole video"), title]);
        return;
    }
}

static void DNYTEvaluateSponsorTime(id controller, double time) {
    if (!DNYTSponsorBlockEnabled()) {
        return;
    }
    if ([objc_getAssociatedObject(controller, DNYTSponsorWhitelistedAssociation) boolValue]) {
        return;
    }
    DNYTApplySponsorMute(controller,
                           time,
                           objc_getAssociatedObject(controller, DNYTSponsorSegmentsAssociation));

    NSArray<NSDictionary<NSString *, id> *> *segments =
        objc_getAssociatedObject(controller, DNYTSponsorSegmentsAssociation);
    NSMutableSet<NSNumber *> *skipped =
        objc_getAssociatedObject(controller, DNYTSponsorSkippedAssociation);
    if (skipped == nil) {
        skipped = [NSMutableSet set];
        objc_setAssociatedObject(controller,
                                 DNYTSponsorSkippedAssociation,
                                 skipped,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    const double minimum = DNYTSponsorMinimumSegmentLength();
    [segments enumerateObjectsUsingBlock:
        ^(NSDictionary<NSString *, id> *segment, NSUInteger index, BOOL *stop) {
            double start = [segment[@"start"] doubleValue];
            double end = [segment[@"end"] doubleValue];
            NSString *category = [segment[@"category"] isKindOfClass:NSString.class]
                ? segment[@"category"] : @"sponsor";
            NSInteger behavior = DNYTSponsorCategoryBehavior(category);
            if (behavior == 2 || behavior == 3) return;
            // Muted, not skipped; whole-video labels are never skipped.
            if (behavior == 4 || ![segment[@"action"] ?: @"skip" isEqualToString:@"skip"]) return;
            // Segments shorter than the minimum just play.
            if (end - start < minimum) return;
            NSNumber *token = @(index);
            if (time < start - 1.0) {
                [skipped removeObject:token];
            }
            if (time >= start && time < end - 0.25 && ![skipped containsObject:token]) {
                [skipped addObject:token];
                if (behavior == 1) {
                    DNYTAskToSkipSponsor(controller, start, end, category);
                } else {
                    DNYTPerformSponsorSkip(controller, start, end, category);
                }
                *stop = YES;
            }
        }];
}

static __weak id DNYTLastPlayerController;

// DNYT's own PiP is another player. It skips with the segments of the YouTube player it took
// over from. A nil seeker means PiP just started: forget earlier skips.
void DNYTSponsorEvaluatePiP(id seeker, id source, double time) {
    static __weak id last;
    if (seeker == nil) {
        if (last != nil) objc_setAssociatedObject(last, DNYTSponsorSkippedAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    last = seeker;
    if (objc_getAssociatedObject(source, DNYTSponsorSegmentsAssociation) == nil) source = DNYTLastPlayerController;
    objc_setAssociatedObject(seeker, DNYTSponsorSegmentsAssociation,
                             objc_getAssociatedObject(source, DNYTSponsorSegmentsAssociation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(seeker, DNYTSponsorWhitelistedAssociation,
                             objc_getAssociatedObject(source, DNYTSponsorWhitelistedAssociation), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTEvaluateSponsorTime(seeker, time);
}

id DNYTSponsorActiveController(void) {
    return DNYTLastPlayerController;
}

NSString *DNYTSponsorActiveVideoID(void) {
    return objc_getAssociatedObject(DNYTLastPlayerController, DNYTSponsorVideoAssociation);
}

NSArray *DNYTSponsorActiveSegments(void) {
    id segments = objc_getAssociatedObject(DNYTLastPlayerController, DNYTSponsorSegmentsAssociation);
    return [segments isKindOfClass:NSArray.class] ? segments : @[];
}

double DNYTSponsorActiveTime(void) {
    return DNYTDoubleMessage(DNYTLastPlayerController, @[@"currentVideoMediaTime"]);
}

double DNYTSponsorActiveDuration(void) {
    return DNYTDoubleMessage(DNYTLastPlayerController, @[@"currentVideoTotalMediaTime",
                                                            @"currentVideoDuration", @"totalMediaTime"]);
}

void DNYTSponsorSeekActive(double time) {
    DNYTSeekToTime(DNYTLastPlayerController, time);
}

NSString *DNYTSponsorActiveHandle(void) {
    return objc_getAssociatedObject(DNYTLastPlayerController, DNYTSponsorHandleAssociation);
}

void DNYTSponsorSetActiveHandle(NSString *handle) {
    id controller = DNYTLastPlayerController;
    if (controller == nil || handle.length == 0) return;
    objc_setAssociatedObject(controller, DNYTSponsorHandleAssociation, handle, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSArray *whitelist = [NSUserDefaults.standardUserDefaults arrayForKey:DNYTSponsorWhitelistKey];
    objc_setAssociatedObject(controller, DNYTSponsorWhitelistedAssociation,
                             @([whitelist containsObject:handle.lowercaseString]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void DNYTPauseYouTubePlayer(void) {
    id controller = DNYTLastPlayerController;
    SEL pause = NSSelectorFromString(@"pause");
    if ([controller respondsToSelector:pause]) {
        ((void (*)(id, SEL))objc_msgSend)(controller, pause);
    }
}

static void DNYTDidActivateVideo(id receiver,
                                   SEL selector,
                                   id playbackController,
                                   id video,
                                   id playbackData) {
    if (OriginalDidActivateVideo != NULL) {
        ((void (*)(id, SEL, id, id, id))OriginalDidActivateVideo)(
            receiver, selector, playbackController, video, playbackData
        );
    }

    DNYTOpenPausedVideoActivated(receiver);
    DNYTCaptionsVideoActivated(receiver);
    DNYTFullscreenVideoActivated(receiver);
    DNYTLoopVideoActivated(receiver);
    DNYTLastPlayerController = receiver;

    if (!DNYTSponsorBlockEnabled()) {
        objc_setAssociatedObject(receiver,
                                 DNYTSponsorSegmentsAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }

    NSString *videoID =
        DNYTVideoIDFromObject(receiver) ?:
        DNYTVideoIDFromObject(video) ?:
        DNYTVideoIDFromObject(playbackData);
    if (videoID.length == 0) {
        return;
    }

    objc_setAssociatedObject(receiver,
                             DNYTSponsorVideoAssociation,
                             videoID,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(receiver,
                             DNYTSponsorSegmentsAssociation,
                             @[],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver,
                             DNYTSponsorSkippedAssociation,
                             [NSMutableSet set],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTCurrentSponsorController = receiver;
    objc_setAssociatedObject(receiver, DNYTSponsorWhitelistedAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver, DNYTSponsorHandleAssociation, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSArray *whitelist = [NSUserDefaults.standardUserDefaults arrayForKey:DNYTSponsorWhitelistKey];
    if (whitelist.count != 0) {
        __weak id weakController = receiver;
        DNYTLookupChannelHandle(videoID, ^(NSString *handle, __unused NSString *channel, __unused NSString *title) {
            id strongController = weakController;
            NSString *current = objc_getAssociatedObject(strongController, DNYTSponsorVideoAssociation);
            if (strongController == nil || ![current isEqualToString:videoID] || handle.length == 0) return;
            objc_setAssociatedObject(strongController, DNYTSponsorHandleAssociation, handle,
                                     OBJC_ASSOCIATION_COPY_NONATOMIC);
            BOOL listed = [whitelist containsObject:handle.lowercaseString];
            objc_setAssociatedObject(strongController, DNYTSponsorWhitelistedAssociation, @(listed),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            DNYTDebugLog(@"sponsor", @"whitelist check %@ listed=%d", handle, listed);
        });
    }

    __weak id weakReceiver = receiver;
    [DNYTSponsorClient.sharedClient segmentsForVideoID:videoID
                                             completion:^(NSArray *segments) {
        id strongReceiver = weakReceiver;
        NSString *current =
            objc_getAssociatedObject(strongReceiver, DNYTSponsorVideoAssociation);
        if (strongReceiver == nil || ![current isEqualToString:videoID]) {
            return;
        }
        objc_setAssociatedObject(strongReceiver,
                                 DNYTSponsorSegmentsAssociation,
                                 segments,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTShowFullVideoLabel(strongReceiver, segments);
        for (UIView *bar in DNYTSponsorBars.allObjects) {
            [bar setNeedsLayout];
            [bar layoutIfNeeded];
        }
    }];
}

static void DNYTSingleVideoTimeChanged(id receiver,
                                         SEL selector,
                                         id video,
                                         double time) {
    if (OriginalSingleVideoTimeChanged != NULL) {
        ((void (*)(id, SEL, id, double))OriginalSingleVideoTimeChanged)(
            receiver, selector, video, time
        );
    }
    double current = DNYTDoubleMessage(receiver, @[@"currentVideoMediaTime"]);
    double resolved = current > 0.0 ? current : time;
    if (DNYTSponsorTimeUpdatesEnabled) {
        DNYTEvaluateSponsorTime(receiver, resolved);
    }
    DNYTPublishPlaybackTime(receiver, resolved);
}

static void DNYTMutatedVideoTimeChanged(id receiver,
                                          SEL selector,
                                          id video,
                                          double time) {
    if (OriginalMutatedVideoTimeChanged != NULL) {
        ((void (*)(id, SEL, id, double))OriginalMutatedVideoTimeChanged)(
            receiver, selector, video, time
        );
    }
    double current = DNYTDoubleMessage(receiver, @[@"currentVideoMediaTime"]);
    double resolved = current > 0.0 ? current : time;
    if (DNYTSponsorTimeUpdatesEnabled) {
        DNYTEvaluateSponsorTime(receiver, resolved);
    }
    DNYTPublishPlaybackTime(receiver, resolved);
}

static BOOL DNYTTrackGeometry(UIView *target, CGFloat *thickness,
                                CGFloat *offset) {
    CGFloat width = CGRectGetWidth(target.bounds);
    if (width <= 0.0) return NO;
    CGFloat bestWidth = 0.0;
    CGFloat bestHeight = 0.0;
    CGFloat bestY = 0.0;
    BOOL found = NO;
    NSMutableArray<UIView *> *pending = [NSMutableArray arrayWithObject:target];
    NSUInteger visited = 0;
    while (pending.count != 0 && visited < 60) {
        UIView *node = pending.firstObject;
        [pending removeObjectAtIndex:0];
        visited++;
        if (node != target && !node.hidden && node.alpha > 0.05) {
            CGRect frame = [node convertRect:node.bounds toView:target];
            CGFloat nodeWidth = CGRectGetWidth(frame);
            CGFloat nodeHeight = CGRectGetHeight(frame);
            if (nodeWidth >= width * 0.55 && nodeHeight > 0.5 && nodeHeight <= 16.0) {
                BOOL better = !found;
                if (!better && nodeWidth > bestWidth + 2.0) better = YES;
                else if (!better && nodeWidth >= bestWidth - 2.0) {
                    if (CGRectGetMinY(frame) > bestY + 0.5) better = YES;
                    else if (fabs(CGRectGetMinY(frame) - bestY) <= 0.5 &&
                             nodeHeight > bestHeight) better = YES;
                }
                if (better) {
                    bestWidth = nodeWidth;
                    bestHeight = nodeHeight;
                    bestY = CGRectGetMinY(frame);
                    found = YES;
                }
            }
        }
        [pending addObjectsFromArray:node.subviews];
    }
    if (!found) return NO;
    *thickness = bestHeight;
    *offset = bestY;
    return YES;
}

static void DNYTRenderSponsorMarkers(UIView *receiver, UIView *target,
                                       BOOL fullHeight) {
    CAShapeLayer *container =
        objc_getAssociatedObject(receiver, DNYTSponsorMarkerAssociation);
    if (container == nil) {
        container = [CAShapeLayer layer];
        container.name = @"DNYTSponsorMarkers";
        objc_setAssociatedObject(receiver,
                                 DNYTSponsorMarkerAssociation,
                                 container,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    BOOL reattached = NO;
    if (container.superlayer != target.layer) {
        [container removeFromSuperlayer];
        [target.layer addSublayer:container];
        reattached = YES;
    }
    container.frame = target.bounds;
    container.zPosition = 10000.0;

    id controller = DNYTCurrentSponsorController;
    NSArray<NSDictionary<NSString *, id> *> *segments =
        objc_getAssociatedObject(controller, DNYTSponsorSegmentsAssociation);
    double duration = DNYTDoubleMessage(
        controller,
        @[@"currentVideoTotalMediaTime", @"currentVideoTotalTime",
          @"currentVideoDuration", @"totalMediaTime"]
    );
    BOOL enabled = DNYTSponsorBlockEnabled() && duration > 0.0 && segments.count != 0;
    container.hidden = !enabled;
    if (!enabled) return;

    CGFloat width = CGRectGetWidth(target.bounds);
    CGFloat height = CGRectGetHeight(target.bounds);
    NSArray *renderedSegments = objc_getAssociatedObject(
        receiver, DNYTSponsorRenderedSegmentsAssociation);
    BOOL rebuild = renderedSegments != segments || container.sublayers.count != segments.count;
    if (rebuild) {
        [container.sublayers makeObjectsPerformSelector:@selector(removeFromSuperlayer)];
        for (NSDictionary<NSString *, id> *segment in segments) {
            CALayer *marker = [CALayer layer];
            NSString *category = [segment[@"category"] isKindOfClass:NSString.class]
                ? segment[@"category"] : @"sponsor";
            marker.backgroundColor = DNYTSponsorCategoryColor(category).CGColor;
            marker.zPosition = 1.0;
            [container addSublayer:marker];
        }
        objc_setAssociatedObject(receiver,
                                 DNYTSponsorRenderedSegmentsAssociation,
                                 segments,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    CGFloat trackThickness = 2.0;
    CGFloat trackOffset = MAX(0.0, height - 2.0);
    if (!fullHeight) {
        CGFloat measured = 0.0;
        CGFloat measuredOffset = 0.0;
        if (DNYTTrackGeometry(target, &measured, &measuredOffset)) {
            trackThickness = measured;
            trackOffset = measuredOffset;
        }
    }
    CGRect previousBounds = [objc_getAssociatedObject(
        receiver, DNYTSponsorMarkerBoundsAssociation) CGRectValue];
    double previousDuration = [objc_getAssociatedObject(
        receiver, DNYTSponsorMarkerDurationAssociation) doubleValue];
    CGRect signature = CGRectMake(CGRectGetWidth(target.bounds),
                                  CGRectGetHeight(target.bounds),
                                  trackThickness, trackOffset);
    if (!rebuild && !reattached && CGRectEqualToRect(previousBounds, signature) &&
        fabs(previousDuration - duration) < 0.001) return;
    objc_setAssociatedObject(receiver,
                             DNYTSponsorMarkerBoundsAssociation,
                             [NSValue valueWithCGRect:signature],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver,
                             DNYTSponsorMarkerDurationAssociation,
                             @(duration),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [segments enumerateObjectsUsingBlock:
        ^(NSDictionary<NSString *, id> *segment, NSUInteger index, __unused BOOL *stop) {
        double start = [segment[@"start"] doubleValue];
        double end = MIN([segment[@"end"] doubleValue], duration);
        CALayer *marker = container.sublayers[index];
        marker.hidden = end <= start;
        if (marker.hidden) return;
        CGFloat markerHeight = fullHeight ? MAX(height, 1.0) : trackThickness;
        marker.frame = CGRectMake((CGFloat)(start / duration) * width,
                                  fullHeight ? 0.0 : trackOffset,
                                  MAX(1.0, (CGFloat)((end - start) / duration) * width),
                                  markerHeight);
    }];
    [CATransaction commit];
}

static void DNYTPlayerBarLayout(UIView *receiver, SEL selector) {
    if (OriginalPlayerBarLayout != NULL) {
        ((void (*)(id, SEL))OriginalPlayerBarLayout)(receiver, selector);
    }

    DNYTConfigureTapToSeek(receiver);

    [DNYTSponsorBars addObject:receiver];
    UIView *target = receiver;
    for (UIView *subview in receiver.subviews) {
        if ([NSStringFromClass(subview.class) isEqualToString:@"YTModularPlayerBarView"]) {
            target = subview;
            break;
        }
    }
    DNYTRenderSponsorMarkers(receiver, target, NO);
}

static void DNYTMiniplayerBarLayout(UIView *receiver, SEL selector) {
    if (OriginalMiniplayerBarLayout != NULL) {
        ((void (*)(id, SEL))OriginalMiniplayerBarLayout)(receiver, selector);
    }
    [DNYTSponsorBars addObject:receiver];
    DNYTApplyProgressStyleToBar(receiver);
    DNYTRenderSponsorMarkers(receiver, receiver, YES);
}

void DNYTInstallSponsorBlockHooks(void) {
    if (DNYTSponsorBars == nil) {
        DNYTSponsorBars = [NSHashTable weakObjectsHashTable];
    }
    DNYTRefreshPlaybackTimePreferenceState();
    if (DNYTPlaybackPreferenceObserver == nil) {
        DNYTPlaybackPreferenceObserver = [NSNotificationCenter.defaultCenter
            addObserverForName:DNYTPreferencesDidChangeNotification
            object:nil
            queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *notification) {
                DNYTRefreshPlaybackTimePreferenceState();
            }];
    }
    DNYTInstallInstanceHook(@"YTPlayerViewController",
                              @"playbackController:didActivateVideo:withPlaybackData:",
                              (IMP)DNYTDidActivateVideo,
                              &OriginalDidActivateVideo);
    DNYTInstallInstanceHook(@"YTPlayerViewController",
                              @"singleVideo:currentVideoTimeDidChange:",
                              (IMP)DNYTSingleVideoTimeChanged,
                              &OriginalSingleVideoTimeChanged);
    DNYTInstallInstanceHook(@"YTPlayerViewController",
                              @"potentiallyMutatedSingleVideo:currentVideoTimeDidChange:",
                              (IMP)DNYTMutatedVideoTimeChanged,
                              &OriginalMutatedVideoTimeChanged);
    DNYTInstallInstanceHook(@"YTInlinePlayerBarContainerView",
                              @"layoutSubviews",
                              (IMP)DNYTPlayerBarLayout,
                              &OriginalPlayerBarLayout);
    DNYTInstallInstanceHook(@"YTWatchFloatingMiniplayerProgressBarView",
                              @"layoutSubviews",
                              (IMP)DNYTMiniplayerBarLayout,
                              &OriginalMiniplayerBarLayout);
}

// Seconds the auto-skipped segments take out of the current video.
double DNYTSponsorSkippedSeconds(void) {
    double total = 0.0;
    for (NSDictionary *segment in DNYTSponsorActiveSegments()) {
        NSString *category = [segment[@"category"] isKindOfClass:NSString.class] ? segment[@"category"] : @"sponsor";
        if (DNYTSponsorCategoryBehavior(category) != 0) continue;
        if (![segment[@"action"] ?: @"skip" isEqualToString:@"skip"]) continue;
        total += MAX(0.0, [segment[@"end"] doubleValue] - [segment[@"start"] doubleValue]);
    }
    return total;
}

// Feed previews: segment marks on their progress bar too.
void DNYTSponsorMarkInlineScrubber(UIView *bar) {
    if (bar == nil || DNYTSponsorBars == nil) return;
    [DNYTSponsorBars addObject:bar];
    DNYTRenderSponsorMarkers(bar, bar, NO);
}
