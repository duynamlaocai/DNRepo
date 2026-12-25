#import "SponsorPreferences.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"

NSArray<NSDictionary<NSString *, NSString *> *> *DNYTSponsorCategoryDefinitions(void) {
    static NSArray *definitions;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        definitions = @[
            @{@"id": @"sponsor", @"title": DNYTLocalized(@"Sponsor"), @"color": @"#00D400"},
            @{@"id": @"selfpromo", @"title": DNYTLocalized(@"Self Promotion"), @"color": @"#FFFF00"},
            @{@"id": @"interaction", @"title": DNYTLocalized(@"Interaction Reminder"), @"color": @"#CC00FF"},
            @{@"id": @"intro", @"title": DNYTLocalized(@"Intermission / Intro"), @"color": @"#00FFFF"},
            @{@"id": @"outro", @"title": DNYTLocalized(@"Endcards / Credits"), @"color": @"#0202ED"},
            @{@"id": @"preview", @"title": DNYTLocalized(@"Preview / Recap"), @"color": @"#008FD6"},
            @{@"id": @"music_offtopic", @"title": DNYTLocalized(@"Non-Music Section"), @"color": @"#FF9900"},
            @{@"id": @"filler", @"title": DNYTLocalized(@"Filler"), @"color": @"#7300FF"},
            @{@"id": @"poi_highlight", @"title": DNYTLocalized(@"Highlight"), @"color": @"#FF1684"}
        ];
    });
    return definitions;
}

NSString *DNYTSponsorBehaviorKey(NSString *category) {
    return [@"DNYT.Preference.SponsorBlock.Behavior."
        stringByAppendingString:category ?: @""];
}

NSString *DNYTSponsorColorKey(NSString *category) {
    return [@"DNYT.Preference.SponsorBlock.Color."
        stringByAppendingString:category ?: @""];
}

static NSDictionary<NSString *, NSString *> *DNYTSponsorDefinition(NSString *category) {
    for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
        if ([definition[@"id"] isEqualToString:category]) return definition;
    }
    return nil;
}

NSInteger DNYTSponsorCategoryBehavior(NSString *category) {
    id stored = DNYTPreferenceObject(DNYTSponsorBehaviorKey(category));
    if ([stored respondsToSelector:@selector(integerValue)]) {
        return MAX(0, MIN([stored integerValue], 4));
    }
    if ([category isEqualToString:@"sponsor"]) {
        id legacy = DNYTPreferenceObject(@"DNYT.Preference.SponsorBlock.Mode");
        return [legacy respondsToSelector:@selector(integerValue)] &&
            [legacy integerValue] == 1 ? 1 : 0;
    }
    return 2;
}

NSArray<NSString *> *DNYTSponsorEnabledCategories(void) {
    NSMutableArray *categories = [NSMutableArray array];
    for (NSDictionary *definition in DNYTSponsorCategoryDefinitions()) {
        NSString *category = definition[@"id"];
        if (DNYTSponsorCategoryBehavior(category) != 2) {
            [categories addObject:category];
        }
    }
    return categories;
}

static UIColor *DNYTColorFromHex(NSString *hex) {
    NSString *value = [[hex ?: @"" stringByReplacingOccurrencesOfString:@"#"
                                                              withString:@""] uppercaseString];
    if (value.length != 6) return UIColor.systemGreenColor;
    unsigned int rgb = 0;
    [[NSScanner scannerWithString:value] scanHexInt:&rgb];
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

UIColor *DNYTSponsorCategoryColor(NSString *category) {
    NSDictionary *definition = DNYTSponsorDefinition(category);
    NSString *stored = DNYTPreferenceObject(DNYTSponsorColorKey(category));
    NSString *hex = [stored isKindOfClass:NSString.class] && stored.length != 0
        ? stored : definition[@"color"];
    return DNYTColorFromHex(hex);
}

NSInteger DNYTSponsorNotificationMode(void) {
    id stored = DNYTPreferenceObject(@"DNYT.Preference.SponsorBlock.NotificationMode");
    return [stored respondsToSelector:@selector(integerValue)]
        ? MAX(0, MIN([stored integerValue], 2)) : 0;
}

static NSTimeInterval DNYTSponsorDuration(NSString *key) {
    id stored = DNYTPreferenceObject(key);
    double value = [stored respondsToSelector:@selector(doubleValue)]
        ? [stored doubleValue] : 4.0;
    return MAX(1.0, MIN(value, 10.0));
}

NSTimeInterval DNYTSponsorSkipAlertDuration(void) {
    return DNYTSponsorDuration(@"DNYT.Preference.SponsorBlock.SkipAlertSeconds");
}

NSTimeInterval DNYTSponsorUnskipAlertDuration(void) {
    return DNYTSponsorDuration(@"DNYT.Preference.SponsorBlock.UnskipAlertSeconds");
}

NSTimeInterval DNYTSponsorMinimumSegmentLength(void) {
    id stored = DNYTPreferenceObject(@"DNYT.Preference.SponsorBlock.MinimumSeconds");
    double value = [stored respondsToSelector:@selector(doubleValue)]
        ? [stored doubleValue] : 0.0;
    return MAX(0.0, MIN(value, 20.0));
}
