#import "../../DNYT.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>



static IMP OriginalCommentNodeDidLoad;
static IMP OriginalCommentViewSetNode;
static IMP OriginalCommentUIViewDidMove;
static IMP OriginalCommentNodeSetFrame;
static const void *DNYTStoredCommentAssociation = &DNYTStoredCommentAssociation;
static const void *DNYTCommentTextAssociation = &DNYTCommentTextAssociation;
static const void *DNYTCommentNodeAssociation = &DNYTCommentNodeAssociation;
static const void *DNYTCommentGestureAssociation = &DNYTCommentGestureAssociation;

static id DNYTObjectMessage(id receiver, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    return receiver != nil && [receiver respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(receiver, selector) : nil;
}

static NSString *DNYTCleanCommentText(NSString *text) {
    if (![text isKindOfClass:NSString.class]) {
        return nil;
    }
    NSString *cleaned = [text stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return cleaned.length == 0 ? nil : cleaned;
}

static BOOL DNYTIsCommentToken(NSString *token) {
    NSString *lower = token.lowercaseString;
    return [lower containsString:@"comment"] ||
           [lower containsString:@"id_ui_comment_cell"];
}

static BOOL DNYTIsCommentTextToken(NSString *token) {
    NSString *lower = token.lowercaseString;
    return [lower containsString:@"comment_content"] ||
           [lower containsString:@"comment_text"] ||
           [lower containsString:@"comment_body"];
}

static NSString *DNYTCommentTextInNode(id node, NSUInteger depth) {
    if (node == nil || depth > 16) {
        return nil;
    }
    NSString *stored = DNYTCleanCommentText(
        objc_getAssociatedObject(node, DNYTCommentTextAssociation)
    );
    if (stored.length != 0) {
        return stored;
    }
    NSString *identifier = DNYTObjectMessage(node, @"accessibilityIdentifier");
    NSString *description = [node description];
    id attributedText = DNYTObjectMessage(node, @"attributedText");
    NSString *text = DNYTCleanCommentText(
        DNYTObjectMessage(attributedText, @"string")
    );
    if (text.length != 0 && DNYTIsCommentTextToken(
        [NSString stringWithFormat:@"%@ %@", identifier ?: @"", description ?: @""])) {
        return text;
    }
    NSArray *children = DNYTObjectMessage(node, @"subnodes");
    if (![children isKindOfClass:NSArray.class]) {
        children = DNYTObjectMessage(node, @"children");
    }
    for (id child in children) {
        NSString *candidate = DNYTCommentTextInNode(child, depth + 1);
        if (candidate.length != 0) {
            return candidate;
        }
    }
    return nil;
}

static NSString *DNYTTextFromView(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) {
        return DNYTCleanCommentText(((UILabel *)view).text);
    }
    if ([view isKindOfClass:UITextView.class]) {
        return DNYTCleanCommentText(((UITextView *)view).text);
    }
    NSString *label = DNYTCleanCommentText(view.accessibilityLabel);
    return [view isKindOfClass:UIControl.class] ? nil : label;
}

static NSString *DNYTCommentTextInView(UIView *view, BOOL exact,
                                         NSUInteger depth) {
    if (view == nil || depth > 16) {
        return nil;
    }
    NSString *stored = DNYTCleanCommentText(
        objc_getAssociatedObject(view, DNYTCommentTextAssociation)
    );
    if (stored.length != 0) {
        return stored;
    }
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        view.accessibilityIdentifier ?: @"",
        NSStringFromClass(view.class) ?: @"",
        [view description] ?: @""];
    NSString *ownText = DNYTTextFromView(view);
    if (ownText.length != 0 && (!exact || DNYTIsCommentTextToken(token))) {
        return ownText;
    }
    id node = objc_getAssociatedObject(view, DNYTCommentNodeAssociation);
    if (node == nil) {
        node = DNYTObjectMessage(view, @"keepalive_node");
    }
    NSString *nodeText = DNYTCommentTextInNode(node, 0);
    if (nodeText.length != 0) {
        return nodeText;
    }
    NSString *best = nil;
    for (UIView *subview in view.subviews) {
        NSString *candidate = DNYTCommentTextInView(subview, exact, depth + 1);
        if (candidate.length > best.length) {
            best = candidate;
        }
    }
    NSArray *elements = view.accessibilityElements;
    for (id element in elements) {
        NSString *identifier = DNYTObjectMessage(element, @"accessibilityIdentifier");
        NSString *label = DNYTCleanCommentText(
            DNYTObjectMessage(element, @"accessibilityLabel")
        );
        if (label.length != 0 &&
            (!exact || DNYTIsCommentTextToken(identifier ?: @"")) &&
            label.length > best.length) {
            best = label;
        }
    }
    return best;
}

static UIViewController *DNYTControllerForView(UIView *view) {
    UIResponder *responder = view;
    while (responder != nil) {
        if ([responder isKindOfClass:UIViewController.class]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    UIViewController *controller = view.window.rootViewController;
    while (controller.presentedViewController != nil) {
        controller = controller.presentedViewController;
    }
    return controller;
}

static NSString *DNYTStoredCommentForView(UIView *view) {
    for (UIView *candidate = view; candidate != nil;
         candidate = candidate.superview) {
        NSString *direct = objc_getAssociatedObject(
            candidate, DNYTStoredCommentAssociation);
        if ([direct isKindOfClass:NSString.class] && direct.length != 0) {
            return direct;
        }
        id node = objc_getAssociatedObject(candidate, DNYTCommentNodeAssociation);
        if (node == nil) node = DNYTObjectMessage(candidate, @"keepalive_node");
        for (NSUInteger depth = 0; node != nil && depth < 14; depth++) {
            NSString *stored = objc_getAssociatedObject(
                node, DNYTStoredCommentAssociation);
            if ([stored isKindOfClass:NSString.class] && stored.length != 0) {
                return stored;
            }
            node = DNYTObjectMessage(node, @"supernode");
        }
    }
    return nil;
}

static NSString *DNYTCommentTextForView(UIView *view) {
    NSString *stored = DNYTStoredCommentForView(view);
    if (stored.length != 0) return stored;
    UIView *candidate = view;
    for (NSUInteger depth = 0; candidate != nil && depth < 8; depth++) {
        NSString *text = DNYTCommentTextInView(candidate, YES, 0);
        if (text.length != 0) {
            return text;
        }
        candidate = candidate.superview;
    }
    return nil;
}

@interface DNYTCopyCommentTarget : NSObject
+ (instancetype)sharedTarget;
- (void)handleCopyComment:(UILongPressGestureRecognizer *)gesture;
@end

@implementation DNYTCopyCommentTarget
+ (instancetype)sharedTarget {
    static DNYTCopyCommentTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTCopyCommentTarget new]; });
    return target;
}

- (void)handleCopyComment:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || !DNYTMasterEnabled()) {
        return;
    }
    UIView *view = gesture.view;
    NSString *text = DNYTCommentTextForView(view);
    if (text.length == 0) {
        return;
    }
    UIImpactFeedbackGenerator *feedback =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [feedback impactOccurred];
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:nil
        message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [menu addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Copy Comment")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            UIPasteboard.generalPasteboard.string = text;
            UINotificationFeedbackGenerator *confirmation =
                [UINotificationFeedbackGenerator new];
            [confirmation notificationOccurred:UINotificationFeedbackTypeSuccess];
        }]];
    [menu addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView = view;
    menu.popoverPresentationController.sourceRect = view.bounds;
    UIViewController *controller = DNYTControllerForView(view);
    if (controller.presentedViewController == nil) {
        [controller presentViewController:menu animated:YES completion:nil];
    }
}
@end

static void DNYTAttachCommentGesture(UIView *view, id node) {
    if (view == nil) {
        return;
    }
    if (node != nil) {
        objc_setAssociatedObject(view, DNYTCommentNodeAssociation,
                                 node, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (objc_getAssociatedObject(view, DNYTCommentGestureAssociation) != nil) {
        return;
    }
    UILongPressGestureRecognizer *gesture = [[UILongPressGestureRecognizer alloc]
        initWithTarget:DNYTCopyCommentTarget.sharedTarget
                action:@selector(handleCopyComment:)];
    gesture.minimumPressDuration = 0.25;
    gesture.cancelsTouchesInView = NO;
    [view addGestureRecognizer:gesture];
    view.userInteractionEnabled = YES;
    objc_setAssociatedObject(view, DNYTCommentGestureAssociation,
                             gesture, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL DNYTIsCommentContainer(id node) {
    NSString *description = [node description];
    return [description containsString:@"id.ui.comment_cell"] ||
           [description containsString:@"id.ui.comment_thread"] ||
           [description containsString:@"comment_reply"];
}

static NSString *DNYTNodeIdentifier(id node) {
    NSString *identifier = DNYTObjectMessage(node, @"accessibilityIdentifier");
    if ([identifier isKindOfClass:NSString.class] && identifier.length != 0) {
        return identifier;
    }
    @try {
        id value = [node valueForKey:@"_accessibilityIdentifier"];
        return [value isKindOfClass:NSString.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DNYTStoreCommentOnContainers(id node, NSString *text) {
    id supernodes = DNYTObjectMessage(node, @"supernodes");
    NSArray *all = nil;
    if ([supernodes respondsToSelector:@selector(allObjects)]) {
        all = [supernodes allObjects];
    } else if ([supernodes isKindOfClass:NSArray.class]) {
        all = supernodes;
    }
    for (id container in all) {
        if (!DNYTIsCommentContainer(container)) continue;
        objc_setAssociatedObject(container, DNYTStoredCommentAssociation,
                                 text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        UIView *rendered = DNYTObjectMessage(container, @"view");
        if ([rendered isKindOfClass:UIView.class]) {
            objc_setAssociatedObject(rendered, DNYTStoredCommentAssociation,
                                     text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        return;
    }
}

static void DNYTCommentNodeSetFrame(id receiver, SEL selector, CGRect frame) {
    if (OriginalCommentNodeSetFrame != NULL) {
        ((void (*)(id, SEL, CGRect))OriginalCommentNodeSetFrame)(receiver, selector,
                                                                 frame);
    }
    NSString *identifier = DNYTNodeIdentifier(receiver);
    if (identifier.length == 0) return;
    if (![identifier isEqualToString:@"id.comment.content.label"]) return;
    id attributed = DNYTObjectMessage(receiver, @"attributedText");
    NSString *text = DNYTCleanCommentText(
        DNYTObjectMessage(attributed, @"string"));
    if (text.length == 0) return;
    DNYTStoreCommentOnContainers(receiver, text);
}

static void DNYTCommentNodeDidLoad(id receiver, SEL selector) {
    if (OriginalCommentNodeDidLoad != NULL) {
        ((void (*)(id, SEL))OriginalCommentNodeDidLoad)(receiver, selector);
    }
    NSString *identifier = DNYTObjectMessage(receiver, @"accessibilityIdentifier");
    NSString *token = [NSString stringWithFormat:@"%@ %@",
        identifier ?: @"", [receiver description] ?: @""];
    if (!DNYTIsCommentTextToken(token)) {
        return;
    }
    id attributedText = DNYTObjectMessage(receiver, @"attributedText");
    NSString *text = DNYTCleanCommentText(
        DNYTObjectMessage(attributedText, @"string")
    );
    if (text.length == 0) {
        return;
    }
    objc_setAssociatedObject(receiver, DNYTCommentTextAssociation,
                             text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    UIView *renderedView = DNYTObjectMessage(receiver, @"view");
    if ([renderedView isKindOfClass:UIView.class]) {
        objc_setAssociatedObject(renderedView, DNYTCommentTextAssociation,
                                 text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        DNYTAttachCommentGesture(renderedView, receiver);
    }
    id parent = DNYTObjectMessage(receiver, @"yogaParent");
    for (NSUInteger depth = 0; parent != nil && depth < 16; depth++) {
        if (DNYTIsCommentToken([parent description])) {
            objc_setAssociatedObject(parent, DNYTCommentTextAssociation,
                                     text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        parent = DNYTObjectMessage(parent, @"yogaParent");
    }
}

static void DNYTCommentViewSetNode(UIView *receiver, SEL selector, id node) {
    if (OriginalCommentViewSetNode != NULL) {
        ((void (*)(id, SEL, id))OriginalCommentViewSetNode)(receiver, selector, node);
    }
    DNYTProfileConsiderDisplayView(receiver, node);
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        NSStringFromClass(receiver.class) ?: @"",
        [receiver description] ?: @"", [node description] ?: @""];
    NSString *text = DNYTCommentTextInNode(node, 0);
    BOOL tokenMatch = DNYTIsCommentToken(token);
    if (tokenMatch || text.length != 0) {
        DNYTAttachCommentGesture(receiver, node);
    }
}

static void DNYTCommentUIViewDidMove(UIView *receiver, SEL selector) {
    if (OriginalCommentUIViewDidMove != NULL) {
        ((void (*)(id, SEL))OriginalCommentUIViewDidMove)(receiver, selector);
    }
    NSString *token = [NSString stringWithFormat:@"%@ %@ %@",
        NSStringFromClass(receiver.class) ?: @"",
        receiver.accessibilityIdentifier ?: @"",
        [receiver description] ?: @""];
    if (DNYTIsCommentToken(token)) {
        DNYTAttachCommentGesture(receiver,
            DNYTObjectMessage(receiver, @"keepalive_node"));
    }
}

void DNYTInstallCopyCommentHooks(void) {
    DNYTInstallInstanceHook(@"ASDisplayNode", @"didLoad",
        (IMP)DNYTCommentNodeDidLoad, &OriginalCommentNodeDidLoad);
    DNYTInstallInstanceHook(@"_ASDisplayView", @"setKeepalive_node:",
        (IMP)DNYTCommentViewSetNode, &OriginalCommentViewSetNode);
    DNYTInstallInstanceHook(@"UIView", @"didMoveToWindow",
        (IMP)DNYTCommentUIViewDidMove, &OriginalCommentUIViewDidMove);
    DNYTInstallInstanceHook(@"ASDisplayNode", @"setFrame:",
        (IMP)DNYTCommentNodeSetFrame, &OriginalCommentNodeSetFrame);
}
