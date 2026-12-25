#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

// ReelVideoType values on YTIReelWatchEndpoint and YTReelModel.
// 2 = video, 3 = ad, 4 = live, 7 = live preview, 10 = post.
enum {
    DNYTReelVideoTypeLive = 4,
    DNYTReelVideoTypeLivePreview = 7,
    DNYTReelVideoTypePost = 10
};

static IMP OriginalMakeContentModelForEntry;
static IMP OriginalShouldDisplay;
static IMP OriginalSetReels;
static IMP OriginalInsertContentModel;
static IMP OriginalInsertEndpoint;

static Class DNYTReelModelClass(void) {
    static Class reelModelClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reelModelClass = NSClassFromString(@"YTReelModel");
    });
    return reelModelClass;
}

static BOOL DNYTHidesLiveShorts(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Shorts.LiveHidden");
}

static BOOL DNYTHidesPostShorts(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Shorts.PostsHidden");
}

static BOOL DNYTFiltersAnything(void) {
    return DNYTHidesLiveShorts() || DNYTHidesPostShorts();
}

static BOOL DNYTFiltersVideoType(NSInteger videoType) {
    if (videoType == DNYTReelVideoTypeLive ||
        videoType == DNYTReelVideoTypeLivePreview) {
        return DNYTHidesLiveShorts();
    }
    if (videoType == DNYTReelVideoTypePost) return DNYTHidesPostShorts();
    return NO;
}

static id DNYTSafeObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSInteger DNYTVideoTypeOf(id object) {
    SEL selector = NSSelectorFromString(@"videoType");
    if (![object respondsToSelector:selector]) return 0;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL DNYTFiltersModel(id model) {
    if (!DNYTFiltersAnything()) return NO;
    if (![model isKindOfClass:DNYTReelModelClass()]) return NO;
    return DNYTFiltersVideoType(DNYTVideoTypeOf(model));
}

static BOOL DNYTFiltersEndpoint(id endpoint) {
    if (!DNYTFiltersAnything()) return NO;
    id reelEndpoint = [endpoint respondsToSelector:NSSelectorFromString(@"videoType")]
        ? endpoint : DNYTSafeObject(endpoint, @"reelWatchEndpoint");
    return DNYTFiltersVideoType(DNYTVideoTypeOf(reelEndpoint));
}

static BOOL DNYTFiltersEntry(id entry) {
    if (!DNYTFiltersAnything()) return NO;
    return DNYTFiltersEndpoint(DNYTSafeObject(entry, @"command"));
}

static id DNYTMakeContentModelForEntry(id receiver, SEL selector, id entry) {
    if (DNYTFiltersEntry(entry)) return nil;
    return ((id (*)(id, SEL, id))OriginalMakeContentModelForEntry)(
        receiver, selector, entry);
}

static BOOL DNYTShouldDisplay(id receiver, SEL selector) {
    if (DNYTFiltersModel(receiver)) return NO;
    return ((BOOL (*)(id, SEL))OriginalShouldDisplay)(receiver, selector);
}

static void DNYTSetReels(id receiver, SEL selector, NSOrderedSet *reels) {
    if (!DNYTFiltersAnything()) {
        ((void (*)(id, SEL, id))OriginalSetReels)(receiver, selector, reels);
        return;
    }
    NSMutableOrderedSet *filtered =
        [NSMutableOrderedSet orderedSetWithCapacity:reels.count];
    for (id reel in reels) {
        if (!DNYTFiltersModel(reel)) [filtered addObject:reel];
    }
    ((void (*)(id, SEL, id))OriginalSetReels)(receiver, selector, filtered);
}

static BOOL DNYTInsertContentModel(id receiver,
                                     SEL selector,
                                     id model,
                                     NSUInteger index) {
    if (DNYTFiltersModel(model)) return NO;
    return ((BOOL (*)(id, SEL, id, NSUInteger))OriginalInsertContentModel)(
        receiver, selector, model, index);
}

static BOOL DNYTInsertEndpoint(id receiver,
                                 SEL selector,
                                 id endpoint,
                                 NSUInteger index) {
    if (DNYTFiltersEndpoint(endpoint)) return NO;
    return ((BOOL (*)(id, SEL, id, NSUInteger))OriginalInsertEndpoint)(
        receiver, selector, endpoint, index);
}

void DNYTInstallShortsFeedFilterHooks(void) {
    DNYTInstallClassHook(@"YTReelContentModel",
                           @"makeContentModelForEntry:",
                           (IMP)DNYTMakeContentModelForEntry,
                           &OriginalMakeContentModelForEntry);
    DNYTInstallInstanceHook(@"YTReelContentModel",
                              @"shouldDisplay",
                              (IMP)DNYTShouldDisplay,
                              &OriginalShouldDisplay);
    DNYTInstallInstanceHook(@"YTReelDataSource",
                              @"setReels:",
                              (IMP)DNYTSetReels,
                              &OriginalSetReels);
    DNYTInstallInstanceHook(@"YTReelDataSource",
                              @"insertContentModel:atIndex:",
                              (IMP)DNYTInsertContentModel,
                              &OriginalInsertContentModel);
    DNYTInstallInstanceHook(@"YTReelDataSource",
                              @"insertEndpoint:atIndex:",
                              (IMP)DNYTInsertEndpoint,
                              &OriginalInsertEndpoint);
}
