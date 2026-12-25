/*
 * Playback error recovery adapted from YTPlaybackFix by Mark02.
 * https://github.com/Mark02-2012/YTPlaybackFix
 *
 * Copyright (c) 2026 Mark02
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
 * SOFTWARE.
 */

#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Localization.h"
#import <UIKit/UIKit.h>

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTPlaybackFixKey = @"DNYT.Preference.Playback.Fix";
static const NSTimeInterval DNYTStallGrace = 0.8;
static const double DNYTProgressEpsilon = 0.15;

static NSString *const DNYTPlaybackErrorDomain =
    @"com.google.ios.youtube.ErrorDomain.playback";

static double gLatestTime = 0.0;
static BOOL gIsTimeToRetry = NO;
static bool gEmergencyCheckRunning = false;

static IMP OriginalCurrentVideoMediaTime;
static IMP OriginalSeekToTime;
static IMP OriginalHandleError;

NSInteger DNYTPlaybackFixMode(void) {
    if (!DNYTMasterEnabled()) return 0;
    id stored = DNYTPreferenceObject(@"DNYT.Preference.Playback.FixMode");
    if ([stored respondsToSelector:@selector(integerValue)]) {
        const NSInteger mode = [stored integerValue];
        return mode >= 0 && mode <= 3 ? mode : 0;
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.HLSMode")) return 2;
    return DNYTFeatureEnabled(DNYTPlaybackFixKey) ? 1 : 0;
}

static BOOL DNYTPlaybackFixEnabled(void) {
    return DNYTPlaybackFixMode() == 1;
}

static id DNYTParentResponder(id overlay) {
    SEL responderGetter = NSSelectorFromString(@"parentResponder");
    if (![overlay respondsToSelector:responderGetter]) {
        DNYTDownloadLog(@"fix", @"parentResponder unavailable");
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(overlay, responderGetter);
}

static void DNYTSendRetryEvent(id overlay, NSString *stage) {
    id responder = DNYTParentResponder(overlay);
    if (responder == nil) {
        DNYTDownloadLog(@"fix", @"%@ no responder", stage);
        return;
    }
    Class eventClass = NSClassFromString(@"YTPlayerTapToRetryResponderEvent");
    SEL factory = NSSelectorFromString(@"eventWithFirstResponder:");
    if (eventClass == Nil || ![eventClass respondsToSelector:factory]) {
        DNYTDownloadLog(@"fix", @"%@ event class missing", stage);
        return;
    }
    id event = ((id (*)(Class, SEL, id))objc_msgSend)(eventClass, factory,
                                                      responder);
    SEL send = NSSelectorFromString(@"send");
    if (event == nil || ![event respondsToSelector:send]) {
        DNYTDownloadLog(@"fix", @"%@ event not created", stage);
        return;
    }
    ((void (*)(id, SEL))objc_msgSend)(event, send);
    DNYTDownloadLog(@"fix", @"%@ retry event sent to %@", stage,
                      NSStringFromClass([responder class]));
}

static BOOL DNYTReloadPlayer(id pvc, NSString *stage) {
    SEL activeGetter = NSSelectorFromString(@"activeVideo");
    if (pvc == nil || ![pvc respondsToSelector:activeGetter]) return NO;
    id video = ((id (*)(id, SEL))objc_msgSend)(pvc, activeGetter);
    SEL reloadSel = NSSelectorFromString(@"player:reloadWithContext:");
    SEL mediaGetter = NSSelectorFromString(@"mediaPlayer");
    Class contextClass = NSClassFromString(@"MLPlayerReloadContext");
    SEL contextInit = NSSelectorFromString(
        @"initWithStartPlayback:refreshStreamingData:");
    if (video == nil || contextClass == Nil ||
        ![video respondsToSelector:reloadSel] ||
        ![video respondsToSelector:mediaGetter]) {
        DNYTDownloadLog(@"fix", @"%@ player reload unavailable on %@", stage,
                          video == nil ? @"nil" : NSStringFromClass([video class]));
        DNYTDebugLog(@"fix", @"%@ reload pvc=%@ video=%@ reload=%d media=%d context=%d", stage,
                       NSStringFromClass([pvc class]), video ? NSStringFromClass([video class]) : @"nil",
                       [video respondsToSelector:reloadSel], [video respondsToSelector:mediaGetter],
                       contextClass != Nil);
        return NO;
    }
    id allocated = [contextClass alloc];
    if (![allocated respondsToSelector:contextInit]) return NO;
    id context = ((id (*)(id, SEL, BOOL, BOOL))objc_msgSend)(
        allocated, contextInit, YES, YES);
    if (context == nil) return NO;
    id media = ((id (*)(id, SEL))objc_msgSend)(video, mediaGetter);
    ((void (*)(id, SEL, id, id))objc_msgSend)(video, reloadSel, media, context);
    DNYTDownloadLog(@"fix", @"%@ player reload on %@", stage,
                      NSStringFromClass([video class]));
    return YES;
}

static void DNYTSeek(id player, double position, NSString *stage) {
    SEL seek = NSSelectorFromString(@"seekToTime:");
    if (![player respondsToSelector:seek]) {
        DNYTDownloadLog(@"fix", @"%@ seek unavailable", stage);
        return;
    }
    ((void (*)(id, SEL, double))objc_msgSend)(player, seek, position);
    DNYTDownloadLog(@"fix", @"%@ seek %.2f", stage, position);
}


static void DNYTScheduleCaptionRestore(id player) {
    __weak id weakPlayer = player;
    const double delays[] = { 0.6, 1.5, 3.0 };
    for (size_t index = 0; index < sizeof(delays) / sizeof(delays[0]); index++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(delays[index] * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DNYTCaptionsRestore(weakPlayer);
        });
    }
}

static double DNYTPosition(id player) {
    SEL time = NSSelectorFromString(@"currentVideoMediaTime");
    if (![player respondsToSelector:time]) return -1.0;
    return ((double (*)(id, SEL))objc_msgSend)(player, time);
}

static double DNYTCurrentVideoMediaTime(id receiver, SEL selector) {
    const double value = OriginalCurrentVideoMediaTime == NULL
        ? 0.0
        : ((double (*)(id, SEL))OriginalCurrentVideoMediaTime)(receiver, selector);
    gLatestTime = value;
    return value;
}

static void DNYTSeekToTime(id receiver, SEL selector, double time) {
    gLatestTime = time;
    if (OriginalSeekToTime != NULL) {
        ((void (*)(id, SEL, double))OriginalSeekToTime)(receiver, selector, time);
    }
}


// The player's "Something went wrong" screen: add the real reason, a hint for
// what to try in DNYT, and a button that copies the log for an issue.
static NSString *DNYTErrorReason;
static NSString *DNYTErrorChain;
static BOOL DNYTErrorNetwork;
static CFAbsoluteTime DNYTErrorTime;
static IMP OriginalErrorShowMessage;
static IMP OriginalErrorLayout;
static IMP OriginalErrorShowReason;
static IMP OriginalErrorUpdateState;
static const void *DNYTErrorInfoKey = &DNYTErrorInfoKey;

static void DNYTRememberPlaybackError(id error, NSString *videoID) {
    if (![error isKindOfClass:NSError.class]) return;
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    NSString *reason = nil;
    BOOL network = NO;
    NSError *current = error;
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    for (int depth = 0; current != nil && depth < 6; depth++) {
        [chain addObject:[NSString stringWithFormat:@"%@ %ld", current.domain, (long)current.code]];
        // Everything else the error carries (HTTP status, URL, server message), short.
        for (NSString *key in current.userInfo) {
            if ([key isEqualToString:NSUnderlyingErrorKey] || [key isEqualToString:NSLocalizedDescriptionKey]) continue;
            NSString *value = [[current.userInfo[key] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
            if (value.length > 160) value = [[value substringToIndex:160] stringByAppendingString:@"…"];
            [details addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
        }
        if ([current.domain isEqualToString:NSURLErrorDomain]) network = YES;
        NSString *text = current.userInfo[NSLocalizedDescriptionKey];
        if ([text isKindOfClass:NSString.class] && text.length != 0) reason = text;
        current = current.userInfo[NSUnderlyingErrorKey];
    }
    DNYTErrorReason = reason;
    DNYTErrorChain = [chain componentsJoinedByString:@" > "];
    DNYTErrorNetwork = network;
    DNYTErrorTime = CFAbsoluteTimeGetCurrent();
    // The player can't always say which video failed: the last one switched to TV Streams.
    double tvAgo = 0.0;
    NSString *tvVideo = DNYTTVLastSwappedVideo(&tvAgo);
    NSString *tvNote = tvVideo != nil ? [NSString stringWithFormat:@" tv=%@ %.0fs ago", tvVideo, tvAgo] : @"";
    if (videoID == nil && tvVideo != nil) videoID = [tvVideo stringByAppendingString:@" (last tv)"];
    DNYTDownloadLog(@"fix", @"player error video=%@ mode=%ld%@ %@ reason=%@", videoID ?: @"?", (long)DNYTPlaybackFixMode(),
                      tvNote, DNYTErrorChain, reason ?: @"-");
    if (details.count != 0) DNYTDownloadLog(@"fix", @"error details %@", [details componentsJoinedByString:@" | "]);
}

static NSString *DNYTErrorHint(void) {
    if (DNYTErrorNetwork) return DNYTLocalized(@"Check your connection and try again.");
    NSString *fix = DNYTLocalized(@"Playback Fix");
    // TV Streams fixes most refusals; if that's already on, HLS is the next thing to try.
    NSString *option = DNYTPlaybackFixMode() == 3 ? DNYTLocalized(@"HLS Streams") : DNYTLocalized(@"TV Streams");
    return [NSString stringWithFormat:DNYTLocalized(@"Try %@ > %@ in DNYT settings."), fix, option];
}

@interface DNYTErrorInfo : NSObject
@property(nonatomic, strong) UILabel *detail;
@end

@implementation DNYTErrorInfo
@end

static UIView *DNYTErrorSubview(UIView *view, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![view respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(view, selector);
    return [value isKindOfClass:UIView.class] ? value : nil;
}

static void DNYTErrorAttach(UIView *receiver) {
    DNYTErrorInfo *info = objc_getAssociatedObject(receiver, DNYTErrorInfoKey);
    // The reason is only shown when the player itself just failed; the hint
    // shows on every error screen, since errors YouTube offers no retry for
    // (and ones from the server response, with no player error) are often
    // fixed by HLS too.
    const BOOL fresh = DNYTErrorTime != 0 && CFAbsoluteTimeGetCurrent() - DNYTErrorTime < 10.0;
    if (info == nil) {
        info = [DNYTErrorInfo new];
        UILabel *detail = [UILabel new];
        detail.numberOfLines = 2;
        detail.lineBreakMode = NSLineBreakByTruncatingTail;
        detail.textAlignment = NSTextAlignmentCenter;
        detail.font = [UIFont systemFontOfSize:11.0];
        detail.textColor = [UIColor colorWithWhite:1.0 alpha:0.7];
        info.detail = detail;
        [receiver addSubview:detail];
        objc_setAssociatedObject(receiver, DNYTErrorInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Skip the reason when YouTube's own labels already say it.
    BOOL shown = NO;
    if (fresh && DNYTErrorReason.length != 0) {
        NSMutableArray<UIView *> *queue = [receiver.subviews mutableCopy];
        while (queue.count != 0 && !shown) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if (view == info.detail) continue;
            [queue addObjectsFromArray:view.subviews];
            NSString *text = [view isKindOfClass:UILabel.class] ? [(UILabel *)view text]
                : [view isKindOfClass:UITextView.class] ? [(UITextView *)view text] : nil;
            if ([text containsString:DNYTErrorReason]) shown = YES;
        }
    }
    info.detail.text = fresh && DNYTErrorReason.length != 0 && !shown
        ? [NSString stringWithFormat:@"%@\n%@", DNYTErrorReason, DNYTErrorHint()] : DNYTErrorHint();
    info.detail.hidden = NO;
    [receiver setNeedsLayout];
}

static void DNYTErrorShowMessage(UIView *receiver, SEL selector, id message,
                                   BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL))OriginalErrorShowMessage)(
        receiver, selector, message, allowRetry, showRetry, background);
    DNYTErrorAttach(receiver);
}

// Errors from the server's response ("Sign in to confirm you're not a bot"...) come through here.
static void DNYTErrorShowReason(UIView *receiver, SEL selector, id reason, id subreason, id learnMore,
                                  id proceed, id dismiss, BOOL disableOnClick,
                                  BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, id, id, id, id, id, BOOL, BOOL, BOOL, BOOL))OriginalErrorShowReason)(
        receiver, selector, reason, subreason, learnMore, proceed, dismiss, disableOnClick,
        allowRetry, showRetry, background);
    DNYTErrorAttach(receiver);
}

// Both error screens update through here too; catches any other way in.
static void DNYTErrorUpdateState(UIView *receiver, SEL selector, BOOL allowRetry, BOOL showRetry, BOOL background) {
    ((void (*)(id, SEL, BOOL, BOOL, BOOL))OriginalErrorUpdateState)(receiver, selector, allowRetry, showRetry, background);
    DNYTErrorAttach(receiver);
}

// The lowest visible text on the error screen, for screens without YouTube's usual labels.
static UIView *DNYTErrorLowestText(UIView *receiver, UIView *skip) {
    UIView *lowest = nil;
    NSMutableArray<UIView *> *queue = [receiver.subviews mutableCopy];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if (view == skip || view.hidden || view.alpha < 0.01) continue;
        [queue addObjectsFromArray:view.subviews];
        BOOL text = [view isKindOfClass:UILabel.class] ? [(UILabel *)view text].length != 0
            : [view isKindOfClass:UITextView.class];
        if (!text) continue;
        CGRect frame = [view convertRect:view.bounds toView:receiver];
        if (lowest == nil || CGRectGetMaxY(frame) > CGRectGetMaxY([lowest convertRect:lowest.bounds toView:receiver])) lowest = view;
    }
    return lowest;
}

static void DNYTErrorLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalErrorLayout)(receiver, selector);
    DNYTErrorInfo *info = objc_getAssociatedObject(receiver, DNYTErrorInfoKey);
    if (info == nil || info.detail.hidden) return;
    UIView *retry = DNYTErrorSubview(receiver, @"errorTapToRetryLabel");
    UIView *message = DNYTErrorSubview(receiver, @"errorPlainTextLabel");
    // Under the lowest text on the screen: retry, the message, or the reason's "Learn more" link.
    UIView *anchor = DNYTErrorLowestText(receiver, info.detail);
    if (anchor == nil) anchor = retry != nil && !retry.hidden ? retry : message;
    if (anchor == nil) return;
    const CGFloat width = MIN(CGRectGetWidth(receiver.bounds) - 40.0, 480.0);
    const CGFloat y = CGRectGetMaxY([anchor convertRect:anchor.bounds toView:receiver]) + 4.0;
    const CGFloat room = CGRectGetHeight(receiver.bounds) - 6.0 - y;
    // When there isn't room under YouTube's text, nudge everything up.
    CGSize size = [info.detail sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    const CGFloat shift = MAX(0.0, size.height - room);
    for (UIView *view in receiver.subviews) {
        if (view == info.detail || CGRectGetHeight(view.frame) >= CGRectGetHeight(receiver.bounds) - 1.0) continue;
        view.frame = CGRectOffset(view.frame, 0.0, -shift);
    }
    info.detail.frame = CGRectMake((CGRectGetWidth(receiver.bounds) - width) / 2.0, y - shift, width, size.height);
    [receiver bringSubviewToFront:info.detail];
}

static void DNYTCallOriginalHandleError(id receiver, SEL selector, id error) {
    if (OriginalHandleError != NULL) {
        ((void (*)(id, SEL, id))OriginalHandleError)(receiver, selector, error);
    }
}

static id DNYTFixValue(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

// currentVideoID can be nil while the player is in an error state
static NSString *DNYTPlayerVideoID(id pvc) {
    NSArray<NSArray<NSString *> *> *paths = @[
        @[@"currentVideoID"], @[@"contentVideoID"], @[@"activeVideo", @"videoID"],
        @[@"contentPlayerResponse", @"playerData", @"videoDetails", @"videoId"],
        @[@"playerResponse", @"playerData", @"videoDetails", @"videoId"]
    ];
    for (NSArray<NSString *> *path in paths) {
        id value = pvc;
        for (NSString *name in path) value = DNYTFixValue(value, name);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) {
            DNYTDebugLog(@"hls", @"video id from %@", [path componentsJoinedByString:@"."]);
            return value;
        }
    }
    return nil;
}

static NSString *DNYTPlayerVideoID(id pvc);

static void DNYTHandleError(id receiver, SEL selector, id error) {
    // Which video failed, for the log: the receiver or the player above it.
    NSString *failedVideo = DNYTPlayerVideoID(receiver);
    SEL parentSelector = NSSelectorFromString(@"parentViewController");
    if (failedVideo == nil && [receiver respondsToSelector:parentSelector]) {
        failedVideo = DNYTPlayerVideoID(((id (*)(id, SEL))objc_msgSend)(receiver, parentSelector));
    }
    DNYTRememberPlaybackError(error, failedVideo);
    if (DNYTPlaybackFixMode() == 2) {
        NSError *hlsError = [error isKindOfClass:NSError.class] ? error : nil;
        DNYTDownloadLog(@"hls", @"player error domain=%@ code=%ld", hlsError.domain ?: @"-",
                          (long)hlsError.code);
        SEL parentGetter = NSSelectorFromString(@"parentViewController");
        id pvc = [receiver respondsToSelector:parentGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(receiver, parentGetter) : nil;
        NSString *videoID = DNYTPlayerVideoID(pvc);
        const double savedTime = DNYTPosition(pvc);
        __weak id weakReceiver = receiver;
        __weak id weakPlayer = pvc;
        const BOOL started = DNYTHLSBeginFallback(videoID, ^(BOOL available) {
                id strongReceiver = weakReceiver;
                id strongPlayer = weakPlayer;
                BOOL switched = NO;
                if (available && strongPlayer != nil) DNYTCaptionsSnapshot(strongPlayer);
                if (available && strongPlayer != nil && DNYTReloadPlayer(strongPlayer, @"hls fallback")) {
                    DNYTDownloadLog(@"hls", @"fallback to vision at %.2f", savedTime);
                    switched = YES;
                } else if (available && strongReceiver != nil) {
                    DNYTSendRetryEvent(strongReceiver, @"hls fallback");
                    DNYTDownloadLog(@"hls", @"fallback to vision at %.2f retry", savedTime);
                    switched = YES;
                }
                if (switched) {
                    // pick up where the failed stream stopped
                    if (strongPlayer != nil && savedTime > 1.0) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            DNYTSeek(weakPlayer, savedTime, @"hls fallback");
                            DNYTScheduleCaptionRestore(weakPlayer);
                        });
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                                       dispatch_get_main_queue(), ^{
                            const double now = DNYTPosition(weakPlayer);
                            DNYTDownloadLog(@"hls", @"fallback verify saved=%.2f now=%.2f", savedTime, now);
                            if (now >= 0 && now < savedTime - 2.0) DNYTSeek(weakPlayer, savedTime, @"hls verify");
                        });
                    }
                    return;
                }
                DNYTDownloadLog(@"hls", @"fallback unavailable video=%@", videoID);
                if (strongReceiver != nil) DNYTCallOriginalHandleError(strongReceiver, selector, error);
            });
        if (started) return;
        DNYTCallOriginalHandleError(receiver, selector, error);
        return;
    }
    if (!DNYTPlaybackFixEnabled()) {
        DNYTCallOriginalHandleError(receiver, selector, error);
        return;
    }

    if (gIsTimeToRetry) {
        DNYTDownloadLog(@"fix", @"retry already in flight, passing through");
        DNYTCallOriginalHandleError(receiver, selector, error);
        return;
    }

    NSError *failure = [error isKindOfClass:NSError.class] ? (NSError *)error : nil;
    if (failure != nil) {
        DNYTDownloadLog(@"fix", @"handleError domain=%@ code=%ld",
                          failure.domain, (long)failure.code);
    } else {
        DNYTDownloadLog(@"fix", @"handleError non-NSError %@",
                          NSStringFromClass([error class]));
    }

    if (failure != nil &&
        [failure.domain isEqualToString:DNYTPlaybackErrorDomain] &&
        (failure.code == 14 || failure.code == 0)) {
        gIsTimeToRetry = YES;

        SEL parentGetter = NSSelectorFromString(@"parentViewController");
        id pvc = [receiver respondsToSelector:parentGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(receiver, parentGetter)
            : nil;
        const double savedTime = gLatestTime;
        DNYTDownloadLog(@"fix", @"intercepted code=%ld at %.2f parent=%@",
                          (long)failure.code, savedTime,
                          pvc == nil ? @"nil" : NSStringFromClass([pvc class]));

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(DNYTStallGrace * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            const double moved = DNYTPosition(pvc);
            if (moved > savedTime + DNYTProgressEpsilon) {
                gIsTimeToRetry = NO;
                DNYTDownloadLog(@"fix", @"still playing %.2f -> %.2f, no retry",
                                  savedTime, moved);
                return;
            }
            DNYTDownloadLog(@"fix", @"stalled at %.2f, retrying", savedTime);
            DNYTCaptionsSnapshot(pvc);
            if (!DNYTReloadPlayer(pvc, @"primary")) {
                DNYTSendRetryEvent(receiver, @"primary");
            }

            if (pvc) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             (int64_t)(0.20 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    DNYTSeek(pvc, savedTime, @"primary");

                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                 (int64_t)(0.10 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        DNYTScheduleCaptionRestore(pvc);

                        if (!gEmergencyCheckRunning) {
                            gEmergencyCheckRunning = true;

                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                         (int64_t)(3.00 * NSEC_PER_SEC)),
                                           dispatch_get_main_queue(), ^{
                                const double currentTime = DNYTPosition(pvc);
                                DNYTDownloadLog(@"fix",
                                    @"verify saved=%.2f now=%.2f", savedTime,
                                    currentTime);

                                if (currentTime <= savedTime + 0.05) {
                                    DNYTDownloadLog(@"fix", @"still stalled");
                                    if (!DNYTReloadPlayer(pvc, @"emergency")) {
                                        DNYTSendRetryEvent(receiver, @"emergency");
                                    }
                                    DNYTSeek(pvc, savedTime, @"emergency");

                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                                 (int64_t)(0.20 * NSEC_PER_SEC)),
                                                   dispatch_get_main_queue(), ^{
                                        DNYTScheduleCaptionRestore(pvc);
                                        gIsTimeToRetry = NO;
                                        DNYTDownloadLog(@"fix", @"emergency done");
                                    });
                                } else {
                                    gIsTimeToRetry = NO;
                                    DNYTDownloadLog(@"fix", @"recovered");
                                }

                                gEmergencyCheckRunning = false;
                            });
                        } else {
                            DNYTDownloadLog(@"fix", @"emergency check busy");
                        }
                    });
                });
            } else {
                gIsTimeToRetry = NO;
                DNYTDownloadLog(@"fix", @"no parent view controller");
            }
        });

        return;
    }

    DNYTCallOriginalHandleError(receiver, selector, error);
}

void DNYTInstallPlaybackFixHooks(void) {
    const BOOL time = DNYTInstallInstanceHook(
        @"YTPlayerViewController", @"currentVideoMediaTime",
        (IMP)DNYTCurrentVideoMediaTime, &OriginalCurrentVideoMediaTime);
    const BOOL seek = DNYTInstallInstanceHook(
        @"YTPlayerViewController", @"seekToTime:",
        (IMP)DNYTSeekToTime, &OriginalSeekToTime);
    const BOOL handle = DNYTInstallInstanceHook(
        @"YTMainAppVideoPlayerOverlayViewController", @"handleError:",
        (IMP)DNYTHandleError, &OriginalHandleError);
    DNYTInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"showErrorWithMessage:allowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)DNYTErrorShowMessage, &OriginalErrorShowMessage);
    DNYTInstallInstanceHook(@"YTErrorPlayerOverlayView", @"layoutSubviews",
        (IMP)DNYTErrorLayout, &OriginalErrorLayout);
    const BOOL reason = DNYTInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"showErrorWithReason:subreason:learnMore:proceedButton:dismissButton:disableOnClick:"
         "allowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)DNYTErrorShowReason, &OriginalErrorShowReason);
    const BOOL update = DNYTInstallInstanceHook(@"YTErrorPlayerOverlayView",
        @"updateStateForNewErrorWithAllowTapToRetry:showTapToRetryMessage:showErrorBackground:",
        (IMP)DNYTErrorUpdateState, &OriginalErrorUpdateState);
    if (!reason || !update) {
        DNYTDownloadLog(@"fix", @"error screen hooks missing reason=%d update=%d", reason, update);
    }
    DNYTDownloadLog(@"fix", @"hooks time=%d seek=%d handle=%d enabled=%d",
                      time, seek, handle, DNYTPlaybackFixEnabled());
}
