ARCHS = arm64
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless

include $(THEOS)/makefiles/common.mk

LIBRARY_NAME = DNYT

DNYT_FILES = \
	Tweak/Entry.mm \
	Tweak/Runtime/Hooking.mm \
	Tweak/Runtime/Availability.mm \
	Tweak/Runtime/Preferences.mm \
	Tweak/Runtime/Localization.mm \
	Tweak/UI/Assets.mm \
	Tweak/UI/Notice.mm \
	Tweak/UI/OverlayButtonHost.mm \
	Tweak/UI/OverlayButtonLayout.mm \
	Tweak/Features/Experiments/ExperimentFlags.mm \
	Tweak/Features/Playback/PlayerExtras.mm \
	Tweak/Settings/DNYTExperimentsController.mm \
	Tweak/Features/Ads/AdsHooks.mm \
	Tweak/Features/Ads/PromoHooks.mm \
	Tweak/Features/SponsorBlock/SponsorClient.mm \
	Tweak/Features/SponsorBlock/SponsorPreferences.mm \
	Tweak/Features/SponsorBlock/SponsorHooks.mm \
	Tweak/Features/SponsorBlock/DeArrow.mm \
	Tweak/Features/SponsorBlock/SponsorMenu.mm \
	Tweak/Features/Downloads/StreamResolver.mm \
	Tweak/Features/Downloads/SABRDownloader.mm \
	Tweak/Features/Downloads/DirectDownloader.mm \
	Tweak/Features/Downloads/FFmpegMuxer.mm \
	Tweak/Features/Downloads/DNYTBackupManager.mm \
	Tweak/Features/Downloads/DNYTMediaImporter.mm \
	Tweak/Features/Downloads/MediaArtwork.mm \
	Tweak/Features/Downloads/DownloadLog.mm \
	Tweak/Features/Downloads/DownloadProgressView.mm \
	Tweak/Features/Downloads/DownloadCoordinator.mm \
	Tweak/Features/Downloads/DownloadSponsor.mm \
	Tweak/Features/Downloads/DownloadHooks.mm \
	Tweak/Features/Downloads/PlaylistDownloader.mm \
	Tweak/Features/Downloads/DownloadPlaylists.mm \
	Tweak/Features/Downloads/DNYTDownloadPlayerController.mm \
	Tweak/Features/Downloads/DNYTAudioPlayerController.mm \
	Tweak/Features/Downloads/GlobalDownloadMiniPlayer.mm \
	Tweak/Features/Appearance/OLEDHooks.mm \
	Tweak/Features/Appearance/LowContrast.mm \
	Tweak/Features/Appearance/StartupHooks.mm \
	Tweak/Features/Appearance/FontHooks.mm \
	Tweak/Features/Interface/CommentGIFs.mm \
	Tweak/Features/Appearance/PremiumLogoHooks.mm \
	Tweak/Features/Queue/QueueHooks.mm \
	Tweak/Features/Playback/BackgroundPlaybackHooks.mm \
	Tweak/Features/Playback/PiPControls.mm \
	Tweak/Features/Playback/PlaybackFixHooks.mm \
	Tweak/Features/Playback/PlaybackHeartbeat.mm \
	Tweak/Features/Playback/ChallengeSolver.mm \
	Tweak/Features/Playback/SpeedControls.mm \
	Tweak/Features/Playback/LoopControls.mm \
	Tweak/Features/Playback/QualityButton.mm \
	Tweak/Features/Playback/FullscreenControls.mm \
	Tweak/Features/Playback/NotchSafeVideo.mm \
	Tweak/Features/Playback/PreviousNextSeek.mm \
	Tweak/Features/Playback/AutoplayControls.mm \
	Tweak/Features/Playback/CaptionControls.mm \
	Tweak/Features/Playback/AirPlayCaptions.mm \
	Tweak/Features/Playback/TranscriptExport.mm \
	Tweak/Features/Playback/SleepTimerControls.mm \
	Tweak/Features/Playback/EndTime.mm \
	Tweak/Features/Playback/DoubleTapHooks.mm \
	Tweak/Features/Playback/VideoZoom.mm \
	Tweak/Features/Playback/ProgressBarStyle.mm \
	Tweak/Features/Streaming/StreamingHooks.mm \
	Tweak/Features/Streaming/TVClient.mm \
	Tweak/Features/Streaming/HLSPlayback.mm \
	Tweak/Features/Streaming/TVPlayback.mm \
	Tweak/Features/Streaming/CastDiscovery.mm \
	Tweak/Features/Interface/HomeTabs.mm \
	Tweak/UI/ExtraDim.mm \
	Tweak/Features/Playback/RemoteSkip.mm \
	Tweak/Features/Shorts/ShortsHooks.mm \
	Tweak/Features/Shorts/ShortsFeedFilter.mm \
	Tweak/Features/Shorts/ShortsSessionLimit.mm \
	Tweak/Features/Shorts/ShortsStartup.mm \
	Tweak/Features/Shorts/ShortsPinch.mm \
	Tweak/Features/Shorts/ShortsCommentsSwipe.mm \
	Tweak/Features/Playback/PiPCaptions.mm \
	Tweak/Features/Shorts/ShortsPiP.mm \
	Tweak/Features/Compatibility/SideloadCompatibility.mm \
	Tweak/Features/Compatibility/CastCompatibility.mm \
	Tweak/Features/Onboarding/FirstLaunch.mm \
	Tweak/Features/Onboarding/UpdateCheck.mm \
	Tweak/Features/Navigation/TabBarHooks.mm \
	Tweak/Features/Navigation/DuoTabBar.mm \
	Vendor/DuoKit/DuoKit.m \
	Vendor/DuoKit/DuoMirroredTabBar.m \
	Vendor/DuoKit/DuoDeskPosture.m \
	Tweak/Features/Playback/DuoDeskPlayer.mm \
	Tweak/Features/Playback/DuoDeskPanel.mm \
	Tweak/Features/Playback/DuoStatusBar.mm \
	Tweak/Features/Navigation/GlassChrome.mm \
	Tweak/Features/Navigation/GlassSheets.mm \
	Tweak/Features/Playback/PlayerGlass.mm \
	Tweak/Features/Navigation/NavigationBehaviorHooks.mm \
	Tweak/Features/Gestures/PlayerGestures.mm \
	Tweak/Features/Interface/OverlayVisibilityHooks.mm \
	Tweak/Features/Interface/ContentVisibilityHooks.mm \
	Tweak/Features/Interface/ActionBarModel.mm \
	Tweak/Features/Interface/AiSList.mm \
	Tweak/Features/Interface/AiSListReport.mm \
	Tweak/Features/Interface/LinkCleaning.mm \
	Tweak/Features/Interface/HapticHooks.mm \
	Tweak/Features/Interface/MiscellaneousHooks.mm \
	Tweak/Features/Interface/CopyCommentHooks.mm \
	Tweak/Features/Interface/ProfilePictureViewer.mm \
	Tweak/Features/Interface/PostImageSaver.mm \
	Tweak/Features/Interface/NativeShareHooks.mm \
	Tweak/Features/Interface/ReturnDislike.mm \
	Tweak/Features/Interface/NavigationVisibility.mm \
	Tweak/Features/Interface/OpenLink.mm \
	Tweak/Features/Playback/YouTubeVolume.mm \
	Tweak/Settings/SettingsEntry.mm \
	Tweak/Settings/NativeSettingsEntry.mm \
	Tweak/Settings/DNYTRootOptionsController.mm \
	Tweak/Settings/DNYTSettingsPages.mm \
	Tweak/Settings/DNYTSettingsSearch.mm \
	Tweak/Settings/DNYTTabEditorController.mm \
	Tweak/Settings/DNYTAppIconController.mm \
	Tweak/Settings/DNYTActionBarLayoutView.mm \
	Tweak/Settings/DNYTButtonLayoutView.mm \
	Tweak/Settings/DNYTDownloadsController.mm \
	Tweak/Settings/DNYTDownloadPlaylistController.mm

DNYT_CFLAGS = -fobjc-arc -Wall -Wextra -Werror=return-type
DNYT_CFLAGS += -DDNYT_COMBINED_SABR=1
DNYT_CFLAGS += -DDNYT_VERSION_STRING=\"$(shell awk '/^Version:/ {print $$2}' $(THEOS_PROJECT_DIR)/control)\"
DNYT_CFLAGS += -Wno-module-import-in-extern-c
DNYT_CFLAGS += -I$(THEOS_PROJECT_DIR)/Vendor/FFmpeg/include
DNYT_CFLAGS += -I$(THEOS_PROJECT_DIR)/Vendor/DuoKit
DNYT_CCFLAGS = -std=c++17
DNYT_FRAMEWORKS = Foundation UIKit CoreText JavaScriptCore AVFoundation AVKit AudioToolbox Photos QuartzCore MediaPlayer Security SystemConfiguration UniformTypeIdentifiers VideoToolbox CoreMedia MediaAccessibility
DNYT_LIBRARIES = z icucore
DNYT_LDFLAGS = -Wl,-install_name,@rpath/DNYT.dylib
DNYT_LDFLAGS += $(THEOS_PROJECT_DIR)/Vendor/FFmpeg/lib/libavformat.a
DNYT_LDFLAGS += $(THEOS_PROJECT_DIR)/Vendor/FFmpeg/lib/libavcodec.a
DNYT_LDFLAGS += $(THEOS_PROJECT_DIR)/Vendor/FFmpeg/lib/libavutil.a
DNYT_LDFLAGS += $(THEOS_PROJECT_DIR)/Vendor/FFmpeg/lib/libswscale.a
DNYT_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries

include $(THEOS_MAKE_PATH)/library.mk

after-all::
	@mkdir -p "$(THEOS_PROJECT_DIR)/dist"
	@cp "$(THEOS_OBJ_DIR)/DNYT.dylib" "$(THEOS_PROJECT_DIR)/dist/DNYT.dylib"

after-stage::
	@mkdir -p "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries" "$(THEOS_STAGING_DIR)/Library/Application Support"
	@cp -R "$(THEOS_PROJECT_DIR)/Resources/DNYT.bundle" "$(THEOS_STAGING_DIR)/Library/Application Support/DNYT.bundle"
	@cp "$(THEOS_PROJECT_DIR)/DNYT.plist" "$(THEOS_STAGING_DIR)/Library/MobileSubstrate/DynamicLibraries/DNYT.plist"
