#import "../../DNYT.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>

static IMP OriginalImageNamedBundleTraits;
static IMP OriginalImageNamedBundle;

static NSBundle *DNYTInnertubeBundle(void) {
    NSBundle *main = NSBundle.mainBundle;
    NSArray<NSString *> *paths = @[
        [main.resourcePath stringByAppendingPathComponent:@"Innertube_Resources.bundle"],
        [main.resourcePath stringByAppendingPathComponent:@"Frameworks/Module_Framework.framework/Innertube_Resources.bundle"]
    ];
    for (NSString *path in paths) {
        NSBundle *bundle = [NSBundle bundleWithPath:path];
        if (bundle != nil) {
            return bundle;
        }
    }
    return nil;
}

static NSString *DNYTPremiumName(NSString *name,
                                    UITraitCollection *traits) {
    BOOL darkName = [name.lowercaseString containsString:@"dark"];
    BOOL darkMode = NO;
    if (@available(iOS 13.0, *)) {
        darkMode = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
    }
    return darkName || darkMode
        ? @"youtube_premium_logo_white"
        : @"youtube_premium_logo";
}

static BOOL DNYTShouldReplaceLogo(NSString *name) {
    if (!DNYTFeatureEnabled(@"DNYT.Preference.Navigation.PremiumLogo") ||
        ![name isKindOfClass:NSString.class]) {
        return NO;
    }
    NSString *lower = name.lowercaseString;
    return [lower containsString:@"youtube_logo"] &&
        ![lower containsString:@"premium"];
}

static UIImage *DNYTImageNamedBundleTraits(id receiver,
                                              SEL selector,
                                              NSString *name,
                                              NSBundle *bundle,
                                              UITraitCollection *traits) {
    if (OriginalImageNamedBundleTraits == NULL) {
        return nil;
    }
    UIImage *(*original)(id, SEL, NSString *, NSBundle *, UITraitCollection *) =
        (UIImage *(*)(id, SEL, NSString *, NSBundle *, UITraitCollection *))
            OriginalImageNamedBundleTraits;
    if (DNYTShouldReplaceLogo(name)) {
        NSBundle *resources = DNYTInnertubeBundle() ?: bundle;
        UIImage *premium = original(
            receiver,
            selector,
            DNYTPremiumName(name, traits),
            resources,
            traits
        );
        if (premium != nil) {
            return premium;
        }
    }
    return original(receiver, selector, name, bundle, traits);
}

static UIImage *DNYTImageNamedBundle(id receiver,
                                       SEL selector,
                                       NSString *name,
                                       NSBundle *bundle) {
    if (OriginalImageNamedBundle == NULL) {
        return nil;
    }
    UIImage *(*original)(id, SEL, NSString *, NSBundle *) =
        (UIImage *(*)(id, SEL, NSString *, NSBundle *))OriginalImageNamedBundle;
    if (DNYTShouldReplaceLogo(name)) {
        NSBundle *resources = DNYTInnertubeBundle() ?: bundle;
        UIImage *premium = original(
            receiver,
            selector,
            DNYTPremiumName(name, UIScreen.mainScreen.traitCollection),
            resources
        );
        if (premium != nil) {
            return premium;
        }
    }
    return original(receiver, selector, name, bundle);
}

void DNYTInstallPremiumLogoHooks(void) {
    DNYTInstallClassHook(@"UIImage",
                           @"imageNamed:inBundle:compatibleWithTraitCollection:",
                           (IMP)DNYTImageNamedBundleTraits,
                           &OriginalImageNamedBundleTraits);
    DNYTInstallClassHook(@"UIImage",
                           @"imageNamed:inBundle:",
                           (IMP)DNYTImageNamedBundle,
                           &OriginalImageNamedBundle);
}
