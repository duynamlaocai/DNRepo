#import <Foundation/Foundation.h>

@class UIView;
@class CALayer;
@class UIImage;
@class UIColor;

NS_ASSUME_NONNULL_BEGIN

BOOL DNYTOpenShortsSpeedSheet(UIView *_Nullable source);
void DNYTRouteSpeedMenuItem(id _Nullable renderers, id _Nullable actions, UIView *_Nullable view, id _Nullable responder);

FOUNDATION_EXPORT NSString * const DNYTVersion;

void DNYTInstallAdsHooks(void);
NSArray *DNYTFilterAdSections(NSArray *sections);
BOOL DNYTSectionIsAllAds(id section);
void DNYTInstallPromoHooks(void);
void DNYTInstallSponsorBlockHooks(void);
void DNYTInstallDownloadHooks(void);
void DNYTInstallQueueHooks(void);
void DNYTQueuePrepareMenuRenderers(id _Nullable renderers);
void DNYTQueueWrapMenuActions(id _Nullable renderers, id _Nullable actions);
NSAttributedString *_Nullable DNYTQueuePremiumText(NSAttributedString *_Nullable value);
BOOL DNYTQueueHasItems(void);
BOOL DNYTQueueOwnsCurrentVideo(void);
NSString * _Nullable DNYTLastVideoID(void);
void DNYTInstallGlobalDownloadMiniPlayer(void);
void DNYTInstallOLEDHooks(void);
void DNYTInstallLowContrastHooks(void);
void DNYTInstallStartupHooks(void);
void DNYTInstallFontHooks(void);
void DNYTInstallCommentGIFHooks(void);
void DNYTInstallPremiumLogoHooks(void);
void DNYTInstallBackgroundPlaybackHooks(void);
void DNYTInstallPiPHooks(void);
void DNYTInstallSpeedHooks(void);
double DNYTStartPlaybackRate(void);
UIImage *DNYTSpeedButtonImage(BOOL plus);
void DNYTInstallLoopHooks(void);
void DNYTInstallQualityButtonHooks(void);
void DNYTInstallFullscreenHooks(void);
void DNYTInstallPreviousNextSeekHooks(void);
NSInteger DNYTPreviousNextSeekSeconds(void);
void DNYTInstallSponsorMenu(void);
void DNYTInstallLinkCleaningHooks(void);
void DNYTInstallHapticHooks(void);
void DNYTInstallAutoplayHooks(void);
void DNYTOpenPausedVideoActivated(id player);
void DNYTFullscreenVideoActivated(id player);
void DNYTLoopVideoActivated(id player);
NSTimeInterval DNYTSecondsSinceTouch(void);
id _Nullable DNYTSponsorActiveController(void);
BOOL DNYTQueueVideoIsLive(NSString * _Nullable videoID, id _Nullable player);
void DNYTInstallCaptionHooks(void);
void DNYTInstallAirPlayCaptionHooks(void);
void DNYTInstallTranscriptHooks(void);
NSArray<NSDictionary *> *_Nullable DNYTParseCaptionCues(NSData *data);
NSArray *_Nullable DNYTCaptionTracksForResponse(id playerResponse);
NSArray<NSDictionary *> *_Nullable DNYTCaptionChoicesForResponse(id playerResponse);
NSString *DNYTCaptionTrackLabel(id track);
NSString *_Nullable DNYTCaptionTrackLanguage(id track);
NSURL *_Nullable DNYTCaptionTrackURL(id track);
void DNYTFetchCuesForURL(NSURL *_Nullable url,
                           void (^completion)(NSArray<NSDictionary *> *_Nullable cues));
void DNYTFetchCaptionCues(id playerResponse,
                            void (^completion)(NSArray<NSDictionary *> *_Nullable cues,
                                               NSString *_Nullable language));
void DNYTCaptionsSnapshot(id player);
void DNYTCaptionsRestore(id player);
void DNYTApplyPreferredCaptionLanguage(id player);
NSInteger DNYTCaptionsMode(void);
BOOL DNYTCaptionsChosen(id video);
void DNYTCaptionsVideoActivated(id player);
void DNYTInstallSleepTimerHooks(void);
void DNYTInstallDoubleTapHooks(void);
void DNYTInstallVideoZoomHooks(void);
void DNYTPauseYouTubePlayer(void);
void DNYTConfigureTapToSeek(UIView *view);
void DNYTInstallShortsLimitHooks(void);
void DNYTInstallShortsStartupHooks(void);
void DNYTInstallShortsPinchHooks(void);
void DNYTInstallShortsCommentsSwipeHooks(void);
void DNYTInstallPiPCaptionsHooks(void);
void DNYTInstallShortsPiPHooks(void);
void DNYTSetShortsOverlayFullscreen(UIView *overlay, BOOL fullscreen);
void DNYTSetShortsElementsFullscreen(UIView *container, BOOL fullscreen);
UIView *DNYTShortsContainerForView(UIView *view, UIView *fallbackRoot);
BOOL DNYTShortsNewFullscreenActive(void);
void DNYTRefreshShortsDownloadButtons(void);
void DNYTRegisterFadedShortsContainer(UIView *container);
void DNYTFadeShortsElement(UIView *element);
BOOL DNYTShortsPivotShowBlocked(void);
void DNYTSetShortsNewFullscreen(UIView *_Nullable container, BOOL fullscreen);
BOOL DNYTShortsLimitReached(void);
BOOL DNYTPlayerIsShorts(id player);
NSInteger DNYTRealUserInterfaceIdiom(void);
void DNYTInstallProgressBarHooks(void);
void DNYTApplyProgressStyleToBar(UIView *bar);
UIImage *DNYTProgressFillImage(CGFloat width, CGFloat height);
UIColor *DNYTProgressScrubberTint(void);
void DNYTInstallStreamingHooks(void);
void DNYTInstallHLSPlaybackHooks(void);
void DNYTInstallTVPlaybackHooks(void);
void DNYTInstallUpdateCheck(void);
BOOL DNYTTVPlaybackEnabled(void);
void DNYTTVPrefetch(NSString * _Nullable videoID);
NSURLRequest * _Nullable DNYTTVRewriteStreamRequest(NSURLRequest * _Nullable request, NSData * _Nullable rawBody);
// The last video switched to TV Streams (nil if none) and how long ago, for logs.
NSString * _Nullable DNYTTVLastSwappedVideo(double * _Nullable secondsAgo);
NSInteger DNYTPlaybackFixMode(void);
id _Nullable DNYTHLSOriginalResponse(NSString * _Nullable videoID);
BOOL DNYTHLSBeginFallback(NSString * _Nullable videoID, void (^ _Nonnull ready)(BOOL available));
void DNYTInstallShortsHooks(void);
void DNYTInstallShortsFeedFilterHooks(void);
void DNYTInstallSideloadCompatibilityHooks(void);
void DNYTInstallCastCompatibilityHooks(void);
void DNYTStartCastDiscovery(void);
void DNYTInstallTabBarHooks(void);
void DNYTInstallDuoTabBarHooks(void);
void DNYTInstallDuoDeskPlayerHooks(void);
void DNYTInstallDuoDeskPanelHooks(void);
// The laptop panel below the crease (CGRectNull for the crease hides it).
void DNYTDuoDeskPanelUpdate(UIView *player, CGRect fold);
// Crops the laptop layout's picture to fill the half above the crease.
extern NSString * const DNYTDuoDeskFillKey;
void DNYTInstallDuoStatusBarHooks(void);
void DNYTRefreshPivotBarBackground(void);
BOOL DNYTLiquidGlassAvailable(void);
void DNYTPrepareNativeMenu(UIView * _Nullable source);
void DNYTSetSheetRowImages(NSDictionary<NSString *, UIImage *> * _Nullable images);
UIImage * _Nullable DNYTSheetRowImage(NSString * _Nullable title);
NSInteger DNYTTabBarGlassMode(void);
BOOL DNYTTabBarOwnGlass(void);
BOOL DNYTIsPivotBarView(UIView *view);
NSInteger DNYTFrostedTabBarMode(void);
void DNYTApplyTopNavigationGlass(UIView *container);
UIView *DNYTMakeSettingsGlass(void);
void DNYTInstallNavigationBehaviorHooks(void);
void DNYTInstallPlayerGestureHooks(void);
void DNYTInstallSettingsEntryHooks(void);
void DNYTInstallNativeSettingsHooks(void);
void DNYTInstallOverlayVisibilityHooks(void);
void DNYTInstallContentVisibilityHooks(void);
void DNYTInstallNavigationVisibilityHooks(void);
void DNYTInstallMiscellaneousHooks(void);
void DNYTInstallCopyCommentHooks(void);
void DNYTInstallProfilePictureHooks(void);
void DNYTInstallPostImageSaverHooks(void);
void DNYTInstallPlaylistDownloaderHooks(void);
BOOL DNYTProductIdentifierMatches(NSString * _Nullable identifier);
BOOL DNYTViewIsInsidePlayerOverlay(UIView *view);
void DNYTHideProductSubtree(UIView *view);
BOOL DNYTProductOverlayMatches(id overlay);
NSAttributedString * _Nullable DNYTSubtitleWithoutProductCount(id _Nullable node,
    NSAttributedString * _Nullable text);
void DNYTInstallNativeShareHooks(void);
void DNYTReturnDislikeConsiderView(UIView *view);
NSAttributedString *DNYTDislikeMetaText(id node, NSAttributedString *value);
void DNYTInstallReturnDislikeHooks(void);
void DNYTProfileConsiderDisplayView(UIView *view, id node);
void DNYTScheduleFirstLaunch(void);

NS_ASSUME_NONNULL_END
void DNYTInstallPlaybackFixHooks(void);
BOOL DNYTShouldBlockPlaybackHeartbeat(NSURL * _Nullable URL);
NSDictionary<NSString *, NSString *> * _Nullable DNYTSolveChallenges(NSString * _Nullable playerID,
    NSString * _Nullable playerJS, NSString * _Nonnull type, NSArray<NSString *> * _Nonnull challenges);
NSData * _Nonnull DNYTTVClientInfo(void);
NSString * _Nonnull DNYTTVUserAgentForResponse(id _Nullable response);
BOOL DNYTTVResponseSignedIn(id _Nullable response);
NSString * _Nullable DNYTYouTubeAuthHeader(void);
NSDictionary<NSString *, NSString *> * _Nonnull DNYTTVHeaders(NSString * _Nullable visitor);
// Whether a TV fetch for this video is on a retry right now.
BOOL DNYTTVFetchRetrying(NSString * _Nonnull videoID);
void DNYTTVFetchPlayerResponse(NSString * _Nonnull videoID,
    void (^ _Nonnull completion)(id _Nullable response, NSString * _Nullable visitor, NSError * _Nullable error));
NSString * _Nonnull DNYTSolveURLParameterN(NSString * _Nullable playerID, NSString * _Nullable playerJS,
    NSString * _Nonnull URLString);
