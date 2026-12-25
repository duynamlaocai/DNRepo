#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const DNYTLanguageKey;

FOUNDATION_EXPORT NSString *DNYTLocalized(NSString *key);
FOUNDATION_EXPORT NSArray<NSString *> *DNYTAvailableLanguages(void);
FOUNDATION_EXPORT NSString *DNYTLanguageDisplayName(NSString *code);
FOUNDATION_EXPORT void DNYTResetLocalizationCache(void);
// YouTube's language code (hl) for the language YouTube's own UI is in.
FOUNDATION_EXPORT NSString *DNYTYouTubeRequestLanguage(void);

NS_ASSUME_NONNULL_END
