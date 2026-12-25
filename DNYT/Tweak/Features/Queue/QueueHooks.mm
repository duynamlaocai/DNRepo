#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadCoordinator.h"
#import "../Downloads/DownloadLog.h"
#import "../Downloads/SABRDownloader.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTQueueKey = @"DNYT.Preference.Playback.LocalQueue";
static NSString *const DNYTQueueRemoveWatchedKey = @"DNYT.Preference.Playback.QueueRemoveWatched";
static NSString *const DNYTQueueExplicitOnlyKey = @"DNYT.Preference.Playback.QueueExplicitOnly";

static NSString *DNYTQueueClip(id object, NSUInteger limit);
static NSUInteger DNYTQueueIndexOfVideo(NSString *videoID);
static NSUInteger DNYTQueueCurrentIndex(void);
static NSString *DNYTQueueOpenVideoID(void);
static NSUInteger DNYTQueueUpcomingIndex(NSString *playing);
static void DNYTQueueRemoveAt(NSUInteger index);
static BOOL DNYTQueueVideoIsOpen(void);
static NSString *DNYTQueueDescribeHost(id candidate);
static void DNYTQueuePruneController(void);
static NSString *DNYTQueueCursor(void);
static NSUInteger DNYTQueueNextIndex(void);
static id DNYTQueueWatchCommand(NSString *videoID);
static BOOL DNYTQueueSendCommand(id command, NSString *videoID);
static BOOL DNYTQueueOpenMinimized(NSString *videoID);
static BOOL DNYTQueueNoteStarted(NSString *videoID);
static id DNYTQueueItemMenu(NSString *videoID);
static BOOL DNYTQueueIsActive(void);
static NSString *DNYTQueueCurrentVideoID(void);
static id DNYTQueueValue(id object, NSArray<NSString *> *keys);
static id DNYTQueueSentinelCommand(NSString *action, NSString *videoID);
static void DNYTQueueRefreshPanel(void);
static void DNYTQueueRebuildWatchPage(void);
static void DNYTQueueRestoreLoopMode(id controller);
static long long DNYTQueueSavedLoopMode(void);
static void DNYTQueueStoreLoopMode(long long mode);
static void DNYTQueueApplyLoopMode(id controller, long long mode);
static void DNYTQueueAppendToController(NSDictionary *entry,
                                          NSUInteger insertIndex);

static IMP OriginalDiscoveryExecute;
static IMP OriginalPanelParse;
static IMP OriginalResponsePanel;
static IMP OriginalSetWatchNext;
static IMP OriginalPrepareWatchNext;
static IMP OriginalViewUpdateWatchNext;
static IMP OriginalPanelInit;
static IMP OriginalPanelInitQueue;
static IMP OriginalQueueControllerInit;
static IMP OriginalDidPressNext;
static IMP OriginalDidPressPrevious;
static IMP OriginalAutonavPlayNext;
static IMP OriginalMoveItem;
static IMP OriginalRemoveItem;
static IMP OriginalRemoveIndex;
static IMP OriginalClearQueue;
static IMP OriginalIsQueue;
static IMP OriginalHasQueueContents;
static IMP OriginalCanMoveItem;
static IMP OriginalNextVideoTitle;
static IMP OriginalNextVideoIndex;
static IMP OriginalReplaceAutoplay;
static IMP OriginalSetCanReorder;
static IMP OriginalAllowsReordering;
static IMP OriginalCellControllerSetCell;
static IMP OriginalCellPrepareForReuse;
static IMP OriginalAlphaForIndex;
static IMP OriginalUpdateCellForIndex;
static IMP OriginalSlideLayoutSubviews;
static NSTimeInterval DNYTQueueActiveVideoTime;
static IMP OriginalSetVideoCountText;
static IMP OriginalDidTapShuffle;
static IMP OriginalDidTapLoop;
static IMP OriginalDidTapAction;
static IMP OriginalAutonavHasNext;
static IMP OriginalAutonavHasPrevious;
static IMP OriginalQueueHasNext;
static IMP OriginalQueueHasPrevious;
static IMP OriginalNextNavigable;
static IMP OriginalPreviousNavigable;
static IMP OriginalPanelByline;
static NSString *const DNYTQueueLoopKey = @"DNYT.Preference.Playback.QueueLoopMode";
static __weak id DNYTQueuePlayerViewController;
static NSString *DNYTQueueCurrentOverride;
static NSString *DNYTQueueActiveVideo;
static __weak id DNYTQueuePanelController;
static __weak id DNYTQueueControllerInstance;
static id DNYTLastWatchNextResponse;
static BOOL DNYTQueuePanelInjected;
static __weak id DNYTQueueWatchViewController;
static IMP OriginalRouterHandle;
static IMP OriginalRouterHandleCompletion;
static IMP OriginalScopedRouterHandle;
static IMP OriginalScopedRouterHandleCompletion;

static NSMutableArray<NSDictionary *> *DNYTQueueItems;
static __weak id DNYTQueueResponder;
static NSString *DNYTQueueAdvancedFromVideoID;
static BOOL DNYTQueueSyncSuppressed;

// The cursor is the queue item that most recently played. Items after it are
// upcoming; nil means the queue was built while idle and has not started yet.
static NSString *const DNYTQueueCursorKey = @"DNYT.Queue.Cursor";

static NSString *DNYTQueueCursor(void) {
    id value = [NSUserDefaults.standardUserDefaults
        objectForKey:DNYTQueueCursorKey];
    return [value isKindOfClass:NSString.class] ? value : nil;
}

// Set once the last queued video has played to the end with no loop.
static NSString *const DNYTQueueFinishedKey = @"DNYT.Queue.Finished";

static BOOL DNYTQueueFinished(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:DNYTQueueFinishedKey];
}

static void DNYTQueueSetFinished(BOOL finished) {
    if (finished == DNYTQueueFinished()) return;
    [NSUserDefaults.standardUserDefaults setBool:finished
                                          forKey:DNYTQueueFinishedKey];
}

static void DNYTQueueSetCursor(NSString *videoID) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (videoID.length == 0) {
        [defaults removeObjectForKey:DNYTQueueCursorKey];
    } else if (![videoID isEqualToString:DNYTQueueCursor()]) {
        [defaults setObject:videoID forKey:DNYTQueueCursorKey];
    }
}

static NSString *DNYTQueueStorePath(void) {
    NSString *documents = NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (documents.length == 0) return nil;
    NSString *folder = [documents stringByAppendingPathComponent:@"DNYT"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                            withIntermediateDirectories:YES
                                             attributes:nil
                                                  error:NULL];
    return [folder stringByAppendingPathComponent:@"queue.plist"];
}

static void DNYTQueueSave(void) {
    NSString *path = DNYTQueueStorePath();
    if (path.length == 0) return;
    if (DNYTQueueItems.count == 0) {
        [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
        DNYTQueueSetCursor(nil);
        DNYTQueueSetFinished(NO);
        return;
    }
    [DNYTQueueItems writeToFile:path atomically:YES];
}

static NSMutableArray<NSDictionary *> *DNYTQueue(void) {
    if (DNYTQueueItems != nil) return DNYTQueueItems;
    NSString *path = DNYTQueueStorePath();
    NSArray *stored = path.length != 0
        ? [NSArray arrayWithContentsOfFile:path]
        : nil;
    DNYTQueueItems = stored != nil ? [stored mutableCopy] : [NSMutableArray array];
    return DNYTQueueItems;
}

BOOL DNYTQueueHasItems(void) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    return DNYTQueueNextIndex() != NSNotFound;
}

// True when the queue decides what plays after the current video, including
// a video opened outside the queue while queued videos are still waiting.
BOOL DNYTQueueOwnsCurrentVideo(void) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    return DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID()) != NSNotFound ||
        DNYTQueueNextIndex() != NSNotFound;
}

static NSString *DNYTQueueVideoIDFromParams(NSData *data, int *position) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    const NSUInteger length = data.length;
    if (position != NULL) *position = 0;
    for (NSUInteger index = 0; index + 1 < length; index++) {
        if (bytes[index] == 0x08 && (bytes[index + 1] == 0x02 ||
                                     bytes[index + 1] == 0x03)) {
            if (position != NULL) *position = bytes[index + 1];
            break;
        }
    }
    for (NSUInteger index = 0; index + 12 < length; index++) {
        if (bytes[index] != 0x0a || bytes[index + 1] != 0x0b) continue;
        NSString *candidate = [[NSString alloc]
            initWithBytes:bytes + index + 2 length:11
                 encoding:NSUTF8StringEncoding];
        if (candidate.length != 11) continue;
        NSCharacterSet *invalid = [[NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"]
            invertedSet];
        if ([candidate rangeOfCharacterFromSet:invalid].location != NSNotFound) {
            continue;
        }
        return candidate;
    }
    return nil;
}

static NSString *DNYTQueueDiscoveryParams(id command) {
    NSString *dump = nil;
    @try {
        dump = [command description];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    if (dump.length == 0) return nil;
    if (![dump containsString:@"discovery_params"]) return nil;
    // A plain video tap carries discovery params too; only treat a command
    // as a queue add when it is not a bare watch endpoint.
    const BOOL watch = [dump containsString:@"watch_endpoint"] ||
        [dump containsString:@"watchEndpoint"];
    if (watch && [dump rangeOfString:@"queue"
                             options:NSCaseInsensitiveSearch].location == NSNotFound) {
        return nil;
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression
            regularExpressionWithPattern:@"discovery_params:\\s*\"([^\"]+)\""
                                 options:0
                                   error:NULL];
    });
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (match == nil) return nil;
    return [dump substringWithRange:[match rangeAtIndex:1]];
}

static NSString *DNYTQueueTitleNearView(id view) {
    UIView *current = [view isKindOfClass:UIView.class] ? view : nil;
    NSString *best = nil;
    for (NSUInteger depth = 0; depth < 6 && current != nil; depth++) {
        NSString *label = current.accessibilityLabel;
        if (label.length > best.length) best = label;
        current = current.superview;
    }
    if (best.length < 6) return nil;
    return best;
}


static void DNYTQueueUpdateEntry(NSString *videoID, NSString *title,
                                   NSString *author, NSString *length) {
    if (videoID.length == 0 || title.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *queue = DNYTQueue();
        for (NSUInteger index = 0; index < queue.count; index++) {
            if (![queue[index][@"videoId"] isEqualToString:videoID]) continue;
            NSMutableDictionary *entry = [queue[index] mutableCopy];
            entry[@"title"] = title;
            if (author.length != 0) entry[@"author"] = author;
            if (length.length != 0) entry[@"length"] = length;
            queue[index] = entry;
            DNYTQueueSave();
            DNYTQueueRefreshPanel();
            break;
        }
    });
}


static id DNYTQueueValue(id object, NSArray<NSString *> *keys) {
    if (object == nil) return nil;
    for (NSString *key in keys) {
        SEL selector = NSSelectorFromString(key);
        if (![object respondsToSelector:selector]) continue;
        NSMethodSignature *signature =
            [object methodSignatureForSelector:selector];
        const char *type = signature.methodReturnType;
        if (type == NULL) continue;
        if (strcmp(type, @encode(id)) == 0) {
            NSInvocation *invocation =
                [NSInvocation invocationWithMethodSignature:signature];
            invocation.selector = selector;
            [invocation invokeWithTarget:object];
            void *raw = NULL;
            [invocation getReturnValue:&raw];
            id value = (__bridge id)raw;
            if (value != nil) return value;
            continue;
        }
        if (strcmp(type, @encode(int)) == 0 ||
            strcmp(type, @encode(unsigned int)) == 0 ||
            strcmp(type, @encode(long long)) == 0 ||
            strcmp(type, @encode(unsigned long long)) == 0) {
            NSInvocation *invocation =
                [NSInvocation invocationWithMethodSignature:signature];
            invocation.selector = selector;
            [invocation invokeWithTarget:object];
            long long number = 0;
            [invocation getReturnValue:&number];
            if (number != 0) return @(number);
        }
    }
    return nil;
}

static id DNYTQueueVideoDetails(id response) {
    id details = DNYTQueueValue(response, @[@"videoDetails"]);
    if (details != nil) return details;
    for (NSString *wrapper in @[@"playerData", @"playerResponse",
                                @"playerResponseData"]) {
        id inner = DNYTQueueValue(response, @[wrapper]);
        details = DNYTQueueValue(inner, @[@"videoDetails"]);
        if (details != nil) return details;
    }
    return nil;
}

static NSString *DNYTQueueLengthText(NSString *seconds) {
    const NSInteger total = seconds.integerValue;
    if (total <= 0) return nil;
    const NSInteger hours = total / 3600;
    const NSInteger minutes = (total % 3600) / 60;
    const NSInteger remainder = total % 60;
    if (hours > 0) {
        return [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)hours,
            (long)minutes, (long)remainder];
    }
    return [NSString stringWithFormat:@"%ld:%02ld", (long)minutes,
        (long)remainder];
}

static void DNYTQueueFetchFromOEmbed(NSString *videoID) {
    NSString *address = [NSString stringWithFormat:
        @"https://www.youtube.com/oembed?url=https%%3A%%2F%%2Fwww.youtube.com"
        @"%%2Fwatch%%3Fv%%3D%@&format=json", videoID];
    NSURL *url = [NSURL URLWithString:address];
    if (url == nil) return;
    NSURLSessionDataTask *task = [NSURLSession.sharedSession
        dataTaskWithURL:url
      completionHandler:^(NSData *data, __unused NSURLResponse *response,
                          __unused NSError *error) {
        if (data.length == 0) return;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data
            options:0 error:NULL];
        if (![json isKindOfClass:NSDictionary.class]) return;
        DNYTQueueUpdateEntry(videoID, json[@"title"], json[@"author_name"],
                               nil);
    }];
    [task resume];
}

static void DNYTQueueFetchTitle(NSString *videoID) {
    if (videoID.length == 0) return;
    static NSMutableSet<NSString *> *pending;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        pending = [NSMutableSet set];
    });
    @synchronized (pending) {
        if ([pending containsObject:videoID]) return;
        [pending addObject:videoID];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @synchronized (pending) {
            [pending removeObject:videoID];
        }
    });
    DNYTQueueFetchFromOEmbed(videoID);
    DNYTResolvePlayerResponse(videoID, ^(id response, __unused NSError *error) {
        id details = DNYTQueueVideoDetails(response);
        id rawTitle = DNYTQueueValue(details, @[@"title"]);
        NSString *title = [rawTitle isKindOfClass:NSString.class] ? rawTitle : nil;
        id rawAuthor = DNYTQueueValue(details,
            @[@"author", @"channelTitle", @"ownerChannelName"]);
        NSString *author = [rawAuthor isKindOfClass:NSString.class]
            ? rawAuthor : nil;
        id rawSeconds = DNYTQueueValue(details,
            @[@"lengthSeconds", @"lengthSecondsString", @"videoLengthSeconds"]);
        NSString *seconds = nil;
        if ([rawSeconds isKindOfClass:NSString.class]) {
            seconds = rawSeconds;
        } else if ([rawSeconds isKindOfClass:NSNumber.class]) {
            seconds = [rawSeconds stringValue];
        }
        NSString *length = DNYTQueueLengthText(seconds);

        if (title.length != 0) {
            DNYTQueueUpdateEntry(videoID, title, author, length);
        }
    });
}

static void DNYTQueueAdd(NSString *videoID, NSString *title,
                           BOOL playNext) {
    NSMutableArray *queue = DNYTQueue();
    NSString *playing = DNYTQueueOpenVideoID();
    DNYTDebugLog(@"queue", @"add %@ next=%d playing=%@ current=%@ queue=%lu cursor=%@ "
          @"watch=[%@] player=[%@] responder=[%@]",
          videoID, playNext, playing ?: @"nil", DNYTQueueCurrentVideoID() ?: @"nil",
          (unsigned long)queue.count, DNYTQueueCursor() ?: @"nil",
          DNYTQueueDescribeHost(DNYTQueueWatchViewController),
          DNYTQueueDescribeHost(DNYTQueuePlayerViewController),
          DNYTQueueDescribeHost(DNYTQueueResponder));
    if ([playing isEqualToString:videoID] &&
        DNYTQueueIndexOfVideo(videoID) != NSNotFound) {
        return;
    }
    // With nothing open the old queue went away with the player, so this
    // starts a new one, opened paused in the miniplayer like YouTube's own.
    if (playing.length == 0) {
        [queue removeAllObjects];
        DNYTQueueSetCursor(nil);
    }
    NSUInteger existing = DNYTQueueIndexOfVideo(videoID);
    if (existing != NSNotFound) DNYTQueueRemoveAt(existing);
    if (playing.length != 0) {
        DNYTQueueNoteStarted(playing);
        // A new queue starts with the video on screen; an existing one keeps
        // its order and the new video goes after what is already queued.
        if (queue.count == 0) {
            NSMutableDictionary *seed = [NSMutableDictionary dictionary];
            seed[@"videoId"] = playing;
            [queue addObject:seed];
            DNYTQueueSetCursor(playing);
            DNYTQueueFetchTitle(playing);
        }
    }
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    item[@"videoId"] = videoID;
    if (title.length != 0) item[@"title"] = title;
    if (playNext) {
        [queue insertObject:item atIndex:MIN(DNYTQueueUpcomingIndex(playing),
                                             queue.count)];
    } else {
        [queue addObject:item];
    }
    DNYTQueueSetFinished(NO);
    DNYTQueueSave();
    DNYTDebugLog(@"queue", @"add done queue=%@", [queue valueForKey:@"videoId"]);
    if (title.length == 0) DNYTQueueFetchTitle(videoID);
    DNYTShowNotice(playNext ? DNYTLocalized(@"Playing next")
                              : DNYTLocalized(@"Added to queue"));
    if (playing.length == 0) {
        if (DNYTQueueOpenMinimized(videoID)) DNYTQueueSetCursor(videoID);
        return;
    }
    DNYTQueueAppendToController(item, DNYTQueueIndexOfVideo(videoID));
    DNYTQueuePruneController();
    if (!DNYTQueuePanelInjected || queue.count <= 2) {
        DNYTQueueRebuildWatchPage();
    }
    DNYTQueueRefreshPanel();
}

static __weak id DNYTQueueCommandSender;
static __weak id DNYTQueueCommandView;
static __weak id DNYTQueueRouter;
static IMP DNYTQueueRouterOriginal;
static BOOL DNYTQueueRouterHasCompletion;

static void DNYTQueueNoteRouter(id router, IMP original, BOOL completion,
                                  id view, id sender) {
    DNYTQueueCommandSender = sender;
    DNYTQueueCommandView = view;
    if (router == nil || original == NULL) return;
    DNYTQueueRouter = router;
    DNYTQueueRouterOriginal = original;
    DNYTQueueRouterHasCompletion = completion;
}

static BOOL DNYTQueueSendViaRouter(id command, id view, id sender) {
    id router = DNYTQueueRouter;
    IMP original = DNYTQueueRouterOriginal;
    if (command == nil || router == nil || original == NULL) return NO;
    @try {
        if (DNYTQueueRouterHasCompletion) {
            return ((BOOL (*)(id, SEL, id, id, id, id, id))original)(router,
                @selector(handleCommand:entry:fromView:sender:completionBlock:),
                command, nil, view, sender, nil);
        }
        return ((BOOL (*)(id, SEL, id, id, id, id))original)(router,
            @selector(handleCommand:entry:fromView:sender:), command, nil, view,
            sender);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL DNYTQueueSendViaEvent(id command, id view, id responder) {
    Class eventClass = NSClassFromString(@"YTCommandResponderEvent");
    SEL eventSelector =
        @selector(eventWithCommand:fromView:displayTitle:firstResponder:);
    if (command == nil || responder == nil ||
        ![eventClass respondsToSelector:eventSelector]) {
        return NO;
    }
    @try {
        id event = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
            eventClass, eventSelector, command, view, nil, responder);
        if (event == nil) return NO;
        ((void (*)(id, SEL))objc_msgSend)(event, @selector(send));
    } @catch (__unused NSException *exception) {
        return NO;
    }
    return YES;
}

static void DNYTQueueNoteSent(NSString *videoID) {
    DNYTQueueActiveVideo = videoID;
    DNYTQueueActiveVideoTime = NSDate.timeIntervalSinceReferenceDate;
}

// Moving through the queue goes through the playing player first; it is the
// responder that keeps the watch page.
static BOOL DNYTQueueSendCommand(id command, NSString *videoID) {
    id view = DNYTQueueCommandView;
    id sender = DNYTQueueCommandSender;
    const BOOL sent =
        DNYTQueueSendViaEvent(command, nil, DNYTQueueResponder) ||
        DNYTQueueSendViaRouter(command, view, sender) ||
        DNYTQueueSendViaEvent(command, view, sender);
    if (sent) DNYTQueueNoteSent(videoID);
    return sent;
}

static BOOL DNYTQueuePlay(NSString *videoID) {
    return DNYTQueueSendCommand(DNYTQueueWatchCommand(videoID), videoID);
}

static BOOL DNYTQueueReplayCurrent(void) {
    id player = DNYTQueuePlayerViewController;
    if (player == nil) return NO;
    @try {
        if ([player respondsToSelector:@selector(replayWithSeekSource:)]) {
            ((void (*)(id, SEL, int))objc_msgSend)(player,
                @selector(replayWithSeekSource:), 0);
            return YES;
        }
        if ([player respondsToSelector:@selector(seekToTime:)]) {
            ((void (*)(id, SEL, double))objc_msgSend)(player,
                @selector(seekToTime:), 0.0);
            if ([player respondsToSelector:@selector(play)]) {
                ((void (*)(id, SEL))objc_msgSend)(player, @selector(play));
            }
            return YES;
        }
    } @catch (__unused NSException *exception) {
        return NO;
    }
    return NO;
}

static BOOL DNYTQueueOverlayLoop(void) {
    return DNYTFeatureEnabled(DNYTLoopKey) &&
        [NSUserDefaults.standardUserDefaults boolForKey:@"defaultLoop_enabled"];
}

// Repeat-one only replays when a video ends on its own; pressing Next or
// Previous still moves through the queue.
static BOOL DNYTQueueStep(NSInteger offset, BOOL manual) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    NSArray *queue = [DNYTQueue() copy];
    NSUInteger current = DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
    if (current == NSNotFound) {
        // A video opened outside the queue: carry on with what is queued.
        NSUInteger next = offset > 0 ? DNYTQueueNextIndex() : NSNotFound;
        if (next == NSNotFound) return NO;
        return DNYTQueuePlay(queue[next][@"videoId"]);
    }
    const long long loop = DNYTQueueSavedLoopMode();
    NSInteger target = (NSInteger)current + offset;
    if (loop == 2 && !manual) return DNYTQueueReplayCurrent();
    if (target < 0 || target >= (NSInteger)queue.count) {
        if (loop == 0 || queue.count == 0) return NO;
        target = target < 0 ? (NSInteger)queue.count - 1 : 0;
    }
    NSString *videoID = queue[(NSUInteger)target][@"videoId"];
    if (videoID.length == 0) return NO;
    return DNYTQueuePlay(videoID);
}

static long long DNYTQueueLoopMode(void) {
    return DNYTQueueSavedLoopMode();
}

static void DNYTQueueAdvance(NSString *finishing) {
    NSArray *queue = [DNYTQueue() copy];
    NSUInteger current = DNYTQueueIndexOfVideo(finishing);
    if (current == NSNotFound) {
        NSUInteger next = DNYTQueueNextIndex();
        if (next != NSNotFound) DNYTQueuePlay(queue[next][@"videoId"]);
        return;
    }
    const long long loop = DNYTQueueLoopMode();
    if (loop == 2 || DNYTQueueOverlayLoop()) {
        DNYTQueueReplayCurrent();
        return;
    }
    if (DNYTFeatureEnabled(DNYTQueueRemoveWatchedKey)) {
        // The finished video leaves the queue; whatever followed it moves up.
        DNYTQueueRemoveAt(current);
        DNYTQueueSave();
        DNYTQueueRefreshPanel();
        NSArray *left = [DNYTQueue() copy];
        DNYTDebugLog(@"queue", @"removed watched %@, %lu left", finishing, (unsigned long)left.count);
        NSString *videoID = current < left.count ? left[current][@"videoId"]
            : (loop == 1 ? left.firstObject[@"videoId"] : nil);
        if (videoID.length == 0) {
            DNYTQueueSetFinished(YES);
            return;
        }
        DNYTQueuePlay(videoID);
        return;
    }
    if (current + 1 >= queue.count) {
        if (loop != 1 || queue.count == 0) {
            DNYTQueueSetFinished(YES);
            return;
        }
        NSString *first = queue.firstObject[@"videoId"];
        if (first.length != 0) DNYTQueuePlay(first);
        return;
    }
    NSString *videoID = queue[current + 1][@"videoId"];
    if (videoID.length == 0) return;
    DNYTQueuePlay(videoID);
}

static id DNYTQueueMessage(NSString *className) {
    Class cls = NSClassFromString(className);
    if (cls == Nil) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(message));
}

static id DNYTQueueFormatted(NSString *text) {
    Class cls = NSClassFromString(@"YTIFormattedString");
    if (cls == Nil || text.length == 0) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(
        cls, @selector(formattedStringWithString:), text);
}

static id DNYTQueueWatchCommand(NSString *videoID) {
    id endpoint = DNYTQueueMessage(@"YTIWatchEndpoint");
    id command = DNYTQueueMessage(@"YTICommand");
    if (endpoint == nil || command == nil) return nil;
    [endpoint setValue:videoID forKey:@"videoId"];
    [endpoint setValue:@0 forKey:@"startTimeSeconds"];
    [command setValue:endpoint forKey:@"watchEndpoint"];
    return command;
}

static NSString *DNYTQueueTitleForVideo(NSString *videoID, NSString *stored) {
    if (stored.length != 0) return stored;
    id response = DNYTCachedPlayerResponse(videoID);
    if (response == nil) return nil;
    @try {
        id details = [response valueForKey:@"videoDetails"];
        id title = [details valueForKey:@"title"];
        if ([title isKindOfClass:NSString.class] && [title length] != 0) {
            return title;
        }
    } @catch (__unused NSException *exception) {
        return nil;
    }
    return nil;
}

static void DNYTQueueSafeSet(id object, id value, NSString *key) {
    if (object == nil) return;
    @try {
        [object setValue:value forKey:key];
    } @catch (__unused NSException *exception) {
        static NSMutableSet<NSString *> *reported;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ reported = [NSMutableSet set]; });
        NSString *name = [NSString stringWithFormat:@"%@.%@", NSStringFromClass([object class]), key];
        @synchronized (reported) {
            if ([reported containsObject:name]) return;
            [reported addObject:name];
        }
        DNYTDebugLog(@"queue", @"skipped unsupported field %@", name);
    }
}

static id DNYTQueuePanelItem(NSString *videoID, NSString *title,
                               NSString *author, NSString *length,
                               BOOL selected, NSUInteger index) {
    id renderer = DNYTQueueMessage(@"YTIPlaylistPanelVideoRenderer");
    id wrapper = DNYTQueueMessage(
        @"YTIPlaylistPanelRenderer_PlaylistPanelVideoSupportedRenderers");
    if (renderer == nil || wrapper == nil) return nil;
    DNYTQueueSafeSet(renderer, videoID, @"videoId");
    DNYTQueueSafeSet(renderer, videoID, @"playlistSetVideoId");
    id titleText = DNYTQueueFormatted(
        DNYTQueueTitleForVideo(videoID, title) ?: videoID);
    if (titleText != nil) DNYTQueueSafeSet(renderer, titleText, @"title");
    id indexText = DNYTQueueFormatted(
        [NSString stringWithFormat:@"%lu", (unsigned long)(index + 1)]);
    if (indexText != nil) DNYTQueueSafeSet(renderer, indexText, @"indexText");
    id thumbnails = DNYTQueueMessage(@"YTIThumbnailDetails");
    if (thumbnails != nil) {
        NSArray<NSArray *> *sizes = @[@[@"mqdefault", @320, @180],
                                      @[@"hqdefault", @480, @360]];
        for (NSArray *size in sizes) {
            id thumbnail = DNYTQueueMessage(@"YTIThumbnailDetails_Thumbnail");
            if (thumbnail == nil) continue;
            DNYTQueueSafeSet(thumbnail, [NSString stringWithFormat:
                @"https://i.ytimg.com/vi/%@/%@.jpg", videoID, size[0]], @"URL");
            DNYTQueueSafeSet(thumbnail, size[1], @"width");
            DNYTQueueSafeSet(thumbnail, size[2], @"height");
            [[thumbnails valueForKey:@"thumbnailsArray"] addObject:thumbnail];
        }
        DNYTQueueSafeSet(renderer, thumbnails, @"thumbnail");
    }
    id style = DNYTQueueMessage(@"YTIMainAppCompactRendererStyle");
    if (style != nil) {
        DNYTQueueSafeSet(style, @2, @"value");
        DNYTQueueSafeSet(renderer, style, @"mainAppStyle");
    }
    if (length.length != 0) {
        id overlay = DNYTQueueMessage(@"YTIThumbnailOverlaySupportedRenderers");
        id timeStatus =
            DNYTQueueMessage(@"YTIThumbnailOverlayTimeStatusRenderer");
        id overlayText = DNYTQueueFormatted(length);
        if (overlay != nil && timeStatus != nil && overlayText != nil) {
            DNYTQueueSafeSet(timeStatus, overlayText, @"text");
            DNYTQueueSafeSet(overlay, timeStatus, @"thumbnailOverlayTimeStatusRenderer");
            [[renderer valueForKey:@"thumbnailOverlaysArray"]
                addObject:overlay];
        }
    }
    id menu = DNYTQueueItemMenu(videoID);
    if (menu != nil) DNYTQueueSafeSet(renderer, menu, @"menu");
    id removeCommand = DNYTQueueSentinelCommand(@"remove", videoID);
    if (removeCommand != nil) {
        DNYTQueueSafeSet(renderer, removeCommand, @"onSwipeLeftCommand");
        DNYTQueueSafeSet(renderer, removeCommand, @"onItemRemovedCommand");
    }
    if (!selected) {
        id swipe = DNYTQueueMessage(
            @"YTIPlaylistPanelVideoSwipeToRevealButtonSupportedRenderers");
        id button = DNYTQueueMessage(@"YTIButtonRenderer");
        id swipeCommand = DNYTQueueSentinelCommand(@"remove", videoID);
        if (swipe != nil && button != nil && swipeCommand != nil) {
            id label = DNYTQueueFormatted(DNYTLocalized(@"Remove"));
            if (label != nil) DNYTQueueSafeSet(button, label, @"text");
            DNYTQueueSafeSet(button, swipeCommand, @"serviceEndpoint");
            DNYTQueueSafeSet(swipe, button, @"buttonRenderer");
            [[renderer valueForKey:@"swipeButtonsArray"] addObject:swipe];
        }
    }
    id byline = DNYTQueueFormatted(author);
    if (byline != nil) {
        DNYTQueueSafeSet(renderer, byline, @"shortBylineText");
        DNYTQueueSafeSet(renderer, byline, @"longBylineText");
    }
    id command = DNYTQueueWatchCommand(videoID);
    if (command != nil) DNYTQueueSafeSet(renderer, command, @"navigationEndpoint");
    DNYTQueueSafeSet(renderer, @(selected), @"selected");
    DNYTQueueSafeSet(wrapper, renderer, @"playlistPanelVideoRenderer");
    return wrapper;
}

static NSUInteger DNYTQueueIndexOfVideo(NSString *videoID) {
    if (videoID.length == 0) return NSNotFound;
    NSArray *queue = DNYTQueue();
    for (NSUInteger index = 0; index < queue.count; index++) {
        if ([queue[index][@"videoId"] isEqualToString:videoID]) return index;
    }
    return NSNotFound;
}

static NSString *DNYTQueueCurrentVideoID(void) {
    if (DNYTQueueCurrentOverride.length != 0) {
        return DNYTQueueCurrentOverride;
    }
    id player = DNYTQueuePlayerViewController;
    id playerValue =
        DNYTQueueValue(player, @[@"currentVideoID", @"contentVideoID"]);
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    const NSTimeInterval age =
        NSDate.timeIntervalSinceReferenceDate - DNYTQueueActiveVideoTime;
    const BOOL preferOwn =
        DNYTQueueActiveVideo.length != 0 && age < 4.0;
    if (preferOwn) [candidates addObject:DNYTQueueActiveVideo];
    if ([playerValue isKindOfClass:NSString.class] &&
        [playerValue length] != 0) {
        [candidates addObject:playerValue];
    }
    if (!preferOwn && DNYTQueueActiveVideo.length != 0) {
        [candidates addObject:DNYTQueueActiveVideo];
    }
    NSString *last = DNYTLastVideoID();
    if (last.length != 0) [candidates addObject:last];
    for (NSString *candidate in candidates) {
        if (DNYTQueueIndexOfVideo(candidate) != NSNotFound) return candidate;
    }
    return candidates.firstObject;
}

static NSUInteger DNYTQueueCurrentIndex(void) {
    return DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
}

static BOOL DNYTQueueViewOnScreen(id candidate) {
    if (![candidate isKindOfClass:UIViewController.class]) return NO;
    UIViewController *controller = candidate;
    return controller.isViewLoaded && controller.view.window != nil;
}

static NSString *DNYTQueueDescribeHost(id candidate) {
    if (candidate == nil) return @"nil";
    if (![candidate isKindOfClass:UIViewController.class]) {
        return [NSString stringWithFormat:@"%@(not a VC)", [candidate class]];
    }
    UIViewController *controller = candidate;
    return [NSString stringWithFormat:@"%@ loaded=%d window=%d",
        [candidate class], controller.isViewLoaded,
        controller.isViewLoaded && controller.view.window != nil];
}

// The miniplayer takes the watch view out of the window but keeps the watch
// player in it, so a video is open while either is on screen. Only the watch
// player counts: feed previews run players of their own.
static BOOL DNYTQueueVideoIsOpen(void) {
    return DNYTQueueViewOnScreen(DNYTQueueWatchViewController) ||
        DNYTQueueViewOnScreen(DNYTQueuePlayerViewController);
}

static NSString *DNYTQueueOpenVideoID(void) {
    if (!DNYTQueueVideoIsOpen()) return nil;
    id live = DNYTQueueValue(DNYTQueuePlayerViewController,
                               @[@"currentVideoID", @"contentVideoID"]);
    if ([live isKindOfClass:NSString.class] && [live length] != 0) return live;
    return DNYTQueueCurrentVideoID();
}

// Index where "play next" inserts: right after the open video when it is in
// the queue, otherwise right after the last item that played.
static NSUInteger DNYTQueueUpcomingIndex(NSString *playing) {
    NSUInteger index = DNYTQueueIndexOfVideo(playing);
    if (index == NSNotFound) index = DNYTQueueIndexOfVideo(DNYTQueueCursor());
    return index == NSNotFound ? 0 : index + 1;
}

static void DNYTQueueRemoveAt(NSUInteger index) {
    NSMutableArray *queue = DNYTQueue();
    if (index >= queue.count) return;
    if ([queue[index][@"videoId"] isEqualToString:DNYTQueueCursor()]) {
        DNYTQueueSetCursor(index > 0 ? queue[index - 1][@"videoId"] : nil);
    }
    [queue removeObjectAtIndex:index];
}

// Position the queue continues from: the open video when it is queued,
// otherwise the last queue item that played.
static NSUInteger DNYTQueueAnchorIndex(void) {
    NSUInteger current = DNYTQueueCurrentIndex();
    if (current != NSNotFound) return current;
    return DNYTQueueIndexOfVideo(DNYTQueueCursor());
}

// The queue item that plays after the current video, or NSNotFound.
static NSUInteger DNYTQueueNextIndex(void) {
    NSUInteger anchor = DNYTQueueAnchorIndex();
    NSUInteger next = anchor == NSNotFound ? 0 : anchor + 1;
    return next < DNYTQueue().count ? next : NSNotFound;
}

// Called when a video starts. A queued video moves the cursor. A video
// opened from elsewhere while the queue is running goes in front of the video
// that was playing and becomes the current item, like YouTube's own queue.
// Once the last queued video has played to the end the queue is finished,
// so the next video starts fresh and the queue is cleared.
// Returns YES when the queue changed.
static BOOL DNYTQueueNoteStarted(NSString *videoID) {
    NSMutableArray *queue = DNYTQueue();
    if (videoID.length == 0 || queue.count == 0) return NO;
    if (DNYTQueueIndexOfVideo(videoID) != NSNotFound) {
        const BOOL moved = ![videoID isEqualToString:DNYTQueueCursor()];
        DNYTQueueSetCursor(videoID);
        DNYTQueueSetFinished(NO);
        return moved;
    }
    NSUInteger cursor = DNYTQueueIndexOfVideo(DNYTQueueCursor());
    if (cursor != NSNotFound && cursor + 1 >= queue.count &&
        DNYTQueueFinished()) {
        DNYTDebugLog(@"queue", @"finished queue cleared on start of %@", videoID);
        [queue removeAllObjects];
        DNYTQueueSave();
        return YES;
    }
    if (DNYTFeatureEnabled(DNYTQueueExplicitOnlyKey)) {
        DNYTDebugLog(@"queue", @"%@ opened outside the queue, not added", videoID);
        return NO;
    }
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"videoId"] = videoID;
    [queue insertObject:entry atIndex:cursor == NSNotFound ? 0 : cursor];
    DNYTQueueSetCursor(videoID);
    DNYTQueueSave();
    DNYTQueueFetchTitle(videoID);
    return YES;
}

static NSString *DNYTQueuePausePendingID;
static NSTimeInterval DNYTQueuePauseDeadline;

// The first video of a queue built while idle opens paused. The watch player
// is paused as soon as it takes the video and again on its first time tick,
// which is when YouTube may have started it; only the watch player counts.
static void DNYTQueuePauseIfPending(id player, id videoID, BOOL final) {
    if (DNYTQueuePausePendingID.length == 0 ||
        ![videoID isEqual:DNYTQueuePausePendingID] ||
        player != DNYTQueuePlayerViewController) {
        return;
    }
    if (final) DNYTQueuePausePendingID = nil;
    DNYTDebugLog(@"queue", @"pausing %@ final=%d player=[%@]", videoID,
                      final, DNYTQueueDescribeHost(player));
    if (NSDate.timeIntervalSinceReferenceDate < DNYTQueuePauseDeadline &&
        [player respondsToSelector:@selector(pause)]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(player, @selector(pause));
        } @catch (__unused NSException *exception) {
        }
    }
}

static void DNYTQueueSetMiniplayerMode(id endpoint) {
    id config = DNYTQueueMessage(@"YTIWatchEndpointMainAppConfig");
    if (endpoint == nil || config == nil) return;
    @try {
        SEL descriptorSel = NSSelectorFromString(@"descriptor");
        SEL fieldSel = NSSelectorFromString(@"fieldWithName:");
        SEL enumSel = NSSelectorFromString(@"enumDescriptor");
        SEL nameSel = NSSelectorFromString(@"enumNameForValue:");
        if (![[config class] respondsToSelector:descriptorSel]) return;
        id descriptor = ((id (*)(id, SEL))objc_msgSend)([config class],
                                                        descriptorSel);
        if (![descriptor respondsToSelector:fieldSel]) return;
        id field = ((id (*)(id, SEL, id))objc_msgSend)(descriptor, fieldSel,
            @"suggestedInitialPlayerMode");
        if (![field respondsToSelector:enumSel]) return;
        id enumDescriptor = ((id (*)(id, SEL))objc_msgSend)(field, enumSel);
        if (![enumDescriptor respondsToSelector:nameSel]) return;
        for (int32_t value = 0; value < 16; value++) {
            NSString *name = ((id (*)(id, SEL, int32_t))objc_msgSend)(
                enumDescriptor, nameSel, value);
            if (![name isKindOfClass:NSString.class]) continue;
            if ([name rangeOfString:@"Miniplayer"
                            options:NSCaseInsensitiveSearch].location ==
                NSNotFound) {
                continue;
            }
            [config setValue:@(value) forKey:@"suggestedInitialPlayerMode"];
            [endpoint setValue:config forKey:@"watchEndpointMainAppConfig"];
            return;
        }
    } @catch (__unused NSException *exception) {
    }
}

static BOOL DNYTQueueOpenVia(id command, id view, id sender) {
    return DNYTQueueSendViaRouter(command, view, sender) ||
        DNYTQueueSendViaEvent(command, view, sender) ||
        DNYTQueueSendViaEvent(command, nil, DNYTQueueResponder);
}

// Opens the first video of a new queue in the miniplayer and pauses it as
// soon as it loads, so the queue is ready without anything playing. It goes
// through the tap that queued it (the last player may be gone) once the menu
// has closed, and falls back to the regular player if no miniplayer appears.
static BOOL DNYTQueueOpenMinimized(NSString *videoID) {
    id view = DNYTQueueCommandView;
    id sender = DNYTQueueCommandSender;
    DNYTQueuePausePendingID = videoID;
    DNYTQueuePauseDeadline = NSDate.timeIntervalSinceReferenceDate + 20.0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id command = DNYTQueueWatchCommand(videoID);
        @try {
            DNYTQueueSetMiniplayerMode([command valueForKey:@"watchEndpoint"]);
        } @catch (__unused NSException *exception) {
        }
        if (DNYTQueueOpenVia(command, view, sender)) {
            DNYTQueueNoteSent(videoID);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            // A player that already has the video, even one still loading,
            // must not be sent it again: that reopens the watch page and
            // restarts it.
            id live = DNYTQueueValue(DNYTQueuePlayerViewController,
                                       @[@"currentVideoID", @"contentVideoID"]);
            if (![DNYTQueuePausePendingID isEqualToString:videoID] ||
                DNYTQueueVideoIsOpen() || [live isEqual:videoID] ||
                [DNYTLastVideoID() isEqualToString:videoID]) {
                return;
            }
            DNYTDebugLog(@"queue", @"retrying open of %@", videoID);
            DNYTQueuePauseDeadline =
                NSDate.timeIntervalSinceReferenceDate + 20.0;
            if (DNYTQueueOpenVia(DNYTQueueWatchCommand(videoID), view,
                                   sender)) {
                DNYTQueueNoteSent(videoID);
            }
        });
    });
    return YES;
}

static NSArray<NSString *> *DNYTQueueControllerIDs(id controller) {
    NSArray *items = nil;
    @try {
        items = [controller valueForKey:@"playbackQueueItems"];
    } @catch (__unused NSException *exception) {
        return nil;
    }
    if (![items isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (id item in items) {
        NSString *videoID = nil;
        @try {
            videoID = [[item valueForKey:@"videoRenderer"] valueForKey:@"videoId"];
        } @catch (__unused NSException *exception) {
            videoID = nil;
        }
        if ([videoID isKindOfClass:NSString.class] && videoID.length != 0) {
            [ids addObject:videoID];
        }
    }
    return ids;
}

// Drops anything YouTube's own queue controller picked up that the user did
// not queue, so the panel mirrors the local queue exactly.
static void DNYTQueuePruneController(void) {
    id controller = DNYTQueueControllerInstance;
    if (![controller respondsToSelector:@selector(removeVideoID:)]) return;
    NSString *playing = DNYTQueueOpenVideoID();
    DNYTQueueSyncSuppressed = YES;
    for (NSString *videoID in DNYTQueueControllerIDs(controller)) {
        if (DNYTQueueIndexOfVideo(videoID) != NSNotFound) continue;
        if ([videoID isEqualToString:playing]) continue;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(controller,
                @selector(removeVideoID:), videoID);
        } @catch (__unused NSException *exception) {
        }
    }
    DNYTQueueSyncSuppressed = NO;
}

static id DNYTQueuePanelRenderer(void) {
    NSUInteger currentIndex = DNYTQueueCurrentIndex();
    NSArray<NSDictionary *> *queue = [DNYTQueue() copy];
    if (queue.count == 0) return nil;
    id panel = DNYTQueueMessage(@"YTIPlaylistPanelRenderer");
    if (panel == nil) return nil;
    NSMutableArray *contents = [panel valueForKey:@"contentsArray"];
    if (contents == nil) return nil;
    for (NSUInteger index = 0; index < queue.count; index++) {
        NSDictionary *entry = queue[index];
        NSString *videoID = entry[@"videoId"];
        if (videoID.length == 0) continue;
        if (entry[@"title"] == nil || entry[@"length"] == nil) {
            DNYTQueueFetchTitle(videoID);
        }
        id item = DNYTQueuePanelItem(videoID, entry[@"title"],
                                       entry[@"author"], entry[@"length"],
                                       index == currentIndex, index);
        if (item == nil) continue;
        [contents addObject:item];
    }
    if (contents.count == 0) return nil;
    [panel setValue:@"DNYTQueue" forKey:@"playlistId"];
    [panel setValue:DNYTLocalized(@"Queue") forKey:@"title"];
    id title = DNYTQueueFormatted(DNYTLocalized(@"Queue"));
    if (title != nil) [panel setValue:title forKey:@"titleText"];
    [panel setValue:@(contents.count) forKey:@"totalVideos"];
    [panel setValue:@(currentIndex == NSNotFound ? 0 : currentIndex)
             forKey:@"currentIndex"];
    [panel setValue:@(currentIndex == NSNotFound ? 0 : currentIndex)
             forKey:@"localCurrentIndex"];
    [panel setValue:@YES forKey:@"isEditable"];
    id reorder = DNYTQueueSentinelCommand(@"reorder", @"");
    if (reorder != nil) [panel setValue:reorder forKey:@"onReorderEndpoint"];
    return panel;
}

static void DNYTQueueAppendToController(NSDictionary *entry,
                                          NSUInteger insertIndex) {
    id controller = DNYTQueueControllerInstance;
    if (controller == nil || entry[@"videoId"] == nil) return;
    SEL selector = @selector(addItemsFromPlaylistPanel:response:atIndex:
                             ignoreSelectedProperty:notifyObservers:);
    if (![controller respondsToSelector:selector]) return;
    id panel = DNYTQueueMessage(@"YTIPlaylistPanelRenderer");
    if (panel == nil) return;
    NSMutableArray *contents = [panel valueForKey:@"contentsArray"];
    id item = DNYTQueuePanelItem(entry[@"videoId"], entry[@"title"],
                                   entry[@"author"], entry[@"length"], NO,
                                   insertIndex);
    if (contents == nil || item == nil) return;
    [contents addObject:item];
    [panel setValue:@"DNYTQueue" forKey:@"playlistId"];
    [panel setValue:@1 forKey:@"totalVideos"];
    @try {
        ((void (*)(id, SEL, id, id, unsigned long long, BOOL, BOOL))objc_msgSend)(
            controller, selector, panel, DNYTLastWatchNextResponse,
            (unsigned long long)insertIndex, YES, YES);
    } @catch (NSException *exception) {
        return;
    }
}

static void DNYTQueueRebuildWatchPage(void) {
    id watch = DNYTQueueWatchViewController;
    id response = DNYTLastWatchNextResponse;
    if (watch == nil || response == nil) return;
    if (DNYTQueuePanelInjected) {
        DNYTQueueRefreshPanel();
        return;
    }
    if (![watch respondsToSelector:@selector(updateWithWatchNextResponse:)]) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(watch,
                @selector(updateWithWatchNextResponse:), response);
        } @catch (NSException *exception) {
            return;
        }
    });
}

static void DNYTQueueRefreshPanel(void) {
    id controller = DNYTQueuePanelController;
    if (controller == nil) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        id panel = DNYTQueuePanelRenderer();
        if (panel == nil) return;
        @try {
            [controller setValue:panel forKey:@"playlistPanelRenderer"];
            if ([controller respondsToSelector:
                    @selector(refreshPlaylistCollectionViewController)]) {
                ((void (*)(id, SEL))objc_msgSend)(controller,
                    @selector(refreshPlaylistCollectionViewController));
            }
            if ([controller respondsToSelector:
                    @selector(updateViewForCurrentVideo)]) {
                ((void (*)(id, SEL))objc_msgSend)(controller,
                    @selector(updateViewForCurrentVideo));
            }
        } @catch (NSException *exception) {
            return;
        }
        DNYTQueueRestoreLoopMode(controller);
        id watchController = DNYTQueueWatchViewController;
        if ([watchController respondsToSelector:
                @selector(showPlaylistMiniBarIfNeeded)]) {
            @try {
                ((void (*)(id, SEL))objc_msgSend)(watchController,
                    @selector(showPlaylistMiniBarIfNeeded));
            } @catch (__unused NSException *exception) {
            }
        }
    });
}

static id DNYTQueuePanelParse(id receiver, SEL selector, id response) {
    id original = nil;
    if (OriginalPanelParse != NULL) {
        original = ((id (*)(id, SEL, id))OriginalPanelParse)(
            receiver, selector, response);
    }
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return original;
    if (DNYTQueue().count == 0) return original;
    if (original != nil) {
        return original;
    }
    id panel = DNYTQueuePanelRenderer();
    return panel ?: original;
}

static id DNYTQueueResponsePanel(id receiver, SEL selector) {
    id original = NULL;
    if (OriginalResponsePanel != NULL) {
        original = ((id (*)(id, SEL))OriginalResponsePanel)(receiver, selector);
    }
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return original;
    if (DNYTQueue().count == 0) return original;
    if (original != nil) return original;
    id panel = DNYTQueuePanelRenderer();
    return panel ?: original;
}








static NSString *DNYTQueuePanelField(id wrapper) {
    static NSString *cached;
    if (cached != nil) return cached;
    NSString *found = nil;
    SEL descriptorSel = NSSelectorFromString(@"descriptor");
    id descriptor = [[wrapper class] respondsToSelector:descriptorSel]
        ? ((id (*)(id, SEL))objc_msgSend)([wrapper class], descriptorSel) : nil;
    NSArray *fields = [descriptor respondsToSelector:NSSelectorFromString(@"fields")]
        ? [descriptor valueForKey:@"fields"] : nil;
    Class panelClass = NSClassFromString(@"YTIPlaylistPanelRenderer");
    for (id field in fields) {
        NSString *name = [field valueForKey:@"name"];
        if (![name isKindOfClass:NSString.class]) continue;
        SEL msgClassSel = NSSelectorFromString(@"msgClass");
        Class type = [field respondsToSelector:msgClassSel]
            ? ((Class (*)(id, SEL))objc_msgSend)(field, msgClassSel) : Nil;
        if (found == nil && panelClass != Nil && type == panelClass) found = name;
    }
    cached = found ?: @"playlist";
    return cached;
}

// The video a watch-next response belongs to, but only once the player is
// actually on it, so prefetched responses never touch the queue.
static NSString *DNYTQueueStartedVideoID(id response) {
    id videoID = nil;
    @try {
        videoID = [response valueForKeyPath:
            @"currentVideoEndpoint.watchEndpoint.videoId"];
    } @catch (__unused NSException *exception) {
        videoID = nil;
    }
    if (![videoID isKindOfClass:NSString.class] || [videoID length] == 0) {
        return DNYTQueueCurrentOverride;
    }
    id live = DNYTQueueValue(DNYTQueuePlayerViewController,
                               @[@"currentVideoID", @"contentVideoID"]);
    if ([videoID isEqual:DNYTQueueCurrentOverride] || [videoID isEqual:live] ||
        [videoID isEqual:DNYTQueueActiveVideo]) {
        return videoID;
    }
    return nil;
}

static void DNYTQueueInjectPanel(id response) {
    DNYTLastWatchNextResponse = response;
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return;
    if (DNYTQueue().count == 0) return;
    @try {
        id contents = [response valueForKey:@"contents"];
        id single = [contents valueForKey:@"singleColumnWatchNextResults"];
        if (single == nil) return;
        id existing = [single valueForKey:@"playlist"];
        NSString *field = existing != nil ? DNYTQueuePanelField(existing) : @"playlist";
        id current = existing != nil ? [existing valueForKey:field] : nil;
        id owner = current != nil ? DNYTQueueValue(current, @[@"playlistId"]) : nil;
        if ([owner isKindOfClass:NSString.class] && [owner length] != 0) {
            if (![owner isEqual:@"DNYTQueue"]) {
                    return;
            }
        }
        DNYTQueueNoteStarted(DNYTQueueStartedVideoID(response));
        id panel = DNYTQueuePanelRenderer();
        if (panel == nil) return;
        id wrapper = DNYTQueueMessage(
            @"YTISingleColumnWatchNextResultsRenderer_"
            @"SingleColumnWatchNextPlaylistSupportedRenderers");
        if (wrapper == nil) return;
        [wrapper setValue:panel forKey:DNYTQueuePanelField(wrapper)];
        [single setValue:wrapper forKey:@"playlist"];
        DNYTQueuePanelInjected = YES;
    } @catch (__unused NSException *exception) {
    }
}

static void DNYTQueueSetWatchNext(id receiver, SEL selector, id response) {
    DNYTQueuePlayerViewController = receiver;
    DNYTDebugLog(@"queue", @"setWatchNext player=[%@] video=%@",
          DNYTQueueDescribeHost(receiver),
          DNYTQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]));
    id fresh = DNYTQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]);
    DNYTQueueCurrentOverride =
        [fresh isKindOfClass:NSString.class] ? fresh : nil;
    if (DNYTQueueCurrentOverride.length != 0) {
        DNYTQueueActiveVideo = DNYTQueueCurrentOverride;
        DNYTQueueActiveVideoTime = 0;
    }
    DNYTQueuePauseIfPending(receiver, DNYTQueueCurrentOverride, NO);
    DNYTQueueInjectPanel(response);
    DNYTQueueCurrentOverride = nil;
    if (OriginalSetWatchNext == NULL) return;
    ((void (*)(id, SEL, id))OriginalSetWatchNext)(receiver, selector, response);
}

static void DNYTQueuePrepareWatchNext(id receiver, SEL selector, id response) {
    DNYTQueueInjectPanel(response);
    if (OriginalPrepareWatchNext != NULL) {
        ((void (*)(id, SEL, id))OriginalPrepareWatchNext)(
            receiver, selector, response);
    }
}




static void DNYTQueueViewUpdateWatchNext(id receiver, SEL selector,
                                           id response) {
    DNYTQueueWatchViewController = receiver;
    DNYTDebugLog(@"queue", @"viewUpdateWatchNext watch=[%@]",
          DNYTQueueDescribeHost(receiver));
    DNYTQueuePanelInjected = NO;
    DNYTQueueInjectPanel(response);
    if (OriginalViewUpdateWatchNext != NULL) {
        ((void (*)(id, SEL, id))OriginalViewUpdateWatchNext)(
            receiver, selector, response);
    }
}


static void DNYTQueueEnableEditing(id panelController, id queueController) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return;
    NSArray<NSString *> *flags = @[@"_enableSwipeToRemove",
                                   @"_enableQueueEditBuffer",
                                   @"_queuePhase4Enabled"];
    for (NSString *flag in flags) {
        @try {
            [panelController setValue:@YES forKey:flag];
        } @catch (__unused NSException *exception) {
        }
    }
    @try {
        [queueController setValue:@YES forKey:@"userModifiedQueue"];
    } @catch (__unused NSException *exception) {
    }
}

static id DNYTQueuePanelInit(id receiver, SEL selector, id account,
                               id responder) {
    id result = NULL;
    if (OriginalPanelInit != NULL) {
        result = ((id (*)(id, SEL, id, id))OriginalPanelInit)(
            receiver, selector, account, responder);
    }
    DNYTQueuePanelController = result;
    return result;
}

static id DNYTQueuePanelInitQueue(id receiver, SEL selector, id account,
                                    id responder, id controller) {
    id result = NULL;
    if (OriginalPanelInitQueue != NULL) {
        result = ((id (*)(id, SEL, id, id, id))OriginalPanelInitQueue)(
            receiver, selector, account, responder, controller);
    }
    DNYTQueuePanelController = result;
    DNYTQueueControllerInstance = controller;
    DNYTQueueEnableEditing(result, controller);
    DNYTQueueRestoreLoopMode(result);
    return result;
}

static id DNYTQueueControllerInit(id receiver, SEL selector, id account,
                                    id responder) {
    id result = NULL;
    if (OriginalQueueControllerInit != NULL) {
        result = ((id (*)(id, SEL, id, id))OriginalQueueControllerInit)(
            receiver, selector, account, responder);
    }
    DNYTQueueControllerInstance = result;
    return result;
}

static BOOL DNYTQueueIsActive(void) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    return DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID()) != NSNotFound;
}

static void DNYTQueueDidPressNext(id receiver, SEL selector, id sender) {
    if (DNYTQueueStep(1, YES)) {
        return;
    }
    if (DNYTQueueIsActive()) {
        return;
    }
    if (OriginalDidPressNext == NULL) return;
    ((void (*)(id, SEL, id))OriginalDidPressNext)(receiver, selector, sender);
}

static void DNYTQueueDidPressPrevious(id receiver, SEL selector, id sender) {
    if (DNYTQueueStep(-1, YES)) {
        return;
    }
    if (DNYTQueueIsActive()) {
        return;
    }
    if (OriginalDidPressPrevious == NULL) return;
    ((void (*)(id, SEL, id))OriginalDidPressPrevious)(receiver, selector,
                                                      sender);
}

static void DNYTQueueAutonavPlayNext(id receiver, SEL selector) {
    // Returning to the live edge of a stream can report it as ended; a live
    // stream never hands over to the queue.
    id player = DNYTQueuePlayerViewController;
    id playing = DNYTQueueValue(player, @[@"currentVideoID", @"contentVideoID"]);
    NSString *current = [playing isKindOfClass:NSString.class] ? playing : DNYTQueueActiveVideo;
    const BOOL live = DNYTQueueVideoIsLive(current, player);
    if (live) {
        if (OriginalAutonavPlayNext != NULL) {
            ((void (*)(id, SEL))OriginalAutonavPlayNext)(receiver, selector);
        }
        return;
    }
    BOOL active = DNYTQueueIsActive();
    if (active && DNYTQueueOverlayLoop()) {
        if (DNYTQueueReplayCurrent()) return;
    }
    if (DNYTQueueStep(1, NO)) {
        return;
    }
    if (active) {
        return;
    }
    if (OriginalAutonavPlayNext == NULL) return;
    ((void (*)(id, SEL))OriginalAutonavPlayNext)(receiver, selector);
}


// Applies a move or removal made in YouTube's queue controller to the local
// queue. Only videos the controller dropped are removed, and only videos it
// knows about are reordered; anything else (e.g. queued while idle) stays put.
static void DNYTQueueSyncFromController(id controller,
                                          NSArray<NSString *> *before) {
    if (!DNYTFeatureEnabled(DNYTQueueKey) || DNYTQueueSyncSuppressed) {
        return;
    }
    NSArray<NSString *> *after = DNYTQueueControllerIDs(controller);
    if (after == nil) return;
    NSMutableArray *queue = DNYTQueue();
    __block BOOL changed = NO;
    for (NSString *videoID in before) {
        if ([after containsObject:videoID]) continue;
        NSUInteger index = DNYTQueueIndexOfVideo(videoID);
        if (index == NSNotFound) continue;
        DNYTQueueRemoveAt(index);
        changed = YES;
    }
    NSMutableIndexSet *slots = [NSMutableIndexSet indexSet];
    for (NSUInteger index = 0; index < queue.count; index++) {
        if ([after containsObject:queue[index][@"videoId"]]) [slots addIndex:index];
    }
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSString *videoID in after) {
        NSUInteger index = DNYTQueueIndexOfVideo(videoID);
        if (index == NSNotFound) continue;
        if ([ordered indexOfObjectIdenticalTo:queue[index]] != NSNotFound) continue;
        [ordered addObject:queue[index]];
    }
    if (ordered.count == slots.count) {
        NSArray *snapshot = [queue copy];
        __block NSUInteger next = 0;
        [slots enumerateIndexesUsingBlock:^(NSUInteger slot, __unused BOOL *stop) {
            if (snapshot[slot] != ordered[next]) changed = YES;
            queue[slot] = ordered[next++];
        }];
    }
    if (changed) DNYTQueueSave();
}

static void DNYTQueueMoveItem(id receiver, SEL selector, id from, id to,
                                BOOL triggered) {
    NSArray *before = DNYTQueueControllerIDs(receiver);
    if (OriginalMoveItem != NULL) {
        ((void (*)(id, SEL, id, id, BOOL))OriginalMoveItem)(
            receiver, selector, from, to, triggered);
    }
    DNYTQueueSyncFromController(receiver, before);
}

static void DNYTQueueRemoveItem(id receiver, SEL selector, id path,
                                  BOOL triggered) {
    NSArray *before = DNYTQueueControllerIDs(receiver);
    if (OriginalRemoveItem != NULL) {
        ((void (*)(id, SEL, id, BOOL))OriginalRemoveItem)(
            receiver, selector, path, triggered);
    }
    DNYTQueueSyncFromController(receiver, before);
}

static void DNYTQueueRemoveIndex(id receiver, SEL selector,
                                   unsigned long long index) {
    NSArray *before = DNYTQueueControllerIDs(receiver);
    if (OriginalRemoveIndex != NULL) {
        ((void (*)(id, SEL, unsigned long long))OriginalRemoveIndex)(
            receiver, selector, index);
    }
    DNYTQueueSyncFromController(receiver, before);
}

static void DNYTQueueClearQueue(id receiver, SEL selector) {
    // YouTube clears its own controller internally (e.g. when the player
    // closes); the local queue is only cleared by the user's Clear action.
    if (OriginalClearQueue != NULL) {
        ((void (*)(id, SEL))OriginalClearQueue)(receiver, selector);
    }
}

static BOOL DNYTQueueCanMoveItem(id receiver, SEL selector, id from, id to) {
    if (DNYTQueueIsActive()) return YES;
    if (OriginalCanMoveItem == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id))OriginalCanMoveItem)(receiver, selector,
                                                            from, to);
}

static NSDictionary *DNYTQueueUpcomingEntry(void) {
    NSArray *queue = [DNYTQueue() copy];
    NSUInteger current = DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
    if (current == NSNotFound || current + 1 >= queue.count) return nil;
    return queue[current + 1];
}

static id DNYTQueueNextVideoTitle(id receiver, SEL selector) {
    NSDictionary *entry = DNYTQueueIsActive() ? DNYTQueueUpcomingEntry()
                                                : nil;
    NSString *title = entry[@"title"];
    if (title.length != 0) return title;
    if (entry != nil) return entry[@"videoId"];
    if (OriginalNextVideoTitle == NULL) return nil;
    return ((id (*)(id, SEL))OriginalNextVideoTitle)(receiver, selector);
}

static long long DNYTQueueNextVideoIndex(id receiver, SEL selector) {
    if (DNYTQueueIsActive()) {
        NSUInteger current =
            DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
        if (current != NSNotFound && current + 1 < DNYTQueue().count) {
            return (long long)(current + 1);
        }
    }
    if (OriginalNextVideoIndex == NULL) return -1;
    return ((long long (*)(id, SEL))OriginalNextVideoIndex)(receiver, selector);
}

static void DNYTQueueReplaceAutoplay(id receiver, SEL selector, id response) {
    if (DNYTQueueIsActive()) {
        return;
    }
    if (OriginalReplaceAutoplay == NULL) return;
    ((void (*)(id, SEL, id))OriginalReplaceAutoplay)(receiver, selector,
                                                     response);
}

static void DNYTQueueCellControllerSetCell(id receiver, SEL selector,
                                             id cell) {
    if (DNYTQueueIsActive()) {
        for (NSString *flag in @[@"_enableSwipeToRemove",
                                 @"_enableSwipeToRemoveInPlaylistWatchEp2"]) {
            @try {
                [receiver setValue:@YES forKey:flag];
            } @catch (__unused NSException *exception) {
            }
        }
    }
    if (OriginalCellControllerSetCell == NULL) return;
    ((void (*)(id, SEL, id))OriginalCellControllerSetCell)(receiver, selector,
                                                            cell);
}

static double DNYTQueueAlphaForIndex(id receiver, SEL selector,
                                       unsigned long long index) {
    double value = 1.0;
    if (OriginalAlphaForIndex != NULL) {
        value = ((double (*)(id, SEL, unsigned long long))OriginalAlphaForIndex)(
            receiver, selector, index);
    }
    if (DNYTQueueIsActive()) {
        if (value < 1.0) {
        }
        return 1.0;
    }
    return value;
}




static void DNYTQueueClearSlideBackground(UIView *view, NSUInteger depth) {
    if (view == nil || depth > 3) return;
    if ([NSStringFromClass([view class]) isEqualToString:
            @"YTSlideForActionsView"]) {
        view.backgroundColor = UIColor.clearColor;
        view.opaque = NO;
    }
    for (UIView *child in view.subviews) {
        DNYTQueueClearSlideBackground(child, depth + 1);
    }
}

static void DNYTQueueSlideLayoutSubviews(id receiver, SEL selector) {
    if (OriginalSlideLayoutSubviews != NULL) {
        ((void (*)(id, SEL))OriginalSlideLayoutSubviews)(receiver, selector);
    }
    if (!DNYTQueueIsActive()) return;
    if (![receiver isKindOfClass:UIView.class]) return;
    UIView *view = receiver;
    UIView *content = nil;
    @try {
        id value = [receiver valueForKey:@"contentView"];
        content = [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        content = nil;
    }
    const BOOL sliding = content != nil &&
        fabs(CGRectGetMinX(content.frame)) > 0.5;
    view.backgroundColor = sliding
        ? [UIColor colorWithWhite:0.62 alpha:1.0]
        : UIColor.clearColor;
}

static void DNYTQueueUpdateCellForIndex(id receiver, SEL selector, id cell,
                                          __unused long long index) {
    if (OriginalUpdateCellForIndex != NULL) {
        ((void (*)(id, SEL, id, long long))OriginalUpdateCellForIndex)(
            receiver, selector, cell, index);
    }
    if (!DNYTQueueIsActive()) return;
    if ([cell isKindOfClass:UIView.class]) {
        DNYTQueueClearSlideBackground(cell, 0);
    }
}

static void DNYTQueueCellPrepareForReuse(id receiver, SEL selector) {
    @try {
        id button = [receiver valueForKey:@"_swipeToRevealButton"];
        if ([button isKindOfClass:UIView.class]) {
            UIView *view = button;
            view.hidden = YES;
            view.frame = CGRectZero;
        }
    } @catch (__unused NSException *exception) {
    }
    @try {
        [receiver setValue:@NO forKey:@"_isRemovingWithAnimation"];
    } @catch (__unused NSException *exception) {
    }
    if ([receiver isKindOfClass:UIView.class]) {
        UIView *cell = receiver;
        DNYTQueueClearSlideBackground(cell, 0);
        cell.alpha = 1.0;
        cell.transform = CGAffineTransformIdentity;
        for (UIView *subview in cell.subviews) {
            subview.alpha = 1.0;
            subview.transform = CGAffineTransformIdentity;
        }
    }
    if (OriginalCellPrepareForReuse == NULL) return;
    ((void (*)(id, SEL))OriginalCellPrepareForReuse)(receiver, selector);
}

static void DNYTQueueSetCanReorder(id receiver, SEL selector, BOOL value) {
    if (OriginalSetCanReorder == NULL) return;
    ((void (*)(id, SEL, BOOL))OriginalSetCanReorder)(receiver, selector,
        DNYTQueueIsActive() ? YES : value);
}

static BOOL DNYTQueueAllowsReordering(id receiver, SEL selector,
                                        CGPoint point) {
    if (DNYTQueueIsActive()) return YES;
    if (OriginalAllowsReordering == NULL) return NO;
    return ((BOOL (*)(id, SEL, CGPoint))OriginalAllowsReordering)(
        receiver, selector, point);
}

static void DNYTQueueSetVideoCountText(id receiver, SEL selector, id text,
                                         BOOL countHidden, BOOL shuffleEnabled,
                                         BOOL shuffleSelected,
                                         BOOL loopEnabled, BOOL loopSelected,
                                         BOOL saveEnabled, BOOL shareEnabled,
                                         BOOL saveSelected, BOOL actionEnabled,
                                         long long loopMode, id renderer,
                                         BOOL useRendererSaveIcons,
                                         BOOL headerHidden) {
    if (OriginalSetVideoCountText == NULL) return;
    if (DNYTQueueIsActive()) {
        shuffleEnabled = YES;
        loopEnabled = YES;
        actionEnabled = YES;
        loopMode = DNYTQueueSavedLoopMode();
        loopSelected = loopMode != 0;
    }
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL,
               BOOL, long long, id, BOOL, BOOL))OriginalSetVideoCountText)(
        receiver, selector, text, countHidden, shuffleEnabled, shuffleSelected,
        loopEnabled, loopSelected, saveEnabled, shareEnabled, saveSelected,
        actionEnabled, loopMode, renderer, useRendererSaveIcons, headerHidden);
}

static IMP OriginalLegacySetVideoCountText;
static IMP OriginalShouldShowPlaylist;

static void DNYTQueueLegacySetVideoCountText(id receiver, SEL selector, id text,
                                               BOOL countHidden, BOOL shuffleEnabled,
                                               BOOL shuffleSelected,
                                               BOOL loopEnabled, BOOL loopSelected,
                                               BOOL saveEnabled, BOOL shareEnabled,
                                               BOOL saveSelected, BOOL actionEnabled,
                                               long long loopMode, id renderer,
                                               BOOL useRendererSaveIcons) {
    if (OriginalLegacySetVideoCountText == NULL) return;
    if (DNYTQueueIsActive()) {
        shuffleEnabled = YES;
        loopEnabled = YES;
        actionEnabled = YES;
        loopMode = DNYTQueueSavedLoopMode();
        loopSelected = loopMode != 0;
    }
    ((void (*)(id, SEL, id, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL, BOOL,
               BOOL, long long, id, BOOL))OriginalLegacySetVideoCountText)(
        receiver, selector, text, countHidden, shuffleEnabled, shuffleSelected,
        loopEnabled, loopSelected, saveEnabled, shareEnabled, saveSelected,
        actionEnabled, loopMode, renderer, useRendererSaveIcons);
}

static BOOL DNYTQueueShouldShowPlaylist(id receiver, SEL selector) {
    if (DNYTQueuePanelController != receiver) {
        DNYTQueuePanelController = receiver;
    }
    if (DNYTQueueIsActive()) return YES;
    if (OriginalShouldShowPlaylist == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalShouldShowPlaylist)(receiver, selector);
}

static void DNYTQueueDidTapShuffle(id receiver, SEL selector) {
    if (!DNYTQueueIsActive()) {
        if (OriginalDidTapShuffle == NULL) return;
        ((void (*)(id, SEL))OriginalDidTapShuffle)(receiver, selector);
        return;
    }
    NSMutableArray *queue = DNYTQueue();
    NSString *currentID = DNYTQueueCurrentVideoID();
    NSUInteger current = DNYTQueueIndexOfVideo(currentID);
    if (current == NSNotFound || queue.count < 3) return;
    NSDictionary *entry = queue[current];
    [queue removeObjectAtIndex:current];
    for (NSUInteger index = queue.count; index > 1; index--) {
        const uint32_t pick = arc4random_uniform((uint32_t)index);
        [queue exchangeObjectAtIndex:index - 1 withObjectAtIndex:pick];
    }
    [queue insertObject:entry atIndex:0];
    DNYTQueueSave();
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    for (NSDictionary *item in queue) {
        [order addObject:item[@"videoId"] ?: @"?"];
    }
    DNYTQueueRebuildWatchPage();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        DNYTQueueRefreshPanel();
        DNYTQueueApplyLoopMode(DNYTQueuePanelController,
                                 DNYTQueueSavedLoopMode());
    });
}

static long long DNYTQueueSavedLoopMode(void) {
    id value = DNYTPreferenceObject(DNYTQueueLoopKey);
    return [value respondsToSelector:@selector(longLongValue)]
        ? [value longLongValue] : 0;
}

static void DNYTQueueStoreLoopMode(long long mode) {
    DNYTSetPreferenceObject(DNYTQueueLoopKey, @(mode));
}

static void DNYTQueueApplyLoopMode(id controller, long long mode) {
    if (controller == nil) return;
    @try {
        [controller setValue:@(mode) forKey:@"loopMode"];
    } @catch (__unused NSException *exception) {
    }
    id collection = nil;
    @try {
        collection =
            [controller valueForKey:@"playlistPanelCollectionViewController"];
    } @catch (__unused NSException *exception) {
        collection = nil;
    }
    if (collection == nil) return;
    @try {
        if ([collection respondsToSelector:@selector(setLoopButtonMode:)]) {
            ((void (*)(id, SEL, long long))objc_msgSend)(collection,
                @selector(setLoopButtonMode:), mode);
        }
        if ([collection respondsToSelector:@selector(setLoopButtonSelected:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(collection,
                @selector(setLoopButtonSelected:), mode != 0);
        }
    } @catch (__unused NSException *exception) {
    }
}

static void DNYTQueueRestoreLoopMode(id controller) {
    if (controller == nil || !DNYTQueueIsActive()) return;
    DNYTQueueApplyLoopMode(controller, DNYTQueueSavedLoopMode());
}

static void DNYTQueueClearAll(void) {
    [DNYTQueue() removeAllObjects];
    DNYTQueueSave();
    id controller = DNYTQueueControllerInstance;
    if ([controller respondsToSelector:@selector(clearQueue)]) {
        @try {
            ((void (*)(id, SEL))objc_msgSend)(controller,
                @selector(clearQueue));
        } @catch (__unused NSException *exception) {
        }
    }
    DNYTShowNotice(DNYTLocalized(@"Queue cleared"));
    DNYTQueueRebuildWatchPage();
}

static void DNYTQueueConfirmClear(void) {
    DNYTShowYouTubeConfirmation(DNYTLocalized(@"Clear queue"),
        DNYTLocalized(@"Remove every video from the queue?"),
        DNYTLocalized(@"Clear"), ^{
        DNYTQueueClearAll();
    });
}

// Closing the miniplayer ends the queue, as it ends YouTube's own.
// Originals of hooks installed on every class implementing a selector,
// keyed "selector|class"; a receiver finds its own through its class chain.
static NSMutableDictionary<NSString *, NSValue *> *DNYTQueueFoundOriginals;

static IMP DNYTQueueFoundOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil;
         cls = class_getSuperclass(cls)) {
        NSValue *value = DNYTQueueFoundOriginals[[NSString
            stringWithFormat:@"%s|%@", sel_getName(selector),
            NSStringFromClass(cls)]];
        if (value != nil) return (IMP)value.pointerValue;
    }
    return NULL;
}

// Hooks each selector on every app class whose own method list has it; the
// miniplayer comes in more than one flavour. Only the method lists are read:
// asking the runtime to look a method up would run +initialize on classes
// that are not ready for it this early.
static void DNYTQueueInstallFoundHooks(NSDictionary<NSString *, NSValue *> *hooks) {
    if (DNYTQueueFoundOriginals == nil) {
        DNYTQueueFoundOriginals = [NSMutableDictionary dictionary];
    }
    NSMutableSet<NSString *> *missing = [NSMutableSet setWithArray:hooks.allKeys];
    for (NSString *name in DNYTAppClassNames()) {
        Class cls = NSClassFromString(name);
        if (cls == Nil) continue;
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int index = 0; index < count; index++) {
            NSString *selectorName = NSStringFromSelector(
                method_getName(methods[index]));
            NSValue *replacement = hooks[selectorName];
            if (replacement == nil) continue;
            IMP original = NULL;
            if (!DNYTInstallInstanceHook(name, selectorName,
                                           (IMP)replacement.pointerValue,
                                           &original)) {
                continue;
            }
            DNYTQueueFoundOriginals[[NSString stringWithFormat:@"%@|%@",
                selectorName, name]] =
                [NSValue valueWithPointer:(void *)original];
            [missing removeObject:selectorName];
            DNYTDebugLog(@"queue", @"hook %@ on %@", selectorName, name);
        }
        free(methods);
    }
    for (NSString *selectorName in missing) {
        DNYTDebugLog(@"queue", @"hook %@: no class", selectorName);
    }
}

// Drops the queue without touching the watch page, for when it is closing.
static void DNYTQueueDropAll(void) {
    if (!DNYTFeatureEnabled(DNYTQueueKey) || DNYTQueue().count == 0) return;
    [DNYTQueue() removeAllObjects];
    DNYTQueueSetCursor(nil);
    DNYTQueueSave();
}

static void DNYTQueueDidDismissMiniBar(id receiver, SEL selector) {
    DNYTDebugLog(@"queue", @"miniplayer dismissed queue=%lu",
                      (unsigned long)DNYTQueue().count);
    DNYTQueueDropAll();
    IMP original = DNYTQueueFoundOriginal(receiver, selector);
    if (original == NULL) return;
    ((void (*)(id, SEL))original)(receiver, selector);
}

static void DNYTQueueDidTapAction(id receiver, SEL selector, id button) {
    if (!DNYTQueueIsActive()) {
        if (OriginalDidTapAction == NULL) return;
        ((void (*)(id, SEL, id))OriginalDidTapAction)(receiver, selector,
                                                      button);
        return;
    }
    UIView *source = [button isKindOfClass:UIView.class] ? button : nil;
    DNYTDownloadCoordinator *coordinator =
        DNYTDownloadCoordinator.sharedCoordinator;
    NSMutableArray *actions = [NSMutableArray array];
    if (DNYTQueue().count != 0 && DNYTDownloadsEnabled()) {
        [actions addObject:[coordinator nativeSheetAction:
            DNYTLocalized(@"Download") icon:@"arrow.down.circle"
            handler:^{
                NSArray *queue = [DNYTQueue() copy];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        DNYTPresentVideoListDownloadMenu(queue,
                            DNYTLocalized(@"Queue"), source);
                    });
            }]];
    }
    [actions addObject:[coordinator nativeSheetAction:
        DNYTLocalized(@"Clear queue") icon:@"trash" handler:^{
            DNYTQueueConfirmClear();
        }]];
    [coordinator presentPlaylistSheetWithTitle:nil subtitle:nil
                                    sourceView:source actions:actions];
}

static void DNYTQueueDidTapLoop(id receiver, SEL selector) {
    if (OriginalDidTapLoop != NULL) {
        ((void (*)(id, SEL))OriginalDidTapLoop)(receiver, selector);
    }
    if (!DNYTQueueIsActive()) return;
    const long long resolved = (DNYTQueueSavedLoopMode() + 1) % 3;
    DNYTQueueStoreLoopMode(resolved);
    DNYTQueueApplyLoopMode(receiver, resolved);
}

static BOOL DNYTQueueHasStep(NSInteger offset) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    NSUInteger current = DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
    if (current == NSNotFound) {
        return offset > 0 && DNYTQueueNextIndex() != NSNotFound;
    }
    if (DNYTQueueSavedLoopMode() != 0) return DNYTQueue().count > 1;
    const NSInteger target = (NSInteger)current + offset;
    return target >= 0 && target < (NSInteger)DNYTQueue().count;
}

static BOOL DNYTQueueAutonavHasNext(id receiver, SEL selector) {
    if (DNYTQueueHasStep(1)) return YES;
    if (OriginalAutonavHasNext == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalAutonavHasNext)(receiver, selector);
}

static BOOL DNYTQueueAutonavHasPrevious(id receiver, SEL selector) {
    if (DNYTQueueHasStep(-1)) return YES;
    if (OriginalAutonavHasPrevious == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalAutonavHasPrevious)(receiver, selector);
}

static BOOL DNYTQueueControllerHasNext(id receiver, SEL selector) {
    if (DNYTQueueHasStep(1)) return YES;
    if (OriginalQueueHasNext == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalQueueHasNext)(receiver, selector);
}

static BOOL DNYTQueueControllerHasPrevious(id receiver, SEL selector) {
    if (DNYTQueueHasStep(-1)) return YES;
    if (OriginalQueueHasPrevious == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalQueueHasPrevious)(receiver, selector);
}

static unsigned long long DNYTQueueNextNavigable(id receiver, SEL selector) {
    if (DNYTQueueHasStep(1)) {
        NSUInteger current =
            DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
        if (current != NSNotFound) {
            const NSUInteger count = DNYTQueue().count;
            return (unsigned long long)((current + 1) % MAX(count, 1u));
        }
        return (unsigned long long)DNYTQueueNextIndex();
    }
    if (OriginalNextNavigable == NULL) return 0;
    return ((unsigned long long (*)(id, SEL))OriginalNextNavigable)(receiver,
                                                                    selector);
}

static unsigned long long DNYTQueuePreviousNavigable(id receiver,
                                                       SEL selector) {
    if (DNYTQueueHasStep(-1)) {
        NSUInteger current =
            DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
        const NSUInteger count = DNYTQueue().count;
        if (current != NSNotFound && count != 0) {
            return (unsigned long long)(current == 0 ? count - 1 : current - 1);
        }
    }
    if (OriginalPreviousNavigable == NULL) return 0;
    return ((unsigned long long (*)(id, SEL))OriginalPreviousNavigable)(
        receiver, selector);
}

static id DNYTQueuePanelByline(id receiver, SEL selector) {
    if (DNYTQueueIsActive()) {
        NSUInteger current =
            DNYTQueueIndexOfVideo(DNYTQueueCurrentVideoID());
        const NSUInteger count = DNYTQueue().count;
        if (current != NSNotFound && count != 0) {
            return [NSString stringWithFormat:@"%@ • %lu/%lu",
                DNYTLocalized(@"Queue"), (unsigned long)(current + 1),
                (unsigned long)count];
        }
    }
    if (OriginalPanelByline == NULL) return nil;
    return ((id (*)(id, SEL))OriginalPanelByline)(receiver, selector);
}

static BOOL DNYTQueueIsQueue(id receiver, SEL selector) {
    if (DNYTQueuePanelController != receiver) {
        DNYTQueuePanelController = receiver;
    }
    if (DNYTQueueIsActive()) return YES;
    if (OriginalIsQueue == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalIsQueue)(receiver, selector);
}

static BOOL DNYTQueueHasContents(id receiver, SEL selector) {
    if (DNYTQueuePanelController != receiver) {
        DNYTQueuePanelController = receiver;
    }
    if (DNYTQueueIsActive()) return YES;
    if (OriginalHasQueueContents == NULL) return NO;
    return ((BOOL (*)(id, SEL))OriginalHasQueueContents)(receiver, selector);
}

// Whether the player is on a live stream. At the live edge the playback time
// equals the length, which would otherwise look like the end of the video.
BOOL DNYTQueueVideoIsLive(NSString *videoID, id player) {
    id single = DNYTQueueValue(player, @[@"activeVideo"]);
    SEL pegged = NSSelectorFromString(@"isPeggedToLive");
    if ([single respondsToSelector:pegged] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(single, pegged)) {
        return YES;
    }
    static NSString *cachedID;
    static BOOL cachedLive;
    if (videoID.length != 0 && [videoID isEqualToString:cachedID]) return cachedLive;
    id details = nil;
    @try {
        details = DNYTQueueVideoDetails(
            DNYTQueueValue(player, @[@"contentPlayerResponse", @"playerResponse"]));
        if (details == nil && videoID.length != 0) {
            details = DNYTQueueVideoDetails(DNYTCachedPlayerResponse(videoID));
        }
    } @catch (__unused NSException *exception) {
    }
    SEL liveSelector = NSSelectorFromString(@"isLive");
    if (details == nil || ![details respondsToSelector:liveSelector]) return NO;
    const BOOL live = ((BOOL (*)(id, SEL))objc_msgSend)(details, liveSelector);
    cachedID = [videoID copy];
    cachedLive = live;
    return live;
}

static void DNYTQueueHandlePlaybackTime(NSNotification *notification) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return;
    id receiver = notification.object;
    if (receiver == nil) return;
    // Feed previews run their own player; only the watch player drives the
    // queue and names its current video.
    id watchPlayer = DNYTQueuePlayerViewController;
    if (watchPlayer != nil && receiver != watchPlayer) return;
    DNYTQueueResponder = receiver;
    id live = DNYTQueueValue(receiver, @[@"currentVideoID", @"contentVideoID"]);
    if ([live isKindOfClass:NSString.class] && [live length] != 0 &&
        ![live isEqualToString:DNYTQueueActiveVideo]) {
        DNYTQueueActiveVideo = live;
        DNYTQueueActiveVideoTime = 0;
        if (receiver == DNYTQueuePlayerViewController &&
            DNYTQueueNoteStarted(live)) {
            DNYTQueueRefreshPanel();
        }
    }
    DNYTQueuePauseIfPending(receiver, live, YES);
    if (DNYTQueue().count == 0) return;
    SEL totalSelector = NSSelectorFromString(@"currentVideoTotalMediaTime");
    if (![receiver respondsToSelector:totalSelector]) return;
    const double total = ((double (*)(id, SEL))objc_msgSend)(receiver, totalSelector);
    const double time = [notification.userInfo[@"time"] doubleValue];
    if (total <= 0.0 || time <= 0.0) return;
    // Track the video that is finishing itself rather than the last requested
    // ID, which prefetching changes; otherwise a late tick from the old video
    // advances a second time and skips a queued item.
    NSString *finishing = [live isKindOfClass:NSString.class] && [live length] != 0
        ? (NSString *)live : DNYTLastVideoID();
    if (finishing.length == 0) return;
    if (DNYTQueueVideoIsLive(finishing, receiver)) return;
    const BOOL advanced =
        [finishing isEqualToString:DNYTQueueAdvancedFromVideoID];
    if (time < total - 0.75) {
        if (advanced && time < MAX(total - 5.0, total * 0.5)) {
            DNYTQueueAdvancedFromVideoID = nil;
        }
        return;
    }
    if (advanced) return;
    if (DNYTQueueIndexOfVideo(finishing) == NSNotFound) {
        // Only the watch player, never a muted feed preview, hands over to
        // the queue after a video that was opened outside it.
        if (receiver != DNYTQueuePlayerViewController ||
            !DNYTQueueVideoIsOpen() ||
            DNYTQueueNextIndex() == NSNotFound) {
            return;
        }
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.Playback.AutoplayDisabled")) {
        return;
    }
    DNYTQueueAdvancedFromVideoID = finishing;
    DNYTQueueAdvance(finishing);
}


static NSString *const DNYTQueueSentinelPrefix = @"DNYTQ|";

static id DNYTQueueSentinelCommand(NSString *action, NSString *videoID) {
    id command = DNYTQueueMessage(@"YTICommand");
    if (command == nil) return nil;
    NSString *marker = [NSString stringWithFormat:@"%@%@|%@",
        DNYTQueueSentinelPrefix, action, videoID];
    [command setValue:[marker dataUsingEncoding:NSUTF8StringEncoding]
               forKey:@"clickTrackingParams"];
    return command;
}

static id DNYTQueueMenuItem(NSString *label, NSString *action,
                              NSString *videoID) {
    id wrapper = DNYTQueueMessage(@"YTIMenuItemSupportedRenderers");
    id item = DNYTQueueMessage(@"YTIMenuServiceItemRenderer");
    id command = DNYTQueueSentinelCommand(action, videoID);
    if (wrapper == nil || item == nil || command == nil) return nil;
    id text = DNYTQueueFormatted(label);
    if (text != nil) [item setValue:text forKey:@"text"];
    [item setValue:command forKey:@"serviceEndpoint"];
    [wrapper setValue:item forKey:@"menuServiceItemRenderer"];
    return wrapper;
}

static id DNYTQueueItemMenu(NSString *videoID) {
    id supported = DNYTQueueMessage(@"YTIMenuSupportedRenderers");
    id renderer = DNYTQueueMessage(@"YTIMenuRenderer");
    if (supported == nil || renderer == nil) return nil;
    NSMutableArray *items = [renderer valueForKey:@"itemsArray"];
    if (items == nil) return nil;
    id playNext = DNYTQueueMenuItem(DNYTLocalized(@"Play next in queue"),
                                      @"next", videoID);
    id remove = DNYTQueueMenuItem(DNYTLocalized(@"Remove from queue"),
                                    @"remove", videoID);
    if (playNext != nil) [items addObject:playNext];
    if (remove != nil) [items addObject:remove];
    if (items.count == 0) return nil;
    [supported setValue:renderer forKey:@"menuRenderer"];
    return supported;
}

static BOOL DNYTQueueHandleSentinel(id command) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    NSString *dump = DNYTQueueClip(command, 600);
    NSRange range = [dump rangeOfString:DNYTQueueSentinelPrefix];
    if (range.location == NSNotFound) return NO;
    NSString *tail = [dump substringFromIndex:NSMaxRange(range)];
    NSArray<NSString *> *parts = [tail componentsSeparatedByString:@"|"];
    if (parts.count < 2) return NO;
    NSString *action = parts[0];
    NSString *videoID = [parts[1] substringToIndex:
        MIN((NSUInteger)11, [parts[1] length])];
    NSUInteger index = DNYTQueueIndexOfVideo(videoID);
    if (index == NSNotFound) return NO;
    NSDictionary *entry = DNYTQueue()[index];
    if ([action isEqualToString:@"remove"]) {
        DNYTQueueRemoveAt(index);
        DNYTQueueSave();
        id controller = DNYTQueueControllerInstance;
        if ([controller respondsToSelector:@selector(removeVideoID:)]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(controller,
                    @selector(removeVideoID:), videoID);
            } @catch (__unused NSException *exception) {
            }
        }
        DNYTShowNotice(DNYTLocalized(@"Removed from queue"));
        DNYTQueueRebuildWatchPage();
    } else if ([action isEqualToString:@"next"]) {
        NSUInteger target = DNYTQueueUpcomingIndex(DNYTQueueOpenVideoID());
        if (index < target) target--;
        if (index == target) {
            DNYTShowNotice(DNYTLocalized(@"Playing next"));
            return YES;
        }
        [DNYTQueue() removeObjectAtIndex:index];
        [DNYTQueue() insertObject:entry atIndex:MIN(target,
            DNYTQueue().count)];
        DNYTQueueSave();
        DNYTShowNotice(DNYTLocalized(@"Playing next"));
    } else {
        return NO;
    }
    DNYTQueueRefreshPanel();
    return YES;
}

static BOOL DNYTQueueHandleDiscovery(id command, id view) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    NSString *params = nil;
    @try {
        params = DNYTQueueDiscoveryParams(command);
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (params.length == 0) return NO;
    NSString *decoded = [params stringByRemovingPercentEncoding] ?: params;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:decoded
        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (data.length == 0) return NO;
    int position = 0;
    NSString *videoID = DNYTQueueVideoIDFromParams(data, &position);
    if (videoID.length == 0) return NO;
    if (position != 2 && position != 3) return NO;
    DNYTQueueAdd(videoID, DNYTQueueTitleNearView(view), position == 2);
    return YES;
}

static void DNYTQueueDiscoveryExecute(id receiver, SEL selector, id command,
                                        id entry, id view, id sender) {
    if (DNYTQueueHandleDiscovery(command, view)) return;
    if (OriginalDiscoveryExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalDiscoveryExecute)(
        receiver, selector, command, entry, view, sender);
}


static NSString *DNYTQueueClip(id object, NSUInteger limit) {
    NSString *text = nil;
    @try {
        text = [object description];
    } @catch (__unused NSException *exception) {
        return @"<description failed>";
    }
    if (text.length == 0) return @"<empty>";
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (text.length <= limit) return text;
    return [text substringToIndex:limit];
}




// Queue adds that carry the video directly (queueAddEndpoint, or the
// queueAddMenuItemCommand YouTube sends when nothing is playing).
static BOOL DNYTQueueHandleEndpointAdd(NSString *dump, id view) {
    NSRange marker = [dump rangeOfString:@"queue_add_endpoint"];
    if (marker.location == NSNotFound) marker = [dump rangeOfString:@"queueAddEndpoint"];
    if (marker.location == NSNotFound) {
        marker = [dump rangeOfString:@"queue_add_menu_item_command"];
    }
    if (marker.location == NSNotFound) {
        marker = [dump rangeOfString:@"queueAddMenuItemCommand"];
    }
    // Only a command that is itself a queue add, not one (like a menu) that
    // merely contains queue options somewhere inside it.
    if (marker.location == NSNotFound || marker.location > 300) return NO;
    if ([dump containsString:@"menu_renderer"] ||
        [dump containsString:@"menuRenderer"] ||
        [dump containsString:@"popup"]) {
        return NO;
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"video_?[iI]d:\\s*\"([A-Za-z0-9_-]{11})\""
                                                               options:0 error:NULL];
    });
    NSRange tail = NSMakeRange(marker.location, dump.length - marker.location);
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
                                                           range:tail];
    if (match == nil) return NO;
    NSString *videoID = [dump substringWithRange:[match rangeAtIndex:1]];
    NSString *upper = dump.uppercaseString;
    const BOOL playNext = [upper containsString:@"AFTER_CURRENT"] ||
        [upper containsString:@"PLAY_NEXT"];
    DNYTQueueAdd(videoID, DNYTQueueTitleNearView(view), playNext);
    return YES;
}

static BOOL DNYTQueueHandleMenuAdd(id command, id view) {
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return NO;
    NSString *dump = nil;
    @try {
        dump = [command description];
    } @catch (__unused NSException *exception) {
        return NO;
    }
    if (![dump containsString:@"getWatchNextQueueAddCommand"]) {
        return DNYTQueueHandleEndpointAdd(dump, view);
    }
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"getWatchNextQueueAddCommand\\]\\s*params:\\s*\"([^\"]+)\""
                                                               options:0 error:NULL];
    });
    NSTextCheckingResult *match = [expression firstMatchInString:dump options:0
        range:NSMakeRange(0, dump.length)];
    if (match == nil) return NO;
    NSString *params = [dump substringWithRange:[match rangeAtIndex:1]];
    NSString *decoded = [params stringByRemovingPercentEncoding] ?: params;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:decoded
        options:NSDataBase64DecodingIgnoreUnknownCharacters];
    NSString *videoID = data.length ? DNYTQueueVideoIDFromParams(data, NULL) : nil;
    if (videoID.length == 0) return NO;
    BOOL playNext = YES;
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    for (NSUInteger index = 0; index + 1 < data.length; index++) {
        if (bytes[index] == 0x18 && (bytes[index + 1] == 0x01 || bytes[index + 1] == 0x02)) {
            playNext = bytes[index + 1] == 0x01;
            break;
        }
    }
    DNYTQueueAdd(videoID, DNYTQueueTitleNearView(view), playNext);
    return YES;
}

static id DNYTQueueConditionalItem(id wrapper) {
    SEL getter = NSSelectorFromString(@"menuConditionalServiceItemRenderer");
    SEL has = NSSelectorFromString(@"hasMenuConditionalServiceItemRenderer");
    if (![wrapper respondsToSelector:getter] || ![wrapper respondsToSelector:has]) return nil;
    if (!((BOOL (*)(id, SEL))objc_msgSend)(wrapper, has)) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(wrapper, getter);
}

void DNYTQueuePrepareMenuRenderers(id renderers) {
    if (![renderers isKindOfClass:NSArray.class]) return;
    if (!DNYTFeatureEnabled(DNYTQueueKey)) return;
    NSMutableDictionary<NSString *, id> *commands = [NSMutableDictionary dictionary];
    NSMutableArray *upsells = [NSMutableArray array];
    for (id wrapper in renderers) {
        id item = DNYTQueueConditionalItem(wrapper);
        if (item == nil) continue;
        NSString *dump = [item description];
        NSString *icon = [dump containsString:@"QUEUE_PLAY_NEXT"] ? @"next"
            : ([dump containsString:@"ADD_TO_REMOTE_QUEUE"] ? @"last" : nil);
        if (icon == nil) continue;
        if ([dump containsString:@"getWatchNextQueueAddCommand"]) {
            if (commands[icon] == nil) commands[icon] = [item valueForKey:@"serviceEndpoint"];
        } else if ([dump containsString:@"SPunlimited"]) {
            [upsells addObject:@[item, icon]];
        }
    }
    for (NSArray *pair in upsells) {
        id command = commands[pair[1]];
        if (command == nil) continue;
        id item = pair[0];
        [item setValue:command forKey:@"serviceEndpoint"];
        SEL clearIcon = NSSelectorFromString(@"setSecondaryIcon:");
        if ([item respondsToSelector:clearIcon]) {
            ((void (*)(id, SEL, id))objc_msgSend)(item, clearIcon, nil);
        }
    }
}

static BOOL DNYTQueueRouterHandle(id receiver, SEL selector, id command,
                                    id entry, id view, id sender) {
    DNYTQueueNoteRouter(receiver, OriginalRouterHandle, NO, view, sender);
    if (DNYTQueueHandleMenuAdd(command, view)) return YES;
    if (DNYTQueueHandleSentinel(command)) return YES;
    if (DNYTQueueHandleDiscovery(command, view)) return YES;
    if (OriginalRouterHandle == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id))OriginalRouterHandle)(
        receiver, selector, command, entry, view, sender);
}

static BOOL DNYTQueueRouterHandleCompletion(id receiver, SEL selector,
                                              id command, id entry, id view,
                                              id sender, id block) {
    DNYTQueueNoteRouter(receiver, OriginalRouterHandleCompletion, YES, view,
                          sender);
    if (DNYTQueueHandleMenuAdd(command, view)) return YES;
    if (DNYTQueueHandleSentinel(command)) return YES;
    if (DNYTQueueHandleDiscovery(command, view)) return YES;
    if (OriginalRouterHandleCompletion == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id, id))OriginalRouterHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static BOOL DNYTQueueScopedRouterHandle(id receiver, SEL selector, id command,
                                          id entry, id view, id sender) {
    DNYTQueueNoteRouter(receiver, OriginalScopedRouterHandle, NO, view,
                          sender);
    if (DNYTQueueHandleMenuAdd(command, view)) return YES;
    if (DNYTQueueHandleSentinel(command)) return YES;
    if (DNYTQueueHandleDiscovery(command, view)) return YES;
    if (OriginalScopedRouterHandle == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id))OriginalScopedRouterHandle)(
        receiver, selector, command, entry, view, sender);
}

static BOOL DNYTQueueScopedRouterHandleCompletion(id receiver, SEL selector,
                                                    id command, id entry,
                                                    id view, id sender,
                                                    id block) {
    DNYTQueueNoteRouter(receiver, OriginalScopedRouterHandleCompletion, YES,
                          view, sender);
    if (DNYTQueueHandleMenuAdd(command, view)) return YES;
    if (DNYTQueueHandleSentinel(command)) return YES;
    if (DNYTQueueHandleDiscovery(command, view)) return YES;
    if (OriginalScopedRouterHandleCompletion == NULL) return NO;
    return ((BOOL (*)(id, SEL, id, id, id, id, id))
        OriginalScopedRouterHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static IMP OriginalLegacyQueueMenuAdd;
static IMP OriginalLegacyWatchNextQueueAdd;

static void DNYTLegacyQueueMenuAdd(id receiver, SEL selector, id command,
                                     id entry, id view, id sender) {
    if (DNYTQueueHandleMenuAdd(command, view)) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalLegacyQueueMenuAdd)(
        receiver, selector, command, entry, view, sender);
}

static void DNYTLegacyWatchNextQueueAdd(id receiver, SEL selector, id command,
                                          id entry, id view, id sender) {
    if (DNYTQueueHandleMenuAdd(command, view)) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalLegacyWatchNextQueueAdd)(
        receiver, selector, command, entry, view, sender);
}

// This YouTube build routes queue menu taps to the Impl subclasses, which
// override the base-class methods hooked above.
static IMP OriginalImplMenuExecute;
static IMP OriginalImplMenuExecuteCompletion;
static IMP OriginalImplMenuHandle;
static IMP OriginalImplMenuHandleCompletion;
static IMP OriginalImplWatchNextExecute;
static IMP OriginalImplWatchNextExecuteCompletion;

static BOOL DNYTQueueTakeMenuCommand(id command, id view, id sender) {
    DNYTQueueCommandSender = sender;
    DNYTQueueCommandView = view;
    return DNYTQueueHandleMenuAdd(command, view);
}

static CFAbsoluteTime DNYTQueueMenuTapTime;

static void DNYTImplMenuExecute(id receiver, SEL selector, id command,
                                  id entry, id view, id sender) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplMenuExecute)(
        receiver, selector, command, entry, view, sender);
}

static void DNYTImplMenuExecuteCompletion(id receiver, SEL selector,
                                            id command, id entry, id view,
                                            id sender, id block) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuExecuteCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))OriginalImplMenuExecuteCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static void DNYTImplMenuHandle(id receiver, SEL selector, id command,
                                 id entry, id view, id sender) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuHandle == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplMenuHandle)(
        receiver, selector, command, entry, view, sender);
}

static void DNYTImplMenuHandleCompletion(id receiver, SEL selector,
                                           id command, id entry, id view,
                                           id sender, id block) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplMenuHandleCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))OriginalImplMenuHandleCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

static void DNYTImplWatchNextExecute(id receiver, SEL selector, id command,
                                       id entry, id view, id sender) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplWatchNextExecute == NULL) return;
    ((void (*)(id, SEL, id, id, id, id))OriginalImplWatchNextExecute)(
        receiver, selector, command, entry, view, sender);
}

static void DNYTImplWatchNextExecuteCompletion(id receiver, SEL selector,
                                                 id command, id entry,
                                                 id view, id sender,
                                                 id block) {
    if (DNYTQueueTakeMenuCommand(command, view, sender)) return;
    if (OriginalImplWatchNextExecuteCompletion == NULL) return;
    ((void (*)(id, SEL, id, id, id, id, id))
        OriginalImplWatchNextExecuteCompletion)(
        receiver, selector, command, entry, view, sender, block);
}

void DNYTInstallQueueHooks(void) {
    DNYTInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTImplMenuExecute, &OriginalImplMenuExecute);
    DNYTInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:completionBlock:",
        (IMP)DNYTImplMenuExecuteCompletion,
        &OriginalImplMenuExecuteCompletion);
    DNYTInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"handleQueueAddMenuItemWithCommand:entry:fromView:sender:",
        (IMP)DNYTImplMenuHandle, &OriginalImplMenuHandle);
    DNYTInstallInstanceHook(@"YTQueueAddMenuItemCommandHandlerImpl",
        @"handleQueueAddMenuItemWithCommand:entry:fromView:sender:"
        @"completionBlock:",
        (IMP)DNYTImplMenuHandleCompletion,
        &OriginalImplMenuHandleCompletion);
    DNYTInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTImplWatchNextExecute, &OriginalImplWatchNextExecute);
    DNYTInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:completionBlock:",
        (IMP)DNYTImplWatchNextExecuteCompletion,
        &OriginalImplWatchNextExecuteCompletion);
    DNYTInstallInstanceHook(@"YTQueueAddMenuItemCommandHandler",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTLegacyQueueMenuAdd, &OriginalLegacyQueueMenuAdd);
    DNYTInstallInstanceHook(@"YTGetWatchNextQueueAddCommandHandler",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTLegacyWatchNextQueueAdd, &OriginalLegacyWatchNextQueueAdd);
    DNYTInstallInstanceHook(
        @"MDXRequestDeviceDiscoveryCommandHandlerImpl",
        @"executeWithCommand:entry:fromView:sender:",
        (IMP)DNYTQueueDiscoveryExecute, &OriginalDiscoveryExecute);
    DNYTInstallInstanceHook(
        @"YTDefaultQueueWatchNextResponseParser",
        @"playlistPanelRendererFromWatchNextResponse:",
        (IMP)DNYTQueuePanelParse, &OriginalPanelParse);
    if (!DNYTInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"setVideoCountText:videoCountHidden:shuffleEnabled:shuffleSelected:"
        @"loopEnabled:loopSelected:saveEnabled:shareEnabled:saveSelected:"
        @"actionEnabled:loopMode:playlistPanelRenderer:useRendererSaveIcons:"
        @"headerHidden:",
        (IMP)DNYTQueueSetVideoCountText, &OriginalSetVideoCountText)) {
        DNYTInstallInstanceHook(@"YTPlaylistPanelSectionController",
            @"setVideoCountText:videoCountHidden:shuffleEnabled:shuffleSelected:"
            @"loopEnabled:loopSelected:saveEnabled:shareEnabled:saveSelected:"
            @"actionEnabled:loopMode:playlistPanelRenderer:useRendererSaveIcons:",
            (IMP)DNYTQueueLegacySetVideoCountText, &OriginalLegacySetVideoCountText);
    }
    DNYTInstallInstanceHook(@"YTPlaylistPanelController",
        @"didTapShuffleButton", (IMP)DNYTQueueDidTapShuffle,
        &OriginalDidTapShuffle);
    DNYTInstallInstanceHook(@"YTAutoplayAutonavController", @"hasNextVideo",
        (IMP)DNYTQueueAutonavHasNext, &OriginalAutonavHasNext);
    DNYTInstallInstanceHook(@"YTAutoplayAutonavController",
        @"hasPreviousVideo", (IMP)DNYTQueueAutonavHasPrevious,
        &OriginalAutonavHasPrevious);
    DNYTInstallInstanceHook(@"YTQueueController", @"nextNavigableVideoIndex",
        (IMP)DNYTQueueNextNavigable, &OriginalNextNavigable);
    DNYTInstallInstanceHook(@"YTQueueController",
        @"previousNavigableVideoIndex", (IMP)DNYTQueuePreviousNavigable,
        &OriginalPreviousNavigable);
    DNYTInstallInstanceHook(@"YTQueueController", @"hasNextVideo",
        (IMP)DNYTQueueControllerHasNext, &OriginalQueueHasNext);
    DNYTInstallInstanceHook(@"YTQueueController", @"hasPreviousVideo",
        (IMP)DNYTQueueControllerHasPrevious, &OriginalQueueHasPrevious);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController",
        @"didTapActionButton:", (IMP)DNYTQueueDidTapAction,
        &OriginalDidTapAction);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController", @"didTapLoopButton",
        (IMP)DNYTQueueDidTapLoop, &OriginalDidTapLoop);
    DNYTInstallInstanceHook(
        @"YTPlaylistPanelProminentThumbnailVideoCellController", @"setCell:",
        (IMP)DNYTQueueCellControllerSetCell, &OriginalCellControllerSetCell);
    DNYTInstallInstanceHook(@"YTSlideForActionsView", @"layoutSubviews",
        (IMP)DNYTQueueSlideLayoutSubviews, &OriginalSlideLayoutSubviews);
    DNYTInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"updateCell:forIndex:", (IMP)DNYTQueueUpdateCellForIndex,
        &OriginalUpdateCellForIndex);
    DNYTInstallInstanceHook(@"YTPlaylistPanelSectionController",
        @"alphaForIndex:", (IMP)DNYTQueueAlphaForIndex,
        &OriginalAlphaForIndex);
    DNYTInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"prepareForReuse", (IMP)DNYTQueueCellPrepareForReuse,
        &OriginalCellPrepareForReuse);
    DNYTInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"setCanReorder:", (IMP)DNYTQueueSetCanReorder,
        &OriginalSetCanReorder);
    DNYTInstallInstanceHook(@"YTPlaylistPanelProminentThumbnailVideoCell",
        @"allowsReorderingAtPoint:", (IMP)DNYTQueueAllowsReordering,
        &OriginalAllowsReordering);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController", @"nextVideoTitle",
        (IMP)DNYTQueueNextVideoTitle, &OriginalNextVideoTitle);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController", @"nextVideoIndex",
        (IMP)DNYTQueueNextVideoIndex, &OriginalNextVideoIndex);
    DNYTInstallInstanceHook(@"YTQueueAutoplayController",
        @"replaceAutoplayItemsWithWatchNextResponse:",
        (IMP)DNYTQueueReplaceAutoplay, &OriginalReplaceAutoplay);
    DNYTInstallInstanceHook(@"YTQueueController",
        @"canMoveItemAtIndexPath:toIndexPath:", (IMP)DNYTQueueCanMoveItem,
        &OriginalCanMoveItem);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController", @"byline",
        (IMP)DNYTQueuePanelByline, &OriginalPanelByline);
    DNYTInstallInstanceHook(@"YTPlaylistPanelController", @"isQueue",
        (IMP)DNYTQueueIsQueue, &OriginalIsQueue);
    if (!DNYTInstallInstanceHook(@"YTPlaylistPanelController",
        @"hasQueueContents", (IMP)DNYTQueueHasContents,
        &OriginalHasQueueContents)) {
        DNYTInstallInstanceHook(@"YTPlaylistPanelController",
            @"shouldShowPlaylist", (IMP)DNYTQueueShouldShowPlaylist,
            &OriginalShouldShowPlaylist);
    }
    DNYTInstallInstanceHook(@"YTQueueController",
        @"moveItemAtIndexPath:toIndexPath:userTriggered:",
        (IMP)DNYTQueueMoveItem, &OriginalMoveItem);
    DNYTInstallInstanceHook(@"YTQueueController",
        @"removeItemAtIndexPath:userTriggered:",
        (IMP)DNYTQueueRemoveItem, &OriginalRemoveItem);
    DNYTInstallInstanceHook(@"YTQueueController", @"removeQueueItemAtIndex:",
        (IMP)DNYTQueueRemoveIndex, &OriginalRemoveIndex);
    DNYTInstallInstanceHook(@"YTQueueController", @"clearQueue",
        (IMP)DNYTQueueClearQueue, &OriginalClearQueue);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didPressNext:", (IMP)DNYTQueueDidPressNext, &OriginalDidPressNext);
    DNYTInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
        @"didPressPrevious:", (IMP)DNYTQueueDidPressPrevious,
        &OriginalDidPressPrevious);
    DNYTInstallInstanceHook(@"YTAutoplayAutonavController", @"playNext",
        (IMP)DNYTQueueAutonavPlayNext, &OriginalAutonavPlayNext);
    DNYTInstallInstanceHook(
        @"YTWatchViewController", @"updateWithWatchNextResponse:",
        (IMP)DNYTQueueViewUpdateWatchNext, &OriginalViewUpdateWatchNext);
    DNYTInstallInstanceHook(
        @"YTPlaylistPanelController", @"initWithAccountID:parentResponder:",
        (IMP)DNYTQueuePanelInit, &OriginalPanelInit);
    DNYTInstallInstanceHook(
        @"YTPlaylistPanelController",
        @"initWithAccountID:parentResponder:queueController:",
        (IMP)DNYTQueuePanelInitQueue, &OriginalPanelInitQueue);
    DNYTInstallInstanceHook(
        @"YTQueueController", @"initWithAccountID:parentResponder:",
        (IMP)DNYTQueueControllerInit, &OriginalQueueControllerInit);
    DNYTInstallInstanceHook(
        @"YTWatchController", @"prepareWithWatchNextResponse:",
        (IMP)DNYTQueuePrepareWatchNext, &OriginalPrepareWatchNext);
    DNYTInstallInstanceHook(
        @"YTPlayerViewController", @"setWatchNextResponse:",
        (IMP)DNYTQueueSetWatchNext, &OriginalSetWatchNext);
    DNYTInstallInstanceHook(
        @"YTIWatchNextResponse", @"yt_playlistPanelRenderer",
        (IMP)DNYTQueueResponsePanel, &OriginalResponsePanel);
    DNYTInstallInstanceHook(@"YTCommandRouter",
        @"handleCommand:entry:fromView:sender:",
        (IMP)DNYTQueueRouterHandle, &OriginalRouterHandle);
    DNYTInstallInstanceHook(@"YTCommandRouter",
        @"handleCommand:entry:fromView:sender:completionBlock:",
        (IMP)DNYTQueueRouterHandleCompletion, &OriginalRouterHandleCompletion);
    DNYTInstallInstanceHook(@"YTAccountScopedCommandRouter",
        @"handleCommand:entry:fromView:sender:",
        (IMP)DNYTQueueScopedRouterHandle, &OriginalScopedRouterHandle);
    DNYTInstallInstanceHook(@"YTAccountScopedCommandRouter",
        @"handleCommand:entry:fromView:sender:completionBlock:",
        (IMP)DNYTQueueScopedRouterHandleCompletion,
        &OriginalScopedRouterHandleCompletion);
    DNYTQueueInstallFoundHooks(@{
        @"didDismissMiniBar":
            [NSValue valueWithPointer:(void *)DNYTQueueDidDismissMiniBar],
    });
    [NSNotificationCenter.defaultCenter
        addObserverForName:@"DNYTPlaybackTimeDidChange"
                    object:nil
                     queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *notification) {
        DNYTQueueHandlePlaybackTime(notification);
    }];
}

// The Premium page that opens after a queue tap: swap the line under the
// headline for a pointer to Local Queue. That line is the only long 20pt
// regular text without numbers (the price line under it has them).
NSAttributedString *DNYTQueuePremiumText(NSAttributedString *value) {
    if (DNYTQueueMenuTapTime == 0 || CFAbsoluteTimeGetCurrent() - DNYTQueueMenuTapTime > 8.0) return nil;
    if (![value isKindOfClass:NSAttributedString.class] || value.length < 20) return nil;
    NSString *text = value.string;
    UIFont *font = [value attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
    const BOOL bold = [font isKindOfClass:UIFont.class] &&
        (font.fontDescriptor.symbolicTraits & UIFontDescriptorTraitBold);
    const BOOL digits = [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound;
    const BOOL lines = [text containsString:@"\n"];
    const CGFloat size = [font isKindOfClass:UIFont.class] ? font.pointSize : 0.0;
    if (bold || digits || lines || size < 15.0 || size > 24.0) return nil;
    DNYTQueueMenuTapTime = 0;
    DNYTDebugLog(@"queue", @"premium line replaced size=%.1f '%@'", size, [text substringToIndex:MIN((NSUInteger)40, text.length)]);
    NSDictionary *attributes = [value attributesAtIndex:0 effectiveRange:NULL];
    return [[NSAttributedString alloc] initWithString:
        DNYTLocalized(@"To queue videos without Premium, turn on Local Queue in DNYT settings.")
                                           attributes:attributes];
}

// Remember queue taps from video menus while Local Queue is off.
void DNYTQueueWrapMenuActions(id renderers, id actions) {
    if (DNYTFeatureEnabled(DNYTQueueKey)) return;
    if (![renderers isKindOfClass:NSArray.class] || ![actions isKindOfClass:NSArray.class]) return;
    NSMutableSet<NSData *> *tracking = [NSMutableSet set];
    for (id wrapper in (NSArray *)renderers) {
        id item = DNYTQueueConditionalItem(wrapper);
        NSString *dump = [item description];
        if (![dump containsString:@"QUEUE_PLAY_NEXT"] && ![dump containsString:@"QUEUE_PLAY_LAST"] &&
            ![dump containsString:@"ADD_TO_REMOTE_QUEUE"]) continue;
        id params = nil;
        @try { params = [item valueForKey:@"trackingParams"]; } @catch (__unused NSException *e) {}
        if ([params isKindOfClass:NSData.class] && [params length]) [tracking addObject:params];
    }
    DNYTDebugLog(@"queue", @"menu queue items=%lu", (unsigned long)tracking.count);
    if (tracking.count == 0) return;
    SEL getHandler = NSSelectorFromString(@"handler");
    SEL setHandler = NSSelectorFromString(@"setHandler:");
    for (id action in (NSArray *)actions) {
        id params = nil;
        @try { params = [action valueForKey:@"trackingParams"]; } @catch (__unused NSException *e) {}
        if (![params isKindOfClass:NSData.class] || ![tracking containsObject:params]) continue;
        if (![action respondsToSelector:getHandler] || ![action respondsToSelector:setHandler]) continue;
        dispatch_block_t original = ((id (*)(id, SEL))objc_msgSend)(action, getHandler);
        dispatch_block_t wrapped = ^{
            DNYTQueueMenuTapTime = CFAbsoluteTimeGetCurrent();
            DNYTDebugLog(@"queue", @"queue tap without Local Queue");
            if (original) original();
        };
        ((void (*)(id, SEL, id))objc_msgSend)(action, setHandler, wrapped);
    }
}
