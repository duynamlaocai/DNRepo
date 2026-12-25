#import "../../DNYT.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonLayout.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalMealbarPromo;
static IMP OriginalPromosheet;
static IMP OriginalUpgradeDialog;
static IMP OriginalOldUpgradeDialog;
static IMP OriginalShouldShowUpgrade;
static IMP OriginalShouldShowUpgradeDialog;
static IMP OriginalYouTherePrompt;
static IMP OriginalThrottleInterstitial;

static BOOL DNYTHidePromos(void) {
    return DNYTFeatureEnabled(@"DNYT.Preference.Ads.PremiumPromosHidden");
}

static void DNYTMealbarPromo(id receiver, SEL selector, id event) {
    if (!DNYTHidePromos() && OriginalMealbarPromo != NULL) {
        ((void (*)(id, SEL, id))OriginalMealbarPromo)(receiver, selector, event);
    }
}

static void DNYTPromosheet(id receiver, SEL selector, id event) {
    if (!DNYTHidePromos() && OriginalPromosheet != NULL) {
        ((void (*)(id, SEL, id))OriginalPromosheet)(receiver, selector, event);
    }
}

static void DNYTUpgradeDialog(id receiver, SEL selector) {
    if (!DNYTHidePromos() && OriginalUpgradeDialog != NULL) {
        ((void (*)(id, SEL))OriginalUpgradeDialog)(receiver, selector);
    }
}

static void DNYTOldUpgradeDialog(id receiver, SEL selector) {
    if (!DNYTHidePromos() && OriginalOldUpgradeDialog != NULL) {
        ((void (*)(id, SEL))OriginalOldUpgradeDialog)(receiver, selector);
    }
}

static BOOL DNYTShouldShowUpgrade(id receiver, SEL selector) {
    return DNYTHidePromos() ? NO :
        (OriginalShouldShowUpgrade != NULL &&
         ((BOOL (*)(id, SEL))OriginalShouldShowUpgrade)(receiver, selector));
}

static BOOL DNYTShouldShowUpgradeDialog(id receiver, SEL selector) {
    return DNYTHidePromos() ? NO :
        (OriginalShouldShowUpgradeDialog != NULL &&
         ((BOOL (*)(id, SEL))OriginalShouldShowUpgradeDialog)(receiver, selector));
}

// "Video paused. Continue watching?" YouTube can ask through the controller
// or a command from the server, so block every path.
static BOOL DNYTBlockYouThere(void) {
    return DNYTHidePromos() || DNYTFeatureEnabled(@"DNYT.Preference.Playback.YouThereDisabled");
}

static IMP OriginalShowYouThere;
static IMP OriginalLegacyShouldShowYouThere;
static IMP OriginalLegacyShowYouThere;
static IMP OriginalYouThereCommands;

static BOOL DNYTShouldShowYouThere(id receiver, SEL selector) {
    return DNYTBlockYouThere() ? NO :
        (OriginalYouTherePrompt != NULL &&
         ((BOOL (*)(id, SEL))OriginalYouTherePrompt)(receiver, selector));
}

static void DNYTShowYouThere(id receiver, SEL selector) {
    if (DNYTBlockYouThere()) {
        DNYTDebugLog(@"youthere", @"blocked prompt");
        return;
    }
    if (OriginalShowYouThere != NULL) ((void (*)(id, SEL))OriginalShowYouThere)(receiver, selector);
}

static BOOL DNYTLegacyShouldShowYouThere(id receiver, SEL selector) {
    return DNYTBlockYouThere() ? NO :
        (OriginalLegacyShouldShowYouThere != NULL &&
         ((BOOL (*)(id, SEL))OriginalLegacyShouldShowYouThere)(receiver, selector));
}

static void DNYTLegacyShowYouThere(id receiver, SEL selector) {
    if (DNYTBlockYouThere()) return;
    if (OriginalLegacyShowYouThere != NULL) ((void (*)(id, SEL))OriginalLegacyShowYouThere)(receiver, selector);
}

static BOOL DNYTYouThereCommands(id receiver, SEL selector) {
    return DNYTBlockYouThere() ? NO :
        (OriginalYouThereCommands != NULL &&
         ((BOOL (*)(id, SEL))OriginalYouThereCommands)(receiver, selector));
}

static BOOL DNYTInterstitialIsPromo(id command, NSString **outMatch) {
    if (command == nil) return NO;
    NSString *text = [[command description] lowercaseString];
    if (text.length == 0) return NO;
    if ([text containsString:@"post"] || [text containsString:@"image"] ||
        [text containsString:@"lightbox"] || [text containsString:@"attachment"]) {
        if (outMatch != NULL) *outMatch = @"post content";
        return NO;
    }
    for (NSString *marker in @[@"premium", @"upsell", @"mealbar",
                               @"promo_sheet", @"promosheet"]) {
        if ([text containsString:marker]) {
            if (outMatch != NULL) *outMatch = marker;
            return YES;
        }
    }
    return NO;
}

static BOOL DNYTShouldThrottleInterstitial(id receiver, SEL selector) {
    if (DNYTHidePromos()) {
        NSString *match = nil;
        BOOL promo = DNYTInterstitialIsPromo(receiver, &match);
        if (promo) {
            DNYTDebugLog(@"promo", @"throttled interstitial (%@)", match);
            return YES;
        }
        // Modals with client throttling rules only show
        // once per time window.
        SEL hasRules = NSSelectorFromString(@"hasModalClientThrottlingRules");
        SEL rules = NSSelectorFromString(@"modalClientThrottlingRules");
        SEL setOnce = NSSelectorFromString(@"setOncePerTimeWindow:");
        if ([receiver respondsToSelector:hasRules] && [receiver respondsToSelector:rules] &&
            ((BOOL (*)(id, SEL))objc_msgSend)(receiver, hasRules)) {
            id value = ((id (*)(id, SEL))objc_msgSend)(receiver, rules);
            if ([value respondsToSelector:setOnce]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(value, setOnce, YES);
                DNYTDebugLog(@"promo", @"interstitial set once per window");
            }
        }
    }
    return OriginalThrottleInterstitial != NULL &&
        ((BOOL (*)(id, SEL))OriginalThrottleInterstitial)(receiver, selector);
}

// Event handlers for commerce alerts (like "renew Premium"), promo
// interstitials and promo sheets. YouTube registers them once at setup, so
// the setting applies from the next launch.
static IMP OriginalCommerceHandlers;
static IMP OriginalInterstitialHandlers;
static IMP OriginalPromosheetHandlers;

static void DNYTCommerceHandlers(id receiver, SEL selector) {
    if (DNYTHidePromos()) {
        DNYTDebugLog(@"promo", @"blocked commerce handlers");
        return;
    }
    if (OriginalCommerceHandlers != NULL) ((void (*)(id, SEL))OriginalCommerceHandlers)(receiver, selector);
}

static void DNYTInterstitialHandlers(id receiver, SEL selector) {
    if (DNYTHidePromos()) {
        DNYTDebugLog(@"promo", @"blocked interstitial handlers");
        return;
    }
    if (OriginalInterstitialHandlers != NULL) ((void (*)(id, SEL))OriginalInterstitialHandlers)(receiver, selector);
}

static void DNYTPromosheetHandlers(id receiver, SEL selector) {
    if (DNYTHidePromos()) {
        DNYTDebugLog(@"promo", @"blocked promo sheet handlers");
        return;
    }
    if (OriginalPromosheetHandlers != NULL) ((void (*)(id, SEL))OriginalPromosheetHandlers)(receiver, selector);
}

static IMP OriginalCanShowPromo[2];
static IMP OriginalCanShowPromoCap[2];
static IMP OriginalCanShowPromoCaps[2];

static BOOL DNYTCanShowPromo0(id r, SEL s) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromo[0] != NULL && ((BOOL (*)(id, SEL))OriginalCanShowPromo[0])(r, s);
}
static BOOL DNYTCanShowPromo1(id r, SEL s) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromo[1] != NULL && ((BOOL (*)(id, SEL))OriginalCanShowPromo[1])(r, s);
}
static BOOL DNYTCanShowPromoCap0(id r, SEL s, id cap) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromoCap[0] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCap[0])(r, s, cap);
}
static BOOL DNYTCanShowPromoCap1(id r, SEL s, id cap) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromoCap[1] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCap[1])(r, s, cap);
}
static BOOL DNYTCanShowPromoCaps0(id r, SEL s, id caps) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromoCaps[0] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCaps[0])(r, s, caps);
}
static BOOL DNYTCanShowPromoCaps1(id r, SEL s, id caps) {
    if (DNYTHidePromos()) return NO;
    return OriginalCanShowPromoCaps[1] != NULL && ((BOOL (*)(id, SEL, id))OriginalCanShowPromoCaps[1])(r, s, caps);
}

static IMP OriginalShowSurvey;

static void DNYTShowSurvey(id receiver, SEL selector, id renderer, id responder) {
    if (DNYTHidePromos()) return;
    if (OriginalShowSurvey != NULL) ((void (*)(id, SEL, id, id))OriginalShowSurvey)(receiver, selector, renderer, responder);
}

// Mealbars YouTube shows straight from the player response (like "Jump ahead with
// YouTube Premium"). These skip YTMealbarPromoController.
static IMP OriginalWatchFirstMealbar, OriginalWatchElementsMealbar, OriginalWatchMealbarAfterAd;

static void DNYTWatchFirstMealbar(id receiver, SEL selector, id response, int condition) {
    if (DNYTHidePromos() || OriginalWatchFirstMealbar == NULL) return;
    ((void (*)(id, SEL, id, int))OriginalWatchFirstMealbar)(receiver, selector, response, condition);
}

static void DNYTWatchElementsMealbar(id receiver, SEL selector, id response, int condition) {
    if (DNYTHidePromos() || OriginalWatchElementsMealbar == NULL) return;
    ((void (*)(id, SEL, id, int))OriginalWatchElementsMealbar)(receiver, selector, response, condition);
}

static void DNYTWatchMealbarAfterAd(id receiver, SEL selector) {
    if (DNYTHidePromos() || OriginalWatchMealbarAfterAd == NULL) return;
    ((void (*)(id, SEL))OriginalWatchMealbarAfterAd)(receiver, selector);
}

// "Get Premium" next to "View channel" on the You page. The header is an Elements
// template that carries its buttons as a list inside its data; the entry whose tap opens
// the Premium page (browse id SPunlimited) is cut out and the lengths above it rewritten.
static IMP OriginalPageHeaderContent;  // YTIElementRenderer elementData
static const void *DNYTPageHeaderCleanKey = &DNYTPageHeaderCleanKey;

static BOOL DNYTPBVarint(const uint8_t *bytes, NSUInteger length, NSUInteger *offset, uint64_t *value) {
    uint64_t result = 0;
    for (NSUInteger shift = 0; shift < 64 && *offset < length; shift += 7) {
        uint8_t byte = bytes[(*offset)++];
        result |= (uint64_t)(byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) { *value = result; return YES; }
    }
    return NO;
}

static void DNYTPBAppendVarint(NSMutableData *out, uint64_t value) {
    do {
        uint8_t byte = value & 0x7f;
        value >>= 7;
        if (value) byte |= 0x80;
        [out appendBytes:&byte length:1];
    } while (value);
}

typedef struct { uint64_t key; NSRange whole; NSRange payload; BOOL delimited; } DNYTPBField;

// Splits bytes into top-level fields; NO if they aren't a valid message.
static BOOL DNYTPBFields(NSData *data, NSMutableData *fields) {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger length = data.length, offset = 0;
    while (offset < length) {
        NSUInteger start = offset;
        uint64_t key = 0, value = 0;
        if (!DNYTPBVarint(bytes, length, &offset, &key) || (key >> 3) == 0) return NO;
        DNYTPBField field = {key, {0, 0}, {0, 0}, NO};
        switch (key & 7) {
            case 0: if (!DNYTPBVarint(bytes, length, &offset, &value)) return NO; break;
            case 1: if (offset + 8 > length) return NO; offset += 8; break;
            case 5: if (offset + 4 > length) return NO; offset += 4; break;
            case 2:
                if (!DNYTPBVarint(bytes, length, &offset, &value) || value > length - offset) return NO;
                field.payload = NSMakeRange(offset, (NSUInteger)value);
                field.delimited = YES;
                offset += (NSUInteger)value;
                break;
            default: return NO;
        }
        field.whole = NSMakeRange(start, offset - start);
        [fields appendBytes:&field length:sizeof(field)];
    }
    return YES;
}

static BOOL DNYTPBContains(NSData *data, NSRange range, NSData *needle) {
    return [data rangeOfData:needle options:0 range:range].location != NSNotFound;
}

// Returns new bytes with the Premium list entry removed, or nil if nothing changed.
static NSData *DNYTPBDropPremium(NSData *data, NSData *needle, NSUInteger depth) {
    if (depth > 40) return nil;
    NSMutableData *table = [NSMutableData data];
    if (!DNYTPBFields(data, table)) return nil;
    const DNYTPBField *fields = (const DNYTPBField *)table.bytes;
    NSUInteger count = table.length / sizeof(DNYTPBField);
    NSMutableData *out = nil;
    for (NSUInteger index = 0; index < count; index++) {
        DNYTPBField field = fields[index];
        NSData *replacement = nil;
        BOOL drop = NO;
        if (field.delimited && DNYTPBContains(data, field.payload, needle)) {
            // An entry of a list whose other entries don't open the Premium page.
            NSUInteger siblings = 0, premium = 0;
            for (NSUInteger other = 0; other < count; other++) {
                if (fields[other].key != field.key || !fields[other].delimited) continue;
                siblings++;
                if (DNYTPBContains(data, fields[other].payload, needle)) premium++;
            }
            if (siblings >= 2 && premium < siblings) {
                drop = YES;
            } else {
                replacement = DNYTPBDropPremium([data subdataWithRange:field.payload], needle, depth + 1);
            }
        }
        if (!drop && replacement == nil) {
            if (out != nil) [out appendData:[data subdataWithRange:field.whole]];
            continue;
        }
        if (out == nil) out = [[data subdataWithRange:NSMakeRange(0, field.whole.location)] mutableCopy];
        if (drop) continue;
        DNYTPBAppendVarint(out, field.key);
        DNYTPBAppendVarint(out, replacement.length);
        [out appendData:replacement];
    }
    return out;
}

// Elements read their template through elementData, so the trimmed bytes go there and
// YouTube's own objects stay as they are.
static NSData *DNYTMenuRowRenamed(id receiver, NSData *data);
static NSData *DNYTPremiumTrimmed(id receiver, NSData *data);

static id DNYTElementData(id receiver, SEL selector) {
    NSData *data = OriginalPageHeaderContent != NULL ? ((id (*)(id, SEL))OriginalPageHeaderContent)(receiver, selector) : nil;
    return DNYTMenuRowRenamed(receiver, DNYTPremiumTrimmed(receiver, data));
}

static NSData *DNYTPremiumTrimmed(id receiver, NSData *data) {
    if (!DNYTHidePromos() || ![data isKindOfClass:NSData.class] || data.length == 0) return data;
    id cached = objc_getAssociatedObject(receiver, DNYTPageHeaderCleanKey);
    if (cached != nil) return cached == (id)kCFNull ? data : cached;
    static NSData *needle, *header;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        needle = [@"SPunlimited" dataUsingEncoding:NSASCIIStringEncoding];
        header = [@"page_header.eml" dataUsingEncoding:NSASCIIStringEncoding];
    });
    NSData *trimmed = nil;
    NSRange all = NSMakeRange(0, data.length);
    if ([data rangeOfData:header options:0 range:all].location != NSNotFound &&
        [data rangeOfData:needle options:0 range:all].location != NSNotFound) {
        trimmed = DNYTPBDropPremium(data, needle, 0);
        DNYTDebugLog(@"promo", @"page header: removed Premium button (%lu -> %lu bytes)",
                       (unsigned long)data.length, (unsigned long)trimmed.length);
    }
    objc_setAssociatedObject(receiver, DNYTPageHeaderCleanKey, trimmed ?: (id)kCFNull, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return trimmed ?: data;
}

// YouTube's own ⋯ rows (Report, Remix, Thanks) are Elements rows whose label is the
// field right after the row's icon name. A custom name from the button editor replaces it.
static NSData *DNYTPBRenameAfterIcon(NSData *data, NSData *icon, NSData *label, NSUInteger depth) {
    if (depth > 40) return nil;
    NSMutableData *table = [NSMutableData data];
    if (!DNYTPBFields(data, table)) return nil;
    const DNYTPBField *fields = (const DNYTPBField *)table.bytes;
    NSUInteger count = table.length / sizeof(DNYTPBField);
    for (NSUInteger index = 0; index < count; index++) {
        DNYTPBField field = fields[index];
        if (!field.delimited || !DNYTPBContains(data, field.payload, icon)) continue;
        NSRange target = {NSNotFound, 0};
        NSData *replacement = nil;
        // the icon name itself, followed by a short text field: that's the label
        NSData *payload = [data subdataWithRange:field.payload];
        if (field.payload.length < 120 && [payload rangeOfData:icon options:NSDataSearchAnchored | NSDataSearchBackwards
                                                         range:NSMakeRange(0, payload.length)].location != NSNotFound) {
            if (index + 1 < count && fields[index + 1].delimited && fields[index + 1].key == 0x1a &&
                fields[index + 1].payload.length != 0 && fields[index + 1].payload.length < 80) {
                target = fields[index + 1].whole;
                replacement = label;
            }
        } else {
            replacement = DNYTPBRenameAfterIcon(payload, icon, label, depth + 1);
            if (replacement != nil) target = field.whole;
        }
        if (replacement == nil) continue;
        NSMutableData *out = [[data subdataWithRange:NSMakeRange(0, target.location)] mutableCopy];
        DNYTPBAppendVarint(out, target.location == field.whole.location ? field.key : 0x1a);
        DNYTPBAppendVarint(out, replacement.length);
        [out appendData:replacement];
        [out appendData:[data subdataWithRange:NSMakeRange(NSMaxRange(target), data.length - NSMaxRange(target))]];
        return out;
    }
    return nil;
}

static const void *DNYTMenuRowNameKey = &DNYTMenuRowNameKey;

static NSData *DNYTMenuRowRenamed(id receiver, NSData *data) {
    if (![data isKindOfClass:NSData.class] || data.length == 0) return data;
    NSDictionary *names = [NSUserDefaults.standardUserDefaults dictionaryForKey:DNYTOverlayNamesKey];
    if (names.count == 0) return data;
    static NSData *marker;
    static NSDictionary<NSString *, NSData *> *icons;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        marker = [@"overflow_menu" dataUsingEncoding:NSASCIIStringEncoding];
        icons = @{@"yt.menu.Report": [@"/flag_24pt" dataUsingEncoding:NSASCIIStringEncoding],
                  @"yt.menu.Remix": [@"/remix_24pt" dataUsingEncoding:NSASCIIStringEncoding],
                  @"yt.menu.Thanks": [@"/dollar_sign_heart_24pt" dataUsingEncoding:NSASCIIStringEncoding]};
    });
    NSRange head = NSMakeRange(0, MIN(data.length, (NSUInteger)80));
    if ([data rangeOfData:marker options:0 range:head].location == NSNotFound) return data;
    NSArray *cached = objc_getAssociatedObject(receiver, DNYTMenuRowNameKey);
    if (cached.count == 3 && cached[0] == data && [cached[1] isEqual:names]) return cached[2];
    NSData *result = data;
    for (NSString *identifier in icons) {
        NSString *name = names[identifier];
        if (![name isKindOfClass:NSString.class] || name.length == 0) continue;
        NSData *renamed = DNYTPBRenameAfterIcon(result, icons[identifier], [name dataUsingEncoding:NSUTF8StringEncoding], 0);
        if (renamed != nil) {
            DNYTDebugLog(@"menurename", @"%@ row renamed to %@", identifier, name);
            result = renamed;
            break;
        }
    }
    objc_setAssociatedObject(receiver, DNYTMenuRowNameKey, @[data, names, result], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

void DNYTInstallPromoHooks(void) {
    DNYTInstallInstanceHook(@"YTIElementRenderer", @"elementData",
                              (IMP)DNYTElementData, &OriginalPageHeaderContent);
    DNYTInstallInstanceHook(@"YTWatchController", @"displayFirstMealbarInPlayerResponse:withTriggerCondition:",
                              (IMP)DNYTWatchFirstMealbar, &OriginalWatchFirstMealbar);
    DNYTInstallInstanceHook(@"YTWatchController", @"displayElementsMealbarInPlayerResponse:withTriggerCondition:",
                              (IMP)DNYTWatchElementsMealbar, &OriginalWatchElementsMealbar);
    DNYTInstallInstanceHook(@"YTWatchController", @"displayMealbarAfterAd",
                              (IMP)DNYTWatchMealbarAfterAd, &OriginalWatchMealbarAfterAd);
    DNYTInstallInstanceHook(@"YTCommerceEventGroupHandler", @"addEventHandlers",
                              (IMP)DNYTCommerceHandlers, &OriginalCommerceHandlers);
    DNYTInstallInstanceHook(@"YTInterstitialPromoEventGroupHandler", @"addEventHandlers",
                              (IMP)DNYTInterstitialHandlers, &OriginalInterstitialHandlers);
    DNYTInstallInstanceHook(@"YTPromosheetEventGroupHandler", @"addEventHandlers",
                              (IMP)DNYTPromosheetHandlers, &OriginalPromosheetHandlers);
    NSArray<NSString *> *throttles = @[@"YTPromoThrottleController", @"YTPromoThrottleControllerImpl"];
    IMP canShow[2] = {(IMP)DNYTCanShowPromo0, (IMP)DNYTCanShowPromo1};
    IMP canShowCap[2] = {(IMP)DNYTCanShowPromoCap0, (IMP)DNYTCanShowPromoCap1};
    IMP canShowCaps[2] = {(IMP)DNYTCanShowPromoCaps0, (IMP)DNYTCanShowPromoCaps1};
    for (NSUInteger i = 0; i < 2; i++) {
        DNYTInstallInstanceHook(throttles[i], @"canShowThrottledPromo",
                                  canShow[i], &OriginalCanShowPromo[i]);
        DNYTInstallInstanceHook(throttles[i], @"canShowThrottledPromoWithFrequencyCap:",
                                  canShowCap[i], &OriginalCanShowPromoCap[i]);
        DNYTInstallInstanceHook(throttles[i], @"canShowThrottledPromoWithFrequencyCaps:",
                                  canShowCaps[i], &OriginalCanShowPromoCaps[i]);
    }
    DNYTInstallInstanceHook(@"YTSurveyController", @"showSurveyWithRenderer:surveyParentResponder:",
                              (IMP)DNYTShowSurvey, &OriginalShowSurvey);
    DNYTInstallInstanceHook(@"YTMealbarPromoController",
                              @"showMealbarPromoWithEvent:",
                              (IMP)DNYTMealbarPromo,
                              &OriginalMealbarPromo);
    DNYTInstallInstanceHook(@"YTPromosheetController",
                              @"presentPromosheetWithEvent:",
                              (IMP)DNYTPromosheet,
                              &OriginalPromosheet);
    DNYTInstallInstanceHook(@"YTUpgradeController", @"showUpgradeDialog",
                              (IMP)DNYTUpgradeDialog,
                              &OriginalUpgradeDialog);
    DNYTInstallInstanceHook(@"YTUpgradeController", @"showOldUpgradeDialog",
                              (IMP)DNYTOldUpgradeDialog,
                              &OriginalOldUpgradeDialog);
    DNYTInstallInstanceHook(@"YTGlobalConfig", @"shouldShowUpgrade",
                              (IMP)DNYTShouldShowUpgrade,
                              &OriginalShouldShowUpgrade);
    DNYTInstallInstanceHook(@"YTGlobalConfig", @"shouldShowUpgradeDialog",
                              (IMP)DNYTShouldShowUpgradeDialog,
                              &OriginalShouldShowUpgradeDialog);
    DNYTInstallInstanceHook(@"YTYouThereControllerImpl",
                              @"shouldShowYouTherePrompt",
                              (IMP)DNYTShouldShowYouThere,
                              &OriginalYouTherePrompt);
    DNYTInstallInstanceHook(@"YTYouThereControllerImpl", @"showYouTherePrompt",
                              (IMP)DNYTShowYouThere, &OriginalShowYouThere);
    DNYTInstallInstanceHook(@"YTYouThereController", @"shouldShowYouTherePrompt",
                              (IMP)DNYTLegacyShouldShowYouThere, &OriginalLegacyShouldShowYouThere);
    DNYTInstallInstanceHook(@"YTYouThereController", @"showYouTherePrompt",
                              (IMP)DNYTLegacyShowYouThere, &OriginalLegacyShowYouThere);
    DNYTInstallInstanceHook(@"YTColdConfig", @"enableYouthereCommandsOnIos",
                              (IMP)DNYTYouThereCommands, &OriginalYouThereCommands);
    DNYTInstallInstanceHook(@"YTIShowFullscreenInterstitialCommand",
                              @"shouldThrottleInterstitial",
                              (IMP)DNYTShouldThrottleInterstitial,
                              &OriginalThrottleInterstitial);
}
