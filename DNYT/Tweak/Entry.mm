#import "Features/Experiments/ExperimentFlags.h"
#import "Features/Interface/OpenLink.h"
void DNYTInstallPlayerExtrasHooks(void);
#import "DNYT.h"
#import "Features/Downloads/SABRDownloader.h"
#import "Features/Downloads/DownloadLog.h"
#import "Features/SponsorBlock/DeArrow.h"
#import "Features/Playback/YouTubeVolume.h"
#import "Runtime/Preferences.h"

#import <UIKit/UIKit.h>

#ifndef DNYT_COMBINED_SABR
#define DNYT_COMBINED_SABR 0
#endif

NSString * const DNYTVersion = @DNYT_VERSION_STRING;

static void DNYTInstallModules(void) {
    DNYTInstallSideloadCompatibilityHooks();
    DNYTInstallCastCompatibilityHooks();
    DNYTInstallAdsHooks();
    DNYTInstallPromoHooks();
    DNYTInstallSponsorBlockHooks();
    DNYTInstallDeArrow();
    DNYTInstallOLEDHooks();
    DNYTInstallLowContrastHooks();
    DNYTInstallStartupHooks();
    DNYTInstallFontHooks();
    DNYTInstallCommentGIFHooks();
    DNYTInstallPremiumLogoHooks();
    DNYTInstallBackgroundPlaybackHooks();
    DNYTInstallSpeedHooks();
    DNYTInstallLoopHooks();
    DNYTInstallQualityButtonHooks();
    DNYTInstallFullscreenHooks();
    DNYTInstallPreviousNextSeekHooks();
    DNYTInstallSponsorMenu();
    DNYTInstallLinkCleaningHooks();
    DNYTInstallHapticHooks();
    DNYTInstallAutoplayHooks();
    DNYTInstallCaptionHooks();
    DNYTInstallAirPlayCaptionHooks();
    DNYTInstallTranscriptHooks();
    DNYTInstallSleepTimerHooks();
    DNYTInstallPiPHooks();
    DNYTInstallPlaybackFixHooks();
    DNYTInstallDownloadHooks();
    DNYTSABRRestoreSeed();
    DNYTRestorePlayerRequest();
    DNYTInstallPlaylistDownloaderHooks();
    DNYTInstallFeedDownloadHooks();
    DNYTInstallQueueHooks();
    DNYTInstallGlobalDownloadMiniPlayer();
    DNYTInstallDoubleTapHooks();
    DNYTInstallVideoZoomHooks();
    DNYTInstallShortsLimitHooks();
    DNYTInstallShortsStartupHooks();
    DNYTInstallShortsPinchHooks();
    DNYTInstallShortsCommentsSwipeHooks();
    DNYTInstallPiPCaptionsHooks();
    DNYTInstallShortsPiPHooks();
    DNYTInstallProgressBarHooks();
    DNYTInstallStreamingHooks();
    DNYTInstallHLSPlaybackHooks();
    DNYTInstallTVPlaybackHooks();
    DNYTInstallUpdateCheck();
    DNYTInstallShortsHooks();
    DNYTInstallShortsFeedFilterHooks();
    DNYTInstallTabBarHooks();
    DNYTInstallDuoTabBarHooks();
    DNYTInstallDuoDeskPlayerHooks();
    DNYTInstallDuoStatusBarHooks();
    DNYTInstallNavigationBehaviorHooks();
    DNYTInstallPlayerGestureHooks();
    DNYTInstallYouTubeVolumeHooks();
    DNYTInstallOverlayVisibilityHooks();
    DNYTInstallContentVisibilityHooks();
    DNYTInstallNavigationVisibilityHooks();
    DNYTInstallMiscellaneousHooks();
    DNYTInstallCopyCommentHooks();
    DNYTInstallProfilePictureHooks();
    DNYTInstallPostImageSaverHooks();
    DNYTInstallNativeShareHooks();
    DNYTInstallReturnDislikeHooks();
    DNYTInstallSettingsEntryHooks();
    DNYTInstallNativeSettingsHooks();
    DNYTInstallPlayerExtrasHooks();
    DNYTWatchCopiedLinks();
    // Last, so it can tell which flags DNYT already hooks.
    DNYTInstallExperimentHooks();
}

__attribute__((constructor))
static void DNYTEntryPoint(void) {
    @autoreleasepool {
        DNYTClearDownloadLog();
        DNYTRegisterDefaults();
        DNYTScheduleFirstLaunch();
        DNYTInstallModules();
    }
}
