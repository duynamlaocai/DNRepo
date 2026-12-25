#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, NSString *> *> *DNYTSponsorCategoryDefinitions(void);
FOUNDATION_EXPORT NSString *DNYTSponsorBehaviorKey(NSString *category);
FOUNDATION_EXPORT NSString *DNYTSponsorColorKey(NSString *category);
FOUNDATION_EXPORT NSInteger DNYTSponsorCategoryBehavior(NSString *category);
FOUNDATION_EXPORT NSArray<NSString *> *DNYTSponsorEnabledCategories(void);
FOUNDATION_EXPORT UIColor *DNYTSponsorCategoryColor(NSString *category);
FOUNDATION_EXPORT NSInteger DNYTSponsorNotificationMode(void);
FOUNDATION_EXPORT NSTimeInterval DNYTSponsorSkipAlertDuration(void);
FOUNDATION_EXPORT NSTimeInterval DNYTSponsorUnskipAlertDuration(void);
FOUNDATION_EXPORT NSTimeInterval DNYTSponsorMinimumSegmentLength(void);

NS_ASSUME_NONNULL_END
