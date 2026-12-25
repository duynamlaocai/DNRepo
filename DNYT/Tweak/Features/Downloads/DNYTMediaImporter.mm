#import "DNYTMediaImporter.h"
#import "FFmpegMuxer.h"
#import "MediaArtwork.h"
#import "../../Runtime/Preferences.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static NSString * const DNYTImportErrorDomain = @"DNYTMediaImport";

static NSError *DNYTImportError(NSString *message) {
    return [NSError errorWithDomain:DNYTImportErrorDomain code:1
        userInfo:@{NSLocalizedDescriptionKey: message ?: @"Import failed"}];
}

static NSSet<NSString *> *DNYTVideoExtensions(void) {
    return [NSSet setWithArray:@[@"mp4", @"m4v", @"mov", @"webm", @"mkv"]];
}

static NSSet<NSString *> *DNYTAudioExtensions(void) {
    return [NSSet setWithArray:@[
        @"m4a", @"mp3", @"aac", @"wav", @"flac", @"ogg", @"opus", @"webm"
    ]];
}

static NSSet<NSString *> *DNYTImageExtensions(void) {
    return [NSSet setWithArray:@[@"jpg", @"jpeg", @"png", @"heic", @"webp"]];
}

static NSSet<NSString *> *DNYTSubtitleExtensions(void) {
    return [NSSet setWithArray:@[@"srt", @"vtt"]];
}

static NSString *DNYTSafeImportName(NSString *name) {
    NSCharacterSet *invalid = [NSCharacterSet
        characterSetWithCharactersInString:@"/\\:?%*|\"<>"];
    NSString *safe = [[name componentsSeparatedByCharactersInSet:invalid]
        componentsJoinedByString:@"-"];
    return safe.length == 0 ? @"Imported Media" : safe;
}

static NSURL *DNYTUniqueImportURL(NSURL *directory, NSString *name,
                                    NSString *extension) {
    NSURL *URL = [directory URLByAppendingPathComponent:
        [name stringByAppendingPathExtension:extension]];
    NSInteger suffix = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:URL.path]) {
        URL = [directory URLByAppendingPathComponent:
            [[NSString stringWithFormat:@"%@ %ld", name, (long)suffix++]
                stringByAppendingPathExtension:extension]];
    }
    return URL;
}

static NSString *DNYTMediaStem(NSString *value) {
    NSString *stem = value.lowercaseString;
    for (NSString *suffix in @[
        @"-thumbnail", @"_thumbnail", @" thumbnail",
        @"-artwork", @"_artwork", @" artwork",
        @"-thumb", @"_thumb", @" thumb"
    ]) {
        if ([stem hasSuffix:suffix]) {
            stem = [stem substringToIndex:stem.length - suffix.length];
            break;
        }
    }
    return stem;
}

static NSURL *DNYTMatchingURL(NSArray<NSURL *> *URLs, NSString *stem,
                                BOOL allowFallback) {
    NSString *mediaStem = DNYTMediaStem(stem);
    for (NSURL *URL in URLs) {
        NSString *candidate = DNYTMediaStem(
            URL.lastPathComponent.stringByDeletingPathExtension);
        if ([candidate isEqualToString:mediaStem]) {
            return URL;
        }
    }
    return allowFallback && URLs.count == 1 ? URLs.firstObject : nil;
}

static NSError *DNYTWaitForRemux(NSURL *source, NSURL *destination,
                                    BOOL audioOnly) {
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSError *result = nil;
    DNYTFFmpegCompletion completion = ^(NSError *error) {
        result = error;
        dispatch_semaphore_signal(semaphore);
    };
    if (audioOnly) {
        [DNYTFFmpegMuxer remuxAudioURL:source outputURL:destination
                              completion:completion];
    } else {
        [DNYTFFmpegMuxer normalizeMediaURL:source outputURL:destination
                                  completion:completion];
    }
    dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
    return result;
}

static NSError *DNYTWaitForArtwork(NSData *data, NSURL *mediaURL) {
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSError *result = nil;
    [DNYTFFmpegMuxer embedArtworkData:data mediaURL:mediaURL
        completion:^(NSError *error) {
            result = error;
            dispatch_semaphore_signal(semaphore);
        }];
    dispatch_semaphore_wait(semaphore, DISPATCH_TIME_FOREVER);
    return result;
}

static NSData *DNYTJPEGData(NSURL *URL) {
    UIImage *image = [UIImage imageWithContentsOfFile:URL.path];
    return image == nil ? nil : UIImageJPEGRepresentation(image, 0.9);
}

@implementation DNYTMediaImporter

+ (void)importURLs:(NSArray<NSURL *> *)URLs
          category:(NSString *)category
        completion:(DNYTMediaImportCompletion)completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        BOOL audioCategory = [category isEqualToString:@"Audio"];
        NSSet *mediaExtensions = audioCategory
            ? DNYTAudioExtensions() : DNYTVideoExtensions();
        NSMutableArray<NSURL *> *media = [NSMutableArray array];
        NSMutableArray<NSURL *> *images = [NSMutableArray array];
        NSMutableArray<NSURL *> *subtitles = [NSMutableArray array];
        for (NSURL *URL in URLs) {
            NSString *extension = URL.pathExtension.lowercaseString;
            if ([mediaExtensions containsObject:extension]) [media addObject:URL];
            else if ([DNYTImageExtensions() containsObject:extension]) [images addObject:URL];
            else if ([DNYTSubtitleExtensions() containsObject:extension]) [subtitles addObject:URL];
        }
        NSURL *downloads = [DNYTApplicationSupportDirectory()
            URLByAppendingPathComponent:@"Downloads" isDirectory:YES];
        NSURL *directory = [downloads URLByAppendingPathComponent:category isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:directory
          withIntermediateDirectories:YES attributes:nil error:nil];
        NSUInteger imported = 0;
        NSError *lastError = nil;
        for (NSURL *source in media) {
            NSError *operationError = nil;
            NSString *stem = DNYTSafeImportName(
                source.lastPathComponent.stringByDeletingPathExtension);
            NSString *extension = audioCategory ? @"m4a" : @"mp4";
            NSURL *destination = DNYTUniqueImportURL(directory, stem, extension);
            NSURL *temporary = [directory URLByAppendingPathComponent:
                [NSString stringWithFormat:@".%@.%@", NSUUID.UUID.UUIDString, extension]];
            NSError *remuxError = DNYTWaitForRemux(source, temporary, audioCategory);
            if (remuxError == nil) {
                [NSFileManager.defaultManager moveItemAtURL:temporary
                                                      toURL:destination error:&operationError];
            } else {
                [NSFileManager.defaultManager removeItemAtURL:temporary error:nil];
                destination = DNYTUniqueImportURL(directory, stem,
                    source.pathExtension.lowercaseString);
                [NSFileManager.defaultManager copyItemAtURL:source
                                                       toURL:destination error:&operationError];
            }
            if (operationError != nil) {
                lastError = operationError;
                continue;
            }
            imported++;
            NSURL *image = DNYTMatchingURL(images,
                source.lastPathComponent.stringByDeletingPathExtension,
                media.count == 1);
            NSData *artwork = image == nil
                ? DNYTMediaArtworkData(source) : DNYTJPEGData(image);
            if (artwork.length != 0) {
                NSURL *sidecar = [destination.URLByDeletingPathExtension
                    URLByAppendingPathExtension:@"jpg"];
                [artwork writeToURL:sidecar atomically:YES];
                if (DNYTWaitForArtwork(artwork, destination) == nil) {
                    [NSFileManager.defaultManager removeItemAtURL:sidecar error:nil];
                }
            }
            NSURL *subtitle = DNYTMatchingURL(subtitles,
                source.lastPathComponent.stringByDeletingPathExtension,
                media.count == 1);
            if (subtitle != nil && !audioCategory) {
                NSURL *sidecar = [destination.URLByDeletingPathExtension
                    URLByAppendingPathExtension:subtitle.pathExtension.lowercaseString];
                [NSFileManager.defaultManager copyItemAtURL:subtitle toURL:sidecar error:nil];
            }
        }
        if (media.count == 0 && !audioCategory) {
            for (NSURL *subtitle in subtitles) {
                NSString *stem = subtitle.lastPathComponent.stringByDeletingPathExtension;
                for (NSURL *existing in [NSFileManager.defaultManager
                    contentsOfDirectoryAtURL:directory includingPropertiesForKeys:nil
                    options:NSDirectoryEnumerationSkipsHiddenFiles error:nil] ?: @[]) {
                    if ([existing.lastPathComponent.stringByDeletingPathExtension
                            caseInsensitiveCompare:stem] == NSOrderedSame &&
                        [DNYTVideoExtensions() containsObject:existing.pathExtension.lowercaseString]) {
                        NSURL *sidecar = [existing.URLByDeletingPathExtension
                            URLByAppendingPathExtension:subtitle.pathExtension.lowercaseString];
                        [NSFileManager.defaultManager removeItemAtURL:sidecar error:nil];
                        NSError *copyError = nil;
                        [NSFileManager.defaultManager copyItemAtURL:subtitle toURL:sidecar
                                                              error:&copyError];
                        if (copyError == nil) imported++;
                        else lastError = copyError;
                        break;
                    }
                }
            }
        }
        if (imported == 0 && lastError == nil) {
            lastError = DNYTImportError(@"No matching media was selected");
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSNotificationCenter.defaultCenter
                postNotificationName:@"DNYTDownloadLibraryChanged" object:nil];
            completion(imported, lastError);
        });
    });
}

@end
