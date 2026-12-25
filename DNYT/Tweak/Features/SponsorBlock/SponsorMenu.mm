#import "SponsorPreferences.h"
#import "../Downloads/DownloadLog.h"
#import "../Interface/AiSList.h"
#import "../../DNYT.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../UI/OverlayButtonHost.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>

extern id DNYTSponsorActiveController(void);
extern NSString *DNYTSponsorActiveVideoID(void);
extern NSArray *DNYTSponsorActiveSegments(void);
extern double DNYTSponsorActiveTime(void);
extern double DNYTSponsorActiveDuration(void);
extern void DNYTSponsorSeekActive(double time);
extern NSString *DNYTSponsorActiveHandle(void);
extern void DNYTSponsorSetActiveHandle(NSString *handle);

static NSString * const DNYTSponsorButtonKey = @"DNYT.Preference.SponsorBlock.OverlayButton";
static NSString * const DNYTSponsorWhitelistKey = @"DNYT.Preference.SponsorBlock.Whitelist";
static NSString * const DNYTSponsorUserIDKey = @"DNYT.SponsorBlock.UserID";

NSString *DNYTSponsorUserID(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *stored = [defaults stringForKey:DNYTSponsorUserIDKey];
    if (stored.length >= 30) return stored;
    NSString *generated = [[NSString stringWithFormat:@"%@%@", NSUUID.UUID.UUIDString, NSUUID.UUID.UUIDString]
        stringByReplacingOccurrencesOfString:@"-" withString:@""];
    [defaults setObject:generated forKey:DNYTSponsorUserIDKey];
    return generated;
}

static NSString *DNYTSponsorTimeText(double seconds) {
    NSInteger total = (NSInteger)floor(MAX(seconds, 0.0));
    NSInteger hours = total / 3600;
    NSInteger minutes = (total / 60) % 60;
    NSInteger secs = total % 60;
    if (hours > 0) return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours, (long)minutes, (long)secs];
    return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes, (long)secs];
}

static NSString *DNYTSponsorTitleForCategory(NSString *category) {
    for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
        if ([definition[@"id"] isEqualToString:category]) return definition[@"title"];
    }
    return category;
}

static UIImage *DNYTSponsorIcon(NSString *symbol) {
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:19.0 weight:UIImageSymbolWeightRegular];
    UIImage *glyph = [UIImage systemImageNamed:symbol withConfiguration:configuration];
    if (glyph == nil) return [UIImage new];
    CGSize canvas = CGSizeMake(24.0, 24.0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    UIImage *image = [[[UIGraphicsImageRenderer alloc] initWithSize:canvas format:format]
        imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        CGSize size = glyph.size;
        [glyph drawInRect:CGRectMake((canvas.width - size.width) / 2.0, (canvas.height - size.height) / 2.0,
                                     size.width, size.height)];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

static NSDictionary *DNYTSponsorAction(NSString *title, NSString *symbol, BOOL checked, dispatch_block_t handler) {
    return @{@"title": title, @"icon": DNYTSponsorIcon(symbol), @"check": @(checked), @"handler": [handler copy]};
}

static NSDictionary *DNYTSponsorValueAction(NSString *title, NSString *value, NSString *symbol,
                                              dispatch_block_t handler) {
    return @{@"title": title, @"value": value ?: @"", @"icon": DNYTSponsorIcon(symbol), @"handler": [handler copy]};
}

static NSDictionary *DNYTSponsorSubtitledAction(NSString *title, NSString *subtitle, NSString *symbol,
                                                  dispatch_block_t handler) {
    return @{@"title": title, @"subtitle": subtitle ?: @"", @"icon": DNYTSponsorIcon(symbol),
             @"handler": [handler copy]};
}

static void DNYTSponsorLater(dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

static void DNYTSponsorPost(NSString *path, NSDictionary *body, NSString *what,
                              void (^completion)(NSInteger status)) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[@"https://sponsor.ajay.app" stringByAppendingString:path]]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
            ? ((NSHTTPURLResponse *)response).statusCode : 0;
        NSString *text = data.length != 0 ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        DNYTDownloadLog(@"sponsor", @"%@ status=%ld", what, (long)status);
        DNYTDebugLog(@"sponsor", @"%@ response=%@ error=%@", what,
                       text.length > 300 ? [text substringToIndex:300] : (text ?: @"-"),
                       error.localizedDescription ?: @"-");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(status); });
    }] resume];
}

static void DNYTSponsorVote(NSDictionary *segment, BOOL up) {
    NSString *uuid = segment[@"uuid"];
    if (uuid.length == 0) {
        DNYTShowNotice(DNYTLocalized(@"This segment can't be voted on"));
        return;
    }
    DNYTSponsorPost(@"/api/voteOnSponsorTime",
                      @{@"UUID": uuid, @"userID": DNYTSponsorUserID(), @"type": @(up ? 1 : 0)},
                      up ? @"upvote" : @"downvote", ^(NSInteger status) {
        if (status == 200) DNYTShowNotice(DNYTLocalized(@"Vote sent"));
        else if (status == 429) DNYTShowNotice(DNYTLocalized(@"Too many votes. Try again later."));
        else DNYTShowNotice(DNYTLocalized(@"Could not send vote"));
    });
}

static void DNYTSponsorShowSegment(NSDictionary *segment, UIView *source) {
    double start = [segment[@"start"] doubleValue];
    double end = [segment[@"end"] doubleValue];
    NSString *title = [NSString stringWithFormat:@"%@ · %@ – %@", DNYTSponsorTitleForCategory(segment[@"category"]),
                       DNYTSponsorTimeText(start), DNYTSponsorTimeText(end)];
    DNYTPresentNativeSheet(title, nil, source, @[
        DNYTSponsorAction(DNYTLocalized(@"Upvote"), @"hand.thumbsup", NO, ^{ DNYTSponsorVote(segment, YES); }),
        DNYTSponsorAction(DNYTLocalized(@"Downvote"), @"hand.thumbsdown", NO, ^{ DNYTSponsorVote(segment, NO); }),
        DNYTSponsorAction(DNYTLocalized(@"Jump to Start"), @"arrow.uturn.backward", NO, ^{
            DNYTSponsorSeekActive(start);
        })
    ]);
}

static void DNYTSponsorShowSegments(UIView *source) {
    NSArray *segments = DNYTSponsorActiveSegments();
    if (segments.count == 0) {
        DNYTShowNotice(DNYTLocalized(@"No segments for this video"));
        return;
    }
    NSMutableArray *actions = [NSMutableArray array];
    for (NSDictionary *segment in segments) {
        NSString *subtitle = [NSString stringWithFormat:@"%@ – %@", DNYTSponsorTimeText([segment[@"start"] doubleValue]),
                              DNYTSponsorTimeText([segment[@"end"] doubleValue])];
        [actions addObject:DNYTSponsorSubtitledAction(DNYTSponsorTitleForCategory(segment[@"category"]), subtitle,
                                                        @"shield", ^{
            DNYTSponsorLater(^{ DNYTSponsorShowSegment(segment, source); });
        })];
    }
    DNYTPresentNativeSheet(DNYTLocalized(@"Available segments"), nil, source, actions);
}

static double DNYTSponsorMarkStart = -1.0;
static double DNYTSponsorMarkEnd = -1.0;
static NSString *DNYTSponsorMarkVideo;
static void DNYTSponsorResetMarks(void);

static void DNYTSponsorSubmit(NSString *category) {
    NSString *videoID = DNYTSponsorActiveVideoID();
    double start = DNYTSponsorMarkStart;
    double end = DNYTSponsorMarkEnd;
    if (videoID.length == 0 || start < 0.0 || end <= start) {
        DNYTShowNotice(DNYTLocalized(@"Mark a start and end first"));
        return;
    }
    NSDictionary *body = @{
        @"videoID": videoID,
        @"userID": DNYTSponsorUserID(),
        @"userAgent": [NSString stringWithFormat:@"DNYT/%@", DNYTVersion],
        @"videoDuration": @(DNYTSponsorActiveDuration()),
        @"segments": @[@{@"segment": @[@(start), @(end)], @"category": category, @"actionType": @"skip"}]
    };
    DNYTSponsorPost(@"/api/skipSegments", body, @"submit", ^(NSInteger status) {
        if (status == 200) {
            DNYTSponsorResetMarks();
            DNYTShowNotice(DNYTLocalized(@"Segment submitted"));
        } else if (status == 409) {
            DNYTShowNotice(DNYTLocalized(@"This segment was already submitted"));
        } else if (status == 429) {
            DNYTShowNotice(DNYTLocalized(@"Too many submissions. Try again later."));
        } else if (status == 400 || status == 403) {
            DNYTShowNotice(DNYTLocalized(@"SponsorBlock rejected this segment"));
        } else {
            DNYTShowNotice(DNYTLocalized(@"Could not reach SponsorBlock"));
        }
    });
}

static void DNYTSponsorPickCategory(UIView *source) {
    NSMutableArray *actions = [NSMutableArray array];
    for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
        NSString *category = definition[@"id"];
        if ([category isEqualToString:@"poi_highlight"]) continue;
        [actions addObject:DNYTSponsorAction(definition[@"title"], @"tag", NO, ^{ DNYTSponsorSubmit(category); })];
    }
    NSString *subtitle = [NSString stringWithFormat:@"%@ – %@", DNYTSponsorTimeText(DNYTSponsorMarkStart),
                          DNYTSponsorTimeText(DNYTSponsorMarkEnd)];
    DNYTPresentNativeSheet(DNYTLocalized(@"Choose a category"), subtitle, source, actions);
}

static __weak UIButton *DNYTSponsorButton;

static void DNYTSponsorRefreshButton(void) {
    UIButton *button = DNYTSponsorButton;
    BOOL marking = DNYTSponsorMarkStart >= 0.0 && [DNYTSponsorMarkVideo isEqualToString:DNYTSponsorActiveVideoID()];
    button.tintColor = marking ? UIColor.systemRedColor : UIColor.whiteColor;
}

static void DNYTSponsorResetMarks(void) {
    DNYTSponsorMarkStart = -1.0;
    DNYTSponsorMarkEnd = -1.0;
    DNYTSponsorRefreshButton();
}

static void DNYTSponsorToggleWhitelist(NSString *handle) {
    NSString *key = handle.lowercaseString;
    NSMutableArray *list = [[NSUserDefaults.standardUserDefaults arrayForKey:DNYTSponsorWhitelistKey] mutableCopy]
        ?: [NSMutableArray array];
    BOOL listed = [list containsObject:key];
    if (listed) [list removeObject:key];
    else [list addObject:key];
    [NSUserDefaults.standardUserDefaults setObject:list forKey:DNYTSponsorWhitelistKey];
    DNYTSponsorSetActiveHandle(handle);
    DNYTShowNotice(listed ? DNYTLocalized(@"Channel removed from whitelist")
                            : DNYTLocalized(@"SponsorBlock won't skip on this channel"));
}

static void DNYTSponsorPresentMenu(UIView *source, NSString *handle, NSString *channel, NSString *title) {
    NSString *videoID = DNYTSponsorActiveVideoID();
    if (![DNYTSponsorMarkVideo isEqualToString:videoID]) {
        DNYTSponsorMarkVideo = videoID;
        DNYTSponsorResetMarks();
    }
    NSArray *whitelist = [NSUserDefaults.standardUserDefaults arrayForKey:DNYTSponsorWhitelistKey];
    BOOL listed = handle.length != 0 && [whitelist containsObject:handle.lowercaseString];
    double now = DNYTSponsorActiveTime();
    NSMutableArray *actions = [NSMutableArray array];
    if (handle.length != 0) {
        [actions addObject:DNYTSponsorAction(listed ? DNYTLocalized(@"Remove from whitelist")
                                                      : DNYTLocalized(@"Whitelist this channel"),
                                               listed ? @"star.fill" : @"star", NO, ^{
            DNYTSponsorToggleWhitelist(handle);
        })];
    }
    NSUInteger count = DNYTSponsorActiveSegments().count;
    [actions addObject:DNYTSponsorValueAction(DNYTLocalized(@"Available segments"),
                                                [NSString stringWithFormat:@"%lu", (unsigned long)count], @"list.bullet", ^{
        DNYTSponsorLater(^{ DNYTSponsorShowSegments(source); });
    })];
    if (DNYTSponsorMarkStart < 0.0) {
        [actions addObject:DNYTSponsorValueAction(DNYTLocalized(@"Start a segment here"), DNYTSponsorTimeText(now),
                                                    @"arrow.right.to.line", ^{
            DNYTSponsorMarkStart = DNYTSponsorActiveTime();
            DNYTSponsorMarkEnd = -1.0;
            DNYTSponsorRefreshButton();
            DNYTShowNotice(DNYTLocalized(@"Start marked. Tap the shield again where it ends."));
        })];
    } else {
        double start = DNYTSponsorMarkStart;
        [actions addObject:DNYTSponsorValueAction(DNYTLocalized(@"End the segment here"),
            [NSString stringWithFormat:@"%@ – %@", DNYTSponsorTimeText(start), DNYTSponsorTimeText(now)],
            @"arrow.left.to.line", ^{
            double end = DNYTSponsorActiveTime();
            if (end <= DNYTSponsorMarkStart + 0.5) {
                DNYTShowNotice(DNYTLocalized(@"The end has to be after the start"));
                return;
            }
            DNYTSponsorMarkEnd = end;
            DNYTSponsorLater(^{ DNYTSponsorPickCategory(source); });
        })];
        [actions addObject:DNYTSponsorAction(DNYTLocalized(@"Cancel the segment"), @"xmark", NO, ^{
            DNYTSponsorResetMarks();
        })];
    }
    DNYTPresentNativeSheet(channel.length != 0 ? channel : @"SponsorBlock", title.length != 0 ? title : handle,
                             source, actions);
}

@interface DNYTSponsorMenuTarget : NSObject
+ (instancetype)shared;
- (void)open:(UIButton *)sender;
@end

@implementation DNYTSponsorMenuTarget
+ (instancetype)shared {
    static DNYTSponsorMenuTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ target = [DNYTSponsorMenuTarget new]; });
    return target;
}

- (void)open:(UIButton *)sender {
    NSString *videoID = DNYTSponsorActiveVideoID();
    NSString *handle = DNYTSponsorActiveHandle();
    (void)handle;
    if (videoID.length == 0) {
        DNYTSponsorPresentMenu(sender, nil, nil, nil);
        return;
    }
    __weak UIButton *weakSender = sender;
    DNYTLookupChannelHandle(videoID, ^(NSString *found, NSString *channel, NSString *title) {
        if (found.length != 0) DNYTSponsorSetActiveHandle(found);
        DNYTSponsorPresentMenu(weakSender, found, channel, title);
    });
}
@end

void DNYTInstallSponsorMenu(void) {
    DNYTRegisterOverlayConfigurator(@"sponsorblock", ^(__unused UIView *overlay, UIStackView *stack) {
        UIButton *button = DNYTOverlayButton(stack, @"DNYT SponsorBlock", @"shield",
                                               DNYTSponsorMenuTarget.shared, @selector(open:));
        UIImageSymbolConfiguration *configuration =
            [UIImageSymbolConfiguration configurationWithPointSize:20.0 weight:UIImageSymbolWeightMedium];
        [button setImage:[[UIImage systemImageNamed:@"shield.lefthalf.filled" withConfiguration:configuration]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
        button.hidden = !DNYTFeatureEnabled(DNYTSponsorButtonKey);
        DNYTSponsorButton = button;
        DNYTSponsorRefreshButton();
    });
}
