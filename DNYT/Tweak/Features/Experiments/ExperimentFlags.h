#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// YouTube's on/off experiment flags (the BOOL getters on YTColdConfig,
// YTHotConfig and YTGlobalConfig), and the user's overrides of them.
// Overrides apply from the next launch.

// One entry per flag, sorted by name: @"key" (Class.selector), @"name",
// @"source" (Cold, Hot or Global), @"locked" (DNYT uses it).
FOUNDATION_EXPORT NSArray<NSDictionary *> *DNYTExperimentFlags(void);
// YouTube's own value for the flag, or nil when it can't be read yet.
FOUNDATION_EXPORT NSNumber * _Nullable DNYTExperimentYouTubeValue(NSString *key);
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> *DNYTExperimentOverrides(void);
// nil goes back to YouTube's value.
FOUNDATION_EXPORT void DNYTSetExperimentOverride(NSString *key, NSNumber * _Nullable value);
FOUNDATION_EXPORT void DNYTResetExperimentOverrides(void);
// Overrides are switched off when YouTube fails to open twice in a row.
FOUNDATION_EXPORT BOOL DNYTExperimentsPaused(void);
FOUNDATION_EXPORT void DNYTResumeExperiments(void);
// Runs last, after every other DNYT hook.
FOUNDATION_EXPORT void DNYTInstallExperimentHooks(void);

NS_ASSUME_NONNULL_END
