#import "../../DNYT.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../../UI/Notice.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const DNYTShortsLimitKey = @"DNYT.Preference.Shorts.LimitEnabled";
static NSString * const DNYTShortsLimitCountKey = @"DNYT.Preference.Shorts.LimitCount";

static NSMutableOrderedSet<NSString *> *DNYTShortsSeen;
static BOOL DNYTShortsBlocked;
static id DNYTShortsLimitObserver;

static NSInteger DNYTShortsLimitValue(void) {
    NSInteger value = [NSUserDefaults.standardUserDefaults
        integerForKey:DNYTShortsLimitCountKey];
    if (value < 1) value = 20;
    return MIN(value, 500);
}

BOOL DNYTShortsLimitReached(void) {
    return DNYTShortsBlocked;
}

static UIViewController *DNYTReelRootController(UIViewController *controller,
                                                  NSUInteger depth) {
    if (controller == nil || depth > 6) return nil;
    SEL active = NSSelectorFromString(@"activeReelPlaybackVideoID");
    if ([controller respondsToSelector:active]) return controller;
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = DNYTReelRootController(child, depth + 1);
        if (found != nil) return found;
    }
    return DNYTReelRootController(controller.presentedViewController, depth + 1);
}

static UIViewController *DNYTActiveReelController(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isHidden) continue;
            UIViewController *found = DNYTReelRootController(window.rootViewController, 0);
            if (found != nil) return found;
        }
    }
    return nil;
}

static UIScrollView *DNYTReelPager(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 8) return nil;
    for (UIView *child in view.subviews) {
        if ([child isKindOfClass:UIScrollView.class]) {
            UIScrollView *candidate = (UIScrollView *)child;
            if (CGRectGetHeight(candidate.bounds) > 200.0 &&
                candidate.contentSize.height > CGRectGetHeight(candidate.bounds)) {
                return candidate;
            }
        }
        UIScrollView *found = DNYTReelPager(child, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void DNYTApplyShortsBlock(UIViewController *reel) {
    UIScrollView *pager = DNYTReelPager(reel.view, 0);
    if (pager == nil) return;
    if (!pager.scrollEnabled) return;
    pager.scrollEnabled = NO;
}

static void DNYTNoteShort(NSString *videoID, UIViewController *reel) {
    if (videoID.length == 0) return;
    if (DNYTShortsSeen == nil) DNYTShortsSeen = [NSMutableOrderedSet orderedSet];
    const NSUInteger before = DNYTShortsSeen.count;
    [DNYTShortsSeen addObject:videoID];
    if (DNYTShortsSeen.count == before) return;

    const NSInteger limit = DNYTShortsLimitValue();
    if ((NSInteger)DNYTShortsSeen.count < limit) return;

    const BOOL announce = !DNYTShortsBlocked;
    DNYTShortsBlocked = YES;
    DNYTApplyShortsBlock(reel);
    if (announce) {
        DNYTShowNotice([NSString stringWithFormat:
            DNYTLocalized(@"Shorts limit reached (%ld). Restart YouTube to reset."),
            (long)limit]);
    }
}

static void DNYTShortsLimitTick(void) {
    if (!DNYTFeatureEnabled(DNYTShortsLimitKey)) return;
    static NSTimeInterval last = 0.0;
    const NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    if (now - last < 0.4) return;
    last = now;

    UIViewController *reel = DNYTActiveReelController();
    if (reel == nil) return;
    SEL active = NSSelectorFromString(@"activeReelPlaybackVideoID");
    id value = ((id (*)(id, SEL))objc_msgSend)(reel, active);
    if (![value isKindOfClass:NSString.class] || [value length] == 0) return;

    if (DNYTShortsBlocked) {
        DNYTApplyShortsBlock(reel);
        return;
    }
    DNYTNoteShort(value, reel);
}

void DNYTInstallShortsLimitHooks(void) {
    if (DNYTShortsLimitObserver != nil) return;
    DNYTShortsLimitObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:@"DNYTPlaybackTimeDidChange"
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(__unused NSNotification *notification) {
                    DNYTShortsLimitTick();
                }];
}
