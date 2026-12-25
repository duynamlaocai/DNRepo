#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void DNYTAiSListRefreshIfStale(void);
FOUNDATION_EXPORT BOOL DNYTAiSListReady(void);
FOUNDATION_EXPORT BOOL DNYTAiSListReportingEnabled(void);
FOUNDATION_EXPORT void DNYTLookupChannelHandle(NSString *videoID,
                                                 void (^completion)(NSString * _Nullable handle,
                                                                    NSString * _Nullable channel,
                                                                    NSString * _Nullable title));
FOUNDATION_EXPORT void DNYTAiSListReportVideo(NSString *videoID);
FOUNDATION_EXPORT id _Nullable DNYTAiSListAppendMenuAction(id _Nullable renderers, id _Nullable actions);
FOUNDATION_EXPORT BOOL DNYTAiSListMatches(NSData *bytes, BOOL blocklist, BOOL warnlist,
                                           NSString * _Nullable * _Nullable matched);

NS_ASSUME_NONNULL_END
