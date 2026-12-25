#import "OverlayButtonLayout.h"
#import "../Runtime/Preferences.h"

NSString *const DNYTOverlayZoneTop = @"top";
NSString *const DNYTOverlayZoneBelow = @"below";
NSString *const DNYTOverlayZoneBottom = @"bottom";
NSString *const DNYTOverlayZoneFullscreen = @"fullscreen";
NSString *const DNYTOverlayZoneLeft = @"left";
NSString *const DNYTOverlayZoneMenu = @"menu";

static NSString *const DNYTOverlayLayoutKey = @"DNYT.Preference.Player.ButtonLayout";
static NSString *const DNYTDownloadPlacementKey = @"DNYT.Preference.Downloads.Placement";

NSString *const DNYTOverlayNamesKey = @"DNYT.Preference.Overlay.Names";

NSString *DNYTOverlayButtonName(NSString *identifier, NSString *fallback) {
    NSDictionary *names = [NSUserDefaults.standardUserDefaults dictionaryForKey:DNYTOverlayNamesKey];
    NSString *name = identifier.length != 0 ? names[identifier] : nil;
    return [name isKindOfClass:NSString.class] && name.length != 0 ? name : fallback;
}

NSArray<NSDictionary *> *DNYTOverlayButtonCatalog(void) {
    return @[
        @{@"id": @"loop", @"title": @"Loop", @"symbol": @"repeat", @"key": DNYTLoopKey},
        @{@"id": @"quality", @"title": @"Quality", @"symbol": @"slider.horizontal.3", @"text": @"720p",
          @"key": @"DNYT.Preference.Player.QualityButton"},
        @{@"id": @"speed", @"title": @"Speed", @"symbol": @"speedometer", @"key": DNYTSpeedKey},
        @{@"id": @"sponsorblock", @"title": @"SponsorBlock", @"symbol": @"shield.lefthalf.filled",
          @"key": @"DNYT.Preference.SponsorBlock.OverlayButton"},
        @{@"id": @"sleeptimer", @"title": @"Sleep Timer", @"symbol": @"moon.zzz", @"key": DNYTSleepTimerKey},
        @{@"id": @"pip", @"title": @"Picture in Picture", @"symbol": @"pip", @"key": DNYTPiPKey},
        @{@"id": @"transcript", @"title": @"Transcript", @"symbol": @"doc.plaintext",
          @"key": @"DNYT.Preference.Playback.Transcript"},
        @{@"id": @"mute", @"title": @"Mute", @"symbol": @"speaker.wave.2.fill", @"key": @"DNYT.Preference.Player.MuteButton"},
        @{@"id": @"share", @"title": @"Share", @"symbol": @"square.and.arrow.up", @"key": @"DNYT.Preference.Player.ShareButton"},
        @{@"id": @"copylink", @"title": @"Copy Link", @"symbol": @"link", @"key": @"DNYT.Preference.Player.CopyLinkButton"},
        @{@"id": @"downloads", @"title": @"Download", @"symbol": @"arrow.down.circle"}
    ];
}

NSArray<NSString *> *DNYTOverlayZones(void) {
    return @[DNYTOverlayZoneTop, DNYTOverlayZoneBelow, DNYTOverlayZoneBottom, DNYTOverlayZoneFullscreen,
             DNYTOverlayZoneLeft, DNYTOverlayZoneMenu];
}

// Saved layout with every catalog button in exactly one zone; new or
// unknown buttons go in the row under YouTube's, like before.
static NSDictionary<NSString *, NSArray<NSString *> *> *DNYTOverlayLayout(void) {
    static NSDictionary *cachedStored;
    static NSDictionary *cachedLayout;
    id stored = DNYTPreferenceObject(DNYTOverlayLayoutKey);
    if (![stored isKindOfClass:NSDictionary.class]) stored = @{};
    if (cachedLayout != nil && [cachedStored isEqualToDictionary:stored]) return cachedLayout;

    NSMutableSet<NSString *> *known = [NSMutableSet set];
    for (NSDictionary *button in DNYTOverlayButtonCatalog()) [known addObject:button[@"id"]];
    NSMutableSet<NSString *> *placed = [NSMutableSet set];
    NSMutableDictionary *layout = [NSMutableDictionary dictionary];
    for (NSString *zone in DNYTOverlayZones()) {
        NSMutableArray *ids = [NSMutableArray array];
        id list = stored[zone];
        for (id identifier in [list isKindOfClass:NSArray.class] ? list : @[]) {
            if (![identifier isKindOfClass:NSString.class] || ![known containsObject:identifier] ||
                [placed containsObject:identifier]) continue;
            [ids addObject:identifier];
            [placed addObject:identifier];
        }
        layout[zone] = ids;
    }
    for (NSDictionary *button in DNYTOverlayButtonCatalog()) {
        if (![placed containsObject:button[@"id"]]) [layout[DNYTOverlayZoneBelow] addObject:button[@"id"]];
    }
    cachedStored = [stored copy];
    cachedLayout = [layout copy];
    return cachedLayout;
}

NSString *DNYTOverlayButtonZone(NSString *identifier) {
    NSDictionary *layout = DNYTOverlayLayout();
    for (NSString *zone in DNYTOverlayZones()) {
        if ([layout[zone] containsObject:identifier]) return zone;
    }
    return DNYTOverlayZoneBelow;
}

NSArray<NSString *> *DNYTOverlayZoneOrder(NSString *zone) {
    return DNYTOverlayLayout()[zone] ?: @[];
}

void DNYTSetOverlayLayout(NSDictionary<NSString *, NSArray<NSString *> *> *layout) {
    DNYTSetPreferenceObject(DNYTOverlayLayoutKey, layout.count != 0 ? layout : nil);
}

static NSString *DNYTOverlayButtonKey(NSString *identifier) {
    for (NSDictionary *button in DNYTOverlayButtonCatalog()) {
        if ([button[@"id"] isEqualToString:identifier]) return button[@"key"];
    }
    return nil;
}

// The download button's placement also covers YouTube's own download button.
BOOL DNYTOverlayButtonEnabled(NSString *identifier) {
    if ([identifier isEqualToString:@"downloads"]) {
        const NSInteger placement = DNYTDownloadPlacement();
        return placement == 1 || placement == 3;
    }
    NSString *key = DNYTOverlayButtonKey(identifier);
    return key != nil && [NSUserDefaults.standardUserDefaults boolForKey:key];
}

void DNYTSetOverlayButtonEnabled(NSString *identifier, BOOL enabled) {
    if (DNYTOverlayButtonEnabled(identifier) == enabled) return;
    if ([identifier isEqualToString:@"downloads"]) {
        // hiding our button keeps downloads on through YouTube's button
        const NSInteger placement = DNYTDownloadPlacement();
        DNYTSetPreferenceObject(DNYTDownloadPlacementKey,
                                  @(enabled ? (placement == 2 ? 3 : 1) : 2));
        return;
    }
    NSString *key = DNYTOverlayButtonKey(identifier);
    if (key != nil) DNYTSetPreference(key, enabled);
}

static NSString *const DNYTNativeTopOrderKey = @"DNYT.Preference.Player.TopOrder";

NSArray<NSString *> *DNYTNativeTopDefaultOrder(void) {
    return @[@"autoplay", @"cast", @"captions", @"gear"];
}

NSDictionary<NSString *, NSString *> *DNYTNativeTopIdentifiers(void) {
    return @{@"autoplay": @"id.autoplay.toggle.button", @"cast": @"id.mdx.playbackroute.button",
             @"captions": @"id.player.watch.captions.button", @"gear": @"id.player.overflow.button"};
}

NSArray<NSString *> *DNYTNativeTopOrder(void) {
    NSMutableArray *order = [NSMutableArray array];
    id stored = DNYTPreferenceObject(DNYTNativeTopOrderKey);
    for (id name in [stored isKindOfClass:NSArray.class] ? stored : @[]) {
        if ([DNYTNativeTopDefaultOrder() containsObject:name] && ![order containsObject:name]) [order addObject:name];
    }
    for (NSString *name in DNYTNativeTopDefaultOrder()) {
        if (![order containsObject:name]) [order addObject:name];
    }
    return order;
}

NSArray<NSString *> *DNYTTopRowOrder(void) {
    NSMutableArray *order = [NSMutableArray array];
    id stored = DNYTPreferenceObject(DNYTNativeTopOrderKey);
    for (id name in [stored isKindOfClass:NSArray.class] ? stored : @[]) {
        if ([name isKindOfClass:NSString.class] && ![order containsObject:name]) [order addObject:name];
    }
    return order;
}

void DNYTSetNativeTopOrder(NSArray<NSString *> *order) {
    const BOOL standard = order == nil || [order isEqualToArray:DNYTNativeTopDefaultOrder()];
    DNYTSetPreferenceObject(DNYTNativeTopOrderKey, standard ? nil : [order copy]);
}
