#import <Foundation/Foundation.h>

@class UIColor, UITraitCollection;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const DNYTMasterEnabledKey;
FOUNDATION_EXPORT NSString * const DNYTOLEDKey;
FOUNDATION_EXPORT NSString * const DNYTNoAdsKey;
FOUNDATION_EXPORT NSString * const DNYTSponsorBlockKey;
FOUNDATION_EXPORT NSString * const DNYTDownloadKey;
FOUNDATION_EXPORT NSString * const DNYTBackgroundPlaybackKey;
FOUNDATION_EXPORT NSString * const DNYTPiPKey;
FOUNDATION_EXPORT NSString * const DNYTPiPButtonOnlyKey;
FOUNDATION_EXPORT NSString * const DNYTFullscreenOrientationKey;
FOUNDATION_EXPORT NSString * const DNYTSpeedKey;
FOUNDATION_EXPORT NSString * const DNYTLoopKey;
FOUNDATION_EXPORT NSString * const DNYTSleepTimerKey;
FOUNDATION_EXPORT NSString * const DNYTPreferencesDidChangeNotification;

typedef NS_ENUM(NSInteger, DNYTFullscreenOrientation) {
    DNYTFullscreenOrientationNeither = 0,
    DNYTFullscreenOrientationLeft,
    DNYTFullscreenOrientationRight,
};

FOUNDATION_EXPORT void DNYTRegisterDefaults(void);
// Moves settings from older versions over: at launch and after restoring a backup.
FOUNDATION_EXPORT void DNYTMigrateAudioTrack(void);
FOUNDATION_EXPORT BOOL DNYTMasterEnabled(void);
FOUNDATION_EXPORT BOOL DNYTFeatureEnabled(NSString *key);
FOUNDATION_EXPORT BOOL DNYTDownloadsEnabled(void);
FOUNDATION_EXPORT NSInteger DNYTDownloadPlacement(void);
FOUNDATION_EXPORT BOOL DNYTOLEDActive(UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT UIColor *DNYTInterfaceBackgroundColor(
    UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT UIColor *DNYTInterfaceSurfaceColor(
    UITraitCollection * _Nullable traits);
FOUNDATION_EXPORT BOOL DNYTSponsorBlockEnabled(void);
FOUNDATION_EXPORT void DNYTSetPreference(NSString *key, BOOL enabled);
FOUNDATION_EXPORT id _Nullable DNYTPreferenceObject(NSString *key);
FOUNDATION_EXPORT void DNYTSetPreferenceObject(NSString *key, id _Nullable value);
FOUNDATION_EXPORT NSURL *DNYTApplicationSupportDirectory(void);
FOUNDATION_EXPORT NSUInteger DNYTPurgeSystemCaches(void);

NS_ASSUME_NONNULL_END
