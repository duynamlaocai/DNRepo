#import "../../DNYT.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadCoordinator.h"
#import "../Downloads/DownloadLog.h"

#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSHashTable<UIView *> *DNYTReelViews;
static NSMutableDictionary<NSString *, NSValue *> *DNYTShortsOriginals;
static NSMutableSet<NSString *> *DNYTShortsInstalledHooks;
static const void *DNYTShortsLastTimeAssociation = &DNYTShortsLastTimeAssociation;
static const void *DNYTShortsDownloadAssociation = &DNYTShortsDownloadAssociation;
static const void *DNYTShortsHiddenAssociation = &DNYTShortsHiddenAssociation;
static const void *DNYTShortsDownloadConstraintsAssociation =
    &DNYTShortsDownloadConstraintsAssociation;
static const void *DNYTShortsDownloadAnchoredAssociation =
    &DNYTShortsDownloadAnchoredAssociation;
static const void *DNYTShortsRailTransformAssociation =
    &DNYTShortsRailTransformAssociation;
static const void *DNYTShortsInitialRefreshAssociation =
    &DNYTShortsInitialRefreshAssociation;
static NSInteger const DNYTShortsDownloadTag = 0x59544B44;
static id DNYTLatestShortsPlayerResponse;

static void DNYTReelLayout(UIView *receiver, SEL selector);
static void DNYTReelOverlayLayout(UIView *receiver, SEL selector);
static void DNYTShortsControllerLayout(UIViewController *receiver,
                                         SEL selector);
static void DNYTPausedLayout(UIView *receiver, SEL selector);
static void DNYTInteractiveStickerLayout(UIView *receiver, SEL selector);
static NSArray<NSArray<NSString *> *> *DNYTShortsRules(void);

static void DNYTSetShortsHidden(UIView *view, BOOL hidden) {
    NSNumber *owned = objc_getAssociatedObject(
        view, DNYTShortsHiddenAssociation);
    if (hidden) {
        if (owned == nil) {
            objc_setAssociatedObject(view, DNYTShortsHiddenAssociation, @YES,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (owned != nil) {
        objc_setAssociatedObject(view, DNYTShortsHiddenAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        view.hidden = NO;
        view.userInteractionEnabled = YES;
    }
}

// Shorts header buttons we hid stay hidden: YouTube swaps Ask and Messages in
// the same spot as you scroll, and shows the one it wants without a new layout.
static IMP DNYTOrigDisplayViewSetHidden;
static const void *DNYTShortsTopHiddenKey = &DNYTShortsTopHiddenKey;

extern "C" void DNYTShortsTopBarChildMoved(UIView *view);
extern "C" void DNYTApplyShortsTopBarView(UIView *bar);
extern "C" void DNYTPlayerGlassNodeLayout(UIView *receiver);

// One layout hook on YouTube's Texture views for everyone who needs it.
static IMP DNYTOrigNodeViewLayout;

static void DNYTNodeViewLayout(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))DNYTOrigNodeViewLayout)(self, _cmd);
    DNYTPlayerGlassNodeLayout(self);
    // The Shorts header lays out again when a Short is paused (Mute takes its place):
    // close the gap a hidden button left.
    if ([self.accessibilityIdentifier isEqualToString:@"eml.top_bar"]) DNYTApplyShortsTopBarView(self);
}

static void DNYTDisplayViewSetHidden(UIView *self, SEL _cmd, BOOL hidden) {
    if (!hidden && objc_getAssociatedObject(self, DNYTShortsTopHiddenKey) != nil) hidden = YES;
    const BOOL shown = !hidden && self.hidden;
    ((void (*)(id, SEL, BOOL))DNYTOrigDisplayViewSetHidden)(self, _cmd, hidden);
    // A header button appearing (Mute when a Short is paused): lay the row out again so
    // the gap left by a hidden button closes.
    if (shown && [self.superview.accessibilityIdentifier isEqualToString:@"eml.top_bar"]) {
        DNYTShortsTopBarChildMoved(self);
    }
}

static BOOL DNYTAnyShortsActionHidden(void) {
    for (NSArray<NSString *> *rule in DNYTShortsRules()) {
        if (DNYTFeatureEnabled(rule.firstObject)) return YES;
    }
    return NO;
}

static NSArray<NSArray<NSString *> *> *DNYTShortsRules(void) {
    static NSArray<NSArray<NSString *> *> *rules;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        rules = @[
            @[@"DNYT.Preference.Shorts.RemixHidden", @"id.reel_remix_button"],
            @[@"DNYT.Preference.Shorts.SoundHidden", @"id.reel_pivot_button"],
            @[@"DNYT.Preference.Shorts.ShareHidden", @"id.reel_share_button"],
            @[@"DNYT.Preference.Shorts.CommentsHidden", @"id.reel_comment_button"],
            @[@"DNYT.Preference.Shorts.LikeHidden", @"id.reel_like_button"],
            @[@"DNYT.Preference.Shorts.SaveHidden"],
            @[@"DNYT.Preference.Shorts.AskHidden"],
            @[@"DNYT.Preference.Shorts.MoreHidden", @"id.reel_more_button"],
            @[@"DNYT.Preference.Shorts.SubscribeHidden", @"eml.compact_subscribe_button"],
            @[@"DNYT.Preference.Shorts.TitleHidden", @"eml.shorts-video-title-new"],
            @[@"DNYT.Preference.Shorts.ChannelHidden"],
            @[@"DNYT.Preference.Shorts.LinksHidden"]
        ];
    });
    return rules;
}

typedef struct {
    CGFloat minX;
    CGFloat width;
    CGFloat height;
    BOOL valid;
} DNYTRailMetrics;

static BOOL DNYTIsIdentifiedRailButton(NSString *identifier) {
    return [identifier hasPrefix:@"id.reel_"] &&
        [identifier hasSuffix:@"_button"];
}

static void DNYTCollectRailMetrics(UIView *view,
                                     UIView *root,
                                     DNYTRailMetrics *metrics) {
    NSString *identifier = view.accessibilityIdentifier.lowercaseString ?: @"";
    if (DNYTIsIdentifiedRailButton(identifier)) {
        // Note side buttons we don't know by name yet (once each), like Ask.
        static NSMutableSet<NSString *> *noted;
        if (noted == nil) noted = [NSMutableSet set];
        NSSet *known = [NSSet setWithArray:@[@"id.reel_like_button", @"id.reel_comment_button",
            @"id.reel_share_button", @"id.reel_remix_button", @"id.reel_pivot_button"]];
        if (![known containsObject:identifier] && ![noted containsObject:identifier]) {
            [noted addObject:identifier];
            DNYTDebugLog(@"shorts", @"side button %@ label=%@", identifier, view.accessibilityLabel ?: @"");
        }
        // Size Save by Like, Comment or Share only. Others (Sound) differ.
        BOOL reference = [identifier isEqualToString:@"id.reel_like_button"] ||
            [identifier isEqualToString:@"id.reel_comment_button"] ||
            [identifier isEqualToString:@"id.reel_share_button"];
        CGRect frame = [view convertRect:view.bounds toView:root];
        if ((reference || !metrics->valid) &&
            CGRectGetWidth(frame) > 32.0 && CGRectGetHeight(frame) > 32.0) {
            metrics->minX = CGRectGetMinX(frame);
            metrics->width = CGRectGetWidth(frame);
            metrics->height = CGRectGetHeight(frame);
            metrics->valid = YES;
        }
    }
    for (UIView *child in view.subviews) {
        DNYTCollectRailMetrics(child, root, metrics);
    }
}

static const void *DNYTShortsSaveAssociation = &DNYTShortsSaveAssociation;

static BOOL DNYTShortsIsSaveButton(UIView *view,
                                     UIView *root,
                                     const DNYTRailMetrics *metrics) {
    if (view.accessibilityIdentifier.length != 0) return NO;
    if (view.tag == DNYTShortsDownloadTag) return NO;
    // Once seen as Save it stays Save. Pausing changes its size, which
    // brought it back on top of Like.
    BOOL known = objc_getAssociatedObject(view, DNYTShortsSaveAssociation) != nil;
    if (metrics == NULL || !metrics->valid) return known;
    CGRect frame = [view convertRect:view.bounds toView:root];
    BOOL matches = view.accessibilityLabel.length != 0 &&
        fabs(CGRectGetMinX(frame) - metrics->minX) < 6.0 &&
        fabs(CGRectGetWidth(frame) - metrics->width) < 8.0 &&
        fabs(CGRectGetHeight(frame) - metrics->height) < 14.0;
    if (matches && !known) {
        objc_setAssociatedObject(view, DNYTShortsSaveAssociation, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (known && !matches) {
        static NSUInteger logged;
        if (logged++ < 5) {
            DNYTDebugLog(@"shorts", @"save no longer matches frame=%@ ref x=%.0f w=%.0f h=%.0f label=%@",
                           NSStringFromCGRect(frame), metrics->minX, metrics->width,
                           metrics->height, view.accessibilityLabel ?: @"");
        }
    }
    return matches || known;
}

// Ask (YouTube's AI questions) is a newer rail button. Its identifier
// follows the others (id.reel_..._button).
static BOOL DNYTShortsIsAskButton(NSString *identifier) {
    return DNYTIsIdentifiedRailButton(identifier) &&
        ([identifier containsString:@"ask"] || [identifier containsString:@"chat"]);
}

static BOOL DNYTHasChildWithIdentifier(UIView *view, NSString *identifier) {
    for (UIView *child in view.subviews) {
        if ([child.accessibilityIdentifier isEqualToString:identifier]) return YES;
    }
    return NO;
}

static BOOL DNYTShortsActionHidden(UIView *view,
                                     UIView *root,
                                     const DNYTRailMetrics *metrics) {
    if (view.tag == DNYTShortsDownloadTag ||
        [view.accessibilityIdentifier hasPrefix:@"DNYT"]) {
        return NO;
    }
    NSString *identifier = view.accessibilityIdentifier.lowercaseString ?: @"";
    // Groups without an id of their own: the channel (avatar and name) and
    // the row of links under the title.
    if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.ChannelHidden") &&
        view.accessibilityIdentifier.length == 0 && DNYTHasChildWithIdentifier(view, @"decorated-avatar-id")) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LinksHidden") &&
        view.accessibilityIdentifier.length == 0 && DNYTHasChildWithIdentifier(view, @"id.reel_multi_format_link")) {
        return YES;
    }
    BOOL actionable = [view isKindOfClass:UIControl.class] ||
        view.accessibilityIdentifier.length != 0 ||
        view.accessibilityLabel.length != 0;
    if (!actionable) return NO;
    if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.SaveHidden") &&
        DNYTShortsIsSaveButton(view, root, metrics)) {
        return YES;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.AskHidden") && DNYTShortsIsAskButton(identifier)) {
        return YES;
    }
    for (NSArray<NSString *> *rule in DNYTShortsRules()) {
        if (!DNYTFeatureEnabled(rule.firstObject)) continue;
        for (NSUInteger index = 1; index < rule.count; index++) {
            NSString *needle = rule[index];
            if (identifier.length != 0 && [identifier containsString:needle]) {
                return YES;
            }
        }
    }
    return NO;
}

static void DNYTApplyShortsVisibilityWalk(UIView *view,
                                            UIView *root,
                                            const DNYTRailMetrics *metrics) {
    DNYTSetShortsHidden(view, DNYTShortsActionHidden(view, root, metrics));
    for (UIView *subview in view.subviews) {
        DNYTApplyShortsVisibilityWalk(subview, root, metrics);
    }
}

static void DNYTApplyShortsActionVisibility(UIView *view) {
    DNYTRailMetrics metrics = {0.0, 0.0, 0.0, NO};
    DNYTCollectRailMetrics(view, view, &metrics);
    DNYTApplyShortsVisibilityWalk(view, view, &metrics);
}

static BOOL DNYTIsShortsActionIdentifier(NSString *identifier) {
    // Any rail button counts, so a new one (like Ask) moves with the others
    // when one is hidden instead of being landed on.
    return DNYTIsIdentifiedRailButton(identifier) ||
        [identifier isEqualToString:@"id.reel_like_button"] ||
        [identifier isEqualToString:@"id.reel_comment_button"] ||
        [identifier isEqualToString:@"id.reel_share_button"] ||
        [identifier isEqualToString:@"id.reel_remix_button"] ||
        [identifier isEqualToString:@"id.reel_pivot_button"] ||
        [identifier isEqualToString:@"id.dnyt_dislike_button"];
}

static BOOL DNYTIsShortsActionView(UIView *view, UIView *root,
                                     const DNYTRailMetrics *metrics) {
    NSString *identifier = view.accessibilityIdentifier.lowercaseString ?: @"";
    if (identifier.length != 0) {
        return DNYTIsShortsActionIdentifier(identifier);
    }
    return DNYTShortsIsSaveButton(view, root, metrics);
}

static BOOL DNYTActionIsFullyVisible(UIView *view, UIView *root) {
    CGRect frame = [view convertRect:view.bounds toView:root];
    return CGRectGetWidth(frame) > 20.0 &&
        CGRectGetHeight(frame) > 20.0 &&
        CGRectGetMidX(frame) > CGRectGetWidth(root.bounds) * 0.55 &&
        CGRectGetMinY(frame) >= 0.0 &&
        CGRectGetMaxY(frame) <= CGRectGetHeight(root.bounds);
}

static UIView *DNYTShortsPlaybackOverlay(UIView *view, UIView *root) {
    for (UIView *candidate = view; candidate != nil;
         candidate = candidate.superview) {
        if ([NSStringFromClass(candidate.class)
                containsString:@"ReelWatchPlaybackOverlayView"]) {
            return candidate;
        }
        if (candidate == root) break;
    }
    CGSize full = root.bounds.size;
    for (UIView *candidate = view.superview; candidate != nil && candidate != root;
         candidate = candidate.superview) {
        CGSize size = candidate.bounds.size;
        if (size.width >= full.width * 0.9 && size.height >= full.height * 0.6) return candidate;
    }
    return nil;
}

static void DNYTCollectShortsActionsWalk(UIView *view,
                                           UIView *root,
                                           BOOL includeHidden,
                                           const DNYTRailMetrics *metrics,
                                           NSMutableArray<UIView *> *views) {
    if (view.tag != DNYTShortsDownloadTag &&
        (includeHidden || (!view.hidden && view.alpha > 0.05)) &&
        DNYTIsShortsActionView(view, root, metrics) &&
        DNYTActionIsFullyVisible(view, root)) {
        [views addObject:view];
    }
    for (UIView *subview in view.subviews) {
        DNYTCollectShortsActionsWalk(subview, root, includeHidden, metrics, views);
    }
}

static void DNYTCollectShortsActions(UIView *view,
                                       UIView *root,
                                       BOOL includeHidden,
                                       NSMutableArray<UIView *> *views) {
    DNYTRailMetrics metrics = {0.0, 0.0, 0.0, NO};
    DNYTCollectRailMetrics(root, root, &metrics);
    DNYTCollectShortsActionsWalk(view, root, includeHidden, &metrics, views);
}

static BOOL DNYTShortsHasDislikeView(NSArray<UIView *> *actions) {
    for (UIView *action in actions) {
        if (!action.hidden && [action.accessibilityIdentifier isEqualToString:@"id.dnyt_dislike_button"]) return YES;
    }
    return NO;
}

static UIView *DNYTVisibleShortsAction(UIView *root) {
    NSMutableArray<UIView *> *actions = [NSMutableArray array];
    DNYTCollectShortsActions(root, root, NO, actions);
    NSString *expected = nil;
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LikeHidden")) {
        expected = @"id.reel_like_button";
    } else if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.DislikeCount") &&
               DNYTShortsHasDislikeView(actions)) {
        expected = @"id.dnyt_dislike_button";
    } else if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.CommentsHidden")) {
        expected = @"id.reel_comment_button";
    } else if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.ShareHidden")) {
        expected = @"id.reel_share_button";
    } else if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.RemixHidden")) {
        expected = @"id.reel_remix_button";
    } else if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.SoundHidden")) {
        expected = @"id.reel_pivot_button";
    }
    if (expected == nil) return nil;
    for (UIView *action in actions) {
        if (DNYTShortsPlaybackOverlay(action, root) == nil) continue;
        if ([action.accessibilityIdentifier.lowercaseString
                isEqualToString:expected]) {
            return action;
        }
    }
    return nil;
}

static UIView *DNYTVisibleShortsPlaybackOverlay(UIView *root) {
    NSString *className = NSStringFromClass(root.class);
    if ([className containsString:@"ReelWatchPlaybackOverlayView"] &&
        root.window != nil && !root.hidden && root.alpha > 0.05 &&
        CGRectGetWidth(root.bounds) > 200.0 &&
        CGRectGetHeight(root.bounds) > 300.0) {
        return root;
    }
    for (UIView *subview in root.subviews) {
        UIView *overlay = DNYTVisibleShortsPlaybackOverlay(subview);
        if (overlay != nil) return overlay;
    }
    return nil;
}

static UIView *DNYTCurrentShortsPlaybackOverlay(UIView *root) {
    UIView *visibleOverlay = DNYTVisibleShortsPlaybackOverlay(root);
    if (visibleOverlay != nil) return visibleOverlay;
    NSMutableArray<UIView *> *actions = [NSMutableArray array];
    DNYTCollectShortsActions(root, root, YES, actions);
    for (UIView *action in actions) {
        UIView *overlay = DNYTShortsPlaybackOverlay(action, root);
        if (overlay != nil) return overlay;
    }
    return nil;
}

// The rail of one Short: its playback overlay, or the root if none is found.
static UIView *DNYTShortsRailGroup(UIView *action, UIView *root) {
    return DNYTShortsPlaybackOverlay(action, root) ?: root;
}

static void DNYTCollectRailWalk(UIView *view,
                                  UIView *root,
                                  const DNYTRailMetrics *metrics,
                                  NSMutableArray<UIView *> *views) {
    if (view.tag != DNYTShortsDownloadTag &&
        DNYTIsShortsActionView(view, root, metrics) &&
        // ⋯ sits above the rail, not in it, so closing gaps must not move it.
        ![view.accessibilityIdentifier.lowercaseString containsString:@"more"]) {
        // Judge "on screen" against the Short's own overlay, not the view being
        // laid out. Several layout passes run with different roots; checking
        // against a short root dropped the lower buttons and the passes
        // disagreed, landing Like on the download button.
        UIView *group = DNYTShortsRailGroup(view, root);
        CGRect frame = [view convertRect:view.bounds toView:group];
        if (CGRectGetWidth(frame) > 20.0 && CGRectGetHeight(frame) > 20.0 &&
            CGRectGetMidX(frame) > CGRectGetWidth(group.bounds) * 0.55 &&
            CGRectGetMidY(frame) >= 0.0 &&
            CGRectGetMidY(frame) <= CGRectGetHeight(group.bounds)) {
            [views addObject:view];
        }
    }
    for (UIView *subview in view.subviews) {
        DNYTCollectRailWalk(subview, root, metrics, views);
    }
}

static void DNYTCompactShortsRail(UIView *root) {
    if (!DNYTAnyShortsActionHidden()) return;
    NSMutableArray<UIView *> *actions = [NSMutableArray array];
    DNYTRailMetrics metrics = {0.0, 0.0, 0.0, NO};
    DNYTCollectRailMetrics(root, root, &metrics);
    DNYTCollectRailWalk(root, root, &metrics, actions);
    for (UIView *action in actions) {
        NSValue *baselineValue = objc_getAssociatedObject(
            action, DNYTShortsRailTransformAssociation);
        if (baselineValue == nil) {
            baselineValue = [NSValue valueWithCGAffineTransform:action.transform];
            objc_setAssociatedObject(action,
                DNYTShortsRailTransformAssociation, baselineValue,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        action.transform = baselineValue.CGAffineTransformValue;
    }
    NSMutableString *railLog = [NSMutableString string];
    for (UIView *action in actions) {
        NSValue *baselineValue = objc_getAssociatedObject(
            action, DNYTShortsRailTransformAssociation);
        CGFloat offset = 0.0;
        if (!action.hidden) {
            UIView *group = DNYTShortsRailGroup(action, root);
            CGFloat actionY = CGRectGetMinY(
                [action convertRect:action.bounds toView:root]);
            for (UIView *candidate in actions) {
                if (!candidate.hidden) continue;
                if (DNYTShortsRailGroup(candidate, root) != group) continue;
                CGFloat hiddenY = CGRectGetMinY(
                    [candidate convertRect:candidate.bounds toView:root]);
                if (hiddenY > actionY) {
                    offset += 64.0;
                }
            }
        }
        action.transform = CGAffineTransformTranslate(
            baselineValue.CGAffineTransformValue, 0.0, offset);
        [railLog appendFormat:@" %@%@@%.0f+%.0f",
            action.accessibilityIdentifier.length ? [action.accessibilityIdentifier stringByReplacingOccurrencesOfString:@"id.reel_" withString:@""] : @"save",
            action.hidden ? @"(h)" : @"",
            CGRectGetMinY([action convertRect:action.bounds toView:root]) - offset, offset];
    }
    static NSString *lastRailLog;
    static NSUInteger railLogs;
    if (![railLog isEqualToString:lastRailLog] && railLogs++ < 40) {
        lastRailLog = [railLog copy];
        DNYTDebugLog(@"shorts", @"rail%@", railLog);
    }
}

static void DNYTPositionShortsDownload(UIView *host,
                                         UIView *action,
                                         UIButton *download) {
    NSArray<NSLayoutConstraint *> *constraints = objc_getAssociatedObject(
        download, DNYTShortsDownloadConstraintsAssociation);
    NSInteger position = [NSUserDefaults.standardUserDefaults
        integerForKey:@"DNYT.Preference.Shorts.DownloadPosition"];
    BOOL legacyHost = [NSStringFromClass(host.class) containsString:@"ReelWatchPlaybackOverlayView"];
    if (position == 0 && !legacyHost) {
        if (constraints.count != 0) [NSLayoutConstraint deactivateConstraints:constraints];
        download.translatesAutoresizingMaskIntoConstraints = YES;
        UIEdgeInsets safe = host.safeAreaInsets;
        download.frame = CGRectMake(round(CGRectGetWidth(host.bounds) - safe.right - 12.0 - 36.0),
                                    round(safe.top + 65.0), 36.0, 36.0);
        download.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
        return;
    }
    if (position == 0) {
        if (download.translatesAutoresizingMaskIntoConstraints) {
            download.translatesAutoresizingMaskIntoConstraints = NO;
        }
        if (constraints == nil) {
            constraints = @[
                [download.widthAnchor constraintEqualToConstant:36.0],
                [download.heightAnchor constraintEqualToConstant:36.0],
                [download.trailingAnchor constraintEqualToAnchor:
                    host.safeAreaLayoutGuide.trailingAnchor constant:-12.0],
                [download.topAnchor constraintEqualToAnchor:
                    host.safeAreaLayoutGuide.topAnchor constant:65.0]
            ];
            objc_setAssociatedObject(download,
                DNYTShortsDownloadConstraintsAssociation,
                constraints, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [NSLayoutConstraint activateConstraints:constraints];
        [host layoutIfNeeded];
        return;
    }

    if (constraints.count != 0) {
        [NSLayoutConstraint deactivateConstraints:constraints];
    }
    download.translatesAutoresizingMaskIntoConstraints = YES;
    CGFloat centerX = CGRectGetWidth(host.bounds) - 32.0;
    CGFloat top = host.safeAreaInsets.top + 65.0;
    if (action == nil && !CGRectIsEmpty(download.frame) &&
        CGRectGetWidth(download.frame) >= 35.0) {
        return;
    }
    if (action != nil) {
        CGRect frame = [action convertRect:action.bounds toView:host];
        centerX = CGRectGetMidX(frame);
        top = CGRectGetMinY(frame) - 48.0;
    }
    top = MAX(host.safeAreaInsets.top + 52.0, top);
    download.frame = CGRectMake(round(centerX - 18.0), round(top), 36.0, 36.0);
    if (action != nil) {
        // Switching tabs resizes the Shorts container, and YouTube moves the
        // rail after this layout pass without running it again, which left
        // Download where Like used to be. Place it again once things settle.
        __weak UIView *weakHost = host;
        __weak UIView *weakAction = action;
        __weak UIButton *weakDownload = download;
        for (NSNumber *delay in @[@0.05, @0.4]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIView *h = weakHost;
                UIView *a = weakAction;
                UIButton *d = weakDownload;
                if (h == nil || a == nil || d == nil || d.superview != h || a.window == nil) return;
                CGRect frame = [a convertRect:a.bounds toView:h];
                CGFloat settledTop = MAX(h.safeAreaInsets.top + 52.0, CGRectGetMinY(frame) - 48.0);
                CGRect settled = CGRectMake(round(CGRectGetMidX(frame) - 18.0), round(settledTop), 36.0, 36.0);
                if (!CGRectEqualToRect(settled, d.frame)) d.frame = settled;
            });
        }
    }
    download.autoresizingMask =
        UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin;
}

static NSString *DNYTShortsHookKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@", NSStringFromClass(cls),
                                      NSStringFromSelector(selector)];
}

static IMP DNYTShortsOriginal(id receiver, SEL selector,
                                NSUInteger ordinal) {
    NSUInteger candidate = 0;
    for (Class cls = object_getClass(receiver); cls != Nil;
         cls = class_getSuperclass(cls)) {
        IMP original = (IMP)[DNYTShortsOriginals[
            DNYTShortsHookKey(cls, selector)] pointerValue];
        if (original != NULL &&
            original != (IMP)DNYTReelLayout &&
            original != (IMP)DNYTReelOverlayLayout &&
            original != (IMP)DNYTShortsControllerLayout &&
            original != (IMP)DNYTPausedLayout &&
            original != (IMP)DNYTInteractiveStickerLayout) {
            if (candidate == ordinal) {
                return original;
            }
            candidate++;
        }
    }
    return NULL;
}

static void DNYTInvokeShortsOriginal(id receiver, SEL selector) {
    NSMutableDictionary *threadState = NSThread.currentThread.threadDictionary;
    NSString *depthKey = [NSString stringWithFormat:
        @"DNYT.Shorts.%p.%@", receiver, NSStringFromSelector(selector)];
    NSUInteger depth = [threadState[depthKey] unsignedIntegerValue];
    IMP original = DNYTShortsOriginal(receiver, selector, depth);
    if (original == NULL) return;

    threadState[depthKey] = @(depth + 1);
    @try {
        ((void (*)(id, SEL))original)(receiver, selector);
    } @finally {
        if (depth == 0) {
            [threadState removeObjectForKey:depthKey];
        } else {
            threadState[depthKey] = @(depth);
        }
    }
}

static Method DNYTShortsDirectMethod(Class cls, SEL selector) {
    if (cls == Nil) return NULL;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method result = NULL;
    for (unsigned int index = 0; index < count; index++) {
        if (method_getName(methods[index]) == selector) {
            result = methods[index];
            break;
        }
    }
    free(methods);
    return result;
}

static BOOL DNYTShortsIsReplacement(IMP implementation) {
    return implementation == (IMP)DNYTReelLayout ||
        implementation == (IMP)DNYTReelOverlayLayout ||
        implementation == (IMP)DNYTShortsControllerLayout ||
        implementation == (IMP)DNYTPausedLayout ||
        implementation == (IMP)DNYTInteractiveStickerLayout;
}

static id DNYTShortsObject(id receiver, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [receiver respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, selector) : nil;
}

static id DNYTShortsResponseFromObject(id object,
                                         NSHashTable *visited,
                                         NSUInteger depth) {
    if (object == nil || depth > 7 || [visited containsObject:object]) {
        return nil;
    }
    [visited addObject:object];
    id response = DNYTShortsObject(object, @"contentPlayerResponse") ?:
        DNYTShortsObject(object, @"playerResponse");
    if (response != nil) {
        return response;
    }
    for (NSString *name in @[@"_youtubeiOSPlayerViewController", @"parentResponder",
                              @"parentViewController", @"eventsDelegate",
                              @"playbackController", @"activeVideoPlayerOverlay"]) {
        id related = DNYTShortsObject(object, name);
        response = DNYTShortsResponseFromObject(related, visited, depth + 1);
        if (response != nil) {
            return response;
        }
    }
    if ([object isKindOfClass:UIResponder.class]) {
        return DNYTShortsResponseFromObject(
            ((UIResponder *)object).nextResponder, visited, depth + 1);
    }
    return nil;
}

static NSMutableDictionary<NSString *, NSNumber *> *DNYTShortsBarrenClasses;

static id DNYTShortsPlayerResponseFromObject(id object) {
    if (object == nil) return nil;
    NSString *name = NSStringFromClass([object class]);
    if (DNYTShortsBarrenClasses == nil) {
        DNYTShortsBarrenClasses = [NSMutableDictionary dictionary];
    }
    if (DNYTShortsBarrenClasses[name].integerValue >= 3) return nil;

    NSHashTable *visited = [NSHashTable hashTableWithOptions:
        NSPointerFunctionsObjectPointerPersonality];
    id result = DNYTShortsResponseFromObject(object, visited, 0);
    if (result != nil) {
        [DNYTShortsBarrenClasses removeObjectForKey:name];
    } else {
        DNYTShortsBarrenClasses[name] =
            @(DNYTShortsBarrenClasses[name].integerValue + 1);
    }
    return result;
}

@interface DNYTShortsDownloadTarget : NSObject
+ (instancetype)sharedTarget;
- (void)downloadTapped:(UIButton *)sender;
@end

@implementation DNYTShortsDownloadTarget
+ (instancetype)sharedTarget {
    static DNYTShortsDownloadTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTShortsDownloadTarget new]; });
    return target;
}
- (void)downloadTapped:(UIButton *)sender {
    [DNYTShortsBarrenClasses removeAllObjects];
    id fromView = DNYTShortsPlayerResponseFromObject(sender);
    id response = fromView ?: DNYTLatestShortsPlayerResponse;
    DNYTDownloadCoordinator.sharedCoordinator.playerResponse = response;
    [DNYTDownloadCoordinator.sharedCoordinator
        showShortsDownloadMenuFromView:sender];
}
@end

static double DNYTShortsDouble(id receiver, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        SEL selector = NSSelectorFromString(name);
        if ([receiver respondsToSelector:selector]) {
            return ((double (*)(id, SEL))objc_msgSend)(receiver, selector);
        }
    }
    return 0.0;
}

static id DNYTShortsParent(id receiver) {
    SEL selector = NSSelectorFromString(@"parentViewController");
    return [receiver respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, selector)
        : nil;
}

static id DNYTFindShortsController(id receiver) {
    id current = receiver;
    for (NSInteger index = 0; current != nil && index < 10; index++) {
        NSString *name = NSStringFromClass([current class]).lowercaseString;
        if ([name containsString:@"shorts"] || [name containsString:@"reel"]) {
            return current;
        }
        id parent = DNYTShortsParent(current);
        if (parent != nil && parent != current) {
            current = parent;
        } else if ([current isKindOfClass:UIResponder.class]) {
            current = ((UIResponder *)current).nextResponder;
        } else {
            break;
        }
    }
    return nil;
}

static BOOL DNYTAdvanceShort(id controller, id sender) {
    for (NSString *name in @[
        @"reelContentViewRequestsAdvanceToNextVideo:",
        @"advanceToNextVideo:",
        @"advanceToNextVideo",
        @"scrollToNextVideo"
    ]) {
        SEL selector = NSSelectorFromString(name);
        Method method = class_getInstanceMethod([controller class], selector);
        if (method == NULL) {
            continue;
        }
        if (method_getNumberOfArguments(method) == 3) {
            ((void (*)(id, SEL, id))objc_msgSend)(controller, selector, sender);
        } else {
            ((void (*)(id, SEL))objc_msgSend)(controller, selector);
        }
        return YES;
    }
    SEL reelAdvance = NSSelectorFromString(@"advanceToNextReelWithTransitionType:");
    id current = controller;
    for (NSInteger depth = 0; current != nil && depth < 8; depth++) {
        Method method = class_getInstanceMethod([current class], reelAdvance);
        if (method != NULL) {
            char type[8] = {0};
            method_getArgumentType(method, 2, type, sizeof(type));
            if (strchr("qQiIlL", type[0]) != NULL && type[1] == 0) {
                ((void (*)(id, SEL, long long))objc_msgSend)(current, reelAdvance, 0);
                return YES;
            }
        }
        id parent = DNYTShortsParent(current);
        current = parent != nil && parent != current ? parent
            : ([current isKindOfClass:UIResponder.class] ? ((UIResponder *)current).nextResponder : nil);
    }
    UIView *view = [controller isKindOfClass:UIViewController.class] ? ((UIViewController *)controller).view : nil;
    for (UIView *candidate = view.superview; candidate != nil; candidate = candidate.superview) {
        if (![candidate isKindOfClass:UIScrollView.class]) continue;
        UIScrollView *pager = (UIScrollView *)candidate;
        CGFloat page = CGRectGetHeight(pager.bounds);
        if (page < 100.0 || page < CGRectGetHeight(view.bounds) * 0.9) continue;
        CGFloat next = round(pager.contentOffset.y / page) * page + page;
        if (next > pager.contentSize.height - page + 1.0) break;
        [pager setContentOffset:CGPointMake(pager.contentOffset.x, next) animated:YES];
        return YES;
    }
    return NO;
}

@interface DNYTShortsPinchTarget : NSObject <UIGestureRecognizerDelegate>
@end

@implementation DNYTShortsPinchTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    if ([other isKindOfClass:UIPinchGestureRecognizer.class]) return NO;
    if ([other.view isKindOfClass:UIScrollView.class] &&
        other == ((UIScrollView *)other.view).panGestureRecognizer) return NO;
    return YES;
}

- (void)stopPagerUnder:(UIView *)view {
    UIScrollView *pager = nil;
    for (UIView *candidate = view.superview; candidate != nil; candidate = candidate.superview) {
        if ([candidate isKindOfClass:UIScrollView.class]) {
            pager = (UIScrollView *)candidate;
            break;
        }
    }
    if (pager == nil) return;
    CGFloat page = CGRectGetHeight(pager.bounds);
    CGPoint offset = pager.contentOffset;
    pager.panGestureRecognizer.enabled = NO;
    pager.panGestureRecognizer.enabled = YES;
    if (page > 1.0) {
        CGFloat snapped = round(offset.y / page) * page;
        if (fabs(snapped - offset.y) > 0.5) [pager setContentOffset:CGPointMake(offset.x, snapped) animated:YES];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    if (![other isKindOfClass:UIPinchGestureRecognizer.class] || other == gesture) return NO;
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    return DNYTFeatureEnabled(@"DNYT.Preference.Shorts.PinchFullscreen");
}

- (void)pinched:(UIPinchGestureRecognizer *)pinch {
    if (pinch.state == UIGestureRecognizerStateBegan) {
        [self stopPagerUnder:pinch.view];
        return;
    }
    if (pinch.state != UIGestureRecognizerStateEnded) return;
    BOOL active = DNYTShortsNewFullscreenActive();
    if (pinch.scale > 1.0 && !active) {
        DNYTSetShortsNewFullscreen(pinch.view, YES);
    } else if (pinch.scale < 1.0 && active) {
        DNYTSetShortsNewFullscreen(pinch.view, NO);
    }
}
@end

static const void *DNYTShortsPinchAssociation = &DNYTShortsPinchAssociation;
static const void *DNYTShortsRetryAssociation = &DNYTShortsRetryAssociation;
static void DNYTConfigureReelView(UIView *receiver, BOOL showDownload);
static IMP OriginalReelElementLayout;

// The Shorts top bar is its own element, so the Top Bar toggles for
// Messages and Search are applied here too. The buttons have no ids and
// localized labels, so they're matched by icon name.
extern "C" NSString *DNYTElementIconName(UIView *view);
extern "C" void DNYTEnsureElementIconNames(void);

static UIView *DNYTShortsTopBar(UIView *view, NSUInteger depth) {
    if ([view.accessibilityIdentifier isEqualToString:@"eml.top_bar"]) return view;
    if (depth >= 4) return nil;
    for (UIView *child in view.subviews) {
        UIView *bar = DNYTShortsTopBar(child, depth + 1);
        if (bar != nil) return bar;
    }
    return nil;
}

static NSString *DNYTShortsTopBarHideKey(UIView *icon) {
    // The icon's name is on whichever node loaded the image, so look
    // through the whole slot.
    NSMutableArray *stack = [NSMutableArray arrayWithObject:icon];
    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if ([view.accessibilityIdentifier isEqualToString:@"id.reel_more_button"]) return @"DNYT.Preference.Shorts.MoreHidden";
        NSString *name = DNYTElementIconName(view).lastPathComponent.lowercaseString;
        if ([name hasPrefix:@"bubble_stack"]) return @"DNYT.Preference.Navigation.MessagesHidden";
        if ([name containsString:@"search"]) return @"DNYT.Preference.Navigation.SearchHidden";
        [stack addObjectsFromArray:view.subviews];
    }
    return nil;
}

static NSInteger const DNYTShortsSpeedTag = 0x59544B53;
static NSString *const DNYTShortsSpeedButtonKey = @"DNYT.Preference.Shorts.SpeedButton";

@interface DNYTShortsSpeedTarget : NSObject
+ (instancetype)sharedTarget;
- (void)speedTapped:(UIButton *)sender;
@end

@implementation DNYTShortsSpeedTarget
+ (instancetype)sharedTarget {
    static DNYTShortsSpeedTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTShortsSpeedTarget new]; });
    return target;
}

- (void)speedTapped:(UIButton *)sender {
    DNYTOpenShortsSpeedSheet(sender);
}
@end

// Speed button left of the top bar icons, opening the same speed sheet as
// the menu.
static void DNYTPlaceShortsSpeedButton(UIView *bar, NSArray<UIView *> *icons, NSSet<UIView *> *removed) {
    UIButton *button = nil;
    for (UIView *child in bar.subviews) {
        if (child.tag == DNYTShortsSpeedTag && [child isKindOfClass:UIButton.class]) button = (UIButton *)child;
    }
    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *icon in icons) {
        if (![removed containsObject:icon] && !icon.hidden) [visible addObject:icon];
    }
    if (!DNYTFeatureEnabled(DNYTShortsSpeedButtonKey) || visible.count == 0) {
        button.hidden = YES;
        return;
    }
    if (button == nil) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = DNYTShortsSpeedTag;
        button.accessibilityLabel = DNYTLocalized(@"Playback Speed");
        button.tintColor = UIColor.whiteColor;
        UIImage *image = [UIImage systemImageNamed:@"gauge.with.dots.needle.67percent"] ?:
            [UIImage systemImageNamed:@"speedometer"];
        [button setImage:image forState:UIControlStateNormal];
        [button setPreferredSymbolConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:20.0 weight:UIImageSymbolWeightMedium]
                                forImageInState:UIControlStateNormal];
        button.layer.shadowColor = UIColor.blackColor.CGColor;
        button.layer.shadowOpacity = 0.4;
        button.layer.shadowRadius = 3.0;
        button.layer.shadowOffset = CGSizeMake(0.0, 1.0);
        [button addTarget:DNYTShortsSpeedTarget.sharedTarget action:@selector(speedTapped:)
         forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:button];
    }
    UIView *first = visible.firstObject;
    CGFloat spacing = visible.count >= 2
        ? (CGRectGetMidX(visible[1].frame) - CGRectGetMidX(first.frame)) : CGRectGetWidth(first.bounds) + 8.0;
    if (spacing < CGRectGetWidth(first.bounds)) spacing = CGRectGetWidth(first.bounds) + 8.0;
    CGRect frame = first.frame;
    frame = CGRectOffset(frame, first.transform.tx - spacing, 0.0);
    button.hidden = frame.origin.x < 0.0;
    button.frame = frame;
    [bar bringSubviewToFront:button];
}

static NSString *const DNYTShortsTopTitleKey = @"DNYT.Preference.Shorts.TopTitleHidden";
static NSString *const DNYTShortsTopAskKey = @"DNYT.Preference.Shorts.TopAskHidden";
static NSString *const DNYTShortsTopMuteKey = @"DNYT.Preference.Shorts.TopMuteHidden";

// Every piece of the Shorts top bar with its icon name and label, once per new layout.
static void DNYTLogShortsTopBar(UIView *bar) {
    DNYTEnsureElementIconNames();
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (UIView *child in bar.subviews) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        NSMutableArray *stack = [NSMutableArray arrayWithObject:child];
        while (stack.count && names.count < 12) {
            UIView *view = stack.lastObject;
            [stack removeLastObject];
            NSString *name = DNYTElementIconName(view).lastPathComponent;
            if (name.length) [names addObject:name];
            if (view.accessibilityIdentifier.length) [names addObject:[@"id:" stringByAppendingString:view.accessibilityIdentifier]];
            if (view.accessibilityLabel.length) [names addObject:[@"label:" stringByAppendingString:view.accessibilityLabel]];
            if ([view respondsToSelector:@selector(elementRenderer)]) {
                id renderer = ((id (*)(id, SEL))objc_msgSend)(view, @selector(elementRenderer));
                NSData *data = [renderer respondsToSelector:@selector(data)]
                    ? ((NSData *(*)(id, SEL))objc_msgSend)(renderer, @selector(data)) : nil;
                // Readable runs of 6+ characters in the element's data.
                NSMutableArray<NSString *> *runs = [NSMutableArray array];
                const uint8_t *bytes = (const uint8_t *)data.bytes;
                NSUInteger start = 0;
                for (NSUInteger i = 0; i <= data.length && runs.count < 12; i++) {
                    BOOL printable = i < data.length && bytes[i] >= 0x20 && bytes[i] < 0x7f;
                    if (printable) continue;
                    if (i - start >= 6) [runs addObject:[[NSString alloc] initWithBytes:bytes + start length:MIN(i - start, 40) encoding:NSASCIIStringEncoding] ?: @""];
                    start = i + 1;
                }
                if (runs.count) [names addObject:[NSString stringWithFormat:@"data:{%@}", [runs componentsJoinedByString:@";"]]];
            }
            [stack addObjectsFromArray:view.subviews];
        }
        [parts addObject:[NSString stringWithFormat:@"%@ %.0f,%.0f %.0fx%.0f [%@]", NSStringFromClass(child.class),
            child.frame.origin.x, child.frame.origin.y, child.bounds.size.width, child.bounds.size.height,
            [names componentsJoinedByString:@" "]]];
    }
    static NSString *last;
    NSString *line = [parts componentsJoinedByString:@" | "];
    if ([line isEqualToString:last]) return;
    last = line;
    DNYTDebugLog(@"shorts-top", @"%@", line);
}

extern "C" void DNYTApplyShortsTopBarView(UIView *bar) {
    if (bar == nil) return;
    DNYTLogShortsTopBar(bar);
    NSMutableArray<UIView *> *icons = [NSMutableArray array];
    for (UIView *child in bar.subviews) {
        if (child.tag == DNYTShortsSpeedTag) continue;
        CGSize size = child.bounds.size;
        if (size.width > 0.0 && size.width <= 48.0 && size.height <= 48.0) [icons addObject:child];
    }
    [icons sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        return a.center.x < b.center.x ? NSOrderedAscending
            : (a.center.x > b.center.x ? NSOrderedDescending : NSOrderedSame);
    }];
    NSMutableArray *keys = [NSMutableArray array];
    NSUInteger more = NSNotFound;
    for (UIView *icon in icons) {
        NSString *key = DNYTShortsTopBarHideKey(icon);
        if ([key isEqualToString:@"DNYT.Preference.Shorts.MoreHidden"]) more = keys.count;
        [keys addObject:key ?: @""];
    }
    // The "Shorts ▾" title: the wide piece at the far left with no id. It and Mute only show
    // while a Short is paused, so it also tells the two states apart.
    UIView *title = nil;
    for (UIView *child in bar.subviews) {
        if (child.tag == DNYTShortsSpeedTag || child.accessibilityIdentifier.length != 0) continue;
        if (CGRectGetWidth(child.bounds) > 48.0 && CGRectGetMinX(child.frame) < 40.0) title = child;
    }
    if (title != nil) DNYTSetShortsHidden(title, DNYTFeatureEnabled(DNYTShortsTopTitleKey));
    // Icons whose name wasn't caught go by place. YouTube's order is Mute (paused only), Ask (✦),
    // Messages, Search, ⋯: search is just left of ⋯ and messages left of that. Further left,
    // paused: Mute then Ask; playing: only Ask.
    if (more != NSNotFound) {
        NSMutableArray<NSNumber *> *further = [NSMutableArray array];
        for (NSUInteger i = 0; i < more; i++) {
            if ([keys[i] length] != 0) continue;
            NSUInteger fromMore = more - i;
            if (fromMore == 1) keys[i] = @"DNYT.Preference.Navigation.SearchHidden";
            else if (fromMore == 2) keys[i] = @"DNYT.Preference.Navigation.MessagesHidden";
            else [further addObject:@(i)];
        }
        if (title != nil) {
            if (further.count >= 1) keys[further[0].unsignedIntegerValue] = DNYTShortsTopMuteKey;
            if (further.count >= 2) keys[further[1].unsignedIntegerValue] = DNYTShortsTopAskKey;
        } else if (further.count >= 1) {
            keys[further.lastObject.unsignedIntegerValue] = DNYTShortsTopAskKey;
        }
    }
    NSMutableSet<UIView *> *removed = [NSMutableSet set];
    for (NSUInteger index = 0; index < icons.count; index++) {
        UIView *icon = icons[index];
        NSString *key = keys[index];
        if (key.length == 0) continue;
        BOOL hidden = DNYTFeatureEnabled(key);
        if (!hidden) objc_setAssociatedObject(icon, DNYTShortsTopHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTSetShortsHidden(icon, hidden);
        if (hidden) {
            objc_setAssociatedObject(icon, DNYTShortsTopHiddenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [removed addObject:icon];
        }
    }
    // Slide the buttons left of a hidden one over so there's no gap.
    CGFloat shift = 0.0;
    for (NSInteger i = (NSInteger)icons.count - 1; i >= 0; i--) {
        UIView *icon = icons[(NSUInteger)i];
        BOOL gone = [removed containsObject:icon];
        if (gone) {
            shift += (NSUInteger)i + 1 < icons.count
                ? icons[(NSUInteger)i + 1].center.x - icon.center.x
                : CGRectGetWidth(icon.bounds);
        }
        icon.transform = gone || shift == 0.0
            ? CGAffineTransformIdentity
            : CGAffineTransformMakeTranslation(shift, 0.0);
    }
    DNYTPlaceShortsSpeedButton(bar, icons, removed);
}

// The buttons are often added after this layout, so the display view
// hook in ContentVisibilityHooks also calls in when one is added.
extern "C" void DNYTShortsTopBarChildMoved(UIView *view) {
    UIView *bar = [view.accessibilityIdentifier isEqualToString:@"eml.top_bar"]
        ? view
        : ([view.superview.accessibilityIdentifier isEqualToString:@"eml.top_bar"] ? view.superview : nil);
    if (bar == nil) return;
    __weak UIView *weakBar = bar;
    [NSOperationQueue.mainQueue addOperationWithBlock:^{
        DNYTApplyShortsTopBarView(weakBar);
    }];
}

static const void *DNYTLensElementAssociation = &DNYTLensElementAssociation;

// The "Lens" pill YouTube shows in the middle of a paused Short is its own
// element (lens_paused_state.eml). Checked once per renderer, since these
// views are reused for other elements.
static BOOL DNYTIsLensElement(UIView *receiver) {
    if (![receiver respondsToSelector:@selector(elementRenderer)]) return NO;
    id renderer = ((id (*)(id, SEL))objc_msgSend)(receiver, @selector(elementRenderer));
    if (renderer == nil) return NO;
    NSArray *cached = objc_getAssociatedObject(receiver, DNYTLensElementAssociation);
    if (cached.count == 2 && cached[0] == renderer) return [cached[1] boolValue];
    BOOL lens = NO;
    if ([renderer respondsToSelector:@selector(data)]) {
        NSData *data = ((NSData *(*)(id, SEL))objc_msgSend)(renderer, @selector(data));
        static const char marker[] = "lens_paused_state";
        lens = data.length != 0 && memmem(data.bytes, data.length, marker, sizeof(marker) - 1) != NULL;
    }
    objc_setAssociatedObject(receiver, DNYTLensElementAssociation, @[renderer, @(lens)],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return lens;
}

// YouTube shows and hides this view itself when you pause, so the element
// inside it is what gets hidden.
static void DNYTApplyLensVisibility(UIView *receiver) {
    if (![receiver respondsToSelector:@selector(elementView)]) return;
    UIView *element = ((id (*)(id, SEL))objc_msgSend)(receiver, @selector(elementView));
    if (![element isKindOfClass:UIView.class]) return;
    DNYTSetShortsHidden(element, DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LensHidden") &&
                                   DNYTIsLensElement(receiver));
}

// The Lens pill is swapped into an element view that's already laid out, so
// check again whenever the element changes.
static IMP OriginalElementUpdate;
static void DNYTElementUpdate(UIView *receiver, SEL selector, id renderer, id responder) {
    ((void (*)(id, SEL, id, id))OriginalElementUpdate)(receiver, selector, renderer, responder);
    DNYTApplyLensVisibility(receiver);
}

static IMP OriginalAsyncElementUpdate;
static void DNYTAsyncElementUpdate(UIView *receiver, SEL selector, id renderer, id responder, id block) {
    ((void (*)(id, SEL, id, id, id))OriginalAsyncElementUpdate)(receiver, selector, renderer, responder, block);
    DNYTApplyLensVisibility(receiver);
}

static void DNYTReelElementLayout(UIView *receiver, SEL selector) {
    if (OriginalReelElementLayout != NULL) ((void (*)(id, SEL))OriginalReelElementLayout)(receiver, selector);
    DNYTApplyLensVisibility(receiver);
    DNYTApplyShortsTopBarView(DNYTShortsTopBar(receiver, 0));
    if (!DNYTShortsNewFullscreenActive() || receiver.alpha <= 0.01 || receiver.window == nil) return;
    Class containerClass = NSClassFromString(@"YTReelContainerView");
    UIView *container = receiver.superview;
    for (NSUInteger depth = 0; container != nil && depth < 8 && ![container isKindOfClass:containerClass]; depth++) {
        container = container.superview;
    }
    if (![container isKindOfClass:containerClass]) return;
    DNYTRegisterFadedShortsContainer(container);
    DNYTFadeShortsElement(receiver);
}

static void DNYTPrepareNewShortsContainer(UIView *receiver) {
    if (![NSStringFromClass(receiver.class) isEqualToString:@"YTReelContainerView"]) return;
    if (objc_getAssociatedObject(receiver, DNYTShortsPinchAssociation) == nil) {
        static DNYTShortsPinchTarget *target;
        if (target == nil) target = [DNYTShortsPinchTarget new];
        UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:target
                                                                                    action:@selector(pinched:)];
        pinch.delegate = target;
        pinch.cancelsTouchesInView = NO;
        [receiver addGestureRecognizer:pinch];
        objc_setAssociatedObject(receiver, DNYTShortsPinchAssociation, pinch, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// The progress bar under a Short.
static IMP OriginalShortsScrubberLayout;

static void DNYTShortsScrubberLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalShortsScrubberLayout)(receiver, selector);
    DNYTSetShortsHidden(receiver, DNYTFeatureEnabled(@"DNYT.Preference.Shorts.ProgressHidden"));
}

// Hide Download in Fullscreen: with the overlay hidden (pinch, or YouTube's Clear Screen) the
// download button goes too.
static BOOL DNYTShortsClearScreen;
static NSHashTable<UIView *> *DNYTShortsDownloadButtons;
static const void *DNYTShortsDownloadHiddenAssociation = &DNYTShortsDownloadHiddenAssociation;

static void DNYTApplyShortsDownloadHidden(UIView *download) {
    const BOOL cleared = (DNYTShortsClearScreen || DNYTShortsNewFullscreenActive()) &&
        DNYTFeatureEnabled(@"DNYT.Preference.Shorts.DownloadHiddenFullscreen");
    download.hidden = cleared || [objc_getAssociatedObject(download, DNYTShortsDownloadHiddenAssociation) boolValue];
}

void DNYTRefreshShortsDownloadButtons(void) {
    for (UIView *download in DNYTShortsDownloadButtons.allObjects) DNYTApplyShortsDownloadHidden(download);
}

static void DNYTShortsClearScreenChanged(id controller) {
    SEL active = NSSelectorFromString(@"isClearModeStateActive");
    if (![controller respondsToSelector:active]) return;
    DNYTShortsClearScreen = ((BOOL (*)(id, SEL))objc_msgSend)(controller, active);
    DNYTRefreshShortsDownloadButtons();
}

static IMP OriginalSetClearScreen;
static void DNYTSetClearScreen(id receiver, SEL selector, BOOL active) {
    ((void (*)(id, SEL, BOOL))OriginalSetClearScreen)(receiver, selector, active);
    DNYTShortsClearScreenChanged(receiver);
}

static IMP OriginalCommitClearScreen;
static void DNYTCommitClearScreen(id receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalCommitClearScreen)(receiver, selector);
    DNYTShortsClearScreenChanged(receiver);
}

static void DNYTConfigureReelView(UIView *receiver, BOOL showDownload) {
    [DNYTReelViews addObject:receiver];
    DNYTPrepareNewShortsContainer(receiver);
    if (showDownload) {
        DNYTApplyShortsActionVisibility(receiver);
        DNYTCompactShortsRail(receiver);
    }
    BOOL visibleHost = receiver.window != nil && !receiver.hidden &&
        receiver.alpha > 0.05 && CGRectGetWidth(receiver.bounds) > 200.0 &&
        CGRectGetHeight(receiver.bounds) > 300.0;
    UIView *action = showDownload && visibleHost
        ? DNYTVisibleShortsAction(receiver)
        : nil;
    UIView *downloadHost = action == nil
        ? DNYTCurrentShortsPlaybackOverlay(receiver)
        : DNYTShortsPlaybackOverlay(action, receiver);
    if (![NSStringFromClass(downloadHost.class) containsString:@"ReelWatchPlaybackOverlayView"]) {
        Class containerClass = NSClassFromString(@"YTReelContainerView");
        UIView *container = nil;
        for (UIView *candidate = action ?: receiver; candidate != nil; candidate = candidate.superview) {
            if (containerClass != Nil && [candidate isKindOfClass:containerClass]) {
                container = candidate;
                break;
            }
        }
        if (container == nil && containerClass != Nil && [receiver isKindOfClass:containerClass]) container = receiver;
        if (container != nil && showDownload && visibleHost) downloadHost = container;
        else if (container == nil && downloadHost != nil &&
                 ![NSStringFromClass(downloadHost.class) containsString:@"ReelWatchPlaybackOverlayView"]) downloadHost = nil;
    }
    UIButton *download = objc_getAssociatedObject(
        downloadHost, DNYTShortsDownloadAssociation);
    if (showDownload && visibleHost && downloadHost != nil &&
        download == nil) {
        download = [UIButton buttonWithType:UIButtonTypeSystem];
        download.tag = DNYTShortsDownloadTag;
        download.accessibilityIdentifier = @"DNYT Shorts Download";
        download.accessibilityLabel = DNYTLocalized(@"Download Short");
        download.tintColor = UIColor.whiteColor;
        [download setImage:DNYTDownloadGlyphImage()
                  forState:UIControlStateNormal];
        UIImageSymbolConfiguration *configuration =
            [UIImageSymbolConfiguration configurationWithPointSize:20.0
                                                            weight:UIImageSymbolWeightMedium];
        [download setPreferredSymbolConfiguration:configuration
                                  forImageInState:UIControlStateNormal];
        download.layer.shadowColor = UIColor.blackColor.CGColor;
        download.layer.shadowOpacity = 0.55;
        download.layer.shadowRadius = 4.0;
        download.layer.shadowOffset = CGSizeMake(0.0, 2.0);
        download.translatesAutoresizingMaskIntoConstraints = NO;
        [download addTarget:DNYTShortsDownloadTarget.sharedTarget
                     action:@selector(downloadTapped:)
           forControlEvents:UIControlEventTouchUpInside];
        [downloadHost addSubview:download];
        objc_setAssociatedObject(downloadHost, DNYTShortsDownloadAssociation,
            download, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (download != nil && download.superview == downloadHost) {
        if (action != nil) {
            objc_setAssociatedObject(download,
                DNYTShortsDownloadAnchoredAssociation, @YES,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        BOOL railMode = [NSUserDefaults.standardUserDefaults
            integerForKey:@"DNYT.Preference.Shorts.DownloadPosition"] != 0;
        BOOL anchored = [objc_getAssociatedObject(download,
            DNYTShortsDownloadAnchoredAssociation) boolValue];
        BOOL legacyHost = [NSStringFromClass(downloadHost.class) containsString:@"ReelWatchPlaybackOverlayView"];
        const BOOL hidden = !DNYTDownloadsEnabled() ||
            (railMode && !anchored && (legacyHost || !DNYTShortsNewFullscreenActive()));
        objc_setAssociatedObject(download, DNYTShortsDownloadHiddenAssociation, @(hidden),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (DNYTShortsDownloadButtons == nil) DNYTShortsDownloadButtons = [NSHashTable weakObjectsHashTable];
        [DNYTShortsDownloadButtons addObject:download];
        DNYTApplyShortsDownloadHidden(download);
        DNYTPositionShortsDownload(downloadHost, action, download);
        [downloadHost bringSubviewToFront:download];
        NSMutableArray<UIView *> *stack =
            [NSMutableArray arrayWithObject:downloadHost];
        NSUInteger duplicates = 0;
        while (stack.count != 0) {
            UIView *candidate = stack.lastObject;
            [stack removeLastObject];
            for (UIView *subview in candidate.subviews) {
                if (subview.tag == DNYTShortsDownloadTag &&
                    subview != download) {
                    duplicates++;
                    [subview removeFromSuperview];
                } else {
                    [stack addObject:subview];
                }
            }
        }
        (void)duplicates;
    }
    if (showDownload && download != nil && download.hidden && DNYTDownloadsEnabled() && action == nil &&
        downloadHost != nil) {
        NSUInteger retries = [objc_getAssociatedObject(downloadHost, DNYTShortsRetryAssociation) unsignedIntegerValue];
        if (retries < 4) {
            objc_setAssociatedObject(downloadHost, DNYTShortsRetryAssociation, @(retries + 1),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            static const double delays[] = {0.3, 0.7, 1.5, 3.0};
            __weak UIView *weakReceiver = receiver;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[retries] * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIView *strongReceiver = weakReceiver;
                if (strongReceiver.window != nil) DNYTConfigureReelView(strongReceiver, YES);
            });
        }
    } else if (download != nil && !download.hidden) {
        objc_setAssociatedObject(downloadHost, DNYTShortsRetryAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    static NSTimeInterval lastResolve = 0.0;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (DNYTLatestShortsPlayerResponse == nil || now - lastResolve > 0.5) {
        lastResolve = now;
        id response = DNYTShortsPlayerResponseFromObject(receiver);
        if (response != nil) {
            DNYTLatestShortsPlayerResponse = response;
        }
    }
}

static void DNYTReelLayout(UIView *receiver, SEL selector) {
    DNYTInvokeShortsOriginal(receiver, selector);
    DNYTConfigureReelView(receiver, NO);
}

static void DNYTReelOverlayLayout(UIView *receiver, SEL selector) {
    DNYTInvokeShortsOriginal(receiver, selector);
    DNYTConfigureReelView(receiver, YES);
}

static void DNYTShortsControllerLayout(UIViewController *receiver,
                                         SEL selector) {
    DNYTInvokeShortsOriginal(receiver, selector);
    DNYTConfigureReelView(receiver.view, YES);
    if (![objc_getAssociatedObject(receiver,
            DNYTShortsInitialRefreshAssociation) boolValue]) {
        objc_setAssociatedObject(receiver,
            DNYTShortsInitialRefreshAssociation, @YES,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UIViewController *weakReceiver = receiver;
        for (NSNumber *delay in @[@0.08, @0.30]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    UIViewController *controller = weakReceiver;
                    if (controller.view.window != nil) {
                        DNYTConfigureReelView(controller.view, YES);
                    }
                });
        }
    }
}

static void DNYTPausedLayout(UIView *receiver, SEL selector) {
    DNYTInvokeShortsOriginal(receiver, selector);
    BOOL hidden = DNYTFeatureEnabled(@"DNYT.Preference.Shorts.PauseCardHidden");
    DNYTSetShortsHidden(receiver, hidden);
}

static void DNYTInteractiveStickerLayout(UIView *receiver, SEL selector) {
    DNYTInvokeShortsOriginal(receiver, selector);
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        NSStringFromClass(receiver.class).lowercaseString,
        receiver.accessibilityIdentifier.lowercaseString ?: @"",
        receiver.description.lowercaseString ?: @""];
    BOOL product = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        ([token containsString:@"product"] ||
         [token containsString:@"shopping"]);
    BOOL stickerAd = DNYTFeatureEnabled(@"DNYT.Preference.Shorts.StickerAdsHidden") &&
        (([token containsString:@"sticker"] &&
          ([token containsString:@"sponsor"] ||
           [token containsString:@"promot"] ||
           [token containsString:@"brand"] ||
           [token containsString:@"product"])) ||
         [token containsString:@"shorts_ads_shopping"]);
    DNYTSetShortsHidden(receiver, product || stickerAd);
}

static void DNYTInstallShortsLayout(NSString *className, IMP replacement) {
    Class cls = NSClassFromString(className);
    SEL selector = @selector(layoutSubviews);
    if (DNYTShortsDirectMethod(cls, selector) == NULL) return;
    NSString *key = DNYTShortsHookKey(cls, selector);
    if ([DNYTShortsInstalledHooks containsObject:key]) return;
    IMP current = method_getImplementation(class_getInstanceMethod(cls, selector));
    if (DNYTShortsIsReplacement(current)) return;
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className, @"layoutSubviews",
                                  replacement, &original) &&
        original != NULL && !DNYTShortsIsReplacement(original)) {
        DNYTShortsOriginals[key] =
            [NSValue valueWithPointer:(const void *)original];
        [DNYTShortsInstalledHooks addObject:key];
    }
}

static void DNYTInstallShortsController(NSString *className) {
    SEL selector = @selector(viewDidLayoutSubviews);
    Class cls = NSClassFromString(className);
    if (DNYTShortsDirectMethod(cls, selector) == NULL) return;
    NSString *key = DNYTShortsHookKey(cls, selector);
    if ([DNYTShortsInstalledHooks containsObject:key]) return;
    IMP current = method_getImplementation(class_getInstanceMethod(cls, selector));
    if (DNYTShortsIsReplacement(current)) return;
    IMP original = NULL;
    if (DNYTInstallInstanceHook(className,
                                  NSStringFromSelector(selector),
                                  (IMP)DNYTShortsControllerLayout,
                                  &original) && original != NULL &&
        !DNYTShortsIsReplacement(original)) {
        DNYTShortsOriginals[key] =
            [NSValue valueWithPointer:(const void *)original];
        [DNYTShortsInstalledHooks addObject:key];
    }
}

static const void *DNYTShortsLoopAssociation = &DNYTShortsLoopAssociation;

// Comments (or the description) are open over the Short.
static BOOL DNYTShortsPanelOpen(id shorts) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Shorts.AutoScrollWaitForComments")) return NO;
    UIWindow *window = [shorts isKindOfClass:UIViewController.class]
        ? ((UIViewController *)shorts).view.window : nil;
    if (window == nil) return NO;
    static Class panelClass;
    if (panelClass == Nil) panelClass = NSClassFromString(@"YTEngagementPanelView");
    if (panelClass == Nil) return NO;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    while (stack.count != 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden || view.alpha < 0.01) continue;
        if ([view isKindOfClass:panelClass]) {
            CGRect frame = [view convertRect:view.bounds toView:nil];
            if (CGRectGetHeight(CGRectIntersection(frame, window.bounds)) > 40.0) return YES;
            continue;
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return NO;
}

// Auto-scroll's progress through the Short a player has now.
@interface DNYTShortsRun : NSObject
@property(nonatomic, strong) id videoID;
@property(nonatomic) CFTimeInterval since;
@property(nonatomic) double lastTime;
@property(nonatomic) BOOL started; // seen in its first half
@property(nonatomic) BOOL left;    // already scrolled on from it
@end
@implementation DNYTShortsRun
@end
static const void *DNYTShortsRunAssociation = &DNYTShortsRunAssociation;

static void DNYTShortsTimeChanged(NSNotification *notification) {
    id player = notification.object;
    id shorts = DNYTFindShortsController(player);
    if (shorts == nil) {
        return;
    }
    static CFTimeInterval lastLookup = 0.0;
    if (DNYTLatestShortsPlayerResponse == nil ||
        CACurrentMediaTime() - lastLookup > 1.0) {
        lastLookup = CACurrentMediaTime();
        id response = DNYTShortsPlayerResponseFromObject(player) ?:
            DNYTShortsPlayerResponseFromObject(shorts);
        if (response != nil) {
            DNYTLatestShortsPlayerResponse = response;
        }
    }
    double time = [notification.userInfo[@"time"] doubleValue];
    double duration = DNYTShortsDouble(player, @[
        @"currentVideoTotalMediaTime",
        @"currentVideoTotalTime",
        @"currentVideoDuration",
        @"totalMediaTime"
    ]);

    if (DNYTShortsLimitReached()) {
        return;
    }
    if (!DNYTFeatureEnabled(@"autoSkipShorts") && DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LoopDisabled") &&
        duration > 1.0) {
        const double previous =
            [objc_getAssociatedObject(shorts, DNYTShortsLastTimeAssociation) doubleValue];
        objc_setAssociatedObject(shorts, DNYTShortsLastTimeAssociation, @(time),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // The end, or the jump back to the start if the time updates missed it.
        const BOOL ended = time >= duration - 0.3 ||
            (previous >= duration - 1.0 && time < 1.0);
        if (!ended && time < duration * 0.5) {
            objc_setAssociatedObject(shorts, DNYTShortsLoopAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (ended &&
                   ![objc_getAssociatedObject(shorts, DNYTShortsLoopAssociation) boolValue]) {
            objc_setAssociatedObject(shorts, DNYTShortsLoopAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            SEL pause = NSSelectorFromString(@"pause");
            if ([player respondsToSelector:pause]) ((void (*)(id, SEL))objc_msgSend)(player, pause);
        }
        return;
    }
    if (!DNYTFeatureEnabled(@"autoSkipShorts") || duration <= 1.0) {
        return;
    }
    SEL currentVideo = NSSelectorFromString(@"currentVideoID");
    id playingID = [player respondsToSelector:currentVideo]
        ? ((id (*)(id, SEL))objc_msgSend)(player, currentVideo) : nil;
    if (playingID == nil) playingID = [NSString stringWithFormat:@"%p", shorts];
    // The player already has the next Short while the last time updates of the one that ended
    // still arrive. Those look like the end of the new one and would skip it, so a Short can
    // only end once it was seen playing its first half.
    DNYTShortsRun *run = objc_getAssociatedObject(player, DNYTShortsRunAssociation);
    if (![run.videoID isEqual:playingID]) {
        run = [DNYTShortsRun new];
        run.videoID = playingID;
        run.since = CACurrentMediaTime();
        objc_setAssociatedObject(player, DNYTShortsRunAssociation, run, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!run.started) {
        if (time < duration * 0.5) run.started = YES;
        run.lastTime = run.started ? time : 0.0;
        return;
    }
    const double previous = run.lastTime;
    run.lastTime = time;
    // Wait for the real end: either the last frames, or the jump back to the
    // start when the Short loops.
    const BOOL ended = time >= duration - 0.08 ||
        (previous >= duration - 1.0 && time < 1.0);
    if (!ended) {
        // Playing again after a loop: its next end counts again.
        if (time < duration * 0.5 && time >= 1.0) run.left = NO;
        return;
    }
    if (run.left || CACurrentMediaTime() - run.since < 0.7) return;
    // Hold off while comments are open; the next loop end tries again.
    if (DNYTShortsPanelOpen(shorts)) return;
    run.left = YES;
    id delayValue = DNYTPreferenceObject(@"DNYT.Preference.Shorts.AutoScrollDelay");
    const double delay = [delayValue respondsToSelector:@selector(doubleValue)]
        ? MAX(0.0, MIN([delayValue doubleValue], 5.0)) : 0.0;
    if (delay <= 0.0) {
        if (!DNYTAdvanceShort(shorts, player)) run.left = NO;
        return;
    }
    __weak id weakShorts = shorts;
    __weak id weakPlayer = player;
    SEL videoGetter = NSSelectorFromString(@"currentVideoID");
    id videoID = [player respondsToSelector:videoGetter]
        ? ((id (*)(id, SEL))objc_msgSend)(player, videoGetter) : nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id strongShorts = weakShorts;
        id strongPlayer = weakPlayer;
        if (strongShorts == nil || strongPlayer == nil ||
            !DNYTFeatureEnabled(@"autoSkipShorts")) {
            return;
        }
        // Skip if the user already moved to another Short.
        id nowID = [strongPlayer respondsToSelector:videoGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(strongPlayer, videoGetter) : nil;
        if (videoID != nil && ![videoID isEqual:nowID]) return;
        if (DNYTShortsPanelOpen(strongShorts)) {
            run.left = NO;
            return;
        }
        if (!DNYTAdvanceShort(strongShorts, strongPlayer)) run.left = NO;
    });
}

void DNYTInstallShortsHooks(void) {
    NSString *clearScreen = @"googlemac_iPhone_YouTube_Modules_Reel_Features_ClearModeState_"
        "YTReelClearModeStateController_Impl_ImplLib.ReelClearModeStateControllerImpl";
    DNYTInstallInstanceHook(clearScreen, @"setIsClearModeStateActive:",
                              (IMP)DNYTSetClearScreen, &OriginalSetClearScreen);
    DNYTInstallInstanceHook(clearScreen, @"commitPendingClearModeState",
                              (IMP)DNYTCommitClearScreen, &OriginalCommitClearScreen);
    DNYTInstallInstanceHook(@"_ASDisplayView", @"setHidden:",
                              (IMP)DNYTDisplayViewSetHidden, &DNYTOrigDisplayViewSetHidden);
    DNYTInstallInstanceHook(@"_ASDisplayView", @"layoutSubviews",
                              (IMP)DNYTNodeViewLayout, &DNYTOrigNodeViewLayout);
    DNYTEnsureElementIconNames();
    if (DNYTReelViews == nil) {
        DNYTReelViews = [NSHashTable weakObjectsHashTable];
        DNYTShortsOriginals = [NSMutableDictionary dictionary];
        DNYTShortsInstalledHooks = [NSMutableSet set];
        [NSNotificationCenter.defaultCenter
            addObserverForName:@"DNYTPlaybackTimeDidChange"
            object:nil
            queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *notification) {
                DNYTShortsTimeChanged(notification);
            }];
    }
    for (NSString *className in @[
        @"YTReelContentView",
        @"YTReelPlayerView",
        @"YTShortsPlayerView",
        @"YTShortsPlayerViewControllerView",
        @"YTShortsPlayerViewSwift"
    ]) {
        DNYTInstallShortsLayout(className, (IMP)DNYTReelLayout);
    }
    DNYTInstallInstanceHook(@"YTReelScrubberHostView", @"layoutSubviews",
                              (IMP)DNYTShortsScrubberLayout, &OriginalShortsScrubberLayout);
    DNYTInstallInstanceHook(@"YTReelElementAsyncComponentView", @"layoutSubviews",
                              (IMP)DNYTReelElementLayout, &OriginalReelElementLayout);
    DNYTInstallInstanceHook(@"YTReelElementComponentView", @"updateElementRenderer:withParentResponder:",
                              (IMP)DNYTElementUpdate, &OriginalElementUpdate);
    DNYTInstallInstanceHook(@"YTReelElementAsyncComponentView",
                              @"updateElementRenderer:withParentResponder:asyncUpdateOnLoad:",
                              (IMP)DNYTAsyncElementUpdate, &OriginalAsyncElementUpdate);
    DNYTInstallShortsLayout(@"YTReelWatchPlaybackOverlayView",
                              (IMP)DNYTReelOverlayLayout);
    for (NSString *className in @[
        @"YTAppReelWatchRootViewController",
        @"YTReelWatchRootViewController",
        @"YTReelContainerViewController",
        @"YTReelPlaybackViewController",
        @"YTReelPlayerViewController",
        @"YTShortsPlayerViewController"
    ]) {
        DNYTInstallShortsController(className);
    }
    for (NSString *className in @[
        @"YTReelPausedStateCarouselView",
        @"YTReelPlayerPausedStateView"
    ]) {
        DNYTInstallShortsLayout(className, (IMP)DNYTPausedLayout);
    }
    for (NSString *className in @[
        @"YTReelInteractiveStickerView",
        @"YTShortsStickersView",
        @"YTShortsStickersViewSwift",
        @"YTReelStickersView"
    ]) {
        DNYTInstallShortsLayout(className,
                                  (IMP)DNYTInteractiveStickerLayout);
    }
}
