#import "DownloadLog.h"



static const NSUInteger DNYTDownloadLogLimit = 512 * 1024;

static NSURL *DNYTDownloadLogURL(void) {
    static NSURL *cached = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSArray<NSNumber *> *candidates = @[@(NSDocumentDirectory),
                                            @(NSApplicationSupportDirectory),
                                            @(NSCachesDirectory)];
        for (NSNumber *candidate in candidates) {
            NSURL *base = [NSFileManager.defaultManager
                URLsForDirectory:(NSSearchPathDirectory)candidate.unsignedIntegerValue
                       inDomains:NSUserDomainMask].firstObject;
            if (base == nil) continue;
            NSURL *directory = [[base URLByAppendingPathComponent:@"DNYT" isDirectory:YES]
                URLByAppendingPathComponent:@"Logs" isDirectory:YES];
            NSError *error = nil;
            if (![NSFileManager.defaultManager createDirectoryAtURL:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&error]) {
                continue;
            }
            NSURL *probe = [directory URLByAppendingPathComponent:@"downloads.log"];
            if (![NSFileManager.defaultManager fileExistsAtPath:probe.path] &&
                ![[NSData data] writeToURL:probe atomically:YES]) {
                continue;
            }
            cached = probe;
            break;
        }
        if (cached == nil) {
            cached = [NSURL fileURLWithPath:
                [NSTemporaryDirectory() stringByAppendingPathComponent:@"dnyt-downloads.log"]];
        }
        [NSUserDefaults.standardUserDefaults setObject:cached.path
                                                forKey:@"DNYTLogPath"];
    });
    return cached;
}

static dispatch_queue_t DNYTDownloadLogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.dnyt.download-log", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString * const DNYTDebugLogsKey = @"DNYT.Preference.Developer.DebugLogs";

// -1 until read once; the settings toggle is the only thing that changes it.
static _Atomic int DNYTDebugLogsState = -1;

BOOL DNYTDebugLogsEnabled(void) {
    int state = DNYTDebugLogsState;
    if (state < 0) {
        state = [NSUserDefaults.standardUserDefaults boolForKey:DNYTDebugLogsKey] ? 1 : 0;
        DNYTDebugLogsState = state;
    }
    return state == 1;
}

void DNYTSetDebugLogsEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:DNYTDebugLogsKey];
    DNYTDebugLogsState = enabled ? 1 : 0;
}

static void DNYTWriteLogLine(NSString *identifier, NSString *message);

void DNYTDownloadLog(NSString *identifier, NSString *format, ...) {
    if (format.length == 0) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    DNYTWriteLogLine(identifier, message);
}

void DNYTDebugLogWrite(NSString *identifier, NSString *format, ...) {
    if (format.length == 0 || !DNYTDebugLogsEnabled()) return;
    va_list arguments;
    va_start(arguments, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    DNYTWriteLogLine(identifier, message);
}

// Lines are collected on the log queue and written in batches about every
// half second, so logging never waits on the disk. A line that repeats the
// last one within a second is counted instead of written again.
static NSMutableData *DNYTLogBuffer;
static BOOL DNYTLogFlushScheduled;
static NSString *DNYTLastLogLine;
static CFAbsoluteTime DNYTLastLogTime;
static NSUInteger DNYTLogRepeats;
static const NSUInteger DNYTLogBufferLimit = 32 * 1024;

static NSString *DNYTLogStamp(CFAbsoluteTime time) {
    static NSDateFormatter *formatter;
    if (formatter == nil) {
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss '+0000'";
    }
    return [formatter stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:time]];
}

static void DNYTBufferLogLine(NSString *line) {
    if (DNYTLogBuffer == nil) DNYTLogBuffer = [NSMutableData data];
    [DNYTLogBuffer appendData:[line dataUsingEncoding:NSUTF8StringEncoding]];
}

static void DNYTNoteLogRepeats(void) {
    if (DNYTLogRepeats == 0) return;
    DNYTBufferLogLine([NSString stringWithFormat:@"%@ [log] last line repeated %lu more times\n",
                         DNYTLogStamp(DNYTLastLogTime), (unsigned long)DNYTLogRepeats]);
    DNYTLogRepeats = 0;
}

// Runs on the log queue.
static void DNYTFlushLog(void) {
    DNYTLogFlushScheduled = NO;
    DNYTNoteLogRepeats();
    NSData *bytes = DNYTLogBuffer;
    if (bytes.length == 0) return;
    DNYTLogBuffer = nil;
    NSURL *URL = DNYTDownloadLogURL();
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingToURL:URL error:nil];
    unsigned long long size = 0;
    if (handle == nil ||
        ![handle seekToEndReturningOffset:&size error:nil] ||
        ![handle writeData:bytes error:nil]) {
        [handle closeAndReturnError:nil];
        NSMutableData *data = [([NSData dataWithContentsOfURL:URL] ?: NSData.data) mutableCopy];
        [data appendData:bytes];
        [data writeToURL:URL atomically:YES];
        return;
    }
    [handle closeAndReturnError:nil];
    if (size + bytes.length <= DNYTDownloadLogLimit) return;
    NSData *data = [NSData dataWithContentsOfURL:URL];
    NSUInteger keep = DNYTDownloadLogLimit * 3 / 4;
    if (data.length > keep) {
        [[data subdataWithRange:NSMakeRange(data.length - keep, keep)] writeToURL:URL atomically:YES];
    }
}

static void DNYTWriteLogLine(NSString *identifier, NSString *message) {
    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    if (message.length > 4096) message = [message substringToIndex:4096];
    dispatch_async(DNYTDownloadLogQueue(), ^{
        NSString *body = [NSString stringWithFormat:@"[%@] %@",
                          identifier.length == 0 ? @"download" : identifier, message];
        if (DNYTLastLogLine != nil && [body isEqualToString:DNYTLastLogLine] &&
            time - DNYTLastLogTime < 1.0) {
            DNYTLogRepeats++;
            DNYTLastLogTime = time;
            return;
        }
        DNYTNoteLogRepeats();
        DNYTLastLogLine = body;
        DNYTLastLogTime = time;
        DNYTBufferLogLine([NSString stringWithFormat:@"%@ %@\n", DNYTLogStamp(time), body]);
        if (DNYTLogBuffer.length >= DNYTLogBufferLimit) {
            DNYTFlushLog();
        } else if (!DNYTLogFlushScheduled) {
            DNYTLogFlushScheduled = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           DNYTDownloadLogQueue(), ^{ DNYTFlushLog(); });
        }
    });
}

NSString *DNYTDownloadLogContents(void) {
    __block NSString *contents = @"No download activity yet.";
    dispatch_sync(DNYTDownloadLogQueue(), ^{
        DNYTFlushLog();
        NSString *value = [NSString stringWithContentsOfURL:DNYTDownloadLogURL()
            encoding:NSUTF8StringEncoding error:nil];
        if (value.length != 0) contents = value;
    });
    return contents;
}

void DNYTClearDownloadLog(void) {
    dispatch_sync(DNYTDownloadLogQueue(), ^{
        DNYTLogBuffer = nil;
        DNYTLogRepeats = 0;
        DNYTLastLogLine = nil;
        [NSFileManager.defaultManager removeItemAtURL:DNYTDownloadLogURL() error:nil];
    });
}
