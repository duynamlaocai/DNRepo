#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>

static NSString * const DNYTYouTubeIdentifier = @"com.google.ios.youtube";
static NSString * const DNYTYouTubeName = @"YouTube";

static IMP OriginalBundleWithIdentifier;
static IMP OriginalBundleIdentifier;
static IMP OriginalInfoDictionary;
static IMP OriginalInfoValue;
static IMP OriginalSSOSetTemporary;
static IMP OriginalSSOConfigurationInit;
static IMP OriginalGroupContainerURL;
static IMP OriginalApplicationSetDelegate;
static IMP OriginalSetAlternateIcon, OriginalAlternateIconName, OriginalSupportsAlternateIcons;

// While iOS changes or reads the app icon it needs the real bundle id; with YouTube's
// id it asks about an app that isn't installed and gets a permission error (-54).
static atomic_int DNYTRealIdentifierDepth;

static BOOL DNYTUseRealIdentifier(void) {
    return atomic_load(&DNYTRealIdentifierDepth) > 0;
}

static BOOL DNYTIsSideloaded(void) {
    NSURL *receiptURL = NSBundle.mainBundle.appStoreReceiptURL;
    NSString *path = receiptURL.path;
    return path.length == 0 ||
        ![NSFileManager.defaultManager fileExistsAtPath:path];
}

static NSString *DNYTCurrentAccessGroup(void) {
    static NSString *accessGroup;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *query = @{
            (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrAccount: @"DNYTDummyItem",
            (__bridge id)kSecAttrService: @"DNYTDummyService",
            (__bridge id)kSecReturnAttributes: @YES
        };
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching(
            (__bridge CFDictionaryRef)query,
            &result
        );
        if (status == errSecItemNotFound) {
            status = SecItemAdd((__bridge CFDictionaryRef)query, &result);
        }
        if (status == errSecDuplicateItem) {
            status = SecItemCopyMatching(
                (__bridge CFDictionaryRef)query,
                &result
            );
        }
        if (status == errSecSuccess && result != NULL) {
            NSDictionary *attributes = CFBridgingRelease(result);
            id value = attributes[(__bridge id)kSecAttrAccessGroup];
            if ([value isKindOfClass:NSString.class]) {
                accessGroup = [value copy];
            }
        } else if (result != NULL) {
            CFRelease(result);
        }
    });
    return accessGroup;
}

static NSString *DNYTAccessGroup(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return DNYTCurrentAccessGroup();
}

static NSBundle *DNYTBundleWithIdentifier(id receiver,
                                            SEL selector,
                                            NSString *identifier) {
    if ([identifier isEqualToString:DNYTYouTubeIdentifier]) {
        return NSBundle.mainBundle;
    }
    return OriginalBundleWithIdentifier == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalBundleWithIdentifier)(
            receiver, selector, identifier
        );
}

static NSString *DNYTBundleIdentifier(NSBundle *receiver, SEL selector) {
    if (receiver == NSBundle.mainBundle && !DNYTUseRealIdentifier()) {
        return DNYTYouTubeIdentifier;
    }
    return OriginalBundleIdentifier == NULL
        ? nil
        : ((id (*)(id, SEL))OriginalBundleIdentifier)(receiver, selector);
}

static NSDictionary *DNYTInfoDictionary(NSBundle *receiver, SEL selector) {
    NSDictionary *info = OriginalInfoDictionary == NULL
        ? nil
        : ((id (*)(id, SEL))OriginalInfoDictionary)(receiver, selector);
    if (receiver != NSBundle.mainBundle || info == nil || DNYTUseRealIdentifier()) {
        return info;
    }
    NSMutableDictionary *updated = [info mutableCopy];
    updated[@"CFBundleIdentifier"] = DNYTYouTubeIdentifier;
    updated[@"CFBundleDisplayName"] = DNYTYouTubeName;
    updated[@"CFBundleName"] = DNYTYouTubeName;
    return [updated copy];
}

static id DNYTInfoValue(NSBundle *receiver,
                          SEL selector,
                          NSString *key) {
    if (receiver == NSBundle.mainBundle && !DNYTUseRealIdentifier()) {
        if ([key isEqualToString:@"CFBundleIdentifier"]) {
            return DNYTYouTubeIdentifier;
        }
        if ([key isEqualToString:@"CFBundleDisplayName"] ||
            [key isEqualToString:@"CFBundleName"]) {
            return DNYTYouTubeName;
        }
    }
    return OriginalInfoValue == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalInfoValue)(receiver, selector, key);
}

static BOOL DNYTTrue(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return YES;
}

static BOOL DNYTFalse(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return NO;
}

static NSString *DNYTAppName(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return DNYTYouTubeName;
}

static NSString *DNYTAppIdentifier(id receiver, SEL selector) {
    (void)receiver;
    (void)selector;
    return DNYTYouTubeIdentifier;
}

static void DNYTSetTemporaryDisabled(id receiver,
                                       SEL selector,
                                       BOOL disabled) {
    (void)disabled;
    if (OriginalSSOSetTemporary != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalSSOSetTemporary)(
            receiver, selector, NO
        );
    }
}

static id DNYTConfigurationInit(id receiver,
                                  SEL selector,
                                  id clientID,
                                  id services) {
    id value = OriginalSSOConfigurationInit == NULL
        ? receiver
        : ((id (*)(id, SEL, id, id))OriginalSSOConfigurationInit)(
            receiver, selector, clientID, services
        );
    if (value != nil) {
        @try {
            [value setValue:DNYTYouTubeName forKey:@"_shortAppName"];
            [value setValue:DNYTYouTubeIdentifier
                     forKey:@"_applicationIdentifier"];
        } @catch (__unused NSException *exception) {
        }
    }
    return value;
}

static NSURL *DNYTGroupContainerURL(NSFileManager *receiver,
                                      SEL selector,
                                      NSString *identifier) {
    NSURL *original = OriginalGroupContainerURL == NULL
        ? nil
        : ((id (*)(id, SEL, id))OriginalGroupContainerURL)(
            receiver, selector, identifier
        );
    if (original != nil || ![identifier containsString:@"group."]) {
        return original;
    }
    NSURL *support = [[receiver URLsForDirectory:NSApplicationSupportDirectory
                                        inDomains:NSUserDomainMask] lastObject];
    if (support == nil) {
        return nil;
    }
    NSURL *fallback = [support URLByAppendingPathComponent:@"AppGroup"
                                               isDirectory:YES];
    [receiver createDirectoryAtURL:fallback
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil];
    return fallback;
}

static BOOL DNYTApplicationOpenURL(id receiver,
                                     SEL selector,
                                     UIApplication *application,
                                     NSURL *URL,
                                     NSDictionary *options) {
    (void)selector;
    SEL legacy = NSSelectorFromString(
        @"application:openURL:sourceApplication:annotation:"
    );
    if ([receiver respondsToSelector:legacy]) {
        id source = options[UIApplicationOpenURLOptionsSourceApplicationKey];
        id annotation = options[UIApplicationOpenURLOptionsAnnotationKey];
        return ((BOOL (*)(id, SEL, id, id, id, id))objc_msgSend)(
            receiver,
            legacy,
            application,
            URL,
            source,
            annotation
        );
    }
    SEL older = NSSelectorFromString(@"application:handleOpenURL:");
    if ([receiver respondsToSelector:older]) {
        return ((BOOL (*)(id, SEL, id, id))objc_msgSend)(
            receiver,
            older,
            application,
            URL
        );
    }
    return NO;
}

static void DNYTApplicationSetDelegate(UIApplication *receiver,
                                         SEL selector,
                                         id delegate) {
    if (delegate != nil &&
        [NSBundle.mainBundle objectForInfoDictionaryKey:
            @"LSSupportsOpeningDocumentsInPlace"] != nil) {
        SEL openSelector = NSSelectorFromString(@"application:openURL:options:");
        Class delegateClass = object_getClass(delegate);
        if (class_getInstanceMethod(delegateClass, openSelector) == NULL) {
            class_addMethod(delegateClass,
                            openSelector,
                            (IMP)DNYTApplicationOpenURL,
                            "B@:@@@");
        }
    }
    if (OriginalApplicationSetDelegate != NULL) {
        ((void (*)(id, SEL, id))OriginalApplicationSetDelegate)(
            receiver,
            selector,
            delegate
        );
    }
}

static void DNYTSetAlternateIcon(UIApplication *receiver, SEL selector, NSString *name, void (^completion)(NSError *)) {
    atomic_fetch_add(&DNYTRealIdentifierDepth, 1);
    // Released once: by iOS's callback or the timeout, whichever comes first.
    NSMutableArray *pending = [NSMutableArray arrayWithObject:@YES];
    void (^release)(void) = ^{
        @synchronized (pending) {
            if (pending.count == 0) return;
            [pending removeAllObjects];
        }
        atomic_fetch_sub(&DNYTRealIdentifierDepth, 1);
    };
    // In case iOS never calls back.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), release);
    ((void (*)(id, SEL, id, id))OriginalSetAlternateIcon)(receiver, selector, name, ^(NSError *error) {
        release();
        if (completion != nil) completion(error);
    });
}

static NSString *DNYTAlternateIconName(UIApplication *receiver, SEL selector) {
    atomic_fetch_add(&DNYTRealIdentifierDepth, 1);
    NSString *name = ((id (*)(id, SEL))OriginalAlternateIconName)(receiver, selector);
    atomic_fetch_sub(&DNYTRealIdentifierDepth, 1);
    return name;
}

static BOOL DNYTSupportsAlternateIcons(UIApplication *receiver, SEL selector) {
    atomic_fetch_add(&DNYTRealIdentifierDepth, 1);
    BOOL supported = ((BOOL (*)(id, SEL))OriginalSupportsAlternateIcons)(receiver, selector);
    atomic_fetch_sub(&DNYTRealIdentifierDepth, 1);
    return supported;
}

void DNYTInstallSideloadCompatibilityHooks(void) {
    if (!DNYTIsSideloaded()) {
        return;
    }
    DNYTCurrentAccessGroup();

    DNYTInstallInstanceHook(@"UIApplication", @"setDelegate:",
                              (IMP)DNYTApplicationSetDelegate,
                              &OriginalApplicationSetDelegate);

    NSString *realIdentifier = NSBundle.mainBundle.bundleIdentifier;
    if (![realIdentifier isEqualToString:DNYTYouTubeIdentifier]) {
        DNYTInstallClassHook(@"NSBundle", @"bundleWithIdentifier:",
                               (IMP)DNYTBundleWithIdentifier,
                               &OriginalBundleWithIdentifier);
        DNYTInstallInstanceHook(@"NSBundle", @"bundleIdentifier",
                                  (IMP)DNYTBundleIdentifier,
                                  &OriginalBundleIdentifier);
        DNYTInstallInstanceHook(@"NSBundle", @"infoDictionary",
                                  (IMP)DNYTInfoDictionary,
                                  &OriginalInfoDictionary);
        DNYTInstallInstanceHook(@"NSBundle", @"objectForInfoDictionaryKey:",
                                  (IMP)DNYTInfoValue,
                                  &OriginalInfoValue);
        DNYTInstallInstanceHook(@"UIApplication", @"setAlternateIconName:completionHandler:",
                                  (IMP)DNYTSetAlternateIcon, &OriginalSetAlternateIcon);
        DNYTInstallInstanceHook(@"UIApplication", @"alternateIconName",
                                  (IMP)DNYTAlternateIconName, &OriginalAlternateIconName);
        DNYTInstallInstanceHook(@"UIApplication", @"supportsAlternateIcons",
                                  (IMP)DNYTSupportsAlternateIcons, &OriginalSupportsAlternateIcons);
    }

    DNYTInstallClassHook(@"YTVersionUtils", @"appName",
                           (IMP)DNYTAppName, NULL);
    DNYTInstallClassHook(@"YTVersionUtils", @"appID",
                           (IMP)DNYTAppIdentifier, NULL);
    DNYTInstallInstanceHook(@"SSOConfiguration", @"shouldEnableSafariSignIn",
                              (IMP)DNYTTrue, NULL);
    DNYTInstallInstanceHook(@"SSOConfiguration", @"temporarilyDisableSafariSignIn",
                              (IMP)DNYTFalse, NULL);
    DNYTInstallInstanceHook(@"SSOConfiguration", @"setTemporarilyDisableSafariSignIn:",
                              (IMP)DNYTSetTemporaryDisabled,
                              &OriginalSSOSetTemporary);
    DNYTInstallInstanceHook(@"SSOConfiguration",
                              @"initWithClientID:supportedAccountServices:",
                              (IMP)DNYTConfigurationInit,
                              &OriginalSSOConfigurationInit);

    DNYTInstallClassHook(@"SSOKeychainHelper", @"accessGroup",
                           (IMP)DNYTAccessGroup, NULL);
    DNYTInstallClassHook(@"SSOKeychainHelper", @"sharedAccessGroup",
                           (IMP)DNYTAccessGroup, NULL);
    DNYTInstallClassHook(@"SSOKeychainCore", @"accessGroup",
                           (IMP)DNYTAccessGroup, NULL);
    DNYTInstallClassHook(@"SSOKeychainCore", @"sharedAccessGroup",
                           (IMP)DNYTAccessGroup, NULL);
    DNYTInstallInstanceHook(@"UICKeyChainStore", @"accessGroup",
                              (IMP)DNYTAccessGroup, NULL);

    DNYTInstallInstanceHook(@"NSFileManager",
                              @"containerURLForSecurityApplicationGroupIdentifier:",
                              (IMP)DNYTGroupContainerURL,
                              &OriginalGroupContainerURL);
    DNYTInstallClassHook(@"GULAppEnvironmentUtil", @"isFromAppStore",
                           (IMP)DNYTTrue, NULL);
    DNYTInstallClassHook(@"APMAEU", @"isFAS",
                           (IMP)DNYTTrue, NULL);
    DNYTInstallClassHook(@"SSOClientLogin", @"defaultSourceString",
                           (IMP)DNYTAppIdentifier, NULL);
}
