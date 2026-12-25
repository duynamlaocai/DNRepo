#import <Foundation/Foundation.h>
#import <objc/runtime.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT BOOL DNYTInstallInstanceHook(
    NSString *className,
    NSString *selectorName,
    IMP replacement,
    IMP _Nullable * _Nullable originalStorage
);

FOUNDATION_EXPORT BOOL DNYTInstallClassHook(
    NSString *className,
    NSString *selectorName,
    IMP replacement,
    IMP _Nullable * _Nullable originalStorage
);

FOUNDATION_EXPORT BOOL DNYTAddInstanceMethod(
    NSString *className,
    NSString *selectorName,
    IMP implementation,
    const char *typeEncoding
);

FOUNDATION_EXPORT NSUInteger DNYTInstalledHookCount(void);

FOUNDATION_EXPORT NSArray<NSString *> *DNYTAppClassNames(void);

// YouTube's own binary. Found from one of its classes because LiveContainer
// loads it as a library, so the process's main executable is LiveContainer.
FOUNDATION_EXPORT const struct mach_header * _Nullable DNYTYouTubeBinary(void);

NS_ASSUME_NONNULL_END
