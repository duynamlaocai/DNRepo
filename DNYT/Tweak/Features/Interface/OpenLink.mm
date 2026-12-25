// Long-press the search button to open a YouTube link: the copied one, or one
// pasted into a box when the clipboard has none. Videos, playlists and
// channels are sent as YouTube's own commands, so they don't depend on the
// app's URL handler; other links go to it directly.
#import "OpenLink.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"
#import "../../UI/Notice.h"
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const void *DNYTOpenLinkGestureKey = &DNYTOpenLinkGestureKey;

static id DNYTOpenLinkMessage(NSString *className) {
    Class cls = NSClassFromString(className);
    return [cls respondsToSelector:@selector(message)]
        ? ((id (*)(id, SEL))objc_msgSend)(cls, @selector(message)) : nil;
}

static BOOL DNYTOpenLinkSet(id object, id value, NSString *key) {
    if (object == nil || value == nil) return NO;
    @try {
        [object setValue:value forKey:key];
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL DNYTOpenLinkIsYouTubeHost(NSString *host) {
    host = host.lowercaseString;
    return [host isEqualToString:@"youtu.be"] || [host isEqualToString:@"youtube.com"] ||
        [host hasSuffix:@".youtube.com"];
}

// "90", "1m30s", "1h2m3s" -> seconds.
static NSInteger DNYTOpenLinkSeconds(NSString *value) {
    if (value.length == 0) return 0;
    NSScanner *scanner = [NSScanner scannerWithString:value.lowercaseString];
    NSInteger total = 0;
    while (!scanner.isAtEnd) {
        NSInteger number = 0;
        if (![scanner scanInteger:&number]) break;
        NSString *unit = nil;
        [scanner scanCharactersFromSet:[NSCharacterSet characterSetWithCharactersInString:@"hms"] intoString:&unit];
        if ([unit isEqualToString:@"h"]) total += number * 3600;
        else if ([unit isEqualToString:@"m"]) total += number * 60;
        else total += number;
    }
    return MAX(0, total);
}

static NSURL *DNYTOpenLinkURLInText(NSString *text) {
    if (text.length == 0) return nil;
    NSDataDetector *detector = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil];
    for (NSTextCheckingResult *match in [detector matchesInString:text options:0
                                                            range:NSMakeRange(0, text.length)]) {
        if (DNYTOpenLinkIsYouTubeHost(match.URL.host)) return match.URL;
    }
    // A bare link without a scheme, like youtu.be/abc.
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURL *guess = [NSURL URLWithString:[@"https://" stringByAppendingString:trimmed]];
    return DNYTOpenLinkIsYouTubeHost(guess.host) ? guess : nil;
}

static id DNYTOpenLinkCommand(NSURL *URL) {
    NSURLComponents *parts = [NSURLComponents componentsWithURL:URL resolvingAgainstBaseURL:NO];
    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in parts.queryItems) {
        if (item.value != nil) query[item.name] = item.value;
    }
    NSArray<NSString *> *path = [URL.path.pathComponents filteredArrayUsingPredicate:
        [NSPredicate predicateWithFormat:@"SELF != '/'"]];
    NSString *videoID = query[@"v"];
    if ([URL.host.lowercaseString isEqualToString:@"youtu.be"] && path.count >= 1) videoID = path[0];
    if (path.count >= 2 && [@[@"shorts", @"live", @"embed", @"v"] containsObject:path[0].lowercaseString]) {
        videoID = path[1];
    }
    id command = DNYTOpenLinkMessage(@"YTICommand");
    if (command == nil) return nil;
    if (videoID.length == 11) {
        id endpoint = DNYTOpenLinkMessage(@"YTIWatchEndpoint");
        if (!DNYTOpenLinkSet(endpoint, videoID, @"videoId")) return nil;
        NSInteger start = DNYTOpenLinkSeconds(query[@"t"] ?: query[@"start"]);
        if (start > 0) DNYTOpenLinkSet(endpoint, @(start), @"startTimeSeconds");
        if (query[@"list"].length != 0) DNYTOpenLinkSet(endpoint, query[@"list"], @"playlistId");
        return DNYTOpenLinkSet(command, endpoint, @"watchEndpoint") ? command : nil;
    }
    NSString *browseID = nil;
    if (path.count >= 1 && [path[0].lowercaseString isEqualToString:@"playlist"] && query[@"list"].length != 0) {
        browseID = [@"VL" stringByAppendingString:query[@"list"]];
    } else if (path.count >= 2 && [path[0].lowercaseString isEqualToString:@"channel"] && [path[1] hasPrefix:@"UC"]) {
        browseID = path[1];
    }
    if (browseID == nil) return nil;
    id endpoint = DNYTOpenLinkMessage(@"YTIBrowseEndpoint");
    if (!DNYTOpenLinkSet(endpoint, browseID, @"browseId")) return nil;
    return DNYTOpenLinkSet(command, endpoint, @"browseEndpoint") ? command : nil;
}

static UIViewController *DNYTOpenLinkController(UIView *view) {
    for (UIResponder *responder = view; responder != nil; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UIViewController.class]) return (UIViewController *)responder;
    }
    return view.window.rootViewController;
}

static void DNYTOpenLinkURL(NSURL *URL, UIView *view) {
    id command = DNYTOpenLinkCommand(URL);
    Class eventClass = NSClassFromString(@"YTCommandResponderEvent");
    SEL eventSelector = @selector(eventWithCommand:fromView:displayTitle:firstResponder:);
    if (command != nil && [eventClass respondsToSelector:eventSelector]) {
        @try {
            id event = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
                eventClass, eventSelector, command, view, nil, DNYTOpenLinkController(view));
            if (event != nil) {
                ((void (*)(id, SEL))objc_msgSend)(event, @selector(send));
                DNYTDebugLog(@"openlink", @"sent command for %@", URL.absoluteString);
                return;
            }
        } @catch (__unused NSException *exception) {
        }
    }
    // Channel handles and anything else: hand the link to the app directly.
    id<UIApplicationDelegate> delegate = UIApplication.sharedApplication.delegate;
    if ([delegate respondsToSelector:@selector(application:openURL:options:)]) {
        [delegate application:UIApplication.sharedApplication openURL:URL options:@{}];
        DNYTDebugLog(@"openlink", @"handed %@ to the app", URL.absoluteString);
    }
}

void DNYTOpenYouTubeLink(NSURL *URL, UIView *view) {
    if (URL != nil) DNYTOpenLinkURL(URL, view);
}

static void DNYTOpenLinkAskForLink(UIView *view) {
    UIViewController *controller = DNYTOpenLinkController(view);
    while (controller.presentedViewController != nil) controller = controller.presentedViewController;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:DNYTLocalized(@"Open Link")
        message:DNYTLocalized(@"Paste a YouTube link.") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"youtube.com/watch?v=…";
        field.keyboardType = UIKeyboardTypeURL;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    __weak UIAlertController *weakAlert = alert;
    __weak UIView *weakView = view;
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Open")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSURL *URL = DNYTOpenLinkURLInText(weakAlert.textFields.firstObject.text);
        if (URL != nil) DNYTOpenLinkURL(URL, weakView);
    }]];
    [controller presentViewController:alert animated:YES completion:nil];
}

@interface DNYTOpenLinkTarget : NSObject <UIGestureRecognizerDelegate>
@end

@implementation DNYTOpenLinkTarget

+ (instancetype)shared {
    static DNYTOpenLinkTarget *target;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ target = [DNYTOpenLinkTarget new]; });
    return target;
}

// Off: the hold never starts, so the button works as it normally does.
- (BOOL)gestureRecognizerShouldBegin:(__unused UIGestureRecognizer *)gesture {
    return DNYTFeatureEnabled(@"DNYT.Preference.Navigation.HoldSearchOpenLink");
}

- (void)held:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    UIView *view = gesture.view;
    UIPasteboard *board = UIPasteboard.generalPasteboard;
    NSURL *URL = nil;
    if (board.hasURLs && DNYTOpenLinkIsYouTubeHost(board.URL.host)) URL = board.URL;
    if (URL == nil && board.hasStrings) URL = DNYTOpenLinkURLInText(board.string);
    DNYTDebugLog(@"openlink", @"held search, clipboard link=%@", URL.absoluteString ?: @"none");
    if (URL != nil) {
        [[UIImpactFeedbackGenerator.alloc initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        DNYTOpenLinkURL(URL, view);
    } else {
        DNYTOpenLinkAskForLink(view);
    }
}

@end

void DNYTAttachOpenLink(UIView *searchButton) {
    if (![searchButton isKindOfClass:UIView.class]) return;
    if (objc_getAssociatedObject(searchButton, DNYTOpenLinkGestureKey) != nil) return;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc]
        initWithTarget:DNYTOpenLinkTarget.shared action:@selector(held:)];
    hold.minimumPressDuration = 0.45;
    hold.delegate = DNYTOpenLinkTarget.shared;
    [searchButton addGestureRecognizer:hold];
    objc_setAssociatedObject(searchButton, DNYTOpenLinkGestureKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Open Copied Link: when YouTube comes to the front with a new YouTube link
// on the clipboard, offer to open it. Each link is offered once.
static NSString *const DNYTCopiedLinkKey = @"DNYT.OpenCopiedLink.Last";

static UIView *DNYTCopiedLinkHostView(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window.rootViewController.view ?: window;
        }
    }
    return nil;
}

static void DNYTOfferCopiedLink(void) {
    UIPasteboard *board = UIPasteboard.generalPasteboard;
    NSURL *URL = nil;
    if (board.hasURLs && DNYTOpenLinkIsYouTubeHost(board.URL.host)) URL = board.URL;
    if (URL == nil && board.hasStrings) URL = DNYTOpenLinkURLInText(board.string);
    if (URL == nil) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([URL.absoluteString isEqualToString:[defaults stringForKey:DNYTCopiedLinkKey]]) return;
    [defaults setObject:URL.absoluteString forKey:DNYTCopiedLinkKey];
    DNYTDebugLog(@"openlink", @"copied link %@", URL.absoluteString);
    DNYTShowYouTubeConfirmation(DNYTLocalized(@"Open Copied Link?"), URL.absoluteString,
                                  DNYTLocalized(@"Open"), ^{
        UIView *view = DNYTCopiedLinkHostView();
        if (view != nil) DNYTOpenLinkURL(URL, view);
    });
}

void DNYTWatchCopiedLinks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            if (!DNYTFeatureEnabled(@"DNYT.Preference.Navigation.OpenCopiedLink")) return;
            // Only read the clipboard (which iOS may ask about) when it holds a link.
            UIPasteboard *board = UIPasteboard.generalPasteboard;
            NSSet *patterns = [NSSet setWithObject:UIPasteboardDetectionPatternProbableWebURL];
            [board detectPatternsForPatterns:patterns completionHandler:^(NSSet *found, NSError *error) {
                if (error != nil || found.count == 0) return;
                dispatch_async(dispatch_get_main_queue(), ^{ DNYTOfferCopiedLink(); });
            }];
        }];
    });
}
