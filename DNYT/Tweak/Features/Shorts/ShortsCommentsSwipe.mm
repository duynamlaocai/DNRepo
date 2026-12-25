#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Swipe to the next Short while comments are open. YouTube turns the Shorts pager's
// scrolling off while the comments panel shows; this keeps it on. YouTube closes the
// panel itself when the Short changes; "Keep Comments" opens the new Short's comments.

static NSString *const DNYTSwipeWithCommentsKey = @"DNYT.Preference.Shorts.SwipeWithComments";
static const void *DNYTCommentsOpenOffsetKey = &DNYTCommentsOpenOffsetKey;
static IMP OriginalPagerSetScrollEnabled;

// 0 off, 1 close comments, 2 keep comments.
static NSInteger DNYTSwipeWithCommentsMode(void) {
    return [DNYTPreferenceObject(DNYTSwipeWithCommentsKey) integerValue];
}

static BOOL DNYTIsShortsPager(UIScrollView *view) {
    if (!view.pagingEnabled || CGRectGetHeight(view.bounds) < 300.0) return NO;
    for (UIResponder *responder = view.nextResponder; responder != nil; responder = responder.nextResponder) {
        if ([NSStringFromClass(responder.class) containsString:@"Reel"]) return YES;
    }
    return NO;
}

static UIView *DNYTVisibleCommentButton(UIView *root) {
    CGRect screen = root.window.bounds;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 4000) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([view.accessibilityIdentifier isEqualToString:@"id.reel_comment_button"] && !view.hidden) {
            CGRect frame = [view convertRect:view.bounds toView:nil];
            if (CGRectContainsPoint(screen, CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame)))) return view;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

// Runs the button's own tap handler (its Elements tap recognizer).
static BOOL DNYTPressElementsButton(UIView *view) {
    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:UITapGestureRecognizer.class] || !recognizer.enabled) continue;
        NSArray *targets = nil;
        @try { targets = [recognizer valueForKey:@"_targets"]; } @catch (__unused NSException *exception) {}
        for (id entry in targets) {
            id target = nil;
            @try { target = [entry valueForKey:@"_target"]; } @catch (__unused NSException *exception) {}
            Ivar ivar = class_getInstanceVariable([entry class], "_action");
            SEL action = ivar != NULL ? *(SEL *)((uint8_t *)(__bridge void *)entry + ivar_getOffset(ivar)) : NULL;
            if (target == nil || action == NULL || ![target respondsToSelector:action] ||
                [NSStringFromClass([target class]) hasPrefix:@"_UI"]) continue;
            ((void (*)(id, SEL, id))objc_msgSend)(target, action, recognizer);
            return YES;
        }
    }
    return NO;
}

static void DNYTReopenCommentsIfMoved(UIScrollView *pager, CGFloat openedAt) {
    __weak UIScrollView *weakPager = pager;
    // After the page settles and the new Short's overlay is there.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *strongPager = weakPager;
        if (strongPager == nil || strongPager.window == nil || DNYTSwipeWithCommentsMode() != 2) return;
        if (fabs(strongPager.contentOffset.y - openedAt) < 10.0) return;
        UIView *button = DNYTVisibleCommentButton(strongPager);
        BOOL pressed = button != nil && DNYTPressElementsButton(button);
        DNYTDebugLog(@"shortscomments", @"reopen comments on new Short: button=%d pressed=%d", button != nil, pressed);
    });
}

static void DNYTPagerSetScrollEnabled(UIScrollView *receiver, SEL selector, BOOL enabled) {
    if (DNYTSwipeWithCommentsMode() != 0 && DNYTIsShortsPager(receiver)) {
        NSNumber *openedAt = objc_getAssociatedObject(receiver, DNYTCommentsOpenOffsetKey);
        if (!enabled && !DNYTShortsLimitReached()) {
            // YouTube is opening the comments panel: keep swiping on.
            if (openedAt == nil) {
                DNYTDebugLog(@"shortscomments", @"comments opened at %.0f, swiping kept on", receiver.contentOffset.y);
                objc_setAssociatedObject(receiver, DNYTCommentsOpenOffsetKey, @(receiver.contentOffset.y),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            enabled = YES;
        } else if (enabled && openedAt != nil) {
            // The panel closed: if the Short changed meanwhile, open the new one's comments.
            objc_setAssociatedObject(receiver, DNYTCommentsOpenOffsetKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            DNYTDebugLog(@"shortscomments", @"comments closed at %.0f (opened at %.0f)", receiver.contentOffset.y,
                           openedAt.doubleValue);
            DNYTReopenCommentsIfMoved(receiver, openedAt.doubleValue);
        }
    }
    ((void (*)(id, SEL, BOOL))OriginalPagerSetScrollEnabled)(receiver, selector, enabled);
}

void DNYTInstallShortsCommentsSwipeHooks(void) {
    DNYTInstallInstanceHook(@"YTAsyncCollectionView", @"setScrollEnabled:",
                              (IMP)DNYTPagerSetScrollEnabled, &OriginalPagerSetScrollEnabled);
}
