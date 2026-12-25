#import "Preferences.h"
#import "Localization.h"
#import "../Features/Downloads/SABRDownloader.h"

#import <UIKit/UIKit.h>

NSString * const DNYTMasterEnabledKey = @"DNYT.Preference.Enabled";
NSString * const DNYTOLEDKey = @"DNYT.Preference.Appearance.OLED";
NSString * const DNYTNoAdsKey = @"DNYT.Preference.Ads.Blocking";
NSString * const DNYTSponsorBlockKey = @"DNYT.Preference.SponsorBlock.Enabled";
NSString * const DNYTDownloadKey = @"DNYT.Preference.Downloads.Enabled";
NSString * const DNYTBackgroundPlaybackKey = @"DNYT.Preference.Playback.BackgroundAudio";
NSString * const DNYTPiPKey = @"DNYT.Preference.Player.PiP";
NSString * const DNYTPiPButtonOnlyKey = @"DNYT.Preference.Player.PiPButtonOnly";
NSString * const DNYTFullscreenOrientationKey = @"DNYT.Preference.Player.FullscreenOrientation";
NSString * const DNYTSpeedKey = @"DNYT.Preference.Player.SpeedControls";
NSString * const DNYTLoopKey = @"DNYT.Preference.Player.Loop";
NSString * const DNYTSleepTimerKey = @"DNYT.Preference.Player.SleepTimer";
NSString * const DNYTPreferencesDidChangeNotification =
    @"DNYTPreferencesDidChangeNotification";

static NSUserDefaults *DNYTDefaults(void) {
    return NSUserDefaults.standardUserDefaults;
}

static void DNYTAnnouncePreferenceChange(NSString *key) {
    if (key.length == 0) return;
    if ([key isEqualToString:@"DNYT.Preference.Language"]) {
        DNYTResetLocalizationCache();
    }
    void (^post)(void) = ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:DNYTPreferencesDidChangeNotification
                          object:nil
                        userInfo:@{@"key": key}];
    };
    if (NSThread.isMainThread) {
        post();
    } else {
        dispatch_async(dispatch_get_main_queue(), post);
    }
}

// Audio Track replaced the Original Audio switch (up to 1.3.1): on becomes Original
// Audio, off becomes Default. A track chosen since then wins.
void DNYTMigrateAudioTrack(void) {
    NSString *legacy = @"DNYT.Preference.Playback.OriginalAudio";
    NSString *current = @"DNYT.Preference.Playback.AudioTrack";
    if ([DNYTDefaults() objectForKey:legacy] == nil) return;
    if ([DNYTDefaults() objectForKey:current] == nil) {
        [DNYTDefaults() setInteger:[DNYTDefaults() boolForKey:legacy] ? 1 : 0 forKey:current];
    }
    [DNYTDefaults() removeObjectForKey:legacy];
}

void DNYTRegisterDefaults(void) {
    id legacyBrightnessSide = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Gestures.BrightnessSide"];
    id legacyVolumeSide = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Gestures.VolumeSide"];
    BOOL hasLeftAction = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Gestures.LeftAction"] != nil;
    BOOL hasRightAction = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Gestures.RightAction"] != nil;
    id legacyDownloadButton = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Downloads.Enabled"];
    BOOL hasPlacement = [DNYTDefaults()
        objectForKey:@"DNYT.Preference.Downloads.Placement"] != nil;
    [DNYTDefaults() registerDefaults:@{
        DNYTMasterEnabledKey: @YES,
        DNYTNoAdsKey: @YES,
        @"DNYT.Preference.Tabs.DuoNativeBar": @NO,
        @"DNYT.Preference.Player.DuoDeskSplit": @NO,
        @"DNYT.Preference.Player.DuoStatusBarHidden": @NO,
        DNYTOLEDKey: @NO,
        DNYTDownloadKey: @NO,
        DNYTBackgroundPlaybackKey: @YES,
        DNYTPiPKey: @NO,
        DNYTPiPButtonOnlyKey: @NO,
        @"DNYT.Preference.Player.PiPCaptions": @NO,
        DNYTSpeedKey: @YES,
        DNYTLoopKey: @NO,
        @"DNYT.Preference.Player.QualityButton": @YES,
        @"DNYT.Preference.Player.QualityButtonStyle": @0,
        @"DNYT.Preference.Player.SpeedButtonStyle": @1,
        @"DNYT.Preference.Playback.YouThereDisabled": @NO,
        @"DNYT.Preference.Playback.BlockHeartbeat": @NO,
        @"DNYT.Preference.Player.AutoFullscreen": @NO,
        @"DNYT.Preference.Player.AutoFullscreenDuoOpenOnly": @NO,
        @"DNYT.Preference.Player.FullscreenOnUnfold": @NO,
        DNYTFullscreenOrientationKey: @(DNYTFullscreenOrientationNeither),
        @"DNYT.Preference.Player.ExitFullscreenAtEnd": @NO,
        @"DNYT.Preference.Shorts.SpeedButton": @NO,
        @"DNYT.Preference.Player.PortraitFullscreen": @NO,
        @"DNYT.Preference.Player.NotchSafeVideo": @NO,
        @"DNYT.Preference.Player.DuoAvoidCameraHole": @NO,
        @"DNYT.Preference.Player.AmbientDisabled": @NO,
        @"DNYT.Preference.Feed.AISummariesHidden": @NO,
        @"DNYT.Preference.Gestures.SwipeToSeek": @NO,
        @"DNYT.Preference.Gestures.SwipeSeekRange": @90,
        @"DNYT.Preference.Gestures.SwipeSeekWholeLimit": @0,
        @"DNYT.Preference.Playback.CustomDoubleTap": @NO,
        @"DNYT.Preference.Playback.TapToSeek": @NO,
        @"DNYT.Preference.Sharing.NativeSheet": @NO,
        @"DNYT.Preference.Playback.OpenPaused": @NO,
        @"DNYT.Preference.Playback.Transcript": @NO,
        @"DNYT.Preference.Downloads.Subtitles": @NO,
        @"DNYT.Preference.Playback.CaptionLanguage": @"",
        @"DNYT.Preference.Shorts.PinchFullscreen": @NO,
        @"DNYT.Preference.Shorts.RemixHidden": @NO,
        @"DNYT.Preference.Shorts.ShareHidden": @NO,
        @"DNYT.Preference.Shorts.SaveHidden": @NO,
        @"DNYT.Preference.Downloads.PlaylistEnabled": @NO,
        @"DNYT.Preference.Downloads.Placement": @0,
        @"DNYT.Preference.Shorts.CommentsHidden": @NO,
        @"DNYT.Preference.Shorts.LikeHidden": @NO,
        @"DNYT.Preference.Shorts.TopTitleHidden": @NO,
        @"DNYT.Preference.Shorts.TopAskHidden": @NO,
        @"DNYT.Preference.Shorts.TopMuteHidden": @NO,
        @"DNYT.Preference.Shorts.SoundHidden": @NO,
        @"DNYT.Preference.Shorts.AskHidden": @NO,
        @"DNYT.Preference.Shorts.LensHidden": @NO,
        @"DNYT.Preference.Shorts.LiveHidden": @NO,
        @"DNYT.Preference.Shorts.PostsHidden": @NO,
        @"DNYT.Preference.Shorts.DownloadPosition": @0,
        @"DNYT.Preference.Overlay.ProductsHidden": @NO,
        @"DNYT.Preference.Player.HoldSpeedSwipe": @NO,
        @"DNYT.Preference.Shorts.AutoScrollWaitForComments": @NO,
        @"DNYT.Preference.Shorts.DownloadHiddenFullscreen": @NO,
        @"DNYT.Preference.Overlay.MoreVideosHidden": @NO,
        @"DNYT.Preference.Fullscreen.LikeHidden": @NO,
        @"DNYT.Preference.Fullscreen.DislikeHidden": @NO,
        @"DNYT.Preference.Fullscreen.CommentsHidden": @NO,
        @"DNYT.Preference.Fullscreen.SaveHidden": @NO,
        @"DNYT.Preference.Fullscreen.ShareHidden": @NO,
        @"DNYT.Preference.Fullscreen.AskHidden": @NO,
        @"DNYT.Preference.Fullscreen.OverflowHidden": @NO,
        @"DNYT.Preference.Feed.CommunityPostsHidden": @NO,
        @"DNYT.Preference.Feed.ChannelPostsKept": @NO,
        @"DNYT.Preference.Feed.HorizontalShelvesHidden": @NO,
        @"DNYT.Preference.Feed.MixesHidden": @NO,
        @"DNYT.Preference.Feed.MembersOnlyHidden": @NO,
        @"DNYT.Preference.Feed.HomeLiveHidden": @NO,
        @"DNYT.Preference.Feed.UpcomingHidden": @NO,
        @"DNYT.Preference.Feed.PlayablesHidden": @NO,
        @"DNYT.Preference.Navigation.MessagesHidden": @NO,
        @"DNYT.Preference.Navigation.HoldSearchOpenLink": @NO,
        @"DNYT.Preference.ActionBar.LikeHidden": @NO,
        @"DNYT.Preference.ActionBar.DislikeHidden": @NO,
        @"DNYT.Preference.ActionBar.ReturnDislike": @NO,
        @"DNYT.Preference.ActionBar.ReturnDislikeVotes": @NO,
        @"DNYT.Preference.Shorts.DislikeCount": @NO,
        @"DNYT.Preference.ActionBar.ShareHidden": @NO,
        @"DNYT.Preference.ActionBar.DownloadHidden": @NO,
        @"DNYT.Preference.ActionBar.SaveHidden": @NO,
        @"DNYT.Preference.ActionBar.ClipHidden": @NO,
        @"DNYT.Preference.ActionBar.RemixHidden": @NO,
        @"DNYT.Preference.ActionBar.ThanksHidden": @NO,
        @"DNYT.Preference.ActionBar.HypeHidden": @NO,
        @"DNYT.Preference.ActionBar.ReportHidden": @NO,
        @"DNYT.Preference.ActionBar.AskHidden": @NO,
        @"DNYT.Preference.ActionBar.OverflowHidden": @NO,
        @"DNYT.Preference.Overlay.FullscreenActionsHidden": @NO,
        @"DNYT.Preference.Player.HoldSpeedEnabled": @NO,
        @"DNYT.Preference.Player.HoldSpeedRate": @2.0,
        @"DNYT.Preference.Gestures.LandscapeOnly": @NO,
        @"DNYT.Preference.Profiles.Preview": @YES,
        @"DNYT.Preference.Posts.SaveImage": @YES,
        @"DNYT.Preference.Downloads.SaveLocation": @0,
        @"DNYT.Preference.Appearance.LaunchAnimationDisabled": @NO,
        @"DNYT.Preference.Appearance.ClassicFont": @NO,
        @"DNYT.Preference.Overlay.CommentGIFsHidden": @NO,
        @"DNYT.Preference.Player.StartRate": @0,
        @"DNYT.Preference.Player.CustomRate": @1.5,
        @"DNYT.Preference.Playback.DoubleTapSeconds": @10.0,
        @"DNYT.Preference.Gestures.HoldSeekSeconds": @10.0,
        @"DNYT.Preference.Gestures.VolumeSide": @2,
        @"DNYT.Preference.Gestures.BrightnessSide": @2,
        @"DNYT.Preference.Gestures.Enabled": @NO,
        @"DNYT.Preference.Gestures.ActivationArea": @20.0,
        @"DNYT.Preference.Gestures.LeftAction": @0,
        @"DNYT.Preference.Gestures.RightAction": @0,
        @"DNYT.Preference.Gestures.HUDEnabled": @YES,
        @"DNYT.Preference.Gestures.HUDSize": @1,
        @"DNYT.Preference.Gestures.HUDPosition": @0,
        @"DNYT.Preference.Tabs.Startup": @"",
        @"DNYT.Preference.Feed.HomeTabsHidden": @NO,
        @"DNYT.Preference.Feed.SubscriptionsChannelsHidden": @NO,
        @"DNYT.Preference.Shorts.LimitEnabled": @NO,
        @"DNYT.Preference.Shorts.FeedHidden": @NO,
        @"DNYT.Preference.Shorts.HomeKept": @NO,
        @"DNYT.Preference.Shorts.SubscriptionsKept": @NO,
        @"DNYT.Preference.Shorts.SearchKept": @NO,
        @"DNYT.Preference.Shorts.ChannelsKept": @NO,
        @"DNYT.Preference.Playback.HLSMode": @NO,
        @"DNYT.Preference.Playback.AutoDubsSkipped": @NO,
        @"DNYT.Preference.Playback.AudioLanguage": @"",
        // Playback.AudioTrack is left out on purpose: moving Original Audio over needs to see it unset.
        @"DNYT.Preference.Playback.Fix": @NO,
        @"DNYT.Preference.Shorts.LimitCount": @20,
        @"DNYT.Preference.Tabs.FrostedHidden": @NO,
        @"DNYT.Preference.Tabs.GlassMinimize": @NO,
        @"DNYT.Preference.Tabs.KeepVisible": @NO,
        @"DNYT.Preference.Tabs.SelectedTint": @0,
        @"DNYT.Preference.Glass.Menus": @NO,
        @"DNYT.Preference.Glass.Notices": @NO,
        @"DNYT.Preference.Glass.Player": @NO,
        @"DNYT.Preference.Playback.WiFiQuality": @0,
        @"DNYT.Preference.Playback.CellularQuality": @0,
        @"DNYT.Preference.Playback.AirPlayWiFiQuality": @(-1),
        @"DNYT.Preference.Playback.AirPlayCellularQuality": @(-1),
        @"DNYT.Preference.Playback.LowPowerQuality": @(-1),
        @"DNYT.Preference.SponsorBlock.Mode": @0,
        @"DNYT.Preference.SponsorBlock.SkipAlertSeconds": @4.0,
        @"DNYT.Preference.SponsorBlock.UnskipAlertSeconds": @4.0,
        @"DNYT.Preference.SponsorBlock.PrivateLookups": @NO,
        @"DNYT.Preference.Downloads.ClearOnStartup": @NO,
        @"DNYT.Preference.Tabs.Hidden.Create": @YES,
        @"DNYT.Preference.Tabs.Hidden.Music": @YES,
        @"DNYT.Preference.Tabs.Hidden.Live": @YES,
        @"DNYT.Preference.Tabs.Hidden.Gaming": @YES,
        @"DNYT.Preference.Tabs.Hidden.News": @YES,
        @"DNYT.Preference.Tabs.Hidden.Posts": @YES,
        @"DNYT.Preference.Tabs.Hidden.Sports": @YES,
        @"DNYT.Preference.Tabs.Hidden.Learning": @YES,
        @"DNYT.Preference.Tabs.Hidden.Fashion": @YES,
        @"DNYT.Preference.Tabs.Hidden.Playlists": @YES,
        @"DNYT.Preference.Tabs.Hidden.Movies": @YES,
        @"DNYT.Preference.Tabs.Hidden.Courses": @YES,
        @"DNYT.Preference.Tabs.Hidden.Playables": @YES,
        @"DNYT.Preference.Tabs.Hidden.Hype": @YES,
        @"DNYT.Preference.Tabs.Hidden.History": @YES,
        @"DNYT.Preference.Tabs.Hidden.Notifs": @YES,
        @"DNYT.Preference.Tabs.Hidden.WatchLater": @YES,
        @"DNYT.Preference.Tabs.Hidden.CustomPlaylist": @YES,
        @"DNYT.Preference.Tabs.Order": @[@"home", @"shorts", @"subscriptions", @"library", @"dnyt"]
    }];
    if (!hasPlacement && [legacyDownloadButton boolValue]) {
        [DNYTDefaults() setInteger:1
                              forKey:@"DNYT.Preference.Downloads.Placement"];
    }
    if ((!hasLeftAction || !hasRightAction) &&
        (legacyBrightnessSide != nil || legacyVolumeSide != nil)) {
        NSInteger brightness = legacyBrightnessSide != nil
            ? [legacyBrightnessSide integerValue] : 2;
        NSInteger volume = legacyVolumeSide != nil
            ? [legacyVolumeSide integerValue] : 2;
        BOOL leftBrightness = brightness == 1;
        BOOL rightBrightness = brightness == 0;
        BOOL leftVolume = volume == 1 || volume == 3;
        BOOL rightVolume = volume == 0 || volume == 3;
        NSInteger leftAction = leftBrightness && leftVolume
            ? 3 : (leftVolume ? 2 : (leftBrightness ? 1 : 0));
        NSInteger rightAction = rightBrightness && rightVolume
            ? 3 : (rightVolume ? 2 : (rightBrightness ? 1 : 0));
        if (!hasLeftAction) {
            [DNYTDefaults() setInteger:leftAction
                                  forKey:@"DNYT.Preference.Gestures.LeftAction"];
        }
        if (!hasRightAction) {
            [DNYTDefaults() setInteger:rightAction
                                   forKey:@"DNYT.Preference.Gestures.RightAction"];
        }
    }
    [DNYTDefaults() setBool:YES forKey:DNYTMasterEnabledKey];
    DNYTMigrateAudioTrack();
    if ([DNYTDefaults() objectForKey:@"DNYT.Preference.Shorts.ProductsHidden"] != nil) {
        if ([DNYTDefaults() boolForKey:@"DNYT.Preference.Shorts.ProductsHidden"]) {
            [DNYTDefaults() setBool:YES
                               forKey:@"DNYT.Preference.Overlay.ProductsHidden"];
        }
        [DNYTDefaults() removeObjectForKey:@"DNYT.Preference.Shorts.ProductsHidden"];
    }
    if ([DNYTDefaults() boolForKey:@"DNYT.Preference.Downloads.ClearOnStartup"]) {
        NSDate *lastClear = [DNYTDefaults() objectForKey:@"DNYT.Preference.Downloads.LastCacheClear"];
        if (![lastClear isKindOfClass:NSDate.class] ||
            -lastClear.timeIntervalSinceNow >= 86400.0) {
            NSURL *cache = [DNYTApplicationSupportDirectory()
                URLByAppendingPathComponent:@"Cache"
                                isDirectory:YES];
            [NSFileManager.defaultManager removeItemAtURL:cache error:nil];
            DNYTPurgeSystemCaches();
            [DNYTDefaults() setObject:NSDate.date
                                 forKey:@"DNYT.Preference.Downloads.LastCacheClear"];
        }
    }
    DNYTPurgeDownloadScratch(NO);
}

NSInteger DNYTDownloadPlacement(void) {
    return [DNYTDefaults() integerForKey:@"DNYT.Preference.Downloads.Placement"];
}

BOOL DNYTDownloadsEnabled(void) {
    return DNYTDownloadPlacement() != 0;
}

BOOL DNYTMasterEnabled(void) {
    return YES;
}

BOOL DNYTFeatureEnabled(NSString *key) {
    if (!DNYTMasterEnabled() || key.length == 0) {
        return NO;
    }
    return [DNYTDefaults() boolForKey:key];
}

BOOL DNYTOLEDActive(UITraitCollection *traits) {
    if (!DNYTFeatureEnabled(DNYTOLEDKey)) {
        return NO;
    }
    UITraitCollection *current = traits;
    if (current == nil) {
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class] ||
                scene.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *window in ((UIWindowScene *)scene).windows) {
                if (window.isKeyWindow) {
                    current = window.traitCollection;
                    break;
                }
            }
            if (current != nil) break;
        }
    }
    current = current ?: UIScreen.mainScreen.traitCollection;
    return current.userInterfaceStyle == UIUserInterfaceStyleDark;
}

UIColor *DNYTInterfaceBackgroundColor(UITraitCollection *traits) {
    if (DNYTOLEDActive(traits)) return UIColor.blackColor;
    UIUserInterfaceStyle style = traits.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) {
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    }
    return style == UIUserInterfaceStyleDark
        ? [UIColor colorWithWhite:0.075 alpha:1.0]
        : UIColor.whiteColor;
}

UIColor *DNYTInterfaceSurfaceColor(UITraitCollection *traits) {
    if (DNYTOLEDActive(traits)) {
        return UIColor.blackColor;
    }
    UIUserInterfaceStyle style = traits.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) {
        style = UIScreen.mainScreen.traitCollection.userInterfaceStyle;
    }
    return style == UIUserInterfaceStyleDark
        ? [UIColor colorWithWhite:0.16 alpha:1.0]
        : [UIColor colorWithWhite:0.95 alpha:1.0];
}

BOOL DNYTSponsorBlockEnabled(void) {
    if (!DNYTMasterEnabled()) {
        return NO;
    }

    return [DNYTDefaults() boolForKey:DNYTSponsorBlockKey];
}

void DNYTSetPreference(NSString *key, BOOL enabled) {
    if (key.length == 0) {
        return;
    }

    if ([key isEqualToString:DNYTMasterEnabledKey]) {
        [DNYTDefaults() setBool:YES forKey:key];
        DNYTAnnouncePreferenceChange(key);
        return;
    }
    [DNYTDefaults() setBool:enabled forKey:key];
    DNYTAnnouncePreferenceChange(key);
}

id DNYTPreferenceObject(NSString *key) {
    if (key.length == 0) {
        return nil;
    }
    return [DNYTDefaults() objectForKey:key];
}

void DNYTSetPreferenceObject(NSString *key, id value) {
    if (key.length == 0) {
        return;
    }
    if (value == nil) {
        [DNYTDefaults() removeObjectForKey:key];
    } else {
        [DNYTDefaults() setObject:value forKey:key];
    }
    DNYTAnnouncePreferenceChange(key);
}

static NSString *DNYTRelativeStoragePath(NSURL *URL, NSURL *baseURL) {
    NSString *path = URL.URLByResolvingSymlinksInPath.path.stringByStandardizingPath;
    NSString *base = baseURL.URLByResolvingSymlinksInPath.path.stringByStandardizingPath;
    NSString *prefix = [base stringByAppendingString:@"/"];
    if (![path hasPrefix:prefix]) return nil;
    return [path substringFromIndex:prefix.length];
}

static void DNYTRepairDownloads(NSURL *root) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *downloads = [root URLByAppendingPathComponent:@"Downloads" isDirectory:YES];
    NSArray<NSURL *> *items = [[manager enumeratorAtURL:downloads
        includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                           options:0 errorHandler:nil] allObjects];
    for (NSURL *source in items) {
        NSNumber *directory = nil;
        [source getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
        if (directory.boolValue) continue;
        NSString *relative = DNYTRelativeStoragePath(source, downloads);
        NSArray<NSString *> *components = relative.pathComponents;
        NSUInteger categoryIndex = NSNotFound;
        NSString *category = nil;
        for (NSUInteger index = 0; index < components.count; index++) {
            for (NSString *candidate in @[@"Video", @"Audio", @"Shorts"]) {
                if ([components[index] caseInsensitiveCompare:candidate] == NSOrderedSame) {
                    categoryIndex = index;
                    category = candidate;
                    break;
                }
            }
            if (categoryIndex != NSNotFound) break;
        }
        if (categoryIndex == NSNotFound || categoryIndex + 1 >= components.count) continue;
        NSURL *target = [downloads URLByAppendingPathComponent:category isDirectory:YES];
        for (NSUInteger index = categoryIndex + 1; index < components.count; index++) {
            target = [target URLByAppendingPathComponent:components[index]];
        }
        if ([source.URLByResolvingSymlinksInPath.path
                isEqualToString:target.URLByResolvingSymlinksInPath.path]) continue;
        [manager createDirectoryAtURL:target.URLByDeletingLastPathComponent
          withIntermediateDirectories:YES attributes:nil error:nil];
        if ([manager fileExistsAtPath:target.path]) {
            [manager removeItemAtURL:source error:nil];
        } else {
            [manager moveItemAtURL:source toURL:target error:nil];
        }
    }
    for (NSString *name in @[@"Downloads", @"ownloads"]) {
        [manager removeItemAtURL:[downloads URLByAppendingPathComponent:name isDirectory:YES]
                           error:nil];
    }
}

NSUInteger DNYTPurgeSystemCaches(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSURL *> *roots = [manager URLsForDirectory:NSCachesDirectory
                                             inDomains:NSUserDomainMask];
    NSUInteger freed = 0;
    for (NSURL *root in roots) {
        NSArray<NSURL *> *entries = [manager contentsOfDirectoryAtURL:root
            includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey]
                               options:0 error:nil];
        for (NSURL *entry in entries) {
            NSDirectoryEnumerator *walker = [manager enumeratorAtURL:entry
                includingPropertiesForKeys:@[NSURLTotalFileAllocatedSizeKey]
                                   options:0 errorHandler:nil];
            NSNumber *own = nil;
            [entry getResourceValue:&own forKey:NSURLTotalFileAllocatedSizeKey
                              error:nil];
            freed += own.unsignedIntegerValue;
            for (NSURL *child in walker) {
                NSNumber *size = nil;
                [child getResourceValue:&size
                                 forKey:NSURLTotalFileAllocatedSizeKey error:nil];
                freed += size.unsignedIntegerValue;
            }
            [manager removeItemAtURL:entry error:nil];
        }
    }
    return freed;
}

NSURL *DNYTApplicationSupportDirectory(void) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSURL *documents = [manager URLsForDirectory:NSDocumentDirectory
                                        inDomains:NSUserDomainMask].firstObject;
    NSURL *directory = [documents URLByAppendingPathComponent:@"DNYT"
                                                   isDirectory:YES];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *support = [manager URLsForDirectory:NSApplicationSupportDirectory
                                         inDomains:NSUserDomainMask].firstObject;
        NSURL *legacy = [support URLByAppendingPathComponent:@"DNYT"
                                                  isDirectory:YES];
        BOOL targetExists = [manager fileExistsAtPath:directory.path];
        if (!targetExists && [manager fileExistsAtPath:legacy.path]) {
            [manager moveItemAtURL:legacy toURL:directory error:nil];
        }
        [manager createDirectoryAtURL:directory
          withIntermediateDirectories:YES
                           attributes:nil
                                error:nil];
        if ([manager fileExistsAtPath:legacy.path]) {
            NSDirectoryEnumerator<NSURL *> *items = [manager
                enumeratorAtURL:legacy
     includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                        options:0
                   errorHandler:nil];
            for (NSURL *source in items) {
                NSString *relative = DNYTRelativeStoragePath(source, legacy);
                if (relative.length == 0) continue;
                NSURL *destination = [directory URLByAppendingPathComponent:relative];
                NSNumber *isDirectory = nil;
                [source getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil];
                if (isDirectory.boolValue) {
                    [manager createDirectoryAtURL:destination
                      withIntermediateDirectories:YES attributes:nil error:nil];
                } else if (![manager fileExistsAtPath:destination.path]) {
                    [manager createDirectoryAtURL:destination.URLByDeletingLastPathComponent
                      withIntermediateDirectories:YES attributes:nil error:nil];
                    [manager moveItemAtURL:source toURL:destination error:nil];
                }
            }
            [manager removeItemAtURL:legacy error:nil];
        }
        DNYTRepairDownloads(directory);
    });
    return directory;
}
