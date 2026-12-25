#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void DNYTDownloadLog(NSString *identifier,
                                         NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT BOOL DNYTDebugLogsEnabled(void);
FOUNDATION_EXPORT void DNYTSetDebugLogsEnabled(BOOL enabled);
FOUNDATION_EXPORT void DNYTDebugLogWrite(NSString *identifier,
                                           NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT NSString *DNYTDownloadLogContents(void);
FOUNDATION_EXPORT void DNYTClearDownloadLog(void);

NS_ASSUME_NONNULL_END

// Debug lines cost nothing while debug logging is off: the check comes first,
// so the message and its arguments are never built.
#define DNYTDebugLog(identifier, ...) \
    do { \
        if (DNYTDebugLogsEnabled()) DNYTDebugLogWrite(identifier, __VA_ARGS__); \
    } while (0)
