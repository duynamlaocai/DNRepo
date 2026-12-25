#import "DeArrow.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <stdatomic.h>

NSString * const DNYTDeArrowThumbModeKey = @"DNYT.Preference.DeArrow.ThumbnailMode";
NSString * const DNYTDeArrowTitlesKey = @"DNYT.Preference.DeArrow.Titles";
NSString * const DNYTStillFramesKey = @"DNYT.Preference.Thumbnails.StillFrame";

static NSString * const DNYTBrandingStoreKey = @"DNYT.Preference.DeArrow.Branding";

static const NSUInteger DNYTStoreLimit = 800;
static const NSUInteger DNYTMaxConcurrent = 4;
static const NSUInteger DNYTRequestsPerMinute = 90;
static const NSUInteger DNYTPendingLimit = 300;
static const NSUInteger DNYTAncestorDepth = 12;
static const NSUInteger DNYTCellTextDepth = 10;
static const NSUInteger DNYTMaxCellText = 10;
static const NSTimeInterval DNYTNegativeTTL = 7 * 24 * 60 * 60;
static const NSInteger DNYTStoreVersion = 2;

static IMP OriginalDownloadImage;
static IMP OriginalCachedImage;
static IMP OriginalApplyProperties;

static const void *DNYTNodeVideoIDKey = &DNYTNodeVideoIDKey;
static const void *DNYTCellVideoIDKey = &DNYTCellVideoIDKey;

static os_unfair_lock DNYTLock = OS_UNFAIR_LOCK_INIT;
static NSUInteger DNYTActiveRequests;
static NSUInteger DNYTWindowCount;
static NSTimeInterval DNYTWindowStart;
static NSMutableSet<NSString *> *DNYTInFlight;
static NSMutableSet<NSString *> *DNYTThumbInFlight;
static NSMutableArray<NSString *> *DNYTPendingIDs;
static NSMapTable *DNYTPendingNodes;
static NSMapTable *DNYTPendingCells;
static NSMutableDictionary<NSString *, NSDictionary *> *DNYTStore;
static NSCache<NSString *, UIImage *> *DNYTImageCache;

static atomic_int DNYTModeCache = -1;
static atomic_int DNYTTitlesCache = -1;
static atomic_int DNYTStillFrameCache = -1;

static void DNYTPumpQueue(void);
static void DNYTApplyTitleToCell(id root, NSString *videoID);

static NSInteger DNYTThumbMode(void) {
    int cached = atomic_load(&DNYTModeCache);
    if (cached >= 0) return cached;
    id stored = DNYTPreferenceObject(DNYTDeArrowThumbModeKey);
    NSInteger mode = [stored respondsToSelector:@selector(integerValue)]
        ? MAX(0, MIN([stored integerValue], 1)) : 0;
    atomic_store(&DNYTModeCache, (int)mode);
    return mode;
}

static BOOL DNYTReplacingTitles(void) {
    int cached = atomic_load(&DNYTTitlesCache);
    if (cached >= 0) return cached != 0;
    BOOL enabled = DNYTFeatureEnabled(DNYTDeArrowTitlesKey);
    atomic_store(&DNYTTitlesCache, enabled ? 1 : 0);
    return enabled;
}

static BOOL DNYTReplacingThumbs(void) {
    return DNYTThumbMode() > 0;
}

static BOOL DNYTAnyFeatureOn(void) {
    return DNYTReplacingThumbs() || DNYTReplacingTitles();
}

// 0 = off, 1-3 = YouTube's auto frames at 25%, 50% and 75% of the video.
static NSInteger DNYTStillFrame(void) {
    int cached = atomic_load(&DNYTStillFrameCache);
    if (cached >= 0) return cached;
    id stored = DNYTPreferenceObject(DNYTStillFramesKey);
    NSInteger frame = [stored respondsToSelector:@selector(integerValue)]
        ? MAX(0, MIN([stored integerValue], 3)) : 0;
    atomic_store(&DNYTStillFrameCache, (int)frame);
    return frame;
}

static id DNYTSend(id object, SEL selector) {
    if (object == nil || selector == NULL) return nil;
    @try {
        if (![object respondsToSelector:selector]) return nil;
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static id DNYTSupernode(id node) {
    return DNYTSend(node, @selector(supernode));
}

static NSArray *DNYTSubnodes(id node) {
    id value = DNYTSend(node, @selector(subnodes));
    return [value isKindOfClass:NSArray.class] ? value : nil;
}

static NSString *DNYTNodeText(id node) {
    id value = DNYTSend(node, @selector(attributedText));
    if ([value isKindOfClass:NSAttributedString.class]) {
        return ((NSAttributedString *)value).string;
    }
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static id DNYTCellRoot(id node) {
    static Class cellClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cellClass = NSClassFromString(@"ELMCellNode");
    });
    if (cellClass == Nil) return nil;
    id current = node;
    for (NSUInteger level = 0; level < DNYTAncestorDepth; level++) {
        if ([current isKindOfClass:cellClass]) return current;
        current = DNYTSupernode(current);
        if (current == nil) break;
    }
    return nil;
}

static NSString *DNYTVideoIDFromURL(NSString *absolute) {
    if (absolute.length == 0) return nil;
    if ([absolute rangeOfString:@"/vi"].location == NSNotFound) return nil;
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"/(?:vi|vi_webp)/([A-Za-z0-9_-]{11})/" options:0 error:nil];
    });
    NSTextCheckingResult *match =
        [expression firstMatchInString:absolute options:0
                                 range:NSMakeRange(0, absolute.length)];
    if (match.numberOfRanges < 2) return nil;
    return [absolute substringWithRange:[match rangeAtIndex:1]];
}

static NSString *DNYTURLString(id value) {
    if ([value isKindOfClass:NSURL.class]) return ((NSURL *)value).absoluteString;
    if ([value isKindOfClass:NSString.class]) return (NSString *)value;
    id resolved = DNYTSend(value, @selector(absoluteString));
    return [resolved isKindOfClass:NSString.class] ? resolved : nil;
}

static void DNYTLoadStore(void) {
    if (DNYTStore != nil) return;
    NSDictionary *stored =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:DNYTBrandingStoreKey];
    DNYTStore = [stored isKindOfClass:NSDictionary.class]
        ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    DNYTImageCache = [NSCache new];
    DNYTImageCache.countLimit = 160;
    DNYTInFlight = [NSMutableSet set];
    DNYTThumbInFlight = [NSMutableSet set];
    DNYTPendingIDs = [NSMutableArray array];
    DNYTPendingNodes = [NSMapTable strongToWeakObjectsMapTable];
    DNYTPendingCells = [NSMapTable strongToWeakObjectsMapTable];
}

static void DNYTEvictLocked(void) {
    if (DNYTStore.count <= DNYTStoreLimit) return;
    NSArray<NSString *> *ordered = [DNYTStore.allKeys sortedArrayUsingComparator:
        ^NSComparisonResult(NSString *left, NSString *right) {
            double a = [DNYTStore[left][@"a"] doubleValue];
            double b = [DNYTStore[right][@"a"] doubleValue];
            if (a < b) return NSOrderedAscending;
            if (a > b) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    NSUInteger drop = DNYTStore.count - (DNYTStoreLimit * 3 / 4);
    if (drop > ordered.count) drop = ordered.count;
    for (NSUInteger index = 0; index < drop; index++) {
        [DNYTStore removeObjectForKey:ordered[index]];
    }
}

static void DNYTPersistStore(void) {
    os_unfair_lock_lock(&DNYTLock);
    DNYTEvictLocked();
    NSDictionary *snapshot = [DNYTStore copy];
    os_unfair_lock_unlock(&DNYTLock);
    if (snapshot != nil) {
        [NSUserDefaults.standardUserDefaults setObject:snapshot
                                                forKey:DNYTBrandingStoreKey];
    }
}

static NSDictionary *DNYTFreshEntryLocked(NSString *videoID) {
    NSDictionary *entry = DNYTStore[videoID];
    if (entry == nil) return nil;
    if ([entry[@"v"] integerValue] < DNYTStoreVersion) {
        [DNYTStore removeObjectForKey:videoID];
        return nil;
    }
    if (entry[@"t"] != nil || entry[@"ti"] != nil) return entry;
    double added = [entry[@"a"] doubleValue];
    if (NSDate.date.timeIntervalSince1970 - added > DNYTNegativeTTL) {
        [DNYTStore removeObjectForKey:videoID];
        return nil;
    }
    return entry;
}

static void DNYTStoreBranding(NSString *videoID, NSNumber *timestamp,
                                NSString *title) {
    if (videoID.length == 0) return;
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"a"] = @(NSDate.date.timeIntervalSince1970);
    entry[@"v"] = @(DNYTStoreVersion);
    if (timestamp != nil) entry[@"t"] = timestamp;
    if (title.length != 0) entry[@"ti"] = title;
    if (timestamp == nil && title.length == 0) entry[@"n"] = @YES;
    os_unfair_lock_lock(&DNYTLock);
    DNYTStore[videoID] = entry;
    [DNYTInFlight removeObject:videoID];
    if (DNYTActiveRequests > 0) DNYTActiveRequests--;
    os_unfair_lock_unlock(&DNYTLock);
    DNYTPersistStore();
    DNYTPumpQueue();
}

static NSString *DNYTStoredTitle(NSString *videoID) {
    if (videoID.length == 0) return nil;
    os_unfair_lock_lock(&DNYTLock);
    id title = DNYTStore[videoID][@"ti"];
    os_unfair_lock_unlock(&DNYTLock);
    return [title isKindOfClass:NSString.class] ? title : nil;
}

static void DNYTApplyImage(id node, NSString *videoID, UIImage *image) {
    if (node == nil || image == nil) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        id current = objc_getAssociatedObject(node, DNYTNodeVideoIDKey);
        if (![current isEqual:videoID]) return;
        SEL setter = NSSelectorFromString(@"setImage:");
        if (![node respondsToSelector:setter]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(node, setter, image);
        } @catch (__unused NSException *exception) {
        }
    });
}

static void DNYTFetchThumbnail(NSString *videoID, double timestamp, id node) {
    if (!DNYTReplacingThumbs()) return;
    os_unfair_lock_lock(&DNYTLock);
    BOOL busy = [DNYTThumbInFlight containsObject:videoID];
    if (!busy) [DNYTThumbInFlight addObject:videoID];
    os_unfair_lock_unlock(&DNYTLock);
    if (busy) return;

    NSString *address = [NSString stringWithFormat:
        @"https://dearrow-thumb.ajay.app/api/v1/getThumbnail?videoID=%@&time=%.3f",
        videoID, timestamp];
    NSURL *URL = [NSURL URLWithString:address];
    if (URL == nil) {
        os_unfair_lock_lock(&DNYTLock);
        [DNYTThumbInFlight removeObject:videoID];
        os_unfair_lock_unlock(&DNYTLock);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = 20.0;
    __weak id weakNode = node;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        os_unfair_lock_lock(&DNYTLock);
        [DNYTThumbInFlight removeObject:videoID];
        os_unfair_lock_unlock(&DNYTLock);
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
            ? (NSHTTPURLResponse *)response : nil;
        UIImage *decoded = (error == nil && http.statusCode == 200 && data.length != 0)
            ? [UIImage imageWithData:data] : nil;
        if (decoded == nil) return;
        os_unfair_lock_lock(&DNYTLock);
        [DNYTImageCache setObject:decoded forKey:videoID];
        os_unfair_lock_unlock(&DNYTLock);
        DNYTApplyImage(weakNode, videoID, decoded);
    }] resume];
}

static void DNYTCollectTextNodes(id node, NSUInteger depth, NSMutableArray *out) {
    if (node == nil || depth > DNYTCellTextDepth ||
        out.count >= DNYTMaxCellText) {
        return;
    }
    static Class textClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        textClass = NSClassFromString(@"ELMTextNode");
    });
    if (textClass != Nil && [node isKindOfClass:textClass]) {
        if (DNYTNodeText(node).length != 0) [out addObject:node];
    }
    for (id child in DNYTSubnodes(node)) {
        DNYTCollectTextNodes(child, depth + 1, out);
    }
}

static BOOL DNYTLooksLikeDuration(NSString *text) {
    static NSRegularExpression *expression;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        expression = [NSRegularExpression regularExpressionWithPattern:
            @"^\\d{1,2}:\\d{2}(:\\d{2})?$" options:0 error:nil];
    });
    return [expression numberOfMatchesInString:text options:0
                                         range:NSMakeRange(0, text.length)] != 0;
}

static void DNYTWriteTitle(id textNode, NSString *title) {
    void (^work)(void) = ^{
        id current = DNYTSend(textNode, @selector(attributedText));
        if (![current isKindOfClass:NSAttributedString.class]) return;
        NSAttributedString *existing = current;
        if ([existing.string isEqualToString:title]) return;
        NSDictionary *attributes = existing.length != 0
            ? [existing attributesAtIndex:0 effectiveRange:NULL] : nil;
        NSAttributedString *replacement =
            [[NSAttributedString alloc] initWithString:title attributes:attributes];
        SEL setter = NSSelectorFromString(@"setAttributedText:");
        if (![textNode respondsToSelector:setter]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(textNode, setter, replacement);
        } @catch (__unused NSException *exception) {
        }
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

static void DNYTApplyTitleToCell(id root, NSString *videoID) {
    if (root == nil || videoID.length == 0 || !DNYTReplacingTitles()) return;

    NSString *title = DNYTStoredTitle(videoID);
    if (title.length == 0) {
        os_unfair_lock_lock(&DNYTLock);
        [DNYTPendingCells setObject:root forKey:videoID];
        os_unfair_lock_unlock(&DNYTLock);
        return;
    }

    NSMutableArray *nodes = [NSMutableArray array];
    DNYTCollectTextNodes(root, 0, nodes);
    if (nodes.count < 2) return;
    id candidate = nodes[nodes.count - 2];
    NSString *text = DNYTNodeText(candidate);
    if ([text isEqualToString:title]) return;
    if (DNYTLooksLikeDuration(text)) return;
    DNYTWriteTitle(candidate, title);
}

static void DNYTApplyPendingTitle(NSString *videoID) {
    if (videoID.length == 0 || !DNYTReplacingTitles()) return;
    os_unfair_lock_lock(&DNYTLock);
    id root = [DNYTPendingCells objectForKey:videoID];
    os_unfair_lock_unlock(&DNYTLock);
    if (root != nil) DNYTApplyTitleToCell(root, videoID);
}

static BOOL DNYTClaimSlotLocked(void) {
    if (DNYTActiveRequests >= DNYTMaxConcurrent) return NO;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    if (now - DNYTWindowStart >= 60.0) {
        DNYTWindowStart = now;
        DNYTWindowCount = 0;
    }
    if (DNYTWindowCount >= DNYTRequestsPerMinute) return NO;
    DNYTWindowCount++;
    DNYTActiveRequests++;
    return YES;
}

static void DNYTFetchBranding(NSString *videoID, id node) {
    NSString *address = [NSString stringWithFormat:
        @"https://sponsor.ajay.app/api/branding?videoID=%@", videoID];
    NSURL *URL = [NSURL URLWithString:address];
    if (URL == nil) return;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL];
    request.timeoutInterval = 15.0;
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    __weak id weakNode = node;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class]
            ? (NSHTTPURLResponse *)response : nil;
        if (error != nil) {
            os_unfair_lock_lock(&DNYTLock);
            [DNYTInFlight removeObject:videoID];
            if (DNYTActiveRequests > 0) DNYTActiveRequests--;
            os_unfair_lock_unlock(&DNYTLock);
            DNYTPumpQueue();
            return;
        }
        id json = (http.statusCode == 200 && data.length != 0)
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if (![json isKindOfClass:NSDictionary.class]) {
            DNYTStoreBranding(videoID, nil, nil);
            return;
        }
        NSDictionary *payload = json;
        NSArray *titles = [payload[@"titles"] isKindOfClass:NSArray.class]
            ? payload[@"titles"] : @[];
        NSArray *thumbnails = [payload[@"thumbnails"] isKindOfClass:NSArray.class]
            ? payload[@"thumbnails"] : @[];

        NSString *useTitle = nil;
        NSDictionary *bestTitle = titles.firstObject;
        if ([bestTitle isKindOfClass:NSDictionary.class]) {
            BOOL trusted = [bestTitle[@"locked"] boolValue] ||
                [bestTitle[@"votes"] integerValue] >= 0;
            id text = bestTitle[@"title"];
            if (trusted && ![bestTitle[@"original"] boolValue] &&
                [text isKindOfClass:NSString.class]) {
                NSString *cleaned = [(NSString *)text
                    stringByReplacingOccurrencesOfString:@">" withString:@""];
                cleaned = [cleaned stringByTrimmingCharactersInSet:
                    NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (cleaned.length != 0) useTitle = cleaned;
            }
        }

        NSNumber *useTimestamp = nil;
        NSDictionary *bestThumb = thumbnails.firstObject;
        if ([bestThumb isKindOfClass:NSDictionary.class]) {
            BOOL trusted = [bestThumb[@"locked"] boolValue] ||
                [bestThumb[@"votes"] integerValue] >= 0;
            id timestamp = bestThumb[@"timestamp"];
            if (trusted && ![bestThumb[@"original"] boolValue] &&
                [timestamp isKindOfClass:NSNumber.class]) {
                useTimestamp = timestamp;
            }
        }

        DNYTStoreBranding(videoID, useTimestamp, useTitle);
        if (useTitle.length != 0) DNYTApplyPendingTitle(videoID);
        if (useTimestamp != nil) {
            DNYTFetchThumbnail(videoID, useTimestamp.doubleValue, weakNode);
        }
    }] resume];
}

static void DNYTPumpQueue(void) {
    while (YES) {
        NSString *videoID = nil;
        id node = nil;
        os_unfair_lock_lock(&DNYTLock);
        while (DNYTPendingIDs.count != 0 && videoID == nil) {
            NSString *candidate = DNYTPendingIDs.firstObject;
            [DNYTPendingIDs removeObjectAtIndex:0];
            if (DNYTFreshEntryLocked(candidate) != nil ||
                [DNYTInFlight containsObject:candidate]) {
                [DNYTPendingNodes removeObjectForKey:candidate];
                continue;
            }
            if (!DNYTClaimSlotLocked()) {
                [DNYTPendingIDs insertObject:candidate atIndex:0];
                break;
            }
            [DNYTInFlight addObject:candidate];
            node = [DNYTPendingNodes objectForKey:candidate];
            [DNYTPendingNodes removeObjectForKey:candidate];
            videoID = candidate;
        }
        os_unfair_lock_unlock(&DNYTLock);
        if (videoID == nil) return;
        DNYTFetchBranding(videoID, node);
    }
}

static void DNYTEnqueueLookup(NSString *videoID, id node) {
    os_unfair_lock_lock(&DNYTLock);
    BOOL known = DNYTFreshEntryLocked(videoID) != nil ||
        [DNYTInFlight containsObject:videoID] ||
        [DNYTPendingIDs containsObject:videoID];
    if (!known) {
        if (DNYTPendingIDs.count >= DNYTPendingLimit) {
            [DNYTPendingIDs removeObjectAtIndex:0];
        }
        [DNYTPendingIDs addObject:videoID];
        if (node != nil) [DNYTPendingNodes setObject:node forKey:videoID];
    }
    os_unfair_lock_unlock(&DNYTLock);
    if (!known) DNYTPumpQueue();
}

static void DNYTConsiderVideo(id node, NSString *videoID) {
    BOOL replacing = DNYTReplacingThumbs();
    os_unfair_lock_lock(&DNYTLock);
    DNYTLoadStore();
    UIImage *ready = replacing ? [DNYTImageCache objectForKey:videoID] : nil;
    NSDictionary *known = DNYTFreshEntryLocked(videoID);
    os_unfair_lock_unlock(&DNYTLock);

    if (ready != nil) {
        DNYTApplyImage(node, videoID, ready);
        return;
    }
    if (known != nil) {
        NSNumber *timestamp = known[@"t"];
        if (replacing && [timestamp isKindOfClass:NSNumber.class]) {
            DNYTFetchThumbnail(videoID, timestamp.doubleValue, node);
        }
        return;
    }
    DNYTEnqueueLookup(videoID, node);
}

static void DNYTNoteImage(id receiver, id URL) {
    NSString *videoID = DNYTVideoIDFromURL(DNYTURLString(URL));
    if (videoID.length == 0) return;

    objc_setAssociatedObject(receiver, DNYTNodeVideoIDKey, videoID,
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    id root = DNYTCellRoot(receiver);
    if (root != nil) {
        objc_setAssociatedObject(root, DNYTCellVideoIDKey, videoID,
                                 OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    DNYTConsiderVideo(receiver, videoID);
    if (root != nil) DNYTApplyTitleToCell(root, videoID);
}

// Swap a video thumbnail URL for one of YouTube's auto-generated frames.
// Live thumbnails are left alone since their frames aren't kept up to date.
static id DNYTStillFrameURL(id URL) {
    NSInteger frame = DNYTStillFrame();
    if (frame == 0) return URL;
    NSString *absolute = DNYTURLString(URL);
    if (absolute.length == 0 || [absolute rangeOfString:@"ytimg.com/vi"].location == NSNotFound) return URL;
    if ([absolute rangeOfString:@"_live"].location != NSNotFound) return URL;
    NSString *videoID = DNYTVideoIDFromURL(absolute);
    if (videoID.length == 0) return URL;
    // Shorts thumbnails (oardefault) have vertical frames at oar1-3.
    BOOL vertical = [absolute rangeOfString:@"/oar"].location != NSNotFound;
    NSURL *still = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://i.ytimg.com/vi/%@/%@%ld.jpg", videoID, vertical ? @"oar" : @"hq", (long)frame]];
    if (still == nil) return URL;
    return [URL isKindOfClass:NSString.class] ? still.absoluteString : still;
}

static id DNYTDownloadImage(id receiver, SEL selector, id URL, BOOL shouldRetry,
                              id callbackQueue, id progress, id completion) {
    if (DNYTAnyFeatureOn()) DNYTNoteImage(receiver, URL);
    URL = DNYTStillFrameURL(URL);
    if (OriginalDownloadImage == NULL) return nil;
    return ((id (*)(id, SEL, id, BOOL, id, id, id))OriginalDownloadImage)(
        receiver, selector, URL, shouldRetry, callbackQueue, progress, completion);
}

static void DNYTCachedImage(id receiver, SEL selector, id URL,
                              id callbackQueue, id completion) {
    if (DNYTAnyFeatureOn()) DNYTNoteImage(receiver, URL);
    URL = DNYTStillFrameURL(URL);
    if (OriginalCachedImage == NULL) return;
    ((void (*)(id, SEL, id, id, id))OriginalCachedImage)(
        receiver, selector, URL, callbackQueue, completion);
}

static void DNYTApplyProperties(id receiver, SEL selector) {
    if (OriginalApplyProperties != NULL) {
        ((void (*)(id, SEL))OriginalApplyProperties)(receiver, selector);
    }
    if (!DNYTReplacingTitles()) return;
    id root = DNYTCellRoot(receiver);
    if (root == nil) return;
    id stored = objc_getAssociatedObject(root, DNYTCellVideoIDKey);
    if (![stored isKindOfClass:NSString.class]) return;
    if (DNYTStoredTitle(stored).length == 0) return;
    DNYTApplyTitleToCell(root, stored);
}

void DNYTDeArrowClearCache(void) {
    os_unfair_lock_lock(&DNYTLock);
    [DNYTStore removeAllObjects];
    [DNYTImageCache removeAllObjects];
    [DNYTPendingIDs removeAllObjects];
    [DNYTPendingCells removeAllObjects];
    os_unfair_lock_unlock(&DNYTLock);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:DNYTBrandingStoreKey];
}

void DNYTInstallDeArrow(void) {
    os_unfair_lock_lock(&DNYTLock);
    DNYTLoadStore();
    os_unfair_lock_unlock(&DNYTLock);

    DNYTInstallInstanceHook(@"ELMImageNode",
        @"downloadImageWithURL:shouldRetry:callbackQueue:downloadProgress:completion:",
        (IMP)DNYTDownloadImage, &OriginalDownloadImage);
    DNYTInstallInstanceHook(@"ELMImageNode",
        @"cachedImageWithURL:callbackQueue:completion:",
        (IMP)DNYTCachedImage, &OriginalCachedImage);
    DNYTInstallInstanceHook(@"ELMTextNode",
        @"controllerDidApplyProperties", (IMP)DNYTApplyProperties,
        &OriginalApplyProperties);

    [NSNotificationCenter.defaultCenter
        addObserverForName:DNYTPreferencesDidChangeNotification
                    object:nil queue:nil
                usingBlock:^(__unused NSNotification *note) {
        atomic_store(&DNYTModeCache, -1);
        atomic_store(&DNYTTitlesCache, -1);
        atomic_store(&DNYTStillFrameCache, -1);
    }];
}
