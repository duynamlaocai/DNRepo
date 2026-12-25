#import "../../DNYT.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>

// Update Alerts: once a day, ask GitHub which release is the latest and say so
// when it's newer than this build. github.com/<repo>/releases/latest redirects
// to the newest tag, which avoids the API and its 60 requests an hour limit.

static NSString * const DNYTUpdateAlertsKey = @"DNYT.Preference.App.UpdateAlerts";
static NSString * const DNYTUpdateLastCheckKey = @"DNYT.State.UpdateLastCheck";
static NSString * const DNYTUpdateShownVersionKey = @"DNYT.State.UpdateShownVersion";
static NSString * const DNYTLatestReleaseURL = @"https://github.com/duynamlaocai/DNRepo/releases/latest";
static const NSTimeInterval DNYTUpdateCheckInterval = 24.0 * 60.0 * 60.0;

static BOOL DNYTUpdateCheckRunning;

static void DNYTShowUpdateAlert(NSString *latest, NSURL *page, NSInteger attempt) {
    NSString *title = DNYTLocalized(@"Update Available");
    NSString *message = [NSString stringWithFormat:DNYTLocalized(@"DNYT %@ is out. You have %@."),
                         latest, DNYTVersion];
    BOOL shown = DNYTShowYouTubeConfirmation(title, message, DNYTLocalized(@"View"), ^{
        [UIApplication.sharedApplication openURL:page options:@{} completionHandler:nil];
    });
    if (shown) {
        [NSUserDefaults.standardUserDefaults setObject:latest forKey:DNYTUpdateShownVersionKey];
        DNYTDebugLog(@"update", @"showed alert for %@", latest);
        return;
    }
    // YouTube's dialog isn't ready yet right after launch; try a few more times.
    if (attempt >= 5) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        DNYTShowUpdateAlert(latest, page, attempt + 1);
    });
}

static void DNYTCheckForUpdate(void) {
    if (!DNYTMasterEnabled() || !DNYTFeatureEnabled(DNYTUpdateAlertsKey) || DNYTUpdateCheckRunning) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDate *last = [defaults objectForKey:DNYTUpdateLastCheckKey];
    if ([last isKindOfClass:NSDate.class] && -last.timeIntervalSinceNow < DNYTUpdateCheckInterval) return;
    DNYTUpdateCheckRunning = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:DNYTLatestReleaseURL]];
    request.HTTPMethod = @"HEAD";
    request.timeoutInterval = 15.0;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(__unused NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DNYTUpdateCheckRunning = NO;
            // The redirect lands on .../releases/tag/v1.2.3.
            NSURL *page = response.URL;
            NSString *tag = page.lastPathComponent;
            if (error != nil || ![page.path containsString:@"/releases/tag/"] || tag.length == 0) {
                DNYTDebugLog(@"update", @"check failed: %@", error.localizedDescription ?: page.absoluteString);
                return;
            }
            [defaults setObject:NSDate.date forKey:DNYTUpdateLastCheckKey];
            NSString *latest = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
            BOOL newer = [latest compare:DNYTVersion options:NSNumericSearch] == NSOrderedDescending;
            BOOL alreadyShown = [[defaults stringForKey:DNYTUpdateShownVersionKey] isEqualToString:latest];
            DNYTDebugLog(@"update", @"latest=%@ current=%@ newer=%d shown=%d", latest, DNYTVersion, newer, alreadyShown);
            if (newer && !alreadyShown) DNYTShowUpdateAlert(latest, page, 0);
        });
    }] resume];
}

void DNYTInstallUpdateCheck(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            // Give the home screen a moment before any alert.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ DNYTCheckForUpdate(); });
        }];
    });
}
