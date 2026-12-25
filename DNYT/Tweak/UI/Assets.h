#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT UIColor *DNYTAccentColor(void);
FOUNDATION_EXPORT NSBundle * _Nullable DNYTAssetsBundle(void);
FOUNDATION_EXPORT UIImage * _Nullable DNYTAssetImage(
    NSString *name,
    NSString * _Nullable fallbackSymbol
);
FOUNDATION_EXPORT UIImage * _Nullable DNYTYouTubeImage(
    NSArray<NSString *> *names,
    NSString * _Nullable fallbackSymbol
);
// A YouTube icon drawn from its icon type (YTIIcon), white, as a template.
FOUNDATION_EXPORT UIImage * _Nullable DNYTYouTubeIconImage(NSInteger iconType);
FOUNDATION_EXPORT UIImage * _Nullable DNYTGearImage(void);
FOUNDATION_EXPORT UIImage * _Nullable DNYTShortsImage(BOOL selected);
FOUNDATION_EXPORT UIImage * _Nullable DNYTDownloadTabImage(BOOL selected);

NS_ASSUME_NONNULL_END
