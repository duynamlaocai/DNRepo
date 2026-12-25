#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

// Where our player buttons sit: in YouTube's top row, in our row under it,
// or next to the fullscreen button. Hidden buttons are the ones switched off.
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneTop;
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneBelow;
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneBottom;
// In fullscreen, after the pill of buttons under the progress bar.
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneFullscreen;
// A column down the left edge of the player.
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneLeft;
// Rows in the fullscreen bar's ⋯ menu instead of buttons on the player.
FOUNDATION_EXPORT NSString *const DNYTOverlayZoneMenu;

// Each entry: id (the overlay configurator id), title, symbol, optional text.
FOUNDATION_EXPORT NSArray<NSDictionary *> *DNYTOverlayButtonCatalog(void);
FOUNDATION_EXPORT NSString *const DNYTOverlayNamesKey;
// The name the user gave one of DNYT's player buttons, or the fallback.
FOUNDATION_EXPORT NSString *DNYTOverlayButtonName(NSString *identifier, NSString *fallback);

FOUNDATION_EXPORT NSArray<NSString *> *DNYTOverlayZones(void);
FOUNDATION_EXPORT NSString *DNYTOverlayButtonZone(NSString *identifier);
// Button ids in a zone, left to right, including switched-off ones.
FOUNDATION_EXPORT NSArray<NSString *> *DNYTOverlayZoneOrder(NSString *zone);
FOUNDATION_EXPORT void DNYTSetOverlayLayout(NSDictionary<NSString *, NSArray<NSString *> *> *_Nullable layout);

FOUNDATION_EXPORT BOOL DNYTOverlayButtonEnabled(NSString *identifier);
FOUNDATION_EXPORT void DNYTSetOverlayButtonEnabled(NSString *identifier, BOOL enabled);

// YouTube's own top-right buttons (autoplay, cast, captions, gear), left to
// right. Nil order means YouTube's.
FOUNDATION_EXPORT NSArray<NSString *> *DNYTNativeTopDefaultOrder(void);
FOUNDATION_EXPORT NSArray<NSString *> *DNYTNativeTopOrder(void);
FOUNDATION_EXPORT void DNYTSetNativeTopOrder(NSArray<NSString *> *_Nullable order);
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *DNYTNativeTopIdentifiers(void);
// The saved top row as stored: YouTube's names and DNYT's ids, left to right.
FOUNDATION_EXPORT NSArray<NSString *> *DNYTTopRowOrder(void);

NS_ASSUME_NONNULL_END
