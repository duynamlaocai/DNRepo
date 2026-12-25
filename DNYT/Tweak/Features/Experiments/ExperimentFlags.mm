#import "ExperimentFlags.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Experiment flags: YouTube reads its A/B tests through BOOL getters on three
// config objects. A flag the user changed gets a getter that returns
// their value; everything else is left alone. Flags DNYT already hooks are
// locked so an override can't undo a DNYT feature.

static NSString *const DNYTExperimentOverridesKey = @"DNYT.Preference.Experiments.Overrides";
static NSString *const DNYTExperimentPausedKey = @"DNYT.Experiments.Paused";
static NSString *const DNYTExperimentPendingKey = @"DNYT.Experiments.PendingLaunches";

static NSArray<NSString *> *DNYTExperimentClasses(void) {
    return @[@"YTColdConfig", @"YTHotConfig", @"YTGlobalConfig"];
}

// Getters YouTube had before an override replaced them, keyed like the flags.
static NSMutableDictionary<NSString *, NSValue *> *DNYTExperimentOriginals;

// The live config objects, caught as YouTube makes them, to read its values.
static __weak id DNYTExperimentInstances[3];
static IMP DNYTExperimentAllocOriginals[3];

#define DNYT_CONFIG_ALLOC(index) \
    static id DNYTConfigAlloc##index(id cls, SEL selector, struct _NSZone *zone) { \
        id object = ((id (*)(id, SEL, struct _NSZone *))DNYTExperimentAllocOriginals[index])(cls, selector, zone); \
        if (object != nil && [cls isEqual:NSClassFromString(DNYTExperimentClasses()[index])]) { \
            DNYTExperimentInstances[index] = object; \
        } \
        return object; \
    }
DNYT_CONFIG_ALLOC(0)
DNYT_CONFIG_ALLOC(1)
DNYT_CONFIG_ALLOC(2)

static BOOL DNYTIsOwnCode(IMP imp) {
    static const void *ownBase;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Dl_info info;
        if (dladdr((const void *)&DNYTInstallExperimentHooks, &info) != 0) ownBase = info.dli_fbase;
    });
    Dl_info info;
    return imp != NULL && ownBase != NULL && dladdr((const void *)imp, &info) != 0 && info.dli_fbase == ownBase;
}

static BOOL DNYTIsFlagMethod(Method method) {
    if (method_getNumberOfArguments(method) != 2) return NO;
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    return type[0] == 'B' || type[0] == 'c';
}

static NSString *DNYTExperimentKey(NSString *className, NSString *name) {
    return [NSString stringWithFormat:@"%@.%@", className, name];
}

static BOOL DNYTSplitKey(NSString *key, Class *cls, SEL *selector, NSUInteger *index) {
    NSRange dot = [key rangeOfString:@"."];
    if (dot.location == NSNotFound) return NO;
    NSString *className = [key substringToIndex:dot.location];
    NSUInteger position = [DNYTExperimentClasses() indexOfObject:className];
    Class found = NSClassFromString(className);
    if (position == NSNotFound || found == Nil) return NO;
    if (cls) *cls = found;
    if (selector) *selector = NSSelectorFromString([key substringFromIndex:dot.location + 1]);
    if (index) *index = position;
    return YES;
}

NSDictionary<NSString *, NSNumber *> *DNYTExperimentOverrides(void) {
    id stored = DNYTPreferenceObject(DNYTExperimentOverridesKey);
    return [stored isKindOfClass:NSDictionary.class] ? stored : @{};
}

void DNYTSetExperimentOverride(NSString *key, NSNumber *value) {
    if (key.length == 0) return;
    NSMutableDictionary *overrides = [DNYTExperimentOverrides() mutableCopy];
    overrides[key] = value != nil ? @(value.boolValue) : nil;
    DNYTSetPreferenceObject(DNYTExperimentOverridesKey, overrides.count ? overrides : nil);
}

void DNYTResetExperimentOverrides(void) {
    DNYTSetPreferenceObject(DNYTExperimentOverridesKey, nil);
}

BOOL DNYTExperimentsPaused(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:DNYTExperimentPausedKey];
}

void DNYTResumeExperiments(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:DNYTExperimentPausedKey];
    [defaults removeObjectForKey:DNYTExperimentPendingKey];
}

NSArray<NSDictionary *> *DNYTExperimentFlags(void) {
    static NSArray *cached;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray *flags = [NSMutableArray array];
        NSArray *sources = @[@"Cold", @"Hot", @"Global"];
        [DNYTExperimentClasses() enumerateObjectsUsingBlock:^(NSString *className, NSUInteger index, BOOL *stop) {
            (void)stop;
            Class top = NSClassFromString(className);
            NSMutableSet *seen = [NSMutableSet set];
            for (Class cls = top; cls != Nil && cls != NSObject.class; cls = class_getSuperclass(cls)) {
                unsigned int count = 0;
                Method *methods = class_copyMethodList(cls, &count);
                for (unsigned int i = 0; i < count; i++) {
                    if (!DNYTIsFlagMethod(methods[i])) continue;
                    NSString *name = NSStringFromSelector(method_getName(methods[i]));
                    if ([name hasPrefix:@"_"] || [name hasPrefix:@"."] || [seen containsObject:name]) continue;
                    [seen addObject:name];
                    [flags addObject:@{@"key": DNYTExperimentKey(className, name), @"name": name,
                                       @"source": sources[index]}];
                }
                free(methods);
            }
        }];
        [flags sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"name"] caseInsensitiveCompare:b[@"name"]];
        }];
        cached = [flags copy];
    });
    // Locked is worked out each time: DNYT installs some hooks late.
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:cached.count];
    for (NSDictionary *flag in cached) {
        Class cls = Nil;
        SEL selector = NULL;
        DNYTSplitKey(flag[@"key"], &cls, &selector, NULL);
        BOOL overridden = DNYTExperimentOriginals[flag[@"key"]] != nil;
        BOOL locked = !overridden && DNYTIsOwnCode(class_getMethodImplementation(cls, selector));
        NSMutableDictionary *entry = [flag mutableCopy];
        entry[@"locked"] = @(locked);
        [result addObject:entry];
    }
    return result;
}

NSNumber *DNYTExperimentYouTubeValue(NSString *key) {
    Class cls = Nil;
    SEL selector = NULL;
    NSUInteger index = 0;
    if (!DNYTSplitKey(key, &cls, &selector, &index)) return nil;
    id instance = DNYTExperimentInstances[index];
    if (instance == nil) return nil;
    IMP imp = (IMP)DNYTExperimentOriginals[key].pointerValue ?: class_getMethodImplementation(cls, selector);
    if (imp == NULL) return nil;
    @try {
        return @(((BOOL (*)(id, SEL))imp)(instance, selector));
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void DNYTInstallOverride(NSString *key, BOOL value) {
    Class cls = Nil;
    SEL selector = NULL;
    if (!DNYTSplitKey(key, &cls, &selector, NULL)) return;
    Method method = class_getInstanceMethod(cls, selector);
    if (method == NULL || !DNYTIsFlagMethod(method)) return;
    // DNYT already uses this flag; leave it to that feature.
    if (DNYTIsOwnCode(method_getImplementation(method))) {
        DNYTDownloadLog(@"experiments", @"skipped %@: used by DNYT", key);
        return;
    }
    char type[8] = {0};
    method_getReturnType(method, type, sizeof(type));
    IMP replacement = type[0] == 'B'
        ? imp_implementationWithBlock(^BOOL(__unused id receiver) { return value; })
        : imp_implementationWithBlock(^signed char(__unused id receiver) { return value ? 1 : 0; });
    IMP original = NULL;
    if (DNYTInstallInstanceHook(NSStringFromClass(cls), NSStringFromSelector(selector), replacement, &original) &&
        original != NULL) {
        DNYTExperimentOriginals[key] = [NSValue valueWithPointer:(const void *)original];
    }
}

void DNYTInstallExperimentHooks(void) {
    DNYTExperimentOriginals = [NSMutableDictionary dictionary];
    IMP allocs[3] = {(IMP)DNYTConfigAlloc0, (IMP)DNYTConfigAlloc1, (IMP)DNYTConfigAlloc2};
    NSArray<NSString *> *classes = DNYTExperimentClasses();
    for (NSUInteger index = 0; index < classes.count; index++) {
        DNYTInstallClassHook(classes[index], @"allocWithZone:", allocs[index], &DNYTExperimentAllocOriginals[index]);
    }

    NSDictionary *overrides = DNYTExperimentOverrides();
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (overrides.count == 0) {
        [defaults removeObjectForKey:DNYTExperimentPendingKey];
        return;
    }
    if (DNYTExperimentsPaused()) {
        DNYTDownloadLog(@"experiments", @"paused, %lu overrides not applied", (unsigned long)overrides.count);
        return;
    }
    // Two launches in a row that never got going: an override may be the
    // cause, so they stay off until the user turns them back on.
    NSInteger pending = [defaults integerForKey:DNYTExperimentPendingKey];
    if (pending >= 2) {
        [defaults setBool:YES forKey:DNYTExperimentPausedKey];
        [defaults removeObjectForKey:DNYTExperimentPendingKey];
        DNYTDownloadLog(@"experiments", @"paused after %ld failed launches", (long)pending);
        return;
    }
    [defaults setInteger:pending + 1 forKey:DNYTExperimentPendingKey];
    [overrides enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSNumber *value, BOOL *stop) {
        (void)stop;
        if ([key isKindOfClass:NSString.class] && [value respondsToSelector:@selector(boolValue)]) {
            DNYTInstallOverride(key, value.boolValue);
        }
    }];
    DNYTDownloadLog(@"experiments", @"applied %lu of %lu overrides",
                      (unsigned long)DNYTExperimentOriginals.count, (unsigned long)overrides.count);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [NSUserDefaults.standardUserDefaults removeObjectForKey:DNYTExperimentPendingKey];
    });
}
