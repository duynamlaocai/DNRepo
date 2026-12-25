#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../Downloads/DownloadLog.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const DNYTPreventShortsOpenKey =
    @"DNYT.Preference.Shorts.PreventAutoOpen";

static IMP OriginalEligibilityModern;
static IMP OriginalEligibilityLegacy;
static IMP OriginalExecuteModern;
static IMP OriginalExecuteLegacy;
static IMP OriginalResumeToShorts;
static IMP OriginalShortsTargeted;
static IMP OriginalLaunchToShorts;

static BOOL DNYTStartupTabIsOther(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:@"DNYT.Preference.Tabs.Startup"];
    if ([stored isKindOfClass:NSString.class]) {
        NSString *token = stored;
        return token.length != 0 && ![token isEqualToString:@"shorts"];
    }
    NSInteger index = [stored respondsToSelector:@selector(integerValue)] ? [stored integerValue] : 0;
    return index > 0 && index != 3;
}

static BOOL DNYTPreventShortsOpen(void) {
    return DNYTFeatureEnabled(DNYTPreventShortsOpenKey) || DNYTStartupTabIsOther();
}

static BOOL DNYTEligibilityModern(id receiver,
                                    SEL selector,
                                    id launchOptions,
                                    id sceneOptions) {
    if (DNYTPreventShortsOpen()) {
        DNYTDownloadLog(@"shorts", @"eligibility suppressed");
        return NO;
    }
    return OriginalEligibilityModern == NULL ? NO
        : ((BOOL (*)(id, SEL, id, id))OriginalEligibilityModern)(
            receiver, selector, launchOptions, sceneOptions);
}

static BOOL DNYTEligibilityLegacy(id receiver,
                                    SEL selector,
                                    long long applicationState,
                                    id launchOptions) {
    if (DNYTPreventShortsOpen()) {
        DNYTDownloadLog(@"shorts", @"eligibility suppressed");
        return NO;
    }
    return OriginalEligibilityLegacy == NULL ? NO
        : ((BOOL (*)(id, SEL, long long, id))OriginalEligibilityLegacy)(
            receiver, selector, applicationState, launchOptions);
}

static BOOL DNYTExecuteModern(id receiver,
                                SEL selector,
                                id responder,
                                id launchOptions,
                                id sceneOptions) {
    if (DNYTPreventShortsOpen()) {
        DNYTDownloadLog(@"shorts", @"execution suppressed");
        return NO;
    }
    return OriginalExecuteModern == NULL ? NO
        : ((BOOL (*)(id, SEL, id, id, id))OriginalExecuteModern)(
            receiver, selector, responder, launchOptions, sceneOptions);
}

static BOOL DNYTExecuteLegacy(id receiver,
                                SEL selector,
                                id responder,
                                long long applicationState,
                                id launchOptions) {
    if (DNYTPreventShortsOpen()) {
        DNYTDownloadLog(@"shorts", @"execution suppressed");
        return NO;
    }
    return OriginalExecuteLegacy == NULL ? NO
        : ((BOOL (*)(id, SEL, id, long long, id))OriginalExecuteLegacy)(
            receiver, selector, responder, applicationState, launchOptions);
}

static id DNYTResumeToShorts(id receiver, SEL selector) {
    if (DNYTPreventShortsOpen()) return nil;
    return OriginalResumeToShorts == NULL ? nil
        : ((id (*)(id, SEL))OriginalResumeToShorts)(receiver, selector);
}

static id DNYTShortsTargeted(id receiver, SEL selector) {
    if (DNYTPreventShortsOpen()) return nil;
    return OriginalShortsTargeted == NULL ? nil
        : ((id (*)(id, SEL))OriginalShortsTargeted)(receiver, selector);
}

static id DNYTLaunchToShorts(id receiver, SEL selector) {
    if (DNYTPreventShortsOpen()) return nil;
    return OriginalLaunchToShorts == NULL ? nil
        : ((id (*)(id, SEL))OriginalLaunchToShorts)(receiver, selector);
}

void DNYTInstallShortsStartupHooks(void) {
    NSString *coordinator = nil;
    for (NSString *name in @[@"YTShortsStartupCoordinatorImpl",
                             @"YTShortsStartupCoordinator"]) {
        if (NSClassFromString(name) != Nil) {
            coordinator = name;
            break;
        }
    }
    if (coordinator == nil) {
        DNYTDownloadLog(@"shorts", @"startup coordinator not found");
        return;
    }

    const BOOL eligibilityModern = DNYTInstallInstanceHook(
        coordinator,
        @"evaluateShortsStartupEligibilityWithLaunchOptions:sceneConnectionOptions:",
        (IMP)DNYTEligibilityModern, &OriginalEligibilityModern);
    const BOOL eligibilityLegacy = DNYTInstallInstanceHook(
        coordinator,
        @"evaluateShortsStartupEligibilityWithApplicationState:launchOptions:",
        (IMP)DNYTEligibilityLegacy, &OriginalEligibilityLegacy);
    const BOOL executeModern = DNYTInstallInstanceHook(
        coordinator,
        @"executeStartupWithResponder:launchOptions:sceneConnectionOptions:",
        (IMP)DNYTExecuteModern, &OriginalExecuteModern);
    const BOOL executeLegacy = DNYTInstallInstanceHook(
        coordinator,
        @"executeStartupWithResponder:applicationState:launchOptions:",
        (IMP)DNYTExecuteLegacy, &OriginalExecuteLegacy);
    const BOOL resume = DNYTInstallInstanceHook(
        coordinator, @"evaluateResumeToShorts",
        (IMP)DNYTResumeToShorts, &OriginalResumeToShorts);
    const BOOL targeted = DNYTInstallInstanceHook(
        coordinator, @"evaluateShortsTargeted",
        (IMP)DNYTShortsTargeted, &OriginalShortsTargeted);
    const BOOL launch = DNYTInstallInstanceHook(
        coordinator, @"launchToShorts",
        (IMP)DNYTLaunchToShorts, &OriginalLaunchToShorts);

    DNYTDownloadLog(@"shorts",
                      @"startup hooks on %@ em=%d el=%d xm=%d xl=%d r=%d t=%d l=%d enabled=%d",
                      coordinator, eligibilityModern, eligibilityLegacy,
                      executeModern, executeLegacy, resume, targeted, launch,
                      DNYTPreventShortsOpen());
}
