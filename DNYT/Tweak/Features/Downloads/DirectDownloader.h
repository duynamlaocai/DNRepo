#import <Foundation/Foundation.h>
#import "SABRDownloader.h"

@class DNYTStreamOption;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const DNYTDownloadMethodKey;
FOUNDATION_EXPORT BOOL DNYTDirectDownloadsEnabled(void);
FOUNDATION_EXPORT BOOL DNYTTVDownloadsEnabled(void);

@interface DNYTDirectTask : NSObject
- (void)cancel;
// Drops the chunk in flight and waits; resume fetches that chunk again.
- (void)pause;
- (void)resume;
@end

@interface DNYTDirectDownloader : NSObject

+ (void)fetchOptionsForVideoID:(NSString *)videoID
                    completion:(void (^)(NSArray<DNYTStreamOption *> *options))completion;
+ (NSString *)codecNameForOption:(DNYTStreamOption *)option;

+ (DNYTDirectTask *)downloadVideoID:(NSString *)videoID
                          videoOption:(nullable DNYTStreamOption *)videoOption
                          audioOption:(DNYTStreamOption *)audioOption
                            audioOnly:(BOOL)audioOnly
                           identifier:(NSString *)identifier
                             progress:(nullable DNYTSABRProgress)progress
                           completion:(DNYTSABRCompletion)completion;

@end

NS_ASSUME_NONNULL_END
