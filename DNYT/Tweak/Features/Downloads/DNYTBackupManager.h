#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^DNYTBackupCreationCompletion)(NSURL * _Nullable URL,
                                                NSError * _Nullable error);
typedef void (^DNYTBackupRestoreCompletion)(NSError * _Nullable error);

@interface DNYTBackupManager : NSObject

+ (void)createBackupWithCompletion:(DNYTBackupCreationCompletion)completion;
+ (void)createBackupIncludingDownloads:(BOOL)includeDownloads
                            completion:(DNYTBackupCreationCompletion)completion;
+ (void)restoreBackupFromURL:(NSURL *)URL
                  completion:(DNYTBackupRestoreCompletion)completion;

@end

NS_ASSUME_NONNULL_END
