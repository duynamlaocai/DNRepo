#import "../../DNYT.h"
#import "StreamResolver.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../../UI/Assets.h"
#import "DownloadCoordinator.h"
#import "DownloadPlaylists.h"
#import "DownloadLog.h"
#import "SABRDownloader.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTPlaylistDownloadKey =
    @"DNYT.Preference.Downloads.PlaylistEnabled";
static NSInteger const DNYTPlaylistButtonTag = 0x59544B50;

static IMP OriginalPlaylistContents;
static IMP OriginalPlaylistHeaderModel;

static NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *DNYTPlaylistItems;
static NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *DNYTPlaylistSeen;
static NSString *DNYTCurrentPlaylistID;
static __weak UIViewController *DNYTPlaylistBrowseController;
static NSString *DNYTCurrentPlaylistTitle;

static NSArray<NSDictionary *> *DNYTCurrentPlaylistItems(void);

static BOOL DNYTPlaylistDownloadEnabled(void) {
    return DNYTDownloadsEnabled() &&
        DNYTFeatureEnabled(DNYTPlaylistDownloadKey);
}

static id DNYTPlaylistValue(id object, NSString *name) {
    if (object == nil) return nil;
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *DNYTPlaylistText(id value) {
    if ([value isKindOfClass:NSString.class]) return value;
    for (NSString *name in @[@"text", @"simpleText", @"string"]) {
        id nested = DNYTPlaylistValue(value, name);
        if ([nested isKindOfClass:NSString.class]) return nested;
    }
    return nil;
}

static id DNYTPlaylistVideoRenderer(id entry) {
    id direct = DNYTPlaylistValue(entry, @"playlistVideoRenderer");
    if (direct != nil) return direct;
    if (DNYTPlaylistValue(entry, @"videoId") != nil) return entry;
    for (NSString *name in @[@"playlistPanelVideoRenderer", @"videoRenderer",
                             @"compactVideoRenderer", @"gridVideoRenderer"]) {
        id nested = DNYTPlaylistValue(entry, name);
        if (nested != nil) return nested;
    }
    return nil;
}

static void DNYTRecordPlaylistItem(NSString *playlistID, id renderer) {
    NSString *videoID = DNYTPlaylistText(DNYTPlaylistValue(renderer, @"videoId"));
    if (videoID.length == 0) return;
    NSMutableSet<NSString *> *seen = DNYTPlaylistSeen[playlistID];
    if (seen == nil) {
        seen = [NSMutableSet set];
        DNYTPlaylistSeen[playlistID] = seen;
        DNYTPlaylistItems[playlistID] = [NSMutableArray array];
    }
    if ([seen containsObject:videoID]) return;
    [seen addObject:videoID];
    NSString *title = DNYTPlaylistText(DNYTPlaylistValue(renderer, @"title"));
    NSString *author = DNYTPlaylistText(
        DNYTPlaylistValue(renderer, @"shortBylineText")) ?:
        DNYTPlaylistText(DNYTPlaylistValue(renderer, @"longBylineText"));
    [DNYTPlaylistItems[playlistID] addObject:@{
        @"videoId": videoID,
        @"title": title ?: videoID,
        @"author": author ?: @""
    }];
}

static NSArray *DNYTPlaylistContents(id receiver, SEL selector) {
    NSArray *items = OriginalPlaylistContents == NULL ? nil :
        ((id (*)(id, SEL))OriginalPlaylistContents)(receiver, selector);
    if (![items isKindOfClass:NSArray.class] || items.count == 0) return items;
    NSString *playlistID = DNYTPlaylistText(
        DNYTPlaylistValue(receiver, @"playlistId"));
    if (playlistID.length == 0) playlistID = DNYTCurrentPlaylistID;
    if (playlistID.length == 0) return items;
    NSUInteger before = DNYTPlaylistItems[playlistID].count;
    for (id entry in items) {
        id renderer = DNYTPlaylistVideoRenderer(entry);
        if (renderer != nil) DNYTRecordPlaylistItem(playlistID, renderer);
    }
    NSUInteger after = DNYTPlaylistItems[playlistID].count;
    if (after != before) {
        DNYTCurrentPlaylistID = playlistID;
    }
    return items;
}

static void DNYTPlaylistHeaderModel(id receiver, SEL selector, id model) {
    if (OriginalPlaylistHeaderModel != NULL) {
        ((void (*)(id, SEL, id))OriginalPlaylistHeaderModel)(receiver, selector, model);
    }
    id renderer = DNYTPlaylistValue(model, @"playlistHeaderRenderer") ?: model;
    NSString *playlistID = DNYTPlaylistText(
        DNYTPlaylistValue(renderer, @"playlistId"));
    if (playlistID.length == 0) return;
    DNYTCurrentPlaylistID = playlistID;
    DNYTCurrentPlaylistTitle =
        DNYTPlaylistText(DNYTPlaylistValue(renderer, @"title")) ?: @"";
}

static NSMutableDictionary<NSString *, UIImage *> *DNYTPlaylistThumbnails;

static UIImage *DNYTPlaylistPlaceholderImage(void) {
    static UIImage *placeholder;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGSize size = CGSizeMake(80.0, 45.0);
        UIGraphicsBeginImageContextWithOptions(size, NO, 0.0);
        [[UIColor colorWithWhite:0.25 alpha:1.0] setFill];
        UIRectFill(CGRectMake(0.0, 0.0, size.width, size.height));
        placeholder = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    });
    return placeholder;
}

@interface DNYTPlaylistPickerController : UITableViewController
@property(nonatomic, copy) NSArray<NSDictionary *> *items;
@property(nonatomic, strong) NSMutableSet<NSString *> *selection;
@property(nonatomic, copy) void (^onDone)(NSSet<NSString *> *selection);
@end

@implementation DNYTPlaylistPickerController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = DNYTLocalized(@"Select videos");
    self.tableView.allowsMultipleSelection = YES;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:DNYTLocalized(@"Done")
                style:UIBarButtonItemStyleDone
               target:self
               action:@selector(finish)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:DNYTLocalized(@"Select all")
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(toggleAll)];
}

- (void)finish {
    if (self.onDone != nil) self.onDone(self.selection);
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)toggleAll {
    if (self.selection.count == self.items.count) {
        [self.selection removeAllObjects];
    } else {
        for (NSDictionary *item in self.items) {
            [self.selection addObject:item[@"videoId"]];
        }
    }
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.items.count;
}

- (CGFloat)tableView:(UITableView *)tableView
heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return 64.0;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"dnyt"];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"dnyt"];
    }
    NSDictionary *item = self.items[(NSUInteger)indexPath.row];
    cell.textLabel.text = item[@"title"];
    cell.textLabel.numberOfLines = 2;
    cell.detailTextLabel.text = item[@"author"];
    cell.accessoryType = [self.selection containsObject:item[@"videoId"]]
        ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.imageView.image = DNYTPlaylistPlaceholderImage();
    NSString *thumbnail = item[@"thumbnail"];
    NSString *videoID = item[@"videoId"];
    if (thumbnail.length != 0) {
        UIImage *cached = DNYTPlaylistThumbnails[videoID];
        if (cached != nil) {
            cell.imageView.image = cached;
        } else {
            __weak UITableView *weakTable = tableView;
            dispatch_async(dispatch_get_global_queue(
                DISPATCH_QUEUE_PRIORITY_LOW, 0), ^{
                NSData *data = [NSData dataWithContentsOfURL:
                    [NSURL URLWithString:thumbnail]];
                UIImage *image = data != nil ? [UIImage imageWithData:data] : nil;
                if (image == nil) return;
                dispatch_async(dispatch_get_main_queue(), ^{
                    DNYTPlaylistThumbnails[videoID] = image;
                    [weakTable reloadRowsAtIndexPaths:@[indexPath]
                                     withRowAnimation:UITableViewRowAnimationNone];
                });
            });
        }
    }
    return cell;
}

- (void)tableView:(UITableView *)tableView
didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = self.items[(NSUInteger)indexPath.row];
    NSString *videoID = item[@"videoId"];
    if ([self.selection containsObject:videoID]) {
        [self.selection removeObject:videoID];
    } else {
        [self.selection addObject:videoID];
    }
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    [tableView reloadRowsAtIndexPaths:@[indexPath]
                     withRowAnimation:UITableViewRowAnimationNone];
}

@end

static UIViewController *DNYTPlaylistTopController(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) window = candidate;
        }
    }
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController != nil) {
        controller = controller.presentedViewController;
    }
    return controller;
}

static UIViewController *DNYTOwningController(UIView *view) {
    UIResponder *responder = view;
    for (NSUInteger depth = 0; responder != nil && depth < 24; depth++) {
        if ([responder isKindOfClass:UIViewController.class]) {
            return (UIViewController *)responder;
        }
        responder = responder.nextResponder;
    }
    return nil;
}

static UIView *DNYTSheetAnchorForView(UIView *source) {
    if (source == nil || source.window == nil) return source;
    UIViewController *owner = DNYTOwningController(source);
    UIViewController *browse = DNYTPlaylistBrowseController;
    UIView *host = browse.viewIfLoaded ?: owner.viewIfLoaded;
    if (host == nil || host.window == nil) {
        host = DNYTPlaylistTopController().viewIfLoaded;
    }
    if (host == nil) return source;
    if ([source isDescendantOfView:host]) return source;
    static UIView *anchor;
    if (anchor == nil) {
        anchor = [[UIView alloc] initWithFrame:CGRectZero];
        anchor.userInteractionEnabled = NO;
        anchor.backgroundColor = UIColor.clearColor;
        anchor.accessibilityIdentifier = @"DNYT Sheet Anchor";
    }
    if (anchor.superview != host) {
        [anchor removeFromSuperview];
        [host addSubview:anchor];
    }
    anchor.frame = [source convertRect:source.bounds toView:host];
    [host sendSubviewToBack:anchor];
    return anchor;
}

static void DNYTWaitForIdleDownloads(NSUInteger attempt,
                                       dispatch_block_t next) {
    NSUInteger active = [DNYTDownloadCoordinator.sharedCoordinator activeJobCount];
    if (active == 0 || attempt > 1200) {
        if (attempt > 1200) {
            DNYTDownloadLog(@"playlist", @"idle wait timed out active=%lu",
                (unsigned long)active);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), next);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            DNYTWaitForIdleDownloads(attempt + 1, next);
        });
}

static void DNYTRunPlaylistQueue(NSArray<NSDictionary *> *queue,
                                   NSUInteger index,
                                   NSInteger quality,
                                   BOOL audioOnly,
                                   BOOL savesToPhotos,
                                   BOOL sharesFile,
                                   NSUInteger started,
                                   NSUInteger failed) {
    if (index >= queue.count) {
        DNYTDownloadLog(@"playlist", @"queue finished started=%lu failed=%lu",
            (unsigned long)started, (unsigned long)failed);
        NSString *message = failed == 0
            ? [NSString stringWithFormat:
                DNYTLocalized(@"Downloaded %lu videos"), (unsigned long)started]
            : [NSString stringWithFormat:
                DNYTLocalized(@"Downloaded %lu videos, %lu unavailable"),
                (unsigned long)started, (unsigned long)failed];
        if (started == 0 && failed != 0) {
            DNYTDiscardRestoredRequest();
            message = DNYTLocalized(
                @"Play any video once to refresh downloads, then try again.");
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTShowNotice(message);
            [DNYTDownloadCoordinator.sharedCoordinator
                flushBatchSharingFromView:nil];
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            [DNYTDownloadCoordinator.sharedCoordinator endBatchCaptions];
        });
        return;
    }
    NSDictionary *item = queue[index];
    NSString *videoID = item[@"videoId"];
    DNYTResolvePlayerResponse(videoID, ^(id playerResponse, NSError *error) {
        BOOL queued = NO;
        if (playerResponse != nil) {
            [DNYTStreamResolver setFallbackTitle:item[@"title"] author:item[@"author"] forResponse:playerResponse];
            queued = [DNYTDownloadCoordinator.sharedCoordinator
                enqueueDownloadForResponse:playerResponse
                                   quality:quality
                                 audioOnly:audioOnly
                             savesToPhotos:savesToPhotos
                                sharesFile:sharesFile];
        }
        DNYTDownloadLog(@"playlist", @"item %lu/%lu video=%@ queued=%d error=%@",
            (unsigned long)(index + 1), (unsigned long)queue.count, videoID,
            queued, error.localizedDescription ?: @"none");
        DNYTWaitForIdleDownloads(0, ^{
            DNYTRunPlaylistQueue(queue, index + 1, quality, audioOnly,
                savesToPhotos, sharesFile, started + (queued ? 1 : 0),
                failed + (queued ? 0 : 1));
        });
    });
}

static void DNYTStartPlaylistDownload(NSArray<NSDictionary *> *items,
                                        NSSet<NSString *> *selection,
                                        NSInteger quality,
                                        BOOL audioOnly,
                                        UIView *source,
                                        NSDictionary *group) {
    NSMutableArray<NSDictionary *> *picked = [NSMutableArray array];
    for (NSDictionary *item in items) {
        if (selection == nil || [selection containsObject:item[@"videoId"]]) {
            [picked addObject:item];
        }
    }
    if (picked.count == 0) {
        DNYTShowNotice(DNYTLocalized(@"No videos selected"));
        return;
    }
    // Downloading a playlist again only fetches what isn't saved yet in
    // this format.
    DNYTDownloadPlaylistStore *store = DNYTDownloadPlaylistStore.sharedStore;
    NSDictionary<NSString *, NSURL *> *library = [store libraryFilesByKey];
    NSMutableArray<NSDictionary *> *queue = [NSMutableArray array];
    for (NSDictionary *item in picked) {
        NSString *key = [store keyForVideoID:item[@"videoId"] audioOnly:audioOnly];
        if (library[key] == nil) [queue addObject:item];
    }
    DNYTDownloadLog(@"playlist", @"picked=%lu already saved=%lu",
        (unsigned long)picked.count, (unsigned long)(picked.count - queue.count));
    if (queue.count == 0) {
        if ([group[@"id"] length] != 0) {
            [store recordDownloadOfPlaylist:group[@"id"] title:group[@"title"]
                                   videoIDs:[picked valueForKey:@"videoId"] audioOnly:audioOnly];
        }
        DNYTShowNotice(DNYTLocalized(@"Already downloaded"));
        return;
    }
    if (!DNYTPlaybackTemplateReady()) {
        DNYTShowNotice(DNYTLocalized(
            @"Play any video once so DNYT can prepare downloads, then try again."));
        return;
    }
    DNYTDownloadLog(@"playlist", @"start count=%lu quality=%ld audioOnly=%d",
        (unsigned long)queue.count, (long)quality, audioOnly);
    [DNYTDownloadCoordinator.sharedCoordinator
        resolvePlaylistDestinationFromView:source
                                 audioOnly:audioOnly
                                      then:^(BOOL savesToPhotos,
                                             BOOL sharesFile) {
            DNYTShowNotice([NSString stringWithFormat:
                DNYTLocalized(@"Preparing %lu videos"),
                (unsigned long)queue.count]);
            if (!sharesFile && !savesToPhotos && [group[@"id"] length] != 0) {
                [DNYTDownloadPlaylistStore.sharedStore
                    recordDownloadOfPlaylist:group[@"id"]
                                       title:group[@"title"]
                                    videoIDs:[picked valueForKey:@"videoId"]
                                   audioOnly:audioOnly];
            }
            if (sharesFile) {
                [DNYTDownloadCoordinator.sharedCoordinator beginBatchSharing];
            }
            [DNYTDownloadCoordinator.sharedCoordinator beginBatchCaptions];
            DNYTWaitForIdleDownloads(0, ^{
                DNYTRunPlaylistQueue(queue, 0, quality, audioOnly,
                                       savesToPhotos, sharesFile, 0, 0);
            });
        }];
}

static void DNYTPresentCustomQualityMenu(UIView *source,
                                           NSArray<NSDictionary *> *items,
                                           NSSet<NSString *> *selection,
                                           NSDictionary *group) {
    DNYTDownloadCoordinator *coordinator =
        DNYTDownloadCoordinator.sharedCoordinator;
    NSArray<NSArray *> *heights = @[
        @[DNYTLocalized(@"Up to 1080p"), @1080],
        @[DNYTLocalized(@"Up to 720p"), @720],
        @[DNYTLocalized(@"Up to 480p"), @480],
        @[DNYTLocalized(@"Up to 360p"), @360]
    ];
    NSMutableArray *actions = [NSMutableArray array];
    for (NSArray *choice in heights) {
        NSInteger cap = [choice[1] integerValue];
        [actions addObject:[coordinator nativeSheetAction:choice[0]
            icon:@"play" handler:^{
                DNYTStartPlaylistDownload(items, selection, cap, NO, source, group);
            }]];
    }
    [coordinator presentPlaylistSheetWithTitle:DNYTLocalized(@"Maximum quality")
                                      subtitle:nil
                                    sourceView:DNYTSheetAnchorForView(source)
                                       actions:actions];
}

static void DNYTPresentQualityMenu(UIView *source,
                                     NSArray<NSDictionary *> *items,
                                     NSSet<NSString *> *selection,
                                     NSDictionary *group) {
    DNYTDownloadCoordinator *coordinator =
        DNYTDownloadCoordinator.sharedCoordinator;
    NSMutableArray *actions = [NSMutableArray array];
    [actions addObject:[coordinator nativeSheetAction:
        DNYTLocalized(@"Best available") icon:@"play" handler:^{
            DNYTStartPlaylistDownload(items, selection, 0, NO, source, group);
        }]];
    [actions addObject:[coordinator nativeSheetAction:
        DNYTLocalized(@"Custom quality") icon:@"chevron.right" handler:^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    DNYTPresentCustomQualityMenu(source, items, selection, group);
                });
        }]];
    [actions addObject:[coordinator nativeSheetAction:
        DNYTLocalized(@"Audio only") icon:@"music.note" handler:^{
            DNYTStartPlaylistDownload(items, selection, 0, YES, source, group);
        }]];
    [coordinator presentPlaylistSheetWithTitle:DNYTLocalized(@"Download quality")
                                      subtitle:nil
                                    sourceView:DNYTSheetAnchorForView(source)
                                       actions:actions];
}

static NSString *DNYTPlaylistRunsText(NSDictionary *text) {
    if (![text isKindOfClass:NSDictionary.class]) return nil;
    if ([text[@"simpleText"] isKindOfClass:NSString.class]) return text[@"simpleText"];
    NSMutableString *out = [NSMutableString string];
    for (NSDictionary *run in text[@"runs"]) {
        if ([run isKindOfClass:NSDictionary.class] && [run[@"text"] isKindOfClass:NSString.class]) [out appendString:run[@"text"]];
    }
    return out.length != 0 ? out : nil;
}

static void DNYTAddPlaylistToken(NSMutableArray<NSString *> *tokens, id token, BOOL inList) {
    if (![token isKindOfClass:NSString.class] || [token length] == 0 || [tokens containsObject:token]) return;
    if (inList) [tokens insertObject:token atIndex:0];
    else [tokens addObject:token];
}

static void DNYTCollectPlaylistJSON(id node, NSMutableArray<NSDictionary *> *items, NSMutableSet<NSString *> *seen,
                                      NSMutableArray<NSString *> *tokens, BOOL inList, NSUInteger depth) {
    if (depth > 40) return;
    if ([node isKindOfClass:NSArray.class]) {
        for (id child in node) DNYTCollectPlaylistJSON(child, items, seen, tokens, inList, depth + 1);
        return;
    }
    if (![node isKindOfClass:NSDictionary.class]) return;
    if (node[@"compactVideoModel"] != nil) return;
    NSDictionary *context = node[@"videoWithContextModel"];
    if ([context isKindOfClass:NSDictionary.class]) {
        id url = nil;
        id title = nil;
        id author = nil;
        @try {
            NSDictionary *videoData = context[@"videoWithContextData"][@"videoData"];
            url = videoData[@"dragAndDropUrl"];
            NSDictionary *meta = videoData[@"lockupMetadata"][@"lockupMetadataViewModel"];
            title = meta[@"title"][@"content"];
            author = meta[@"metadata"][@"contentMetadataViewModel"][@"metadataRows"][0][@"metadataParts"][0][@"text"][@"content"];
        } @catch (__unused NSException *exception) {
        }
        NSString *videoID = nil;
        for (NSURLQueryItem *item in [url isKindOfClass:NSString.class] ? [NSURLComponents componentsWithString:url].queryItems : @[]) {
            if ([item.name isEqualToString:@"v"]) videoID = item.value;
        }
        if (videoID.length == 11 && ![seen containsObject:videoID]) {
            [seen addObject:videoID];
            [items addObject:@{
                @"videoId": videoID,
                @"title": [title isKindOfClass:NSString.class] ? title : videoID,
                @"author": [author isKindOfClass:NSString.class] ? author : @"",
                @"thumbnail": [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID]
            }];
        }
        return;
    }
    NSDictionary *nextData = node[@"nextContinuationData"];
    if ([nextData isKindOfClass:NSDictionary.class]) {
        DNYTAddPlaylistToken(tokens, nextData[@"continuation"], inList);
        return;
    }
    NSDictionary *lockup = node[@"lockupViewModel"];
    if ([lockup isKindOfClass:NSDictionary.class]) {
        NSString *videoID = lockup[@"contentId"];
        if ([lockup[@"contentType"] isEqual:@"LOCKUP_CONTENT_TYPE_VIDEO"] && [videoID isKindOfClass:NSString.class] &&
            ![seen containsObject:videoID]) {
            NSDictionary *meta = lockup[@"metadata"][@"lockupMetadataViewModel"];
            id title = nil;
            id author = nil;
            @try {
                title = meta[@"title"][@"content"];
                author = meta[@"metadata"][@"contentMetadataViewModel"][@"metadataRows"][0][@"metadataParts"][0][@"text"][@"content"];
            } @catch (__unused NSException *exception) {
            }
            [seen addObject:videoID];
            [items addObject:@{
                @"videoId": videoID,
                @"title": [title isKindOfClass:NSString.class] ? title : videoID,
                @"author": [author isKindOfClass:NSString.class] ? author : @"",
                @"thumbnail": [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID]
            }];
        }
        return;
    }
    NSDictionary *nextPage = node[@"continuationItemViewModel"];
    if ([nextPage isKindOfClass:NSDictionary.class]) {
        id token = nil;
        @try {
            token = nextPage[@"continuationCommand"][@"innertubeCommand"][@"continuationCommand"][@"token"];
        } @catch (__unused NSException *exception) {
        }
        DNYTAddPlaylistToken(tokens, token, inList);
        return;
    }
    NSDictionary *video = node[@"playlistVideoRenderer"];
    if ([video isKindOfClass:NSDictionary.class]) {
        NSString *videoID = video[@"videoId"];
        if ([videoID isKindOfClass:NSString.class] && ![seen containsObject:videoID]) {
            [seen addObject:videoID];
            [items addObject:@{
                @"videoId": videoID,
                @"title": DNYTPlaylistRunsText(video[@"title"]) ?: videoID,
                @"author": DNYTPlaylistRunsText(video[@"shortBylineText"]) ?: @"",
                @"thumbnail": [NSString stringWithFormat:@"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID]
            }];
        }
        return;
    }
    NSDictionary *more = node[@"continuationItemRenderer"];
    if ([more isKindOfClass:NSDictionary.class]) {
        DNYTAddPlaylistToken(tokens, more[@"continuationEndpoint"][@"continuationCommand"][@"token"], inList);
        return;
    }
    static NSSet<NSString *> *listKeys;
    if (listKeys == nil) listKeys = [NSSet setWithArray:@[@"itemSectionRenderer", @"itemSectionContinuation",
        @"playlistVideoListRenderer", @"playlistVideoListContinuation"]];
    for (NSString *key in (NSDictionary *)node) {
        BOOL childInList = inList || ([key isKindOfClass:NSString.class] && [listKeys containsObject:key]);
        DNYTCollectPlaylistJSON(((NSDictionary *)node)[key], items, seen, tokens, childInList, depth + 1);
    }
}

extern id DNYTLatestPlayerAuthorization;
extern NSString *DNYTPlayerOnBehalfOfUser(void);
static id DNYTRequestAuthorization;
static IMP OriginalAuthorizeCompletion;
static IMP OriginalAuthorizeCallback;

static void DNYTNoteAuthorization(id receiver, id request) {
    if (![request isKindOfClass:NSURLRequest.class]) return;
    NSString *host = ((NSURLRequest *)request).URL.host;
    if ([host containsString:@"youtube"]) DNYTRequestAuthorization = receiver;
}

static void DNYTAuthorizeCompletion(id receiver, SEL selector, id request, id handler) {
    DNYTNoteAuthorization(receiver, request);
    ((void (*)(id, SEL, id, id))OriginalAuthorizeCompletion)(receiver, selector, request, handler);
}

static void DNYTAuthorizeCallback(id receiver, SEL selector, id request, id callback) {
    DNYTNoteAuthorization(receiver, request);
    ((void (*)(id, SEL, id, id))OriginalAuthorizeCallback)(receiver, selector, request, callback);
}

// The signed-in account's "Bearer ..." header, from YouTube's own authorizer; nil when signed out.
NSString *DNYTYouTubeAuthHeader(void) {
    id auth = DNYTLatestPlayerAuthorization ?: DNYTRequestAuthorization;
    if (auth == nil) return nil;
    for (NSString *selectorName in @[@"accessToken", @"token", @"authToken", @"oauthToken"]) {
        SEL selector = NSSelectorFromString(selectorName);
        if (![auth respondsToSelector:selector]) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(auth, selector);
        if ([value isKindOfClass:NSString.class] && [value length] != 0)
            return [@"Bearer " stringByAppendingString:value];
    }
    SEL authorize = NSSelectorFromString(@"authorizeRequest:completionHandler:");
    if ([auth respondsToSelector:authorize]) {
        NSMutableURLRequest *probe = [NSMutableURLRequest requestWithURL:
            [NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/browse"]];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        ((void (*)(id, SEL, NSMutableURLRequest *, void (^)(NSError *)))objc_msgSend)(auth, authorize, probe,
            ^(__unused NSError *error) { dispatch_semaphore_signal(done); });
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)));
        NSString *header = [probe valueForHTTPHeaderField:@"Authorization"];
        if (header.length != 0) return header;
    }
    return nil;
}

static NSArray<NSDictionary *> *DNYTFetchPlaylistPages(NSString *playlistID, NSString *authHeader, NSUInteger *pagesOut) {
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSString *continuation = nil;
    NSMutableArray<NSString *> *fallbacks = [NSMutableArray array];
    NSMutableSet<NSString *> *tried = [NSMutableSet set];
    NSUInteger empty = 0;
    NSString *visitor = nil;
    NSString *pageID = authHeader.length != 0 ? DNYTPlayerOnBehalfOfUser() : nil;
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"21.40.5";
    NSString *agent = [NSString stringWithFormat:
        @"com.google.ios.youtube/%@ (iPhone16,2; U; CPU iOS 18_6 like Mac OS X; en_US)", version];
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.HTTPCookieStorage = nil;
    config.HTTPShouldSetCookies = NO;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSUInteger page = 0;
    for (; page < 200; page++) {
        NSMutableDictionary *client = [@{@"clientName": @"IOS", @"clientVersion": version, @"deviceMake": @"Apple",
            @"deviceModel": @"iPhone16,2", @"osName": @"iPhone", @"osVersion": @"18.6", @"hl": @"en", @"gl": @"US"} mutableCopy];
        if (visitor.length != 0) client[@"visitorData"] = visitor;
        NSMutableDictionary *context = [@{@"client": client} mutableCopy];
        if (authHeader.length != 0 && pageID.length != 0) context[@"user"] = @{@"onBehalfOfUser": pageID};
        NSMutableDictionary *body = [@{@"context": context} mutableCopy];
        if (page == 0) body[@"browseId"] = [playlistID hasPrefix:@"VL"] ? playlistID : [@"VL" stringByAppendingString:playlistID];
        else body[@"continuation"] = continuation;
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
            [NSURL URLWithString:@"https://youtubei.googleapis.com/youtubei/v1/browse?prettyPrint=false"]];
        request.HTTPMethod = @"POST";
        request.timeoutInterval = 20.0;
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [request setValue:agent forHTTPHeaderField:@"User-Agent"];
        [request setValue:@"5" forHTTPHeaderField:@"X-Youtube-Client-Name"];
        [request setValue:version forHTTPHeaderField:@"X-Youtube-Client-Version"];
        if (visitor.length != 0) [request setValue:visitor forHTTPHeaderField:@"X-Goog-Visitor-Id"];
        if (authHeader.length != 0) [request setValue:authHeader forHTTPHeaderField:@"Authorization"];
        if (authHeader.length != 0 && pageID.length != 0) [request setValue:pageID forHTTPHeaderField:@"X-Goog-PageId"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSData *data = nil;
        __block NSInteger status = 0;
        [[session dataTaskWithRequest:request
            completionHandler:^(NSData *result, NSURLResponse *response, __unused NSError *error) {
            data = result;
            if ([response isKindOfClass:NSHTTPURLResponse.class]) status = ((NSHTTPURLResponse *)response).statusCode;
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)));
        id json = data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class] || status >= 400) {
            DNYTDownloadLog(@"playlist", @"page %lu failed status=%ld bytes=%lu auth=%d", (unsigned long)page,
                              (long)status, (unsigned long)data.length, authHeader.length != 0);
            break;
        }
        id newVisitor = json[@"responseContext"][@"visitorData"];
        if ([newVisitor isKindOfClass:NSString.class] && [newVisitor length] != 0) visitor = newVisitor;
        NSUInteger before = items.count;
        NSMutableArray<NSString *> *tokens = [NSMutableArray array];
        DNYTCollectPlaylistJSON(json, items, seen, tokens, NO, 0);
        BOOL added = items.count != before;
        if (added) [fallbacks removeAllObjects];
        for (NSString *token in tokens.reverseObjectEnumerator) {
            if (![tried containsObject:token]) [fallbacks insertObject:token atIndex:0];
        }
        continuation = fallbacks.firstObject;
        if (continuation != nil) [fallbacks removeObjectAtIndex:0];
        NSString *alert = nil;
        id alerts = json[@"alerts"];
        if ([alerts isKindOfClass:NSArray.class] && [alerts count] != 0 && [[alerts firstObject] isKindOfClass:NSDictionary.class]) {
            NSDictionary *first = [alerts firstObject];
            NSDictionary *renderer = first[@"alertRenderer"] ?: first[@"alertWithButtonRenderer"];
            if ([renderer isKindOfClass:NSDictionary.class])
                alert = DNYTPlaylistRunsText(renderer[@"text"]) ?: DNYTPlaylistRunsText(renderer[@"title"]);
        }
        DNYTDebugLog(@"playlist", @"page %lu auth=%d status=%ld bytes=%lu added=%lu tokens=%lu alert=%@",
                          (unsigned long)page, authHeader.length != 0, (long)status, (unsigned long)data.length,
                          (unsigned long)(items.count - before), (unsigned long)tokens.count, alert ?: @"-");
        empty = added ? 0 : empty + 1;
        if (continuation.length == 0 || empty >= 2) {
            DNYTDownloadLog(@"playlist", @"page %lu end items=%lu", (unsigned long)page, (unsigned long)items.count);
            page++;
            break;
        }
        [tried addObject:continuation];
    }
    [session finishTasksAndInvalidate];
    if (pagesOut != NULL) *pagesOut = page;
    return items;
}

static void DNYTFetchFullPlaylist(NSString *playlistID, void (^completion)(NSArray<NSDictionary *> *items)) {
    if (playlistID.length == 0) {
        completion(nil);
        return;
    }
    BOOL personal = [playlistID isEqualToString:@"WL"] || [playlistID isEqualToString:@"LL"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSUInteger pages = 0;
        NSArray<NSDictionary *> *items = personal ? @[] : DNYTFetchPlaylistPages(playlistID, nil, &pages);
        if (items.count == 0) {
            NSString *header = DNYTYouTubeAuthHeader();
            DNYTDebugLog(@"playlist", @"auth personal=%d header=%d player=%d request=%d page=%d", personal,
                              header.length != 0, DNYTLatestPlayerAuthorization != nil,
                              DNYTRequestAuthorization != nil, DNYTPlayerOnBehalfOfUser().length != 0);
            if (header.length != 0) items = DNYTFetchPlaylistPages(playlistID, header, &pages);
            else DNYTDownloadLog(@"playlist", @"no auth header player=%d request=%d",
                                   DNYTLatestPlayerAuthorization != nil, DNYTRequestAuthorization != nil);
        }
        DNYTDownloadLog(@"playlist", @"fetched %lu items in %lu pages for %@", (unsigned long)items.count,
                          (unsigned long)pages, playlistID);
        dispatch_async(dispatch_get_main_queue(), ^{ completion(items.count != 0 ? items : nil); });
    });
}

static void DNYTShowPlaylistMenu(UIView *source, NSArray<NSDictionary *> *items);

static void DNYTPresentPlaylistMenu(UIView *source) {
    NSArray<NSDictionary *> *loaded = DNYTCurrentPlaylistItems();
    DNYTShowNotice(DNYTLocalized(@"Loading playlist…"));
    __weak UIView *weakSource = source;
    DNYTFetchFullPlaylist(DNYTCurrentPlaylistID, ^(NSArray<NSDictionary *> *full) {
        DNYTShowPlaylistMenu(weakSource, full.count >= loaded.count ? full : loaded);
    });
}

static void DNYTShowVideoListMenu(UIView *source, NSArray<NSDictionary *> *items,
                                    NSString *title, NSString *name,
                                    NSString *groupID) {
    NSDictionary *group = groupID.length != 0
        ? @{@"id": groupID, @"title": title ?: @""} : nil;
    DNYTDownloadCoordinator *coordinator =
        DNYTDownloadCoordinator.sharedCoordinator;
    NSMutableArray *actions = [NSMutableArray array];
    [actions addObject:[coordinator nativeSheetAction:
        [NSString stringWithFormat:DNYTLocalized(@"Download all of %@ (%lu)"),
            name, (unsigned long)items.count]
        icon:@"play" handler:^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    DNYTPresentQualityMenu(source, items, nil, group);
                });
        }]];
    [actions addObject:[coordinator nativeSheetAction:
        DNYTLocalized(@"Select videos") icon:@"doc.on.doc" handler:^{
            DNYTPlaylistPickerController *picker =
                [[DNYTPlaylistPickerController alloc]
                    initWithStyle:UITableViewStylePlain];
            picker.items = items;
            picker.selection = [NSMutableSet set];
            for (NSDictionary *item in items) {
                [picker.selection addObject:item[@"videoId"]];
            }
            picker.onDone = ^(NSSet<NSString *> *selection) {
                if (selection.count == 0) {
                    DNYTShowNotice(DNYTLocalized(@"No videos selected"));
                    return;
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        DNYTPresentQualityMenu(source, items, selection, group);
                    });
            };
            UINavigationController *navigation = [[UINavigationController alloc]
                initWithRootViewController:picker];
            [DNYTPlaylistTopController() presentViewController:navigation
                                                        animated:YES
                                                      completion:nil];
        }]];
    [coordinator presentPlaylistSheetWithTitle:title
        subtitle:[NSString stringWithFormat:DNYTLocalized(@"%lu videos"),
            (unsigned long)items.count]
        sourceView:DNYTSheetAnchorForView(source)
        actions:actions];
}

static void DNYTShowPlaylistMenu(UIView *source, NSArray<NSDictionary *> *items) {
    if (items.count == 0) {
        DNYTShowNotice(DNYTLocalized(
            @"Scroll the playlist once so DNYT can read it, then try again."));
        return;
    }
    const BOOL named = DNYTCurrentPlaylistTitle.length != 0;
    DNYTShowVideoListMenu(source, items,
        named ? DNYTCurrentPlaylistTitle : DNYTLocalized(@"Playlist"),
        named ? DNYTCurrentPlaylistTitle : DNYTLocalized(@"playlist"),
        DNYTCurrentPlaylistID);
}

void DNYTPresentVideoListDownloadMenu(NSArray<NSDictionary *> *items,
                                        NSString *title, UIView *source) {
    NSMutableArray<NSDictionary *> *list = [NSMutableArray array];
    for (NSDictionary *item in items) {
        NSString *videoID = item[@"videoId"];
        if (videoID.length == 0) continue;
        if ([item[@"thumbnail"] length] != 0) {
            [list addObject:item];
            continue;
        }
        NSMutableDictionary *copy = [item mutableCopy];
        copy[@"thumbnail"] = [NSString stringWithFormat:
            @"https://i.ytimg.com/vi/%@/mqdefault.jpg", videoID];
        [list addObject:copy];
    }
    if (list.count == 0) {
        DNYTShowNotice(DNYTLocalized(@"No videos selected"));
        return;
    }
    DNYTShowVideoListMenu(source, list, title, title,
        title.length != 0 ? [@"list:" stringByAppendingString:title] : nil);
}

@interface DNYTPlaylistButtonTarget : NSObject
+ (instancetype)shared;
- (void)tapped:(UIButton *)sender;
@end

@implementation DNYTPlaylistButtonTarget

+ (instancetype)shared {
    static DNYTPlaylistButtonTarget *shared;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ shared = [self new]; });
    return shared;
}

- (void)tapped:(UIButton *)sender {
    DNYTPresentPlaylistMenu(sender);
}

@end

static NSData *DNYTDecodeBlob(NSString *line) {
    NSRange marker = [line rangeOfString:@": \""];
    NSString *escaped = marker.location != NSNotFound
        ? [line substringFromIndex:NSMaxRange(marker)] : line;
    NSUInteger length = escaped.length;
    NSMutableData *bytes = [NSMutableData dataWithCapacity:length];
    NSUInteger index = 0;
    while (index < length) {
        unichar c = [escaped characterAtIndex:index];
        if (c != '\\' || index + 1 >= length) {
            if (c < 128) {
                unsigned char raw = (unsigned char)c;
                [bytes appendBytes:&raw length:1];
            } else {
                NSString *piece = [NSString stringWithCharacters:&c length:1];
                [bytes appendData:[piece dataUsingEncoding:NSUTF8StringEncoding]];
            }
            index++;
            continue;
        }
        unichar next = [escaped characterAtIndex:index + 1];
        unsigned char raw = 0;
        if (next == 'n') { raw = '\n'; index += 2; }
        else if (next == 't') { raw = '\t'; index += 2; }
        else if (next == 'r') { raw = '\r'; index += 2; }
        else if (next == '"') { raw = '"'; index += 2; }
        else if (next == '\\') { raw = '\\'; index += 2; }
        else if (next >= '0' && next <= '7') {
            NSUInteger digits = 0;
            int value = 0;
            while (digits < 3 && index + 1 + digits < length) {
                unichar digit = [escaped characterAtIndex:index + 1 + digits];
                if (digit < '0' || digit > '7') break;
                value = value * 8 + (digit - '0');
                digits++;
            }
            if (digits == 0) { raw = '\\'; index++; }
            else { raw = (unsigned char)(value & 0xFF); index += 1 + digits; }
        } else { raw = '\\'; index++; }
        [bytes appendBytes:&raw length:1];
    }
    return bytes;
}

static BOOL DNYTLooksLikeJunk(NSString *run) {
    static NSArray<NSString *> *phrases;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        phrases = @[@"SharePlay", @"Save to", @"Remove from", @"queue",
                    @"Play on", @"Action menu", @"Learn more", @"http", @"|",
                    @"%3D", @" views", @" ago", @"Delete", @"Download",
                    @"ytimg", @"googlevideo", @".eml"];
    });
    for (NSString *phrase in phrases) {
        if ([run containsString:phrase]) return YES;
    }
    return NO;
}

static NSString *DNYTTitleFromBlob(NSData *blob) {
    const unsigned char *bytes = (const unsigned char *)blob.bytes;
    NSUInteger length = blob.length;
    NSMutableDictionary<NSString *, NSNumber *> *counts =
        [NSMutableDictionary dictionary];
    for (NSUInteger index = 0; index + 1 < length; index++) {
        NSUInteger runLength = bytes[index];
        if (runLength < 6 || runLength > 120) continue;
        if (index + 1 + runLength > length) continue;
        NSString *run = [[NSString alloc]
            initWithBytes:bytes + index + 1
                   length:runLength
                 encoding:NSUTF8StringEncoding];
        if (run == nil) continue;
        if ([run rangeOfString:@" "].location == NSNotFound) continue;
        if ([run rangeOfString:@"_"].location != NSNotFound) continue;
        if (![run isEqualToString:[run stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet]]) {
            continue;
        }
        BOOL control = NO;
        for (NSUInteger i = 0; i < run.length; i++) {
            if ([run characterAtIndex:i] < 32) { control = YES; break; }
        }
        if (control || DNYTLooksLikeJunk(run)) continue;
        counts[run] = @(counts[run].integerValue + 1);
    }
    NSString *best = nil;
    for (NSString *run in counts) {
        if (counts[run].integerValue < 2) continue;
        if (run.length > best.length) best = run;
    }
    return best;
}

static NSArray<NSDictionary *> *DNYTExtractPlaylistItems(id model) {
    if (model == nil) return @[];
    NSString *dump = nil;
    @try {
        dump = [model description];
    } @catch (__unused NSException *exception) {
        return @[];
    }
    if (dump.length == 0) return @[];
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression
            regularExpressionWithPattern:@"\\\\n\\\\013([A-Za-z0-9_-]{11})"
                                 options:0
                                   error:NULL];
    });
    NSMutableArray<NSDictionary *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *line in [dump componentsSeparatedByString:@"\n"]) {
        NSArray<NSTextCheckingResult *> *matches = [expression
            matchesInString:line options:0 range:NSMakeRange(0, line.length)];
        if (matches.count == 0) continue;
        NSString *videoID = nil;
        for (NSTextCheckingResult *candidate in matches) {
            NSString *identifier =
                [line substringWithRange:[candidate rangeAtIndex:1]];
            if ([line containsString:[NSString stringWithFormat:
                    @"i.ytimg.com/vi/%@", identifier]]) {
                videoID = identifier;
                break;
            }
        }
        if (videoID == nil || [seen containsObject:videoID]) continue;
        [seen addObject:videoID];
        NSString *title = DNYTTitleFromBlob(DNYTDecodeBlob(line));
        [items addObject:@{
            @"videoId": videoID,
            @"title": title.length != 0 ? title : videoID,
            @"thumbnail": [NSString stringWithFormat:
                @"https://i.ytimg.com/vi/%@/hqdefault.jpg", videoID]
        }];
    }
    static NSRegularExpression *titleExpression;
    static dispatch_once_t titleToken;
    dispatch_once(&titleToken, ^{
        titleExpression = [NSRegularExpression
            regularExpressionWithPattern:@"page_title:\\s*\"([^\"]{1,120})\""
                                 options:0
                                   error:NULL];
    });
    NSTextCheckingResult *titleMatch = [titleExpression
        firstMatchInString:dump options:0 range:NSMakeRange(0, dump.length)];
    if (titleMatch != nil) {
        DNYTCurrentPlaylistTitle =
            [dump substringWithRange:[titleMatch rangeAtIndex:1]];
    }
    return items;
}

static NSArray<NSDictionary *> *DNYTCurrentPlaylistItems(void) {
    NSString *playlistID = DNYTCurrentPlaylistID;
    UIViewController *browse = DNYTPlaylistBrowseController;
    NSArray<NSDictionary *> *found = nil;
    for (NSString *name in @[@"response", @"model", @"browseResponse"]) {
        id model = DNYTPlaylistValue(browse, name);
        NSArray<NSDictionary *> *items = DNYTExtractPlaylistItems(model);
        if (items.count != 0) { found = items; break; }
    }
    if (playlistID.length == 0) return found ?: @[];
    NSMutableArray<NSDictionary *> *cached = DNYTPlaylistItems[playlistID];
    if (cached == nil) {
        cached = [NSMutableArray array];
        DNYTPlaylistItems[playlistID] = cached;
        DNYTPlaylistSeen[playlistID] = [NSMutableSet set];
    }
    NSMutableSet<NSString *> *seen = DNYTPlaylistSeen[playlistID];
    for (NSDictionary *item in found) {
        NSString *videoID = item[@"videoId"];
        if ([seen containsObject:videoID]) continue;
        [seen addObject:videoID];
        [cached addObject:item];
    }
    return [cached copy];
}

static IMP OriginalBrowseAppear;

static void DNYTRefreshHeaderBars(UIView *root);

static IMP OriginalBrowseDisappear;

static void DNYTBrowseDisappear(UIViewController *receiver, SEL selector,
                                  BOOL animated) {
    if (OriginalBrowseDisappear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalBrowseDisappear)(receiver, selector,
                                                            animated);
    }
    if (DNYTPlaylistBrowseController != nil &&
        DNYTPlaylistBrowseController != receiver) {
        return;
    }
    DNYTCurrentPlaylistID = nil;
    DNYTPlaylistBrowseController = nil;
    DNYTRefreshHeaderBars(receiver.view.window ?: receiver.view);
}

static void DNYTBrowseAppear(UIViewController *receiver, SEL selector,
                               BOOL animated) {
    if (OriginalBrowseAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalBrowseAppear)(receiver, selector,
                                                        animated);
    }
    id value = DNYTPlaylistValue(receiver, @"browseIdentifier");
    NSString *browseID = [value isKindOfClass:NSString.class] ? value : nil;
    if (browseID.length == 0) return;
    if ([browseID hasPrefix:@"VL"]) {
        DNYTCurrentPlaylistID = [browseID substringFromIndex:2];
        DNYTPlaylistBrowseController = receiver;
    } else {
        DNYTCurrentPlaylistID = nil;
        DNYTPlaylistBrowseController = nil;
    }
    DNYTRefreshHeaderBars(receiver.view.window ?: receiver.view);
}

static IMP OriginalSetRightBarButtonItems;

static UIButton *DNYTPlaylistButton;
static UIView *DNYTPlaylistButtonHost;

// With top bar glass on, ours sits flush against YouTube's row and the row's
// glass pill is stretched over it (GlassChrome), styled like YouTube's icons.
static BOOL DNYTPlaylistButtonGlass(void) {
    return DNYTLiquidGlassAvailable() &&
        DNYTFeatureEnabled(@"DNYT.Preference.Glass.TopBar");
}

static void DNYTStylePlaylistButton(void) {
    UIButton *button = DNYTPlaylistButton;
    button.configuration = nil;
    // The glass may have hidden it behind its copy; it shows until the
    // glass takes it in again.
    button.alpha = 1.0;
    button.userInteractionEnabled = YES;
    DNYTPlaylistButtonHost.userInteractionEnabled = YES;
    if (DNYTPlaylistButtonGlass()) {
        UIImage *icon = DNYTYouTubeIconImage(147) ?: DNYTDownloadGlyphImage();
        [button setImage:icon forState:UIControlStateNormal];
        DNYTPlaylistButtonHost.frame = CGRectMake(0.0, 0.0, 40.0, 40.0);
        button.frame = DNYTPlaylistButtonHost.bounds;
        return;
    }
    [button setImage:DNYTDownloadGlyphImage() forState:UIControlStateNormal];
    DNYTPlaylistButtonHost.frame = CGRectMake(0.0, 0.0, 32.0, 32.0);
    button.frame = DNYTPlaylistButtonHost.bounds;
}

static UIBarButtonItem *DNYTPlaylistBarItem(void) {
    static UIBarButtonItem *item;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = DNYTPlaylistButtonTag;
        button.accessibilityIdentifier = @"DNYT Playlist Download";
        button.accessibilityLabel = DNYTLocalized(@"Download playlist");
        button.tintColor = UIColor.whiteColor;
        [button addTarget:DNYTPlaylistButtonTarget.shared
                   action:@selector(tapped:)
         forControlEvents:UIControlEventTouchUpInside];
        UIView *host = [UIView new];
        [host addSubview:button];
        DNYTPlaylistButton = button;
        DNYTPlaylistButtonHost = host;
        item = [[UIBarButtonItem alloc] initWithCustomView:host];
    });
    DNYTStylePlaylistButton();
    return item;
}

static void DNYTSetRightBarButtonItems(UIView *receiver, SEL selector,
                                         NSArray *items) {
    NSArray *result = items;
    if (DNYTPlaylistDownloadEnabled() && DNYTCurrentPlaylistID.length != 0) {
        UIBarButtonItem *ours = DNYTPlaylistBarItem();
        if (![items containsObject:ours]) {
            NSMutableArray *merged = items != nil
                ? [items mutableCopy] : [NSMutableArray array];
            [merged insertObject:ours atIndex:0];
            result = merged;
        }
    }
    if (OriginalSetRightBarButtonItems != NULL) {
        ((void (*)(id, SEL, id))OriginalSetRightBarButtonItems)(
            receiver, selector, result);
    }
    if (result != items && DNYTPlaylistButtonGlass()) {
        // The row's glass was sized before ours arrived; size it again.
        __weak UIView *weakHeader = receiver;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *header = weakHeader;
            NSMutableArray<UIView *> *queue = header != nil ? [NSMutableArray arrayWithObject:header] : nil;
            NSUInteger visited = 0;
            while (queue.count != 0 && visited++ < 300) {
                UIView *node = queue.firstObject;
                [queue removeObjectAtIndex:0];
                if ([NSStringFromClass(node.class) isEqualToString:@"YTRightNavigationButtons"]) {
                    DNYTApplyTopNavigationGlass(node);
                    return;
                }
                [queue addObjectsFromArray:node.subviews];
            }
        });
    }
}

static void DNYTRefreshHeaderBars(UIView *root) {
    if (root == nil) return;
    if ([NSStringFromClass(root.class) isEqualToString:@"YTHeaderView"]) {
        SEL getter = NSSelectorFromString(@"rightBarButtonItems");
        SEL setter = NSSelectorFromString(@"setRightBarButtonItems:");
        if ([root respondsToSelector:getter] &&
            [root respondsToSelector:setter]) {
            id current = ((id (*)(id, SEL))objc_msgSend)(root, getter);
            ((void (*)(id, SEL, id))objc_msgSend)(root, setter, current);
        }
        return;
    }
    for (UIView *child in root.subviews) {
        DNYTRefreshHeaderBars(child);
    }
}

void DNYTInstallPlaylistDownloaderHooks(void) {
    if (DNYTPlaylistItems == nil) {
        DNYTPlaylistItems = [NSMutableDictionary dictionary];
        DNYTPlaylistSeen = [NSMutableDictionary dictionary];
        DNYTPlaylistThumbnails = [NSMutableDictionary dictionary];
    }
    BOOL contents = DNYTInstallInstanceHook(@"YTIPlaylistVideoListRenderer",
                                              @"contentsArray",
                                              (IMP)DNYTPlaylistContents,
                                              &OriginalPlaylistContents);
    BOOL header = DNYTInstallInstanceHook(@"YTPageHeaderViewController",
                                            @"loadWithModel:",
                                            (IMP)DNYTPlaylistHeaderModel,
                                            &OriginalPlaylistHeaderModel);
    BOOL layout = DNYTInstallInstanceHook(@"YTHeaderView",
                                            @"setRightBarButtonItems:",
                                            (IMP)DNYTSetRightBarButtonItems,
                                            &OriginalSetRightBarButtonItems);
    DNYTDownloadLog(@"playlist",
        @"hooks contents=%d header=%d layout=%d", contents, header, layout);
    DNYTInstallInstanceHook(@"SSOAuthorizationImpl", @"authorizeRequest:completionHandler:",
                              (IMP)DNYTAuthorizeCompletion, &OriginalAuthorizeCompletion);
    DNYTInstallInstanceHook(@"SSOAuthorizationImpl", @"authorizeRequest:callback:",
                              (IMP)DNYTAuthorizeCallback, &OriginalAuthorizeCallback);
    DNYTInstallInstanceHook(@"YTBrowseViewController", @"viewDidAppear:",
                              (IMP)DNYTBrowseAppear, &OriginalBrowseAppear);
    DNYTInstallInstanceHook(@"YTBrowseViewController", @"viewWillDisappear:",
                              (IMP)DNYTBrowseDisappear,
                              &OriginalBrowseDisappear);
}
