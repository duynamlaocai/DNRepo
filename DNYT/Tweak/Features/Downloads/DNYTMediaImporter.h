#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^DNYTMediaImportCompletion)(NSUInteger importedCount,
                                            NSError * _Nullable error);

@interface DNYTMediaImporter : NSObject

+ (void)importURLs:(NSArray<NSURL *> *)URLs
          category:(NSString *)category
        completion:(DNYTMediaImportCompletion)completion;

@end

NS_ASSUME_NONNULL_END
