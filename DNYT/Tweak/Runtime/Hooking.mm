#import "Hooking.h"

#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <string.h>
#import <dlfcn.h>
#import "../Features/Downloads/DownloadLog.h"

static NSObject *DNYTHookLock(void) {
    static NSObject *lock;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [NSObject new];
    });
    return lock;
}

static NSMutableSet<NSString *> *DNYTHookKeys(void) {
    static NSMutableSet<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = [NSMutableSet set];
    });
    return keys;
}

static BOOL DNYTInstallHook(NSString *className,
                              NSString *selectorName,
                              BOOL classMethod,
                              IMP replacement,
                              IMP *originalStorage) {
    if (className.length == 0 || selectorName.length == 0 || replacement == NULL) {
        return NO;
    }

    Class cls = NSClassFromString(className);
    if (cls == Nil) {
        return NO;
    }

    Class targetClass = classMethod ? object_getClass(cls) : cls;
    if (targetClass == Nil) {
        return NO;
    }

    SEL selector = NSSelectorFromString(selectorName);
    Method method = class_getInstanceMethod(targetClass, selector);
    if (method == NULL) {
        return NO;
    }

    NSString *key = [NSString stringWithFormat:@"%@|%@|%@",
                     className,
                     classMethod ? @"+" : @"-",
                     selectorName];

    @synchronized (DNYTHookLock()) {
        if ([DNYTHookKeys() containsObject:key]) {
            return YES;
        }

        IMP original = method_getImplementation(method);
        const char *types = method_getTypeEncoding(method);

        BOOL added = class_addMethod(targetClass, selector, replacement, types);
        if (!added) {
            Method directMethod = class_getInstanceMethod(targetClass, selector);
            if (directMethod == NULL) {
                return NO;
            }
            method_setImplementation(directMethod, replacement);
        }

        if (originalStorage != NULL) {
            *originalStorage = original;
        }
        [DNYTHookKeys() addObject:key];
        return YES;
    }
}

BOOL DNYTInstallInstanceHook(NSString *className,
                               NSString *selectorName,
                               IMP replacement,
                               IMP *originalStorage) {
    return DNYTInstallHook(className, selectorName, NO, replacement, originalStorage);
}

BOOL DNYTInstallClassHook(NSString *className,
                            NSString *selectorName,
                            IMP replacement,
                            IMP *originalStorage) {
    return DNYTInstallHook(className, selectorName, YES, replacement, originalStorage);
}

BOOL DNYTAddInstanceMethod(NSString *className,
                             NSString *selectorName,
                             IMP implementation,
                             const char *typeEncoding) {
    if (className.length == 0 || selectorName.length == 0 ||
        implementation == NULL || typeEncoding == NULL) {
        return NO;
    }

    Class cls = NSClassFromString(className);
    if (cls == Nil) {
        return NO;
    }

    NSString *key = [NSString stringWithFormat:@"%@|add|%@", className, selectorName];
    @synchronized (DNYTHookLock()) {
        if ([DNYTHookKeys() containsObject:key]) {
            return YES;
        }

        BOOL added = class_addMethod(cls,
                                     NSSelectorFromString(selectorName),
                                     implementation,
                                     typeEncoding);
        if (added) {
            [DNYTHookKeys() addObject:key];
            [DNYTHookKeys() addObject:
                [NSString stringWithFormat:@"%@|-|%@", className, selectorName]];
        }
        return added;
    }
}

NSUInteger DNYTInstalledHookCount(void) {
    @synchronized (DNYTHookLock()) {
        return DNYTHookKeys().count;
    }
}

typedef struct {
    void *isa;
    void *superclass;
    void *cacheBuckets;
    void *cacheMask;
    uintptr_t bits;
} DNYTClassLayout;

static const uintptr_t DNYTSwiftFlags = 3;
static const uintptr_t DNYTDataMask = 0x00007ffffffffff8UL;
static const uint32_t DNYTRealizedFlag = 1u << 31;

static const char *DNYTSafeClassName(Class cls) {
    if (cls == Nil) return NULL;
    const uintptr_t bits =
        ((const DNYTClassLayout *)(__bridge const void *)cls)->bits;
    if (bits & DNYTSwiftFlags) return NULL;
    const uintptr_t data = bits & DNYTDataMask;
    if (data == 0) return NULL;
    if (*(const uint32_t *)data & DNYTRealizedFlag) {
        return class_getName(cls);
    }
    return *(const char *const *)(data + 24);
}

static void DNYTCollectSection(const struct mach_header *header,
                                 const char *segment,
                                 NSMutableArray<NSString *> *names) {
    unsigned long size = 0;
    void *section = getsectiondata(
        (const struct mach_header_64 *)header, segment, "__objc_classlist", &size);
    if (section == NULL) return;
    uintptr_t *list = (uintptr_t *)section;
    for (unsigned long index = 0; index < size / sizeof(uintptr_t); index++) {
        const char *name =
            DNYTSafeClassName((__bridge Class)(void *)list[index]);
        if (name == NULL) continue;
        if (strncmp(name, "_Tt", 3) == 0) continue;
        if (strstr(name, "$s") != NULL) continue;
        NSString *value = [NSString stringWithUTF8String:name];
        if (value.length != 0) [names addObject:value];
    }
}

const struct mach_header *DNYTYouTubeBinary(void) {
    static const struct mach_header *image;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        for (NSString *name in @[@"HAMPlayer", @"YTIPlayerResponse", @"YTAppDelegate"]) {
            Class cls = NSClassFromString(name);
            Dl_info info;
            if (cls != Nil && dladdr((__bridge const void *)cls, &info) != 0 && info.dli_fbase != NULL) {
                image = (const struct mach_header *)info.dli_fbase;
                return;
            }
        }
        for (uint32_t index = 0; index < _dyld_image_count(); index++) {
            const struct mach_header *header = _dyld_get_image_header(index);
            if (header != NULL && header->filetype == MH_EXECUTE) {
                image = header;
                return;
            }
        }
    });
    return image;
}

NSArray<NSString *> *DNYTAppClassNames(void) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    const uint32_t imageCount = _dyld_image_count();
    for (uint32_t imageIndex = 0; imageIndex < imageCount; imageIndex++) {
        const char *path = _dyld_get_image_name(imageIndex);
        if (path == NULL) continue;
        if (strstr(path, "/System/") != NULL) continue;
        if (strstr(path, "/usr/lib/") != NULL) continue;
        const struct mach_header *header = _dyld_get_image_header(imageIndex);
        if (header == NULL) continue;
        DNYTCollectSection(header, "__DATA_CONST", names);
        DNYTCollectSection(header, "__AUTH_CONST", names);
        DNYTCollectSection(header, "__DATA", names);
    }
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        DNYTDownloadLog(@"scan", @"%lu objc classes across %u images",
                          (unsigned long)names.count, imageCount);
    });
    return names;
}
