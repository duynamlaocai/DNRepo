// Desk (laptop) posture on the iPhone Duo: the video on the half above the
// crease and the controls on the half below, the way Netflix and the TV app
// lay out. YouTube centers its full-screen video on the whole screen, which
// puts the picture and the play controls across the crease.
//
// After YouTube lays out its player, the video container stops at the crease
// and the half below shows a mirrored, slightly soft live copy of the picture
// (DuoKit's DUOUpdateDeskReflectionBelowPicture), with the glass control panel
// of DuoDeskPanel.mm on top of it. While the panel steps aside (during an ad),
// YouTube's own controls stay: after it lays them out, the top row moves to just
// below the crease and the play row to the middle of the space between the
// crease and the progress bar. Only a player that spans the crease changes; book
// posture, flat and closed keep YouTube's layout.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "DuoKit.h"
#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

NSString * const DNYTDuoDeskSplitKey = @"DNYT.Preference.Player.DuoDeskSplit";
// Declared in DNYT.h, because DuoDeskPanel.mm reads it too.
NSString * const DNYTDuoDeskFillKey = @"DNYT.Preference.Player.DuoDeskFill";

// The frame this code last gave the video container, while the split is on.
static const void *DNYTDeskFrameKey = &DNYTDeskFrameKey;

// The crease in `view`'s coordinates when the split applies to it: desk
// posture, the setting on, and the view spanning the crease.
static CGRect DNYTDeskFold(UIView *view) {
    if (!DNYTFeatureEnabled(DNYTDuoDeskSplitKey)) return CGRectNull;
    CGRect fold = DUODeskPostureFold(view);
    if (CGRectIsNull(fold)) return CGRectNull;
    CGRect bounds = view.bounds;
    BOOL spans = CGRectGetMinY(fold) > CGRectGetMinY(bounds) + 100.0 &&
                 CGRectGetMaxY(fold) < CGRectGetMaxY(bounds) - 100.0;
    return spans ? fold : CGRectNull;
}

#pragma mark - Views

static UIView *DNYTEnclosingPlayer(UIView *view) {
    static Class playerClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        playerClass = NSClassFromString(@"YTPlayerView");
    });
    while (view != nil && ![view isKindOfClass:playerClass]) view = view.superview;
    return view;
}

// The first descendant within `depth` levels that `match` accepts, nearest
// levels first.
static UIView *DNYTFindDescendant(UIView *root, NSInteger depth, BOOL (^match)(UIView *)) {
    if (root == nil || depth < 0) return nil;
    for (UIView *subview in root.subviews) {
        if (match(subview)) return subview;
    }
    for (UIView *subview in root.subviews) {
        UIView *found = DNYTFindDescendant(subview, depth - 1, match);
        if (found != nil) return found;
    }
    return nil;
}

static UIView *DNYTFindView(UIView *root, NSString *className, NSInteger depth) {
    return DNYTFindDescendant(root, depth, ^BOOL(UIView *view) {
        return [NSStringFromClass(view.class) isEqualToString:className];
    });
}

// The first responder up the chain from `responder` that is a `className`.
static UIResponder *DNYTResponderOfClass(UIResponder *responder, NSString *className) {
    Class cls = NSClassFromString(className);
    while (responder != nil && ![responder isKindOfClass:cls]) responder = responder.nextResponder;
    return responder;
}

#pragma mark - Video

// The first layer in the tree under `layer` (itself included) that `match` accepts.
static CALayer *DNYTFindLayer(CALayer *layer, BOOL (^match)(CALayer *)) {
    if (match(layer)) return layer;
    for (CALayer *sublayer in layer.sublayers) {
        CALayer *found = DNYTFindLayer(sublayer, match);
        if (found != nil) return found;
    }
    return nil;
}

// The empty strips (letterbox bars) above and below the picture inside the video
// container, from where the video layer draws the picture. 0 for both when the
// picture fills the container or is not known.
static void DNYTPictureInsets(UIView *container, CGFloat *top, CGFloat *bottom) {
    *top = 0.0;
    *bottom = 0.0;
    AVPlayerLayer *playerLayer = (AVPlayerLayer *)DNYTFindLayer(container.layer, ^BOOL(CALayer *layer) {
        return [layer isKindOfClass:AVPlayerLayer.class];
    });
    const CGRect picture = playerLayer.videoRect;
    if (CGRectGetHeight(picture) < 1.0) return;
    *top = MAX(0.0, CGRectGetMinY(picture));
    *bottom = MAX(0.0, CGRectGetHeight(container.bounds) - CGRectGetMaxY(picture));
}

static const void *DNYTDeskGravityKey = &DNYTDeskGravityKey;

// Fill crops the picture to the container; otherwise the gravity YouTube had
// is put back, so a zoom of its own is not undone.
static void DNYTDeskApplyFill(UIView *container, BOOL fill) {
    // The layer that draws the picture takes a videoGravity (AVPlayerLayer and
    // AVSampleBufferDisplayLayer both do).
    CALayer *layer = DNYTFindLayer(container.layer, ^BOOL(CALayer *candidate) {
        return [candidate respondsToSelector:@selector(setVideoGravity:)];
    });
    if (layer == nil) return;
    NSString *original = objc_getAssociatedObject(layer, DNYTDeskGravityKey);
    NSString *current = [layer valueForKey:@"videoGravity"];
    if (fill) {
        if (original == nil) objc_setAssociatedObject(layer, DNYTDeskGravityKey, current, OBJC_ASSOCIATION_COPY_NONATOMIC);
        if (![current isEqualToString:AVLayerVideoGravityResizeAspectFill]) {
            [layer setValue:AVLayerVideoGravityResizeAspectFill forKey:@"videoGravity"];
        }
    } else if (original != nil) {
        [layer setValue:original forKey:@"videoGravity"];
        objc_setAssociatedObject(layer, DNYTDeskGravityKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

static const void *DNYTDeskBackdropKey = &DNYTDeskBackdropKey;

// The renderer paints black behind and around the picture (the letterbox bars),
// which hides YouTube's Ambient mode, a full-screen layer under the player, in
// the half above the crease. While the split is on that black is cleared so the
// ambient glow reaches the top of the screen too; the original colors are put
// back afterwards. The player's own black behind it stays, so with Ambient mode
// off nothing changes.
static void DNYTDeskClearBackdrop(UIView *container, BOOL clear) {
    // Layer to its original color. The layers are held weakly: YouTube can free
    // one while the split is on, and a freed layer is simply not restored.
    NSMapTable<CALayer *, id> *saved = objc_getAssociatedObject(container, DNYTDeskBackdropKey);
    if (!clear) {
        for (CALayer *layer in saved.keyEnumerator.allObjects) {
            layer.backgroundColor = (__bridge CGColorRef)[saved objectForKey:layer];
        }
        objc_setAssociatedObject(container, DNYTDeskBackdropKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (saved == nil) {
        saved = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(container, DNYTDeskBackdropKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableArray<CALayer *> *layers = [NSMutableArray arrayWithObject:container.layer];
    while (layers.count > 0) {
        CALayer *layer = layers.lastObject;
        [layers removeLastObject];
        if (layer.backgroundColor != NULL) {
            if ([saved objectForKey:layer] == nil) [saved setObject:(__bridge id)layer.backgroundColor forKey:layer];
            layer.backgroundColor = NULL;
        }
        [layers addObjectsFromArray:layer.sublayers ?: @[]];
    }
}

static BOOL DNYTIsRenderer(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    return [name containsString:@"RenderingView"] || [name containsString:@"PlayerLayerView"];
}

// The player's subview that holds the video renderer; the controls overlay is
// a later sibling. YouTube's renderingView first (the class and how deep it
// sits change between versions), else a search by class name.
static UIView *DNYTVideoContainer(UIView *player) {
    UIView *renderer = nil;
    static SEL renderingView;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        renderingView = NSSelectorFromString(@"renderingView");
    });
    if ([player respondsToSelector:renderingView]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(player, renderingView);
        if ([value isKindOfClass:UIView.class]) renderer = value;
    }
    if (renderer == nil || ![renderer isDescendantOfView:player]) renderer = DNYTFindDescendant(player, 4, ^BOOL(UIView *view) { return DNYTIsRenderer(view); });
    for (UIView *view = renderer; view != nil; view = view.superview) {
        if (view.superview == player) return view;
    }
    return nil;
}

// Swiping down on full-screen video leaves full screen. YouTube's own swipe
// drags the video with the finger and animates it back into the watch page,
// which fights the split in the laptop posture (the picture jumped around on
// release). In that posture a downward swipe anywhere on the player presses
// YouTube's exit-full-screen button instead, and YouTube's drag is held back:
// every other pan on the player waits for this one to fail, and it fails at
// once unless the swipe is downward and the split applies.
static UIControl *DNYTExitFullscreenButton(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTEnterExitFullscreenButtonView"]) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:view];
        while (queue.count) {
            UIView *current = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([current isKindOfClass:UIControl.class]) return (UIControl *)current;
            [queue addObjectsFromArray:current.subviews];
        }
        return nil;
    }
    for (UIView *subview in view.subviews) {
        UIControl *button = DNYTExitFullscreenButton(subview);
        if (button != nil) return button;
    }
    return nil;
}

@interface DNYTDeskSwipe : NSObject <UIGestureRecognizerDelegate>
@end

@implementation DNYTDeskSwipe
// Leave drags on the glass panel, its tiles and the scrubber alone.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    for (UIView *view = touch.view; view != nil && view != recognizer.view; view = view.superview) {
        if ([view isKindOfClass:UIControl.class] ||
            [NSStringFromClass(view.class) isEqualToString:@"DNYTDeskPanel"]) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)recognizer;
    if (CGRectIsNull(DNYTDeskFold(pan.view))) return NO;
    CGPoint velocity = [pan velocityInView:pan.view];
    return velocity.y > 0.0 && velocity.y > fabs(velocity.x);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    return [other isKindOfClass:UIPanGestureRecognizer.class];
}

- (void)swiped:(UIPanGestureRecognizer *)pan {
    if (pan.state != UIGestureRecognizerStateBegan) return;
    UIControl *button = DNYTExitFullscreenButton(pan.view);
    DNYTDebugLog(@"duo-desk", @"swipe down: exit button %@", button != nil ? @"pressed" : @"not found");
    [button sendActionsForControlEvents:UIControlEventTouchUpInside];
}
@end

static const void *DNYTDeskSwipeKey = &DNYTDeskSwipeKey;

static void DNYTInstallDeskSwipe(UIView *player) {
    if (objc_getAssociatedObject(player, DNYTDeskSwipeKey) != nil) return;
    static DNYTDeskSwipe *handler;
    if (handler == nil) handler = [DNYTDeskSwipe new];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:handler action:@selector(swiped:)];
    pan.delegate = handler;
    pan.maximumNumberOfTouches = 1;
    [player addGestureRecognizer:pan];
    objc_setAssociatedObject(player, DNYTDeskSwipeKey, pan, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DNYTSetVideoFrame(UIView *container, CGRect frame) {
    if (!CGRectEqualToRect(container.frame, frame)) container.frame = frame;
    // The renderer itself, when YouTube puts it straight in the player.
    if (DNYTIsRenderer(container)) return;
    for (UIView *renderer in container.subviews) {
        if (!CGRectEqualToRect(renderer.frame, container.bounds)) renderer.frame = container.bounds;
    }
}

// Logs the decision when it changes, so a layout that does not split can be
// diagnosed from the debug log.
static void DNYTLogDesk(UIView *player, UIView *container, NSString *decision) {
    if (!DNYTDebugLogsEnabled()) return;
    static NSString *last;
    NSString *line = [NSString stringWithFormat:@"%@ player=%@ container=%@ %@ inner=%@",
        decision, NSStringFromCGRect(player.bounds),
        container != nil ? NSStringFromClass(container.class) : @"nil",
        container != nil ? NSStringFromCGRect(container.frame) : @"",
        container.subviews.count ? NSStringFromClass(container.subviews.firstObject.class) : @"-"];
    if ([line isEqualToString:last]) return;
    last = line;
    DNYTDebugLog(@"duo-desk", @"%@", line);
}

// The division regions UIKit reports for `view`, for the debug log.
static NSString *DNYTDescribeDivisions(UIView *view) {
    Class kindClass = NSClassFromString(@"UIViewReservedRegionKind");
    SEL kindSelector = NSSelectorFromString(@"divisionRegionKind");
    SEL regionsSelector = NSSelectorFromString(@"reservedRegionsOfKind:");
    if (kindClass == Nil || ![kindClass respondsToSelector:kindSelector] ||
        ![view respondsToSelector:regionsSelector]) {
        return @"division regions unavailable";
    }
    id kind = ((id (*)(id, SEL))objc_msgSend)(kindClass, kindSelector);
    NSArray *regions = ((NSArray *(*)(id, SEL, id))objc_msgSend)(view, regionsSelector, kind);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id region in regions) {
        BOOL active = ((BOOL (*)(id, SEL))objc_msgSend)(region, NSSelectorFromString(@"isActive"));
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend)(region, NSSelectorFromString(@"frame"));
        [parts addObject:[NSString stringWithFormat:@"%@ active=%d", NSStringFromCGRect(frame), active]];
    }
    return [NSString stringWithFormat:@"%lu regions [%@]", (unsigned long)regions.count,
            [parts componentsJoinedByString:@", "]];
}

void DNYTDuoStatusBarPlayerLayout(UIView *player);
static void DNYTDuoDeskFitCaptions(UIView *view);
static void DNYTDeskShowControls(UIView *player);
static void DNYTDeskFitScrim(UIView *player, BOOL split);

// Takes the reflection and the control panel away.
static void DNYTDeskHideLowerHalf(UIView *player, UIView *container) {
    DUOUpdateDeskReflection(player, container, CGRectNull);
    DNYTDuoDeskPanelUpdate(player, CGRectNull);
}

// Called last from NotchSafeVideo.mm's layoutSubviews hook on YTPlayerView
// (DNYT hooks a method once), after YouTube has laid out the player.
// Shorts use YTPlayerView too, but keep their own layout.
static BOOL DNYTDeskInShorts(UIView *view) {
    for (UIView *walker = view.superview; walker != nil; walker = walker.superview) {
        NSString *name = NSStringFromClass(walker.class);
        if ([name hasPrefix:@"YTReel"] || [name hasPrefix:@"YTShorts"]) return YES;
    }
    return NO;
}

void DNYTDuoPlayerLayout(UIView *self) {
    if (!DUOIsDuo()) return;
    DNYTDuoStatusBarPlayerLayout(self);
    if (DNYTDeskInShorts(self)) {
        DNYTDuoDeskPanelUpdate(self, CGRectNull);
        return;
    }
    DUOObserveHinge(self);
    UIView *container = DNYTVideoContainer(self);
    CGRect fold = DNYTDeskFold(self);
    DNYTDeskFitScrim(self, !CGRectIsNull(fold));
    if (CGRectIsNull(fold) && DNYTDebugLogsEnabled() && self.window != nil &&
        DNYTFeatureEnabled(DNYTDuoDeskSplitKey)) {
        DNYTLogDesk(self, container, [NSString stringWithFormat:@"no crease: %@",
                                        DNYTDescribeDivisions(self)]);
    }
    if (container == nil) {
        if (!CGRectIsNull(fold)) DNYTLogDesk(self, nil, @"no video container");
        DNYTDuoDeskPanelUpdate(self, CGRectNull);
        return;
    }
    NSValue *ours = objc_getAssociatedObject(container, DNYTDeskFrameKey);
    if (CGRectIsNull(fold)) {
        if (ours != nil) {
            DNYTSetVideoFrame(container, self.bounds);
            objc_setAssociatedObject(container, DNYTDeskFrameKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        DNYTDeskApplyFill(container, NO);
        DNYTDeskClearBackdrop(container, NO);
        DNYTDeskHideLowerHalf(self, container);
        DNYTDuoDeskFitCaptions(self);
        return;
    }
    DNYTInstallDeskSwipe(self);
    if (ours == nil) DNYTDeskShowControls(self);
    CGRect bounds = self.bounds;
    CGRect top = CGRectMake(0.0, 0.0, CGRectGetWidth(bounds), CGRectGetMinY(fold));
    CGRect frame = container.frame;
    // YouTube either fills the player with the container (the renderer
    // letterboxes inside it) or sizes the container to the picture and centers
    // it. Either way the video goes in the half above the crease.
    BOOL fills = fabs(CGRectGetMinX(frame)) < 0.5 && fabs(CGRectGetMinY(frame)) < 0.5;
    BOOL centered = fabs(CGRectGetMidY(frame) - CGRectGetMidY(bounds)) < 1.0 &&
                    fabs(CGRectGetMidX(frame) - CGRectGetMidX(bounds)) < 1.0;
    BOOL unchanged = ours != nil && CGRectEqualToRect(frame, ours.CGRectValue);
    if (!fills && !centered && !unchanged) {
        // YouTube is moving the video (leaving full screen): leave it.
        DNYTLogDesk(self, container, @"youtube moving");
        DNYTDeskHideLowerHalf(self, container);
        return;
    }
    CGRect target = top;
    if (!fills && CGRectGetWidth(frame) > 0.0 && CGRectGetHeight(frame) > 0.0) {
        // Picture-sized container: keep its shape, fit it into the top half.
        CGFloat scale = MIN(1.0, MIN(CGRectGetWidth(top) / CGRectGetWidth(frame),
                                     CGRectGetHeight(top) / CGRectGetHeight(frame)));
        CGSize size = CGSizeMake(CGRectGetWidth(frame) * scale, CGRectGetHeight(frame) * scale);
        target = CGRectMake(CGRectGetMidX(top) - size.width * 0.5, CGRectGetMidY(top) - size.height * 0.5,
                            size.width, size.height);
    }
    DNYTSetVideoFrame(container, target);
    DNYTDeskApplyFill(container, DNYTFeatureEnabled(DNYTDuoDeskFillKey));
    DNYTDeskClearBackdrop(container, YES);
    objc_setAssociatedObject(container, DNYTDeskFrameKey, [NSValue valueWithCGRect:container.frame],
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    DNYTLogDesk(self, container, fills ? @"split (filled)" : @"split (fitted)");
    CGFloat pictureTop, pictureBottom;
    DNYTPictureInsets(container, &pictureTop, &pictureBottom);
    DUOUpdateDeskReflectionBelowPicture(self, container, fold, pictureTop, pictureBottom);
    DNYTDuoDeskPanelUpdate(self, fold);
    DNYTDuoDeskFitCaptions(self);
}

#pragma mark - Captions

static const void *DNYTDeskCaptionsKey = &DNYTDeskCaptionsKey;

// YouTube places captions a padding above the bottom of the whole player,
// which in the laptop posture is below the crease. While the split applies,
// the padding YouTube sets on its caption overlay (view or controller, it
// uses both) is raised to clear the half below the crease; otherwise
// YouTube's value goes through unchanged.
static double DNYTDeskCaptionPadding(id target, double requested) {
    UIView *overlay = [target isKindOfClass:UIView.class] ? target
        : ([target isKindOfClass:UIViewController.class] && [target isViewLoaded]) ? [target view] : nil;
    UIView *player = DNYTEnclosingPlayer(overlay);
    CGRect fold = player != nil ? DNYTDeskFold(player) : CGRectNull;
    if (CGRectIsNull(fold)) return requested;
    const CGFloat below = CGRectGetMaxY(overlay.bounds) - CGRectGetMinY([player convertRect:fold toView:overlay]);
    return below > 0.0 ? MAX(requested, below + 12.0) : requested;
}

// The view's original setter is at 0, the controller's at 1.
static IMP DNYTOrigSetCaptionPadding[2];

static NSUInteger DNYTCaptionIndex(id target) {
    return [target isKindOfClass:UIViewController.class] ? 1 : 0;
}

static void DNYTSetCaptionPadding(id self, SEL _cmd, double requested) {
    IMP original = DNYTOrigSetCaptionPadding[DNYTCaptionIndex(self)];
    if (original == NULL) return;
    objc_setAssociatedObject(self, DNYTDeskCaptionsKey, @(requested), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, double))original)(self, _cmd, DNYTDeskCaptionPadding(self, requested));
}

// The posture changes without YouTube setting the padding again, so the
// player's and the controls' layout send YouTube's last value back through
// the setter above.
static void DNYTFitCaptionPadding(id target) {
    if (DNYTOrigSetCaptionPadding[DNYTCaptionIndex(target)] == NULL ||
        ![target respondsToSelector:NSSelectorFromString(@"captionsBottomPadding")]) {
        return;
    }
    const double current = [[target valueForKey:@"captionsBottomPadding"] doubleValue];
    NSNumber *requested = objc_getAssociatedObject(target, DNYTDeskCaptionsKey);
    const double base = requested != nil ? requested.doubleValue : current;
    const double wanted = DNYTDeskCaptionPadding(target, base);
    if (fabs(current - wanted) < 0.5) return;
    DNYTDebugLog(@"duo-desk", @"captions padding %@ %.0f -> %.0f", NSStringFromClass([target class]), current, wanted);
    [target setValue:@(base) forKey:@"captionsBottomPadding"];
}

static void DNYTDuoDeskFitCaptions(UIView *view) {
    if (!DUOIsDuo()) return;
    UIView *overlay = DNYTFindView(DNYTEnclosingPlayer(view), @"YTVRCaptionOverlayView", 3);
    if (overlay == nil) return;
    DNYTFitCaptionPadding(overlay);
    UIResponder *controller = DNYTResponderOfClass(overlay.nextResponder, @"YTVRCaptionOverlayViewController");
    if (controller != nil) DNYTFitCaptionPadding(controller);
}

#pragma mark - Scrub preview

// While scrubbing, YouTube shows the frame under the finger in a big board
// overlay the size of the whole player, which centers it across the crease.
// While the split applies, a full-player frame becomes the half above the
// crease, where the video is.
static CGRect DNYTBigBoardFrame(UIView *view, CGRect frame) {
    UIView *player = DNYTEnclosingPlayer(view.superview);
    if (player == nil) return frame;
    CGRect fold = DNYTDeskFold(player);
    if (CGRectIsNull(fold)) return frame;
    CGRect full = [player convertRect:player.bounds toView:view.superview];
    if (CGRectGetHeight(frame) < CGRectGetHeight(full) - 1.0) return frame;
    return [player convertRect:CGRectMake(0.0, 0.0, CGRectGetWidth(player.bounds), CGRectGetMinY(fold))
                        toView:view.superview];
}

static IMP DNYTOrigBigBoardSetFrame;
static IMP DNYTOrigBigBoardLayout;

static void DNYTBigBoardSetFrame(UIView *self, SEL _cmd, CGRect frame) {
    ((void (*)(id, SEL, CGRect))DNYTOrigBigBoardSetFrame)(self, _cmd, DNYTBigBoardFrame(self, frame));
}

static void DNYTBigBoardLayout(UIView *self, SEL _cmd) {
    // The posture can change without YouTube setting the frame again.
    CGRect frame = DNYTBigBoardFrame(self, self.frame);
    if (!CGRectEqualToRect(frame, self.frame)) {
        ((void (*)(id, SEL, CGRect))DNYTOrigBigBoardSetFrame)(self, @selector(setFrame:), frame);
    }
    ((void (*)(id, SEL))DNYTOrigBigBoardLayout)(self, _cmd);
}

#pragma mark - Controls

static const void *DNYTDeskScrimKey = &DNYTDeskScrimKey;

// YouTube darkens the video under its controls with a gradient scrim the size
// of the whole player (the overlay's _backgroundView), dark at the top where
// its top row sits. In the laptop layout that row is below the crease and the
// controls stay up, so the scrim would dim the picture for good. It is hidden
// while the split applies (YouTube only animates its alpha) and shown again
// after.
static void DNYTDeskFitScrim(UIView *player, BOOL split) {
    if (!split && objc_getAssociatedObject(player, DNYTDeskScrimKey) == nil) return;
    UIView *overlay = DNYTFindView(player, @"YTMainAppVideoPlayerOverlayView", 3);
    Ivar ivar = overlay != nil ? class_getInstanceVariable(object_getClass(overlay), "_backgroundView") : NULL;
    id scrim = ivar != NULL && ivar_getTypeEncoding(ivar)[0] == '@' ? object_getIvar(overlay, ivar) : nil;
    if (![scrim isKindOfClass:UIView.class]) return;
    [scrim setHidden:split];
    DNYTDebugLog(@"duo-desk", @"controls scrim %@", split ? @"hidden" : @"restored");
    objc_setAssociatedObject(player, DNYTDeskScrimKey, split ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The controls stay up while the split applies (the panel replaces them, and
// YouTube's own stay up for the cases where it steps aside, such as an ad).
// YouTube's overlay controller hides them with a timed action it
// starts whenever it shows them (and restarts on interaction), and a tap on
// the video toggles them. While the split applies the timed action is
// stopped as soon as it starts, and a tap only shows them.
static IMP DNYTOrigShowPlayerControls;
static IMP DNYTOrigResetAutoHide;
static IMP DNYTOrigResetAutoHideAfterDelay;
static IMP DNYTOrigBackgroundTap;

static BOOL DNYTDeskControllerSplit(UIViewController *controller) {
    if (!DNYTFeatureEnabled(DNYTDuoDeskSplitKey)) return NO;
    UIView *player = DNYTEnclosingPlayer(controller.isViewLoaded ? controller.view : nil);
    return player != nil && !CGRectIsNull(DNYTDeskFold(player));
}

static void DNYTStopAutoHide(id controller) {
    SEL stop = NSSelectorFromString(@"stopPlayerControlsAutohideTimedAction");
    if ([controller respondsToSelector:stop]) ((void (*)(id, SEL))objc_msgSend)(controller, stop);
}

static void DNYTShowPlayerControls(UIViewController *self, SEL _cmd, BOOL animated) {
    ((void (*)(id, SEL, BOOL))DNYTOrigShowPlayerControls)(self, _cmd, animated);
    if (DNYTDeskControllerSplit(self)) DNYTStopAutoHide(self);
}

static void DNYTResetAutoHide(UIViewController *self, SEL _cmd) {
    if (DNYTDeskControllerSplit(self)) {
        DNYTStopAutoHide(self);
        return;
    }
    ((void (*)(id, SEL))DNYTOrigResetAutoHide)(self, _cmd);
}

static void DNYTResetAutoHideAfterDelay(UIViewController *self, SEL _cmd, double delay) {
    if (DNYTDeskControllerSplit(self)) {
        DNYTStopAutoHide(self);
        return;
    }
    ((void (*)(id, SEL, double))DNYTOrigResetAutoHideAfterDelay)(self, _cmd, delay);
}

static void DNYTBackgroundTap(UIViewController *self, SEL _cmd) {
    if (DNYTDeskControllerSplit(self)) {
        SEL show = NSSelectorFromString(@"showPlayerControlsAnimated:");
        ((void (*)(id, SEL, BOOL))objc_msgSend)(self, show, YES);
        return;
    }
    ((void (*)(id, SEL))DNYTOrigBackgroundTap)(self, _cmd);
}

// Shows the controls when the split starts, if YouTube had already hidden
// them; the hook above then stops the auto-hide.
static void DNYTDeskShowControls(UIView *player) {
    UIView *overlay = DNYTFindView(player, @"YTMainAppVideoPlayerOverlayView", 3);
    UIResponder *controller = DNYTResponderOfClass(overlay, @"YTMainAppVideoPlayerOverlayViewController");
    SEL show = NSSelectorFromString(@"showPlayerControlsAnimated:");
    if (DNYTOrigShowPlayerControls == NULL || ![controller respondsToSelector:show]) return;
    DNYTDebugLog(@"duo-desk", @"controls shown for the split");
    ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, show, YES);
}

// Top of YouTube's progress bar in `view`'s coordinates, or the view's bottom.
static CGFloat DNYTPlayerBarTop(UIView *view) {
    UIView *overlay = view.superview;
    for (UIView *sibling in overlay.subviews) {
        if ([NSStringFromClass(sibling.class) isEqualToString:@"YTInlinePlayerBarContainerView"] && !sibling.hidden) {
            return CGRectGetMinY([overlay convertRect:sibling.frame toView:view]);
        }
    }
    return CGRectGetMaxY(view.bounds);
}

// Called last from OverlayButtonHost.mm's layoutSubviews hook on the controls
// overlay (DNYT hooks a method once).
void DNYTDuoDeskControlsLayout(UIView *self) {
    if (!DUOIsDuo()) return;
    DUOObserveHinge(self);
    DNYTDuoDeskFitCaptions(self);
    CGRect fold = DNYTDeskFold(self);
    if (CGRectIsNull(fold)) return;
    // YouTube lays these out again on its next pass, so they are moved on
    // every pass while the posture lasts.
    CGFloat lowerTop = CGRectGetMaxY(fold);
    CGFloat lowerBottom = MAX(lowerTop + 60.0, DNYTPlayerBarTop(self));
    CGFloat middle = CGRectGetMidY(self.bounds);
    // The top row and title move just below the crease; the play row is then
    // centered in the space left between them and the progress bar.
    CGFloat contentTop = lowerTop;
    NSMutableArray<UIView *> *playRow = [NSMutableArray array];
    for (UIView *subview in self.subviews) {
        CGRect frame = subview.frame;
        BOOL fullSize = CGRectGetWidth(frame) >= CGRectGetWidth(self.bounds) &&
                        CGRectGetHeight(frame) >= CGRectGetHeight(self.bounds);
        if (CGRectIsEmpty(frame) || fullSize) {
            continue;
        }
        if (CGRectGetMinY(frame) >= lowerTop) continue;
        if (fabs(CGRectGetMidY(frame) - middle) < 80.0) {
            [playRow addObject:subview];
        } else if (CGRectGetMaxY(frame) <= CGRectGetMinY(fold)) {
            frame.origin.y += lowerTop;
            subview.frame = frame;
            if (!subview.hidden && subview.alpha > 0.01) {
                contentTop = MAX(contentTop, CGRectGetMaxY(frame));
            }
        }
    }
    if (contentTop > lowerBottom - 60.0) contentTop = lowerTop;
    for (UIView *subview in playRow) {
        CGRect frame = subview.frame;
        frame.origin.y = (contentTop + lowerBottom - CGRectGetHeight(frame)) * 0.5;
        subview.frame = frame;
    }
}

void DNYTInstallDuoDeskPlayerHooks(void) {
    if (!DUOIsDuo()) return;
    DNYTInstallDuoDeskPanelHooks();
    NSString *overlayController = @"YTMainAppVideoPlayerOverlayViewController";
    if ([NSClassFromString(overlayController)
            instancesRespondToSelector:NSSelectorFromString(@"stopPlayerControlsAutohideTimedAction")]) {
        DNYTInstallInstanceHook(overlayController, @"showPlayerControlsAnimated:",
                                  (IMP)DNYTShowPlayerControls, &DNYTOrigShowPlayerControls);
        DNYTInstallInstanceHook(overlayController, @"resetAutoHideTimer",
                                  (IMP)DNYTResetAutoHide, &DNYTOrigResetAutoHide);
        DNYTInstallInstanceHook(overlayController, @"resetAutoHideTimerAfterDelay:",
                                  (IMP)DNYTResetAutoHideAfterDelay, &DNYTOrigResetAutoHideAfterDelay);
        DNYTInstallInstanceHook(overlayController, @"updateControlsVisibilityOnBackgroundTap",
                                  (IMP)DNYTBackgroundTap, &DNYTOrigBackgroundTap);
    }
    DNYTInstallInstanceHook(@"YTBigBoardOverlayView", @"setFrame:",
                              (IMP)DNYTBigBoardSetFrame, &DNYTOrigBigBoardSetFrame);
    if (DNYTOrigBigBoardSetFrame != NULL) {
        DNYTInstallInstanceHook(@"YTBigBoardOverlayView", @"layoutSubviews",
                                  (IMP)DNYTBigBoardLayout, &DNYTOrigBigBoardLayout);
    }
    NSArray<NSString *> *captionClasses = @[@"YTVRCaptionOverlayView", @"YTVRCaptionOverlayViewController"];
    for (NSUInteger index = 0; index < captionClasses.count; index++) {
        Method method = class_getInstanceMethod(NSClassFromString(captionClasses[index]),
                                                NSSelectorFromString(@"setCaptionsBottomPadding:"));
        char type[8] = {0};
        if (method != NULL) method_getArgumentType(method, 2, type, sizeof(type));
        // Only a double setter is handled, as on the YouTube versions checked.
        if (type[0] != 'd') continue;
        const BOOL hooked = DNYTInstallInstanceHook(captionClasses[index], @"setCaptionsBottomPadding:",
                                                      (IMP)DNYTSetCaptionPadding, &DNYTOrigSetCaptionPadding[index]);
        DNYTDebugLog(@"duo-desk", @"captions hook %@ %@", captionClasses[index], hooked ? @"installed" : @"failed");
    }
}
