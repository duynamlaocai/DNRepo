#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^DNYTSponsorCompletion)(
    NSArray<NSDictionary<NSString *, id> *> *segments
);

@interface DNYTSponsorClient : NSObject
+ (instancetype)sharedClient;
- (void)segmentsForVideoID:(NSString *)videoID
                completion:(DNYTSponsorCompletion)completion;
- (void)segmentsForVideoID:(NSString *)videoID
                categories:(NSArray<NSString *> *)categories
                completion:(DNYTSponsorCompletion)completion;
@end

NS_ASSUME_NONNULL_END
