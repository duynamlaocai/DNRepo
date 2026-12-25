#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Shows the time the video will end after the duration in the player's time
// pill, like "1:53 / 16:44 • 7:42 PM". Speed changes are taken into account.

static NSString *const DNYTEndTimeKey = @"DNYT.Preference.Overlay.EndTimeShown";
static const void *DNYTEndDurationAssociation = &DNYTEndDurationAssociation;
static const void *DNYTEndBaseTextAssociation = &DNYTEndBaseTextAssociation;
static const void *DNYTEndCurrentAssociation = &DNYTEndCurrentAssociation;
static IMP OriginalSetCurrentTime;
static IMP OriginalSetDuration;

double DNYTCurrentPlaybackRate(void);

static UILabel *DNYTEndDurationLabel(UIView *view) {
    SEL selector = NSSelectorFromString(@"durationLabel");
    if (![view respondsToSelector:selector]) return nil;
    id label = ((id (*)(id, SEL))objc_msgSend)(view, selector);
    return [label isKindOfClass:UILabel.class] ? label : nil;
}

static NSString *DNYTEndClock(NSDate *date) {
    static NSDateFormatter *formatter;
    static NSDateFormatter *formatter24;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [NSDateFormatter new];
        formatter.dateStyle = NSDateFormatterNoStyle;
        formatter.timeStyle = NSDateFormatterShortStyle;
        formatter24 = [NSDateFormatter new];
        formatter24.dateFormat = @"HH:mm";
    });
    BOOL clock24 = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.EndTime24Hour");
    return [(clock24 ? formatter24 : formatter) stringFromDate:date];
}

static void DNYTEndSetText(UIView *view, UILabel *label, NSString *text) {
    if ([label.text isEqualToString:text]) return;
    label.text = text;
    [label sizeToFit];
    [view invalidateIntrinsicContentSize];
    [view setNeedsLayout];
    [view.superview setNeedsLayout];
}

double DNYTSponsorSkippedSeconds(void);

static NSString *DNYTEndShortTime(double seconds) {
    long total = lround(MAX(0.0, seconds));
    return total >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", total / 3600, (total / 60) % 60, total % 60]
                         : [NSString stringWithFormat:@"%ld:%02ld", total / 60, total % 60];
}

static void DNYTEndUpdate(UIView *view, double current) {
    UILabel *label = DNYTEndDurationLabel(view);
    NSString *base = objc_getAssociatedObject(view, DNYTEndBaseTextAssociation);
    if (label == nil || base == nil) return;
    double duration = [objc_getAssociatedObject(view, DNYTEndDurationAssociation) doubleValue];
    // Duration Without Segments: the length once SponsorBlock skips, after it.
    if (duration > 0.0 && DNYTFeatureEnabled(@"DNYT.Preference.SponsorBlock.ShowDuration")) {
        double skipped = DNYTSponsorSkippedSeconds();
        if (skipped >= 1.0 && skipped < duration) {
            base = [NSString stringWithFormat:@"%@ (%@)", base, DNYTEndShortTime(duration - skipped)];
        }
    }
    if (!DNYTFeatureEnabled(DNYTEndTimeKey) || duration <= 0.0 || current > duration) {
        DNYTEndSetText(view, label, base);
        return;
    }
    double rate = DNYTCurrentPlaybackRate();
    if (!(rate > 0.0)) rate = 1.0;
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:(duration - MAX(current, 0.0)) / rate];
    DNYTEndSetText(view, label, [NSString stringWithFormat:@"%@ • %@", base, DNYTEndClock(end)]);
}

static void DNYTEndSetDuration(UIView *receiver, SEL selector, double duration, BOOL offsetFromLive) {
    if (OriginalSetDuration != NULL) {
        ((void (*)(id, SEL, double, BOOL))OriginalSetDuration)(receiver, selector, duration, offsetFromLive);
    }
    UILabel *label = DNYTEndDurationLabel(receiver);
    // Live streams have no end.
    objc_setAssociatedObject(receiver, DNYTEndDurationAssociation,
                             offsetFromLive ? nil : @(duration), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(receiver, DNYTEndBaseTextAssociation,
                             label.text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // YouTube sets the duration again on every tick, right after the time.
    NSNumber *current = objc_getAssociatedObject(receiver, DNYTEndCurrentAssociation);
    if (current != nil) DNYTEndUpdate(receiver, current.doubleValue);
}

static void DNYTEndSetCurrentTime(UIView *receiver, SEL selector, double current, BOOL remaining) {
    if (OriginalSetCurrentTime != NULL) {
        ((void (*)(id, SEL, double, BOOL))OriginalSetCurrentTime)(receiver, selector, current, remaining);
    }
    objc_setAssociatedObject(receiver, DNYTEndCurrentAssociation, @(current),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTEndUpdate(receiver, current);
}

__attribute__((constructor)) static void DNYTInstallEndTime(void) {
    DNYTInstallInstanceHook(@"WatchTimestampView", @"setDuration:isOffsetFromLive:",
                              (IMP)DNYTEndSetDuration, &OriginalSetDuration);
    DNYTInstallInstanceHook(@"WatchTimestampView", @"setCurrentTime:displaysRemaining:",
                              (IMP)DNYTEndSetCurrentTime, &OriginalSetCurrentTime);
}
