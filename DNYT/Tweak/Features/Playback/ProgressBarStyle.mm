#import "../Downloads/DownloadLog.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString * const DNYTProgressStyleKey = @"DNYT.Preference.Progress.Style";
static NSString * const DNYTProgressMainColorKey = @"DNYT.Preference.Progress.MainColor";
static NSString * const DNYTProgressGradientColorKey = @"DNYT.Preference.Progress.HighlightColor";
static NSString * const DNYTProgressScrubberColorKey = @"DNYT.Preference.Progress.ScrubberColor";

static IMP OriginalDecorationViewColor;
static IMP OriginalDecorationControllerColor;
static IMP OriginalContainerQuietColor;
static IMP OriginalScrubberDotColorV1;
static IMP OriginalScrubberDotColorV2;
static IMP OriginalSetScrubberDotColor;
static IMP OriginalSetScrubberDotColorV1;
static IMP OriginalSetScrubberDotColorV2;

static UIColor *DNYTProgressColorFromHex(NSString *hex, UIColor *fallback) {
    if (![hex isKindOfClass:NSString.class]) return fallback;
    NSString *value = [[hex stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet]
        stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (value.length != 6) return fallback;
    unsigned int rgb = 0;
    if (![[NSScanner scannerWithString:value] scanHexInt:&rgb]) return fallback;
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

static NSInteger DNYTStyleCache = -1;
static NSMutableDictionary<NSString *, UIColor *> *DNYTPatternCache = nil;
static NSMutableDictionary<NSString *, UIImage *> *DNYTStripCache = nil;
static NSMutableDictionary<NSString *, UIColor *> *DNYTColorCache = nil;
static NSUInteger DNYTProgressGeneration = 0;
static NSUInteger DNYTCachedGeneration = NSUIntegerMax;

static void DNYTRelayoutBars(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 14) return;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"PlayerBar"] ||
        [name containsString:@"MiniplayerProgressBar"] ||
        [name isEqualToString:@"YTBrandGradientView"] ||
        [name isEqualToString:@"YTGridVideoCell"]) {
        [view setNeedsLayout];
        [view setNeedsDisplay];
    }
    for (UIView *subview in view.subviews) {
        DNYTRelayoutBars(subview, depth + 1);
    }
}

static void DNYTProgressSyncGeneration(void) {
    static dispatch_once_t observerToken;
    dispatch_once(&observerToken, ^{
        [NSNotificationCenter.defaultCenter
            addObserverForName:DNYTPreferencesDidChangeNotification
                        object:nil
                         queue:NSOperationQueue.mainQueue
                    usingBlock:^(NSNotification *note) {
            NSString *key = note.userInfo[@"key"];
            if (![key hasPrefix:@"DNYT.Preference.Progress."]) return;
            DNYTProgressGeneration++;
            for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
                if (![scene isKindOfClass:UIWindowScene.class]) continue;
                for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                    DNYTRelayoutBars(window, 0);
                }
            }
        }];
    });
    if (DNYTCachedGeneration == DNYTProgressGeneration) return;
    DNYTCachedGeneration = DNYTProgressGeneration;
    DNYTStyleCache = -1;
    DNYTColorCache = nil;
    DNYTPatternCache = nil;
    DNYTStripCache = nil;
}

static NSInteger DNYTProgressStyle(void) {
    DNYTProgressSyncGeneration();
    if (DNYTStyleCache >= 0) return DNYTStyleCache;
    id value = DNYTPreferenceObject(DNYTProgressStyleKey);
    DNYTStyleCache =
        [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
    return DNYTStyleCache;
}

static UIColor *DNYTStoredColor(NSString *key, UIColor *fallback) {
    DNYTProgressSyncGeneration();
    UIColor *hit = DNYTColorCache[key];
    if (hit != nil) return hit;
    UIColor *value = DNYTProgressColorFromHex(DNYTPreferenceObject(key), fallback);
    if (DNYTColorCache == nil) DNYTColorCache = [NSMutableDictionary dictionary];
    if (value != nil) DNYTColorCache[key] = value;
    return value;
}

static UIColor *DNYTMainColor(void) {
    return DNYTStoredColor(DNYTProgressMainColorKey, UIColor.systemRedColor);
}

static UIColor *DNYTPlayedColor(void) {
    UIColor *main = DNYTMainColor();
    if (DNYTProgressStyle() != 2) return main;
    UIColor *highlight = DNYTStoredColor(DNYTProgressGradientColorKey, main);
    static UIImage *cached = nil;
    static NSString *cachedKey = nil;
    NSString *key = [NSString stringWithFormat:@"%@|%@", main, highlight];
    if (cached == nil || ![key isEqualToString:cachedKey]) {
        CGSize size = CGSizeMake(CGRectGetWidth(UIScreen.mainScreen.bounds), 6.0);
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc] initWithSize:size];
        cached = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
            NSArray *colors = @[(id)main.CGColor, (id)highlight.CGColor];
            CGFloat locations[] = {0.0, 1.0};
            CGGradientRef gradient = CGGradientCreateWithColors(
                space, (__bridge CFArrayRef)colors, locations);
            CGContextDrawLinearGradient(context.CGContext, gradient,
                                        CGPointZero, CGPointMake(size.width, 0.0), 0);
            CGGradientRelease(gradient);
            CGColorSpaceRelease(space);
        }];
        cachedKey = key;
    }
    return [UIColor colorWithPatternImage:cached];
}

static UIImage *DNYTGradientStrip(CGFloat width, CGFloat height) {
    UIColor *main = DNYTMainColor();
    UIColor *highlight = DNYTStoredColor(DNYTProgressGradientColorKey, main);
    NSString *stripKey = [NSString stringWithFormat:@"%.0f|%.0f|%@|%@",
                          width, height, main, highlight];
    UIImage *cachedStrip = DNYTStripCache[stripKey];
    if (cachedStrip != nil) return cachedStrip;
    CGSize size = CGSizeMake(MAX(width, 1.0), MAX(height, 1.0));
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *strip = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)main.CGColor, (id)highlight.CGColor];
        CGFloat locations[] = {0.0, 1.0};
        CGGradientRef gradient = CGGradientCreateWithColors(
            space, (__bridge CFArrayRef)colors, locations);
        CGContextDrawLinearGradient(context.CGContext, gradient,
                                    CGPointZero, CGPointMake(size.width, 0.0), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
    }];
    if (DNYTStripCache == nil) DNYTStripCache = [NSMutableDictionary dictionary];
    if (DNYTStripCache.count > 24) [DNYTStripCache removeAllObjects];
    DNYTStripCache[stripKey] = strip;
    return strip;
}

UIImage *DNYTProgressFillImage(CGFloat width, CGFloat height) {
    if (!isfinite(width) || width <= 0.0) width = 1.0;
    if (!isfinite(height) || height <= 0.0) height = 1.0;
    CGSize size = CGSizeMake(MAX(width, 1.0), MAX(height, 1.0));
    NSInteger style = DNYTProgressStyle();
    UIColor *start = nil;
    UIColor *end = nil;
    if (style == 1) {
        start = DNYTMainColor();
        end = start;
    } else if (style == 2) {
        start = DNYTMainColor();
        end = DNYTStoredColor(DNYTProgressGradientColorKey, start);
    } else {
        start = [UIColor colorWithRed:1.0 green:0.0 blue:0.0 alpha:1.0];
        end = [UIColor colorWithRed:1.0 green:0.29 blue:0.16 alpha:1.0];
    }
    NSString *key = [NSString stringWithFormat:@"fill|%.0f|%.0f|%ld|%@|%@",
                     size.width, size.height, (long)style, start, end];
    UIImage *cached = DNYTStripCache[key];
    if (cached != nil) return cached;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *image = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)start.CGColor, (id)end.CGColor];
        CGFloat locations[] = {0.0, 1.0};
        CGGradientRef gradient = CGGradientCreateWithColors(
            space, (__bridge CFArrayRef)colors, locations);
        CGContextDrawLinearGradient(context.CGContext, gradient, CGPointZero,
                                    CGPointMake(size.width, 0.0), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
    }];
    if (DNYTStripCache == nil) DNYTStripCache = [NSMutableDictionary dictionary];
    if (DNYTStripCache.count > 40) [DNYTStripCache removeAllObjects];
    DNYTStripCache[key] = image;
    return image;
}

static UIView *DNYTBarAncestor(UIView *view) {
    UIView *node = view;
    while (node != nil) {
        NSString *name = NSStringFromClass(node.class);
        if ([name isEqualToString:@"YTModularPlayerBarView"] ||
            [name isEqualToString:@"YTInlinePlayerBarContainerView"]) {
            return node;
        }
        node = node.superview;
    }
    return view.superview ?: view;
}

static UIColor *DNYTPlayedColorForView(id receiver) {
    if (DNYTProgressStyle() != 2) return DNYTMainColor();
    if (![receiver isKindOfClass:UIView.class]) return DNYTPlayedColor();
    UIView *view = (UIView *)receiver;
    UIView *bar = DNYTBarAncestor(view);
    CGFloat barWidth = CGRectGetWidth(bar.bounds);
    CGFloat viewWidth = CGRectGetWidth(view.bounds);
    CGFloat height = MAX(CGRectGetHeight(view.bounds), 2.0);
    if (barWidth < 2.0 || viewWidth < 1.0) return DNYTPlayedColor();
    CGRect inBar = [view convertRect:view.bounds toView:bar];
    CGFloat offset = CGRectGetMinX(inBar);
    if (offset < 0.0) offset = 0.0;
    if (barWidth - offset < viewWidth) barWidth = offset + viewWidth;

    NSString *patternKey = [NSString stringWithFormat:@"%.0f|%.0f|%.0f|%.0f",
                            offset, viewWidth, height, barWidth];
    UIColor *cachedPattern = DNYTPatternCache[patternKey];
    if (cachedPattern != nil) return cachedPattern;
    CGFloat scale = UIScreen.mainScreen.scale;
    UIImage *full = DNYTGradientStrip(barWidth, height);
    CGRect crop = CGRectMake(offset * scale, 0.0,
                             viewWidth * scale, height * scale);
    CGImageRef slice = CGImageCreateWithImageInRect(full.CGImage, crop);
    if (slice == NULL) return DNYTPlayedColor();
    UIImage *tile = [UIImage imageWithCGImage:slice
                                        scale:scale
                                  orientation:UIImageOrientationUp];
    CGImageRelease(slice);
    UIColor *pattern = [UIColor colorWithPatternImage:tile];
    if (DNYTPatternCache == nil) DNYTPatternCache = [NSMutableDictionary dictionary];
    if (DNYTPatternCache.count > 96) [DNYTPatternCache removeAllObjects];
    DNYTPatternCache[patternKey] = pattern;
    return pattern;
}

static UIColor *DNYTScrubberColor(void) {
    return DNYTStoredColor(DNYTProgressScrubberColorKey, DNYTMainColor());
}

UIColor *DNYTProgressScrubberTint(void) {
    UIColor *tint = DNYTProgressStyle() != 0 ? DNYTScrubberColor()
        : [UIColor colorWithRed:1.0 green:0.0 blue:0.0 alpha:1.0];
    static NSString *logged;
    NSString *state = [NSString stringWithFormat:@"style=%ld main=%@ highlight=%@ scrubber=%@",
                       (long)DNYTProgressStyle(), DNYTPreferenceObject(DNYTProgressMainColorKey),
                       DNYTPreferenceObject(DNYTProgressGradientColorKey),
                       DNYTPreferenceObject(DNYTProgressScrubberColorKey)];
    if (![state isEqualToString:logged]) {
        logged = state;
    }
    return tint;
}


static id DNYTDecorationViewColor(id receiver, SEL selector) {
    if (DNYTProgressStyle() != 0) return DNYTPlayedColorForView(receiver);
    return OriginalDecorationViewColor == NULL ? nil :
        ((id (*)(id, SEL))OriginalDecorationViewColor)(receiver, selector);
}

static id DNYTDecorationControllerColor(id receiver, SEL selector) {
    if (DNYTProgressStyle() != 0) return DNYTPlayedColor();
    return OriginalDecorationControllerColor == NULL ? nil :
        ((id (*)(id, SEL))OriginalDecorationControllerColor)(receiver, selector);
}

static id DNYTContainerQuietColor(id receiver, SEL selector) {
    if (DNYTProgressStyle() != 0) return DNYTPlayedColor();
    return OriginalContainerQuietColor == NULL ? nil :
        ((id (*)(id, SEL))OriginalContainerQuietColor)(receiver, selector);
}


static id DNYTDotColorV1(id receiver, SEL selector) {
    if (DNYTProgressStyle() != 0) return DNYTScrubberColor();
    return OriginalScrubberDotColorV1 == NULL ? nil :
        ((id (*)(id, SEL))OriginalScrubberDotColorV1)(receiver, selector);
}

static id DNYTDotColorV2(id receiver, SEL selector) {
    if (DNYTProgressStyle() != 0) return DNYTScrubberColor();
    return OriginalScrubberDotColorV2 == NULL ? nil :
        ((id (*)(id, SEL))OriginalScrubberDotColorV2)(receiver, selector);
}

static void DNYTSetDotColor(id receiver, SEL selector, id color) {
    id replacement = DNYTProgressStyle() != 0 ? DNYTScrubberColor() : color;
    if (OriginalSetScrubberDotColor != NULL) {
        ((void (*)(id, SEL, id))OriginalSetScrubberDotColor)(receiver, selector, replacement);
    }
}

static void DNYTSetDotColorV1(id receiver, SEL selector, id color) {
    id replacement = DNYTProgressStyle() != 0 ? DNYTScrubberColor() : color;
    if (OriginalSetScrubberDotColorV1 != NULL) {
        ((void (*)(id, SEL, id))OriginalSetScrubberDotColorV1)(receiver, selector, replacement);
    }
}

static void DNYTSetDotColorV2(id receiver, SEL selector, id color) {
    id replacement = DNYTProgressStyle() != 0 ? DNYTScrubberColor() : color;
    if (OriginalSetScrubberDotColorV2 != NULL) {
        ((void (*)(id, SEL, id))OriginalSetScrubberDotColorV2)(receiver, selector, replacement);
    }
}

static IMP OriginalModularBarLayout;
static IMP OriginalDrawProgressRectWithColor;
static IMP OriginalDecorationDrawRect;
static IMP OriginalDrawProgressRect;
static IMP OriginalDrawRectDecorationProgress;
static IMP OriginalDrawRectDecoration;
static IMP OriginalSegmentedLayout;

static UIImage *DNYTThumbBarImage(CGFloat width, CGFloat height,
                                    CGFloat trackWidth);

static BOOL DNYTColorIsYouTubeRed(CGColorRef color) {
    if (color == NULL) return NO;
    const CGFloat *components = CGColorGetComponents(color);
    if (components == NULL || CGColorGetNumberOfComponents(color) < 3) return NO;
    return components[0] > 0.6 && components[1] < 0.4 && components[2] < 0.4;
}

static void DNYTApplyLayerFill(CALayer *layer, UIColor *colour,
                                 CGFloat width, CGFloat height) {
    if (colour == nil) return;
    CGColorRef reference = colour.CGColor;
    if (CGColorGetPattern(reference) == NULL) {
        layer.backgroundColor = reference;
        return;
    }
    CGFloat track = CGRectGetWidth(layer.superlayer.bounds);
    if (track < width) track = width;
    UIImage *fill = DNYTThumbBarImage(width, height, track);
    layer.backgroundColor = DNYTMainColor().CGColor;
    if (fill.CGImage != NULL) {
        layer.contents = (__bridge id)fill.CGImage;
        layer.contentsScale = fill.scale;
        layer.contentsGravity = kCAGravityResize;
    }
}

static void DNYTPaintLayers(CALayer *layer, UIColor *played, UIColor *dot,
                              NSUInteger depth) {
    if (layer == nil || depth > 7) return;
    CGRect bounds = layer.bounds;
    CGFloat width = CGRectGetWidth(bounds);
    CGFloat height = CGRectGetHeight(bounds);
    if (width > 0.0 && height > 0.0 && DNYTColorIsYouTubeRed(layer.backgroundColor)) {
        DNYTApplyLayerFill(layer, (width <= height + 2.0) ? dot : played,
                             width, height);
    }
    for (CALayer *sublayer in layer.sublayers) {
        DNYTPaintLayers(sublayer, played, dot, depth + 1);
    }
}

static void DNYTModularBarLayout(UIView *receiver, SEL selector) {
    if (OriginalModularBarLayout != NULL) {
        ((void (*)(id, SEL))OriginalModularBarLayout)(receiver, selector);
    }
    // Remove Progress Bar in Shorts. Shorts' bar sits on the tab bar, the
    // only place a player bar is attached to it.
    if (DNYTFeatureEnabled(@"DNYT.Preference.Shorts.ProgressHidden")) {
        for (UIView *node = receiver.superview; node != nil; node = node.superview) {
            if (DNYTIsPivotBarView(node)) {
                receiver.hidden = YES;
                return;
            }
        }
    }
    if (DNYTProgressStyle() == 0) return;
    DNYTPaintLayers(receiver.layer, DNYTPlayedColor(), DNYTScrubberColor(), 0);
    UIView *node = receiver;
    while (node != nil) {
        if ([NSStringFromClass(node.class)
                isEqualToString:@"YTInlinePlayerBarContainerView"]) {
            SEL setter = NSSelectorFromString(@"setPlayedProgressBarColor:");
            if ([node respondsToSelector:setter]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, setter, DNYTPlayedColor());
            }
            DNYTPaintLayers(node.layer, DNYTPlayedColor(), DNYTScrubberColor(), 0);
            break;
        }
        node = node.superview;
    }
}

static BOOL DNYTDrawGradientInRect(id receiver, CGRect rect) {
    if (DNYTProgressStyle() != 2) return NO;
    CGContextRef context = UIGraphicsGetCurrentContext();
    if (context == NULL || ![receiver isKindOfClass:UIView.class]) return NO;
    CGFloat height = CGRectGetHeight(rect);
    if (height < 0.5 || CGRectGetWidth(rect) < 0.5) return NO;

    UIView *view = (UIView *)receiver;
    UIView *bar = DNYTBarAncestor(view);
    CGFloat track = CGRectGetWidth(bar.bounds);
    CGFloat own = CGRectGetWidth(view.bounds);
    if (track < own) track = own;
    if (track < 2.0) return NO;

    CGRect inBar = [view convertRect:view.bounds toView:bar];
    CGFloat offset = CGRectGetMinX(inBar);
    if (offset < 0.0 || offset > track) offset = 0.0;

    UIImage *strip = DNYTGradientStrip(track, height);
    if (strip == nil) return NO;

    CGContextSaveGState(context);
    CGContextClipToRect(context, rect);
    [strip drawInRect:CGRectMake(-offset, CGRectGetMinY(rect), track, height)];
    CGContextRestoreGState(context);
    return YES;
}

static void DNYTDrawProgressRectWithColor(id receiver, SEL selector,
                                            CGRect rect, id color) {
    if (DNYTDrawGradientInRect(receiver, rect)) return;
    id replacement = DNYTProgressStyle() != 0 ? DNYTMainColor() : color;
    if (OriginalDrawProgressRectWithColor != NULL) {
        ((void (*)(id, SEL, CGRect, id))OriginalDrawProgressRectWithColor)(
            receiver, selector, rect, replacement);
    }
}

static void DNYTForceBarColor(id receiver) {
    if (DNYTProgressStyle() == 0) return;
    SEL setter = NSSelectorFromString(@"setPlayedProgressBarColor:");
    if (![receiver respondsToSelector:setter]) return;
    UIColor *colour = DNYTPlayedColorForView(receiver);
    if (CGColorGetPattern(colour.CGColor) != NULL) {
        colour = DNYTMainColor();
    }
    ((void (*)(id, SEL, id))objc_msgSend)(receiver, setter, colour);
}

static void DNYTDecorationDrawRect(id receiver, SEL selector, CGRect rect) {
    DNYTForceBarColor(receiver);
    if (OriginalDecorationDrawRect != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalDecorationDrawRect)(receiver, selector, rect);
    }
}

static void DNYTRecolorSegments(id receiver) {
    if (DNYTProgressStyle() == 0) return;
    if (![receiver isKindOfClass:UIView.class]) return;
    DNYTPaintLayers(((UIView *)receiver).layer,
                      DNYTPlayedColor(), DNYTScrubberColor(), 0);
    SEL segments = NSSelectorFromString(@"segmentViews");
    if (![receiver respondsToSelector:segments]) return;
    NSArray *views = ((id (*)(id, SEL))objc_msgSend)(receiver, segments);
    if (![views isKindOfClass:NSArray.class]) return;
    for (id view in views) {
        if ([view isKindOfClass:UIView.class]) {
            DNYTPaintLayers(((UIView *)view).layer,
                              DNYTPlayedColor(), DNYTScrubberColor(), 0);
        }
    }
}


static void DNYTSegmentedLayout(id receiver, SEL selector) {
    if (OriginalSegmentedLayout != NULL) {
        ((void (*)(id, SEL))OriginalSegmentedLayout)(receiver, selector);
    }
    DNYTRecolorSegments(receiver);
}


static void DNYTDrawProgressRect(id receiver, SEL selector, CGRect rect) {
    if (DNYTDrawGradientInRect(receiver, rect)) return;
    DNYTForceBarColor(receiver);
    if (OriginalDrawProgressRect != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalDrawProgressRect)(receiver, selector, rect);
    }
}

static void DNYTDrawRectDecorationProgress(id receiver, SEL selector, CGRect rect) {
    DNYTForceBarColor(receiver);
    if (OriginalDrawRectDecorationProgress != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalDrawRectDecorationProgress)(
            receiver, selector, rect);
    }
}

static void DNYTDrawRectDecoration(id receiver, SEL selector, CGRect rect) {
    DNYTForceBarColor(receiver);
    if (OriginalDrawRectDecoration != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalDrawRectDecoration)(receiver, selector, rect);
    }
}

static UIView *DNYTFindProgressView(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 4) return nil;
    if ([NSStringFromClass(view.class) isEqualToString:@"YTProgressView"]) return view;
    for (UIView *subview in view.subviews) {
        UIView *found = DNYTFindProgressView(subview, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

void DNYTApplyProgressStyleToBar(UIView *bar) {
    if (DNYTProgressStyle() == 0 || ![bar isKindOfClass:UIView.class]) return;
    UIView *progress = DNYTFindProgressView(bar, 0);
    if (progress == nil) return;

    SEL brand = NSSelectorFromString(@"setBrandGradientEnabled:");
    if ([progress respondsToSelector:brand]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(progress, brand, NO);
    }

    UIColor *color = DNYTMainColor();
    CGFloat width = CGRectGetWidth(bar.bounds);
    CGFloat height = MAX(CGRectGetHeight(progress.bounds), 2.0);
    if (DNYTProgressStyle() == 2 && width > 2.0) {
        color = [UIColor colorWithPatternImage:DNYTGradientStrip(width, height)];
    }
    SEL setter = NSSelectorFromString(@"setProgressBarColor:");
    if ([progress respondsToSelector:setter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(progress, setter, color);
    }
    DNYTPaintLayers(progress.layer, color, DNYTScrubberColor(), 0);
}

static IMP OriginalThumbBarLayout;
static IMP OriginalThumbContainerLayout;
static const void *DNYTThumbBarFillAssociation = &DNYTThumbBarFillAssociation;
static const void *DNYTThumbBarGenerationAssociation =
    &DNYTThumbBarGenerationAssociation;

static const void *DNYTThumbGeneratedAssociation =
    &DNYTThumbGeneratedAssociation;
static const void *DNYTBarTouchedAssociation = &DNYTBarTouchedAssociation;

static CGFloat DNYTThumbTrackWidth(id node, CGFloat fillWidth,
                                     CGFloat fillHeight) {
    CGFloat track = fillWidth;
    SEL supernode = NSSelectorFromString(@"supernode");
    id parent = node;
    for (NSUInteger depth = 0; depth < 4; depth++) {
        if (![parent respondsToSelector:supernode]) break;
        parent = ((id (*)(id, SEL))objc_msgSend)(parent, supernode);
        if (parent == nil) break;
        CGRect bounds = ((CGRect (*)(id, SEL))objc_msgSend)(
            parent, NSSelectorFromString(@"bounds"));
        if (fabs(CGRectGetHeight(bounds) - fillHeight) > 1.5) continue;
        if (CGRectGetWidth(bounds) > track) track = CGRectGetWidth(bounds);
    }
    return track;
}

static UIImage *DNYTThumbBarImage(CGFloat width, CGFloat height,
                                    CGFloat trackWidth) {
    if (DNYTProgressStyle() == 2) {
        if (trackWidth <= width + 1.0) return DNYTGradientStrip(width, height);
        NSString *sliceKey = [NSString stringWithFormat:@"thumb|%.0f|%.0f|%.0f|%@|%@",
                              width, height, trackWidth, DNYTMainColor(),
                              DNYTStoredColor(DNYTProgressGradientColorKey,
                                                DNYTMainColor())];
        UIImage *cachedSlice = DNYTStripCache[sliceKey];
        if (cachedSlice != nil) return cachedSlice;
        UIImage *full = DNYTGradientStrip(trackWidth, height);
        CGFloat scale = full.scale;
        CGImageRef cropped = CGImageCreateWithImageInRect(
            full.CGImage, CGRectMake(0.0, 0.0, width * scale, height * scale));
        if (cropped == NULL) return DNYTGradientStrip(width, height);
        UIImage *slice = [UIImage imageWithCGImage:cropped
                                             scale:scale
                                       orientation:UIImageOrientationUp];
        CGImageRelease(cropped);
        if (DNYTStripCache == nil) DNYTStripCache = [NSMutableDictionary dictionary];
        if (DNYTStripCache.count > 24) [DNYTStripCache removeAllObjects];
        objc_setAssociatedObject(slice, DNYTThumbGeneratedAssociation, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        DNYTStripCache[sliceKey] = slice;
        return slice;
    }
    UIColor *main = DNYTMainColor();
    NSString *key = [NSString stringWithFormat:@"solid|%.0f|%.0f|%@",
                     width, height, main];
    UIImage *cached = DNYTStripCache[key];
    if (cached != nil) return cached;
    CGSize size = CGSizeMake(MAX(width, 1.0), MAX(height, 1.0));
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *image = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {
        [main setFill];
        CGRect rect = CGRectMake(0.0, 0.0, size.width, size.height);
        [[UIBezierPath bezierPathWithRoundedRect:rect
                                    cornerRadius:size.height / 2.0] fill];
        (void)context;
    }];
    if (DNYTStripCache == nil) DNYTStripCache = [NSMutableDictionary dictionary];
    if (DNYTStripCache.count > 24) [DNYTStripCache removeAllObjects];
    objc_setAssociatedObject(image, DNYTThumbGeneratedAssociation, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTStripCache[key] = image;
    return image;
}

static void DNYTThumbBarApply(id node) {
    if (DNYTProgressStyle() == 0) return;

    CGRect bounds = ((CGRect (*)(id, SEL))objc_msgSend)(
        node, NSSelectorFromString(@"bounds"));
    CGFloat width = CGRectGetWidth(bounds);
    CGFloat height = CGRectGetHeight(bounds);

    NSString *name = NSStringFromClass([node class]);
    SEL imageGetter = NSSelectorFromString(@"image");
    SEL imageSetter = NSSelectorFromString(@"setImage:");
    UIImage *current = [node respondsToSelector:imageGetter]
        ? ((id (*)(id, SEL))objc_msgSend)(node, imageGetter) : nil;

    if (height < 1.0 || height > 4.0 || width < 8.0) return;
    if (![name isEqualToString:@"ELMImageNode"]) return;
    if (![node respondsToSelector:imageSetter]) return;
    if (current == nil) return;

    BOOL ours = objc_getAssociatedObject(
        current, DNYTThumbGeneratedAssociation) != nil;
    NSNumber *appliedWidth = objc_getAssociatedObject(
        node, DNYTThumbBarFillAssociation);
    NSNumber *applied = objc_getAssociatedObject(
        node, DNYTThumbBarGenerationAssociation);
    if (ours && applied != nil &&
        applied.unsignedIntegerValue == DNYTProgressGeneration &&
        appliedWidth != nil &&
        fabs(appliedWidth.doubleValue - width) < 1.0) return;

    UIImage *replacement = DNYTThumbBarImage(
        width, height, DNYTThumbTrackWidth(node, width, height));
    if (current == replacement) return;

    SEL modifier = NSSelectorFromString(@"imageModificationBlock");
    SEL setModifier = NSSelectorFromString(@"setImageModificationBlock:");
    BOOL hadModifier = NO;
    if ([node respondsToSelector:modifier]) {
        hadModifier = ((id (*)(id, SEL))objc_msgSend)(node, modifier) != nil;
    }
    if (hadModifier && [node respondsToSelector:setModifier]) {
        ((void (*)(id, SEL, id))objc_msgSend)(node, setModifier, nil);
    }
    SEL setTint = NSSelectorFromString(@"setTintColor:");
    if ([node respondsToSelector:NSSelectorFromString(@"tintColor")] &&
        [node respondsToSelector:setTint]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            node, setTint, DNYTProgressStyle() == 2
                ? DNYTStoredColor(DNYTProgressGradientColorKey,
                                    DNYTMainColor())
                : DNYTMainColor());
    }

    ((void (*)(id, SEL, id))objc_msgSend)(node, imageSetter, replacement);
    SEL redisplay = NSSelectorFromString(@"setNeedsDisplay");
    if ([node respondsToSelector:redisplay]) {
        __weak id weakNode = node;
        dispatch_async(dispatch_get_main_queue(), ^{
            id strongNode = weakNode;
            if (strongNode == nil) return;
            UIImage *shown = ((id (*)(id, SEL))objc_msgSend)(
                strongNode, NSSelectorFromString(@"image"));
            if (objc_getAssociatedObject(
                    shown, DNYTThumbGeneratedAssociation) == nil) return;
            ((void (*)(id, SEL))objc_msgSend)(strongNode, redisplay);
        });
    }
    objc_setAssociatedObject(node, DNYTThumbBarFillAssociation, @(width),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(node, DNYTThumbBarGenerationAssociation,
                             @(DNYTProgressGeneration),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

}

static void DNYTThumbBarLayout(id node, SEL selector) {
    if (OriginalThumbBarLayout != NULL) {
        ((void (*)(id, SEL))OriginalThumbBarLayout)(node, selector);
    }
    DNYTThumbBarApply(node);
}

static IMP OriginalThumbVisible;
static IMP OriginalThumbDisplayWillStart;

static void DNYTThumbDisplayWillStart(id node, SEL selector) {
    if (OriginalThumbDisplayWillStart != NULL) {
        ((void (*)(id, SEL))OriginalThumbDisplayWillStart)(node, selector);
    }
    DNYTThumbBarApply(node);
}

static void DNYTThumbDidEnterVisible(id node, SEL selector) {
    if (OriginalThumbVisible != NULL) {
        ((void (*)(id, SEL))OriginalThumbVisible)(node, selector);
    }
    DNYTThumbBarApply(node);
}

static void DNYTThumbContainerLayout(id node, SEL selector) {
    if (OriginalThumbContainerLayout != NULL) {
        ((void (*)(id, SEL))OriginalThumbContainerLayout)(node, selector);
    }
    DNYTThumbBarApply(node);
}

static IMP OriginalInlineScrubberLayout;
static IMP OriginalInlinePostScrubberLayout;

static void DNYTTintInlineSliders(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 4) return;
    if ([view isKindOfClass:UISlider.class]) {
        UISlider *slider = (UISlider *)view;
        UIColor *dot = DNYTScrubberColor();
        UIImage *thumb = [slider thumbImageForState:UIControlStateNormal];
        if (thumb == nil) {
            if (CGColorGetPattern(dot.CGColor) == NULL) slider.thumbTintColor = dot;
        } else {
            if (thumb.renderingMode != UIImageRenderingModeAlwaysTemplate) {
                [slider setThumbImage:
                    [thumb imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]
                             forState:UIControlStateNormal];
            }
            slider.tintColor = dot;
        }
        UIColor *played = DNYTMainColor();
        if (CGColorGetPattern(played.CGColor) == NULL) {
            slider.minimumTrackTintColor = played;
        }
    }
    for (UIView *subview in view.subviews) {
        DNYTTintInlineSliders(subview, depth + 1);
    }
}

void DNYTSponsorMarkInlineScrubber(UIView *bar);

static void DNYTInlineScrubberLayout(UIView *receiver, SEL selector) {
    if (OriginalInlineScrubberLayout != NULL) {
        ((void (*)(id, SEL))OriginalInlineScrubberLayout)(receiver, selector);
    }
    DNYTSponsorMarkInlineScrubber(receiver);
    if (DNYTProgressStyle() == 0) return;
    DNYTTintInlineSliders(receiver, 0);
}

static void DNYTInlinePostScrubberLayout(UIView *receiver, SEL selector) {
    if (OriginalInlinePostScrubberLayout != NULL) {
        ((void (*)(id, SEL))OriginalInlinePostScrubberLayout)(receiver, selector);
    }
    if (DNYTProgressStyle() == 0) return;
    DNYTTintInlineSliders(receiver, 0);
}

static NSUInteger DNYTInstallProgressHookSet(void) {
    NSUInteger landed = 0;
    struct { const char *cls; const char *sel; IMP replacement; IMP *storage; } entries[] = {
        {"YTPlayerBarProgressDecorationView", "playedProgressBarColor",
         (IMP)DNYTDecorationViewColor, &OriginalDecorationViewColor},
        {"YTPlayerBarProgressDecorationController", "playedProgressBarColor",
         (IMP)DNYTDecorationControllerColor, &OriginalDecorationControllerColor},
        {"YTInlinePlayerBarContainerView", "quietProgressBarColor",
         (IMP)DNYTContainerQuietColor, &OriginalContainerQuietColor},
        {"YTPlayerBarScrubberDotDecorationViewV1", "scrubberDotColor",
         (IMP)DNYTDotColorV1, &OriginalScrubberDotColorV1},
        {"YTPlayerBarScrubberDotDecorationViewV2", "scrubberDotColor",
         (IMP)DNYTDotColorV2, &OriginalScrubberDotColorV2},
        {"YTPlayerBarScrubberDotDecorationView", "setScrubberDotColor:",
         (IMP)DNYTSetDotColor, &OriginalSetScrubberDotColor},
        {"YTPlayerBarScrubberDotDecorationViewV1", "setScrubberDotColor:",
         (IMP)DNYTSetDotColorV1, &OriginalSetScrubberDotColorV1},
        {"YTPlayerBarScrubberDotDecorationViewV2", "setScrubberDotColor:",
         (IMP)DNYTSetDotColorV2, &OriginalSetScrubberDotColorV2},
        {"YTModularPlayerBarView", "layoutSubviews",
         (IMP)DNYTModularBarLayout, &OriginalModularBarLayout},
        {"YTPlayerBarProgressDecorationView", "drawProgressRect:withColor:",
         (IMP)DNYTDrawProgressRectWithColor, &OriginalDrawProgressRectWithColor},
        {"YTPlayerBarProgressDecorationView", "drawRect:",
         (IMP)DNYTDecorationDrawRect, &OriginalDecorationDrawRect},
        {"YTPlayerBarScrubberDotDecorationViewV1", "layoutSubviews",
         (IMP)DNYTSegmentedLayout, &OriginalSegmentedLayout},
        {"YTPlayerBarProgressDecorationView", "drawProgressRect:",
         (IMP)DNYTDrawProgressRect, &OriginalDrawProgressRect},
        {"YTPlayerBarProgressDecorationView", "drawRectangleDecorationWithProgress:",
         (IMP)DNYTDrawRectDecorationProgress, &OriginalDrawRectDecorationProgress},
        {"YTPlayerBarProgressDecorationView", "drawRectangleDecoration:",
         (IMP)DNYTDrawRectDecoration, &OriginalDrawRectDecoration},
        {"YTInlineMutedPlaybackScrubberView", "layoutSubviews",
         (IMP)DNYTInlineScrubberLayout, &OriginalInlineScrubberLayout},
        {"YTInlineMutedPlaybackPostVideoScrubberView", "layoutSubviews",
         (IMP)DNYTInlinePostScrubberLayout, &OriginalInlinePostScrubberLayout}
    };
    for (size_t i = 0; i < sizeof(entries) / sizeof(entries[0]); i++) {
        NSString *cls = @(entries[i].cls);
        NSString *sel = @(entries[i].sel);
        BOOL ok = DNYTInstallInstanceHook(cls, sel, entries[i].replacement,
                                            entries[i].storage);
        if (ok) landed++;
    }
    return landed;
}

static BOOL DNYTCGImageIsRed(CGImageRef bitmap) {
    if (bitmap == NULL) return NO;
    size_t pixelWidth = CGImageGetWidth(bitmap);
    size_t pixelHeight = CGImageGetHeight(bitmap);
    if (pixelWidth == 0 || pixelHeight == 0) return NO;
    unsigned char pixel[4] = {0, 0, 0, 0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(
        pixel, 1, 1, 8, 4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (context == NULL) return NO;
    CGContextDrawImage(context,
                       CGRectMake(-(CGFloat)(pixelWidth / 2),
                                  -(CGFloat)(pixelHeight / 2),
                                  (CGFloat)pixelWidth, (CGFloat)pixelHeight),
                       bitmap);
    CGContextRelease(context);
    return pixel[3] > 100 && pixel[0] > 120 &&
           pixel[1] < 100 && pixel[2] < 100;
}

static BOOL DNYTColourIsRed(CGColorRef colour) {
    if (colour == NULL) return NO;
    size_t count = CGColorGetNumberOfComponents(colour);
    const CGFloat *parts = CGColorGetComponents(colour);
    if (parts == NULL || count < 4) return NO;
    return parts[3] > 0.4 && parts[0] > 0.5 && parts[1] < 0.4 && parts[2] < 0.4;
}

static void DNYTRecolourRedBars(CALayer *layer, NSUInteger depth,
                                  UIView *host, NSString *trail) {
    if (layer == nil || depth > 8) return;
    CGFloat width = CGRectGetWidth(layer.bounds);
    CGFloat height = CGRectGetHeight(layer.bounds);
    if (height >= 1.0 && height <= 6.0 && width >= 6.0) {
        BOOL redBackground = DNYTColourIsRed(layer.backgroundColor);
        CGImageRef drawn = (__bridge CGImageRef)layer.contents;
        BOOL redContents = drawn != NULL &&
            CFGetTypeID(drawn) == CGImageGetTypeID() &&
            DNYTCGImageIsRed(drawn);
        NSNumber *touched = objc_getAssociatedObject(
            layer, DNYTBarTouchedAssociation);
        BOOL stale = touched != nil &&
            touched.unsignedIntegerValue != DNYTProgressGeneration;
        if (redBackground || redContents || stale) {
            CGFloat track = CGRectGetWidth(layer.superlayer.bounds);
            if (track < width) track = width;
            UIImage *fill = DNYTThumbBarImage(width, height, track);
            layer.backgroundColor = DNYTMainColor().CGColor;
            layer.cornerRadius = height / 2.0;
            if (DNYTProgressStyle() == 2 && fill.CGImage != NULL) {
                layer.contents = (__bridge id)fill.CGImage;
                layer.contentsScale = fill.scale;
                layer.contentsGravity = kCAGravityResize;
            } else if (fill.CGImage != NULL && layer.contents != NULL) {
                layer.contents = (__bridge id)fill.CGImage;
                layer.contentsScale = fill.scale;
            }
            if (host != nil && host.layer == layer) {
                host.backgroundColor = DNYTMainColor();
            }
            objc_setAssociatedObject(layer, DNYTBarTouchedAssociation,
                                     @(DNYTProgressGeneration),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    for (CALayer *sublayer in layer.sublayers) {
        DNYTRecolourRedBars(sublayer, depth + 1, host, trail);
    }
}

static IMP OriginalThumbSetImage;

static void DNYTThumbSetImage(id node, SEL selector, UIImage *image) {
    UIImage *use = image;
    if (image != nil && DNYTProgressStyle() != 0 &&
        objc_getAssociatedObject(image, DNYTThumbGeneratedAssociation) == nil) {
        CGRect bounds = ((CGRect (*)(id, SEL))objc_msgSend)(
            node, NSSelectorFromString(@"bounds"));
        CGFloat width = CGRectGetWidth(bounds);
        CGFloat height = CGRectGetHeight(bounds);
        if (width < 1.0 || height < 1.0) {
            CGFloat scale = image.scale > 0.0 ? image.scale : 1.0;
            width = image.size.width / (scale > 1.0 ? 1.0 : 2.0);
            height = image.size.height / (scale > 1.0 ? 1.0 : 2.0);
        }
        if (height >= 1.0 && height <= 4.0 && width >= 8.0) {
            use = DNYTThumbBarImage(
                width, height, DNYTThumbTrackWidth(node, width, height));
        }
    }
    if (OriginalThumbSetImage != NULL) {
        ((void (*)(id, SEL, id))OriginalThumbSetImage)(node, selector, use);
    }
}

static IMP OriginalGridCellLayout;
static IMP OriginalBrandGradientDraw;

static void DNYTBrandGradientDraw(UIView *receiver, SEL selector, CGRect rect) {
    CGRect bounds = receiver.bounds;
    CGFloat width = CGRectGetWidth(bounds);
    CGFloat height = CGRectGetHeight(bounds);
    CGContextRef context = UIGraphicsGetCurrentContext();
    BOOL eligible = DNYTProgressStyle() != 0 && context != NULL &&
                    height >= 1.0 && height <= 6.0 && width >= 4.0;

    if (!eligible) {
        if (OriginalBrandGradientDraw != NULL) {
            ((void (*)(id, SEL, CGRect))OriginalBrandGradientDraw)(
                receiver, selector, rect);
        }
        return;
    }
    CGFloat track = width;
    UIView *ancestor = receiver.superview;
    for (NSUInteger level = 0; ancestor != nil && level < 5; level++) {
        CGFloat ancestorHeight = CGRectGetHeight(ancestor.bounds);
        CGFloat ancestorWidth = CGRectGetWidth(ancestor.bounds);
        if (ancestorHeight <= 10.0 && ancestorWidth > track) {
            track = ancestorWidth;
        }
        ancestor = ancestor.superview;
    }
    UIImage *fill = DNYTThumbBarImage(width, height, track);
    [fill drawInRect:bounds];
}

static void DNYTRefreshBrandGradients(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 10) return;
    if ([NSStringFromClass(view.class) isEqualToString:@"YTBrandGradientView"]) {
        NSNumber *drawn = objc_getAssociatedObject(
            view, DNYTBarTouchedAssociation);
        if (drawn == nil ||
            drawn.unsignedIntegerValue != DNYTProgressGeneration) {
            objc_setAssociatedObject(view, DNYTBarTouchedAssociation,
                                     @(DNYTProgressGeneration),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [view setNeedsDisplay];
        }
        return;
    }
    for (UIView *subview in view.subviews) {
        DNYTRefreshBrandGradients(subview, depth + 1);
    }
}

static BOOL DNYTHasBrandGradient(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 10) return NO;
    if ([NSStringFromClass(view.class) isEqualToString:@"YTBrandGradientView"]) {
        return YES;
    }
    for (UIView *subview in view.subviews) {
        if (DNYTHasBrandGradient(subview, depth + 1)) return YES;
    }
    return NO;
}

static void DNYTGridCellLayout(UIView *receiver, SEL selector) {
    if (OriginalGridCellLayout != NULL) {
        ((void (*)(id, SEL))OriginalGridCellLayout)(receiver, selector);
    }
    if (DNYTProgressStyle() == 0) return;
    BOOL brand = DNYTHasBrandGradient(receiver, 0);
    if (brand) {
        DNYTRefreshBrandGradients(receiver, 0);
        return;
    }
    DNYTRecolourRedBars(receiver.layer, 0, receiver,
                          NSStringFromClass(receiver.class));
}

void DNYTInstallProgressBarHooks(void) {
    static dispatch_once_t sweepToken;
    dispatch_once(&sweepToken, ^{
        BOOL grid = DNYTInstallInstanceHook(@"YTGridVideoCell", @"layoutSubviews",
                                              (IMP)DNYTGridCellLayout,
                                              &OriginalGridCellLayout);
        BOOL brand = DNYTInstallInstanceHook(@"YTBrandGradientView", @"drawRect:",
                                               (IMP)DNYTBrandGradientDraw,
                                               &OriginalBrandGradientDraw);
        (void)grid;
        (void)brand;
    });
    static dispatch_once_t thumbToken;
    dispatch_once(&thumbToken, ^{
        BOOL image = DNYTInstallInstanceHook(@"ELMImageNode", @"layoutDidFinish",
                                               (IMP)DNYTThumbBarLayout,
                                               &OriginalThumbBarLayout);
        BOOL container = DNYTInstallInstanceHook(@"ELMContainerNode",
                                                   @"layoutDidFinish",
                                                   (IMP)DNYTThumbContainerLayout,
                                                   &OriginalThumbContainerLayout);
        DNYTInstallInstanceHook(@"ELMImageNode", @"displayWillStart",
                                  (IMP)DNYTThumbDisplayWillStart,
                                  &OriginalThumbDisplayWillStart);
        DNYTInstallInstanceHook(@"ELMImageNode", @"didEnterVisibleState",
                                  (IMP)DNYTThumbDidEnterVisible,
                                  &OriginalThumbVisible);
        DNYTInstallInstanceHook(@"ELMImageNode", @"setImage:",
                                  (IMP)DNYTThumbSetImage,
                                  &OriginalThumbSetImage);
        (void)image;
        (void)container;
    });
    static NSUInteger attempt = 0;
    NSUInteger landed = DNYTInstallProgressHookSet();
    attempt++;
    if (landed >= 15 || attempt >= 20) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        DNYTInstallProgressBarHooks();
    });
}
