#import "DNYTAppIconController.h"
#import "../UI/OverlayButtonHost.h"
#import <objc/message.h>
#import "../DNYT.h"
#import "../Runtime/Localization.h"
#import "../Runtime/Preferences.h"
#import "../UI/Assets.h"
#import "../Features/Downloads/DownloadLog.h"

// Names for the icons YouTube shipped in December 2026; any it adds later show as "Icon N".
static NSString *DNYTAppIconName(NSString *key) {
    NSDictionary *known = @{@"icon1": @"Neon", @"icon2": @"Paint", @"icon3": @"Chrome", @"icon4": @"Fur",
                            @"icon5": @"Ink", @"icon6": @"Classic", @"icon7": @"Retro TV"};
    if (known[key] != nil) return DNYTLocalized(known[key]);
    NSString *number = [key stringByTrimmingCharactersInSet:NSCharacterSet.letterCharacterSet];
    return [NSString stringWithFormat:@"%@ %@", DNYTLocalized(@"Icon"), number.length ? number : key];
}

static NSDictionary *DNYTIconsEntry(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    NSDictionary *ipad = info[@"CFBundleIcons~ipad"];
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad && [ipad isKindOfClass:NSDictionary.class]) {
        return ipad;
    }
    NSDictionary *phone = info[@"CFBundleIcons"];
    return [phone isKindOfClass:NSDictionary.class] ? phone : @{};
}

// Alternate icon keys in Info.plist order-independent natural order (icon1, icon2, ... icon10).
static NSArray<NSString *> *DNYTAlternateIconKeys(void) {
    NSDictionary *alternates = DNYTIconsEntry()[@"CFBundleAlternateIcons"];
    if (![alternates isKindOfClass:NSDictionary.class]) return @[];
    return [alternates.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [a compare:b options:NSNumericSearch];
    }];
}

static UIImage *DNYTIconImage(NSString *_Nullable key) {
    NSArray *files = nil;
    if (key.length != 0) {
        files = DNYTIconsEntry()[@"CFBundleAlternateIcons"][key][@"CFBundleIconFiles"];
    } else {
        NSDictionary *primary = DNYTIconsEntry()[@"CFBundlePrimaryIcon"];
        NSString *name = primary[@"CFBundleIconName"];
        UIImage *image = name.length ? [UIImage imageNamed:name] : nil;
        if (image != nil) return image;
        files = primary[@"CFBundleIconFiles"];
    }
    for (NSString *file in [files isKindOfClass:NSArray.class] ? files.reverseObjectEnumerator.allObjects : @[]) {
        UIImage *image = [UIImage imageNamed:file];
        if (image != nil) return image;
    }
    return key.length ? [UIImage imageNamed:key] : nil;
}

NSString *const DNYTAppIconKey = @"DNYT.AppIcon";

// Some installs change the icon fine but always report nil, so remember the pick too.
static NSString *const DNYTPickedIconKey = @"DNYT.AppIconName";

static NSString *DNYTCurrentIconKey(void) {
    NSString *current = UIApplication.sharedApplication.alternateIconName;
    if (current.length) return current;
    NSString *picked = [NSUserDefaults.standardUserDefaults stringForKey:DNYTPickedIconKey];
    return [DNYTAlternateIconKeys() containsObject:picked] ? picked : @"";
}

NSString *DNYTCurrentAppIconTitle(void) {
    NSString *current = DNYTCurrentIconKey();
    return current.length ? DNYTAppIconName(current) : DNYTLocalized(@"Default");
}

// The icon at row size with iOS's rounded corners; the one in use gets a check badge.
static UIImage *DNYTIconRowImage(NSString *key, BOOL current) {
    UIImage *image = DNYTIconImage(key);
    const CGFloat side = 28.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side + 4.0, side + 4.0)];
    UIImage *drawn = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        CGRect frame = CGRectMake(0, 2.0, side, side);
        UIBezierPath *clip = [UIBezierPath bezierPathWithRoundedRect:frame cornerRadius:side * 0.225];
        CGContextSaveGState(UIGraphicsGetCurrentContext());
        [clip addClip];
        if (image != nil) [image drawInRect:frame];
        else { [UIColor.systemGrayColor setFill]; UIRectFill(frame); }
        CGContextRestoreGState(UIGraphicsGetCurrentContext());
        if (current) {
            CGRect badge = CGRectMake(side - 10.0, side - 8.0, 14.0, 14.0);
            [UIColor.blackColor setFill];
            [[UIBezierPath bezierPathWithOvalInRect:CGRectInset(badge, -1.5, -1.5)] fill];
            [DNYTAccentColor() setFill];
            [[UIBezierPath bezierPathWithOvalInRect:badge] fill];
            UIImage *check = [[UIImage systemImageNamed:@"checkmark"
                withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:7.0 weight:UIImageSymbolWeightBold]]
                imageWithTintColor:UIColor.whiteColor renderingMode:UIImageRenderingModeAlwaysOriginal];
            [check drawInRect:CGRectInset(badge, 3.5, 3.5)];
        }
    }];
    return [drawn imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

void DNYTPresentAppIconMenu(UIViewController *presenter, void (^changed)(void)) {
    Class actionClass = NSClassFromString(@"YTActionSheetAction");
    SEL makeAction = NSSelectorFromString(@"actionWithTitle:iconImage:style:handler:");
    id sheet = [actionClass respondsToSelector:makeAction] ? DNYTMakeSheet(nil, nil) : nil;
    if (sheet == nil) return;
    NSString *current = DNYTCurrentIconKey();
    NSArray<NSString *> *keys = [@[@""] arrayByAddingObjectsFromArray:DNYTAlternateIconKeys()];
    NSMutableDictionary<NSString *, UIImage *> *images = [NSMutableDictionary dictionary];
    for (NSString *key in keys) {
        NSString *title = key.length ? DNYTAppIconName(key) : DNYTLocalized(@"Default");
        images[title] = DNYTIconRowImage(key, [key isEqualToString:current]);
        dispatch_block_t pick = ^{
            UIApplication *app = UIApplication.sharedApplication;
            if ([DNYTCurrentIconKey() isEqualToString:key]) return;
            [app setAlternateIconName:key.length ? key : nil completionHandler:^(NSError *error) {
                DNYTDownloadLog(@"icon", @"set %@ error=%@", key.length ? key : @"default",
                                  error.localizedDescription ?: @"none");
                if (error == nil) {
                    [NSUserDefaults.standardUserDefaults setObject:key forKey:DNYTPickedIconKey];
                }
                if (changed != nil) dispatch_async(dispatch_get_main_queue(), changed);
            }];
        };
        // This constructor can turn off YouTube's automatic icon tint, so the icons keep their colours.
        SEL coloured = NSSelectorFromString(@"actionWithTitle:titleColor:iconImage:iconColor:"
                                            "disableAutomaticButtonColor:accessibilityIdentifier:handler:");
        id action = [actionClass respondsToSelector:coloured]
            ? ((id (*)(id, SEL, id, id, id, id, BOOL, id, id))objc_msgSend)(
                actionClass, coloured, title, UIColor.labelColor, images[title], nil, YES, nil, pick)
            : ((id (*)(id, SEL, id, id, NSInteger, id))objc_msgSend)(
                actionClass, makeAction, title, images[title], 0, pick);
        SEL addAction = NSSelectorFromString(@"addAction:");
        if ([sheet respondsToSelector:addAction]) ((void (*)(id, SEL, id))objc_msgSend)(sheet, addAction, action);
    }
    DNYTSetSheetRowImages(images);
    DNYTShowSheet(sheet, presenter);
}
