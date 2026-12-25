#import "DNYTTabEditorController.h"
#import "../UI/Notice.h"
#import "DNYTRootOptionsController.h"
#import "DNYTSettingsPages.h"
#import "../DNYT.h"
#import "../Runtime/Preferences.h"
#import "../Runtime/Localization.h"
#import "../UI/Assets.h"
#import "DuoKit.h"

#import <objc/runtime.h>

static const void *DNYTTabSwitchKey = &DNYTTabSwitchKey;

static UIImage *DNYTTabEditorIcon(NSString *token, NSString *fallback) {
    if ([token isEqualToString:@"shorts"]) {
        return [DNYTShortsImage(NO)
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    NSDictionary *assets = @{
        @"music": @"yt_outline_music_24pt_3x_Normal",
        @"live": @"live_24pt_3x_Normal",
        @"gaming": @"gaming_24pt_3x_Normal",
        @"news": @"news_24pt_3x_Normal",
        @"sports": @"G_sport",
        @"learning": @"G_Learning",
        @"fashion": @"fashion_24pt_3x_Normal",
        @"playlists": @"playlist",
        @"history": @"history",
        @"notifications": @"ic_notifications_none_3x_Normal",
        @"watchlater": @"clock_24pt_3x_Normal"
    };
    return DNYTAssetImage(assets[token], fallback);
}

@interface DNYTTabEditorController ()
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *activeTabs;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *inactiveTabs;
@end

static NSArray<NSString *> *DNYTTintTitles(void) {
    return @[DNYTLocalized(@"Off"), DNYTLocalized(@"Text Only"), DNYTLocalized(@"Text and Icon")];
}

static NSArray<NSString *> *DNYTFrostedTitles(void) {
    return @[DNYTLocalized(@"Default"), DNYTLocalized(@"On"), DNYTLocalized(@"Off")];
}

static NSUInteger DNYTTintIndex(void) {
    NSInteger mode = [DNYTPreferenceObject(@"DNYT.Preference.Tabs.SelectedTint") integerValue];
    return (NSUInteger)MAX(0, MIN(2, mode));
}

static NSString *DNYTTintHex(void) {
    id stored = DNYTPreferenceObject(@"DNYT.Preference.Tabs.SelectedTintColor");
    return [stored isKindOfClass:NSString.class] ? stored : @"#0A84FF";
}

static UIColor *DNYTTintSwatchColor(void) {
    NSString *value = [[DNYTTintHex() stringByReplacingOccurrencesOfString:@"#" withString:@""] uppercaseString];
    unsigned int rgb = 0x0A84FF;
    if (value.length == 6) [[NSScanner scannerWithString:value] scanHexInt:&rgb];
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1.0];
}

static NSString *DNYTTintHexFromColor(UIColor *color) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (![color getRed:&red green:&green blue:&blue alpha:&alpha]) return @"#0A84FF";
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)lround(red * 255.0), (int)lround(green * 255.0),
            (int)lround(blue * 255.0)];
}

@interface DNYTTabEditorController () <UIColorPickerViewControllerDelegate>
@end

static NSString *const DNYTCustomPlaylistKey = @"DNYT.Preference.Tabs.CustomPlaylist";

static NSString *DNYTCustomPlaylistID(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:DNYTCustomPlaylistKey];
    return [stored isKindOfClass:NSString.class] ? stored : @"";
}

// A playlist link (list=...) or a bare playlist id; VL ids are browse ids.
static NSString *DNYTPlaylistIDFromText(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSURLComponents *components = [NSURLComponents componentsWithString:trimmed];
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name isEqualToString:@"list"] && item.value.length != 0) trimmed = item.value;
    }
    if ([trimmed hasPrefix:@"VL"] && trimmed.length > 12) trimmed = [trimmed substringFromIndex:2];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    if (trimmed.length < 2 || [trimmed rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) return nil;
    return trimmed;
}

@implementation DNYTTabEditorController

- (NSArray<NSString *> *)mainRows {
    NSMutableArray<NSString *> *rows = [@[@"labels", @"keepVisible", @"shorts", @"frosted"] mutableCopy];
    // The Duo's own tab bar is only offered on an iPhone Duo.
    if (DUOIsDuo()) [rows insertObject:@"duo" atIndex:0];
    [rows addObject:@"tint"];
    [rows addObject:@"tintColor"];
    return rows;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStylePlain];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = DNYTLocalized(@"Tabs");
    self.tableView.cellLayoutMarginsFollowReadableWidth = NO;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = 48.0;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 0.0;
    }
    [self loadTabs];
    [self setEditing:YES animated:NO];
    self.tableView.allowsSelectionDuringEditing = YES;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:NO];
    DNYTApplyAppearance(self);
    self.tableView.backgroundColor =
        DNYTInterfaceBackgroundColor(self.traitCollection);
    [self.tableView reloadData];
}

- (NSMutableDictionary *)tab:(NSString *)token
                       title:(NSString *)title
                      symbol:(NSString *)symbol
                         key:(NSString *)key {
    return [@{
        @"token": token,
        @"title": title,
        @"symbol": symbol,
        @"key": key
    } mutableCopy];
}

- (void)loadTabs {
    NSArray *defaults = @[
        [self tab:@"home" title:DNYTLocalized(@"Home") symbol:@"house" key:@"DNYT.Preference.Tabs.Hidden.Home"],
        [self tab:@"shorts" title:DNYTLocalized(@"Shorts") symbol:@"play.rectangle" key:@"DNYT.Preference.Tabs.Hidden.Shorts"],
        [self tab:@"subscriptions" title:DNYTLocalized(@"Subscriptions") symbol:@"rectangle.stack" key:@"DNYT.Preference.Tabs.Hidden.Subscriptions"],
        [self tab:@"library" title:DNYTLocalized(@"Library") symbol:@"person.circle" key:@"DNYT.Preference.Tabs.Hidden.Library"],
        [self tab:@"dnyt" title:@"DNYT" symbol:@"arrow.down.circle" key:@"DNYT.Preference.Tabs.Hidden.DNYTTab"],
        [self tab:@"create" title:DNYTLocalized(@"Create") symbol:@"plus.circle" key:@"DNYT.Preference.Tabs.Hidden.Create"],
        [self tab:@"music" title:DNYTLocalized(@"Music") symbol:@"music.note" key:@"DNYT.Preference.Tabs.Hidden.Music"],
        [self tab:@"live" title:DNYTLocalized(@"Live") symbol:@"dot.radiowaves.left.and.right" key:@"DNYT.Preference.Tabs.Hidden.Live"],
        [self tab:@"gaming" title:DNYTLocalized(@"Gaming") symbol:@"gamecontroller" key:@"DNYT.Preference.Tabs.Hidden.Gaming"],
        [self tab:@"news" title:DNYTLocalized(@"News") symbol:@"newspaper" key:@"DNYT.Preference.Tabs.Hidden.News"],
        [self tab:@"posts" title:DNYTLocalized(@"Posts") symbol:@"bubble.left.and.bubble.right" key:@"DNYT.Preference.Tabs.Hidden.Posts"],
        [self tab:@"sports" title:DNYTLocalized(@"Sports") symbol:@"trophy" key:@"DNYT.Preference.Tabs.Hidden.Sports"],
        [self tab:@"learning" title:DNYTLocalized(@"Learning") symbol:@"graduationcap" key:@"DNYT.Preference.Tabs.Hidden.Learning"],
        [self tab:@"fashion" title:DNYTLocalized(@"Fashion") symbol:@"tshirt" key:@"DNYT.Preference.Tabs.Hidden.Fashion"],
        [self tab:@"playlists" title:DNYTLocalized(@"Playlists") symbol:@"music.note.list" key:@"DNYT.Preference.Tabs.Hidden.Playlists"],
        [self tab:@"history" title:DNYTLocalized(@"History") symbol:@"clock.arrow.circlepath" key:@"DNYT.Preference.Tabs.Hidden.History"],
        [self tab:@"notifications" title:DNYTLocalized(@"Notifs") symbol:@"bell" key:@"DNYT.Preference.Tabs.Hidden.Notifs"],
        [self tab:@"watchlater" title:DNYTLocalized(@"WLater") symbol:@"clock" key:@"DNYT.Preference.Tabs.Hidden.WatchLater"],
        [self tab:@"movies" title:DNYTLocalized(@"Movies") symbol:@"film" key:@"DNYT.Preference.Tabs.Hidden.Movies"],
        [self tab:@"courses" title:DNYTLocalized(@"Courses") symbol:@"book.closed" key:@"DNYT.Preference.Tabs.Hidden.Courses"],
        [self tab:@"playables" title:DNYTLocalized(@"Playables") symbol:@"puzzlepiece" key:@"DNYT.Preference.Tabs.Hidden.Playables"],
        [self tab:@"hype" title:DNYTLocalized(@"Charts") symbol:@"chart.bar" key:@"DNYT.Preference.Tabs.Hidden.Hype"],
        [self tab:@"customplaylist" title:DNYTLocalized(@"Playlist") symbol:@"list.bullet.rectangle" key:@"DNYT.Preference.Tabs.Hidden.CustomPlaylist"]
    ];
    self.activeTabs = [NSMutableArray array];
    self.inactiveTabs = [NSMutableArray array];
    for (NSMutableDictionary *tab in defaults) {
        BOOL initiallyInactive = [@[
            @"create", @"music", @"live", @"gaming", @"news", @"sports",
            @"learning", @"fashion", @"playlists", @"history",
            @"notifications", @"watchlater", @"customplaylist",
            @"movies", @"courses", @"playables", @"hype"
        ] containsObject:tab[@"token"]];
        id stored = DNYTPreferenceObject(tab[@"key"]);
        BOOL hidden = [stored respondsToSelector:@selector(boolValue)] ? [stored boolValue] : initiallyInactive;
        DNYTSetPreference(tab[@"key"], hidden);
        [(hidden ? self.inactiveTabs : self.activeTabs) addObject:tab];
    }
    NSArray *order = [NSUserDefaults.standardUserDefaults arrayForKey:@"DNYT.Preference.Tabs.Order"];
    if (order.count != 0) {
        [self.activeTabs sortUsingComparator:^NSComparisonResult(NSDictionary *left, NSDictionary *right) {
            NSUInteger leftIndex = [order indexOfObject:left[@"token"]];
            NSUInteger rightIndex = [order indexOfObject:right[@"token"]];
            leftIndex = leftIndex == NSNotFound ? NSUIntegerMax : leftIndex;
            rightIndex = rightIndex == NSNotFound ? NSUIntegerMax : rightIndex;
            return leftIndex < rightIndex ? NSOrderedAscending : (leftIndex > rightIndex ? NSOrderedDescending : NSOrderedSame);
        }];
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 4;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return (NSInteger)[self mainRows].count;
    if (section == 1) return 1;
    if (section == 2) return (NSInteger)self.activeTabs.count;
    return (NSInteger)self.inactiveTabs.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return DNYTLocalized(@"MAIN");
    if (section == 2) return DNYTLocalized(@"ACTIVE TABS");
    if (section == 3) return DNYTLocalized(@"INACTIVE TABS");
    return nil;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return section == 1 ? 24.0 : 38.0;
}

- (void)tableView:(UITableView *)tableView
willDisplayHeaderView:(UIView *)view
        forSection:(NSInteger)section {
    (void)tableView;
    (void)section;
    UITableViewHeaderFooterView *header = (UITableViewHeaderFooterView *)view;
    header.textLabel.font = [UIFont systemFontOfSize:11.0];
    header.textLabel.textColor = UIColor.secondaryLabelColor;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSString *identifier = indexPath.section < 2 ? @"DNYTTabOption" : @"DNYTTabItem";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:identifier];
    }
    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    cell.imageView.image = nil;
    cell.accessoryView = nil;
    cell.editingAccessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.editingAccessoryType = UITableViewCellAccessoryNone;
    cell.textLabel.font = [UIFont systemFontOfSize:17.0];
    cell.backgroundColor = DNYTInterfaceBackgroundColor(self.traitCollection);
    cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.indentationLevel = 0;
    cell.indentationWidth = 0.0;

    NSString *row = indexPath.section == 0 ? [self mainRows][(NSUInteger)indexPath.row] : nil;
    if ([row isEqualToString:@"tint"]) {
        cell.textLabel.text = DNYTLocalized(@"Selected Tab Color");
        cell.detailTextLabel.text = DNYTTintTitles()[DNYTTintIndex()];
        cell.detailTextLabel.textColor = DNYTAccentColor();
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if ([row isEqualToString:@"frosted"]) {
        cell.textLabel.text = DNYTLocalized(@"Frosted Tab Bar");
        cell.detailTextLabel.text = DNYTFrostedTitles()[(NSUInteger)DNYTFrostedTabBarMode()];
        cell.detailTextLabel.textColor = DNYTAccentColor();
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if ([row isEqualToString:@"tintColor"]) {
        cell.textLabel.text = DNYTLocalized(@"Color");
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 28.0, 28.0)];
        dot.backgroundColor = DNYTTintSwatchColor();
        dot.layer.cornerRadius = 14.0;
        dot.layer.borderWidth = 2.0;
        dot.layer.borderColor = UIColor.secondaryLabelColor.CGColor;
        cell.accessoryView = dot;
        cell.editingAccessoryView = dot;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    if (indexPath.section == 0) {
        NSDictionary *titles = @{@"labels": DNYTLocalized(@"Hide Tab Labels"),
                                 @"keepVisible": DNYTLocalized(@"Keep Tab Bar Visible"),
                                 @"shorts": DNYTLocalized(@"Don't Open App in Shorts"),
                                 @"duo": DNYTLocalized(@"iPhone Duo System Tab Bar"),
                                 };
        NSDictionary *keys = @{@"labels": @"DNYT.Preference.Tabs.LabelsHidden",
                               @"keepVisible": @"DNYT.Preference.Tabs.KeepVisible",
                               @"shorts": @"DNYT.Preference.Shorts.PreventAutoOpen",
                               @"duo": @"DNYT.Preference.Tabs.DuoNativeBar",
                               };
        cell.textLabel.text = titles[row];
        UISwitch *toggle = [UISwitch new];
        toggle.transform = CGAffineTransformMakeScale(0.95, 0.95);
        toggle.onTintColor = DNYTAccentColor();
        NSString *key = keys[row];
        toggle.on = [DNYTPreferenceObject(key) boolValue];
        objc_setAssociatedObject(toggle, DNYTTabSwitchKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [toggle addTarget:self action:@selector(toggleChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.editingAccessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }

    if (indexPath.section == 1) {
        cell.textLabel.text = DNYTLocalized(@"Default Startup Tab");
        NSArray<NSString *> *startupTitles = nil;
        NSArray<NSString *> *startupValues = nil;
        DNYTStartupDestinations(&startupTitles, &startupValues);
        cell.detailTextLabel.text = DNYTPickerSummary(
            @"DNYT.Preference.Tabs.Startup", startupTitles, startupValues, 0);
        cell.detailTextLabel.textColor = DNYTAccentColor();
        return cell;
    }

    NSDictionary *tab = indexPath.section == 2
        ? self.activeTabs[(NSUInteger)indexPath.row]
        : self.inactiveTabs[(NSUInteger)indexPath.row];
    NSString *token = tab[@"token"];
    NSDictionary *customNames = [NSUserDefaults.standardUserDefaults
        dictionaryForKey:@"DNYT.Preference.Tabs.Names"];
    NSString *custom = customNames[token];
    if (custom.length != 0 && ![custom isEqualToString:tab[@"title"]]) {
        cell.textLabel.text = [NSString stringWithFormat:@"%@ (%@)",
                               tab[@"title"], custom];
    } else {
        cell.textLabel.text = tab[@"title"];
    }
    UIImage *image = nil;
    if ([token isEqualToString:@"shorts"]) {
        image = DNYTShortsImage(NO);
    } else if ([token isEqualToString:@"dnyt"]) {
        image = DNYTDownloadTabImage(NO);
    } else {
        image = DNYTTabEditorIcon(token, tab[@"symbol"]);
    }
    cell.imageView.image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    cell.imageView.tintColor = UIColor.labelColor;
    cell.showsReorderControl = indexPath.section == 2;
    return cell;
}

- (void)saveTintColor:(UIColor *)color {
    if (color == nil) return;
    DNYTSetPreferenceObject(@"DNYT.Preference.Tabs.SelectedTintColor", DNYTTintHexFromColor(color));
    NSUInteger row = [[self mainRows] indexOfObject:@"tintColor"];
    if (row != NSNotFound) {
        [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:(NSInteger)row inSection:0]]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
    DNYTRefreshPivotBarBackground();
}

- (void)colorPickerViewController:(UIColorPickerViewController *)viewController
                   didSelectColor:(UIColor *)color
                     continuously:(BOOL)continuously {
    (void)viewController;
    if (!continuously) [self saveTintColor:color];
}

- (void)colorPickerViewControllerDidFinish:(UIColorPickerViewController *)viewController {
    [self saveTintColor:viewController.selectedColor];
}

- (void)toggleChanged:(UISwitch *)sender {
    NSString *key = objc_getAssociatedObject(sender, DNYTTabSwitchKey);
    DNYTSetPreference(key, sender.isOn);
    if ([key isEqualToString:@"DNYT.Preference.Tabs.GlassMode"] ||
        [key isEqualToString:@"DNYT.Preference.Tabs.GlassMinimize"] ||
        [key isEqualToString:@"DNYT.Preference.Tabs.KeepVisible"]) {
        DNYTRefreshPivotBarBackground();
        return;
    }
    DNYTShowRestartNotice(self);
}

- (BOOL)tableView:(UITableView *)tableView
shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    return indexPath.section >= 2;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView
           editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (indexPath.section == 2) return UITableViewCellEditingStyleDelete;
    if (indexPath.section == 3) return UITableViewCellEditingStyleInsert;
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)tableView canMoveRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    return indexPath.section == 2;
}

- (NSIndexPath *)tableView:(UITableView *)tableView
targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)sourceIndexPath
       toProposedIndexPath:(NSIndexPath *)proposedDestinationIndexPath {
    (void)tableView;
    if (proposedDestinationIndexPath.section != 2) {
        return [NSIndexPath indexPathForRow:MAX(0, (NSInteger)self.activeTabs.count - 1) inSection:2];
    }
    return proposedDestinationIndexPath;
}

- (void)tableView:(UITableView *)tableView
moveRowAtIndexPath:(NSIndexPath *)sourceIndexPath
      toIndexPath:(NSIndexPath *)destinationIndexPath {
    (void)tableView;
    NSMutableDictionary *tab = self.activeTabs[(NSUInteger)sourceIndexPath.row];
    [self.activeTabs removeObjectAtIndex:(NSUInteger)sourceIndexPath.row];
    [self.activeTabs insertObject:tab atIndex:(NSUInteger)destinationIndexPath.row];
    [self saveOrder];
    DNYTShowRestartNotice(self);
}

- (void)tableView:(UITableView *)tableView
commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    NSMutableDictionary *tab = editingStyle == UITableViewCellEditingStyleDelete
        ? self.activeTabs[(NSUInteger)indexPath.row]
        : self.inactiveTabs[(NSUInteger)indexPath.row];
    if (editingStyle == UITableViewCellEditingStyleDelete) {
        NSString *key = tab[@"key"];
        BOOL isSettingsRoute =
            [key isEqualToString:@"DNYT.Preference.Tabs.Hidden.DNYTTab"] ||
            [key isEqualToString:@"DNYT.Preference.Tabs.Hidden.Library"];
        if (isSettingsRoute) {
            NSString *other = [key isEqualToString:
                @"DNYT.Preference.Tabs.Hidden.DNYTTab"]
                ? @"DNYT.Preference.Tabs.Hidden.Library"
                : @"DNYT.Preference.Tabs.Hidden.DNYTTab";
            BOOL otherHidden = NO;
            for (NSMutableDictionary *entry in self.inactiveTabs) {
                if ([entry[@"key"] isEqualToString:other]) {
                    otherHidden = YES;
                    break;
                }
            }
            if (otherHidden) {
                [tableView setEditing:NO animated:YES];
                DNYTShowNotice(DNYTLocalized(
                    @"Keep the DNYT or Library tab so settings stay reachable."));
                return;
            }
        }
        [self.activeTabs removeObjectAtIndex:(NSUInteger)indexPath.row];
        [self.inactiveTabs addObject:tab];
    } else if (editingStyle == UITableViewCellEditingStyleInsert) {
        if ([tab[@"token"] isEqualToString:@"customplaylist"] && DNYTCustomPlaylistID().length == 0) {
            [self askForPlaylistThen:^{
                [self tableView:tableView commitEditingStyle:editingStyle forRowAtIndexPath:indexPath];
            }];
            return;
        }
        [self.inactiveTabs removeObjectAtIndex:(NSUInteger)indexPath.row];
        [self.activeTabs addObject:tab];
    }
    DNYTSetPreference(tab[@"key"], editingStyle == UITableViewCellEditingStyleDelete);
    [self saveOrder];
    [tableView reloadSections:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(2, 2)]
             withRowAnimation:UITableViewRowAnimationAutomatic];
    DNYTShowRestartNotice(self);
}

// The Playlist tab: its name and which playlist it opens.
- (void)askForPlaylistThen:(dispatch_block_t)done {
    NSDictionary *names = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"DNYT.Preference.Tabs.Names"];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:DNYTLocalized(@"Playlist Tab")
        message:DNYTLocalized(@"Paste a playlist link. Private playlists work when you're signed in.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = DNYTLocalized(@"Playlist link");
        field.text = DNYTCustomPlaylistID();
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.keyboardType = UIKeyboardTypeURL;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = DNYTLocalized(@"Name");
        field.text = names[@"customplaylist"];
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Save")
        style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
            NSString *playlist = DNYTPlaylistIDFromText(alert.textFields[0].text);
            if (playlist == nil) {
                DNYTShowNotice(DNYTLocalized(@"That isn't a playlist link."));
                return;
            }
            [NSUserDefaults.standardUserDefaults setObject:playlist forKey:DNYTCustomPlaylistKey];
            NSMutableDictionary *updated = [names mutableCopy] ?: [NSMutableDictionary dictionary];
            NSString *name = [alert.textFields[1].text
                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if (name.length == 0) [updated removeObjectForKey:@"customplaylist"];
            else updated[@"customplaylist"] = name;
            [NSUserDefaults.standardUserDefaults setObject:updated forKey:@"DNYT.Preference.Tabs.Names"];
            [NSNotificationCenter.defaultCenter postNotificationName:@"DNYTTabConfigDidChange" object:nil];
            if (done != nil) done();
        }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)saveOrder {
    NSMutableArray *order = [NSMutableArray array];
    for (NSDictionary *tab in self.activeTabs) {
        [order addObject:tab[@"token"]];
    }
    [NSUserDefaults.standardUserDefaults setObject:order forKey:@"DNYT.Preference.Tabs.Order"];
    [NSNotificationCenter.defaultCenter postNotificationName:@"DNYTTabConfigDidChange" object:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSString *row = indexPath.section == 0 ? [self mainRows][(NSUInteger)indexPath.row] : nil;
    if ([row isEqualToString:@"tint"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        DNYTPresentSelectionMenu(self, cell, DNYTLocalized(@"Selected Tab Color"), DNYTTintTitles(),
            DNYTTintIndex(), ^(NSUInteger index) {
                DNYTSetPreferenceObject(@"DNYT.Preference.Tabs.SelectedTint", @(index));
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                DNYTRefreshPivotBarBackground();
            });
        return;
    }
    if ([row isEqualToString:@"frosted"]) {
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        DNYTPresentSelectionMenu(self, cell, DNYTLocalized(@"Frosted Tab Bar"), DNYTFrostedTitles(),
            (NSUInteger)DNYTFrostedTabBarMode(), ^(NSUInteger index) {
                DNYTSetPreferenceObject(@"DNYT.Preference.Tabs.Frosted", @(index));
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                DNYTRefreshPivotBarBackground();
                DNYTShowRestartNotice(self);
            });
        return;
    }
    if ([row isEqualToString:@"tintColor"]) {
        UIColorPickerViewController *picker = [UIColorPickerViewController new];
        picker.title = DNYTLocalized(@"Selected Tab Color");
        picker.supportsAlpha = NO;
        picker.selectedColor = DNYTTintSwatchColor();
        picker.delegate = self;
        [self presentViewController:picker animated:YES completion:nil];
        return;
    }
    if (indexPath.section == 1) {
        NSArray<NSString *> *titles = nil;
        NSArray<NSString *> *values = nil;
        DNYTStartupDestinations(&titles, &values);
        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
        DNYTPresentChoiceMenu(self, cell, @"Default Startup Tab", titles, values,
            @"DNYT.Preference.Tabs.Startup", 0, ^(__unused NSUInteger position) {
                [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                                      withRowAnimation:UITableViewRowAnimationNone];
                DNYTShowRestartNotice(self);
            });
    } else if (indexPath.section == 2) {
        NSMutableDictionary *tab = self.activeTabs[(NSUInteger)indexPath.row];
        NSString *token = tab[@"token"];
        if ([token isEqualToString:@"customplaylist"]) {
            [self askForPlaylistThen:^{
                [self.tableView reloadData];
                DNYTShowRestartNotice(self);
            }];
            return;
        }
        NSDictionary *names = [NSUserDefaults.standardUserDefaults
            dictionaryForKey:@"DNYT.Preference.Tabs.Names"];
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:DNYTLocalized(@"Rename Tab")
            message:DNYTLocalized(@"Leave blank to restore the default name.")
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = tab[@"title"];
            field.text = names[token];
            field.clearButtonMode = UITextFieldViewModeWhileEditing;
        }];
        [alert addAction:[UIAlertAction actionWithTitle:DNYTLocalized(@"Cancel")
            style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction
            actionWithTitle:DNYTLocalized(@"Save")
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
                NSMutableDictionary *updated = [names mutableCopy] ?:
                    [NSMutableDictionary dictionary];
                NSString *value = [alert.textFields.firstObject.text
                    stringByTrimmingCharactersInSet:
                        NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (value.length == 0) {
                    [updated removeObjectForKey:token];
                } else {
                    updated[token] = value;
                }
                [NSUserDefaults.standardUserDefaults setObject:updated
                                                        forKey:@"DNYT.Preference.Tabs.Names"];
                [NSNotificationCenter.defaultCenter
                    postNotificationName:@"DNYTTabConfigDidChange"
                    object:nil];
                [self.tableView reloadData];
            }]];
        [self presentViewController:alert animated:YES completion:nil];
    }
}

@end
