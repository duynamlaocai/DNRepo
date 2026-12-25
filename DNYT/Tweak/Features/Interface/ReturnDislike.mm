#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>

// Shows the dislike count from the Return YouTube Dislike API next to the
// watch page dislike button.

static NSString *const DNYTReturnDislikeKey = @"DNYT.Preference.ActionBar.ReturnDislike";
static const void *DNYTDislikeNumberAssociation = &DNYTDislikeNumberAssociation;
static const void *DNYTDislikeVideoAssociation = &DNYTDislikeVideoAssociation;
static const void *DNYTDislikeCountAssociation = &DNYTDislikeCountAssociation;
static const void *DNYTDislikeStyleAssociation = &DNYTDislikeStyleAssociation;
static IMP OriginalRollingUpdate;
static IMP OriginalRollingPrepare;
static IMP OriginalRollingSize;
static IMP OriginalRollingLayout;
static const CGFloat DNYTDislikeGap = 4.0;
static NSCache<NSString *, NSNumber *> *DNYTDislikeCounts;
static NSMutableDictionary<NSString *, NSHashTable<UIView *> *> *DNYTDislikeWaiting;

static id DNYTDislikeGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static id DNYTDislikeIvar(id object, const char *name) {
    for (Class cls = [object class]; cls != Nil; cls = class_getSuperclass(cls)) {
        Ivar ivar = class_getInstanceVariable(cls, name);
        if (ivar != NULL) return object_getIvar(object, ivar);
    }
    return nil;
}

// ICU's short compact format ("1.5K", "1,5 mil", "1.5万"), so the count matches
// the language of YouTube's own like count next to it.
extern "C" {
void *unum_open(int style, const uint16_t *pattern, int32_t patternLength,
                const char *locale, void *parseError, int *status);
int32_t unum_formatDouble(const void *format, double number, uint16_t *result,
                          int32_t resultLength, void *position, int *status);
}

static NSString *DNYTCompactNumber(double value) {
    static void *format;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *language = NSBundle.mainBundle.preferredLocalizations.firstObject ?: @"en";
        NSString *locale = [NSLocale canonicalLocaleIdentifierFromString:language];
        int status = 0;
        void *opened = unum_open(14 /* UNUM_DECIMAL_COMPACT_SHORT */, NULL, 0,
                                 locale.UTF8String, NULL, &status);
        if (status <= 0) format = opened;
    });
    if (format == NULL) return nil;
    uint16_t buffer[64];
    int status = 0;
    int32_t length = unum_formatDouble(format, value, buffer, 64, NULL, &status);
    if (status > 0 || length <= 0 || length > 64) return nil;
    return [NSString stringWithCharacters:buffer length:(NSUInteger)length];
}

static NSString *DNYTDislikeText(long long count) {
    if (count < 1000) return [NSString stringWithFormat:@"%lld", count];
    // Round down like YouTube (1,565 shows as 1.5K), then let ICU write it.
    double scale = 1000.0;
    while ((double)count / scale >= 1000.0 && scale < 1e9) scale *= 1000.0;
    const double amount = (double)count / scale;
    const double rounded = amount < 10.0 ? floor(amount * 10.0) / 10.0 : floor(amount);
    NSString *compact = DNYTCompactNumber(rounded * scale);
    if (compact.length != 0) return compact;
    NSArray<NSString *> *units = @[@"K", @"M", @"B"];
    double value = (double)count;
    NSUInteger unit = 0;
    value /= 1000.0;
    while (value >= 1000.0 && unit + 1 < units.count) {
        value /= 1000.0;
        unit++;
    }
    NSString *number = value < 10.0
        ? [NSString stringWithFormat:@"%.1f", floor(value * 10.0) / 10.0]
        : [NSString stringWithFormat:@"%.0f", floor(value)];
    if ([number hasSuffix:@".0"]) number = [number substringToIndex:number.length - 2];
    return [number stringByAppendingString:units[unit]];
}

static NSString *DNYTDislikeVideoID(UIView *view) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        id player = [NSStringFromClass(responder.class) isEqualToString:@"YTPlayerViewController"]
            ? responder : DNYTDislikeGet(responder, @"playerViewController");
        id video = DNYTDislikeGet(player, @"currentVideoID");
        if ([video isKindOfClass:NSString.class] && [video length] != 0) return video;
        if ([NSStringFromClass(responder.class) isEqualToString:@"YTReelContainerViewController"]) {
            id model = DNYTDislikeGet(responder, @"model");
            for (NSString *name in @[@"videoId", @"videoID", @"onesieVideoID", @"contentVideoID"]) {
                id value = DNYTDislikeGet(model, name);
                if ([value isKindOfClass:NSString.class] && [value length] == 11) return value;
            }
        }
    }
    return nil;
}

static id DNYTDislikeLikeNumber(UIView *dislikeView) {
    for (UIView *sibling in dislikeView.superview.subviews) {
        if (![sibling.accessibilityIdentifier isEqualToString:@"id.video.like.button"]) continue;
        id likeNode = DNYTDislikeGet(sibling, @"keepalive_node");
        for (id child in DNYTDislikeGet(likeNode, @"yogaChildren")) {
            if ([NSStringFromClass([child class]) isEqualToString:@"YTRollingNumberNode"]) return child;
        }
    }
    return nil;
}

static void DNYTDislikeRelayout(id node) {
    for (id current = node; current != nil; current = DNYTDislikeGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}


// Puts our count on one of our number nodes; YouTube's own nodes are untouched.
static BOOL DNYTDislikeApplyCount(id number) {
    NSNumber *count = objc_getAssociatedObject(number, DNYTDislikeCountAssociation);
    if (count == nil) return NO;
    UIView *rolling = DNYTDislikeGet(number, @"rollingNumberView");
    // Match the like count's font and color as they are now; on a video that
    // is already disliked they aren't set yet the first time we get here.
    id likeNumber = [objc_getAssociatedObject(number, DNYTDislikeStyleAssociation) anyObject];
    UIView *likeRolling = DNYTDislikeGet(likeNumber, @"rollingNumberView");
    NSMutableDictionary *style = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"font", @"fontAttributes", @"color"]) {
        id value = DNYTDislikeGet(likeRolling, key);
        if (value != nil) style[key] = value;
    }
    if (style[@"font"] == nil) return YES;
    SEL set = NSSelectorFromString(@"setUpdatedCount:updatedCountNumber:font:fontAttributes:color:skipAnimation:");
    if (rolling == nil || ![rolling respondsToSelector:set]) return YES;
    NSString *text = DNYTDislikeText(count.longLongValue);
    if ([DNYTDislikeGet(rolling, @"updatedCount") isEqual:text]) return YES;
    ((void (*)(id, SEL, id, id, id, id, id, BOOL))objc_msgSend)(
        rolling, set, text, count, style[@"font"], style[@"fontAttributes"], style[@"color"], YES);
    return YES;
}

// The likes counter in the line under the title: our dislikes follow its own
// text ("15K likes  230 dislikes"), set again after each update from YouTube.
static const void *DNYTMetaLikesVideoAssociation = &DNYTMetaLikesVideoAssociation;

static BOOL DNYTMetaLikesApply(id number) {
    NSString *videoID = objc_getAssociatedObject(number, DNYTMetaLikesVideoAssociation);
    if (videoID == nil) return NO;
    NSNumber *count = [DNYTDislikeCounts objectForKey:videoID];
    UIView *rolling = DNYTDislikeGet(number, @"rollingNumberView");
    NSString *current = DNYTDislikeGet(rolling, @"updatedCount");
    SEL set = NSSelectorFromString(@"setUpdatedCount:updatedCountNumber:font:fontAttributes:color:skipAnimation:");
    if (count == nil || !DNYTFeatureEnabled(DNYTReturnDislikeKey) || ![current isKindOfClass:NSString.class] ||
        ![rolling respondsToSelector:set]) {
        return NO;
    }
    NSString *suffix = [NSString stringWithFormat:@"  %@", [NSString stringWithFormat:DNYTLocalized(@"%@ dislikes"),
                                                             DNYTDislikeText(count.longLongValue)]];
    if ([current hasSuffix:suffix]) return YES;
    NSRange old = [current rangeOfString:@"  " options:NSBackwardsSearch];
    if (old.location != NSNotFound && old.location > 0) current = [current substringToIndex:old.location];
    ((void (*)(id, SEL, id, id, id, id, id, BOOL))objc_msgSend)(rolling, set, [current stringByAppendingString:suffix],
        DNYTDislikeGet(rolling, @"updatedCountNumber"), DNYTDislikeGet(rolling, @"font"),
        DNYTDislikeGet(rolling, @"fontAttributes"), DNYTDislikeGet(rolling, @"color"), YES);
    return YES;
}

// On our node YouTube's update would put the like count back and fight with
// ours, leaving half-rolled digits, so only ours is applied there.
// Description panel ("more"): a Dislikes column after Likes in the stats row
// (number over label, three equal columns). Found by layout, not by text, so
// it works in every language. An empty node holds the space in YouTube's
// layout and our view sits over it, since the row drops subnodes it didn't make.
static NSString *DNYTCurrentWatchVideo;
static NSHashTable<UIView *> *DNYTStatViews;
static const void *DNYTStatNodeAssociation = &DNYTStatNodeAssociation;
static const void *DNYTStatViewAssociation = &DNYTStatViewAssociation;
static const void *DNYTStatVideoAssociation = &DNYTStatVideoAssociation;
static const NSInteger DNYTStatValueTag = 0x52595356;
static const NSInteger DNYTStatLabelTag = 0x5259534c;

static CGSize DNYTStatSize(id receiver, __unused SEL selector, __unused CGSize constrained) {
    NSValue *size = objc_getAssociatedObject(receiver, DNYTStatNodeAssociation);
    return size ? size.CGSizeValue : CGSizeMake(60, 38);
}

static Class DNYTStatNodeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = NSClassFromString(@"ASDisplayNode");
        if (base == Nil) return;
        cls = objc_allocateClassPair(base, "DNYTDislikeStatNode", 0);
        if (cls == Nil) { cls = NSClassFromString(@"DNYTDislikeStatNode"); return; }
        class_addMethod(cls, NSSelectorFromString(@"calculateSizeThatFits:"),
                        (IMP)DNYTStatSize, "{CGSize=dd}32@0:8{CGSize=dd}16");
        objc_registerClassPair(cls);
    });
    return cls;
}

static CGRect DNYTNodeFrame(id node) {
    return node ? ((CGRect (*)(id, SEL))objc_msgSend)(node, @selector(frame)) : CGRectZero;
}

static const void *DNYTStatFullAssociation = &DNYTStatFullAssociation;

static void DNYTStatSetCount(UIView *view) {
    NSNumber *count = [DNYTDislikeCounts objectForKey:objc_getAssociatedObject(view, DNYTStatVideoAssociation) ?: @""];
    UILabel *value = [view viewWithTag:DNYTStatValueTag];
    if (count == nil) {
        value.text = @"-";
    } else if ([objc_getAssociatedObject(view, DNYTStatFullAssociation) boolValue]) {
        // Likes are written out in full (105,735), so match that.
        value.text = [NSNumberFormatter localizedStringFromNumber:count numberStyle:NSNumberFormatterDecimalStyle];
    } else {
        value.text = DNYTDislikeText(count.longLongValue);
    }
}

// Puts our view over the space the empty node holds, lined up with Likes.
static void DNYTStatPlace(id row, id stat, id holder, id labelNode) {
    UIView *view = objc_getAssociatedObject(row, DNYTStatViewAssociation);
    id node = objc_getAssociatedObject(row, DNYTStatNodeAssociation);
    UIView *rowView = DNYTDislikeIvar(row, "_view");
    if (view == nil || node == nil || rowView == nil) return;
    if (view.superview != rowView) [rowView addSubview:view];
    CGRect slot = DNYTNodeFrame(node);
    CGRect statFrame = DNYTNodeFrame(stat);
    if (slot.size.width <= 0) return;
    view.frame = CGRectMake(slot.origin.x, statFrame.origin.y, slot.size.width, statFrame.size.height);
    UILabel *value = [view viewWithTag:DNYTStatValueTag];
    UILabel *label = [view viewWithTag:DNYTStatLabelTag];
    CGRect holderFrame = DNYTNodeFrame(holder);
    CGRect labelFrame = DNYTNodeFrame(labelNode);
    value.frame = CGRectMake(0, holderFrame.origin.y, slot.size.width, holderFrame.size.height);
    label.frame = CGRectMake(0, labelFrame.origin.y, slot.size.width, labelFrame.size.height);
}

// The likes stat: a column whose first child holds this number and whose
// second is the label, first of a row of three or more such columns.
static void DNYTDislikeFetch(NSString *videoID);
static NSString *const DNYTShortsDislikeKey = @"DNYT.Preference.Shorts.DislikeCount";

static const void *DNYTShortsViewVideoAssociation = &DNYTShortsViewVideoAssociation;
static NSHashTable<UIView *> *DNYTShortsDislikeViews;

// The Short on screen: the one whose dislike button is nearest the middle.
static NSString *DNYTVisibleShortVideo(void) {
    NSString *best = nil;
    CGFloat bestDistance = CGFLOAT_MAX;
    for (UIView *view in DNYTShortsDislikeViews.allObjects) {
        UIWindow *window = view.window;
        if (window == nil || view.hidden) continue;
        CGRect frame = [view convertRect:view.bounds toView:window];
        if (!CGRectIntersectsRect(frame, window.bounds)) continue;
        CGFloat distance = fabs(CGRectGetMidY(frame) - CGRectGetMidY(window.bounds));
        NSString *videoID = objc_getAssociatedObject(view, DNYTShortsViewVideoAssociation);
        if (videoID.length != 0 && distance < bestDistance) {
            bestDistance = distance;
            best = videoID;
        }
    }
    return best;
}

// The same stats row is in a Short's description. A regular video's
// description panel sits in the watch page; a Short's sits at app level, so
// it belongs to the Short on screen, not the last watched video. A Short's
// row follows the Shorts setting.
static NSString *DNYTStatVideo(id number) {
    UIView *view = DNYTDislikeGet(number, @"view");
    BOOL panel = NO;
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        NSString *name = NSStringFromClass(responder.class);
        if ([name hasPrefix:@"YTEngagementPanel"]) panel = YES;
        if ([name isEqualToString:@"YTWatchViewController"]) break;
        if (panel && [name isEqualToString:@"YTAppViewControllerImpl"]) {
            return DNYTFeatureEnabled(DNYTShortsDislikeKey) ? DNYTVisibleShortVideo() : nil;
        }
    }
    if (!DNYTFeatureEnabled(DNYTReturnDislikeKey)) return nil;
    return (view != nil ? DNYTDislikeVideoID(view) : nil) ?: DNYTCurrentWatchVideo;
}

static void DNYTStatConsider(id number) {
    NSString *videoID = DNYTStatVideo(number);
    if (videoID.length == 0) return;
    id holder = DNYTDislikeGet(number, @"supernode");
    id stat = DNYTDislikeGet(holder, @"supernode");
    id row = DNYTDislikeGet(stat, @"supernode");
    NSArray *statKids = DNYTDislikeGet(stat, @"yogaChildren");
    NSArray *rowKids = DNYTDislikeGet(row, @"yogaChildren");
    if (statKids.count != 2 || statKids[0] != holder || rowKids.count < 3 || rowKids.firstObject != stat) return;
    id labelNode = statKids[1];
    if (![NSStringFromClass([labelNode class]) isEqualToString:@"ELMTextNode"]) return;
    if (objc_getAssociatedObject(row, DNYTStatNodeAssociation) != nil) {
        DNYTStatPlace(row, stat, holder, labelNode);
        return;
    }
    for (id other in rowKids) {
        if (other == stat) continue;
        NSArray *kids = DNYTDislikeGet(other, @"yogaChildren");
        if (kids.count != 2 || ![NSStringFromClass([kids[1] class]) isEqualToString:@"ELMTextNode"]) return;
    }

    // The digits are labels inside the number's view; copy the first one's style.
    UILabel *digit = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray array];
    UIView *numberView = DNYTDislikeGet(number, @"rollingNumberView");
    if (numberView != nil) [queue addObject:numberView];
    while (queue.count != 0 && digit == nil) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:UILabel.class]) digit = (UILabel *)view;
        [queue addObjectsFromArray:view.subviews];
    }
    NSAttributedString *likesLabel = DNYTDislikeGet(labelNode, @"attributedText");
    if (digit.font == nil || ![likesLabel isKindOfClass:NSAttributedString.class] || likesLabel.length == 0) return;

    UIView *view = [UIView new];
    view.userInteractionEnabled = NO;
    UILabel *value = [UILabel new];
    value.tag = DNYTStatValueTag;
    value.font = digit.font;
    value.textColor = digit.textColor ?: UIColor.labelColor;
    value.textAlignment = NSTextAlignmentCenter;
    UILabel *label = [UILabel new];
    label.tag = DNYTStatLabelTag;
    NSMutableDictionary *labelAttributes = [[likesLabel attributesAtIndex:0 effectiveRange:NULL] mutableCopy];
    [labelAttributes removeObjectForKey:NSParagraphStyleAttributeName];
    [labelAttributes removeObjectForKey:NSBaselineOffsetAttributeName];
    label.attributedText = [[NSAttributedString alloc] initWithString:DNYTLocalized(@"Dislikes")
                                                           attributes:labelAttributes];
    label.textAlignment = NSTextAlignmentCenter;
    [view addSubview:value];
    [view addSubview:label];
    objc_setAssociatedObject(view, DNYTStatVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if ([DNYTDislikeCounts objectForKey:videoID] == nil && DNYTDislikeWaiting != nil) {
        BOOL first;
        @synchronized (DNYTDislikeWaiting) {
            first = DNYTDislikeWaiting[videoID] == nil;
            if (first) DNYTDislikeWaiting[videoID] = [NSHashTable weakObjectsHashTable];
        }
        if (first) DNYTDislikeFetch(videoID);
    }
    id likesText = DNYTDislikeGet(numberView, @"updatedCount");
    BOOL full = [likesText isKindOfClass:NSString.class] && [likesText length] != 0 &&
        [likesText rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet].location == NSNotFound;
    objc_setAssociatedObject(view, DNYTStatFullAssociation, @(full), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (DNYTStatViews == nil) DNYTStatViews = [NSHashTable weakObjectsHashTable];
    [DNYTStatViews addObject:view];
    DNYTStatSetCount(view);

    id node = [DNYTStatNodeClass() new];
    if (node == nil) return;
    CGRect statFrame = DNYTNodeFrame(stat);
    CGFloat width = ceil(MAX([value sizeThatFits:CGSizeZero].width, [label sizeThatFits:CGSizeZero].width));
    objc_setAssociatedObject(node, DNYTStatNodeAssociation,
        [NSValue valueWithCGSize:CGSizeMake(MAX(width, 40.0), statFrame.size.height > 0 ? statFrame.size.height : 38.0)],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"enableYoga"));
    // Same flex as the likes column, so the row stays evenly spaced.
    id style = DNYTDislikeGet(node, @"style");
    id statStyle = DNYTDislikeGet(stat, @"style");
    SEL grow = NSSelectorFromString(@"flexGrow"), shrink = NSSelectorFromString(@"flexShrink");
    if ([statStyle respondsToSelector:grow] && [style respondsToSelector:NSSelectorFromString(@"setFlexGrow:")]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(style, NSSelectorFromString(@"setFlexGrow:"),
            ((CGFloat (*)(id, SEL))objc_msgSend)(statStyle, grow));
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(style, NSSelectorFromString(@"setFlexShrink:"),
            ((CGFloat (*)(id, SEL))objc_msgSend)(statStyle, shrink));
    }
    @try {
        ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(row, NSSelectorFromString(@"insertYogaChild:atIndex:"), node, 1);
    } @catch (NSException *exception) {
        DNYTDebugLog(@"ryd", @"stat insert threw %@", exception.reason);
        return;
    }
    objc_setAssociatedObject(row, DNYTStatNodeAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(row, DNYTStatViewAssociation, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTDislikeRelayout(row);
    DNYTDebugLog(@"ryd", @"stat column added for %@ (watch video %@)", videoID, DNYTCurrentWatchVideo);
}

static void DNYTRollingUpdate(id receiver, SEL selector) {
    if (DNYTDislikeApplyCount(receiver)) return;
    if (OriginalRollingUpdate != NULL) ((void (*)(id, SEL))OriginalRollingUpdate)(receiver, selector);
    if (DNYTMetaLikesApply(receiver)) DNYTDislikeRelayout(receiver);
}

static void DNYTRollingPrepare(id receiver, SEL selector) {
    if (OriginalRollingPrepare != NULL) ((void (*)(id, SEL))OriginalRollingPrepare)(receiver, selector);
    DNYTDislikeApplyCount(receiver);
    DNYTMetaLikesApply(receiver);
}

static CGSize DNYTRollingSize(id receiver, SEL selector, CGSize constrained) {
    CGSize size = OriginalRollingSize != NULL
        ? ((CGSize (*)(id, SEL, CGSize))OriginalRollingSize)(receiver, selector, constrained) : CGSizeZero;
    if (DNYTMetaLikesApply(receiver)) {
        UIView *likes = DNYTDislikeGet(receiver, @"rollingNumberView");
        CGSize fit = [likes sizeThatFits:constrained];
        return CGSizeMake(MAX(size.width, ceil(fit.width)), MAX(size.height, ceil(fit.height)));
    }
    if (!DNYTDislikeApplyCount(receiver)) return size;
    UIView *rolling = DNYTDislikeGet(receiver, @"rollingNumberView");
    if (rolling == nil) return size;
    CGSize fit = [rolling sizeThatFits:constrained];
    return CGSizeMake(ceil(fit.width) + DNYTDislikeGap, MAX(size.height, ceil(fit.height)));
}

// Same gap between the icon and the number as the like side.
static void DNYTRollingLayout(id receiver, SEL selector) {
    if (OriginalRollingLayout != NULL) ((void (*)(id, SEL))OriginalRollingLayout)(receiver, selector);
    if (objc_getAssociatedObject(receiver, DNYTDislikeCountAssociation) == nil) {
        __weak id weakNumber = receiver;
        dispatch_async(dispatch_get_main_queue(), ^{ DNYTStatConsider(weakNumber); });
        return;
    }
    UIView *rolling = DNYTDislikeGet(receiver, @"rollingNumberView");
    UIView *host = DNYTDislikeGet(receiver, @"view");
    if (rolling == nil || host == nil) return;
    CGRect frame = rolling.frame;
    frame.origin.x = DNYTDislikeGap;
    frame.size.width = MAX(0.0, host.bounds.size.width - DNYTDislikeGap);
    frame.origin.y = round((host.bounds.size.height - frame.size.height) / 2.0);
    rolling.frame = frame;
    rolling.userInteractionEnabled = NO;
}

static NSHashTable<UIView *> *DNYTWatchDislikeViews;

// iPhone watch layout: the like count isn't on the button but in the line
// under the title ("1.4M likes  149M views  8y ago"), so the dislike count
// goes in that line after the likes.
static const void *DNYTMetaVideoAssociation = &DNYTMetaVideoAssociation;
static const void *DNYTMetaOriginalAssociation = &DNYTMetaOriginalAssociation;
static const void *DNYTMetaViewsAssociation = &DNYTMetaViewsAssociation;

static NSString *const DNYTMetaGap = @"  ";

// The likes part is the first one with a number that isn't the @handle.
static NSInteger DNYTMetaLikesIndex(NSArray<NSString *> *parts) {
    for (NSUInteger index = 0; index + 2 < parts.count; index++) {
        NSString *part = parts[index];
        if ([part hasPrefix:@"@"]) continue;
        if ([part rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound) return index;
        return -1;
    }
    return -1;
}

static void DNYTMetaForget(id node) {
    objc_setAssociatedObject(node, DNYTMetaVideoAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(node, DNYTMetaOriginalAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(node, DNYTMetaViewsAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Called from the ELMTextNode setAttributedText: hook for every text node.
NSAttributedString *DNYTDislikeMetaText(id node, NSAttributedString *value) {
    NSString *videoID = objc_getAssociatedObject(node, DNYTMetaVideoAssociation);
    if (videoID == nil || ![value isKindOfClass:NSAttributedString.class] || value.length == 0) return value;
    NSArray<NSString *> *parts = [value.string componentsSeparatedByString:DNYTMetaGap];
    const NSInteger likes = DNYTMetaLikesIndex(parts);
    // A different views count means the node now shows another video.
    if (likes < 0 || ![parts[likes + 1] isEqualToString:objc_getAssociatedObject(node, DNYTMetaViewsAssociation)]) {
        DNYTMetaForget(node);
        return value;
    }
    objc_setAssociatedObject(node, DNYTMetaOriginalAssociation, value, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSNumber *count = [DNYTDislikeCounts objectForKey:videoID];
    if (count == nil || !DNYTFeatureEnabled(DNYTReturnDislikeKey)) return value;
    NSString *label = [NSString stringWithFormat:DNYTLocalized(@"%@ dislikes"),
                       DNYTDislikeText(count.longLongValue)];
    NSDictionary *attributes = [value attributesAtIndex:0 effectiveRange:NULL];
    NSMutableAttributedString *text = [value mutableCopy];
    [text insertAttributedString:[[NSAttributedString alloc]
        initWithString:[DNYTMetaGap stringByAppendingString:label] attributes:attributes]
                         atIndex:NSMaxRange([value.string rangeOfString:parts[likes]
                                                 options:0
                                                   range:NSMakeRange(0, value.length)])];
    return text;
}

// Newer videos show likes and views as live counters before the rest of the
// line ("  14h ago  more"); the likes counter is the first of the two.
static id DNYTMetaLikesCounter(UIView *textView) {
    UIView *line = textView.superview.superview;
    NSMutableArray *counters = [NSMutableArray array];
    NSMutableArray<UIView *> *walk = line != nil ? [NSMutableArray arrayWithObject:line] : [NSMutableArray array];
    for (NSUInteger visited = 0; walk.count != 0 && visited < 40; visited++) {
        UIView *each = walk.firstObject;
        [walk removeObjectAtIndex:0];
        id node = DNYTDislikeGet(each, @"keepalive_node");
        if ([NSStringFromClass([node class]) isEqualToString:@"YTRollingNumberNode"]) {
            [counters addObject:@[@([each convertPoint:CGPointZero toView:line].x), node]];
        }
        [walk addObjectsFromArray:each.subviews];
    }
    if (counters.count < 2) return nil;
    [counters sortUsingComparator:^NSComparisonResult(NSArray *one, NSArray *two) { return [one[0] compare:two[0]]; }];
    return counters.firstObject[1];
}

static void DNYTDislikeMetaShow(UIView *dislikeView, NSString *videoID) {
    UIView *list = dislikeView.superview;
    while (list != nil && ![list isKindOfClass:UICollectionView.class]) list = list.superview;
    if (list == nil) {
        DNYTDebugLog(@"ryd", @"meta no list");
        return;
    }
    const CGFloat barY = [dislikeView convertPoint:CGPointZero toView:list].y;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:list];
    NSUInteger visited = 0;
    while (stack.count != 0 && visited++ < 4000) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        id node = DNYTDislikeGet(view, @"keepalive_node");
        if ([NSStringFromClass([node class]) isEqualToString:@"ELMTextNode"] &&
            [view convertPoint:CGPointZero toView:list].y < barY) {
            NSAttributedString *current = objc_getAssociatedObject(node, DNYTMetaOriginalAssociation)
                ?: DNYTDislikeGet(node, @"attributedText");
            NSArray<NSString *> *parts = [current isKindOfClass:NSAttributedString.class]
                ? [current.string componentsSeparatedByString:DNYTMetaGap] : nil;
            const NSInteger likes = DNYTMetaLikesIndex(parts);
            id likesCounter = likes < 0 && [current.string hasPrefix:DNYTMetaGap] ? DNYTMetaLikesCounter(view) : nil;
            if (likesCounter != nil) {
                objc_setAssociatedObject(likesCounter, DNYTMetaLikesVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
                DNYTMetaLikesApply(likesCounter);
                DNYTDislikeRelayout(likesCounter);
                DNYTDebugLog(@"ryd", @"meta likes counter set for %@", videoID);
                return;
            }
            if (likes >= 0) {
                objc_setAssociatedObject(node, DNYTMetaVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
                objc_setAssociatedObject(node, DNYTMetaViewsAssociation, parts[likes + 1], OBJC_ASSOCIATION_COPY_NONATOMIC);
                SEL set = NSSelectorFromString(@"setAttributedText:");
                if ([node respondsToSelector:set]) ((void (*)(id, SEL, id))objc_msgSend)(node, set, current);
                DNYTDebugLog(@"ryd", @"meta line set for %@", videoID);
                return;
            }
        }
        for (UIView *sub in view.subviews) [stack addObject:sub];
    }
    DNYTDebugLog(@"ryd", @"meta line not found");
}

static void DNYTDislikeShow(UIView *dislikeView, NSNumber *count) {
    if (DNYTWatchDislikeViews == nil) DNYTWatchDislikeViews = [NSHashTable weakObjectsHashTable];
    [DNYTWatchDislikeViews addObject:dislikeView];
    id dislikeNode = DNYTDislikeGet(dislikeView, @"keepalive_node");
    id likeNumber = DNYTDislikeLikeNumber(dislikeView);
    if (dislikeNode == nil || likeNumber == nil) {
        if (dislikeNode != nil && likeNumber == nil) {
            DNYTDislikeMetaShow(dislikeView, objc_getAssociatedObject(dislikeView, DNYTDislikeVideoAssociation));
            return;
        }
        DNYTDebugLog(@"ryd", @"show missing node=%d like=%d", dislikeNode != nil, likeNumber != nil);
        return;
    }
    id number = objc_getAssociatedObject(dislikeNode, DNYTDislikeNumberAssociation);
    if (number == nil) {
        id element = DNYTDislikeGet(likeNumber, @"element");
        id context = DNYTDislikeIvar(likeNumber, "_context");
        Class numberClass = NSClassFromString(@"YTRollingNumberNode");
        SEL init = NSSelectorFromString(@"initWithElement:context:");
        if (element == nil || numberClass == Nil) {
            DNYTDebugLog(@"ryd", @"no element=%d context=%d", element != nil, context != nil);
            return;
        }
        @try {
            number = ((id (*)(id, SEL, id, id))objc_msgSend)([numberClass alloc], init, element, context);
        } @catch (__unused NSException *exception) {
            return;
        }
        if (number == nil) return;
        objc_setAssociatedObject(dislikeNode, DNYTDislikeNumberAssociation, number,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // A node made outside YouTube's build has no yoga node until this.
        SEL enable = NSSelectorFromString(@"enableYoga");
        if ([number respondsToSelector:enable]) ((void (*)(id, SEL))objc_msgSend)(number, enable);
        SEL add = NSSelectorFromString(@"addYogaChild:");
        @try {
            if ([dislikeNode respondsToSelector:add]) ((void (*)(id, SEL, id))objc_msgSend)(dislikeNode, add, number);
        } @catch (NSException *exception) {
            DNYTDebugLog(@"ryd", @"add threw %@ %@", exception.name, exception.reason);
            objc_setAssociatedObject(dislikeNode, DNYTDislikeNumberAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        // Taps on the number go to the dislike button, like on the like side.
        SEL interaction = @selector(setUserInteractionEnabled:);
        if ([number respondsToSelector:interaction]) ((void (*)(id, SEL, BOOL))objc_msgSend)(number, interaction, NO);
        UIView *numberView = DNYTDislikeGet(number, @"view");
        numberView.userInteractionEnabled = NO;
        if (numberView != nil) [dislikeView addSubview:numberView];
    }
    NSHashTable *likeRef = [NSHashTable weakObjectsHashTable];
    [likeRef addObject:likeNumber];
    objc_setAssociatedObject(number, DNYTDislikeStyleAssociation, likeRef, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(number, DNYTDislikeCountAssociation, count, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTDislikeApplyCount(number);
    SEL invalidate = NSSelectorFromString(@"invalidateCachedCalculatedSize");
    if ([number respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(number, invalidate);
    UIView *rolling = DNYTDislikeGet(number, @"rollingNumberView");
    DNYTDislikeRelayout(number);
    DNYTDebugLog(@"ryd", @"show %@ rolling=%d frame=%@", DNYTDislikeText(count.longLongValue),
                   rolling != nil, NSStringFromCGRect(dislikeView.frame));
}


// Shorts: YouTube dropped the dislike button, so a node with the count goes in
// the button column right after Like, as part of YouTube's own layout.
static const void *DNYTShortsDislikeNodeAssociation = &DNYTShortsDislikeNodeAssociation;
static const NSInteger DNYTShortsDislikeLabelTag = 0x52594444;

static const NSInteger DNYTShortsDislikeIconTag = 0x52594449;
static NSMutableSet<NSString *> *DNYTDislikedVideos;
static void DNYTShortsDislikeTapped(UIView *view);

@interface DNYTShortsDislikeTarget : NSObject
@end

@implementation DNYTShortsDislikeTarget
- (void)tapped:(UITapGestureRecognizer *)recognizer {
    DNYTShortsDislikeTapped(recognizer.view);
}
@end

static UIImage *DNYTShortsDislikeIcon(BOOL filled) {
    return [UIImage systemImageNamed:filled ? @"hand.thumbsdown.fill" : @"hand.thumbsdown"
                   withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:20.0
                                                                                     weight:UIImageSymbolWeightRegular]];
}

static UIView *DNYTShortsDislikeMakeView(void) {
    static DNYTShortsDislikeTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [DNYTShortsDislikeTarget new]; });
    UIView *view = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 64, 60)];
    view.userInteractionEnabled = YES;
    view.accessibilityTraits = UIAccessibilityTraitButton;
    [view addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:target action:@selector(tapped:)]];
    view.isAccessibilityElement = YES;
    view.accessibilityIdentifier = @"id.dnyt_dislike_button";
    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake(20, 9, 24, 24)];
    icon.tag = DNYTShortsDislikeIconTag;
    icon.image = DNYTShortsDislikeIcon(NO);
    icon.contentMode = UIViewContentModeCenter;
    icon.tintColor = UIColor.whiteColor;
    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 36, 64, 16)];
    label.tag = DNYTShortsDislikeLabelTag;
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    for (UIView *part in @[icon, label]) {
        part.layer.shadowColor = UIColor.blackColor.CGColor;
        part.layer.shadowOpacity = 0.4;
        part.layer.shadowRadius = 2.0;
        part.layer.shadowOffset = CGSizeZero;
        [view addSubview:part];
    }
    return view;
}

static CGSize DNYTShortsDislikeNodeSize(__unused id receiver, __unused SEL selector, __unused CGSize constrained) {
    return CGSizeMake(64.0, 60.0);
}

// ASDisplayNode subclass sized like the other Shorts buttons.
static Class DNYTShortsDislikeNodeClass(void) {
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class base = NSClassFromString(@"ASDisplayNode");
        if (base == Nil) return;
        cls = objc_allocateClassPair(base, "DNYTShortsDislikeNode", 0);
        if (cls == Nil) { cls = NSClassFromString(@"DNYTShortsDislikeNode"); return; }
        class_addMethod(cls, NSSelectorFromString(@"calculateSizeThatFits:"),
                        (IMP)DNYTShortsDislikeNodeSize, "{CGSize=dd}32@0:8{CGSize=dd}16");
        objc_registerClassPair(cls);
    });
    return cls;
}

static BOOL DNYTIsReelLike(id node) {
    return [node respondsToSelector:@selector(accessibilityIdentifier)] &&
        [[node accessibilityIdentifier] isEqualToString:@"id.reel_like_button"];
}

// Puts our node right after Like. Only called once the column is built.
static NSUInteger DNYTShortsLikeIndex(NSArray *children) {
    for (NSUInteger i = 0; i < children.count; i++) {
        if (DNYTIsReelLike(children[i])) return i;
    }
    return NSNotFound;
}


static id DNYTShortsDislikeInsert(id rail) {
    NSArray *children = DNYTDislikeGet(rail, @"yogaChildren");
    NSUInteger index = DNYTShortsLikeIndex(children);
    if (index == NSNotFound) return nil;
    id node = objc_getAssociatedObject(rail, DNYTShortsDislikeNodeAssociation);
    if (node != nil) {
        if ([children indexOfObjectIdenticalTo:node] == NSNotFound)
            ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(rail, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                             node, index + 1);
        return node;
    }
    UIView *(^block)(void) = ^UIView *{ return DNYTShortsDislikeMakeView(); };
    node = ((id (*)(id, SEL, id))objc_msgSend)([DNYTShortsDislikeNodeClass() alloc],
                                               NSSelectorFromString(@"initWithViewBlock:"), block);
    if (node == nil) return nil;
    ((void (*)(id, SEL))objc_msgSend)(node, NSSelectorFromString(@"enableYoga"));
    objc_setAssociatedObject(rail, DNYTShortsDislikeNodeAssociation, node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(rail, NSSelectorFromString(@"insertYogaChild:atIndex:"),
                                                     node, index + 1);
    // The column adds subnodes from its layout; adding ours by hand drops the
    // buttons after it.
    SEL managesSelector = NSSelectorFromString(@"automaticallyManagesSubnodes");
    BOOL managed = [rail respondsToSelector:managesSelector] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(rail, managesSelector);
    if (!managed) ((void (*)(id, SEL, id))objc_msgSend)(rail, NSSelectorFromString(@"addSubnode:"), node);
    return node;
}

static IMP OriginalNodeAddYogaChild;
static IMP OriginalNodeInsertYogaChild;
static IMP OriginalNodeSetYogaChildren;

// These hooks see every node YouTube adds, so they check a cached flag first.
static volatile BOOL DNYTShortsDislikeOn;

static void DNYTShortsRefreshFlag(void) {
    DNYTShortsDislikeOn = DNYTFeatureEnabled(DNYTShortsDislikeKey);
}

static NSUInteger DNYTShortsOurIndex(id rail) {
    id node = objc_getAssociatedObject(rail, DNYTShortsDislikeNodeAssociation);
    return node == nil ? NSNotFound : [DNYTDislikeGet(rail, @"yogaChildren") indexOfObjectIdenticalTo:node];
}

// Our node goes in while YouTube builds the column, right after Like, so the
// first layout already has it. YouTube's later inserts use its own indexes,
// which are shifted past our node so its order is kept.
static void DNYTShortsAfterChange(id rail) {
    if (!DNYTShortsDislikeOn) return;
    if (DNYTShortsDislikeInsert(rail) != nil) DNYTDebugLog(@"ryd", @"shorts inserted at build");
}

static void DNYTNodeAddYogaChild(id receiver, SEL selector, id child) {
    if (OriginalNodeAddYogaChild != NULL) ((void (*)(id, SEL, id))OriginalNodeAddYogaChild)(receiver, selector, child);
    if (DNYTShortsDislikeOn && DNYTIsReelLike(child)) DNYTShortsAfterChange(receiver);
}

static void DNYTNodeInsertYogaChild(id receiver, SEL selector, id child, NSUInteger index) {
    id ours = DNYTShortsDislikeOn ? objc_getAssociatedObject(receiver, DNYTShortsDislikeNodeAssociation) : nil;
    if (ours != nil && child != ours) {
        NSUInteger position = DNYTShortsOurIndex(receiver);
        if (position != NSNotFound && index >= position) index++;
    }
    if (OriginalNodeInsertYogaChild != NULL)
        ((void (*)(id, SEL, id, NSUInteger))OriginalNodeInsertYogaChild)(receiver, selector, child, index);
    if (DNYTShortsDislikeOn && child != ours && DNYTIsReelLike(child)) DNYTShortsAfterChange(receiver);
}

static void DNYTNodeSetYogaChildren(id receiver, SEL selector, NSArray *children) {
    if (OriginalNodeSetYogaChildren != NULL) ((void (*)(id, SEL, id))OriginalNodeSetYogaChildren)(receiver, selector, children);
    if (!DNYTShortsDislikeOn) return;
    for (id child in children) {
        if (DNYTIsReelLike(child)) {
            DNYTShortsAfterChange(receiver);
            return;
        }
    }
}

static void DNYTShortsDislikeShow(UIView *likeView, NSNumber *count) {
    id likeNode = DNYTDislikeGet(likeView, @"keepalive_node");
    id rail = DNYTDislikeGet(likeNode, @"supernode");
    BOOL late = objc_getAssociatedObject(rail, DNYTShortsDislikeNodeAssociation) == nil;
    id node = DNYTShortsDislikeInsert(rail);
    if (node == nil) return;
    UIView *view = DNYTDislikeGet(node, @"view");
    UILabel *label = [view viewWithTag:DNYTShortsDislikeLabelTag];
    label.text = count != nil ? DNYTDislikeText(count.longLongValue) : DNYTLocalized(@"Dislike");
    view.accessibilityLabel = count != nil ? [NSString stringWithFormat:@"%@ dislikes", label.text] : label.text;
    NSString *videoID = objc_getAssociatedObject(likeView, DNYTDislikeVideoAssociation);
    objc_setAssociatedObject(view, DNYTShortsViewVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    ((UIImageView *)[view viewWithTag:DNYTShortsDislikeIconTag]).image =
        DNYTShortsDislikeIcon(videoID != nil && [DNYTDislikedVideos containsObject:videoID]);
    if (DNYTShortsDislikeViews == nil) DNYTShortsDislikeViews = [NSHashTable weakObjectsHashTable];
    [DNYTShortsDislikeViews addObject:view];
    if (!late) return;
    // Fallback if the column got past layout without us.
    DNYTDebugLog(@"ryd", @"shorts inserted late rail=%p", rail);
    DNYTDislikeRelayout(node);
    for (id current = rail; current != nil; current = DNYTDislikeGet(current, @"supernode")) {
        [(UIView *)DNYTDislikeGet(current, @"view") setNeedsLayout];
        SEL layoutIfNeeded = NSSelectorFromString(@"layoutIfNeeded");
        if ([current respondsToSelector:layoutIfNeeded]) ((void (*)(id, SEL))objc_msgSend)(current, layoutIfNeeded);
    }
}

static void DNYTDislikeFetch(NSString *videoID) {
    NSString *address = [@"https://returnyoutubedislikeapi.com/votes?videoId="
        stringByAppendingString:[videoID stringByAddingPercentEncodingWithAllowedCharacters:
                                 NSCharacterSet.URLQueryAllowedCharacterSet]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:address]];
    request.timeoutInterval = 10.0;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        id dislikes = [json isKindOfClass:NSDictionary.class] ? json[@"dislikes"] : nil;
        DNYTDebugLog(@"ryd", @"fetch video=%@ status=%ld dislikes=%@ error=%@", videoID,
                       (long)[(NSHTTPURLResponse *)response statusCode], dislikes, error.localizedDescription ?: @"-");
        if (![dislikes isKindOfClass:NSNumber.class]) return;
        [DNYTDislikeCounts setObject:dislikes forKey:videoID];
        dispatch_async(dispatch_get_main_queue(), ^{
            for (UIView *stat in DNYTStatViews.allObjects) DNYTStatSetCount(stat);
            NSArray<UIView *> *views;
            @synchronized (DNYTDislikeWaiting) {
                views = DNYTDislikeWaiting[videoID].allObjects;
                [DNYTDislikeWaiting removeObjectForKey:videoID];
            }
            for (UIView *view in views) {
                if (view.window != nil &&
                    [objc_getAssociatedObject(view, DNYTDislikeVideoAssociation) isEqualToString:videoID]) {
                    if ([view.accessibilityIdentifier isEqualToString:@"id.reel_like_button"]) {
                        DNYTShortsDislikeShow(view, dislikes);
                    } else {
                        DNYTDislikeShow(view, dislikes);
                    }
                }
            }
        });
    }] resume];
}

// The iPhone bar puts the count in the line under the title, not on a
// button. The dislike button can be moved into ⋯ there, so the like button
// can start it too.
static BOOL DNYTInFixedActionBar(UIView *view) {
    for (UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview) {
        if ([ancestor.accessibilityIdentifier containsString:@"non_scrollable_action_bar"]) return YES;
    }
    return NO;
}

void DNYTReturnDislikeConsiderView(UIView *view) {
    if (view.window == nil) return;
    NSString *identifier = view.accessibilityIdentifier;
    BOOL shorts = [identifier isEqualToString:@"id.reel_like_button"];
    const BOOL fixedLike = [identifier isEqualToString:@"id.video.like.button"] && DNYTInFixedActionBar(view);
    if (shorts) {
        if (!DNYTFeatureEnabled(DNYTShortsDislikeKey)) return;
    } else if ((![identifier isEqualToString:@"id.video.dislike.button"] && !fixedLike) ||
               !DNYTFeatureEnabled(DNYTReturnDislikeKey) ||
               DNYTFeatureEnabled(@"DNYT.Preference.ActionBar.DislikeHidden")) {
        return;
    }
    NSString *videoID = DNYTDislikeVideoID(view);
    if (videoID.length == 0) return;
    if (!shorts) DNYTCurrentWatchVideo = [videoID copy];
    objc_setAssociatedObject(view, DNYTDislikeVideoAssociation, videoID, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // Shorts: make room right away so the button doesn't pop in after the fetch.
    if (shorts) DNYTShortsDislikeShow(view, nil);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        DNYTDislikeCounts = [NSCache new];
        DNYTDislikeCounts.countLimit = 200;
        DNYTDislikeWaiting = [NSMutableDictionary dictionary];
    });
    NSNumber *cached = [DNYTDislikeCounts objectForKey:videoID];
    if (cached != nil) {
        if (shorts) DNYTShortsDislikeShow(view, cached);
        else DNYTDislikeShow(view, cached);
        return;
    }
    BOOL first;
    @synchronized (DNYTDislikeWaiting) {
        NSHashTable *views = DNYTDislikeWaiting[videoID];
        first = views == nil;
        if (first) views = DNYTDislikeWaiting[videoID] = [NSHashTable weakObjectsHashTable];
        [views addObject:view];
    }
    if (first) DNYTDislikeFetch(videoID);
}

// Every like, dislike and removal goes through YouTube's like service, from
// the watch page, fullscreen and Shorts.
static __weak id DNYTLikeService;
static IMP OriginalLikeRequest;
static IMP OriginalLikeRequestDispatch;
static IMP OriginalLikeServiceInit;

static id DNYTLikeServiceInit(id receiver, SEL selector, id account) {
    id service = ((id (*)(id, SEL, id))OriginalLikeServiceInit)(receiver, selector, account);
    DNYTLikeService = service;
    return service;
}

static NSString *DNYTLikeTargetVideoID(id target) {
    for (NSString *name in @[@"videoId", @"videoID"]) {
        id value = DNYTDislikeGet(target, name);
        if ([value isKindOfClass:NSString.class] && [value length] != 0) return value;
    }
    return nil;
}

// ---- Vote submission (off by default). Only a random ID, the video ID and the
// vote are sent. The API asks for a small proof of work before it takes votes.
static NSString *const DNYTVotesKey = @"DNYT.Preference.ActionBar.ReturnDislikeVotes";
static NSString *const DNYTRYDUserKey = @"DNYT.Cache.RYDUserID";
static NSString *const DNYTRYDRegisteredKey = @"DNYT.Cache.RYDRegistered";

static dispatch_queue_t DNYTVoteQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("com.dnyt.ryd-votes", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSString *DNYTRYDUserID(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *user = [defaults stringForKey:DNYTRYDUserKey];
    if (user.length == 36) return user;
    static const char letters[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
    char buffer[37] = {0};
    for (int i = 0; i < 36; i++) buffer[i] = letters[arc4random_uniform((uint32_t)(sizeof letters - 1))];
    user = @(buffer);
    [defaults setObject:user forKey:DNYTRYDUserKey];
    [defaults setBool:NO forKey:DNYTRYDRegisteredKey];
    return user;
}

static id DNYTRYDRequest(NSString *method, NSString *path, NSDictionary *body, NSInteger *status) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[@"https://returnyoutubedislikeapi.com" stringByAppendingString:path]]];
    request.HTTPMethod = method;
    request.timeoutInterval = 15.0;
    if (body != nil) {
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    }
    __block id result = nil;
    __block NSInteger code = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, __unused NSError *error) {
        code = [(NSHTTPURLResponse *)response statusCode];
        if (data.length != 0) result = [NSJSONSerialization JSONObjectWithData:data
                                                                       options:NSJSONReadingFragmentsAllowed error:nil];
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)));
    if (status != NULL) *status = code;
    return result;
}

// Finds a 4-byte prefix whose SHA-512 with the challenge starts with enough zero bits.
static NSString *DNYTRYDSolve(NSDictionary *puzzle) {
    if (![puzzle isKindOfClass:NSDictionary.class]) return nil;
    NSData *challenge = [[NSData alloc] initWithBase64EncodedString:puzzle[@"challenge"] ?: @"" options:0];
    NSInteger difficulty = [puzzle[@"difficulty"] integerValue];
    if (challenge.length == 0 || difficulty <= 0 || difficulty > 30) return nil;
    uint8_t buffer[20] = {0};
    memcpy(buffer + 4, challenge.bytes, MIN((NSUInteger)16, challenge.length));
    uint64_t limit = ((uint64_t)1 << difficulty) * 5;
    uint8_t hash[CC_SHA512_DIGEST_LENGTH];
    for (uint64_t attempt = 0; attempt < limit && attempt <= UINT32_MAX; attempt++) {
        uint32_t value = (uint32_t)attempt;
        buffer[0] = value & 0xff; buffer[1] = (value >> 8) & 0xff;
        buffer[2] = (value >> 16) & 0xff; buffer[3] = (value >> 24) & 0xff;
        CC_SHA512(buffer, sizeof buffer, hash);
        NSInteger zeros = 0;
        for (int i = 0; i < CC_SHA512_DIGEST_LENGTH; i++) {
            if (hash[i] == 0) { zeros += 8; continue; }
            zeros += __builtin_clz((unsigned int)hash[i]) - 24;
            break;
        }
        if (zeros >= difficulty) return [[NSData dataWithBytes:buffer length:4] base64EncodedStringWithOptions:0];
    }
    return nil;
}

static BOOL DNYTRYDRegister(NSString *user) {
    NSString *path = [@"/puzzle/registration?userId=" stringByAppendingString:user];
    NSString *solution = DNYTRYDSolve(DNYTRYDRequest(@"GET", path, nil, NULL));
    if (solution == nil) return NO;
    id result = DNYTRYDRequest(@"POST", path, @{@"solution": solution}, NULL);
    BOOL ok = [result isKindOfClass:NSNumber.class] && [result boolValue];
    [NSUserDefaults.standardUserDefaults setBool:ok forKey:DNYTRYDRegisteredKey];
    DNYTDebugLog(@"ryd", @"vote register ok=%d", ok);
    return ok;
}

static void DNYTRYDSubmitVote(NSString *videoID, NSInteger value) {
    dispatch_async(DNYTVoteQueue(), ^{
        NSString *user = DNYTRYDUserID();
        if (![NSUserDefaults.standardUserDefaults boolForKey:DNYTRYDRegisteredKey] && !DNYTRYDRegister(user)) return;
        for (int attempt = 0; attempt < 2; attempt++) {
            NSInteger code = 0;
            id puzzle = DNYTRYDRequest(@"POST", @"/interact/vote",
                                         @{@"userId": user, @"videoId": videoID, @"value": @(value)}, &code);
            if (code == 401 && attempt == 0 && DNYTRYDRegister(user)) continue;
            NSString *solution = DNYTRYDSolve(puzzle);
            if (solution == nil) {
                DNYTDebugLog(@"ryd", @"vote video=%@ value=%ld status=%ld no puzzle", videoID, (long)value, (long)code);
                return;
            }
            id result = DNYTRYDRequest(@"POST", @"/interact/confirmVote",
                                         @{@"userId": user, @"videoId": videoID, @"solution": solution}, &code);
            DNYTDebugLog(@"ryd", @"vote video=%@ value=%ld confirmed=%@ status=%ld", videoID, (long)value,
                           result, (long)code);
            return;
        }
    });
}

// ---- Count and Shorts state follow the user's own like, dislike or removal.
static NSMutableDictionary<NSString *, NSNumber *> *DNYTLastLikeStatus;

static void DNYTDislikeAdjust(NSString *videoID, NSInteger delta) {
    NSNumber *cached = [DNYTDislikeCounts objectForKey:videoID];
    if (cached == nil || delta == 0) return;
    NSNumber *updated = @(MAX(0LL, cached.longLongValue + delta));
    [DNYTDislikeCounts setObject:updated forKey:videoID];
    for (UIView *stat in DNYTStatViews.allObjects) DNYTStatSetCount(stat);
    for (UIView *view in DNYTWatchDislikeViews.allObjects) {
        if (view.window != nil && [objc_getAssociatedObject(view, DNYTDislikeVideoAssociation) isEqualToString:videoID]) {
            DNYTDislikeShow(view, updated);
        }
    }
    for (UIView *view in DNYTShortsDislikeViews.allObjects) {
        if (![objc_getAssociatedObject(view, DNYTShortsViewVideoAssociation) isEqualToString:videoID]) continue;
        UILabel *label = [view viewWithTag:DNYTShortsDislikeLabelTag];
        label.text = DNYTDislikeText(updated.longLongValue);
    }
}

static void DNYTLikeRequested(id service, int status, id target) {
    DNYTLikeService = service;
    NSString *videoID = DNYTLikeTargetVideoID(target);
    DNYTDebugLog(@"ryd", @"like request status=%d video=%@", status, videoID ?: @"-");
    if (videoID.length == 0 || status < 0 || status > 2) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (DNYTLastLikeStatus == nil) DNYTLastLikeStatus = [NSMutableDictionary dictionary];
        if (DNYTDislikedVideos == nil) DNYTDislikedVideos = [NSMutableSet set];
        BOOL wasDisliked = [DNYTDislikedVideos containsObject:videoID] ||
            [DNYTLastLikeStatus[videoID] intValue] == 1;
        if (DNYTLastLikeStatus[videoID] != nil && [DNYTLastLikeStatus[videoID] intValue] == status) return;
        DNYTLastLikeStatus[videoID] = @(status);
        BOOL disliked = status == 1;
        if (disliked) [DNYTDislikedVideos addObject:videoID];
        else [DNYTDislikedVideos removeObject:videoID];
        DNYTDislikeAdjust(videoID, disliked && !wasDisliked ? 1 : (!disliked && wasDisliked ? -1 : 0));
        for (UIView *view in DNYTShortsDislikeViews.allObjects) {
            if ([objc_getAssociatedObject(view, DNYTShortsViewVideoAssociation) isEqualToString:videoID])
                ((UIImageView *)[view viewWithTag:DNYTShortsDislikeIconTag]).image = DNYTShortsDislikeIcon(disliked);
        }
        if (DNYTFeatureEnabled(DNYTVotesKey)) DNYTRYDSubmitVote(videoID, status == 0 ? 1 : (status == 1 ? -1 : 0));
    });
}

// Tapping the Shorts count dislikes the Short through YouTube's like service.
static void DNYTShortsDislikeTapped(UIView *view) {
    NSString *videoID = objc_getAssociatedObject(view, DNYTShortsViewVideoAssociation);
    id service = DNYTLikeService;
    Class targetClass = NSClassFromString(@"YTILikeTarget");
    if (videoID.length == 0 || service == nil || targetClass == Nil) {
        DNYTDebugLog(@"ryd", @"shorts tap video=%@ service=%d", videoID ?: @"-", service != nil);
        return;
    }
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    id target = [targetClass new];
    ((void (*)(id, SEL, id))objc_msgSend)(target, NSSelectorFromString(@"setVideoId:"), videoID);
    int status = [DNYTDislikedVideos containsObject:videoID] ? 2 : 1;
    void (^response)(id) = ^(__unused id result) {};
    void (^failure)(id) = ^(id error) { DNYTDebugLog(@"ryd", @"shorts dislike failed %@", error); };
    SEL request = NSSelectorFromString(
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:responseBlock:errorBlock:");
    ((void (*)(id, SEL, int, id, id, id, id, id, id))objc_msgSend)(service, request, status, target, nil, nil, nil,
                                                                  response, failure);
}

static void DNYTLikeRequest(id receiver, SEL selector, int status, id target, id tracking, id queue, id params,
                              id response, id error) {
    DNYTLikeService = receiver;
    ((void (*)(id, SEL, int, id, id, id, id, id, id))OriginalLikeRequest)(receiver, selector, status, target, tracking,
                                                                         queue, params, response, error);
}

static void DNYTLikeRequestDispatch(id receiver, SEL selector, int status, id target, id tracking, id queue,
                                      id params, int dispatch, id response, id error) {
    DNYTLikeRequested(receiver, status, target);
    ((void (*)(id, SEL, int, id, id, id, id, int, id, id))OriginalLikeRequestDispatch)(
        receiver, selector, status, target, tracking, queue, params, dispatch, response, error);
}

void DNYTInstallReturnDislikeHooks(void) {
    DNYTShortsRefreshFlag();
    [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil
                                                     queue:nil usingBlock:^(__unused NSNotification *note) {
        DNYTShortsRefreshFlag();
    }];
    DNYTInstallInstanceHook(@"YTLikeServiceImpl", @"initWithAccountID:",
                              (IMP)DNYTLikeServiceInit, &OriginalLikeServiceInit);
    DNYTInstallInstanceHook(@"YTLikeServiceImpl",
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:responseBlock:errorBlock:",
        (IMP)DNYTLikeRequest, &OriginalLikeRequest);
    DNYTInstallInstanceHook(@"YTLikeServiceImpl",
        @"makeRequestWithStatus:target:clickTrackingParams:queueContextParams:requestParams:requestDispatchType:responseBlock:errorBlock:",
        (IMP)DNYTLikeRequestDispatch, &OriginalLikeRequestDispatch);
    DNYTInstallInstanceHook(@"YTRollingNumberNode", @"updateRollingNumberView",
                              (IMP)DNYTRollingUpdate, &OriginalRollingUpdate);
    DNYTInstallInstanceHook(@"YTRollingNumberNode", @"prepareInitialRollingNumberView",
                              (IMP)DNYTRollingPrepare, &OriginalRollingPrepare);
    DNYTInstallInstanceHook(@"YTRollingNumberNode", @"layout",
                              (IMP)DNYTRollingLayout, &OriginalRollingLayout);
    DNYTInstallInstanceHook(@"YTRollingNumberNode", @"calculateSizeThatFits:",
                              (IMP)DNYTRollingSize, &OriginalRollingSize);
    DNYTInstallInstanceHook(@"ASDisplayNode", @"addYogaChild:",
                              (IMP)DNYTNodeAddYogaChild, &OriginalNodeAddYogaChild);
    DNYTInstallInstanceHook(@"ASDisplayNode", @"insertYogaChild:atIndex:",
                              (IMP)DNYTNodeInsertYogaChild, &OriginalNodeInsertYogaChild);
    DNYTInstallInstanceHook(@"ASDisplayNode", @"setYogaChildren:",
                              (IMP)DNYTNodeSetYogaChildren, &OriginalNodeSetYogaChildren);
}
