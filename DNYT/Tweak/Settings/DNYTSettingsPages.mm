#import "DNYTSettingsPages.h"
#import "../UI/OverlayButtonHost.h"
#import "../Features/Downloads/DownloadLog.h"
#import "DNYTSettingsSearch.h"
#import "../Features/Downloads/SABRDownloader.h"
#import "DNYTRootOptionsController.h"
#import "DNYTTabEditorController.h"
#import "DNYTExperimentsController.h"
#import "DNYTAppIconController.h"
#import "DNYTActionBarLayoutView.h"
#import "DNYTButtonLayoutView.h"
#import "../Runtime/Preferences.h"
#import "../DNYT.h"
#import "DuoKit.h"
#import "../Runtime/Localization.h"
#import "../UI/Assets.h"
#import "../UI/Notice.h"
#import "../Features/Downloads/DNYTBackupManager.h"
#import "../Features/Downloads/DNYTMediaImporter.h"
#import "../Features/SponsorBlock/SponsorPreferences.h"
#import "../Features/SponsorBlock/DeArrow.h"

#import <objc/runtime.h>
#import <objc/message.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <math.h>

typedef UIViewController * _Nonnull (^DNYTControllerBuilder)(void);
typedef void (^DNYTAction)(UIViewController *controller);

static const void *DNYTItemAssociation = &DNYTItemAssociation;
static const void *DNYTValueLabelAssociation = &DNYTValueLabelAssociation;

static NSArray<NSString *> *DNYTLocalizedList(NSArray<NSString *> *titles) {
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:titles.count];
    for (NSString *title in titles) {
        [out addObject:DNYTLocalized(title)];
    }
    return out;
}

static NSDictionary *DNYTToggle(NSString *title,
                                   NSString *key,
                                   NSString *asset,
                                   NSString *symbol) {
    return @{
        @"type": @"toggle",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"asset": asset ?: @"",
        @"symbol": symbol ?: @""
    };
}

static NSDictionary *DNYTWithFooter(NSDictionary *item, NSString *footer) {
    NSMutableDictionary *copy = [item mutableCopy];
    copy[@"footer"] = DNYTLocalized(footer);
    return copy;
}

static NSDictionary *DNYTInput(NSString *title, NSString *subtitle, NSString *key, NSString *placeholder) {
    return @{
        @"type": @"input",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"subtitle": DNYTLocalized(subtitle ?: @""),
        @"key": key,
        @"placeholder": DNYTLocalized(placeholder ?: @""),
        @"asset": @"",
        @"symbol": @""
    };
}

static NSDictionary *DNYTToggleDetail(NSString *title,
                                         NSString *subtitle,
                                         NSString *key) {
    return @{
        @"type": @"toggle",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"subtitle": DNYTLocalized(subtitle ?: @""),
        @"key": key,
        @"asset": @"",
        @"symbol": @""
    };
}

static NSDictionary *DNYTPickerDetail(NSString *title,
                                        NSString *subtitle,
                                        NSString *key,
                                        NSArray<NSString *> *titles,
                                        NSArray *values,
                                        NSUInteger defaultIndex) {
    return @{
        @"type": @"picker",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"subtitle": DNYTLocalized(subtitle ?: @""),
        @"key": key,
        @"titles": DNYTLocalizedList(titles),
        @"values": values,
        @"default": @(defaultIndex),
        @"asset": @"",
        @"symbol": @""
    };
}

// Rows marked "showWhen" @{key: value} only while that setting has that value.
static NSArray<NSArray<NSDictionary *> *> *DNYTVisibleSections(NSArray<NSArray<NSDictionary *> *> *sections) {
    NSMutableArray *visible = [NSMutableArray arrayWithCapacity:sections.count];
    for (NSArray<NSDictionary *> *section in sections) {
        NSMutableArray *rows = [NSMutableArray arrayWithCapacity:section.count];
        for (NSDictionary *item in section) {
            NSDictionary *when = [item isKindOfClass:NSDictionary.class] ? item[@"showWhen"] : nil;
            BOOL shown = YES;
            for (NSString *key in when) {
                id value = DNYTPreferenceObject(key);
                if (![value isEqual:when[key]]) shown = NO;
            }
            if (shown) [rows addObject:item];
        }
        [visible addObject:rows];
    }
    return visible;
}

static NSDictionary *DNYTPicker(NSString *title,
                                   NSString *key,
                                   NSArray<NSString *> *titles,
                                   NSArray *values,
                                   NSUInteger defaultIndex,
                                   NSString *asset,
                                   NSString *symbol) {
    return @{
        @"type": @"picker",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"titles": DNYTLocalizedList(titles),
        @"values": values,
        @"default": @(defaultIndex),
        @"asset": asset ?: @"",
        @"symbol": symbol ?: @""
    };
}

static NSString *DNYTStepperText(NSDictionary *item, double value) {
    NSString *number = [NSString stringWithFormat:@"%.0f", value];
    if ([item[@"unit"] isEqualToString:@"count"]) {
        return [NSString stringWithFormat:@"%@: %@",
                item[@"title"] ?: DNYTLocalized(@"Limit"), number];
    }
    return [NSString stringWithFormat:DNYTLocalized(@"Seconds: %@"), number];
}

static NSDictionary *DNYTStepper(NSString *title,
                                    NSString *key,
                                    double minimum,
                                    double maximum,
                                    double step,
                                    double fallback) {
    return @{
        @"type": @"stepper",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"minimum": @(minimum),
        @"maximum": @(maximum),
        @"step": @(step),
        @"fallback": @(fallback)
    };
}

static NSDictionary *DNYTCountStepper(NSString *title,
                                        NSString *key,
                                        double minimum,
                                        double maximum,
                                        double step,
                                        double fallback) {
    NSMutableDictionary *row =
        [DNYTStepper(title, key, minimum, maximum, step, fallback) mutableCopy];
    row[@"unit"] = @"count";
    return row;
}

static NSDictionary *DNYTSegmentedStacked(NSString *title,
                                            NSString *key,
                                            NSArray<NSString *> *titles,
                                            NSArray *values,
                                            NSUInteger defaultIndex) {
    return @{
        @"type": @"segmented",
        @"stacked": @YES,
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"titles": DNYTLocalizedList(titles),
        @"values": values,
        @"default": @(defaultIndex)
    };
}

static NSDictionary *DNYTSlider(NSString *title,
                                   NSString *key,
                                   double minimum,
                                   double maximum,
                                   double step,
                                   double fallback) {
    return @{
        @"type": @"slider",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"minimum": @(minimum),
        @"maximum": @(maximum),
        @"step": @(step),
        @"fallback": @(fallback)
    };
}

static const void *DNYTStepTargetAssociation = &DNYTStepTargetAssociation;

static NSDictionary *DNYTStackedSlider(NSString *title,
                                         NSString *key,
                                         double minimum,
                                         double maximum,
                                         double step,
                                         double fallback,
                                         NSString *unit) {
    NSMutableDictionary *row =
        [DNYTSlider(title, key, minimum, maximum, step, fallback) mutableCopy];
    row[@"unit"] = unit ?: @"";
    row[@"stacked"] = @YES;
    return row;
}

static NSDictionary *DNYTPercentSlider(NSString *title,
                                         NSString *key,
                                         double minimum,
                                         double maximum,
                                         double step,
                                         double fallback) {
    NSMutableDictionary *item =
        [DNYTSlider(title, key, minimum, maximum, step, fallback) mutableCopy];
    item[@"unit"] = @"percent";
    item[@"stacked"] = @YES;
    return item;
}

static UIButton *DNYTStepControl(BOOL increment,
                                   UISlider *slider,
                                   id target,
                                   SEL action) {
    UIImageSymbolConfiguration *glyph =
        [UIImageSymbolConfiguration configurationWithPointSize:14.0
                                                        weight:UIImageSymbolWeightSemibold];
    UIButton *control = [UIButton buttonWithType:UIButtonTypeSystem];
    control.tag = increment ? 1 : -1;
    control.tintColor = DNYTAccentColor();
    [control setImage:[UIImage systemImageNamed:increment ? @"plus" : @"minus"
                              withConfiguration:glyph]
             forState:UIControlStateNormal];
    [control.widthAnchor constraintEqualToConstant:30.0].active = YES;
    objc_setAssociatedObject(control, DNYTStepTargetAssociation, slider,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [control addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return control;
}

static NSString *DNYTTrimmedNumber(double value) {
    NSString *text = [NSString stringWithFormat:@"%.2f", value];
    while ([text containsString:@"."] && [text hasSuffix:@"0"]) {
        text = [text substringToIndex:text.length - 1];
    }
    if ([text hasSuffix:@"."]) text = [text substringToIndex:text.length - 1];
    return text;
}

static NSString *DNYTSliderValueText(NSDictionary *item, double value) {
    NSString *unit = item[@"unit"];
    if ([unit isEqualToString:@"percent"]) {
        return [NSString stringWithFormat:@"%.0f%%", value];
    }
    if ([unit isEqualToString:@"speed"]) {
        return [DNYTTrimmedNumber(value) stringByAppendingString:@"x"];
    }
    return [NSString stringWithFormat:DNYTLocalized(@"%@ seconds"),
            [NSString stringWithFormat:@"%.0f", value]];
}

static NSDictionary *DNYTColor(NSString *title,
                                 NSString *key,
                                 NSString *fallback) {
    return @{
        @"type": @"color",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"key": key,
        @"fallback": fallback
    };
}

static NSDictionary *DNYTColorDetail(NSString *title, NSString *subtitle, NSString *key, NSString *fallback) {
    NSMutableDictionary *item = [DNYTColor(title, key, fallback) mutableCopy];
    item[@"subtitle"] = DNYTLocalized(subtitle ?: @"");
    return item;
}

static NSString *DNYTHexFromColor(UIColor *color) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) return @"#00D400";
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)lround(red * 255.0), (int)lround(green * 255.0),
            (int)lround(blue * 255.0)];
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

static NSDictionary *DNYTActionDetail(NSString *title,
                                         NSString *subtitle,
                                         DNYTAction action) {
    return @{
        @"type": @"action",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"subtitle": DNYTLocalized(subtitle ?: @""),
        @"asset": @"",
        @"symbol": @"",
        @"action": [action copy]
    };
}

typedef NSString *_Nonnull (^DNYTInfoProvider)(void);

// A read-only row: title with a value under it that's worked out each time
// the page shows.
static NSDictionary *DNYTInfo(NSString *title, DNYTInfoProvider provider) {
    return @{
        @"type": @"info",
        @"title": DNYTLocalized(title),
        @"en": title,
        @"subtitle": @" ",
        @"asset": @"",
        @"symbol": @"",
        @"provider": [provider copy]
    };
}

static NSString *const DNYTLastBackupDateKey = @"DNYT.Backup.LastDate";
static NSString *const DNYTLastBackupSizeKey = @"DNYT.Backup.LastSize";

static UIColor *DNYTSettingsBackground(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return DNYTInterfaceBackgroundColor(traits);
    }];
}

static UIColor *DNYTSettingsCellBackground(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return DNYTInterfaceBackgroundColor(traits);
    }];
}

BOOL DNYTPreferenceNeedsRestart(NSString *key) {
    return [@[
        DNYTOLEDKey,
        @"DNYT.Preference.Navigation.PremiumLogo",
        @"DNYT.Preference.Navigation.LogoHidden",
        @"DNYT.Preference.App.LayoutIdiom",
        @"DNYT.Preference.App.RTLDisabled",
        @"DNYT.Preference.App.ProMotion",
        @"DNYT.Preference.Playback.LegacyQualityMenu",
        @"DNYT.Preference.Navigation.StatusBarHidden",
        @"DNYT.Preference.Tabs.Glass",
        @"DNYT.Preference.Tabs.GlassMode",
        @"DNYT.Preference.Glass.TopBar",
        @"DNYT.Preference.Glass.Menus",
        @"DNYT.Preference.Glass.Notices",
        @"DNYT.Preference.Glass.Player",
        @"DNYT.Preference.Tabs.Startup",
        @"DNYT.Preference.Playback.CaptionsAlwaysOn",
        @"DNYT.Preference.Playback.CaptionsMode",
        @"DNYT.Preference.Feed.HomeTabsHidden",
        @"DNYT.Preference.Shorts.LiveHidden",
        @"DNYT.Preference.Shorts.PostsHidden",
        @"DNYT.Preference.Language",
        @"DNYT.Preference.Navigation.NotificationsHidden"
    ] containsObject:key];
}

void DNYTShowRestartNotice(UIViewController *controller) {
    UIView *host = controller.navigationController.view ?: controller.view;
    UIView *old = [host viewWithTag:0x594B524E];
    [old removeFromSuperview];
    UIView *notice = [UIView new];
    notice.tag = 0x594B524E;
    notice.backgroundColor = [UIColor colorWithWhite:0.72 alpha:0.96];
    notice.layer.cornerRadius = 8.0;
    notice.layer.masksToBounds = YES;
    notice.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [UILabel new];
    label.text = DNYTLocalized(@"Your changes take effect once YouTube restarts.");
    label.textColor = UIColor.labelColor;
    label.font = [UIFont systemFontOfSize:13.0];
    label.numberOfLines = 2;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [notice addSubview:label];
    if (DNYTApplyGlassBackground(notice, NO)) notice.layer.cornerRadius = 16.0;
    [host addSubview:notice];
    UILayoutGuide *safe = host.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [notice.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8.0],
        [notice.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8.0],
        [notice.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8.0],
        [notice.heightAnchor constraintEqualToConstant:48.0],
        [label.leadingAnchor constraintEqualToAnchor:notice.leadingAnchor constant:14.0],
        [label.trailingAnchor constraintEqualToAnchor:notice.trailingAnchor constant:-14.0],
        [label.centerYAnchor constraintEqualToAnchor:notice.centerYAnchor]
    ]];
    notice.alpha = 0.0;
    [UIView animateWithDuration:0.2 animations:^{ notice.alpha = 1.0; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.2 animations:^{ notice.alpha = 0.0; }
                         completion:^(__unused BOOL finished) { [notice removeFromSuperview]; }];
    });
}

static void DNYTStorePickerValue(NSString *key, id value,
                                   __unused NSUInteger index) {
    DNYTSetPreferenceObject(key, value);
}

static UIImage *DNYTBlankChoiceIcon(void) {
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(24.0, 24.0), NO, 0.0);
    UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

void DNYTPresentSelectionMenu(UIViewController *presenter,
                                UIView *sourceView,
                                NSString *title,
                                NSArray<NSString *> *titles,
                                NSUInteger selectedIndex,
                                DNYTChoiceHandler handler) {
    (void)title;
    (void)sourceView;
    if (titles.count == 0) {
        return;
    }
    selectedIndex = MIN(selectedIndex, titles.count - 1);
    Class actionClass = NSClassFromString(@"YTActionSheetAction");
    SEL makeAction = NSSelectorFromString(@"actionWithTitle:iconImage:style:handler:");
    id sheet = [actionClass respondsToSelector:makeAction] ? DNYTMakeSheet(nil, nil) : nil;
    if (sheet != nil) {
        UIImage *check = [[UIImage systemImageNamed:@"checkmark"]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        UIImage *blank = DNYTBlankChoiceIcon();
        [titles enumerateObjectsUsingBlock:^(NSString *choice, NSUInteger index, BOOL *stop) {
            (void)stop;
            dispatch_block_t selection = ^{
                if (handler != nil) {
                    handler(index);
                }
            };
            id action = ((id (*)(id, SEL, id, id, NSInteger, id))objc_msgSend)(
                actionClass, makeAction, choice,
                index == selectedIndex ? check : blank, 0, selection);
            SEL addAction = NSSelectorFromString(@"addAction:");
            if ([sheet respondsToSelector:addAction]) {
                ((void (*)(id, SEL, id))objc_msgSend)(sheet, addAction, action);
            }
        }];
        DNYTShowSheet(sheet, presenter);
        return;
    }
    DNYTShowNotice(DNYTLocalized(@"YouTube menu unavailable"));
}

void DNYTPresentChoiceMenu(UIViewController *presenter,
                             UIView *sourceView,
                             NSString *title,
                             NSArray<NSString *> *titles,
                             NSArray *values,
                             NSString *key,
                             NSUInteger defaultIndex,
                             DNYTChoiceHandler handler) {
    id selected = DNYTPreferenceObject(key);
    NSUInteger selectedIndex = [values indexOfObject:selected];
    if (selectedIndex == NSNotFound) {
        selectedIndex = MIN(defaultIndex, values.count - 1);
    }
    DNYTPresentSelectionMenu(presenter, sourceView, title, titles, selectedIndex,
        ^(NSUInteger index) {
            DNYTStorePickerValue(key, values[index], index);
            if (([key isEqualToString:@"DNYT.Preference.Gestures.BrightnessSide"] ||
                 [key isEqualToString:@"DNYT.Preference.Gestures.VolumeSide"]) && index < 2) {
                NSString *otherKey = [key isEqualToString:@"DNYT.Preference.Gestures.BrightnessSide"]
                    ? @"DNYT.Preference.Gestures.VolumeSide" : @"DNYT.Preference.Gestures.BrightnessSide";
                id otherValue = DNYTPreferenceObject(otherKey);
                NSInteger otherSide = otherValue == nil
                    ? ([otherKey isEqualToString:@"DNYT.Preference.Gestures.BrightnessSide"] ? 1 : 0)
                    : [otherValue integerValue];
                if (otherSide == [values[index] integerValue] || otherSide == 3) {
                    DNYTStorePickerValue(otherKey, @([values[index] integerValue] == 0),
                                           [values[index] integerValue] == 0 ? 1 : 0);
                }
            }
            if ([key isEqualToString:@"DNYT.Preference.Gestures.VolumeSide"] &&
                [values[index] integerValue] == 3) {
                DNYTStorePickerValue(@"DNYT.Preference.Gestures.BrightnessSide", @2, 2);
            }
            if (handler != nil) handler(index);
        });
}

NSString *DNYTPickerSummary(NSString *key,
                              NSArray<NSString *> *titles,
                              NSArray *values,
                              NSUInteger defaultIndex) {
    if ([key isEqualToString:DNYTAppIconKey]) return DNYTCurrentAppIconTitle();
    id selected = DNYTPreferenceObject(key);
    NSUInteger index = [values indexOfObject:selected];
    if (index == NSNotFound || index >= titles.count) {
        index = MIN(defaultIndex, titles.count - 1);
    }
    return titles.count == 0 ? @"" : titles[index];
}

@interface DNYTPickerController : UITableViewController
- (instancetype)initWithTitle:(NSString *)title
                           key:(NSString *)key
                        titles:(NSArray<NSString *> *)titles
                        values:(NSArray *)values
                  defaultIndex:(NSUInteger)defaultIndex;
@end

@implementation DNYTPickerController {
    NSString *_preferenceKey;
    NSArray<NSString *> *_titles;
    NSArray *_values;
    NSUInteger _defaultIndex;
}

- (instancetype)initWithTitle:(NSString *)title
                           key:(NSString *)key
                        titles:(NSArray<NSString *> *)titles
                        values:(NSArray *)values
                  defaultIndex:(NSUInteger)defaultIndex {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self != nil) {
        self.title = title;
        _preferenceKey = [key copy];
        _titles = [titles copy];
        _values = [values copy];
        _defaultIndex = defaultIndex;
    }
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (DNYTOwnsNavigationController(self.navigationController)) {
        [self.navigationController setNavigationBarHidden:NO animated:NO];
    }
    DNYTApplyAppearance(self);
    self.tableView.backgroundColor = DNYTSettingsBackground();
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)_titles.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"DNYTPickerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:identifier];
    }
    id selected = DNYTPreferenceObject(_preferenceKey);
    NSUInteger selectedIndex = [_values indexOfObject:selected];
    if (selectedIndex == NSNotFound) {
        selectedIndex = MIN(_defaultIndex, _values.count - 1);
    }
    cell.textLabel.text = _titles[(NSUInteger)indexPath.row];
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    cell.textLabel.textColor = UIColor.labelColor;
    cell.backgroundColor = DNYTSettingsCellBackground();
    cell.accessoryType = (NSUInteger)indexPath.row == selectedIndex
        ? UITableViewCellAccessoryCheckmark
        : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    id value = _values[(NSUInteger)indexPath.row];
    DNYTStorePickerValue(_preferenceKey, value, (NSUInteger)indexPath.row);
    [tableView reloadData];
}

@end

// Quick Setup's More Options switch, which adds its second set of rows.
static NSString * const DNYTSetupMoreKey = @"DNYT.Preference.Setup.MoreOptions";
static NSDictionary *DNYTSetupDefinition(void);

static const void *DNYTClearPageKey = &DNYTClearPageKey;

void DNYTSetSettingsPageClear(UIViewController *controller) {
    objc_setAssociatedObject(controller, DNYTClearPageKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static BOOL DNYTSettingsPageIsClear(UIViewController *controller) {
    return [objc_getAssociatedObject(controller, DNYTClearPageKey) boolValue];
}

@interface DNYTOptionsController : UITableViewController
    <UIDocumentPickerDelegate, UIColorPickerViewControllerDelegate>
- (instancetype)initWithTitle:(NSString *)title
                      sections:(NSArray<NSArray<NSDictionary *> *> *)sections
                sectionTitles:(NSArray<NSString *> *)sectionTitles;
- (void)replaceSections:(NSArray<NSArray<NSDictionary *> *> *)sections
          sectionTitles:(NSArray<NSString *> *)sectionTitles;
// A paragraph shown above the first row.
@property(nonatomic, copy) NSString *intro;
@end

@implementation DNYTOptionsController {
    NSArray<NSArray<NSDictionary *> *> *_sections;
    // Every row, including ones shown only for a certain value of another setting.
    NSArray<NSArray<NSDictionary *> *> *_allSections;
    NSArray<NSString *> *_sectionTitles;
    NSInteger _pickerMode;
    NSString *_importCategory;
    NSString *_colorKey;
    NSIndexPath *_colorPath;
    UIView *_backupOverlay;
    UILabel *_backupOverlayLabel;
    NSURL *_pendingBackupURL;
    BOOL _backupRunning;
    BOOL _restoreRunning;
    DNYTButtonLayoutView *_layoutView;
    DNYTActionBarLayoutView *_actionLayoutView;
    UIView *_introView;
    UILabel *_introLabel;
}

- (instancetype)initWithTitle:(NSString *)title
                      sections:(NSArray<NSArray<NSDictionary *> *> *)sections
                sectionTitles:(NSArray<NSString *> *)sectionTitles {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self != nil) {
        self.title = title;
        _allSections = [sections copy];
        _sections = DNYTVisibleSections(_allSections);
        _sectionTitles = [sectionTitles copy];
    }
    return self;
}

// A row with "showWhen" (a setting and the value it needs) shows only while that setting has it.
- (void)visibleRowsChanged:(__unused NSNotification *)notification {
    if (_allSections == nil) return;
    NSArray *visible = DNYTVisibleSections(_allSections);
    if ([visible isEqualToArray:_sections]) return;
    _sections = visible;
    [self.tableView reloadData];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(visibleRowsChanged:)
                                               name:DNYTPreferencesDidChangeNotification object:nil];
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = 50.0;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 0.0;
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (DNYTOwnsNavigationController(self.navigationController)) {
        [self.navigationController setNavigationBarHidden:NO animated:NO];
    }
    DNYTApplyAppearance(self);
    self.tableView.backgroundColor = DNYTSettingsPageIsClear(self) ?
        UIColor.clearColor : DNYTSettingsBackground();
    [self.tableView reloadData];
}

// Quick Setup on first launch sits over the welcome glow.
- (void)tableView:(UITableView *)tableView willDisplayCell:(UITableViewCell *)cell
    forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    if (DNYTSettingsPageIsClear(self)) cell.backgroundColor = UIColor.clearColor;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutIntro];
}

// A table header keeps the height it was given, so it's measured again
// whenever the width changes.
- (void)layoutIntro {
    if (self.intro.length == 0) return;
    const CGFloat width = CGRectGetWidth(self.tableView.bounds);
    if (width <= 0.0) return;
    if (_introView == nil) {
        _introLabel = [UILabel new];
        _introLabel.text = self.intro;
        _introLabel.font = [UIFont systemFontOfSize:15.0];
        _introLabel.textColor = UIColor.secondaryLabelColor;
        _introLabel.numberOfLines = 0;
        _introView = [UIView new];
        [_introView addSubview:_introLabel];
    }
    const UIEdgeInsets margins = self.tableView.layoutMargins;
    const CGFloat textWidth = MAX(0.0, width - margins.left - margins.right);
    const CGFloat textHeight = ceil([_introLabel sizeThatFits:
        CGSizeMake(textWidth, CGFLOAT_MAX)].height);
    _introLabel.frame = CGRectMake(margins.left, 12.0, textWidth, textHeight);
    const CGRect frame = CGRectMake(0.0, 0.0, width, textHeight + 16.0);
    if (self.tableView.tableHeaderView == _introView &&
        CGRectEqualToRect(_introView.frame, frame)) return;
    _introView.frame = frame;
    self.tableView.tableHeaderView = _introView;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return (NSInteger)_sections[(NSUInteger)section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if ((NSUInteger)section >= _sectionTitles.count) {
        return nil;
    }
    NSString *title = _sectionTitles[(NSUInteger)section];
    return title.length == 0 ? nil : title;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    id footer = _sections[(NSUInteger)section].lastObject[@"footer"];
    return [footer isKindOfClass:NSString.class] ? footer : nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    id footer = _sections[(NSUInteger)section].lastObject[@"footer"];
    return [footer isKindOfClass:NSString.class] ? UITableViewAutomaticDimension : tableView.sectionFooterHeight;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    NSString *title = (NSUInteger)section < _sectionTitles.count
        ? _sectionTitles[(NSUInteger)section]
        : @"";
    return title.length == 0 ? 18.0 : 38.0;
}

- (DNYTButtonLayoutView *)layoutView {
    if (_layoutView != nil) return _layoutView;
    _layoutView = [DNYTButtonLayoutView new];
    __weak DNYTOptionsController *weakSelf = self;
    _layoutView.changeHandler = ^{
        DNYTOptionsController *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        // the hidden tray can grow a line, and the button toggles follow along
        UITableView *table = strongSelf.tableView;
        NSMutableArray *paths = [NSMutableArray array];
        for (NSIndexPath *path in table.indexPathsForVisibleRows) {
            if (![strongSelf->_sections[(NSUInteger)path.section][(NSUInteger)path.row][@"type"] isEqualToString:@"layout"]) {
                [paths addObject:path];
            }
        }
        [UIView performWithoutAnimation:^{
            [table reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
        }];
        [table beginUpdates];
        [table endUpdates];
    };
    _layoutView.heightHandler = ^{
        UITableView *table = weakSelf.tableView;
        [table beginUpdates];
        [table endUpdates];
    };
    return _layoutView;
}

- (DNYTActionBarLayoutView *)actionLayoutView {
    if (_actionLayoutView != nil) return _actionLayoutView;
    _actionLayoutView = [DNYTActionBarLayoutView new];
    __weak DNYTOptionsController *weakSelf = self;
    // the Remove toggles below follow along
    _actionLayoutView.changeHandler = ^{
        DNYTOptionsController *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        UITableView *table = strongSelf.tableView;
        NSMutableArray *paths = [NSMutableArray array];
        for (NSIndexPath *path in table.indexPathsForVisibleRows) {
            if (![strongSelf->_sections[(NSUInteger)path.section][(NSUInteger)path.row][@"type"] isEqualToString:@"actionlayout"]) {
                [paths addObject:path];
            }
        }
        [UIView performWithoutAnimation:^{
            [table reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
        }];
        [table beginUpdates];
        [table endUpdates];
    };
    _actionLayoutView.heightHandler = ^{
        UITableView *table = weakSelf.tableView;
        [UIView performWithoutAnimation:^{
            [table beginUpdates];
            [table endUpdates];
        }];
    };
    return _actionLayoutView;
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = _sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *type = item[@"type"];
    if ([type isEqualToString:@"layout"]) {
        return [[self layoutView] heightForWidth:CGRectGetWidth(tableView.bounds)];
    }
    if ([type isEqualToString:@"actionlayout"]) {
        return [[self actionLayoutView] heightForWidth:CGRectGetWidth(tableView.bounds)];
    }
    if ([type isEqualToString:@"text"]) {
        return 92.0;
    }
    if ([type isEqualToString:@"slider"]) {
        return [item[@"stacked"] boolValue] ? 78.0 : 58.0;
    }
    if ([type isEqualToString:@"segmented"] && [item[@"stacked"] boolValue]) {
        return 74.0;
    }
    return [item[@"subtitle"] length] == 0 ? 40.0 : 56.0;
}

- (void)tableView:(UITableView *)tableView
willDisplayHeaderView:(UIView *)view
        forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    if ([view isKindOfClass:UITableViewHeaderFooterView.class]) {
        UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
        header.textLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightRegular];
        header.textLabel.textColor = UIColor.secondaryLabelColor;
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = _sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *type = item[@"type"];
    if ([type isEqualToString:@"layout"]) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DNYTLayout"];
        if (cell == nil) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DNYTLayout"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.backgroundColor = DNYTSettingsCellBackground();
        DNYTButtonLayoutView *view = [self layoutView];
        view.frame = cell.contentView.bounds;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [cell.contentView addSubview:view];
        return cell;
    }
    if ([type isEqualToString:@"actionlayout"]) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"DNYTActionLayout"];
        if (cell == nil) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"DNYTActionLayout"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        cell.backgroundColor = DNYTSettingsCellBackground();
        DNYTActionBarLayoutView *view = [self actionLayoutView];
        view.frame = cell.contentView.bounds;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [cell.contentView addSubview:view];
        return cell;
    }
    UITableViewCellStyle style;
    if ([type isEqualToString:@"picker"]) {
        style = [item[@"subtitle"] length] == 0
            ? UITableViewCellStyleValue1
            : UITableViewCellStyleSubtitle;
    } else {
        style = [item[@"subtitle"] length] == 0
            ? UITableViewCellStyleDefault
            : UITableViewCellStyleSubtitle;
    }
    NSString *identifier = [NSString stringWithFormat:@"DNYTOption-%ld", (long)style];
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:identifier];
    }

    [[cell.contentView viewWithTag:8801] removeFromSuperview];
    [[cell.contentView viewWithTag:8802] removeFromSuperview];
    [[cell.contentView viewWithTag:4271] removeFromSuperview];

    cell.textLabel.text = item[@"title"];
    cell.detailTextLabel.text = item[@"subtitle"];
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    cell.detailTextLabel.font = [UIFont systemFontOfSize:12.0];
    cell.textLabel.numberOfLines = 1;
    cell.detailTextLabel.numberOfLines = 2;
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.backgroundColor = DNYTSettingsCellBackground();
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.imageView.image = nil;

    if ([type isEqualToString:@"toggle"]) {
        UISwitch *toggle = [UISwitch new];
        toggle.transform = CGAffineTransformMakeScale(0.95, 0.95);
        toggle.onTintColor = DNYTAccentColor();
        id stored = DNYTPreferenceObject(item[@"key"]);
        toggle.on = [stored respondsToSelector:@selector(boolValue)] && [stored boolValue];
        objc_setAssociatedObject(toggle,
                                 DNYTItemAssociation,
                                 item,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [toggle addTarget:self
                   action:@selector(toggleChanged:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"segmented"]) {
        UISegmentedControl *control = [[UISegmentedControl alloc] initWithItems:item[@"titles"]];
        id selected = DNYTPreferenceObject(item[@"key"]);
        NSUInteger selectedIndex = [item[@"values"] indexOfObject:selected];
        control.selectedSegmentIndex = selectedIndex == NSNotFound
            ? [item[@"default"] unsignedIntegerValue]
            : selectedIndex;
        objc_setAssociatedObject(control,
                                 DNYTItemAssociation,
                                 item,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [control addTarget:self
                    action:@selector(segmentChanged:)
          forControlEvents:UIControlEventValueChanged];
        if ([item[@"stacked"] boolValue]) {
            UILabel *caption = [UILabel new];
            caption.tag = 8802;
            caption.text = item[@"title"];
            caption.font = [UIFont systemFontOfSize:16.0];
            caption.textColor = UIColor.labelColor;
            caption.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:caption];
            control.tag = 8801;
            control.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:control];
            UILayoutGuide *guide = cell.contentView.layoutMarginsGuide;
            [NSLayoutConstraint activateConstraints:@[
                [caption.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
                [caption.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
                [caption.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor
                                                  constant:8.0],
                [control.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
                [control.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
                [control.topAnchor constraintEqualToAnchor:caption.bottomAnchor
                                                  constant:8.0],
                [control.heightAnchor constraintEqualToConstant:30.0]
            ]];
            cell.textLabel.text = nil;
            cell.accessoryView = nil;
        } else {
            CGFloat width = MAX(128.0, [item[@"titles"] count] * 68.0);
            control.frame = CGRectMake(0.0, 0.0, width, 30.0);
            cell.accessoryView = control;
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"stepper"]) {
        double stored = [DNYTPreferenceObject(item[@"key"]) doubleValue];
        double value = stored > 0.0 ? stored : [item[@"fallback"] doubleValue];
        cell.textLabel.text = DNYTStepperText(item, value);
        UIStepper *stepper = [UIStepper new];
        stepper.tintColor = DNYTAccentColor();
        stepper.minimumValue = [item[@"minimum"] doubleValue];
        stepper.maximumValue = [item[@"maximum"] doubleValue];
        stepper.stepValue = [item[@"step"] doubleValue];
        stepper.value = value;
        objc_setAssociatedObject(stepper,
                                 DNYTItemAssociation,
                                 item,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(stepper,
                                 DNYTValueLabelAssociation,
                                 cell,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [stepper addTarget:self
                    action:@selector(stepperChanged:)
          forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = stepper;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"slider"] && [item[@"stacked"] boolValue]) {
        double stored = [DNYTPreferenceObject(item[@"key"]) doubleValue];
        double value = stored > 0.0 ? stored : [item[@"fallback"] doubleValue];

        UILabel *caption = [UILabel new];
        caption.text = item[@"title"];
        caption.font = [UIFont systemFontOfSize:16.0];
        caption.textColor = UIColor.labelColor;

        UILabel *readout = [UILabel new];
        readout.font = [UIFont monospacedDigitSystemFontOfSize:15.0
                                                        weight:UIFontWeightSemibold];
        readout.textColor = DNYTAccentColor();
        readout.textAlignment = NSTextAlignmentRight;
        readout.text = DNYTSliderValueText(item, value);
        [readout setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisHorizontal];

        UISlider *slider = [UISlider new];
        slider.minimumTrackTintColor = DNYTAccentColor();
        slider.minimumValue = [item[@"minimum"] floatValue];
        slider.maximumValue = [item[@"maximum"] floatValue];
        slider.value = (float)value;
        objc_setAssociatedObject(slider, DNYTItemAssociation, item,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(slider, DNYTValueLabelAssociation, readout,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [slider addTarget:self
                   action:@selector(sliderChanged:)
         forControlEvents:UIControlEventValueChanged];

        UIStackView *heading = [[UIStackView alloc] initWithArrangedSubviews:@[caption, readout]];
        heading.axis = UILayoutConstraintAxisHorizontal;
        heading.spacing = 8.0;

        UIStackView *track = [[UIStackView alloc] initWithArrangedSubviews:@[
            DNYTStepControl(NO, slider, self, @selector(sliderStepped:)),
            slider,
            DNYTStepControl(YES, slider, self, @selector(sliderStepped:))
        ]];
        track.axis = UILayoutConstraintAxisHorizontal;
        track.alignment = UIStackViewAlignmentCenter;
        track.spacing = 10.0;

        UIStackView *container = [[UIStackView alloc] initWithArrangedSubviews:@[heading, track]];
        container.tag = 4271;
        container.axis = UILayoutConstraintAxisVertical;
        container.spacing = 6.0;
        container.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:container];

        UILayoutGuide *guide = cell.contentView.layoutMarginsGuide;
        [NSLayoutConstraint activateConstraints:@[
            [container.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
            [container.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
            [container.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor
                                                constant:8.0],
            [container.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor
                                                   constant:-8.0]
        ]];
        cell.textLabel.text = nil;
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"slider"]) {
        double stored = [DNYTPreferenceObject(item[@"key"]) doubleValue];
        double value = stored > 0.0 ? stored : [item[@"fallback"] doubleValue];
        UIView *accessory = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 158.0, 46.0)];
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(0.0, 0.0, 158.0, 30.0)];
        slider.minimumTrackTintColor = DNYTAccentColor();
        slider.minimumValue = [item[@"minimum"] floatValue];
        slider.maximumValue = [item[@"maximum"] floatValue];
        slider.value = (float)value;
        UILabel *valueLabel = [[UILabel alloc] initWithFrame:CGRectMake(0.0, 28.0, 158.0, 14.0)];
        valueLabel.font = [UIFont systemFontOfSize:10.0];
        valueLabel.textColor = UIColor.tertiaryLabelColor;
        valueLabel.textAlignment = NSTextAlignmentRight;
        valueLabel.text = DNYTSliderValueText(item, value);
        objc_setAssociatedObject(slider, DNYTItemAssociation, item, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(slider, DNYTValueLabelAssociation, valueLabel, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
        [accessory addSubview:slider];
        [accessory addSubview:valueLabel];
        cell.accessoryView = accessory;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"picker"]) {
        NSString *summary = DNYTPickerSummary(
            item[@"key"],
            item[@"titles"],
            item[@"values"],
            [item[@"default"] unsignedIntegerValue]
        );
        if ([item[@"subtitle"] length] == 0) {
            cell.detailTextLabel.text = summary;
            cell.detailTextLabel.textColor = DNYTAccentColor();
        } else {
            UILabel *value = [UILabel new];
            value.text = summary;
            value.font = [UIFont systemFontOfSize:15.0];
            value.textColor = DNYTAccentColor();
            value.textAlignment = NSTextAlignmentRight;
            [value sizeToFit];
            cell.accessoryView = value;
        }
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if ([type isEqualToString:@"input"]) {
        id stored = DNYTPreferenceObject(item[@"key"]);
        UILabel *value = [UILabel new];
        value.text = [stored isKindOfClass:NSString.class] && [stored length] != 0 ? stored : item[@"placeholder"];
        value.font = [UIFont systemFontOfSize:15.0];
        value.textColor = DNYTAccentColor();
        value.textAlignment = NSTextAlignmentRight;
        [value sizeToFit];
        if (CGRectGetWidth(value.frame) > 160.0) value.frame = CGRectMake(0.0, 0.0, 160.0, CGRectGetHeight(value.frame));
        value.lineBreakMode = NSLineBreakByTruncatingTail;
        cell.accessoryView = value;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if ([type isEqualToString:@"color"]) {
        NSString *stored = DNYTPreferenceObject(item[@"key"]);
        UIColor *color = DNYTColorFromHex(
            [stored isKindOfClass:NSString.class] ? stored : item[@"fallback"]);
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 28.0, 28.0)];
        dot.backgroundColor = color;
        dot.layer.cornerRadius = 14.0;
        dot.layer.borderWidth = 2.0;
        dot.layer.borderColor = UIColor.secondaryLabelColor.CGColor;
        cell.accessoryView = dot;
    } else if ([type isEqualToString:@"info"]) {
        DNYTInfoProvider provider = item[@"provider"];
        cell.detailTextLabel.text = provider != nil ? provider() : @"";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:@"text"]) {
        cell.textLabel.font = [UIFont systemFontOfSize:10.0];
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)segmentChanged:(UISegmentedControl *)sender {
    NSDictionary *item = objc_getAssociatedObject(sender, DNYTItemAssociation);
    NSArray *values = item[@"values"];
    if ((NSUInteger)sender.selectedSegmentIndex < values.count) {
        DNYTSetPreferenceObject(item[@"key"], values[(NSUInteger)sender.selectedSegmentIndex]);
        if (DNYTPreferenceNeedsRestart(item[@"key"])) {
            DNYTShowRestartNotice(self);
        }
    }
}

- (void)toggleChanged:(UISwitch *)sender {
    NSDictionary *item = objc_getAssociatedObject(sender, DNYTItemAssociation);
    NSString *key = item[@"key"];
    DNYTSetPreference(key, sender.isOn);
    if ([key isEqualToString:DNYTOLEDKey]) {
        DNYTApplyAppearance(self);
        self.tableView.backgroundColor = DNYTSettingsBackground();
        [self.tableView reloadData];
    }
    if ([key isEqualToString:DNYTSetupMoreKey]) {
        [self reloadSetupSections];
    }
    if (DNYTPreferenceNeedsRestart(key)) {
        DNYTShowRestartNotice(self);
    }
}

// More Options only adds or removes sections at the end, so the rows above
// stay put and the switch finishes its animation.
- (void)reloadSetupSections {
    NSDictionary *definition = DNYTSetupDefinition();
    const NSUInteger before = _sections.count;
    _allSections = [definition[@"sections"] copy];
    _sections = DNYTVisibleSections(_allSections);
    _sectionTitles = [DNYTLocalizedList(definition[@"headers"]) copy];
    const NSUInteger after = _sections.count;
    if (after > before) {
        [self.tableView insertSections:[NSIndexSet indexSetWithIndexesInRange:
                                           NSMakeRange(before, after - before)]
                      withRowAnimation:UITableViewRowAnimationFade];
    } else if (after < before) {
        [self.tableView deleteSections:[NSIndexSet indexSetWithIndexesInRange:
                                           NSMakeRange(after, before - after)]
                      withRowAnimation:UITableViewRowAnimationFade];
    }
    // On first launch the page is a sheet sized to its rows: measure them again.
    UISheetPresentationController *sheet = self.navigationController.sheetPresentationController;
    if (sheet == nil) return;
    [self.tableView layoutIfNeeded];
    [sheet animateChanges:^{
        if (@available(iOS 16.0, *)) {
            [sheet invalidateDetents];
            sheet.selectedDetentIdentifier = @"dnyt.setup";
        } else {
            sheet.selectedDetentIdentifier = after > before ?
                UISheetPresentationControllerDetentIdentifierLarge :
                UISheetPresentationControllerDetentIdentifierMedium;
        }
    }];
}

- (void)stepperChanged:(UIStepper *)sender {
    NSDictionary *item = objc_getAssociatedObject(sender, DNYTItemAssociation);
    UITableViewCell *cell = objc_getAssociatedObject(sender, DNYTValueLabelAssociation);
    DNYTSetPreferenceObject(item[@"key"], @(sender.value));
    cell.textLabel.text = DNYTStepperText(item, sender.value);
}

- (void)sliderStepped:(UIButton *)sender {
    UISlider *slider = objc_getAssociatedObject(sender, DNYTStepTargetAssociation);
    NSDictionary *item = objc_getAssociatedObject(slider, DNYTItemAssociation);
    if (slider == nil || item == nil) return;
    const double step = MAX(0.01, [item[@"step"] doubleValue]);
    const double lower = [item[@"minimum"] doubleValue];
    const double upper = [item[@"maximum"] doubleValue];
    double shifted = slider.value + step * (double)sender.tag;
    shifted = MIN(upper, MAX(lower, shifted));
    slider.value = (float)shifted;
    [self sliderChanged:slider];
}

- (void)sliderChanged:(UISlider *)sender {
    NSDictionary *item = objc_getAssociatedObject(sender, DNYTItemAssociation);
    UILabel *label = objc_getAssociatedObject(sender, DNYTValueLabelAssociation);
    double step = MAX(0.01, [item[@"step"] doubleValue]);
    double value = round(round(sender.value / step) * step * 100.0) / 100.0;
    DNYTSetPreferenceObject(item[@"key"], @(value));
    label.text = DNYTSliderValueText(item, value);
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = _sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *type = item[@"type"];
    UIViewController *controller = nil;
    if ([type isEqualToString:@"controller"]) {
        DNYTControllerBuilder builder = item[@"builder"];
        controller = builder();
    } else if ([type isEqualToString:@"picker"] && [item[@"key"] isEqualToString:DNYTAppIconKey]) {
        DNYTPresentAppIconMenu(self, ^{
            [self.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        });
    } else if ([type isEqualToString:@"picker"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        DNYTPresentChoiceMenu(self, cell, item[@"title"], item[@"titles"],
            item[@"values"], item[@"key"],
            [item[@"default"] unsignedIntegerValue], ^(__unused NSUInteger index) {
                NSString *key = item[@"key"];
                if ([key isEqualToString:@"DNYT.Preference.Gestures.BrightnessSide"] ||
                    [key isEqualToString:@"DNYT.Preference.Gestures.VolumeSide"]) {
                    [self.tableView reloadData];
                } else {
                    [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                          withRowAnimation:UITableViewRowAnimationNone];
                }
                if (DNYTPreferenceNeedsRestart(item[@"key"])) {
                    DNYTShowRestartNotice(self);
                }
            });
    } else if ([type isEqualToString:@"action"]) {
        DNYTAction action = item[@"action"];
        action(self);
    } else if ([type isEqualToString:@"input"]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:item[@"title"]
                                                                       message:item[@"subtitle"]
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            id stored = DNYTPreferenceObject(item[@"key"]);
            field.text = [stored isKindOfClass:NSString.class] ? stored : @"";
            field.placeholder = item[@"placeholder"];
            field.autocorrectionType = UITextAutocorrectionTypeNo;
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel")
                                                  style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *weakAlert = alert;
        [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Save") style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            NSString *text = [weakAlert.textFields.firstObject.text
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            DNYTSetPreferenceObject(item[@"key"], text ?: @"");
            [self.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    } else if ([type isEqualToString:@"color"]) {
        NSString *stored = DNYTPreferenceObject(item[@"key"]);
        UIColorPickerViewController *picker = [UIColorPickerViewController new];
        picker.title = item[@"title"];
        picker.supportsAlpha = NO;
        picker.selectedColor = DNYTColorFromHex(
            [stored isKindOfClass:NSString.class] ? stored : item[@"fallback"]);
        picker.delegate = self;
        _colorKey = [item[@"key"] copy];
        _colorPath = indexPath;
        [self presentViewController:picker animated:YES completion:nil];
    }
    if (controller != nil) {
        [self.navigationController pushViewController:controller animated:YES];
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (_pickerMode == 3) {
        if (_pendingBackupURL != nil) {
            NSNumber *size = nil;
            [_pendingBackupURL getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            [defaults setObject:NSDate.date forKey:DNYTLastBackupDateKey];
            [defaults setObject:size ?: @0 forKey:DNYTLastBackupSizeKey];
            [NSFileManager.defaultManager removeItemAtURL:_pendingBackupURL error:nil];
            [self.tableView reloadData];
        }
        _pendingBackupURL = nil;
        _pickerMode = 0;
        return;
    }
    if (urls.count == 0) return;
    NSMutableArray<NSURL *> *scoped = [NSMutableArray array];
    for (NSURL *URL in urls) {
        if ([URL startAccessingSecurityScopedResource]) [scoped addObject:URL];
    }
    if (_pickerMode == 1) {
        _restoreRunning = YES;
        [self setBackupProgressVisible:YES message:DNYTLocalized(@"Restoring Backup...")];
        [DNYTBackupManager restoreBackupFromURL:urls.firstObject
            completion:^(NSError *error) {
                for (NSURL *URL in scoped) [URL stopAccessingSecurityScopedResource];
                self->_restoreRunning = NO;
                [self setBackupProgressVisible:NO message:nil];
                [self showResult:error == nil ? DNYTLocalized(@"Backup Restored") : DNYTLocalized(@"Restore Failed")
                          message:error.localizedDescription];
            }];
        _pickerMode = 0;
        return;
    }
    NSString *category = _importCategory ?: DNYTLocalized(@"Video");
    [DNYTMediaImporter importURLs:urls category:category
        completion:^(NSUInteger count, NSError *error) {
            for (NSURL *URL in scoped) [URL stopAccessingSecurityScopedResource];
            NSString *message = error.localizedDescription ?: [NSString
                stringWithFormat:DNYTLocalized(@"%lu items added to %@."),
                (unsigned long)count, category];
            [self showResult:error == nil ? DNYTLocalized(@"Import Complete") : DNYTLocalized(@"Import Failed")
                      message:message];
        }];
}

- (void)colorPickerViewController:(UIColorPickerViewController *)viewController
                   didSelectColor:(UIColor *)color
                     continuously:(BOOL)continuously {
    (void)continuously;
    if (_colorKey.length == 0 || color == nil) return;
    DNYTSetPreferenceObject(_colorKey, DNYTHexFromColor(color));
    if (_colorPath != nil) {
        [self.tableView reloadRowsAtIndexPaths:@[_colorPath]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    if (_colorKey.length != 0) {
        DNYTSetPreferenceObject(_colorKey, DNYTHexFromColor(viewController.selectedColor));
        if (_colorPath != nil) {
            [self.tableView reloadRowsAtIndexPaths:@[_colorPath]
                                  withRowAnimation:UITableViewRowAnimationNone];
        }
    }
    _colorKey = nil;
    _colorPath = nil;
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    NSInteger mode = _pickerMode;
    _pickerMode = 0;
    if (mode == 3) {
        if (_pendingBackupURL != nil) {
            [NSFileManager.defaultManager removeItemAtURL:_pendingBackupURL error:nil];
        }
        _pendingBackupURL = nil;
        NSString *message = DNYTLocalized(@"The backup was not saved to the Files app.");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (!DNYTShowYouTubeDialog(DNYTLocalized(@"Backup Not Saved"), message)) {
                    DNYTShowNotice(DNYTLocalized(@"Warning: Backup was not saved to Files app."));
                }
            });
    }
}

- (void)setBackupProgressVisible:(BOOL)visible message:(NSString *)message {
    if (!visible) {
        UIView *overlay = _backupOverlay;
        _backupOverlay = nil;
        _backupOverlayLabel = nil;
        [UIView animateWithDuration:0.18 animations:^{
            overlay.alpha = 0.0;
        } completion:^(__unused BOOL finished) {
            [overlay removeFromSuperview];
        }];
        return;
    }
    if (_backupOverlay != nil) {
        _backupOverlayLabel.text = message.length == 0 ? DNYTLocalized(@"Please Wait...") : message;
        return;
    }
    UIView *host = self.navigationController.view ?: self.view;
    UIView *overlay = [UIView new];
    overlay.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.18];
    overlay.translatesAutoresizingMaskIntoConstraints = NO;
    overlay.alpha = 0.0;

    UIView *card = [UIView new];
    card.backgroundColor = DNYTInterfaceSurfaceColor(self.traitCollection);
    card.layer.cornerRadius = 12.0;
    card.layer.masksToBounds = YES;
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.color = UIColor.labelColor;
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [spinner startAnimating];

    UILabel *label = [UILabel new];
    label.text = message.length == 0 ? DNYTLocalized(@"Please Wait...") : message;
    label.textColor = UIColor.labelColor;
    label.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
    label.textAlignment = NSTextAlignmentCenter;
    label.translatesAutoresizingMaskIntoConstraints = NO;

    [card addSubview:spinner];
    [card addSubview:label];
    [overlay addSubview:card];
    [host addSubview:overlay];
    [NSLayoutConstraint activateConstraints:@[
        [overlay.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [overlay.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [overlay.topAnchor constraintEqualToAnchor:host.topAnchor],
        [overlay.bottomAnchor constraintEqualToAnchor:host.bottomAnchor],
        [card.centerXAnchor constraintEqualToAnchor:overlay.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:overlay.centerYAnchor],
        [card.widthAnchor constraintEqualToConstant:190.0],
        [card.heightAnchor constraintEqualToConstant:94.0],
        [spinner.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [spinner.topAnchor constraintEqualToAnchor:card.topAnchor constant:17.0],
        [label.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12.0],
        [label.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12.0],
        [label.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-17.0]
    ]];
    _backupOverlay = overlay;
    _backupOverlayLabel = label;
    [UIView animateWithDuration:0.18 animations:^{ overlay.alpha = 1.0; }];
}

- (void)performBackupIncludingDownloads:(BOOL)includeDownloads {
    if (_backupRunning) return;
    _backupRunning = YES;
    [self setBackupProgressVisible:YES message:DNYTLocalized(@"Preparing Backup...")];
    __weak DNYTOptionsController *weakSelf = self;
    [DNYTBackupManager createBackupIncludingDownloads:includeDownloads completion:^(NSURL *URL, NSError *error) {
        DNYTOptionsController *controller = weakSelf;
        if (controller == nil) return;
        controller->_backupRunning = NO;
        [controller setBackupProgressVisible:NO message:nil];
        if (URL == nil || error != nil) {
            NSString *message = error.localizedDescription ?: DNYTLocalized(@"The backup could not be created.");
            if (!DNYTShowYouTubeDialog(DNYTLocalized(@"Backup Failed"), message)) {
                [controller showResult:DNYTLocalized(@"Backup Failed") message:message];
            }
            return;
        }
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
            initForExportingURLs:@[URL] asCopy:YES];
        controller->_pickerMode = 3;
        controller->_pendingBackupURL = URL;
        picker.delegate = controller;
        [controller presentViewController:picker animated:YES completion:nil];
    }];
}

- (void)beginBackup {
    if (_backupRunning) return;
    __weak DNYTOptionsController *weakSelf = self;
    DNYTPresentChoiceMenu(self, self.view, DNYTLocalized(@"Create Backup"),
        @[DNYTLocalized(@"Everything"), DNYTLocalized(@"Settings Only")],
        @[@"Everything", @"Settings"],
        @"DNYTBackupType", 0, ^(NSUInteger index) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf performBackupIncludingDownloads:index == 0];
            });
        });
}

- (void)beginRestore {
    if (_restoreRunning) return;
    _pickerMode = 1;
    UTType *zip = [UTType typeWithFilenameExtension:@"zip"] ?: UTTypeData;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[zip] asCopy:YES];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)beginImportForCategory:(NSString *)category {
    _pickerMode = 2;
    _importCategory = [category copy];
    NSMutableArray<UTType *> *types = [NSMutableArray arrayWithObjects:
        UTTypeMovie, UTTypeAudio, UTTypeImage, nil];
    UTType *srt = [UTType typeWithFilenameExtension:@"srt"];
    UTType *vtt = [UTType typeWithFilenameExtension:@"vtt"];
    if (srt != nil) [types addObject:srt];
    if (vtt != nil) [types addObject:vtt];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)chooseImportCategory {
    DNYTPresentChoiceMenu(self, self.view, DNYTLocalized(@"Import Media"),
        @[DNYTLocalized(@"Video"), DNYTLocalized(@"Audio"), DNYTLocalized(@"Shorts")],
        @[@"Video", @"Audio", @"Shorts"],
        @"DNYTImportMediaType", 0, ^(NSUInteger index) {
            NSArray *categories = @[@"Video", @"Audio", @"Shorts"];
            [self beginImportForCategory:categories[index]];
        });
}

- (void)showResult:(NSString *)title message:(NSString *)message {
    NSString *notice = message.length != 0
        ? [NSString stringWithFormat:@"%@\n%@", title, message] : title;
    DNYTShowNotice(notice);
}

- (void)replaceSections:(NSArray<NSArray<NSDictionary *> *> *)sections
          sectionTitles:(NSArray<NSString *> *)sectionTitles {
    _allSections = [sections copy];
    _sections = DNYTVisibleSections(_allSections);
    _sectionTitles = [sectionTitles copy];
    [self.tableView reloadData];
}

@end

UIViewController *DNYTMakeSettingsResultsController(
        NSArray<NSArray<NSDictionary *> *> *sections,
        NSArray<NSString *> *sectionTitles) {
    return [[DNYTOptionsController alloc] initWithTitle:@""
                                                 sections:sections
                                            sectionTitles:sectionTitles];
}

void DNYTUpdateSettingsResultsController(UIViewController *controller,
        NSArray<NSArray<NSDictionary *> *> *sections,
        NSArray<NSString *> *sectionTitles) {
    if (![controller isKindOfClass:DNYTOptionsController.class]) return;
    [(DNYTOptionsController *)controller replaceSections:sections
                                            sectionTitles:sectionTitles];
}

static DNYTOptionsController *DNYTPage(NSString *title,
                                           NSArray *sections,
                                           NSArray *sectionTitles) {
    return [[DNYTOptionsController alloc] initWithTitle:DNYTLocalized(title)
                                                 sections:sections
                                           sectionTitles:DNYTLocalizedList(sectionTitles)];
}

static NSArray<NSString *> *DNYTQualityTitles(void) {
    return @[DNYTLocalized(@"Auto"), @"2160p60", @"2160p", @"1440p60", @"1440p", @"1080p60",
             @"1080p", @"720p60", @"720p", @"480p", @"360p", @"240p", @"144p"];
}

static NSArray *DNYTQualityValues(void) {
    return @[@0, @1, @2, @3, @4, @5, @6, @7, @8, @9, @10, @11, @12];
}

static NSArray *DNYTFilterDeviceRows(NSArray *sections) {
    NSMutableSet<NSString *> *hiddenKeys = [NSMutableSet set];
    if (!DUOIsDuo()) {
        [hiddenKeys addObjectsFromArray:@[
            @"DNYT.Preference.Tabs.DuoNativeBar",
            @"DNYT.Preference.Player.DuoDeskSplit",
            @"DNYT.Preference.Player.DuoStatusBarHidden",
            @"DNYT.Preference.Player.AutoFullscreenDuoOpenOnly",
            @"DNYT.Preference.Player.FullscreenOnUnfold",
            @"DNYT.Preference.Player.DuoAvoidCameraHole"
        ]];
    }
    if (UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPhone) {
        [hiddenKeys addObject:DNYTFullscreenOrientationKey];
        [hiddenKeys addObject:@"DNYT.Preference.Player.PortraitFullscreen"];
        [hiddenKeys addObject:@"DNYT.Preference.Player.NotchSafeVideo"];
    }
    if (hiddenKeys.count == 0) return sections;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:sections.count];
    for (id section in sections) {
        if (![section isKindOfClass:NSArray.class]) {
            [filtered addObject:section];
            continue;
        }
        NSMutableArray *rows = [NSMutableArray array];
        for (id row in (NSArray *)section) {
            if ([row isKindOfClass:NSDictionary.class] &&
                [hiddenKeys containsObject:((NSDictionary *)row)[@"key"] ?: @""]) {
                continue;
            }
            [rows addObject:row];
        }
        [filtered addObject:rows];
    }
    return filtered;
}

static NSDictionary *DNYTPageDefinition(NSString *pageID,
                                          NSString *title,
                                          NSArray *sections,
                                          NSArray *headers) {
    sections = DNYTFilterDeviceRows(sections);
    return @{
        @"id": pageID,
        @"title": title,
        @"sections": sections,
        @"headers": headers
    };
}

static DNYTOptionsController *DNYTPageFromDefinition(NSDictionary *definition) {
    return DNYTPage(definition[@"title"],
                      definition[@"sections"],
                      definition[@"headers"]);
}

void DNYTStartupDestinations(NSArray<NSString *> * _Nullable * _Nullable outTitles,
                               NSArray<NSString *> * _Nullable * _Nullable outValues) {
    NSArray<NSArray<NSString *> *> *destinations = @[
        @[@"", DNYTLocalized(@"Default"), @""],
        @[@"home", DNYTLocalized(@"Home"), @"DNYT.Preference.Tabs.Hidden.Home"],
        @[@"explore", DNYTLocalized(@"Explore"), @""],
        @[@"subscriptions", DNYTLocalized(@"Subscriptions"), @"DNYT.Preference.Tabs.Hidden.Subscriptions"],
        @[@"shorts", DNYTLocalized(@"Shorts"), @"DNYT.Preference.Tabs.Hidden.Shorts"],
        @[@"library", DNYTLocalized(@"You"), @"DNYT.Preference.Tabs.Hidden.Library"],
        @[@"dnyt", @"DNYT", @"DNYT.Preference.Tabs.Hidden.DNYTTab"],
        @[@"create", DNYTLocalized(@"Create"), @"DNYT.Preference.Tabs.Hidden.Create"],
        @[@"music", DNYTLocalized(@"Music"), @"DNYT.Preference.Tabs.Hidden.Music"],
        @[@"live", DNYTLocalized(@"Live"), @"DNYT.Preference.Tabs.Hidden.Live"],
        @[@"gaming", DNYTLocalized(@"Gaming"), @"DNYT.Preference.Tabs.Hidden.Gaming"],
        @[@"news", DNYTLocalized(@"News"), @"DNYT.Preference.Tabs.Hidden.News"],
        @[@"posts", DNYTLocalized(@"Posts"), @"DNYT.Preference.Tabs.Hidden.Posts"],
        @[@"sports", DNYTLocalized(@"Sports"), @"DNYT.Preference.Tabs.Hidden.Sports"],
        @[@"learning", DNYTLocalized(@"Learning"), @"DNYT.Preference.Tabs.Hidden.Learning"],
        @[@"fashion", DNYTLocalized(@"Fashion"), @"DNYT.Preference.Tabs.Hidden.Fashion"],
        @[@"playlists", DNYTLocalized(@"Playlists"), @"DNYT.Preference.Tabs.Hidden.Playlists"],
        @[@"history", DNYTLocalized(@"History"), @"DNYT.Preference.Tabs.Hidden.History"],
        @[@"notifications", DNYTLocalized(@"Notifs"), @"DNYT.Preference.Tabs.Hidden.Notifs"],
        @[@"watchlater", DNYTLocalized(@"WLater"), @"DNYT.Preference.Tabs.Hidden.WatchLater"],
        @[@"customplaylist", DNYTLocalized(@"Playlist"), @"DNYT.Preference.Tabs.Hidden.CustomPlaylist"],
        @[@"movies", DNYTLocalized(@"Movies"), @"DNYT.Preference.Tabs.Hidden.Movies"],
        @[@"courses", DNYTLocalized(@"Courses"), @"DNYT.Preference.Tabs.Hidden.Courses"],
        @[@"playables", DNYTLocalized(@"Playables"), @"DNYT.Preference.Tabs.Hidden.Playables"],
        @[@"hype", DNYTLocalized(@"Charts"), @"DNYT.Preference.Tabs.Hidden.Hype"]
    ];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *selected = [defaults stringForKey:@"DNYT.Preference.Tabs.Startup"];
    NSArray<NSString *> *known = [defaults arrayForKey:@"DNYT.Preference.Tabs.Known"];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSArray<NSString *> *entry in destinations) {
        NSString *token = entry[0];
        NSString *hideKey = entry[2];
        BOOL hidden = hideKey.length != 0 && [defaults boolForKey:hideKey];
        NSString *canonical =
            [token isEqualToString:@"library"] ? @"you" : token;
        if (token.length != 0 && known.count != 0 &&
            ![known containsObject:canonical] && ![token isEqualToString:selected]) {
            continue;
        }
        if (hidden && ![token isEqualToString:selected]) continue;
        [titles addObject:entry[1]];
        [values addObject:token];
    }
    if (outTitles != NULL) *outTitles = titles;
    if (outValues != NULL) *outValues = values;
}

UIViewController *DNYTMakeStartupPickerController(void) {
    NSArray<NSString *> *titles = nil;
    NSArray<NSString *> *values = nil;
    DNYTStartupDestinations(&titles, &values);
    return [[DNYTPickerController alloc]
        initWithTitle:DNYTLocalized(@"Startup Page")
                   key:@"DNYT.Preference.Tabs.Startup"
                titles:titles
                values:values
          defaultIndex:0];
}

UIViewController *DNYTMakeWiFiQualityController(void) {
    return [[DNYTPickerController alloc] initWithTitle:DNYTLocalized(@"Wi-Fi Quality")
                                                    key:@"DNYT.Preference.Playback.WiFiQuality"
                                                 titles:DNYTQualityTitles()
                                                 values:DNYTQualityValues()
                                           defaultIndex:0];
}

UIViewController *DNYTMakeCellularQualityController(void) {
    return [[DNYTPickerController alloc] initWithTitle:DNYTLocalized(@"Cellular Quality")
                                                    key:@"DNYT.Preference.Playback.CellularQuality"
                                                 titles:DNYTQualityTitles()
                                                 values:DNYTQualityValues()
                                           defaultIndex:0];
}

// Channels whitelisted from the SponsorBlock player menu. Swipe to remove.
@interface DNYTSponsorWhitelistController : UITableViewController
@end

@implementation DNYTSponsorWhitelistController {
    NSMutableArray<NSString *> *_handles;
}

static NSString * const DNYTSponsorWhitelistListKey = @"DNYT.Preference.SponsorBlock.Whitelist";

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self != nil) self.title = DNYTLocalized(@"Whitelisted Channels");
    return self;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (DNYTOwnsNavigationController(self.navigationController)) {
        [self.navigationController setNavigationBarHidden:NO animated:NO];
    }
    DNYTApplyAppearance(self);
    self.tableView.backgroundColor = DNYTSettingsBackground();
    NSArray *stored = [NSUserDefaults.standardUserDefaults arrayForKey:DNYTSponsorWhitelistListKey];
    _handles = [NSMutableArray array];
    for (id handle in stored) {
        if ([handle isKindOfClass:NSString.class]) [_handles addObject:handle];
    }
    [_handles sortUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
    [self.tableView reloadData];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return (NSInteger)MAX(_handles.count, 1);
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    return _handles.count == 0
        ? DNYTLocalized(@"Whitelist a channel from the shield button in the player.")
        : DNYTLocalized(@"Swipe left to remove a channel.");
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"DNYTWhitelistCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier]
        ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    cell.backgroundColor = DNYTSettingsCellBackground();
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    if (_handles.count == 0) {
        cell.textLabel.text = DNYTLocalized(@"No channels");
        cell.textLabel.textColor = UIColor.secondaryLabelColor;
    } else {
        cell.textLabel.text = _handles[(NSUInteger)indexPath.row];
        cell.textLabel.textColor = UIColor.labelColor;
    }
    return cell;
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    (void)indexPath;
    return _handles.count != 0;
}

- (void)tableView:(UITableView *)tableView
    commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
     forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete || _handles.count == 0) return;
    [_handles removeObjectAtIndex:(NSUInteger)indexPath.row];
    [NSUserDefaults.standardUserDefaults setObject:[_handles copy] forKey:DNYTSponsorWhitelistListKey];
    if (_handles.count == 0) {
        [tableView reloadData];
    } else {
        [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

@end

NSString *DNYTSponsorUserID(void);

// The private SponsorBlock ID: keep it secret, it signs your votes.
static void DNYTEditSponsorUserID(UIViewController *controller) {
    NSString *const key = @"DNYT.SponsorBlock.UserID";
    NSString *current = DNYTSponsorUserID();
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:DNYTLocalized(@"User ID")
        message:DNYTLocalized(@"Keep this private. Paste another ID to use it here.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = current;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Copy") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        UIPasteboard.generalPasteboard.string = weakAlert.textFields.firstObject.text ?: current;
        DNYTShowNotice(DNYTLocalized(@"Copied"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Save") style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        NSString *value = [weakAlert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        // SponsorBlock wants private IDs of at least 30 characters.
        if (value.length < 30) {
            DNYTShowNotice(DNYTLocalized(@"The ID needs at least 30 characters."));
            return;
        }
        [NSUserDefaults.standardUserDefaults setObject:value forKey:key];
        DNYTShowNotice(DNYTLocalized(@"Saved"));
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [controller presentViewController:alert animated:YES completion:nil];
}

static NSDictionary *DNYTSponsorBlockDefinition(void) {
    NSMutableArray *sections = [NSMutableArray arrayWithObject:@[
        DNYTToggleDetail(@"SponsorBlock",
                           @"Skip or mark video segments. Set each category below.",
                           DNYTSponsorBlockKey),
        DNYTToggleDetail(@"Player Button",
                           @"Adds a shield to the player to whitelist channels, vote on segments and submit new ones.",
                           @"DNYT.Preference.SponsorBlock.OverlayButton"),
        DNYTPickerDetail(@"Skip Notice", @"Shown after a segment is skipped.",
                     @"DNYT.Preference.SponsorBlock.NotificationMode",
                     @[@"With Unskip", @"Text Only", @"Off"],
                     @[@0, @1, @2], 0),
        DNYTToggleDetail(@"Skip Sound", @"Play a sound and vibrate when a segment is skipped.",
                           @"DNYT.Preference.SponsorBlock.AudioFeedback"),
        DNYTSlider(@"Notice Duration", @"DNYT.Preference.SponsorBlock.SkipAlertSeconds",
                     1.0, 10.0, 1.0, 4.0),
        DNYTSlider(@"Unskip Duration", @"DNYT.Preference.SponsorBlock.UnskipAlertSeconds",
                     1.0, 10.0, 1.0, 4.0),
        DNYTSlider(@"Minimum Segment Length", @"DNYT.Preference.SponsorBlock.MinimumSeconds",
                     0.0, 20.0, 1.0, 0.0),
        DNYTToggleDetail(@"Duration Without Segments",
                           @"Show how long the video is once skipped segments are taken out.",
                           @"DNYT.Preference.SponsorBlock.ShowDuration"),
        DNYTToggleDetail(@"Full Video Label",
                           @"Tell you when the whole video is one category, like an ad.",
                           @"DNYT.Preference.SponsorBlock.FullVideoLabel"),
        DNYTToggleDetail(@"Private Lookups",
                           @"Find segments without sending SponsorBlock the exact video (K-anonymity).",
                           @"DNYT.Preference.SponsorBlock.PrivateLookups"),
        DNYTActionDetail(@"User ID", @"See, copy or replace the private ID used to vote and submit.",
                           ^(UIViewController *controller) {
            DNYTEditSponsorUserID(controller);
        }),
        DNYTActionDetail(@"Whitelisted Channels", @"Channels where segments aren't skipped.",
                           ^(UIViewController *controller) {
            [controller.navigationController pushViewController:[DNYTSponsorWhitelistController new]
                                                       animated:YES];
        })
    ]];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithObject:DNYTLocalized(@"MAIN")];

    [sections addObject:@[
        DNYTToggleDetail(@"DeArrow Thumbnails",
                           @"Replace clickbait thumbnails with community-picked "
                            "frames from DeArrow. Videos without a submission are "
                            "left untouched.",
                           DNYTDeArrowThumbModeKey),
        DNYTToggleDetail(@"DeArrow Titles",
                           @"Replace clickbait titles with community-written ones "
                            "from DeArrow. Videos without a submission keep their "
                            "original title.",
                           DNYTDeArrowTitlesKey),
        DNYTPickerDetail(@"Still Frame Thumbnails",
                           @"Show a frame from the video instead of the thumbnail.",
                           DNYTStillFramesKey,
                           @[@"Off", @"Start", @"Middle", @"End"],
                           @[@0, @1, @2, @3], 0)
    ]];
    [titles addObject:DNYTLocalized(@"DEARROW")];

    for (NSDictionary<NSString *, NSString *> *definition in
         DNYTSponsorCategoryDefinitions()) {
        NSString *category = definition[@"id"];
        BOOL highlight = [category isEqualToString:@"poi_highlight"];
        [sections addObject:@[
            highlight
                ? DNYTPicker(@"Behavior", DNYTSponsorBehaviorKey(category),
                               @[@"Show Marker", @"Disabled"], @[@3, @2], 1, @"", @"")
                : DNYTPicker(@"Behavior", DNYTSponsorBehaviorKey(category),
                               @[@"Auto-skip", @"Ask", @"Mute", @"Show Marker", @"Disabled"],
                               @[@0, @1, @4, @3, @2],
                               [category isEqualToString:@"sponsor"] ? 0 : 3,
                               @"", @""),
            DNYTColor(@"Segment Color", DNYTSponsorColorKey(category),
                        definition[@"color"])
        ]];
        [titles addObject:DNYTLocalized([definition[@"title"] uppercaseString])];
    }
    return DNYTPageDefinition(@"sponsorblock", @"SponsorBlock", sections, titles);
}

// Every language by its own name, so the list needs no translations.
static NSString *DNYTAudioLanguageName(NSString *code) {
    NSString *base = [code componentsSeparatedByString:@"-"].firstObject;
    NSLocale *locale = [NSLocale localeWithLocaleIdentifier:base];
    NSString *name = [locale localizedStringForLanguageCode:base];
    if (name.length == 0) return code;
    return [[[name substringToIndex:1] uppercaseStringWithLocale:locale]
        stringByAppendingString:[name substringFromIndex:1]];
}

static NSDictionary *DNYTAudioLanguagePicker(void) {
    NSArray<NSString *> *codes = @[@"en", @"es", @"pt", @"fr", @"de", @"it", @"nl", @"pl", @"tr", @"ru", @"uk",
        @"ar", @"hi", @"id", @"vi", @"th", @"ja", @"ko", @"zh", @"bn", @"bg", @"cs", @"da", @"el", @"et", @"fa",
        @"fi", @"fil", @"gu", @"he", @"hr", @"hu", @"kk", @"kn", @"lt", @"lv", @"ml", @"mr", @"ms", @"no", @"pa",
        @"ro", @"sk", @"sl", @"sr", @"sv", @"sw", @"ta", @"te", @"ur"];
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"%@ (%@)",
        DNYTLocalized(@"Default"), DNYTAudioLanguageName(DNYTYouTubeRequestLanguage())]];
    for (NSString *code in codes) [titles addObject:DNYTAudioLanguageName(code)];
    NSMutableDictionary *item = [DNYTPicker(@"Track Language", @"DNYT.Preference.Playback.AudioLanguage", @[],
        [@[@""] arrayByAddingObjectsFromArray:codes], 0, @"", @"") mutableCopy];
    item[@"titles"] = titles;
    // Only for "Choose Language".
    item[@"showWhen"] = @{@"DNYT.Preference.Playback.AudioTrack": @2};
    return item;
}

static NSDictionary *DNYTPlayerDefinition(void) {
    return DNYTPageDefinition(@"player", @"Player", @[
        @[
            @{@"type": @"layout", @"title": DNYTLocalized(@"Button Layout"), @"en": @"Button Layout", @"subtitle": @""},
            DNYTToggleDetail(@"PiP Button", @"Add a button that opens the video in picture in picture.", DNYTPiPKey),
            DNYTToggleDetail(@"Captions in PiP", @"Show captions in picture in picture when they're on.", @"DNYT.Preference.Player.PiPCaptions"),
            DNYTToggleDetail(@"PiP Only With Button", @"PiP never opens on its own when you close a video or leave the app, only with the PiP button.", DNYTPiPButtonOnlyKey),
            DNYTToggleDetail(@"iPhone Duo Laptop Layout", @"Half open like a laptop, full-screen video plays above the crease with the controls below.", @"DNYT.Preference.Player.DuoDeskSplit"),
            DNYTToggleDetail(@"iPhone Duo Laptop OLED Black", @"No glass or reflection under the video, just black with buttons.", @"DNYT.Preference.Player.DuoDeskPlain"),
            DNYTToggleDetail(@"iPhone Duo Status Bar Over Video", @"Hide the clock and status icons while the watch page's video is under them.", @"DNYT.Preference.Player.DuoStatusBarHidden"),
            DNYTToggle(@"Loop Button", DNYTLoopKey, @"", @""),
            DNYTToggleDetail(@"Quality Button", @"Add a button that opens the quality menu.", @"DNYT.Preference.Player.QualityButton"),
            DNYTToggleDetail(@"Mute Button", @"Add a button that mutes the video.", @"DNYT.Preference.Player.MuteButton"),
            DNYTToggleDetail(@"Share Button", @"Add a button that opens the share sheet.", @"DNYT.Preference.Player.ShareButton"),
            DNYTToggleDetail(@"Copy Link Button", @"Add a button that copies a link at the current time.",
                               @"DNYT.Preference.Player.CopyLinkButton"),
            DNYTPicker(@"Quality Button Style", @"DNYT.Preference.Player.QualityButtonStyle",
                         @[@"Standard", @"Compact"], @[@0, @1], 0, @"", @""),
            DNYTToggle(@"Sleep Timer Button", DNYTSleepTimerKey, @"", @""),
            DNYTToggle(@"Speed Button", DNYTSpeedKey, @"", @""),
            DNYTPickerDetail(@"Speed Button Style",
                @"Speed Menu shows the current speed and opens YouTube's speed menu with speeds up to 5x.",
                @"DNYT.Preference.Player.SpeedButtonStyle",
                @[@"− / +", @"Speed Menu"], @[@0, @1], 1)
        ],
        @[
            DNYTPicker(@"Default Playback Speed",
                         @"DNYT.Preference.Player.StartRate",
                         @[@"Follow YouTube", @"Match last used", @"Custom"],
                         @[@0, @(-1), @(-2)], 0, @"", @""),
            DNYTStackedSlider(@"Custom speed",
                                @"DNYT.Preference.Player.CustomRate",
                                0.25, 5.0, 0.05, 1.0, @"speed"),
            DNYTToggleDetail(@"Custom Hold Speed",
                               @"Change the speed used when you hold to speed up. "
                               @"Restart YouTube after changing.",
                               @"DNYT.Preference.Player.HoldSpeedEnabled"),
            DNYTStackedSlider(@"Hold speed",
                                @"DNYT.Preference.Player.HoldSpeedRate",
                                0.25, 5.0, 0.25, 2.0, @"speed"),
            DNYTToggleDetail(@"Swipe to Change Speed",
                               @"While holding, swipe up or down to change the speed.",
                               @"DNYT.Preference.Player.HoldSpeedSwipe")
        ],
        @[
            DNYTToggleDetail(@"Background Audio",
                               @"Keep playing when you leave the app or lock the screen.",
                               DNYTBackgroundPlaybackKey),
            DNYTPicker(@"Audio Track", @"DNYT.Preference.Playback.AudioTrack",
                         @[@"Default", @"Original Audio", @"Choose Language"], @[@0, @1, @2], 0, @"", @""),
            DNYTAudioLanguagePicker(),
            DNYTToggleDetail(@"Skip Auto-Dubs",
                               @"Plays the original audio instead of YouTube's automatic dub. Dubs from the channel stay.",
                               @"DNYT.Preference.Playback.AutoDubsSkipped"),
            DNYTToggleDetail(@"Lock Hold Speed", @"The hold speed stays after you let go.",
                               @"DNYT.Preference.Player.HoldSpeedLock"),
            DNYTToggleDetail(@"Turn Off Hold to Speed Up", @"Holding the video does nothing.",
                               @"DNYT.Preference.Player.HoldSpeedOff"),
            DNYTToggleDetail(@"Disable PiP for Miniplayer",
                               @"Don't open picture in picture when you leave the app from the miniplayer.",
                               @"DNYT.Preference.Playback.MiniplayerPiPDisabled"),
            DNYTToggleDetail(@"Stop Autoplay Next",
                               @"Do not roll into the next video when one ends.",
                               @"DNYT.Preference.Playback.AutoplayDisabled"),
            DNYTToggleDetail(@"Open Videos Paused",
                               @"Videos load without starting playback.",
                               @"DNYT.Preference.Playback.OpenPaused"),
            DNYTToggleDetail(@"Keep Playing",
                               @"Don't stop to ask if you're still watching.",
                               @"DNYT.Preference.Playback.YouThereDisabled"),
            DNYTToggleDetail(@"Bypass Premium Device Limit",
                               @"Stop YouTube counting this device toward your plan's stream limit.",
                               @"DNYT.Preference.Playback.BlockHeartbeat"),
            DNYTToggleDetail(@"Auto Fullscreen",
                               @"Videos open in fullscreen.",
                               @"DNYT.Preference.Player.AutoFullscreen"),
            DNYTToggleDetail(@"Auto Fullscreen Only When Open",
                               @"On the iPhone Duo, keep videos upright while it's closed.",
                               @"DNYT.Preference.Player.AutoFullscreenDuoOpenOnly"),
            DNYTToggleDetail(@"Fullscreen When Unfolded",
                               @"On the iPhone Duo, go fullscreen when it's opened.",
                               @"DNYT.Preference.Player.FullscreenOnUnfold"),
            DNYTToggleDetail(@"Portrait Fullscreen",
                               @"Swipe up on the player to go fullscreen without rotating.",
                               @"DNYT.Preference.Player.PortraitFullscreen"),
            DNYTPickerDetail(@"Charging Port in Fullscreen",
                               @"Keep landscape fullscreen on one side.",
                               DNYTFullscreenOrientationKey,
                               @[@"Off", @"Left", @"Right"],
                               @[@(DNYTFullscreenOrientationNeither), @(DNYTFullscreenOrientationLeft),
                                 @(DNYTFullscreenOrientationRight)], 0),
            DNYTToggleDetail(@"Avoid Notch Cutoff",
                               @"Don't let the notch or Dynamic Island cover wide videos in fullscreen.",
                               @"DNYT.Preference.Player.NotchSafeVideo"),
            DNYTToggleDetail(@"Avoid Camera Hole",
                               @"Move fullscreen video out from under the camera.",
                               @"DNYT.Preference.Player.DuoAvoidCameraHole"),
            DNYTToggleDetail(@"Disable Ambient Mode",
                               @"Remove the colored glow around videos.",
                               @"DNYT.Preference.Player.AmbientDisabled"),
            DNYTToggleDetail(@"Exit Fullscreen at End",
                               @"Leave fullscreen when a video ends.",
                               @"DNYT.Preference.Player.ExitFullscreenAtEnd"),
            DNYTToggleDetail(@"Local Queue",
                               @"Play next and play last without Premium.",
                               @"DNYT.Preference.Playback.LocalQueue"),
            DNYTToggleDetail(@"Remove Watched from Queue",
                               @"Videos leave the queue once they finish.",
                               @"DNYT.Preference.Playback.QueueRemoveWatched"),
            DNYTToggleDetail(@"Only Add Queued Videos",
                               @"Videos you open while a queue is going don't join it.",
                               @"DNYT.Preference.Playback.QueueExplicitOnly"),
            DNYTPickerDetail(@"Lock Screen Skip",
                @"Replace next and previous on the lock screen and in Control Center with skip buttons.",
                @"DNYT.Preference.Playback.RemoteSkip",
                @[@"Off", @"10 seconds", @"15 seconds", @"30 seconds"], @[@0, @10, @15, @30], 0),
            DNYTToggleDetail(@"Disable Lock Screen Scrubbing",
                               @"Stops the progress bar on the lock screen and in Control Center from seeking.",
                               @"DNYT.Preference.Playback.NowPlayingScrubDisabled"),
            DNYTToggle(@"Remove Ads", DNYTNoAdsKey, @"", @""),
            DNYTPickerDetail(@"Playback Fix",
                @"Try this if videos won't load or keep buffering. Restart YouTube after changing.",
                @"DNYT.Preference.Playback.FixMode",
                @[@"Off", @"Reload", @"HLS Streams", @"TV Streams"],
                @[@0, @1, @2, @3], (NSUInteger)DNYTPlaybackFixMode())
        ],
        @[
            DNYTToggleDetail(@"Keep Controls Visible", @"Player controls never fade out.",
                               @"DNYT.Preference.Overlay.AlwaysShowControls"),
            DNYTToggle(@"Keep Play Button Visible", @"DNYT.Preference.Overlay.AlwaysShowPlayPause", @"", @""),
            DNYTToggle(@"Keep Progress Bar Visible", @"DNYT.Preference.Overlay.ProgressAlwaysVisible", @"", @""),
            DNYTToggleDetail(@"Show End Time", @"Show when the video will end next to its length.",
                               @"DNYT.Preference.Overlay.EndTimeShown"),
            DNYTToggle(@"24-Hour End Time", @"DNYT.Preference.Overlay.EndTime24Hour", @"", @""),
            DNYTPicker(@"Time Left", @"DNYT.Preference.Overlay.TimeLeft",
                         @[@"Tap to Switch", @"Always", @"Never"], @[@0, @1, @2], 0, @"", @""),
            DNYTToggleDetail(@"Turn Off Chapter Snapping", @"Seeking doesn't jump to the start of a chapter.",
                               @"DNYT.Preference.Player.ChapterSnapDisabled"),
            DNYTToggleDetail(@"Remove Player Dimming",
                               @"Stop the video from darkening when the controls show.",
                               @"DNYT.Preference.Overlay.DimmingRemoved"),
            DNYTToggle(@"Show Status Bar in Fullscreen", @"DNYT.Preference.Overlay.StatusBarVisible", @"", @""),
            DNYTToggle(@"Remove Fullscreen Title", @"DNYT.Preference.Player.FullscreenTitleHidden", @"", @""),
            DNYTPickerDetail(@"Video Zoom",
                @"Stop pinch zoom at fill, zoom past YouTube's 8x limit, or turn it off.",
                @"DNYT.Preference.Playback.VideoZoom",
                @[@"Original", @"Cap to Fill", @"Unlimited", @"Off"],
                @[@0, @1, @2, @3], 0)
        ],
        @[
            DNYTPickerDetail(@"Previous/Next Skip",
                @"Previous and next skip back and forward in the video instead.",
                @"DNYT.Preference.Overlay.PreviousNextSeek",
                @[@"Off", @"5 seconds", @"10 seconds", @"15 seconds", @"30 seconds"], @[@0, @5, @10, @15, @30], 0),
            DNYTToggleDetail(@"Disable Previous/Next", @"Grey out previous and next so they can't be tapped.",
                               @"DNYT.Preference.Overlay.PreviousNextDisabled"),
            DNYTToggle(@"Smaller Previous/Next", @"DNYT.Preference.Overlay.CompactPreviousNext", @"", @""),
            DNYTToggle(@"Remove Previous/Next", @"DNYT.Preference.Overlay.PreviousNextHidden", @"", @"")
        ],
        @[
            DNYTToggle(@"Remove Play Button", @"DNYT.Preference.Overlay.PlayPauseHidden", @"", @""),
            DNYTToggle(@"Remove Settings Button", @"DNYT.Preference.Overlay.MoreButtonHidden", @"", @""),
            DNYTToggle(@"Remove Captions Button", @"DNYT.Preference.Overlay.CaptionsButtonHidden", @"", @""),
            DNYTToggle(@"Remove Cast Button", @"DNYT.Preference.Overlay.CastHidden", @"", @""),
            DNYTToggle(@"Remove Autoplay Switch", @"DNYT.Preference.Overlay.AutoplayHidden", @"", @""),
            DNYTToggle(@"Remove Info Cards", @"DNYT.Preference.Overlay.InfoCardsHidden", @"", @""),
            DNYTToggle(@"Remove Channel Watermark", @"DNYT.Preference.Overlay.WatermarkHidden", @"", @""),
            DNYTToggle(@"Remove End Screen", @"DNYT.Preference.Overlay.EndScreenHidden", @"", @""),
            DNYTToggleDetail(@"Remove Autoplay Prompt",
                               @"Hides the Suggested video and Suggested music prompts at the end of a video.",
                               @"DNYT.Preference.Overlay.AutoplayPromptHidden"),
            DNYTToggle(@"Remove Quick Actions", @"DNYT.Preference.Overlay.QuickActionsHidden", @"", @""),
            DNYTToggle(@"Remove Continue Watching", @"DNYT.Preference.Overlay.ContinueWatchingDisabled", @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Remove Fullscreen Actions",
                               @"Hide the whole row under the progress bar in fullscreen.",
                               @"DNYT.Preference.Overlay.FullscreenActionsHidden"),
            DNYTToggleDetail(@"Remove More Videos",
                               @"Hide the More videos button and the swipe up that opens it.",
                               @"DNYT.Preference.Overlay.MoreVideosHidden"),
            DNYTToggle(@"Remove Like", @"DNYT.Preference.Fullscreen.LikeHidden", @"", @""),
            DNYTToggle(@"Remove Dislike", @"DNYT.Preference.Fullscreen.DislikeHidden", @"", @""),
            DNYTToggle(@"Remove Comments", @"DNYT.Preference.Fullscreen.CommentsHidden", @"", @""),
            DNYTToggle(@"Remove Save", @"DNYT.Preference.Fullscreen.SaveHidden", @"", @""),
            DNYTToggle(@"Remove Share", @"DNYT.Preference.Fullscreen.ShareHidden", @"", @""),
            DNYTToggle(@"Remove Ask Button", @"DNYT.Preference.Fullscreen.AskHidden", @"", @""),
            DNYTToggle(@"Remove ⋯ Button", @"DNYT.Preference.Fullscreen.OverflowHidden", @"", @"")
        ],
        @[
            DNYTSegmentedStacked(@"Progress bar style", @"DNYT.Preference.Progress.Style",
                                   @[@"Default", @"Solid color", @"Gradient"], @[@0, @1, @2], 0),
            DNYTColor(@"Main color", @"DNYT.Preference.Progress.MainColor", @"#FF0000"),
            DNYTColorDetail(@"Gradient highlight", @"Used only with Gradient.",
                              @"DNYT.Preference.Progress.HighlightColor", @"#8E8EFF"),
            DNYTColorDetail(@"Scrubber color", @"Not used with the Default style.",
                              @"DNYT.Preference.Progress.ScrubberColor", @"#FF0000")
        ]
    ], @[DNYTLocalized(@"BUTTONS"), DNYTLocalized(@"SPEED"), DNYTLocalized(@"PLAYBACK"),
         DNYTLocalized(@"CONTROLS"), DNYTLocalized(@"PREVIOUS & NEXT"),
         DNYTLocalized(@"HIDE FROM PLAYER"), DNYTLocalized(@"FULLSCREEN BAR"),
         DNYTLocalized(@"PROGRESS BAR")]);
}

static NSDictionary *DNYTQualityDefinition(void) {
    NSArray *qualities = @[@"Auto", @"2160p60", @"2160p", @"1440p60", @"1440p",
                           @"1080p60", @"1080p", @"720p60", @"720p", @"480p",
                           @"360p", @"240p", @"144p"];
    NSArray *values = @[@0, @1, @2, @3, @4, @5, @6, @7, @8, @9, @10, @11, @12];
    // Off uses the Wi-Fi or Mobile Data quality.
    NSArray *overrideQualities = [@[@"Off"] arrayByAddingObjectsFromArray:qualities];
    NSArray *overrideValues = [@[@(-1)] arrayByAddingObjectsFromArray:values];
    return DNYTPageDefinition(@"quality", @"Video Quality", @[
        @[
            DNYTPicker(@"Wi-Fi Quality", @"DNYT.Preference.Playback.WiFiQuality",
                         qualities, values, 0, @"", @""),
            DNYTPicker(@"Mobile Data Quality", @"DNYT.Preference.Playback.CellularQuality",
                         qualities, values, 0, @"", @""),
            DNYTToggleDetail(@"HD on Mobile Data", @"Remove YouTube's quality limit on mobile data.",
                               @"DNYT.Preference.Playback.HDOnCellular")
        ],
        @[
            DNYTPicker(@"AirPlay on Wi-Fi", @"DNYT.Preference.Playback.AirPlayWiFiQuality",
                         overrideQualities, overrideValues, 0, @"", @""),
            DNYTPicker(@"AirPlay on Mobile Data", @"DNYT.Preference.Playback.AirPlayCellularQuality",
                         overrideQualities, overrideValues, 0, @"", @""),
            DNYTPicker(@"Low Power Mode", @"DNYT.Preference.Playback.LowPowerQuality",
                         overrideQualities, overrideValues, 0, @"", @""),
            DNYTToggleDetail(@"Fix AirPlay on Roku", @"Fixes AirPlay stuck loading on Roku.",
                               @"DNYT.Preference.Playback.AirPlayRokuFix")
        ],
        @[
            DNYTToggleDetail(@"Classic Quality Menu", @"Show the full resolution list instead of YouTube's simple menu.",
                               @"DNYT.Preference.Playback.LegacyQualityMenu"),
            DNYTToggleDetail(@"Hide Premium Quality",
                               @"Removes 1080p Premium from the quality menu.",
                               @"DNYT.Preference.Playback.PremiumQualityHidden"),
            DNYTToggleDetail(@"Disable HDR",
                               @"Play videos in standard dynamic range.",
                               @"DNYT.Preference.Playback.HDRDisabled")
        ]
    ], @[DNYTLocalized(@"DEFAULT QUALITY"), DNYTLocalized(@"AIRPLAY & LOW POWER"), DNYTLocalized(@"QUALITY MENU")]);
}

static NSDictionary *DNYTCaptionsDefinition(void) {
    return DNYTPageDefinition(@"captions", @"Captions", @[
        @[
            DNYTPickerDetail(@"Captions",
                @"Default follows YouTube. Restart YouTube after changing.",
                @"DNYT.Preference.Playback.CaptionsMode",
                @[@"Default", @"Always On", @"Always Off"], @[@0, @1, @2], 0),
            DNYTPickerDetail(@"Caption Language",
                         @"Turns captions on in this language when a video has them.",
                         @"DNYT.Preference.Playback.CaptionLanguage",
                         @[@"Default", @"English", @"Spanish", @"Portuguese",
                           @"French", @"German", @"Italian", @"Dutch",
                           @"Polish", @"Turkish", @"Russian", @"Arabic",
                           @"Hindi", @"Indonesian", @"Vietnamese", @"Thai",
                           @"Japanese", @"Korean", @"Chinese"],
                         @[@"", @"en", @"es", @"pt", @"fr", @"de", @"it",
                           @"nl", @"pl", @"tr", @"ru", @"ar", @"hi", @"id",
                           @"vi", @"th", @"ja", @"ko", @"zh"],
                         0),
            DNYTToggleDetail(@"Captions on AirPlay",
                               @"Show captions on the TV during AirPlay.",
                               @"DNYT.Preference.Playback.AirPlayCaptions"),
            DNYTPickerDetail(@"AirPlay Caption Position",
                               @"Where captions sit on the TV. Applies to the next video.",
                               @"DNYT.Preference.Playback.AirPlayCaptionPosition",
                               @[@"Bottom", @"Raised", @"Top"], @[@0, @1, @2], 0),
            DNYTToggleDetail(@"Hide Speaker Markers on AirPlay",
                               @"Removes the >> that auto captions put where the speaker changes.",
                               @"DNYT.Preference.Playback.AirPlayHideSpeakerMarkers")
        ],
        @[
            DNYTToggleDetail(@"Transcript Button",
                               @"Copy or share a video's captions from the player.",
                               @"DNYT.Preference.Playback.Transcript")
        ]
    ], @[DNYTLocalized(@"CAPTIONS"), DNYTLocalized(@"TRANSCRIPT")]);
}

static NSDictionary *DNYTWatchPageDefinition(void) {
    return DNYTPageDefinition(@"watch", @"Watch Page", @[
        @[
            DNYTToggle(@"Remove Suggested Videos", @"DNYT.Preference.Overlay.SuggestedVideosHidden", @"", @""),
            DNYTToggleDetail(@"Remove Comments", @"Hide the comments box under the video.",
                               @"DNYT.Preference.Overlay.CommentsHidden"),
            DNYTToggle(@"Remove Comment Preview", @"DNYT.Preference.Overlay.CommentPreviewsHidden", @"", @""),
            DNYTToggle(@"Remove Comment Guidelines", @"DNYT.Preference.Overlay.CommentGuidelinesHidden", @"", @""),
            DNYTToggle(@"Remove Comment GIFs", @"DNYT.Preference.Overlay.CommentGIFsHidden", @"", @""),
            DNYTToggleDetail(@"Remove Join Button", @"The channel membership button under videos and on Shorts.",
                               @"DNYT.Preference.Overlay.JoinHidden"),
            DNYTToggleDetail(@"Remove Comments Info Button", @"The ⓘ button at the top of comments.",
                               @"DNYT.Preference.Comments.InfoHidden"),
            DNYTToggleDetail(@"Remove Comments Sort Button", @"The sort and filter button at the top of comments.",
                               @"DNYT.Preference.Comments.SortHidden"),
            DNYTToggleDetail(@"Remove Community Button", @"The community button at the top of comments.",
                               @"DNYT.Preference.Comments.CommunityHidden"),
            DNYTToggle(@"Remove Paid Promotion Label", @"DNYT.Preference.Overlay.PaidPromotionHidden", @"", @""),
            DNYTToggleDetail(@"Remove Products", @"Hide shopping and product tags in videos, Shorts and feeds.",
                               @"DNYT.Preference.Overlay.ProductsHidden")
        ],
        @[
            @{@"type": @"actionlayout", @"title": DNYTLocalized(@"Action Bar"), @"en": @"Action Bar", @"subtitle": @""},
            DNYTToggleDetail(@"Return YouTube Dislike", @"Show dislike counts from returnyoutubedislike.com.",
                               @"DNYT.Preference.ActionBar.ReturnDislike"),
            DNYTToggleDetail(@"Submit Votes", @"Send your likes and dislikes to Return YouTube Dislike with an anonymous ID.",
                               @"DNYT.Preference.ActionBar.ReturnDislikeVotes")
        ]
    ], @[DNYTLocalized(@"UNDER THE VIDEO"), DNYTLocalized(@"ACTION BAR")]);
}

static NSDictionary *DNYTFeedDefinition(void) {
    return DNYTPageDefinition(@"feed", @"Home & Feed", @[
        @[
            DNYTToggleDetail(@"Normal Home Layout",
                               @"Switches the tabbed Home redesign some accounts get back to the normal layout.",
                               @"DNYT.Preference.Feed.HomeTabsHidden"),
            DNYTToggleDetail(@"Remove Filter Chips", @"Hide the filter chips at the top of Home and Subscriptions.",
                               @"DNYT.Preference.Navigation.TopicsHidden"),
            DNYTToggleDetail(@"Remove Channel List", @"Hide the list of channels on Subscriptions.",
                               @"DNYT.Preference.Feed.SubscriptionsChannelsHidden"),
            DNYTToggleDetail(@"Stop Feed Previews", @"Don't play videos in the feed when you scroll or rest a finger on them.",
                               @"DNYT.Preference.Feed.InlinePlaybackDisabled"),
            DNYTToggleDetail(@"Keep Previews Muted", @"Volume buttons don't turn on sound for feed previews.",
                               @"DNYT.Preference.Feed.PreviewsStayMuted")
        ],
        @[
            DNYTToggle(@"Remove Shorts Shelves", @"DNYT.Preference.Shorts.FeedHidden", @"", @""),
            DNYTToggleDetail(@"Keep Shorts in Home",
                @"Still show Shorts on the Home feed when shelves are removed.",
                @"DNYT.Preference.Shorts.HomeKept"),
            DNYTToggleDetail(@"Keep Shorts in Subscriptions",
                @"Still show Shorts in the Subscriptions feed when shelves are removed.",
                @"DNYT.Preference.Shorts.SubscriptionsKept"),
            DNYTToggleDetail(@"Keep Shorts in Search",
                @"Still show Shorts in search results when shelves are removed.",
                @"DNYT.Preference.Shorts.SearchKept"),
            DNYTToggleDetail(@"Keep Shorts on Channels",
                @"Still show Shorts on channel pages when shelves are removed.",
                @"DNYT.Preference.Shorts.ChannelsKept"),
            DNYTToggleDetail(@"Remove Horizontal Shelves",
                               @"Removes horizontal shelves like Watch again from the feed.",
                               @"DNYT.Preference.Feed.HorizontalShelvesHidden"),
            DNYTToggleDetail(@"Remove Community Posts",
                               @"Removes community posts from the feed.",
                               @"DNYT.Preference.Feed.CommunityPostsHidden"),
            DNYTToggleDetail(@"Keep Posts on Channels",
                @"Still show posts on channel pages when posts are removed.",
                @"DNYT.Preference.Feed.ChannelPostsKept"),
            DNYTToggleDetail(@"Remove AI Summaries",
                               @"Hide the AI summary under videos in Home, search and suggestions.",
                               @"DNYT.Preference.Feed.AISummariesHidden"),
            DNYTToggleDetail(@"Remove Live Videos from Home",
                               @"Removes live streams from the Home feed. Subscriptions, search and channels keep them.",
                               @"DNYT.Preference.Feed.HomeLiveHidden"),
            DNYTToggleDetail(@"Remove Upcoming Streams",
                               @"Removes scheduled streams and premieres from Home and Subscriptions.",
                               @"DNYT.Preference.Feed.UpcomingHidden"),
            DNYTToggleDetail(@"Remove Mixes",
                               @"Removes YouTube Mix playlists from the feed.",
                               @"DNYT.Preference.Feed.MixesHidden"),
            DNYTToggleDetail(@"Remove Members-Only Videos",
                               @"Removes videos only channel members can watch from Home, Subscriptions and search.",
                               @"DNYT.Preference.Feed.MembersOnlyHidden"),
            DNYTToggleDetail(@"Remove Playables",
                               @"Removes playable games from the feed.",
                               @"DNYT.Preference.Feed.PlayablesHidden")
        ],
        @[
            DNYTToggle(@"Remove Play on Different Device", @"DNYT.Preference.Menu.CastHidden", @"", @""),
            DNYTToggle(@"Remove Play Next in Queue", @"DNYT.Preference.Menu.PlayNextHidden", @"", @""),
            DNYTToggle(@"Remove Play Last in Queue", @"DNYT.Preference.Menu.PlayLastHidden", @"", @""),
            DNYTToggle(@"Remove Save to Watch Later", @"DNYT.Preference.Menu.WatchLaterHidden", @"", @""),
            DNYTToggle(@"Remove Save to Playlist", @"DNYT.Preference.Menu.SaveHidden", @"", @""),
            DNYTToggleDetail(@"Remove Download", @"Also removes DNYT's download from this menu.",
                               @"DNYT.Preference.Menu.DownloadHidden"),
            DNYTToggle(@"Remove Share", @"DNYT.Preference.Menu.ShareHidden", @"", @""),
            DNYTToggle(@"Remove Not Interested", @"DNYT.Preference.Menu.NotInterestedHidden", @"", @""),
            DNYTToggle(@"Remove Don't Recommend Channel", @"DNYT.Preference.Menu.DontRecommendHidden", @"", @""),
            DNYTToggle(@"Remove Report", @"DNYT.Preference.Menu.ReportHidden", @"", @""),
            DNYTToggle(@"Remove Listen with YouTube Music", @"DNYT.Preference.Menu.YouTubeMusicHidden", @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Hide AI Channels",
                               @"Hides videos from channels on the AiSList blocklist.",
                               @"DNYT.Preference.Feed.AIChannelsHidden"),
            DNYTToggleDetail(@"Hide Suspected AI Channels",
                               @"Also hides channels on the AiSList warnlist.",
                               @"DNYT.Preference.Feed.SuspectedAIChannelsHidden"),
            DNYTToggleDetail(@"Report AI Channels",
                               @"Adds Report AI Channel to the ⋯ menu of videos.",
                               @"DNYT.Preference.Feed.AIChannelReporting"),
            DNYTWithFooter(DNYTInput(@"Report Name", @"Sent with your reports to AiSList.",
                                         @"DNYT.Preference.Feed.AIReportName", @"DNYT"),
                             @"List from aisloplist.com, updates automatically.")
        ]
    ], @[DNYTLocalized(@"HOME"), DNYTLocalized(@"FEED"), DNYTLocalized(@"VIDEO MENU"),
          DNYTLocalized(@"AI CHANNELS")]);
}

static NSDictionary *DNYTShortsOptionsDefinition(void) {
    return DNYTPageDefinition(@"shorts", @"Shorts", @[
        @[
            DNYTToggle(@"Auto-Scroll to Next Short", @"autoSkipShorts", @"", @""),
            DNYTPicker(@"Auto-Scroll Delay", @"DNYT.Preference.Shorts.AutoScrollDelay",
                         @[@"Off", @"0.5s", @"1s", @"2s", @"3s"],
                         @[@0, @0.5, @1, @2, @3], 0, @"", @""),
            DNYTToggleDetail(@"Wait While Reading Comments",
                               @"Don't auto-scroll while comments are open.",
                               @"DNYT.Preference.Shorts.AutoScrollWaitForComments"),
            DNYTPickerDetail(@"Swipe With Comments Open",
                               @"Swipe to the next Short while comments are open.",
                               @"DNYT.Preference.Shorts.SwipeWithComments",
                               @[@"Off", @"Close Comments", @"Keep Comments"], @[@0, @1, @2], 0),
            DNYTToggleDetail(@"Shorts Dislike Count",
                               @"Show dislikes from returnyoutubedislike.com under Like.",
                               @"DNYT.Preference.Shorts.DislikeCount"),
            DNYTToggleDetail(@"Play Shorts Once",
                               @"Pause at the end instead of replaying.",
                               @"DNYT.Preference.Shorts.LoopDisabled"),
            DNYTPickerDetail(@"Shorts Speed",
                               @"Above 2x may skip in HLS Streams mode.",
                               @"DNYT.Preference.Shorts.PlaybackRate",
                               @[@"Same as videos", @"0.5x", @"0.75x", @"1x", @"1.25x",
                                 @"1.5x", @"1.75x", @"2x", @"2.5x", @"3x", @"4x", @"5x"],
                               @[@0, @0.5, @0.75, @1, @1.25, @1.5, @1.75, @2, @2.5, @3, @4, @5], 0),
            DNYTToggleDetail(@"Pinch to Fullscreen",
                               @"Pinch out in Shorts to hide the overlay and tab bar.",
                               @"DNYT.Preference.Shorts.PinchFullscreen"),
            DNYTToggle(@"Disable PiP for Shorts", @"DNYT.Preference.Shorts.PiPDisabled", @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Limit Shorts",
                @"Stop scrolling after a set number of Shorts. Resets when YouTube restarts.",
                @"DNYT.Preference.Shorts.LimitEnabled"),
            DNYTCountStepper(@"Shorts limit", @"DNYT.Preference.Shorts.LimitCount",
                               5.0, 200.0, 5.0, 20.0)
        ],
        @[
            DNYTToggleDetail(@"Remove Top Bar", @"Search and Messages are in Top Bar settings.",
                               @"DNYT.Preference.Shorts.TopBarHidden"),
            DNYTToggleDetail(@"Remove Shorts Title", @"The Shorts menu at the top left.",
                               @"DNYT.Preference.Shorts.TopTitleHidden"),
            DNYTToggleDetail(@"Remove Ask Button", @"The ✦ button in the top bar.",
                               @"DNYT.Preference.Shorts.TopAskHidden"),
            DNYTToggleDetail(@"Remove Mute Button", @"The volume button that shows when you pause a Short.",
                               @"DNYT.Preference.Shorts.TopMuteHidden"),
            DNYTToggle(@"Remove More Button", @"DNYT.Preference.Shorts.MoreHidden", @"", @""),
            DNYTToggleDetail(@"Speed Button",
                               @"Show a speed button in the Shorts top bar.",
                               @"DNYT.Preference.Shorts.SpeedButton")
        ],
        @[
            DNYTToggle(@"Remove Like", @"DNYT.Preference.Shorts.LikeHidden", @"", @""),
            DNYTToggle(@"Remove Comments", @"DNYT.Preference.Shorts.CommentsHidden", @"", @""),
            DNYTToggle(@"Remove Share", @"DNYT.Preference.Shorts.ShareHidden", @"", @""),
            DNYTToggle(@"Remove Save", @"DNYT.Preference.Shorts.SaveHidden", @"", @""),
            DNYTToggle(@"Remove Remix", @"DNYT.Preference.Shorts.RemixHidden", @"", @""),
            DNYTToggle(@"Remove Sound Button", @"DNYT.Preference.Shorts.SoundHidden", @"", @""),
            DNYTToggle(@"Remove Ask", @"DNYT.Preference.Shorts.AskHidden", @"", @""),
            DNYTPickerDetail(@"Download Button Position", @"Needs Download Button turned on in Downloads.",
                         @"DNYT.Preference.Shorts.DownloadPosition",
                         @[@"Top Corner", @"Action Buttons"], @[@0, @1], 0),
            DNYTToggleDetail(@"Hide Download in Fullscreen",
                               @"Hides the download button when you pinch out or use Clear Screen.",
                               @"DNYT.Preference.Shorts.DownloadHiddenFullscreen")
        ],
        @[
            DNYTToggleDetail(@"Remove Channel", @"The channel picture and name.",
                               @"DNYT.Preference.Shorts.ChannelHidden"),
            DNYTToggle(@"Remove Subscribe Button", @"DNYT.Preference.Shorts.SubscribeHidden", @"", @""),
            DNYTToggle(@"Remove Title", @"DNYT.Preference.Shorts.TitleHidden", @"", @""),
            DNYTToggleDetail(@"Remove Links", @"The video and music links under the title.",
                               @"DNYT.Preference.Shorts.LinksHidden"),
            DNYTToggleDetail(@"Remove Suggestion Pill",
                               @"Hide the suggestion pill above a Short's title.",
                               @"DNYT.Preference.Shorts.SuggestionPillHidden"),
            DNYTToggleDetail(@"Remove Comment Box", @"The \"Add a comment\" box some Shorts show.",
                               @"DNYT.Preference.Shorts.CommentBoxHidden"),
            DNYTToggle(@"Remove Progress Bar", @"DNYT.Preference.Shorts.ProgressHidden", @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Remove Pause Suggestions", @"Hide the videos shown when you pause a Short.",
                               @"DNYT.Preference.Shorts.PauseCardHidden"),
            DNYTToggleDetail(@"Remove Lens", @"Hide the Lens button that shows when you pause a Short.",
                               @"DNYT.Preference.Shorts.LensHidden")
        ],
        @[
            DNYTToggleDetail(@"Remove Live Shorts",
                               @"Hide live broadcasts from the Shorts feed.",
                               @"DNYT.Preference.Shorts.LiveHidden"),
            DNYTToggleDetail(@"Remove Posts from Shorts",
                               @"Hide community posts shown in the Shorts feed.",
                               @"DNYT.Preference.Shorts.PostsHidden"),
            DNYTToggle(@"Remove Sticker Ads", @"DNYT.Preference.Shorts.StickerAdsHidden", @"", @"")
        ]
    ], @[DNYTLocalized(@"PLAYBACK"), DNYTLocalized(@"SCREEN TIME"), DNYTLocalized(@"TOP BAR"),
          DNYTLocalized(@"SIDE BUTTONS"), DNYTLocalized(@"VIDEO INFO"), DNYTLocalized(@"WHEN PAUSED"),
          DNYTLocalized(@"FEED")]);
}

static NSDictionary *DNYTTopBarDefinition(void) {
    return DNYTPageDefinition(@"topbar", @"Top Bar", @[
        @[
            DNYTToggle(@"Premium Logo", @"DNYT.Preference.Navigation.PremiumLogo", @"", @""),
            DNYTToggle(@"Remove YouTube Logo", @"DNYT.Preference.Navigation.LogoHidden", @"", @"")
        ],
        @[
            DNYTToggle(@"Remove Notifications Button", @"DNYT.Preference.Navigation.NotificationsHidden", @"", @""),
            DNYTToggle(@"Remove Messages Button", @"DNYT.Preference.Navigation.MessagesHidden", @"", @""),
            DNYTToggle(@"Remove Search Button", @"DNYT.Preference.Navigation.SearchHidden", @"", @""),
            DNYTToggleDetail(@"Hold Search to Open Link", @"Hold the search button to open a copied YouTube link.",
                               @"DNYT.Preference.Navigation.HoldSearchOpenLink"),
            DNYTToggleDetail(@"Open Copied Link", @"When you open YouTube with a YouTube link copied, offer to open it.",
                               @"DNYT.Preference.Navigation.OpenCopiedLink"),
            DNYTToggle(@"Remove Account Button", @"DNYT.Preference.Navigation.AccountHidden", @"", @""),
            DNYTToggle(@"Remove Cast Button", @"DNYT.Preference.Navigation.CastHidden", @"", @""),
            DNYTToggleDetail(@"Confirm Before Casting", @"Ask before opening the Cast menu.",
                               @"DNYT.Preference.Navigation.CastConfirmation")
        ],
        @[
            DNYTToggle(@"Hide Status Bar", @"DNYT.Preference.Navigation.StatusBarHidden", @"", @"")
        ]
    ], @[DNYTLocalized(@"LOGO"), DNYTLocalized(@"BUTTONS"), DNYTLocalized(@"STATUS BAR")]);
}

static NSDictionary *DNYTGlassOptionsDefinition(void) {
    return DNYTPageDefinition(@"glass", @"Liquid Glass", @[
        @[
            DNYTPickerDetail(@"Tab Bar", @"DNYT is our own glass bar. YouTube Glass is YouTube's built-in one.",
                               @"DNYT.Preference.Tabs.GlassMode",
                               @[@"Default", @"DNYT", @"DNYT Compact", @"YouTube Glass", @"Off"],
                               @[@0, @1, @4, @2, @3],
                               DNYTTabBarOwnGlass() ? 1 : 0),
            DNYTPicker(@"Top Bar Buttons", @"DNYT.Preference.Glass.TopBar",
                         @[@"Off", @"Grouped", @"Individual"], @[@0, @1, @2], 0, @"", @""),
            DNYTToggle(@"Menus and Sheets", @"DNYT.Preference.Glass.Menus", @"", @""),
            DNYTToggle(@"DNYT Toasts and Popups", @"DNYT.Preference.Glass.Notices", @"", @""),
            DNYTToggle(@"Player Buttons", @"DNYT.Preference.Glass.Player", @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Shrink Tab Bar When Scrolling", @"Needs the Liquid Glass tab bar.",
                               @"DNYT.Preference.Tabs.GlassMinimize"),
            DNYTPicker(@"Selected Tab Color", @"DNYT.Preference.Tabs.SelectedTint",
                         @[@"Off", @"Text Only", @"Text and Icon"],
                         @[@0, @1, @2], 0, @"", @""),
            DNYTColor(@"Color", @"DNYT.Preference.Tabs.SelectedTintColor", @"#0A84FF")
        ]
    ], @[DNYTLocalized(@"GLASS"), DNYTLocalized(@"EXTRAS")]);
}

static NSDictionary *DNYTGeneralDefinition(void) {
    NSMutableArray *languageTitles = [NSMutableArray array];
    for (NSString *code in DNYTAvailableLanguages()) {
        [languageTitles addObject:[code isEqualToString:@"system"]
            ? @"System" : DNYTLanguageDisplayName(code)];
    }
    return DNYTPageDefinition(@"general", @"General", @[
        @[
            DNYTPickerDetail(@"Language",
                @"Language for DNYT menus. System follows your iPhone.",
                DNYTLanguageKey, languageTitles, DNYTAvailableLanguages(), 0)
        ],
        [@[
            DNYTToggleDetail(@"OLED Black", @"Pure black background in dark mode.", DNYTOLEDKey),
            DNYTPercentSlider(@"Extra Dim",
                                @"DNYT.Preference.Appearance.ExtraDim",
                                0.0, 80.0, 5.0, 0.0),
            DNYTPickerDetail(@"Low Contrast", @"Softer text and icons in dark mode.",
                               @"DNYT.Preference.Appearance.LowContrastMode",
                               @[@"Off", @"Gray", @"Custom Color"], @[@0, @1, @2], 0),
            DNYTPickerDetail(@"Low Contrast Intensity", @"Used only with Gray.",
                               @"DNYT.Preference.Appearance.LowContrastLevel",
                               @[@"Default", @"Slightly Darker", @"Darker", @"Softer", @"Almost White"],
                               @[@0, @1, @2, @3, @4], 0),
            DNYTColorDetail(@"Low Contrast Color", @"Used only with Custom Color.",
                              @"DNYT.Preference.Appearance.LowContrastColor", @"#8F8F8F"),
            DNYTToggleDetail(@"Disable Hints", @"Stop YouTube's tips and tutorial pop-ups.",
                               @"DNYT.Preference.General.HintsDisabled"),
            DNYTToggleDetail(@"Skip Launch Animation", @"Starts YouTube faster.",
                               @"DNYT.Preference.Appearance.LaunchAnimationDisabled"),
            DNYTToggleDetail(@"Classic Font", @"Turns off YouTube's new title font.",
                               @"DNYT.Preference.Appearance.ClassicFont"),
            DNYTPickerDetail(@"Device Layout",
                @"Force the iPhone or iPad layout instead of following the device.",
                @"DNYT.Preference.App.LayoutIdiom",
                @[@"Default", @"iPhone", @"iPad"],
                @[@0, @1, @2], 0),
            DNYTToggleDetail(@"Force Left-to-Right Layout", @"Keep a left-to-right layout in right-to-left languages.",
                               @"DNYT.Preference.App.RTLDisabled"),
            DNYTToggleDetail(@"Block Drag and Drop", @"Stop thumbnails and text from being dragged.",
                               @"DNYT.Preference.App.DragDropDisabled"),
            DNYTToggleDetail(@"Turn Off Haptics", @"Stops vibration feedback in YouTube, including DNYT's own.",
                               @"DNYT.Preference.App.HapticsDisabled"),
            DNYTToggleDetail(@"120 Hz", @"Smoother scrolling on ProMotion screens.",
                               @"DNYT.Preference.App.ProMotion")
        ] arrayByAddingObjectsFromArray:UIApplication.sharedApplication.supportsAlternateIcons ? @[
            // Hidden where iOS can't switch icons (e.g. the jailbreak build on iPad).
            DNYTPickerDetail(@"App Icon", @"YouTube's Premium app icons.", DNYTAppIconKey, @[], @[], 0)
        ] : @[]],
        @[
            DNYTToggleDetail(@"Use iOS Share Sheet", @"Use the iOS share sheet instead of YouTube's.",
                               @"DNYT.Preference.Sharing.NativeSheet"),
            DNYTToggleDetail(@"Share at Current Time",
                               @"Links shared from the iOS share sheet start where you are in the video.",
                               @"DNYT.Preference.Sharing.Timestamp"),
            DNYTToggleDetail(@"Clean Copied Links",
                               @"Removes tracking like si= from links you copy or share.",
                               @"DNYT.Preference.Sharing.CleanLinks"),
            DNYTToggleDetail(@"Open Links Directly",
                               @"Skips YouTube's redirect page when you open a link from a description or comment.",
                               @"DNYT.Preference.Sharing.DirectLinks"),
            DNYTToggle(@"Hold Avatar to Enlarge", @"DNYT.Preference.Profiles.Preview", @"", @""),
            DNYTToggleDetail(@"Save Post Images",
                @"Adds a save button when you open an image from a community post.",
                @"DNYT.Preference.Posts.SaveImage"),
            DNYTToggleDetail(@"Hold to Copy Text", @"Hold a post or comment to copy its text.",
                               @"DNYT.Preference.Posts.CopyText"),
            DNYTToggleDetail(@"Mini Player for Kids Videos",
                @"Allow the mini player on made-for-kids videos.",
                @"DNYT.Preference.Playback.KidsMiniPlayer")
        ],
        @[
            DNYTToggleDetail(@"Remove Search History", @"Hides past searches. Searches are still saved.",
                               @"DNYT.Preference.Privacy.SearchHistoryDisabled"),
            DNYTToggle(@"Hide Voice Search", @"DNYT.Preference.Search.VoiceButtonHidden", @"", @""),
            DNYTToggleDetail(@"Block Premium Prompts", @"Also hides \"Are you still watching?\" and upgrade dialogs.",
                               @"DNYT.Preference.Ads.PremiumPromosHidden"),
            DNYTToggleDetail(@"Hide YouTube Pop-up Messages",
                @"Hides the small messages YouTube shows at the bottom, like Saved to Watch later.",
                @"DNYT.Preference.App.HUDAlertsHidden"),
            DNYTToggleDetail(@"Skip Age Gate", @"Skip the age check screen. Some videos may still be blocked.",
                               @"DNYT.Preference.Content.AgeGateBypass"),
            DNYTToggleDetail(@"Update Alerts", @"Checks GitHub once a day for a new DNYT version.",
                               @"DNYT.Preference.App.UpdateAlerts")
        ]
    ], @[DNYTLocalized(@"LANGUAGE"), DNYTLocalized(@"APPEARANCE"), DNYTLocalized(@"SHARING & EXTRAS"),
         DNYTLocalized(@"PRIVACY & PROMPTS")]);
}

static NSDictionary *DNYTBackupDefinition(void) {
    DNYTAction backup = ^(UIViewController *controller) {
        [(DNYTOptionsController *)controller beginBackup];
    };
    DNYTAction restore = ^(UIViewController *controller) {
        [(DNYTOptionsController *)controller beginRestore];
    };
    DNYTInfoProvider last = ^NSString *{
        NSDate *date = [NSUserDefaults.standardUserDefaults objectForKey:DNYTLastBackupDateKey];
        if (![date isKindOfClass:NSDate.class]) return DNYTLocalized(@"Never");
        NSString *when = [NSDateFormatter localizedStringFromDate:date
                                                        dateStyle:NSDateFormatterMediumStyle
                                                        timeStyle:NSDateFormatterShortStyle];
        long long size = [[NSUserDefaults.standardUserDefaults objectForKey:DNYTLastBackupSizeKey] longLongValue];
        if (size <= 0) return when;
        return [NSString stringWithFormat:@"%@ · %@", when,
            [NSByteCountFormatter stringFromByteCount:size countStyle:NSByteCountFormatterCountStyleFile]];
    };
    DNYTInfoProvider settings = ^NSString *{
        // Only values that differ from DNYT's defaults.
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSDictionary *values = defaults.dictionaryRepresentation;
        NSDictionary *registered = [defaults volatileDomainForName:NSRegistrationDomain];
        NSUInteger count = 0;
        for (NSString *key in values) {
            if (![key hasPrefix:@"DNYT.Preference."]) continue;
            if (![values[key] isEqual:registered[key]]) count++;
        }
        return [NSString stringWithFormat:DNYTLocalized(@"%lu changed"), (unsigned long)count];
    };
    DNYTInfoProvider downloads = ^NSString *{
        NSURL *folder = [DNYTApplicationSupportDirectory() URLByAppendingPathComponent:@"Downloads"
                                                                             isDirectory:YES];
        NSDirectoryEnumerator<NSURL *> *items = [NSFileManager.defaultManager enumeratorAtURL:folder
            includingPropertiesForKeys:@[NSURLIsRegularFileKey, NSURLFileSizeKey]
                               options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
        unsigned long long bytes = 0;
        NSUInteger files = 0;
        for (NSURL *URL in items) {
            NSNumber *regular = nil, *size = nil;
            [URL getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil];
            if (!regular.boolValue) continue;
            [URL getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
            bytes += size.unsignedLongLongValue;
            files++;
        }
        NSString *total = [NSByteCountFormatter stringFromByteCount:(long long)bytes
                                                         countStyle:NSByteCountFormatterCountStyleFile];
        if (files == 1) return [NSString stringWithFormat:DNYTLocalized(@"1 file · %@"), total];
        return [NSString stringWithFormat:DNYTLocalized(@"%lu files · %@"), (unsigned long)files, total];
    };
    return DNYTPageDefinition(@"backup", @"Backup", @[
        @[
            DNYTActionDetail(@"Back Up", @"Save settings and media to a ZIP file.", backup),
            DNYTActionDetail(@"Restore", @"Open a DNYT backup from Files.", restore)
        ],
        @[
            DNYTInfo(@"Last Backup", last),
            DNYTInfo(@"Settings", settings),
            DNYTInfo(@"Downloads", downloads)
        ]
    ], @[DNYTLocalized(@"BACKUP"), DNYTLocalized(@"INCLUDED")]);
}

static NSDictionary *DNYTDownloadsDefinition(void) {
    DNYTAction importMedia = ^(UIViewController *controller) {
        [(DNYTOptionsController *)controller chooseImportCategory];
    };
    DNYTAction clearCache = ^(UIViewController *controller) {
        NSFileManager *manager = NSFileManager.defaultManager;
        NSURL *cache = [DNYTApplicationSupportDirectory()
            URLByAppendingPathComponent:@"Cache"
                            isDirectory:YES];
        NSUInteger freed = 0;
        NSDirectoryEnumerator *walker = [manager enumeratorAtURL:cache
            includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey]
                               options:0 errorHandler:nil];
        for (NSURL *child in walker) {
            NSNumber *size = nil;
            [child getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey
                              error:nil];
            freed += size.unsignedIntegerValue;
        }
        [manager removeItemAtURL:cache error:nil];
        freed += DNYTPurgeDownloadScratch(YES);
        freed += DNYTPurgeSystemCaches();
        NSString *summary = freed == 0
            ? DNYTLocalized(@"Nothing to clear.")
            : [NSString stringWithFormat:DNYTLocalized(@"Freed %@."),
               [NSByteCountFormatter stringFromByteCount:(long long)freed
                   countStyle:NSByteCountFormatterCountStyleFile]];
        [(DNYTOptionsController *)controller
            showResult:DNYTLocalized(@"Cache Cleared") message:summary];
    };
    return DNYTPageDefinition(@"downloads", @"Downloads", @[
        @[
            DNYTPickerDetail(@"Download Button",
                         @"Off turns off all downloads, including Shorts and playlists.",
                         @"DNYT.Preference.Downloads.Placement",
                         @[@"Off", @"Player overlay", @"YouTube's button", @"Both"],
                         @[@0, @1, @2, @3], 0),
            DNYTToggle(@"Playlist Download Button",
                         @"DNYT.Preference.Downloads.PlaylistEnabled", @"", @""),
            DNYTPicker(@"Save Videos To",
                         @"DNYT.Preference.Downloads.SaveLocation",
                         @[@"DNYT Library", @"Photos", @"Ask", @"Share Sheet"],
                         @[@0, @1, @2, @3], 0, @"", @""),
            DNYTPicker(@"Save Audio To",
                         @"DNYT.Preference.Downloads.AudioSaveLocation",
                         @[@"DNYT Library", @"Photos", @"Ask", @"Share Sheet"],
                         @[@0, @1, @2, @3], 0, @"", @""),
            DNYTPickerDetail(@"Video Quality",
                @"Skip the quality list and use the best at or below this.",
                @"DNYT.Preference.Downloads.DefaultQuality",
                @[@"Ask", @"Best", @"2160p", @"1440p", @"1080p", @"720p", @"480p", @"360p"],
                @[@0, @(-1), @2160, @1440, @1080, @720, @480, @360], 0),
            DNYTPickerDetail(@"Audio Language",
                @"Skip the language list and use the video's default audio.",
                @"DNYT.Preference.Downloads.DefaultAudio",
                @[@"Ask", @"Default Track"], @[@0, @1], 0),
            DNYTToggleDetail(@"Start From Beginning",
                               @"Play downloads from the start instead of where you left off.",
                               @"DNYT.Preference.Downloads.StartFromBeginning"),
            DNYTToggleDetail(@"Include Subtitles",
                               @"Embed captions into downloaded videos.",
                               @"DNYT.Preference.Downloads.Subtitles"),
            DNYTPickerDetail(@"Download Method",
                @"SABR is the default. Use TV Client or Direct if downloads fail.",
                @"DNYT.Preference.Downloads.Method",
                @[@"SABR", @"TV Client", @"Direct"], @[@0, @2, @1], 0),
            DNYTActionDetail(@"Import", @"Add video, audio, Shorts, artwork, or subtitles.", importMedia)
        ],
        @[
            DNYTToggleDetail(@"Clear Cache at Launch", @"Clear cache when YouTube opens, at most once a day.",
                               @"DNYT.Preference.Downloads.ClearOnStartup"),
            DNYTActionDetail(@"Clear Cache Now", @"Delete temporary files and YouTube's cache.", clearCache)
        ]
    ], @[DNYTLocalized(@"DOWNLOADS"), DNYTLocalized(@"STORAGE")]);
}

static NSDictionary *DNYTGestureOptionsDefinition(void) {
    NSArray *actionTitles = @[@"None", @"Brightness", @"Volume", @"Brightness + Volume", @"YouTube Volume Boost"];
    NSArray *actionValues = @[@0, @1, @2, @3, @5];
    return DNYTPageDefinition(@"gestures", @"Gestures", @[
        @[
            DNYTPicker(@"Left Side", @"DNYT.Preference.Gestures.LeftAction",
                         actionTitles, actionValues, 0, @"", @""),
            DNYTPicker(@"Right Side", @"DNYT.Preference.Gestures.RightAction",
                         actionTitles, actionValues, 0, @"", @""),
            DNYTPickerDetail(@"YouTube Volume Boost Max",
                               @"YouTube Volume Boost only changes YouTube, not the phone.",
                               @"DNYT.Preference.Gestures.YouTubeVolumeMax",
                               @[@"100%", @"200%", @"400%", @"800%"], @[@1, @2, @4, @8], 2),
            DNYTPercentSlider(@"Edge Width",
                                @"DNYT.Preference.Gestures.ActivationArea",
                                10.0, 50.0, 5.0, 20.0),
            DNYTToggleDetail(@"Landscape Only",
                               @"Disable gestures while the player is in portrait.",
                               @"DNYT.Preference.Gestures.LandscapeOnly")
        ],
        @[
            DNYTToggleDetail(@"Level Indicator",
                               @"Show the current brightness or volume level.",
                               @"DNYT.Preference.Gestures.HUDEnabled"),
            DNYTPicker(@"Indicator Size", @"DNYT.Preference.Gestures.HUDSize",
                         @[@"Compact", @"Standard", @"Large"], @[@0, @1, @2],
                         1, @"", @""),
            DNYTPicker(@"Indicator Position", @"DNYT.Preference.Gestures.HUDPosition",
                         @[@"Top", @"Center", @"Bottom"], @[@0, @1, @2],
                         0, @"", @"")
        ],
        @[
            DNYTToggleDetail(@"Turn Off Double Tap", @"Double tapping the video does nothing.",
                               @"DNYT.Preference.Overlay.DoubleTapDisabled"),
            DNYTToggle(@"Custom Double-Tap Skip", @"DNYT.Preference.Playback.CustomDoubleTap", @"", @""),
            DNYTStepper(@"Seconds", @"DNYT.Preference.Playback.DoubleTapSeconds", 5.0, 60.0, 5.0, 10.0)
        ],
        @[
            DNYTToggleDetail(@"Hold to Seek", @"Hold the left or right side to rewind or fast-forward.",
                               @"DNYT.Preference.Gestures.HoldToSeek"),
            DNYTSlider(@"Seek Step", @"DNYT.Preference.Gestures.HoldSeekSeconds", 1.0, 60.0, 1.0, 10.0),
            DNYTToggleDetail(@"Tap to Seek", @"Tap the progress bar to jump to that point.",
                               @"DNYT.Preference.Playback.TapToSeek"),
            DNYTToggleDetail(@"Swipe to Seek", @"Swipe left or right on the video to rewind or fast-forward.",
                               @"DNYT.Preference.Gestures.SwipeToSeek"),
            DNYTPickerDetail(@"Swipe Range", @"How far a swipe across the video seeks.",
                @"DNYT.Preference.Gestures.SwipeSeekRange",
                @[@"30 Seconds", @"1 Minute", @"90 Seconds", @"3 Minutes", @"5 Minutes", @"Whole Video"],
                @[@30, @60, @90, @180, @300, @0], 2),
            DNYTPickerDetail(@"Whole Video Limit", @"With Whole Video, long videos seek at most this far per swipe.",
                @"DNYT.Preference.Gestures.SwipeSeekWholeLimit",
                @[@"Off", @"3 Minutes", @"5 Minutes", @"10 Minutes", @"20 Minutes"],
                @[@0, @180, @300, @600, @1200], 0),
            DNYTToggleDetail(@"Two-Finger Tap to Pause",
                               @"Tap the video with two fingers to pause or play.",
                               @"DNYT.Preference.Gestures.TwoFingerTap")
        ]
    ], @[DNYTLocalized(@"SWIPE ON EDGES"), DNYTLocalized(@"LEVEL INDICATOR"),
         DNYTLocalized(@"DOUBLE TAP"), DNYTLocalized(@"SEEK")]);
}

// Rows of a page, picked by key, so Quick Setup shows each setting exactly as
// its own page does. A row the device doesn't get is left out.
static NSArray<NSDictionary *> *DNYTSetupRows(NSDictionary *page, NSArray<NSString *> *keys) {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    for (NSString *key in keys) {
        for (NSArray<NSDictionary *> *section in page[@"sections"]) {
            for (NSDictionary *row in section) {
                if ([row[@"key"] isEqual:key]) [rows addObject:row];
            }
        }
    }
    return rows;
}

static NSString *DNYTSetupHeader(NSDictionary *page) {
    return DNYTLocalized(page[@"title"]).localizedUppercaseString;
}

// The features people most often look for, on one page: switches only, so it
// reads at a glance. More Options adds a second set, which may have choices,
// grouped under the page each one lives on.
static NSDictionary *DNYTSetupDefinition(void) {
    NSDictionary *player = DNYTPlayerDefinition();
    NSMutableArray *first = [NSMutableArray arrayWithObject:
        // SponsorBlock's own row points at the categories below it.
        DNYTToggleDetail(@"SponsorBlock", @"Skip sponsored segments in videos.",
                           DNYTSponsorBlockKey)];
    [first addObjectsFromArray:DNYTSetupRows(DNYTWatchPageDefinition(),
        @[@"DNYT.Preference.ActionBar.ReturnDislike"])];
    NSDictionary *downloads = DNYTDownloadsDefinition();
    [first addObjectsFromArray:DNYTSetupRows(downloads,
        @[@"DNYT.Preference.Downloads.Placement"])];
    NSMutableArray *sections = [NSMutableArray arrayWithArray:@[
        first,
        @[DNYTToggleDetail(@"More Options", @"Show more settings that are often changed.",
                             DNYTSetupMoreKey)]
    ]];
    NSMutableArray<NSString *> *headers = [NSMutableArray arrayWithArray:@[@"", @""]];
    id more = DNYTPreferenceObject(DNYTSetupMoreKey);
    if ([more respondsToSelector:@selector(boolValue)] && [more boolValue]) {
        NSDictionary *quality = DNYTQualityDefinition();
        NSDictionary *gestures = DNYTGestureOptionsDefinition();
        NSDictionary *feed = DNYTFeedDefinition();
        NSDictionary *general = DNYTGeneralDefinition();
        NSArray<NSArray *> *groups = @[
            @[DNYTSetupHeader(player), DNYTSetupRows(player, @[
                DNYTPiPKey, DNYTSpeedKey,
                @"DNYT.Preference.Playback.AutoplayDisabled",
                @"DNYT.Preference.Playback.YouThereDisabled",
                @"DNYT.Preference.Playback.LocalQueue"])],
            @[DNYTSetupHeader(quality), DNYTSetupRows(quality, @[
                @"DNYT.Preference.Playback.WiFiQuality",
                @"DNYT.Preference.Playback.CellularQuality",
                @"DNYT.Preference.Playback.HDOnCellular"])],
            // Left Side and Right Side need the section's name, not the page's.
            @[DNYTLocalized(@"SWIPE ON EDGES"), DNYTSetupRows(gestures, @[
                @"DNYT.Preference.Gestures.LeftAction",
                @"DNYT.Preference.Gestures.RightAction"])],
            @[DNYTSetupHeader(feed), DNYTSetupRows(feed, @[
                @"DNYT.Preference.Shorts.FeedHidden",
                @"DNYT.Preference.Feed.InlinePlaybackDisabled"])],
            @[DNYTSetupHeader(general), DNYTSetupRows(general, @[DNYTOLEDKey])]
        ];
        for (NSArray *group in groups) {
            if ([group[1] count] == 0) continue;
            [headers addObject:group[0]];
            [sections addObject:group[1]];
        }
    }
    return DNYTPageDefinition(@"setup", @"Quick Setup", sections, headers);
}

UIViewController *DNYTMakeTabBarOptionsController(void) {
    return [DNYTTabEditorController new];
}

NSArray<NSDictionary *> *DNYTSettingsMenu(void) {
    NSMutableArray *look = [NSMutableArray arrayWithArray:@[
        @{@"id": @"watch", @"title": @"Watch Page", @"detail": @"Comments, suggestions, and the button row", @"symbol": @"rectangle.on.rectangle"},
        @{@"id": @"feed", @"title": @"Home & Feed", @"detail": @"Home redesign, shelves, mixes, and posts", @"symbol": @"house"},
        @{@"id": @"shorts", @"title": @"Shorts", @"detail": @"Playback, limit, and buttons", @"symbol": @"shorts"},
        @{@"id": @"tabs", @"title": @"Tabs", @"detail": @"Choose, reorder, and rename tabs", @"symbol": @"rectangle.bottomthird.inset.filled"},
        @{@"id": @"topbar", @"title": @"Top Bar", @"detail": @"Logo, buttons, and status bar", @"symbol": @"rectangle.topthird.inset.filled"}
    ]];
    if (DNYTLiquidGlassAvailable()) {
        [look addObject:@{@"id": @"glass", @"title": @"Liquid Glass", @"detail": @"Tab bar, menus, toasts, and player", @"symbol": @"drop"}];
    }
    return @[
        @{@"header": @"PLAYBACK", @"rows": @[
            @{@"id": @"player", @"title": @"Player", @"detail": @"Buttons, speed, background audio, and controls", @"symbol": @"play.rectangle"},
            @{@"id": @"quality", @"title": @"Video Quality", @"detail": @"Default quality on Wi-Fi and mobile data", @"symbol": @"sparkles.tv"},
            @{@"id": @"captions", @"title": @"Captions", @"detail": @"Captions on or off, language, and transcript", @"symbol": @"captions.bubble"},
            @{@"id": @"gestures", @"title": @"Gestures", @"detail": @"Brightness, volume, double tap, and seeking", @"symbol": @"hand.draw"},
            @{@"id": @"sponsorblock", @"title": @"SponsorBlock", @"detail": @"Skip or mark sponsored segments", @"symbol": @"sponsor"}
        ]},
        @{@"header": @"LOOK & LAYOUT", @"rows": look},
        @{@"header": @"APP", @"rows": @[
            @{@"id": @"downloads", @"title": @"Downloads", @"detail": @"Download button, where to save, and storage", @"symbol": @"arrow.down.circle"},
            @{@"id": @"backup", @"title": @"Backup", @"detail": @"Back up and restore settings and downloads", @"symbol": @"arrow.clockwise.icloud"},
            @{@"id": @"general", @"title": @"General", @"detail": @"Language, appearance, privacy, and prompts", @"symbol": @"gearshape"},
            @{@"id": @"experiments", @"title": @"Experiments", @"detail": @"Turn YouTube's test features on or off", @"symbol": @"flask"}
        ]}
    ];
}

static NSDictionary *DNYTDefinitionForPage(NSString *pageID) {
    if ([pageID isEqualToString:@"sponsorblock"]) return DNYTSponsorBlockDefinition();
    if ([pageID isEqualToString:@"player"]) return DNYTPlayerDefinition();
    if ([pageID isEqualToString:@"quality"]) return DNYTQualityDefinition();
    if ([pageID isEqualToString:@"captions"]) return DNYTCaptionsDefinition();
    if ([pageID isEqualToString:@"gestures"]) return DNYTGestureOptionsDefinition();
    if ([pageID isEqualToString:@"watch"]) return DNYTWatchPageDefinition();
    if ([pageID isEqualToString:@"feed"]) return DNYTFeedDefinition();
    if ([pageID isEqualToString:@"shorts"]) return DNYTShortsOptionsDefinition();
    if ([pageID isEqualToString:@"topbar"]) return DNYTTopBarDefinition();
    if ([pageID isEqualToString:@"glass"]) return DNYTGlassOptionsDefinition();
    if ([pageID isEqualToString:@"general"]) return DNYTGeneralDefinition();
    if ([pageID isEqualToString:@"downloads"]) return DNYTDownloadsDefinition();
    if ([pageID isEqualToString:@"backup"]) return DNYTBackupDefinition();
    return nil;
}

UIViewController *DNYTMakeSettingsPage(NSString *pageID) {
    if ([pageID isEqualToString:@"tabs"]) return DNYTMakeTabBarOptionsController();
    if ([pageID isEqualToString:@"experiments"]) return [DNYTExperimentsController new];
    // Only shown on first launch (not listed in settings or search).
    if ([pageID isEqualToString:@"setup"]) {
        DNYTOptionsController *setup = DNYTPageFromDefinition(DNYTSetupDefinition());
        setup.intro = DNYTLocalized(@"Most features start off. Turn on what you want.");
        return setup;
    }
    NSDictionary *definition = DNYTDefinitionForPage(pageID);
    return definition != nil ? DNYTPageFromDefinition(definition) : nil;
}

UIViewController *DNYTMakeSponsorBlockController(void) { return DNYTMakeSettingsPage(@"sponsorblock"); }
UIViewController *DNYTMakePlayerControlsController(void) { return DNYTMakeSettingsPage(@"player"); }
UIViewController *DNYTMakeOverlayOptionsController(void) { return DNYTMakeSettingsPage(@"watch"); }
UIViewController *DNYTMakeStreamingOptionsController(void) { return DNYTMakeSettingsPage(@"quality"); }
UIViewController *DNYTMakeNavigationOptionsController(void) { return DNYTMakeSettingsPage(@"topbar"); }
UIViewController *DNYTMakeGlassOptionsController(void) { return DNYTMakeSettingsPage(@"glass"); }
UIViewController *DNYTMakeShortsOptionsController(void) { return DNYTMakeSettingsPage(@"shorts"); }
UIViewController *DNYTMakeMiscOptionsController(void) { return DNYTMakeSettingsPage(@"general"); }
UIViewController *DNYTMakeGestureOptionsController(void) { return DNYTMakeSettingsPage(@"gestures"); }

NSArray<NSDictionary *> *DNYTAllPageDefinitions(void) {
    NSMutableArray *pages = [NSMutableArray array];
    for (NSDictionary *section in DNYTSettingsMenu()) {
        for (NSDictionary *row in section[@"rows"]) {
            NSDictionary *definition = DNYTDefinitionForPage(row[@"id"]);
            if (definition != nil) [pages addObject:definition];
        }
    }
    // The Tab Bar page is its own screen (DNYTTabEditorController); these rows follow its main
    // section in the same order, so a search result opens on the right row.
    NSMutableArray *tabRows = [NSMutableArray array];
    if (DUOIsDuo()) {
        [tabRows addObject:DNYTWithFooter(DNYTToggle(@"iPhone Duo System Tab Bar", @"DNYT.Preference.Tabs.DuoNativeBar", @"", @""),
                                            @"Shows the tabs in the iPhone Duo's own tab bar: the vertical bar, which expands with labels when held, or the floating bar at the bottom when unfolded upright.")];
    }
    [tabRows addObjectsFromArray:@[
        DNYTToggle(@"Hide Tab Labels", @"DNYT.Preference.Tabs.LabelsHidden", @"", @""),
        DNYTToggleDetail(@"Keep Tab Bar Visible", @"Don't hide the tab bar while scrolling.",
                           @"DNYT.Preference.Tabs.KeepVisible"),
        DNYTToggle(@"Don't Open App in Shorts", @"DNYT.Preference.Shorts.PreventAutoOpen", @"", @""),
        DNYTPicker(@"Frosted Tab Bar", @"DNYT.Preference.Tabs.Frosted",
                     @[@"Default", @"On", @"Off"], @[@0, @1, @2], 0, @"", @""),
        DNYTPicker(@"Selected Tab Color", @"DNYT.Preference.Tabs.SelectedTint",
                     @[@"Off", @"Text Only", @"Text and Icon"],
                     @[@0, @1, @2], 0, @"", @""),
        DNYTColor(@"Color", @"DNYT.Preference.Tabs.SelectedTintColor", @"#0A84FF"),
        DNYTToggleDetail(@"Hide Tab Dots", @"Hide the red dot on tabs with new content.",
                           @"DNYT.Preference.Tabs.DotsHidden")
    ]];
    [pages addObject:DNYTPageDefinition(@"tabs", @"Tabs", @[
        tabRows
    ], @[DNYTLocalized(@"MAIN")])];
    return pages;
}

UIViewController *DNYTMakeCreditsController(void) {
    UILabel *label = [UILabel new];
    label.text = DNYTLocalized(@"DNYT\nClean-room implementation\nMIT licensed code\nBuilt by Epic");
    label.numberOfLines = 0;
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.secondaryLabelColor;
    UIViewController *controller = [UIViewController new];
    controller.title = DNYTLocalized(@"Credits");
    controller.view.backgroundColor = DNYTSettingsBackground();
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [controller.view addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.centerXAnchor constraintEqualToAnchor:controller.view.centerXAnchor],
        [label.centerYAnchor constraintEqualToAnchor:controller.view.centerYAnchor],
        [label.leadingAnchor constraintGreaterThanOrEqualToAnchor:controller.view.leadingAnchor constant:24.0],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:controller.view.trailingAnchor constant:-24.0]
    ]];
    return controller;
}
