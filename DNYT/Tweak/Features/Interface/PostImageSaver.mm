#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <Photos/Photos.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTPostImageSaveKey = @"DNYT.Preference.Posts.SaveImage";

static IMP OriginalZoomNodeVisible;
static __weak id DNYTCurrentZoomNode;
static const void *DNYTPostSaveButtonKey = &DNYTPostSaveButtonKey;

static void DNYTWriteImageDataToPhotos(NSData *data) {
    void (^save)(void) = ^{
        [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{
            PHAssetCreationRequest *request =
                [PHAssetCreationRequest creationRequestForAsset];
            [request addResourceWithType:PHAssetResourceTypePhoto data:data
                                 options:nil];
        } completionHandler:^(BOOL success, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (success) {
                    DNYTShowNotice(DNYTLocalized(@"Saved to Photos"));
                } else {
                    DNYTShowNotice(error.localizedDescription ?:
                        DNYTLocalized(@"The image could not be saved."));
                }
            });
        }];
    };

    void (^afterAuthorization)(PHAuthorizationStatus) = ^(PHAuthorizationStatus status) {
        if (status == PHAuthorizationStatusAuthorized ||
            status == PHAuthorizationStatusLimited) {
            save();
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTShowNotice(
                DNYTLocalized(@"YouTube needs permission to add to Photos."));
        });
    };

    if (@available(iOS 14.0, *)) {
        [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly
                                                   handler:afterAuthorization];
    } else {
        [PHPhotoLibrary requestAuthorization:afterAuthorization];
    }
}

static NSURL *DNYTOriginalImageURL(NSURL *url) {
    NSString *text = url.absoluteString;
    const NSRange crop = [text rangeOfString:@"c-fcrop"];
    if (crop.location != NSNotFound) {
        NSString *upgraded = [[text substringToIndex:crop.location]
            stringByAppendingString:@"nd-v1"];
        return [NSURL URLWithString:upgraded] ?: url;
    }
    const NSRange slash = [text rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location == NSNotFound) return url;
    NSRange options = [text rangeOfString:@"=" options:NSBackwardsSearch
                                    range:NSMakeRange(slash.location,
                                          text.length - slash.location)];
    if (options.location == NSNotFound) return url;
    NSString *upgraded = [[text substringToIndex:options.location]
        stringByAppendingString:@"=s0"];
    return [NSURL URLWithString:upgraded] ?: url;
}

@interface DNYTPostImageSaveTarget : NSObject
+ (instancetype)sharedTarget;
- (void)saveTapped:(UIButton *)sender;
@end

@implementation DNYTPostImageSaveTarget

+ (instancetype)sharedTarget {
    static DNYTPostImageSaveTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTPostImageSaveTarget new]; });
    return target;
}

- (void)saveTapped:(UIButton *)sender {
    id node = DNYTCurrentZoomNode;
    if (node == nil) {
        DNYTShowNotice(DNYTLocalized(@"The image could not be saved."));
        return;
    }

    SEL urlGetter = NSSelectorFromString(@"URL");
    NSURL *url = [node respondsToSelector:urlGetter]
        ? ((id (*)(id, SEL))objc_msgSend)(node, urlGetter)
        : nil;
    if (url == nil) {
        DNYTShowNotice(DNYTLocalized(@"The image is still loading."));
        return;
    }

    NSURL *original = DNYTOriginalImageURL(url);
    sender.enabled = NO;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithURL:original
      completionHandler:^(NSData *data, NSURLResponse *response,
                          __unused NSError *error) {
        (void)response;
        dispatch_async(dispatch_get_main_queue(), ^{ sender.enabled = YES; });
        if (data.length == 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                DNYTShowNotice(DNYTLocalized(@"The image could not be saved."));
            });
            return;
        }
        DNYTWriteImageDataToPhotos(data);
    }];
    [task resume];
}

@end

static UIImage *DNYTPostSaveIcon(void) {
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *configuration =
            [UIImageSymbolConfiguration configurationWithPointSize:18.0
                                                           weight:UIImageSymbolWeightSemibold];
        return [UIImage systemImageNamed:@"square.and.arrow.down"
                       withConfiguration:configuration];
    }
    return nil;
}

static void DNYTAttachSaveButton(UIView *container) {
    UIButton *existing = objc_getAssociatedObject(container, DNYTPostSaveButtonKey);
    if (existing != nil && existing.superview == container) {
        existing.hidden = NO;
        [container bringSubviewToFront:existing];
        return;
    }
    [existing removeFromSuperview];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setImage:DNYTPostSaveIcon() forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    button.accessibilityLabel = DNYTLocalized(@"Save to Photos");
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.5f;
    button.layer.shadowRadius = 3.0f;
    button.layer.shadowOffset = CGSizeZero;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:[DNYTPostImageSaveTarget sharedTarget]
               action:@selector(saveTapped:)
     forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(container, DNYTPostSaveButtonKey, button,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [container addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.leadingAnchor constraintEqualToAnchor:container.leadingAnchor
                                            constant:12.0],
        [button.topAnchor constraintEqualToAnchor:container.safeAreaLayoutGuide.topAnchor
                                        constant:8.0],
        [button.widthAnchor constraintEqualToConstant:44.0],
        [button.heightAnchor constraintEqualToConstant:44.0]
    ]];
}

static UIViewController *DNYTOwningController(UIView *view) {
    UIResponder *responder = view;
    while (responder != nil) {
        if ([responder isKindOfClass:UIViewController.class]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    return nil;
}

static void DNYTZoomNodeDidEnterVisibleState(id receiver, SEL selector) {
    if (OriginalZoomNodeVisible != NULL) {
        ((void (*)(id, SEL))OriginalZoomNodeVisible)(receiver, selector);
    }
    if (!DNYTFeatureEnabled(DNYTPostImageSaveKey)) return;

    dispatch_async(dispatch_get_main_queue(), ^{
        SEL viewGetter = NSSelectorFromString(@"view");
        if (![receiver respondsToSelector:viewGetter]) return;
        UIView *view = ((id (*)(id, SEL))objc_msgSend)(receiver, viewGetter);
        if (view.window == nil) return;
        UIViewController *owner = DNYTOwningController(view);
        if (owner.view == nil) return;

        Class viewerClass =
            NSClassFromString(@"YTInterstitialElementsViewControllerImpl");
        if (viewerClass == Nil || ![owner isKindOfClass:viewerClass]) return;
        DNYTCurrentZoomNode = receiver;
        DNYTAttachSaveButton(owner.view);
    });
}

static NSString *const DNYTPostCopyTextKey = @"DNYT.Preference.Posts.CopyText";
static const void *DNYTPostCopyGestureKey = &DNYTPostCopyGestureKey;

static id DNYTNodeValue(id node, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [node respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(node, selector) : nil;
}

static id DNYTFindExpandableText(id node, NSUInteger depth) {
    if (node == nil || depth > 12) return nil;
    if ([NSStringFromClass([node class]) isEqualToString:@"ELMExpandableTextNode"]) return node;
    for (id child in DNYTNodeValue(node, @"subnodes")) {
        id found = DNYTFindExpandableText(child, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static NSString *DNYTNodeText(id node, NSUInteger depth) {
    if (node == nil || depth > 4) return nil;
    NSString *text = [DNYTNodeValue(node, @"attributedText") string];
    if (text.length != 0) return text;
    for (id child in DNYTNodeValue(node, @"subnodes")) {
        text = DNYTNodeText(child, depth + 1);
        if (text.length != 0) return text;
    }
    return nil;
}

@interface DNYTPostCopyHandler : NSObject <UIGestureRecognizerDelegate>
@end

@implementation DNYTPostCopyHandler
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (!DNYTMasterEnabled() || ![DNYTPreferenceObject(DNYTPostCopyTextKey) boolValue]) return NO;
    UIView *window = gesture.view;
    UIView *cell = [window hitTest:[gesture locationInView:window] withEvent:nil];
    while (cell != nil && ![NSStringFromClass(cell.class) isEqualToString:@"_ASCollectionViewCell"]) cell = cell.superview;
    return [NSStringFromClass([DNYTNodeValue(cell, @"node") class]) isEqualToString:@"YTCommentNode"];
}

- (void)pressed:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIView *window = gesture.view;
    CGPoint point = [gesture locationInView:window];
    UIView *cell = [window hitTest:point withEvent:nil];
    while (cell != nil && ![NSStringFromClass(cell.class) isEqualToString:@"_ASCollectionViewCell"]) cell = cell.superview;
    id cellNode = DNYTNodeValue(cell, @"node");
    if (![NSStringFromClass([cellNode class]) isEqualToString:@"YTCommentNode"]) return;
    id textNode = DNYTFindExpandableText(cellNode, 0);
    UIView *cellView = DNYTNodeValue(cellNode, @"view");
    SEL boundsSel = NSSelectorFromString(@"bounds");
    SEL convertSel = NSSelectorFromString(@"convertRect:toNode:");
    if (textNode == nil || cellView == nil || ![textNode respondsToSelector:convertSel]) return;
    CGRect bounds = ((CGRect (*)(id, SEL))objc_msgSend)(textNode, boundsSel);
    CGRect frame = ((CGRect (*)(id, SEL, CGRect, id))objc_msgSend)(textNode, convertSel, bounds, cellNode);
    frame = [cellView convertRect:CGRectInset(frame, -8.0, -8.0) toView:window];
    if (!CGRectContainsPoint(frame, point)) return;
    NSString *text = DNYTNodeText(textNode, 0);
    if (text.length == 0) return;
    [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:nil message:nil
                                                           preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Copy Text") style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = text;
        [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    }]];
    [menu addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView = window;
    menu.popoverPresentationController.sourceRect = CGRectMake(point.x, point.y, 1.0, 1.0);
    UIViewController *controller = ((UIWindow *)window).rootViewController;
    while (controller.presentedViewController != nil) controller = controller.presentedViewController;
    [controller presentViewController:menu animated:YES completion:nil];
}
@end

static DNYTPostCopyHandler *DNYTPostCopy;

static void DNYTAttachPostCopyGestures(void) {
    if (!DNYTMasterEnabled() || ![DNYTPreferenceObject(DNYTPostCopyTextKey) boolValue]) return;
    if (DNYTPostCopy == nil) DNYTPostCopy = [DNYTPostCopyHandler new];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (objc_getAssociatedObject(window, DNYTPostCopyGestureKey) != nil) continue;
            UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc]
                initWithTarget:DNYTPostCopy action:@selector(pressed:)];
            press.minimumPressDuration = 0.5;
            press.delegate = DNYTPostCopy;
            [window addGestureRecognizer:press];
            objc_setAssociatedObject(window, DNYTPostCopyGestureKey, press, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

void DNYTInstallPostImageSaverHooks(void) {
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, DNYTPreferencesDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(),
                           ^{ DNYTAttachPostCopyGestures(); });
        }];
    }
    DNYTInstallInstanceHook(
        @"YTImageZoomNode", @"didEnterVisibleState",
        (IMP)DNYTZoomNodeDidEnterVisibleState, &OriginalZoomNodeVisible);
}
