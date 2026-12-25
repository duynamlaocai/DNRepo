#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSNotificationName const DNYTDownloadInfoDidChangeNotification;

FOUNDATION_EXPORT void DNYTAttachSponsorSegments(NSURL *fileURL, NSString *videoID,
                                                 NSString * _Nullable author);
FOUNDATION_EXPORT NSString * _Nullable DNYTStoredChannelName(NSURL *fileURL);
FOUNDATION_EXPORT NSString * _Nullable DNYTStoredVideoID(NSURL *fileURL);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *DNYTStoredSponsorSegments(NSURL *fileURL);
FOUNDATION_EXPORT void DNYTRefreshSponsorSegments(
    NSURL *fileURL, void (^completion)(NSArray<NSDictionary<NSString *, id> *> *segments));

NS_ASSUME_NONNULL_END
