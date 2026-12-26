#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>

static NSString *const kDNTTSEnabledKey = @"DNChatGPT_TTSBarEnabled";
static NSString *const kDNTTSRateKey = @"DNChatGPT_TTSRate";
static NSString *const kDNTTSStateNotif = @"DNChatGPT_TTSStateChanged";

static const NSInteger kDNTTSBarTag = 0xD47751;
static const NSInteger kDNTTSPlayBtnTag = 0xD47752;
static const NSInteger kDNTTSToggleOffBtnTag = 0xD47753;
static const NSInteger kDNFloatingRestoreTag = 0xD47759;

#pragma mark - Helpers

static BOOL dn_isTTSEnabled(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kDNTTSEnabledKey] == nil) {
        return YES;
    }
    return [ud boolForKey:kDNTTSEnabledKey];
}

static void dn_setTTSEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kDNTTSEnabledKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:kDNTTSStateNotif object:nil];
}

static float dn_ttsRate(void) {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:kDNTTSRateKey] == nil) {
        return 0.52f;
    }
    float v = [ud floatForKey:kDNTTSRateKey];
    return (v >= 0.35f && v <= 0.70f) ? v : 0.52f;
}

static void dn_setTTSRate(float rate) {
    [[NSUserDefaults standardUserDefaults] setFloat:rate forKey:kDNTTSRateKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

static BOOL dn_looksLikeOpenAIWidgetMarkup(NSString *text) {
    if (text.length < 16) return NO;
    if ([text rangeOfString:@"<"].location == NSNotFound) return NO;

    NSInteger hits = 0;
    NSArray<NSString *> *markers = @[
        @"<box", @"</box>", @"<row", @"</row>",
        @"<col", @"</col>", @"<badge", @"</badge>",
        @"<icon ", @"<title", @"</title>",
        @"<text ", @"</text>", @"<divider",
        @"<card", @"</card>", @"<spacer"
    ];
    for (NSString *m in markers) {
        if ([text rangeOfString:m options:NSCaseInsensitiveSearch].location != NSNotFound) {
            hits++;
            if (hits >= 2) return YES;
        }
    }
    return NO;
}

static NSString *dn_emojiForIconName(NSString *name) {
    NSString *n = name.lowercaseString;
    if ([n containsString:@"sun"]) return @"☀️";
    if ([n containsString:@"moon"]) return @"🌙";
    if ([n containsString:@"cloud"] && [n containsString:@"rain"]) return @"🌧️";
    if ([n containsString:@"rain"] || [n containsString:@"drop"]) return @"🌧️";
    if ([n containsString:@"cloud"]) return @"☁️";
    if ([n containsString:@"snow"]) return @"❄️";
    if ([n containsString:@"wind"]) return @"💨";
    if ([n containsString:@"bolt"] || [n containsString:@"storm"] || [n containsString:@"lightning"]) return @"⚡";
    if ([n containsString:@"thermo"] || [n containsString:@"temp"]) return @"🌡️";
    if ([n containsString:@"pin"] || [n containsString:@"map"] || [n containsString:@"loc"]) return @"📍";
    if ([n containsString:@"clock"] || [n containsString:@"time"]) return @"🕒";
    if ([n containsString:@"cal"]) return @"📅";
    if ([n containsString:@"check"]) return @"✅";
    if ([n containsString:@"warn"] || [n containsString:@"alert"]) return @"⚠️";
    if ([n containsString:@"star"]) return @"⭐";
    if ([n containsString:@"arrow"]) return @"→";
    return @"•";
}

static NSString *dn_replaceRegex(NSString *input, NSString *pattern, NSString * (^block)(NSTextCheckingResult *match, NSString *src)) {
    NSError *err = nil;
    NSRegularExpression *rx = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:&err];
    if (err || !rx) return input;
    NSArray<NSTextCheckingResult *> *matches = [rx matchesInString:input options:0 range:NSMakeRange(0, input.length)];
    if (matches.count == 0) return input;
    NSMutableString *out = [input mutableCopy];
    for (NSInteger i = (NSInteger)matches.count - 1; i >= 0; i--) {
        NSTextCheckingResult *m = matches[(NSUInteger)i];
        NSString *rep = block(m, input);
        if (rep) {
            [out replaceCharactersInRange:m.range withString:rep];
        }
    }
    return out;
}

static NSAttributedString *dn_formatWidgetMarkup(NSString *raw) {
    NSString *s = raw;

    // 1. Replace <icon name="..." .../> with emoji
    s = dn_replaceRegex(s, @"<icon\\b[^>]*name=[\"']([^\"']+)[\"'][^>]*/?>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        NSString *iconName = [src substringWithRange:[m rangeAtIndex:1]];
        return [NSString stringWithFormat:@"%@ ", dn_emojiForIconName(iconName)];
    });
    s = dn_replaceRegex(s, @"<icon\\b[^>]*/?>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        (void)m; (void)src;
        return @"• ";
    });

    // 2. Replace <divider .../> with visual separator
    s = dn_replaceRegex(s, @"<divider\\b[^>]*/?>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        (void)m; (void)src;
        return @"\n────────────────────────\n";
    });

    // 3. Mark <badge ...>...</badge>
    s = dn_replaceRegex(s, @"<badge\\b[^>]*>(.*?)</badge>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        NSString *inner = [[src substringWithRange:[m rangeAtIndex:1]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [NSString stringWithFormat:@"〔%@〕", inner];
    });

    // 4. Mark <title ...>...</title> with sentinel markers for styling
    s = dn_replaceRegex(s, @"<title\\b[^>]*>(.*?)</title>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        NSString *inner = [[src substringWithRange:[m rangeAtIndex:1]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [NSString stringWithFormat:@"«TITLE»%@«/TITLE»", inner];
    });

    // 5. Mark secondary <text color="secondary" ...>...</text>
    s = dn_replaceRegex(s, @"<text\\b[^>]*color=[\"']secondary[\"'][^>]*>(.*?)</text>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        NSString *inner = [[src substringWithRange:[m rangeAtIndex:1]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return [NSString stringWithFormat:@"«SUB»%@«/SUB»", inner];
    });

    // 6. Strip remaining OpenAI widget tags
    s = dn_replaceRegex(s, @"</?(?:box|row|col|card|text|caption|spacer|list|listitem|button|image|chart|markdown|vstack|hstack|stack)\\b[^>]*/?>", ^NSString *(NSTextCheckingResult *m, NSString *src) {
        (void)m; (void)src;
        return @"";
    });

    // 7. Clean up lines and markdown tables
    NSArray<NSString *> *rawLines = [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSString *> *cleanLines = [NSMutableArray array];
    for (NSString *line in rawLines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length == 0) {
            if (cleanLines.count > 0 && cleanLines.lastObject.length > 0) {
                [cleanLines addObject:@""];
            }
            continue;
        }
        // Skip markdown table separator rows like |---|---|---:|
        if ([trimmed hasPrefix:@"|"] && [trimmed rangeOfString:@"---"].location != NSNotFound) {
            NSString *stripped = [[trimmed stringByReplacingOccurrencesOfString:@"|" withString:@""]
                                  stringByReplacingOccurrencesOfString:@"-" withString:@""];
            stripped = [[stripped stringByReplacingOccurrencesOfString:@":" withString:@""]
                        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (stripped.length == 0) continue;
        }
        // Format markdown table row | a | b | c | -> a  ·  b  ·  c
        if ([trimmed hasPrefix:@"|"] && [trimmed hasSuffix:@"|"] && trimmed.length > 2) {
            NSString *mid = [trimmed substringWithRange:NSMakeRange(1, trimmed.length - 2)];
            NSArray<NSString *> *cols = [mid componentsSeparatedByString:@"|"];
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *c in cols) {
                NSString *ct = [c stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                if (ct.length > 0) [parts addObject:ct];
            }
            if (parts.count > 0) {
                [cleanLines addObject:[parts componentsJoinedByString:@"  ·  "]];
                continue;
            }
        }
        [cleanLines addObject:trimmed];
    }
    while (cleanLines.count > 0 && cleanLines.lastObject.length == 0) {
        [cleanLines removeLastObject];
    }

    NSString *joined = [cleanLines componentsJoinedByString:@"\n"];

    // 8. Build styled NSMutableAttributedString
    UIFont *bodyFont = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    UIFont *boldFont = [UIFont systemFontOfSize:15.5 weight:UIFontWeightSemibold];
    UIFont *titleFont = [UIFont systemFontOfSize:22.0 weight:UIFontWeightBold];
    UIFont *subFont = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
    UIFont *badgeFont = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];

    UIColor *whiteColor = [UIColor colorWithWhite:0.95 alpha:1.0];
    UIColor *subColor = [UIColor colorWithRed:0.62 green:0.65 blue:0.70 alpha:1.0];
    UIColor *emeraldColor = [UIColor colorWithRed:0.20 green:0.83 blue:0.60 alpha:1.0];
    UIColor *dividerColor = [UIColor colorWithWhite:0.32 alpha:1.0];

    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 4.0;

    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:joined attributes:@{
        NSFontAttributeName: bodyFont,
        NSForegroundColorAttributeName: whiteColor,
        NSParagraphStyleAttributeName: para
    }];

    // Helper to apply style to delimited spans and strip delimiters
    void (^applyDelimited)(NSString *, NSString *, NSDictionary *) = ^(NSString *openTok, NSString *closeTok, NSDictionary *attrs) {
        while (YES) {
            NSString *cur = attr.string;
            NSRange rOpen = [cur rangeOfString:openTok];
            if (rOpen.location == NSNotFound) break;
            NSUInteger searchStart = NSMaxRange(rOpen);
            NSRange rClose = [cur rangeOfString:closeTok options:0 range:NSMakeRange(searchStart, cur.length - searchStart)];
            if (rClose.location == NSNotFound) {
                [attr deleteCharactersInRange:rOpen];
                break;
            }
            NSRange contentRange = NSMakeRange(searchStart, rClose.location - searchStart);
            [attr addAttributes:attrs range:contentRange];
            [attr deleteCharactersInRange:rClose];
            [attr deleteCharactersInRange:rOpen];
        }
    };

    applyDelimited(@"«TITLE»", @"«/TITLE»", @{ NSFontAttributeName: titleFont, NSForegroundColorAttributeName: whiteColor });
    applyDelimited(@"«SUB»", @"«/SUB»", @{ NSFontAttributeName: subFont, NSForegroundColorAttributeName: subColor });
    applyDelimited(@"**", @"**", @{ NSFontAttributeName: boldFont, NSForegroundColorAttributeName: whiteColor });

    // Style 〔badge〕 spans
    NSRegularExpression *badgeRx = [NSRegularExpression regularExpressionWithPattern:@"〔[^〕]+〕" options:0 error:nil];
    for (NSTextCheckingResult *m in [badgeRx matchesInString:attr.string options:0 range:NSMakeRange(0, attr.length)]) {
        [attr addAttributes:@{ NSFontAttributeName: badgeFont, NSForegroundColorAttributeName: emeraldColor } range:m.range];
    }

    // Style divider lines
    NSRegularExpression *divRx = [NSRegularExpression regularExpressionWithPattern:@"─{6,}" options:0 error:nil];
    for (NSTextCheckingResult *m in [divRx matchesInString:attr.string options:0 range:NSMakeRange(0, attr.length)]) {
        [attr addAttributes:@{ NSForegroundColorAttributeName: dividerColor } range:m.range];
    }

    return attr;
}

#pragma mark - TTS Manager

@interface DNChatTTSManager : NSObject <AVSpeechSynthesizerDelegate>
@property (nonatomic, strong) AVSpeechSynthesizer *synthesizer;
@property (nonatomic, copy) NSString *activeTextHash;
@property (nonatomic, weak) UIButton *activeButton;
+ (instancetype)shared;
- (void)toggleSpeakText:(NSString *)text fromButton:(UIButton *)button;
- (void)stopSpeaking;
- (BOOL)isSpeakingButton:(UIButton *)button;
- (void)refreshFloatingRestoreButton;
@end

@implementation DNChatTTSManager

+ (instancetype)shared {
    static DNChatTTSManager *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[DNChatTTSManager alloc] init];
    });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _synthesizer = [[AVSpeechSynthesizer alloc] init];
        _synthesizer.delegate = self;
        [[NSNotificationCenter defaultCenter] addObserver:self
                                                 selector:@selector(onStateChanged)
                                                     name:kDNTTSStateNotif
                                                   object:nil];
    }
    return self;
}

- (void)onStateChanged {
    if (!dn_isTTSEnabled()) {
        [self stopSpeaking];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshFloatingRestoreButton];
        [self reloadAllCollectionViews];
    });
}

- (void)reloadAllCollectionViews {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *win in ((UIWindowScene *)scene).windows) {
            [self invalidateCollectionViewsInView:win];
        }
    }
}

- (void)invalidateCollectionViewsInView:(UIView *)view {
    if ([view isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)view;
        [cv.collectionViewLayout invalidateLayout];
        for (UICollectionViewCell *cell in cv.visibleCells) {
            [cell setNeedsLayout];
        }
    }
    for (UIView *sub in view.subviews) {
        [self invalidateCollectionViewsInView:sub];
    }
}

- (NSString *)detectLanguageForText:(NSString *)text {
    NSCharacterSet *viChars = [NSCharacterSet characterSetWithCharactersInString:
        @"ăâđêôơưĂÂĐÊÔƠƯàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ"];
    if ([text rangeOfCharacterFromSet:viChars].location != NSNotFound) {
        return @"vi-VN";
    }
    return @"en-US";
}

- (NSString *)cleanTextForSpeech:(NSString *)raw {
    if (raw.length == 0) return @"";
    NSString *s = raw;
    if (dn_looksLikeOpenAIWidgetMarkup(s)) {
        s = dn_formatWidgetMarkup(s).string;
    }
    s = [s stringByReplacingOccurrencesOfString:@"─" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"〔" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"〕" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"·" withString:@", "];
    s = [s stringByReplacingOccurrencesOfString:@"**" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"`" withString:@""];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s;
}

- (void)toggleSpeakText:(NSString *)text fromButton:(UIButton *)button {
    BOOL sameButton = (self.activeButton == button && self.synthesizer.isSpeaking);
    if (sameButton) {
        [self stopSpeaking];
        return;
    }

    [self stopSpeaking];

    NSString *clean = [self cleanTextForSpeech:text];
    if (clean.length == 0) return;

    AVAudioSession *session = [AVAudioSession sharedInstance];
    [session setCategory:AVAudioSessionCategoryPlayback
             withOptions:AVAudioSessionCategoryOptionDuckOthers
                   error:nil];
    [session setActive:YES error:nil];

    AVSpeechUtterance *utt = [AVSpeechUtterance speechUtteranceWithString:clean];
    NSString *lang = [self detectLanguageForText:clean];
    utt.voice = [AVSpeechSynthesisVoice voiceWithLanguage:lang];
    utt.rate = dn_ttsRate();
    utt.pitchMultiplier = 1.0f;

    self.activeButton = button;
    [self updateButton:button speaking:YES];
    [self.synthesizer speakUtterance:utt];
}

- (void)stopSpeaking {
    if (self.synthesizer.isSpeaking || self.synthesizer.isPaused) {
        [self.synthesizer stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    }
    if (self.activeButton) {
        [self updateButton:self.activeButton speaking:NO];
        self.activeButton = nil;
    }
}

- (BOOL)isSpeakingButton:(UIButton *)button {
    return (self.activeButton == button && self.synthesizer.isSpeaking);
}

- (void)updateButton:(UIButton *)btn speaking:(BOOL)speaking {
    if (!btn) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (speaking) {
            [btn setTitle:@"⏹ Dừng" forState:UIControlStateNormal];
            btn.backgroundColor = [UIColor colorWithRed:0.06 green:0.64 blue:0.50 alpha:0.92];
            [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
        } else {
            [btn setTitle:@"🔊 Đọc" forState:UIControlStateNormal];
            btn.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.95];
            [btn setTitleColor:[UIColor colorWithWhite:0.92 alpha:1.0] forState:UIControlStateNormal];
        }
    });
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didFinishSpeechUtterance:(AVSpeechUtterance *)utterance {
    (void)synthesizer; (void)utterance;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateButton:self.activeButton speaking:NO];
        self.activeButton = nil;
    });
}

- (void)speechSynthesizer:(AVSpeechSynthesizer *)synthesizer didCancelSpeechUtterance:(AVSpeechUtterance *)utterance {
    (void)synthesizer; (void)utterance;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateButton:self.activeButton speaking:NO];
        self.activeButton = nil;
    });
}

- (UIWindow *)keyWindow {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:[UIWindowScene class]]) {
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) return w;
            }
            return ((UIWindowScene *)scene).windows.firstObject;
        }
    }
    return nil;
}

- (void)refreshFloatingRestoreButton {
    UIWindow *win = [self keyWindow];
    if (!win) return;
    UIButton *existing = [win viewWithTag:kDNFloatingRestoreTag];
    if (dn_isTTSEnabled()) {
        existing.hidden = YES;
        return;
    }
    if (!existing) {
        existing = [UIButton buttonWithType:UIButtonTypeSystem];
        existing.tag = kDNFloatingRestoreTag;
        [existing setTitle:@"🔊" forState:UIControlStateNormal];
        existing.titleLabel.font = [UIFont systemFontOfSize:14.0];
        existing.backgroundColor = [UIColor colorWithWhite:0.15 alpha:0.85];
        existing.layer.cornerRadius = 15.0;
        existing.layer.borderWidth = 0.7;
        existing.layer.borderColor = [UIColor colorWithWhite:0.35 alpha:0.8].CGColor;
        CGFloat topInset = win.safeAreaInsets.top;
        existing.frame = CGRectMake(win.bounds.size.width - 42.0, topInset + 52.0, 30.0, 30.0);
        existing.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
        [existing addTarget:self action:@selector(onFloatingRestoreTapped) forControlEvents:UIControlEventTouchUpInside];
        [win addSubview:existing];
    }
    existing.hidden = NO;
    [win bringSubviewToFront:existing];
}

- (void)onFloatingRestoreTapped {
    dn_setTTSEnabled(YES);
}

@end

#pragma mark - View Hierarchy Helpers

static BOOL dn_containsMarkdownView(UIView *view) {
    NSString *cls = NSStringFromClass([view class]);
    if ([cls containsString:@"OAIMarkdown"] && [cls containsString:@"MarkdownView"]) {
        return YES;
    }
    for (UIView *sub in view.subviews) {
        if (dn_containsMarkdownView(sub)) return YES;
    }
    return NO;
}

static void dn_collectReadableText(UIView *view, NSMutableArray<NSString *> *out) {
    if (view.hidden || view.alpha < 0.05) return;
    if (view.tag == kDNTTSBarTag) return;

    if ([view isKindOfClass:[UITextView class]]) {
        NSString *t = [((UITextView *)view).text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length > 0) [out addObject:t];
        return;
    }
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = [((UILabel *)view).text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length > 0 && ![t isEqualToString:@"Copy code"] && ![t isEqualToString:@"Sao chép mã"]) {
            [out addObject:t];
        }
        return;
    }
    for (UIView *sub in view.subviews) {
        dn_collectReadableText(sub, out);
    }
}

static void dn_hideWidgetCodeHeaderIfNeeded(UIView *textView) {
    UIView *cur = textView.superview;
    for (int depth = 0; depth < 6 && cur != nil; depth++) {
        NSString *cls = NSStringFromClass([cur class]);
        if ([cls containsString:@"MarkdownCodeView"]) {
            for (UIView *sub in cur.subviews) {
                NSString *subCls = NSStringFromClass([sub class]);
                if ([subCls containsString:@"MarkdownCodeHeaderView"]) {
                    sub.hidden = YES;
                }
            }
            break;
        }
        cur = cur.superview;
    }
}

#pragma mark - Cell TTS Bar Helper

@interface DNTTSBarHelper : NSObject
+ (instancetype)shared;
- (void)ensureBarInCell:(UICollectionViewCell *)cell;
@end

@implementation DNTTSBarHelper

+ (instancetype)shared {
    static DNTTSBarHelper *inst;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        inst = [[DNTTSBarHelper alloc] init];
    });
    return inst;
}

- (void)ensureBarInCell:(UICollectionViewCell *)cell {
    UIView *bar = [cell.contentView viewWithTag:kDNTTSBarTag];
    BOOL shouldShow = dn_isTTSEnabled() && dn_containsMarkdownView(cell.contentView);

    if (!shouldShow) {
        bar.hidden = YES;
        return;
    }

    if (!bar) {
        bar = [[UIView alloc] initWithFrame:CGRectZero];
        bar.tag = kDNTTSBarTag;
        bar.backgroundColor = [UIColor clearColor];

        UIButton *playBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        playBtn.tag = kDNTTSPlayBtnTag;
        [playBtn setTitle:@"🔊 Đọc" forState:UIControlStateNormal];
        playBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
        playBtn.backgroundColor = [UIColor colorWithWhite:0.18 alpha:0.95];
        [playBtn setTitleColor:[UIColor colorWithWhite:0.92 alpha:1.0] forState:UIControlStateNormal];
        playBtn.layer.cornerRadius = 12.0;
        playBtn.layer.borderWidth = 0.6;
        playBtn.layer.borderColor = [UIColor colorWithWhite:0.30 alpha:0.9].CGColor;
        playBtn.frame = CGRectMake(0, 0, 82.0, 25.0);
        [playBtn addTarget:self action:@selector(onPlayTapped:) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onPlayLongPressed:)];
        [playBtn addGestureRecognizer:lp];
        [bar addSubview:playBtn];

        UIButton *offBtn = [UIButton buttonWithType:UIButtonTypeSystem];
        offBtn.tag = kDNTTSToggleOffBtnTag;
        [offBtn setTitle:@"Tắt" forState:UIControlStateNormal];
        offBtn.titleLabel.font = [UIFont systemFontOfSize:11.5 weight:UIFontWeightMedium];
        offBtn.backgroundColor = [UIColor colorWithWhite:0.14 alpha:0.85];
        [offBtn setTitleColor:[UIColor colorWithWhite:0.65 alpha:1.0] forState:UIControlStateNormal];
        offBtn.layer.cornerRadius = 12.0;
        offBtn.layer.borderWidth = 0.6;
        offBtn.layer.borderColor = [UIColor colorWithWhite:0.26 alpha:0.8].CGColor;
        offBtn.frame = CGRectMake(88.0, 0, 42.0, 25.0);
        [offBtn addTarget:self action:@selector(onToggleOffTapped:) forControlEvents:UIControlEventTouchUpInside];
        [bar addSubview:offBtn];

        [cell.contentView addSubview:bar];
    }

    bar.hidden = NO;
    CGFloat h = cell.contentView.bounds.size.height;
    bar.frame = CGRectMake(16.0, MAX(0.0, h - 30.0), 140.0, 25.0);
    [cell.contentView bringSubviewToFront:bar];

    UIButton *playBtn = [bar viewWithTag:kDNTTSPlayBtnTag];
    BOOL speaking = [[DNChatTTSManager shared] isSpeakingButton:playBtn];
    [[DNChatTTSManager shared] updateButton:playBtn speaking:speaking];
}

- (UICollectionViewCell *)enclosingCellForView:(UIView *)v {
    UIView *cur = v.superview;
    while (cur) {
        if ([cur isKindOfClass:[UICollectionViewCell class]]) {
            return (UICollectionViewCell *)cur;
        }
        cur = cur.superview;
    }
    return nil;
}

- (void)onPlayTapped:(UIButton *)sender {
    UICollectionViewCell *cell = [self enclosingCellForView:sender];
    if (!cell) return;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    dn_collectReadableText(cell.contentView, parts);
    NSString *fullText = [parts componentsJoinedByString:@"\n"];
    [[DNChatTTSManager shared] toggleSpeakText:fullText fromButton:sender];
}

- (void)onToggleOffTapped:(UIButton *)sender {
    (void)sender;
    dn_setTTSEnabled(NO);
}

- (void)onPlayLongPressed:(UILongPressGestureRecognizer *)gr {
    if (gr.state != UIGestureRecognizerStateBegan) return;
    UIWindow *win = [[DNChatTTSManager shared] keyWindow];
    UIViewController *root = win.rootViewController;
    while (root.presentedViewController) root = root.presentedViewController;
    if (!root) return;

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Đọc văn bản (TTS)"
                                                                   message:@"Chọn tốc độ đọc hoặc tắt nút đọc"
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Tốc độ 0.9x (Chậm)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; dn_setTTSRate(0.46f);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Tốc độ 1.0x (Chuẩn)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; dn_setTTSRate(0.52f);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Tốc độ 1.2x (Nhanh)" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        (void)a; dn_setTTSRate(0.58f);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Tắt nút đọc dưới câu trả lời" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        (void)a; dn_setTTSEnabled(NO);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Huỷ" style:UIAlertActionStyleCancel handler:nil]];
    [root presentViewController:sheet animated:YES completion:nil];
}

@end

#pragma mark - Runtime Swizzling (Zero Substrate Dependency)

static IMP orig_infoDictionary = NULL;
static NSDictionary *hook_infoDictionary(id self, SEL _cmd) {
    NSDictionary *orig = ((NSDictionary *(*)(id, SEL))orig_infoDictionary)(self, _cmd);
    if (!orig) return nil;
    NSString *bid = orig[@"CFBundleIdentifier"];
    if ([bid isKindOfClass:[NSString class]] && [bid isEqualToString:@"com.openai.chat"]) {
        NSMutableDictionary *mut = [orig mutableCopy];
        mut[@"CFBundleShortVersionString"] = @"1.2099.999";
        mut[@"CFBundleVersion"] = @"99999999999";
        return mut;
    }
    return orig;
}

static IMP orig_tvSetAttributedText = NULL;
static void hook_tvSetAttributedText(UITextView *self, SEL _cmd, NSAttributedString *attrText) {
    NSString *raw = attrText.string;
    if (dn_looksLikeOpenAIWidgetMarkup(raw)) {
        NSAttributedString *cleaned = dn_formatWidgetMarkup(raw);
        ((void (*)(id, SEL, id))orig_tvSetAttributedText)(self, _cmd, cleaned);
        dn_hideWidgetCodeHeaderIfNeeded(self);
        return;
    }
    ((void (*)(id, SEL, id))orig_tvSetAttributedText)(self, _cmd, attrText);
}

static IMP orig_tvSetText = NULL;
static void hook_tvSetText(UITextView *self, SEL _cmd, NSString *text) {
    if (dn_looksLikeOpenAIWidgetMarkup(text)) {
        NSAttributedString *cleaned = dn_formatWidgetMarkup(text);
        ((void (*)(id, SEL, id))orig_tvSetAttributedText)(self, @selector(setAttributedText:), cleaned);
        dn_hideWidgetCodeHeaderIfNeeded(self);
        return;
    }
    ((void (*)(id, SEL, id))orig_tvSetText)(self, _cmd, text);
}

static IMP orig_tvLayoutSubviews = NULL;
static void hook_tvLayoutSubviews(UITextView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_tvLayoutSubviews)(self, _cmd);
    NSString *raw = self.text;
    if (raw.length >= 16 && dn_looksLikeOpenAIWidgetMarkup(raw)) {
        NSAttributedString *cleaned = dn_formatWidgetMarkup(raw);
        ((void (*)(id, SEL, id))orig_tvSetAttributedText)(self, @selector(setAttributedText:), cleaned);
        dn_hideWidgetCodeHeaderIfNeeded(self);
    }
}

static IMP orig_cellLayoutSubviews = NULL;
static void hook_cellLayoutSubviews(UICollectionViewCell *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_cellLayoutSubviews)(self, _cmd);
    [[DNTTSBarHelper shared] ensureBarInCell:self];
}

static IMP orig_cellPreferredAttrs = NULL;
static UICollectionViewLayoutAttributes *hook_cellPreferredAttrs(UICollectionViewCell *self, SEL _cmd, UICollectionViewLayoutAttributes *attrs) {
    UICollectionViewLayoutAttributes *res = ((UICollectionViewLayoutAttributes *(*)(id, SEL, id))orig_cellPreferredAttrs)(self, _cmd, attrs);
    if (dn_isTTSEnabled() && dn_containsMarkdownView(self.contentView)) {
        CGRect f = res.frame;
        f.size.height += 34.0;
        res.frame = f;
    }
    return res;
}

static void dn_swizzle(Class cls, SEL sel, IMP replacement, IMP *outOrig) {
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    *outOrig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, replacement, method_getTypeEncoding(m))) {
        method_setImplementation(m, replacement);
    }
}

__attribute__((constructor))
static void dn_chatgpt16fix_init(void) {
    @autoreleasepool {
        // 1. Version spoof (replaces ChatGBeFree.dylib)
        dn_swizzle([NSBundle class], @selector(infoDictionary), (IMP)hook_infoDictionary, &orig_infoDictionary);

        // 2. Widget <box>/<row>/<badge>/<icon> -> clean styled text (covers setAttributedText, setText, and Highlightr NSTextStorage)
        dn_swizzle([UITextView class], @selector(setAttributedText:), (IMP)hook_tvSetAttributedText, &orig_tvSetAttributedText);
        dn_swizzle([UITextView class], @selector(setText:), (IMP)hook_tvSetText, &orig_tvSetText);
        dn_swizzle([UITextView class], @selector(layoutSubviews), (IMP)hook_tvLayoutSubviews, &orig_tvLayoutSubviews);

        // 3. Hook ChatGPT assistant message cell once ChatGPT.framework is loaded
        dispatch_async(dispatch_get_main_queue(), ^{
            Class cellCls = NSClassFromString(@"_TtC15ChatGPTMessages38VerticallySelfSizingCollectionViewCell");
            if (cellCls) {
                dn_swizzle(cellCls, @selector(layoutSubviews), (IMP)hook_cellLayoutSubviews, &orig_cellLayoutSubviews);
                dn_swizzle(cellCls, @selector(preferredLayoutAttributesFittingAttributes:), (IMP)hook_cellPreferredAttrs, &orig_cellPreferredAttrs);
            }
            [[NSNotificationCenter defaultCenter] addObserver:[DNChatTTSManager shared]
                                                     selector:@selector(refreshFloatingRestoreButton)
                                                         name:UIApplicationDidBecomeActiveNotification
                                                       object:nil];
            [[DNChatTTSManager shared] refreshFloatingRestoreButton];
        });

        NSLog(@"[ChatGPT16Fix] Loaded successfully (WidgetFix + ReadAloud TTS)");
    }
}
