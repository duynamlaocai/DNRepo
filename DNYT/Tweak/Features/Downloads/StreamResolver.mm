#import "StreamResolver.h"
#import "DownloadLog.h"
#import "../../Runtime/Localization.h"

#import <UIKit/UIKit.h>
#import <VideoToolbox/VideoToolbox.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

@implementation DNYTStreamOption
@end

static id DNYTStreamObject(id receiver, NSArray<NSString *> *selectors) {
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if ([receiver respondsToSelector:selector]) {
            id value = ((id (*)(id, SEL))objc_msgSend)(receiver, selector);
            if (value != nil) {
                return value;
            }
        }
    }
    return nil;
}

static NSInteger DNYTStreamInteger(id receiver, NSArray<NSString *> *selectors) {
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if ([receiver respondsToSelector:selector]) {
            return ((NSInteger (*)(id, SEL))objc_msgSend)(receiver, selector);
        }
    }
    return 0;
}

static NSArray *DNYTArrayValue(id receiver, NSArray<NSString *> *selectors) {
    id value = DNYTStreamObject(receiver, selectors);
    return [value isKindOfClass:NSArray.class] ? value : @[];
}

static NSURL *DNYTURLValue(id value) {
    if ([value isKindOfClass:NSURL.class]) {
        return value;
    }
    if ([value isKindOfClass:NSString.class]) {
        return [NSURL URLWithString:value];
    }
    return nil;
}

static id DNYTFindNestedObject(id object,
                                 NSString *target,
                                 NSHashTable *visited,
                                 NSUInteger depth) {
    if (object == nil || depth > 8 || [visited containsObject:object]) {
        return nil;
    }
    [visited addObject:object];
    id value = DNYTStreamObject(object, @[target]);
    if (value != nil) {
        return value;
    }
    for (NSString *name in @[@"playerData", @"contentPlayerResponse",
                              @"playerResponse", @"playbackData", @"video",
                              @"response", @"shortsPlayerData"]) {
        id nested = DNYTStreamObject(object, @[name]);
        id found = DNYTFindNestedObject(nested, target, visited, depth + 1);
        if (found != nil) {
            return found;
        }
    }
    return nil;
}

static id DNYTNestedObject(id object, NSString *target) {
    NSHashTable *visited = [NSHashTable hashTableWithOptions:
        NSPointerFunctionsObjectPointerPersonality];
    return DNYTFindNestedObject(object, target, visited, 0);
}

static NSString *DNYTStringValue(id value) {
    if ([value isKindOfClass:NSString.class]) {
        return value;
    }
    for (NSString *name in @[@"text", @"string", @"simpleText"]) {
        id nested = DNYTStreamObject(value, @[name]);
        if ([nested isKindOfClass:NSString.class]) {
            return nested;
        }
    }
    return nil;
}

static NSInteger DNYTQualityHeight(NSString *label) {
    NSScanner *scanner = [NSScanner scannerWithString:label ?: @""];
    NSInteger height = 0;
    return [scanner scanInteger:&height] ? height : 0;
}

static NSInteger DNYTVideoPreference(DNYTStreamOption *option) {
    NSString *mime = option.mimeType.lowercaseString;
    if ([mime containsString:@"avc1"]) return 4;
    if ([mime containsString:@"av01"] || [mime containsString:@"av1"]) return 3;
    if ([mime containsString:@"vp09"] || [mime containsString:@"vp9"]) return 2;
    if ([mime containsString:@"video/mp4"]) return 1;
    return 0;
}

static BOOL DNYTHighResolutionSupported(DNYTStreamOption *option) {
    if (option.height <= 1080) return YES;
    NSString *mime = option.mimeType.lowercaseString;
    if ([mime containsString:@"av01"] || [mime containsString:@"av1"]) {
        return VTIsHardwareDecodeSupported('av01');
    }
    if ([mime containsString:@"vp09"] || [mime containsString:@"vp9"]) {
        return VTIsHardwareDecodeSupported('vp09');
    }
    if ([mime containsString:@"hvc1"] || [mime containsString:@"hev1"] ||
        [mime containsString:@"hevc"]) {
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC);
    }
    if ([mime containsString:@"avc1"] || [mime containsString:@"h264"]) {
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_H264);
    }
    return NO;
}

static NSString *DNYTVideoRejectReason(DNYTStreamOption *option) {
    if (![option.mimeType hasPrefix:@"video/"]) return @"not video";
    if (option.itag <= 0) return @"no itag";
    if (![option.mimeType containsString:@"video/mp4"] &&
        ![option.mimeType containsString:@"video/webm"]) {
        return @"container unsupported";
    }
    if (option.height <= 0) return @"no height";
    if (!DNYTHighResolutionSupported(option)) return @"no hardware decode";
    return nil;
}

static id DNYTPlayerData(id playerResponse) {
    return DNYTNestedObject(playerResponse, @"playerData") ?: playerResponse;
}

static id DNYTVideoDetails(id playerResponse) {
    return DNYTNestedObject(playerResponse, @"videoDetails") ?:
        DNYTPlayerData(playerResponse);
}

static id DNYTStreamingData(id playerResponse) {
    id direct = DNYTStreamObject(playerResponse, @[@"streamingData"]);
    return direct ?: DNYTStreamObject(DNYTPlayerData(playerResponse),
                                         @[@"streamingData"]);
}


static DNYTStreamOption *DNYTOptionFromFormat(id format, BOOL adaptive) {
    NSURL *url = DNYTURLValue(DNYTStreamObject(format, @[@"URL", @"url"]));
    if (url != nil && ![url.scheme.lowercaseString hasPrefix:@"http"]) {
        url = nil;
    }

    NSString *mime = DNYTStreamObject(format, @[@"mimeType"]);
    if (![mime isKindOfClass:NSString.class]) {
        mime = @"application/octet-stream";
    }

    DNYTStreamOption *option = [DNYTStreamOption new];
    option.URL = url;
    option.mimeType = mime;
    option.qualityLabel = DNYTStreamObject(format, @[@"qualityLabel", @"audioQuality"]) ?: @"";
    option.xtags = DNYTStreamObject(format, @[@"xtags"]) ?: @"";
    option.bitrate = DNYTStreamInteger(format, @[@"bitrate"]);
    option.itag = DNYTStreamInteger(format, @[@"itag"]);
    option.contentLength = DNYTStreamInteger(format, @[@"contentLength"]);
    option.lastModified = DNYTStreamInteger(format, @[@"lastModified"]);
    option.width = DNYTStreamInteger(format, @[@"width"]);
    option.height = DNYTStreamInteger(format, @[@"height"]);
    option.audioOnly = [mime hasPrefix:@"audio/"] ||
        (adaptive && ![mime hasPrefix:@"video/"]);
    option.adaptive = adaptive;
    option.rawFormat = format;
    id audioTrack = DNYTStreamObject(format, @[@"audioTrack"]);
    NSString *language = DNYTStringValue(DNYTStreamObject(
        audioTrack, @[@"displayName", @"display_name", @"name"]));
    if (language.length == 0) {
        NSString *description = [audioTrack description];
        NSRange marker = [description rangeOfString:@"display_name: \""];
        if (marker.location != NSNotFound) {
            NSUInteger start = NSMaxRange(marker);
            NSRange rest = NSMakeRange(start, description.length - start);
            NSRange end = [description rangeOfString:@"\"" options:0 range:rest];
            if (end.location != NSNotFound) {
                language = [description substringWithRange:
                    NSMakeRange(start, end.location - start)];
            }
        }
    }
    option.languageLabel = language.length != 0 ? language : DNYTLocalized(@"Original audio");
    NSString *trackID = DNYTStringValue(DNYTStreamObject(
        audioTrack, @[@"id_p", @"audioTrackId", @"audioTrackID"]));
    if (trackID.length == 0) {
        NSString *description = [audioTrack description];
        NSRange marker = [description rangeOfString:@"id: \""];
        if (marker.location != NSNotFound) {
            NSUInteger start = NSMaxRange(marker);
            NSRange rest = NSMakeRange(start, description.length - start);
            NSRange end = [description rangeOfString:@"\"" options:0 range:rest];
            if (end.location != NSNotFound) {
                trackID = [description substringWithRange:
                    NSMakeRange(start, end.location - start)];
            }
        }
    }
    option.audioTrackID = trackID ?: @"";
    option.defaultAudio = DNYTStreamInteger(
        audioTrack, @[@"audioIsDefault", @"isDefault", @"defaultAudio"]) != 0;
    return option;
}

@implementation DNYTStreamResolver

+ (NSArray<DNYTStreamOption *> *)optionsFromPlayerResponse:(id)playerResponse {
    id streamingData = DNYTStreamingData(playerResponse);
    if (streamingData == nil) {
        return @[];
    }
    NSMutableArray<DNYTStreamOption *> *result = [NSMutableArray array];
    for (id format in DNYTArrayValue(streamingData, @[@"formatsArray", @"formats"])) {
        DNYTStreamOption *option = DNYTOptionFromFormat(format, NO);
        if (option != nil) {
            [result addObject:option];
        }
    }
    for (id format in DNYTArrayValue(
             streamingData,
             @[@"adaptiveFormatsArray", @"adaptiveFormats"])) {
        DNYTStreamOption *option = DNYTOptionFromFormat(format, YES);
        if (option != nil) {
            [result addObject:option];
        }
    }
    return result;
}

+ (NSArray<DNYTStreamOption *> *)videoOptionsFromPlayerResponse:(id)playerResponse {
    NSArray *options = [self optionsFromPlayerResponse:playerResponse];
    NSMutableDictionary<NSString *, DNYTStreamOption *> *byQuality =
        [NSMutableDictionary dictionary];
    DNYTDownloadLog(@"quality", @"formats=%lu video=%@ decode avc1=%d hevc=%d vp9=%d av1=%d",
        (unsigned long)options.count,
        [self videoIDFromPlayerResponse:playerResponse] ?: @"?",
        VTIsHardwareDecodeSupported(kCMVideoCodecType_H264),
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC),
        VTIsHardwareDecodeSupported('vp09'),
        VTIsHardwareDecodeSupported('av01'));
    for (DNYTStreamOption *option in options) {
        if (option.height <= 0) {
            option.height = DNYTQualityHeight(option.qualityLabel);
        }
        NSString *reason = DNYTVideoRejectReason(option);
        if (reason != nil) {
            if (option.height >= 1080) {
                DNYTDownloadLog(@"quality", @"dropped itag=%ld %@ %@ -> %@",
                    (long)option.itag,
                    option.qualityLabel.length != 0 ? option.qualityLabel : @"-",
                    option.mimeType, reason);
            }
            continue;
        }
        NSString *key = option.qualityLabel.length != 0
            ? option.qualityLabel : [NSString stringWithFormat:@"%ldp", (long)option.height];
        DNYTStreamOption *current = byQuality[key];
        NSInteger preference = DNYTVideoPreference(option);
        NSInteger currentPreference = DNYTVideoPreference(current);
        if (current == nil || preference > currentPreference ||
            (preference == currentPreference && option.bitrate > current.bitrate)) {
            byQuality[key] = option;
        }
    }
    DNYTDownloadLog(@"quality", @"offering %@",
        [[byQuality.allKeys sortedArrayUsingSelector:@selector(compare:)]
            componentsJoinedByString:@", "]);
    return [byQuality.allValues sortedArrayUsingComparator:
        ^NSComparisonResult(DNYTStreamOption *left, DNYTStreamOption *right) {
            if (left.height == right.height) {
                return left.bitrate > right.bitrate ? NSOrderedAscending : NSOrderedDescending;
            }
            return left.height > right.height ? NSOrderedAscending : NSOrderedDescending;
        }];
}

+ (NSArray<DNYTStreamOption *> *)audioOptionsFromPlayerResponse:(id)playerResponse {
    NSArray *options = [self optionsFromPlayerResponse:playerResponse];
    NSMutableDictionary<NSString *, DNYTStreamOption *> *byLanguage =
        [NSMutableDictionary dictionary];
    for (DNYTStreamOption *option in options) {
        if (![option.mimeType hasPrefix:@"audio/mp4"]) {
            continue;
        }
        NSString *key = option.languageLabel.length != 0
            ? option.languageLabel : DNYTLocalized(@"Original audio");
        DNYTStreamOption *current = byLanguage[key];
        if (current == nil || option.isDefaultAudio || option.bitrate > current.bitrate) {
            byLanguage[key] = option;
        }
    }
    return [byLanguage.allValues sortedArrayUsingComparator:
        ^NSComparisonResult(DNYTStreamOption *left, DNYTStreamOption *right) {
            if (left.isDefaultAudio != right.isDefaultAudio) {
                return left.isDefaultAudio ? NSOrderedAscending : NSOrderedDescending;
            }
            return [left.languageLabel localizedCaseInsensitiveCompare:right.languageLabel];
        }];
}

+ (DNYTStreamOption *)bestPiPVideoFromPlayerResponse:(id)playerResponse {
    id streamingData = DNYTStreamingData(playerResponse);
    NSURL *hls = DNYTURLValue(DNYTStreamObject(
        streamingData,
        @[@"hlsManifestURL", @"hlsManifestUrl"]
    ));
    if (hls != nil) {
        DNYTStreamOption *option = [DNYTStreamOption new];
        option.URL = hls;
        option.mimeType = @"application/x-mpegURL";
        option.qualityLabel = @"HLS";
        return option;
    }
    return [self bestVideoFromPlayerResponse:playerResponse];
}

+ (DNYTStreamOption *)bestVideoFromPlayerResponse:(id)playerResponse {
    NSArray<DNYTStreamOption *> *options = [self optionsFromPlayerResponse:playerResponse];
    NSPredicate *video = [NSPredicate predicateWithBlock:
        ^BOOL(DNYTStreamOption *option, NSDictionary *bindings) {
            (void)bindings;
            return !option.isAdaptive &&
                !option.isAudioOnly &&
                [option.mimeType hasPrefix:@"video/"];
        }];
    return [[options filteredArrayUsingPredicate:video]
        sortedArrayUsingComparator:^NSComparisonResult(DNYTStreamOption *left,
                                                        DNYTStreamOption *right) {
            if (left.bitrate == right.bitrate) {
                return NSOrderedSame;
            }
            return left.bitrate > right.bitrate ? NSOrderedAscending : NSOrderedDescending;
        }].firstObject;
}

+ (DNYTStreamOption *)bestAudioFromPlayerResponse:(id)playerResponse {
    NSArray<DNYTStreamOption *> *options = [self optionsFromPlayerResponse:playerResponse];
    NSPredicate *audio = [NSPredicate predicateWithBlock:
        ^BOOL(DNYTStreamOption *option, NSDictionary *bindings) {
            (void)bindings;
            return option.isAudioOnly || [option.mimeType hasPrefix:@"audio/"];
        }];
    return [[options filteredArrayUsingPredicate:audio]
        sortedArrayUsingComparator:^NSComparisonResult(DNYTStreamOption *left,
                                                        DNYTStreamOption *right) {
            if (left.bitrate == right.bitrate) {
                return NSOrderedSame;
            }
            return left.bitrate > right.bitrate ? NSOrderedAscending : NSOrderedDescending;
        }].firstObject;
}

// A title and author from where the download started (a playlist row), for
// responses that come back without them (the TV client's).
static const void *DNYTFallbackTitleKey = &DNYTFallbackTitleKey;
static const void *DNYTFallbackAuthorKey = &DNYTFallbackAuthorKey;

+ (void)setFallbackTitle:(NSString *)title author:(NSString *)author forResponse:(id)playerResponse {
    if (playerResponse == nil) return;
    objc_setAssociatedObject(playerResponse, DNYTFallbackTitleKey, title, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(playerResponse, DNYTFallbackAuthorKey, author, OBJC_ASSOCIATION_COPY_NONATOMIC);
}

+ (NSString *)titleFromPlayerResponse:(id)playerResponse {
    id details = DNYTVideoDetails(playerResponse);
    NSString *title = DNYTStringValue(DNYTStreamObject(
        details, @[@"title", @"videoTitle", @"headline"]));
    if (title.length != 0) return title;
    NSString *fallback = playerResponse ? objc_getAssociatedObject(playerResponse, DNYTFallbackTitleKey) : nil;
    return fallback.length != 0 ? fallback : @"YouTube Video";
}

+ (NSString *)authorFromPlayerResponse:(id)playerResponse {
    id details = DNYTVideoDetails(playerResponse);
    NSString *author = DNYTStringValue(DNYTStreamObject(
        details, @[@"author", @"channelTitle", @"ownerChannelName"]));
    if (author.length != 0) return author;
    NSString *fallback = playerResponse ? objc_getAssociatedObject(playerResponse, DNYTFallbackAuthorKey) : nil;
    return fallback.length != 0 ? fallback : @"YouTube";
}

+ (NSString *)descriptionFromPlayerResponse:(id)playerResponse {
    id details = DNYTVideoDetails(playerResponse);
    id description = DNYTStreamObject(details,
        @[@"shortDescription", @"videoDescription", @"descriptionText"]);
    return [description isKindOfClass:NSString.class]
        ? description : @"";
}

+ (NSString *)videoIDFromPlayerResponse:(id)playerResponse {
    id details = DNYTVideoDetails(playerResponse);
    id videoID = DNYTStreamObject(details, @[@"videoId", @"videoID"]);
    if (![videoID isKindOfClass:NSString.class] || [videoID length] == 0) {
        videoID = DNYTStreamObject(playerResponse, @[@"videoId", @"videoID"]);
    }
    return [videoID isKindOfClass:NSString.class] ? videoID : nil;
}

+ (NSURL *)thumbnailURLFromPlayerResponse:(id)playerResponse {
    id details = DNYTVideoDetails(playerResponse);
    id thumbnail = DNYTStreamObject(details, @[@"thumbnail"]);
    NSArray *items = DNYTArrayValue(thumbnail, @[@"thumbnailsArray", @"thumbnails"]);
    id candidate = items.lastObject;
    return DNYTURLValue(DNYTStreamObject(candidate, @[@"URL", @"url"]));
}

@end
