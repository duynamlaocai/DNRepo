#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <string>
#import <vector>
#import <algorithm>
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../Runtime/Localization.h"
#import <objc/message.h>
#import "../Downloads/DownloadLog.h"

// The iPhone bar under the video comes in the watch response as a list of
// buttons whose last entry is ⋯. YouTube's template shows as many as fit and
// moves the rest into ⋯, next to the ⋯ entry's own items (Save, Download,
// Report). Rewriting that list before the response is parsed puts YouTube's
// own buttons in the user's order, drops hidden ones, and lets ⋯ items take
// the free spots.

// Buttons YouTube has sent this device, so the editor only offers ones that
// exist here (Clip, Thanks and the like only show on some videos).
extern "C" void DNYTNoteActionBarButtons(NSArray<NSString *> *names) {
    static NSMutableSet<NSString *> *seen;
    static dispatch_once_t once;
    NSString *const key = @"DNYT.State.ActionBarSeen";
    dispatch_once(&once, ^{
        id stored = [NSUserDefaults.standardUserDefaults objectForKey:key];
        seen = [NSMutableSet setWithArray:[stored isKindOfClass:NSArray.class] ? stored : @[]];
    });
    BOOL added = NO;
    @synchronized (seen) {
        for (NSString *name in names) {
            if (name.length != 0 && ![seen containsObject:name]) {
                [seen addObject:name];
                added = YES;
            }
        }
        if (added) [NSUserDefaults.standardUserDefaults setObject:seen.allObjects forKey:key];
    }
}

// The fullscreen bar's buttons in the order the response lists them, after
// any rewrite. Comments, Ask and ⋯ share one id in the drawn bar, so its
// layout code names them from this.
static NSArray<NSString *> *DNYTFullscreenNames;

extern "C" NSArray<NSString *> *DNYTFullscreenBarNames(void) {
    @synchronized (NSArray.class) {
        return DNYTFullscreenNames;
    }
}

static void DNYTSetFullscreenBarNames(NSArray<NSString *> *names) {
    @synchronized (NSArray.class) {
        DNYTFullscreenNames = [names copy];
    }
}

namespace {

struct PBField {
    uint64_t number;
    int type;
    uint64_t value;
    std::string bytes;
};

bool PBReadVarint(const std::string &data, size_t &index, uint64_t &out) {
    out = 0;
    for (int shift = 0; shift < 64; shift += 7) {
        if (index >= data.size()) return false;
        const uint8_t byte = (uint8_t)data[index++];
        out |= (uint64_t)(byte & 0x7f) << shift;
        if (byte < 0x80) return true;
    }
    return false;
}

void PBWriteVarint(std::string &out, uint64_t value) {
    while (value >= 0x80) {
        out.push_back((char)((value & 0x7f) | 0x80));
        value >>= 7;
    }
    out.push_back((char)value);
}

bool PBParse(const std::string &data, std::vector<PBField> &fields) {
    size_t index = 0;
    while (index < data.size()) {
        uint64_t key = 0;
        if (!PBReadVarint(data, index, key)) return false;
        PBField field;
        field.number = key >> 3;
        field.type = (int)(key & 7);
        field.value = 0;
        if (field.number == 0) return false;
        switch (field.type) {
            case 0:
                if (!PBReadVarint(data, index, field.value)) return false;
                break;
            case 1:
                if (index + 8 > data.size()) return false;
                field.bytes = data.substr(index, 8);
                index += 8;
                break;
            case 5:
                if (index + 4 > data.size()) return false;
                field.bytes = data.substr(index, 4);
                index += 4;
                break;
            case 2: {
                uint64_t length = 0;
                if (!PBReadVarint(data, index, length) || length > data.size() - index) return false;
                field.bytes = data.substr(index, (size_t)length);
                index += (size_t)length;
                break;
            }
            default:
                return false;
        }
        fields.push_back(std::move(field));
    }
    return true;
}

std::string PBSerialize(const std::vector<PBField> &fields) {
    std::string out;
    for (const PBField &field : fields) {
        PBWriteVarint(out, (field.number << 3) | (uint64_t)field.type);
        if (field.type == 0) {
            PBWriteVarint(out, field.value);
        } else if (field.type == 2) {
            PBWriteVarint(out, field.bytes.size());
            out += field.bytes;
        } else {
            out += field.bytes;
        }
    }
    return out;
}

PBField PBMessage(uint64_t number, const std::string &bytes) {
    PBField field;
    field.number = number;
    field.type = 2;
    field.value = 0;
    field.bytes = bytes;
    return field;
}

bool PBContains(const std::string &data, const char *needle) {
    return data.find(needle) != std::string::npos;
}

// Field numbers in the bar model.
const uint64_t DNYTBarModelField = 2185;      // the bar
const uint64_t DNYTBarEntryField = 1;         // one button, repeated
const uint64_t DNYTEntryRendererField = 10;   // the button's renderer
const uint64_t DNYTOverflowField = 37098;     // ⋯, inside its renderer
const uint64_t DNYTOverflowItemField = 2;     // ⋯'s own items
const uint64_t DNYTOverflowCopyField = 3;     // menu versions of the bar buttons

// The renderer kinds whose field number says what they are.
const uint64_t DNYTLikeRenderer = 484585818;
const uint64_t DNYTDislikeRenderer = 484590786;
const uint64_t DNYTSaveRenderer = 484598023;
const uint64_t DNYTDownloadRenderer = 33561776;
const uint64_t DNYTButtonRenderer = 461054335;
const uint64_t DNYTAskRenderer = 489973921;

// The setting name ("Like", "Save", ...) of a renderer, or nil.
NSString *DNYTRendererName(const std::string &renderer) {
    std::vector<PBField> fields;
    if (!PBParse(renderer, fields) || fields.empty()) return nil;
    const uint64_t kind = fields.front().number;
    if (kind == DNYTLikeRenderer) return @"Like";
    if (kind == DNYTDislikeRenderer) return @"Dislike";
    if (kind == DNYTSaveRenderer) return @"Save";
    if (kind == DNYTDownloadRenderer) return @"Download";
    if (kind == DNYTOverflowField) return @"Overflow";
    // Thanks comes in the same renderer as Ask in the fullscreen ⋯ menu.
    const bool thanks = PBContains(renderer, "/dollar_sign_heart") || PBContains(renderer, "/money_heart") ||
        PBContains(renderer, "/thanks");
    if (kind == DNYTAskRenderer) return thanks ? @"Thanks" : @"Ask";
    if (kind != DNYTButtonRenderer) return nil;
    if (PBContains(renderer, "/share_24pt") || PBContains(renderer, "id.video.share.button")) return @"Share";
    if (PBContains(renderer, "/spark_24pt") || PBContains(renderer, "you-chat-entrypoint")) return @"Ask";
    if (PBContains(renderer, "/flag_24pt")) return @"Report";
    if (PBContains(renderer, "/scissors")) return @"Clip";
    if (PBContains(renderer, "/remix")) return @"Remix";
    if (thanks) return @"Thanks";
    if (PBContains(renderer, "/hype")) return @"Hype";
    // Live chat replay has a chat bubble too; keep it apart from Comments.
    if (PBContains(renderer, "live_chat") || PBContains(renderer, "live-chat") || PBContains(renderer, "chat_replay")) return @"LiveChat";
    if (PBContains(renderer, "/text_bubble") || PBContains(renderer, "comment-item-section")) return @"Comments";
    if (PBContains(renderer, "/bookmark")) return @"Save";
    if (PBContains(renderer, "/download")) return @"Download";
    // The bag that opens a video's products (gone with Remove Products, which strips its list).
    if (PBContains(renderer, "shopping_bag") || PBContains(renderer, "/bag_") || PBContains(renderer, "/shopping")) return @"Shop";
    return nil;
}

// The renderer inside a bar entry.
bool DNYTEntryRenderer(const std::string &entry, std::string &renderer,
                         uint64_t rendererField = DNYTEntryRendererField) {
    std::vector<PBField> fields;
    if (!PBParse(entry, fields)) return false;
    for (const PBField &field : fields) {
        if (field.number == rendererField && field.type == 2) {
            renderer = field.bytes;
            return true;
        }
    }
    return false;
}

// Drops the text from the buttons inside a ⋯ item, like Save's toggle, which
// wraps its buttons instead of being one.
bool DNYTStripButtonTitles(std::string &message, int depth) {
    if (depth > 8) return false;
    std::vector<PBField> fields;
    if (!PBParse(message, fields)) return false;
    bool changed = false;
    std::vector<PBField> kept;
    for (PBField &field : fields) {
        if (field.type == 2) {
            if (field.number == DNYTButtonRenderer) {
                std::vector<PBField> button;
                if (PBParse(field.bytes, button)) {
                    const size_t before = button.size();
                    button.erase(std::remove_if(button.begin(), button.end(), [](const PBField &part) {
                        return part.number == 3 && part.type == 2;
                    }), button.end());
                    if (button.size() != before) {
                        field.bytes = PBSerialize(button);
                        changed = true;
                    }
                }
            } else if (DNYTStripButtonTitles(field.bytes, depth + 1)) {
                changed = true;
            }
        }
        kept.push_back(std::move(field));
    }
    if (changed) message = PBSerialize(kept);
    return changed;
}

// A ⋯ item drawn in the bar (Report) gets the bar's icon-button look; the
// menu's style shows as a grey pill there.
std::string DNYTBarVersion(const std::string &renderer) {
    std::vector<PBField> fields, button;
    if (!PBParse(renderer, fields) || fields.size() != 1) return renderer;
    if (fields.front().number != DNYTButtonRenderer) {
        // Save's menu version has a "Save" label that, even hidden, pushes the
        // icon out of its slot on some devices.
        std::string copy = renderer;
        DNYTStripButtonTitles(copy, 0);
        // Download's menu version is laid out as a pill (style 9), which leaves
        // its icon 16pt from the left of a bar slot. Style 7 is the plain icon.
        if (fields.front().number == DNYTDownloadRenderer) {
            std::vector<PBField> download;
            if (PBParse(fields.front().bytes, download)) {
                for (PBField &field : download) {
                    if (field.number == 14 && field.type == 0) field.value = 7;
                }
                std::vector<PBField> top;
                top.push_back(PBMessage(DNYTDownloadRenderer, PBSerialize(download)));
                copy = PBSerialize(top);
            }
        }
        return copy;
    }
    if (!PBParse(fields.front().bytes, button)) return renderer;
    // Ask and ⋯ are bare icons: style 3, kind 4, field 40 set.
    bool hasFlag = false;
    for (PBField &field : button) {
        if (field.number == 11 && field.type == 0) field.value = 3;
        if (field.number == 13 && field.type == 0) field.value = 4;
        if (field.number == 40 && field.type == 0) { field.value = 1; hasFlag = true; }
    }
    // No title: even hidden it takes room and pushes the icon left.
    button.erase(std::remove_if(button.begin(), button.end(), [](const PBField &field) {
        return field.number == 3 && field.type == 2;
    }), button.end());
    if (!hasFlag) {
        PBField flag;
        flag.number = 40;
        flag.type = 0;
        flag.value = 1;
        button.push_back(flag);
    }
    return PBSerialize({PBMessage(DNYTButtonRenderer, PBSerialize(button))});
}

// A bar button as a ⋯ row: titled (from its spoken label when it has no
// title) and in the menu's style. Goes through toggles, which wrap buttons.
std::string DNYTMenuVersion(const std::string &message, int depth = 0) {
    std::vector<PBField> fields;
    if (depth > 6 || !PBParse(message, fields)) return message;
    for (PBField &field : fields) {
        if (field.type != 2) continue;
        if (field.number != DNYTButtonRenderer) {
            field.bytes = DNYTMenuVersion(field.bytes, depth + 1);
            continue;
        }
        std::vector<PBField> button;
        if (!PBParse(field.bytes, button)) continue;
        std::string label;
        bool titled = false, hasMenuFlag = false;
        for (const PBField &part : button) {
            if (part.number == 3 && part.type == 2) titled = true;
            if (part.number == 5 && part.type == 2) label = part.bytes;
        }
        button.erase(std::remove_if(button.begin(), button.end(), [](const PBField &part) {
            return part.number == 40 && part.type == 0;
        }), button.end());
        for (PBField &part : button) {
            if (part.type != 0) continue;
            if (part.number == 7) part.value = 9;
            if (part.number == 13) part.value = 1;
            if (part.number == 14) { part.value = 1; hasMenuFlag = true; }
        }
        if (!hasMenuFlag) {
            PBField flag;
            flag.number = 14;
            flag.type = 0;
            flag.value = 1;
            button.push_back(flag);
        }
        if (!titled && !label.empty()) button.push_back(PBMessage(3, label));
        field.bytes = PBSerialize(button);
    }
    return PBSerialize(fields);
}

// A ⋯ row from a bar button. Toggles (Like, Dislike, Save) stay toggles so
// they still fill in and undo; their field 4 is the display style, 7 for a
// menu row as in YouTube's own ⋯ Save (0 in the bar draws it centered).
std::string DNYTMenuRow(const std::string &renderer) {
    std::string converted = DNYTMenuVersion(renderer);
    std::vector<PBField> top;
    if (!PBParse(converted, top) || top.size() != 1 || top.front().number == DNYTButtonRenderer ||
        top.front().type != 2) {
        return converted;
    }
    std::vector<PBField> toggle;
    if (!PBParse(top.front().bytes, toggle)) return converted;
    bool styled = false;
    for (PBField &field : toggle) {
        if (field.number == 4 && field.type == 0) {
            field.value = 7;
            styled = true;
        }
    }
    if (!styled) {
        PBField style;
        style.number = 4;
        style.type = 0;
        style.value = 7;
        toggle.push_back(style);
    }
    // Like and Dislike draw an animated icon the menu doesn't show; give
    // their off (1) and on (2) buttons YouTube's named thumb icons.
    for (PBField &field : toggle) {
        if (field.number != 1 || field.type != 2) continue;
        std::vector<PBField> wrapper;
        if (!PBParse(field.bytes, wrapper)) continue;
        for (PBField &inner : wrapper) {
            if (inner.type != 2) continue;
            std::vector<PBField> states;
            if (!PBParse(inner.bytes, states)) continue;
            for (PBField &state : states) {
                if ((state.number != 1 && state.number != 2) || state.type != 2) continue;
                std::vector<PBField> holder;
                if (!PBParse(state.bytes, holder) || holder.empty() || holder.front().number != DNYTButtonRenderer) continue;
                std::vector<PBField> button;
                if (!PBParse(holder.front().bytes, button)) continue;
                bool named = false;
                const char *thumb = nullptr;
                for (const PBField &part : button) {
                    if (part.number == 2 && part.type == 2) named = true;
                    if (part.number == 17 && part.type == 2) {
                        if (PBContains(part.bytes, "dislike")) thumb = "thumb_down_24pt";
                        else if (PBContains(part.bytes, "like")) thumb = "thumb_up_24pt";
                    }
                }
                if (named || thumb == nullptr) continue;
                std::string icon = std::string(state.number == 2 ? "youtube_fill_experimental/"
                                                                 : "youtube_outline_experimental/") + thumb;
                button.insert(button.begin(), PBMessage(2, icon));
                holder.front().bytes = PBSerialize(button);
                state.bytes = PBSerialize(holder);
            }
            inner.bytes = PBSerialize(states);
        }
        field.bytes = PBSerialize(wrapper);
    }
    top.front().bytes = PBSerialize(toggle);
    return PBSerialize(top);
}

struct DNYTBarItem {
    NSString *name;
    std::string barRenderer;
    std::string menuRenderer;
    NSUInteger position;
    bool hasMenu;  // YouTube sent a ⋯ version of it
};

// Where a bar keeps its buttons. The iPhone bar under the video lists them as
// field 1 entries with the renderer in field 10; the fullscreen bar as field
// 10 entries with it in field 15. menuItems limits which ⋯ items may move into
// the bar (nil: any).
struct DNYTBarShape {
    uint64_t entryField;
    uint64_t rendererField;
    NSSet<NSString *> *menuItems;
    BOOL noteButtons;
    NSString *logName;
    BOOL menuFromOrder;  // the fullscreen bar: buttons in menuNames go into ⋯
    NSSet<NSString *> *menuNames;
};

const DNYTBarShape DNYTWatchBarShape = {DNYTBarEntryField, DNYTEntryRendererField, nil, YES, @"model", NO, nil};

// Like's own renderer (LikeButtonViewModel) draws as a "like this video
// along with N people" pill in a menu. Dislike's (DislikeButtonViewModel)
// draws a normal row that fills while its like status entity says Dislike.
// So Like uses Dislike's renderer with the like/unlike buttons, keyed on its
// own entity (not the shared one, or a dislike would fill it too), starting
// as "Dislike" (filled) when the video is liked. Tapping it sends YouTube's
// like or unlike and flips that entity.
static const int DNYTLikeStatusLike = 0;
static const int DNYTLikeStatusDislike = 1;
static const int DNYTLikeStatusIndifferent = 2;

// The private key for the ⋯ Like row: the shared like status key (base64url
// of a small proto, "=" percent-escaped) with an extra field 15, so it's a
// valid key of the same entity type that nothing else uses.
static NSString *DNYTOwnLikeKey(NSString *key) {
    if (key.length == 0) return nil;
    NSString *base = [[key stringByRemovingPercentEncoding] ?: key
        stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    base = [base stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (base.length % 4 != 0) base = [base stringByAppendingString:@"="];
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:base options:0];
    if (raw.length == 0) return nil;
    NSMutableData *own = [raw mutableCopy];
    const uint8_t extra[] = {0x78, 0x01};
    [own appendBytes:extra length:sizeof(extra)];
    NSString *encoded = [own base64EncodedStringWithOptions:0];
    encoded = [encoded stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    encoded = [encoded stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    return [encoded stringByReplacingOccurrencesOfString:@"=" withString:@"%3D"];
}

static BOOL DNYTIsOwnLikeKey(NSString *key) {
    NSString *base = [[key stringByRemovingPercentEncoding] ?: key
        stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    base = [base stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (base.length % 4 != 0) base = [base stringByAppendingString:@"="];
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:base options:0];
    if (raw.length < 2) return NO;
    const uint8_t *bytes = (const uint8_t *)raw.bytes;
    return bytes[raw.length - 2] == 0x78 && bytes[raw.length - 1] == 0x01;
}

// Mirrors YouTube's like status into the ⋯ Like row's key: "Dislike" (which
// fills Dislike's renderer) while liked, Indifferent otherwise.
static IMP OriginalPendingAddEntity;
static IMP OriginalPendingUpdateEntity;

static id DNYTOwnLikeEntity(id entity) {
    static Class likeClass;
    static Class mutableClass;
    if (likeClass == Nil) {
        likeClass = NSClassFromString(@"YTLikeStatusEntityModel");
        mutableClass = NSClassFromString(@"YTMutableLikeStatusEntityModel");
    }
    if (likeClass == Nil || mutableClass == Nil || ![entity isKindOfClass:likeClass]) return nil;
    NSString *key = ((id (*)(id, SEL))objc_msgSend)(entity, @selector(entityKey));
    if (![key isKindOfClass:NSString.class] || DNYTIsOwnLikeKey(key)) return nil;
    NSString *ownKey = DNYTOwnLikeKey(key);
    if (ownKey == nil) return nil;
    id store = [entity respondsToSelector:@selector(entityStore)]
        ? ((id (*)(id, SEL))objc_msgSend)(entity, @selector(entityStore)) : nil;
    id own = ((id (*)(id, SEL, id, id))objc_msgSend)([mutableClass alloc],
        NSSelectorFromString(@"initWithEntityStore:entityKey:"), store, ownKey);
    if (own == nil) return nil;
    const int status = ((int (*)(id, SEL))objc_msgSend)(entity, NSSelectorFromString(@"likeStatus"));
    ((void (*)(id, SEL, int))objc_msgSend)(own, NSSelectorFromString(@"setLikeStatus:"),
        status == 0 ? 1 : 2);
    return own;
}

static void DNYTPendingAddEntity(id receiver, SEL selector, id entity, id options) {
    ((void (*)(id, SEL, id, id))OriginalPendingAddEntity)(receiver, selector, entity, options);
    id own = DNYTOwnLikeEntity(entity);
    if (own != nil) ((void (*)(id, SEL, id, id))OriginalPendingAddEntity)(receiver, selector, own, options);
}

static void DNYTPendingUpdateEntity(id receiver, SEL selector, id entity, id options, id mask, id merge) {
    ((void (*)(id, SEL, id, id, id, id))OriginalPendingUpdateEntity)(receiver, selector, entity, options, mask, merge);
    id own = DNYTOwnLikeEntity(entity);
    if (own != nil && OriginalPendingAddEntity != NULL) {
        ((void (*)(id, SEL, id, id))OriginalPendingAddEntity)(receiver, NSSelectorFromString(@"addOrReplaceEntity:options:"),
                                                             own, options);
    }
}

static std::string DNYTPlainLikeRow(const std::string &row) {
    std::vector<PBField> top;
    if (!PBParse(row, top) || top.size() != 1 || top.front().type != 2) return row;
    std::vector<PBField> wrapper;
    if (!PBParse(top.front().bytes, wrapper)) return row;
    const std::string title = DNYTLocalized(@"Like").UTF8String ?: "Like";
    std::string key;
    int status = DNYTLikeStatusIndifferent;
    std::vector<PBField> toggleField;
    for (PBField &field : wrapper) {
        if (field.number == 3 && field.type == 2) key = field.bytes;
        if (field.number == 6 && field.type == 2) {
            std::vector<PBField> entity;
            status = DNYTLikeStatusLike;  // proto3: an unset status is Like
            if (PBParse(field.bytes, entity)) {
                for (const PBField &part : entity) {
                    if (part.number == 2 && part.type == 0) status = (int)part.value;
                }
            }
        }
        if (field.number != 1 || field.type != 2) continue;
        std::vector<PBField> toggle;
        if (!PBParse(field.bytes, toggle)) continue;
        for (PBField &inner : toggle) {
            if (inner.type != 2) continue;
            std::vector<PBField> states;
            if (!PBParse(inner.bytes, states)) continue;
            for (PBField &state : states) {
                if ((state.number != 1 && state.number != 2) || state.type != 2) continue;
                std::vector<PBField> holder;
                if (!PBParse(state.bytes, holder) || holder.empty()) continue;
                std::vector<PBField> button;
                if (!PBParse(holder.front().bytes, button)) continue;
                std::vector<PBField> clean;
                for (PBField &part : button) {
                    if (part.number == 51) continue;
                    if ((part.number == 3 || part.number == 5) && part.type == 2) part.bytes = title;
                    clean.push_back(part);
                }
                holder.front().bytes = PBSerialize(clean);
                state.bytes = PBSerialize(holder);
            }
            inner.bytes = PBSerialize(states);
        }
        field.bytes = PBSerialize(toggle);
        toggleField.push_back(field);
    }
    if (key.empty() || toggleField.empty()) return row;
    NSString *ownKeyString = DNYTOwnLikeKey([NSString stringWithUTF8String:key.c_str()]);
    if (ownKeyString == nil) return row;
    const std::string ownKey = ownKeyString.UTF8String;
    std::vector<PBField> entity;
    entity.push_back(PBMessage(1, ownKey));
    PBField value;
    value.number = 2;
    value.type = 0;
    value.value = status == DNYTLikeStatusLike ? DNYTLikeStatusDislike : DNYTLikeStatusIndifferent;
    entity.push_back(value);
    std::vector<PBField> dislike;
    dislike.push_back(toggleField.front());
    dislike.push_back(PBMessage(2, ownKey));
    dislike.push_back(PBMessage(3, PBSerialize(entity)));
    PBField style;
    style.number = 4;
    style.type = 0;
    style.value = 7;
    dislike.push_back(style);
    std::vector<PBField> result;
    result.push_back(PBMessage(484590786, PBSerialize(dislike)));
    return PBSerialize(result);
}

// The watch page buttons the action bar editor put in ⋯ (DNYT.Preference.ActionBar.InMenu),
// and the names given to them there (DNYT.Preference.ActionBar.Names).
static NSSet<NSString *> *DNYTWatchMenuNames;
static NSDictionary<NSString *, NSString *> *DNYTWatchMenuTitles;

// A ⋯ row with its own name: every button in it shows the new title.
static std::string DNYTRenamedRow(const std::string &row, const std::string &title, int depth = 0) {
    if (depth > 8) return row;
    std::vector<PBField> fields;
    if (!PBParse(row, fields)) return row;
    for (PBField &field : fields) {
        if (field.type != 2) continue;
        if (field.number != DNYTButtonRenderer) {
            field.bytes = DNYTRenamedRow(field.bytes, title, depth + 1);
            continue;
        }
        std::vector<PBField> button;
        if (!PBParse(field.bytes, button)) continue;
        for (PBField &part : button) {
            if ((part.number == 3 || part.number == 5) && part.type == 2) part.bytes = title;
        }
        field.bytes = PBSerialize(button);
    }
    return PBSerialize(fields);
}

bool DNYTRewriteBar(std::string &bar, NSArray<NSString *> *order, NSSet<NSString *> *hidden,
                      const DNYTBarShape &shape = DNYTWatchBarShape) {
    std::vector<PBField> fields;
    if (!PBParse(bar, fields)) return false;

    // The bar's buttons and the ⋯ entry.
    std::vector<DNYTBarItem> items;
    NSInteger overflowIndex = -1;
    size_t firstEntry = SIZE_MAX;
    std::vector<PBField> overflowEntry, overflowRenderer, overflow;
    for (size_t index = 0; index < fields.size(); index++) {
        const PBField &field = fields[index];
        if (field.number != shape.entryField || field.type != 2) continue;
        firstEntry = MIN(firstEntry, index);
        std::string renderer;
        if (!DNYTEntryRenderer(field.bytes, renderer, shape.rendererField)) return false;
        NSString *name = DNYTRendererName(renderer);
        if ([name isEqualToString:@"Overflow"]) {
            if (overflowIndex >= 0 || !PBParse(field.bytes, overflowEntry) || !PBParse(renderer, overflowRenderer)) {
                return false;
            }
            for (const PBField &inner : overflowRenderer) {
                if (inner.number == DNYTOverflowField && inner.type == 2 && !PBParse(inner.bytes, overflow)) return false;
            }
            overflowIndex = (NSInteger)index;
            continue;
        }
        items.push_back({name, renderer, renderer, items.size(), false});
    }
    if (overflowIndex < 0 || overflow.empty()) return false;

    // Menu versions of the bar's buttons, and ⋯'s own items.
    std::vector<PBField> menuKept;
    for (const PBField &part : overflow) {
        if (part.type != 2) continue;
        NSString *name = DNYTRendererName(part.bytes);
        if (part.number == DNYTOverflowCopyField) {
            for (DNYTBarItem &item : items) {
                if (name != nil && [item.name isEqualToString:name]) {
                    item.menuRenderer = part.bytes;
                    item.hasMenu = true;
                }
            }
        } else if (part.number == DNYTOverflowItemField) {
            if (name != nil && ![name isEqualToString:@"Overflow"] &&
                (shape.menuItems == nil || [shape.menuItems containsObject:name])) {
                items.push_back({name, DNYTBarVersion(part.bytes), part.bytes, items.size(), true});
            } else if (!(shape.menuFromOrder && name != nil && [hidden containsObject:name])) {
                // ⋯'s own items (Report, Remix, Thanks) can be removed in fullscreen.
                menuKept.push_back(part);
            }
        }
    }

    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:@"Overflow"];
    for (const DNYTBarItem &item : items) {
        if (item.name != nil) [names addObject:item.name];
    }
    if (shape.noteButtons) DNYTNoteActionBarButtons(names);
    DNYTDebugLog(@"actionbar", @"%@ bar=%@", shape.logName, [names componentsJoinedByString:@","]);
    if (shape.menuFromOrder) {
        NSMutableArray<NSString *> *natural = [NSMutableArray array];
        for (const DNYTBarItem &item : items) [natural addObject:item.name ?: @"?"];
        [natural addObject:@"Overflow"];
        DNYTSetFullscreenBarNames(natural);
    }
    NSSet<NSString *> *watchMenu = shape.menuFromOrder ? nil : DNYTWatchMenuNames;
    if (order.count == 0 && hidden.count == 0 && shape.menuNames.count == 0 && watchMenu.count == 0) return false;

    // Hidden ones go; the rest follow the saved order, then YouTube's.
    std::vector<DNYTBarItem> shown;
    for (const DNYTBarItem &item : items) {
        if (item.name != nil && [hidden containsObject:item.name]) continue;
        shown.push_back(item);
    }
    // Buttons the order doesn't name (e.g. live chat replay) keep YouTube's order among
    // themselves and go just before ⋯, which YouTube keeps last.
    const NSUInteger overflowRank = [order indexOfObject:@"Overflow"];
    std::stable_sort(shown.begin(), shown.end(), [order, overflowRank](const DNYTBarItem &left, const DNYTBarItem &right) {
        auto rank = [&](const DNYTBarItem &item) -> double {
            NSUInteger found = item.name != nil ? [order indexOfObject:item.name] : NSNotFound;
            if (found != NSNotFound) return (double)found;
            if (overflowRank != NSNotFound) return (double)overflowRank - 0.5 + (double)item.position / 100000.0;
            return (double)order.count + (double)item.position;
        };
        return rank(left) < rank(right);
    });

    // Buttons the user put in ⋯ go into its menu, as ⋯'s own items: the
    // landscape menu only lists those, the portrait sheet lists both. Ask can
    // come twice (on the bar and in ⋯), so each name goes in once.
    std::vector<PBField> movedIn;
    if (shape.menuFromOrder && shape.menuNames.count != 0) {
        std::vector<DNYTBarItem> bar;
        NSMutableSet<NSString *> *moved = [NSMutableSet set];
        for (const DNYTBarItem &item : shown) {
            if (item.name != nil && [shape.menuNames containsObject:item.name] &&
                [@[@"Like", @"Dislike", @"Comments", @"Save", @"Share", @"Ask", @"LiveChat"] containsObject:item.name]) {
                if ([moved containsObject:item.name]) continue;
                [moved addObject:item.name];
                // YouTube's menu Like is a "N other people" pill, so Like gets a
                // normal row made from its bar button like Dislike.
                const bool useMenu = item.hasMenu && ![item.name isEqualToString:@"Like"];
                std::string row = useMenu ? item.menuRenderer : DNYTMenuRow(item.barRenderer);
                if ([item.name isEqualToString:@"Like"]) row = DNYTPlainLikeRow(row);
                movedIn.push_back(PBMessage(DNYTOverflowItemField, row));
            } else {
                bar.push_back(item);
            }
        }
        shown = bar;
    }
    // The watch page: buttons put in ⋯ in the action bar editor leave the bar for its menu.
    if (watchMenu.count != 0 && ![hidden containsObject:@"Overflow"]) {
        std::vector<DNYTBarItem> bar;
        for (const DNYTBarItem &item : shown) {
            if (item.name == nil || ![watchMenu containsObject:item.name]) {
                bar.push_back(item);
                continue;
            }
            const bool useMenu = item.hasMenu && ![item.name isEqualToString:@"Like"];
            std::string row = useMenu ? item.menuRenderer : DNYTMenuRow(item.barRenderer);
            if ([item.name isEqualToString:@"Like"]) row = DNYTPlainLikeRow(row);
            NSString *title = DNYTWatchMenuTitles[item.name];
            if ([title isKindOfClass:NSString.class] && title.length != 0) row = DNYTRenamedRow(row, title.UTF8String);
            movedIn.push_back(PBMessage(DNYTOverflowItemField, row));
        }
        shown = bar;
    }
    menuKept.insert(menuKept.end(), movedIn.begin(), movedIn.end());

    if (shape.menuFromOrder) {
        NSMutableArray<NSString *> *drawn = [NSMutableArray array];
        for (const DNYTBarItem &item : shown) [drawn addObject:item.name ?: @"?"];
        NSUInteger overflowAt = drawn.count;
        const NSUInteger overflowRank = [order indexOfObject:@"Overflow"];
        if (overflowRank != NSNotFound) {
            for (NSUInteger at = 0; at < drawn.count; at++) {
                const NSUInteger rank = [order indexOfObject:drawn[at]];
                if (rank != NSNotFound && rank > overflowRank) { overflowAt = at; break; }
            }
        }
        [drawn insertObject:@"Overflow" atIndex:overflowAt];
        DNYTSetFullscreenBarNames(drawn);
    }
    NSMutableArray<NSString *> *shownNames = [NSMutableArray array];
    for (const DNYTBarItem &item : shown) [shownNames addObject:item.name ?: @"?"];
    DNYTDebugLog(@"actionbar", @"%@ rewritten=%@,Overflow", shape.logName, [shownNames componentsJoinedByString:@","]);

    // ⋯ keeps its button and unknown items; its copies match the new bar.
    std::vector<PBField> newOverflow;
    bool copiesWritten = false;
    for (const PBField &part : overflow) {
        if (part.number == DNYTOverflowItemField && part.type == 2) continue;
        if (part.number == DNYTOverflowCopyField && part.type == 2) {
            if (!copiesWritten) {
                for (const PBField &kept : menuKept) newOverflow.push_back(kept);
                if (!shape.menuFromOrder) for (const DNYTBarItem &item : shown) newOverflow.push_back(PBMessage(DNYTOverflowCopyField, item.menuRenderer));
                copiesWritten = true;
            }
            continue;
        }
        newOverflow.push_back(part);
        // ⋯'s own items went right after its button.
        if (part.number == 1 && !copiesWritten) {
            for (const PBField &kept : menuKept) newOverflow.push_back(kept);
            if (!shape.menuFromOrder) for (const DNYTBarItem &item : shown) newOverflow.push_back(PBMessage(DNYTOverflowCopyField, item.menuRenderer));
            copiesWritten = true;
        }
    }
    if (!copiesWritten) {
        for (const PBField &kept : menuKept) newOverflow.push_back(kept);
        if (!shape.menuFromOrder) for (const DNYTBarItem &item : shown) newOverflow.push_back(PBMessage(DNYTOverflowCopyField, item.menuRenderer));
    }
    for (PBField &inner : overflowRenderer) {
        if (inner.number == DNYTOverflowField) inner.bytes = PBSerialize(newOverflow);
    }
    for (PBField &part : overflowEntry) {
        if (part.number == shape.rendererField) part.bytes = PBSerialize(overflowRenderer);
    }

    std::vector<PBField> rebuilt;
    for (size_t index = 0; index < fields.size(); index++) {
        if (index == firstEntry) {
            // ⋯ goes where the order puts it in the fullscreen bar, last otherwise.
            size_t overflowAt = shown.size();
            const NSUInteger overflowRank = shape.menuFromOrder ? [order indexOfObject:@"Overflow"] : NSNotFound;
            if (overflowRank != NSNotFound) {
                for (size_t at = 0; at < shown.size(); at++) {
                    const NSUInteger rank = shown[at].name != nil ? [order indexOfObject:shown[at].name] : NSNotFound;
                    if (rank != NSNotFound && rank > overflowRank) {
                        overflowAt = at;
                        break;
                    }
                }
            }
            // The watch page's ⋯ can be removed in the action bar editor (not the fullscreen bar's).
            const bool dropOverflow = !shape.menuFromOrder && [hidden containsObject:@"Overflow"];
            for (size_t at = 0; at <= shown.size(); at++) {
                if (at == overflowAt && !dropOverflow) rebuilt.push_back(PBMessage(shape.entryField, PBSerialize(overflowEntry)));
                if (at == shown.size()) break;
                rebuilt.push_back(PBMessage(shape.entryField,
                                            PBSerialize({PBMessage(shape.rendererField, shown[at].barRenderer)})));
            }
        }
        if (fields[index].number == shape.entryField && fields[index].type == 2) continue;
        PBField field = fields[index];
        // Field 20 is how many entries the fullscreen bar shows (4 on iPad,
        // so three buttons and ⋯); the rest were cut. Fit everything the user
        // kept in the bar.
        if (shape.menuFromOrder && field.number == 20 && field.type == 0 && field.value < shown.size() + 1) {
            DNYTDebugLog(@"actionbar", @"fullscreen bar limit %llu -> %zu", (unsigned long long)field.value, shown.size() + 1);
            field.value = shown.size() + 1;
        }
        rebuilt.push_back(field);
    }
    bar = PBSerialize(rebuilt);
    return true;
}

// The chip bar (iPad, and iPhones that get the iPad layout): field 17 of
// its model is a flat list of {renderer} entries, the like/dislike pill one
// entry, and no ⋯. Reordering here instead of moving cells keeps the order
// when the row is too narrow and scrolls.
const uint64_t DNYTChipBarModelField = 389155117;
const uint64_t DNYTChipBarListField = 17;
const uint64_t DNYTPillRenderer = 484586709;

// One list of chip entries (field 1 each): hidden ones go, the rest follow the saved order.
static bool DNYTRewriteChipList(std::string &listBytes, NSArray<NSString *> *order, NSSet<NSString *> *hidden) {
        std::vector<PBField> list;
        if (!PBParse(listBytes, list)) return false;
        std::vector<DNYTBarItem> items;
        std::vector<PBField> others;
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        size_t first = SIZE_MAX;
        for (size_t index = 0; index < list.size(); index++) {
            const PBField &entry = list[index];
            if (entry.number != 1 || entry.type != 2) continue;
            first = MIN(first, index);
            std::vector<PBField> parts;
            NSString *name = nil;
            bool pill = false;
            if (PBParse(entry.bytes, parts) && !parts.empty() && parts.front().type == 2) {
                std::vector<PBField> renderer;
                pill = PBParse(parts.front().bytes, renderer) && !renderer.empty() &&
                    renderer.front().number == DNYTPillRenderer;
                name = pill ? @"Like" : DNYTRendererName(parts.front().bytes);
            }
            if (name != nil) [names addObject:name];
            if (pill) [names addObject:@"Dislike"];
            // The pill goes only when both halves are hidden; one half is
            // collapsed in the layout hooks.
            const bool gone = name != nil && [hidden containsObject:name] &&
                (!pill || [hidden containsObject:@"Dislike"]);
            if (!gone) items.push_back({name, entry.bytes, entry.bytes, items.size(), false});
        }
        DNYTNoteActionBarButtons(names);
        DNYTDebugLog(@"actionbar", @"chips bar=%@", [names componentsJoinedByString:@","]);
        if (first == SIZE_MAX || (order.count == 0 && hidden.count == 0)) return false;
        // As above: unnamed buttons go just before ⋯, not after it.
        const NSUInteger overflowRank = [order indexOfObject:@"Overflow"];
        std::stable_sort(items.begin(), items.end(), [order, overflowRank](const DNYTBarItem &left, const DNYTBarItem &right) {
            auto rank = [&](const DNYTBarItem &item) -> double {
                NSUInteger found = item.name != nil ? [order indexOfObject:item.name] : NSNotFound;
                // The like/dislike pill sits where the first of its halves is, as in the editor.
                if ([item.name isEqualToString:@"Like"]) found = MIN(found, [order indexOfObject:@"Dislike"]);
                if (found != NSNotFound) return (double)found;
                if (overflowRank != NSNotFound) return (double)overflowRank - 0.5 + (double)item.position / 100000.0;
                return (double)order.count + (double)item.position;
            };
            return rank(left) < rank(right);
        });
        std::vector<PBField> rebuilt;
        for (size_t index = 0; index < list.size(); index++) {
            if (index == first) {
                for (const DNYTBarItem &item : items) rebuilt.push_back(PBMessage(1, item.barRenderer));
            }
            if (list[index].number == 1 && list[index].type == 2) continue;
            rebuilt.push_back(list[index]);
        }
        listBytes = PBSerialize(rebuilt);
        return true;
}

// Where the chip list is: field 17 of the model, or (since late 2026) field 18 → 37057.
const uint64_t DNYTChipBarWrapperField = 18;
const uint64_t DNYTChipBarNestedListField = 37057;

bool DNYTRewriteChipBar(std::string &model, NSArray<NSString *> *order, NSSet<NSString *> *hidden) {
    std::vector<PBField> fields;
    if (!PBParse(model, fields)) return false;
    bool changed = false;
    for (PBField &field : fields) {
        if (field.type != 2) continue;
        if (field.number == DNYTChipBarListField) {
            if (DNYTRewriteChipList(field.bytes, order, hidden)) changed = true;
        } else if (field.number == DNYTChipBarWrapperField) {
            std::vector<PBField> wrapper;
            if (!PBParse(field.bytes, wrapper)) continue;
            bool inner = false;
            for (PBField &part : wrapper) {
                if (part.number == DNYTChipBarNestedListField && part.type == 2 &&
                    DNYTRewriteChipList(part.bytes, order, hidden)) inner = true;
            }
            if (inner) {
                field.bytes = PBSerialize(wrapper);
                changed = true;
            }
        }
    }
    if (changed) model = PBSerialize(fields);
    return changed;
}

// The fullscreen bar under the progress bar: same list as the bar under the
// video, in its own fields. Only ⋯ items the fullscreen editor knows can move in.
const uint64_t DNYTFullscreenBarModelField = 386137609;
const DNYTBarShape DNYTFullscreenBarShape = {10, 15, nil, NO, @"fullscreen", YES, nil};

struct DNYTBarPrefs {
    NSArray *fullscreenOrder;
    NSSet *fullscreenHidden;
    NSSet *fullscreenMenu;
};
static DNYTBarPrefs DNYTCurrentBarPrefs;

// Walks down the messages that hold the like button until a bar model.
// The chip bar's field tag as bytes: its buttons don't carry the like button's id any more,
// so the walk also goes into messages that hold this tag.
static const std::string &DNYTChipBarTag(void) {
    static std::string tag;
    if (tag.empty()) PBWriteVarint(tag, (DNYTChipBarModelField << 3) | 2);
    return tag;
}

bool DNYTRewriteMessage(std::string &message, int depth, NSArray *order, NSSet *hidden) {
    if (depth > 40) return false;
    std::vector<PBField> fields;
    if (!PBParse(message, fields)) return false;
    bool changed = false;
    for (PBField &field : fields) {
        if (field.type != 2) continue;
        const bool chipBar = field.number == DNYTChipBarModelField;
        if (!chipBar && !PBContains(field.bytes, "id.video.like.button") &&
            field.bytes.find(DNYTChipBarTag()) == std::string::npos) continue;
        if (field.number == DNYTBarModelField) {
            std::string bar = field.bytes;
            if (DNYTRewriteBar(bar, order, hidden)) {
                field.bytes = bar;
                changed = true;
            }
        } else if (field.number == DNYTFullscreenBarModelField) {
            std::string bar = field.bytes;
            DNYTBarShape shape = DNYTFullscreenBarShape;
            shape.menuItems = [NSSet setWithArray:@[@"Like", @"Dislike", @"Comments", @"Save", @"Share", @"Ask", @"LiveChat"]];
            shape.menuNames = DNYTCurrentBarPrefs.fullscreenMenu;
            if (DNYTRewriteBar(bar, DNYTCurrentBarPrefs.fullscreenOrder, DNYTCurrentBarPrefs.fullscreenHidden,
                                 shape)) {
                field.bytes = bar;
                changed = true;
            }
        } else if (field.number == DNYTChipBarModelField) {
            std::string bar = field.bytes;
            if (DNYTRewriteChipBar(bar, order, hidden)) {
                field.bytes = bar;
                changed = true;
            }
        } else if (DNYTRewriteMessage(field.bytes, depth + 1, order, hidden)) {
            changed = true;
        }
    }
    if (changed) message = PBSerialize(fields);
    return changed;
}

NSArray<NSString *> *DNYTBarNames(void) {
    return @[@"Like", @"Dislike", @"Share", @"Ask", @"Save", @"Download", @"Clip",
             @"Remix", @"Thanks", @"Hype", @"Report"];
}

// Extras YouTube attaches to a video in lists (search, Home, suggestions):
// - products: a row under the title with a bag icon, "1 product · Earns
//   commission", in the lockup's list of metadata rows, and the product card;
// - AI summaries: the "Summary" box under the video.
// The product card and the summary both come next to the video (field 18) in
// field 33. Field 34 only comes with them and leaves an empty expand arrow.
const uint64_t DNYTLockupVideoField = 18;
const uint64_t DNYTLockupAttachmentField = 33;
const uint64_t DNYTLockupAttachmentTokenField = 34;
const uint64_t DNYTMetadataRowsField = 514549827;
const uint64_t DNYTMetadataRowField = 1;

const char *const DNYTProductMarkers[] = {
    "gstatic.com/shopping", "answer/6342839", "/bag_24pt",
};
// The summary's help link and feedback tag.
const char *const DNYTSummaryMarkers[] = {
    "answer/14089423", "PAfeedback_genai",
};

struct DNYTLockupStrip {
    bool products;
    bool summaries;
};

bool DNYTHasAny(const std::string &data, const char *const *markers, size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (PBContains(data, markers[i])) return true;
    }
    return false;
}

bool DNYTHasProductMarker(const std::string &data) {
    return DNYTHasAny(data, DNYTProductMarkers,
                        sizeof(DNYTProductMarkers) / sizeof(*DNYTProductMarkers));
}

bool DNYTHasSummaryMarker(const std::string &data) {
    return DNYTHasAny(data, DNYTSummaryMarkers,
                        sizeof(DNYTSummaryMarkers) / sizeof(*DNYTSummaryMarkers));
}

bool DNYTHasStripMarker(const std::string &data, const DNYTLockupStrip &strip) {
    return (strip.products && DNYTHasProductMarker(data)) ||
        (strip.summaries && DNYTHasSummaryMarker(data));
}

// Drops the bag-icon row, and the empty row YouTube puts before it as a gap.
int DNYTStripProductRows(std::string &rows) {
    std::vector<PBField> fields;
    if (!PBParse(rows, fields)) return 0;
    int removed = 0;
    std::vector<PBField> kept;
    kept.reserve(fields.size());
    for (PBField &field : fields) {
        if (field.number == DNYTMetadataRowField && field.type == 2 &&
            PBContains(field.bytes, "/bag_24pt")) {
            if (!kept.empty() && kept.back().number == DNYTMetadataRowField &&
                kept.back().type == 2 && kept.back().bytes.empty()) {
                kept.pop_back();
            }
            removed++;
            continue;
        }
        kept.push_back(std::move(field));
    }
    if (removed != 0) rows = PBSerialize(kept);
    return removed;
}

int DNYTStripLockups(std::string &message, int depth, const DNYTLockupStrip &strip) {
    if (depth > 40) return 0;
    std::vector<PBField> fields;
    if (!PBParse(message, fields)) return 0;
    bool lockup = false;
    bool attachment = false;
    for (const PBField &field : fields) {
        if (field.type != 2) continue;
        if (field.number == DNYTLockupVideoField) lockup = true;
        if (field.number == DNYTLockupAttachmentField && DNYTHasStripMarker(field.bytes, strip)) {
            attachment = true;
        }
    }
    attachment = attachment && lockup;
    int removed = 0;
    std::vector<PBField> kept;
    kept.reserve(fields.size());
    for (PBField &field : fields) {
        if (attachment && (field.number == DNYTLockupAttachmentField ||
                           field.number == DNYTLockupAttachmentTokenField)) {
            if (field.number == DNYTLockupAttachmentField) removed++;
            continue;
        }
        if (field.type == 2 && DNYTHasStripMarker(field.bytes, strip)) {
            if (field.number == DNYTMetadataRowsField) {
                if (strip.products) removed += DNYTStripProductRows(field.bytes);
            } else {
                removed += DNYTStripLockups(field.bytes, depth + 1, strip);
            }
        }
        kept.push_back(std::move(field));
    }
    if (removed != 0) message = PBSerialize(kept);
    return removed;
}

}  // namespace

static bool DNYTDataHasAny(NSData *data, const char *const *markers, size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (memmem(data.bytes, data.length, markers[i], strlen(markers[i])) != NULL) return true;
    }
    return false;
}

static NSData *DNYTWithoutProducts(NSData *data, NSString *source) {
    if (data.length == 0) return data;
    DNYTLockupStrip strip;
    strip.products = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden") &&
        DNYTDataHasAny(data, DNYTProductMarkers,
                         sizeof(DNYTProductMarkers) / sizeof(*DNYTProductMarkers));
    strip.summaries = DNYTFeatureEnabled(@"DNYT.Preference.Feed.AISummariesHidden") &&
        DNYTDataHasAny(data, DNYTSummaryMarkers,
                         sizeof(DNYTSummaryMarkers) / sizeof(*DNYTSummaryMarkers));
    if (!strip.products && !strip.summaries) return data;
    std::string message((const char *)data.bytes, data.length);
    int removed = DNYTStripLockups(message, 0, strip);
    DNYTDebugLog(@"products", @"%@ removed %d items (products=%d summaries=%d)",
                   source, removed, strip.products, strip.summaries);
    if (removed == 0) return data;
    return [NSData dataWithBytes:message.data() length:message.size()];
}

// Debug: the data entries YouTube builds the card under the video from (one becomes each of its
// pages: comments, Ask, memberships, offers...), with each entry's decoded name and type number.
static NSData *DNYTRewrittenResponse(NSData *data) {
    static const char marker[] = "id.video.like.button";
    if (data.length == 0 || !DNYTFeatureEnabled(@"DNYT.Preference.Enabled")) return data;
    data = DNYTWithoutProducts(data, @"watch");
    NSArray *order = DNYTPreferenceObject(@"DNYT.Preference.ActionBar.Order");
    if (![order isKindOfClass:NSArray.class]) order = @[];
    NSMutableSet *hidden = [NSMutableSet set];
    for (NSString *name in DNYTBarNames()) {
        if (DNYTFeatureEnabled([NSString stringWithFormat:@"DNYT.Preference.ActionBar.%@Hidden", name])) {
            [hidden addObject:name];
        }
    }
    if (DNYTFeatureEnabled(@"DNYT.Preference.ActionBar.OverflowHidden")) [hidden addObject:@"Overflow"];
    // Remove Products takes the video's product list, so its Shop button would open nothing.
    const BOOL productsHidden = DNYTFeatureEnabled(@"DNYT.Preference.Overlay.ProductsHidden");
    if (productsHidden) [hidden addObject:@"Shop"];
    NSArray *watchMenu = DNYTPreferenceObject(@"DNYT.Preference.ActionBar.InMenu");
    DNYTWatchMenuNames = [watchMenu isKindOfClass:NSArray.class] ? [NSSet setWithArray:watchMenu] : nil;
    NSDictionary *watchTitles = DNYTPreferenceObject(@"DNYT.Preference.ActionBar.Names");
    DNYTWatchMenuTitles = [watchTitles isKindOfClass:NSDictionary.class] ? watchTitles : nil;
    NSArray *fullscreenOrder = DNYTPreferenceObject(@"DNYT.Preference.Fullscreen.Order");
    NSMutableSet *fullscreenHidden = [NSMutableSet set];
    for (NSString *name in @[@"Like", @"Dislike", @"Save", @"Share", @"Ask", @"LiveChat", @"Report", @"Remix", @"Thanks"]) {
        if (DNYTFeatureEnabled([NSString stringWithFormat:@"DNYT.Preference.Fullscreen.%@Hidden", name])) {
            [fullscreenHidden addObject:name];
        }
    }
    if (productsHidden) [fullscreenHidden addObject:@"Shop"];
    NSArray *fullscreenMenu = DNYTPreferenceObject(@"DNYT.Preference.Fullscreen.InMenu");
    DNYTCurrentBarPrefs = {[fullscreenOrder isKindOfClass:NSArray.class] ? fullscreenOrder : @[], fullscreenHidden,
                             [NSSet setWithArray:[fullscreenMenu isKindOfClass:NSArray.class] ? fullscreenMenu : @[]]};
    // With nothing moved or hidden this only notes which buttons exist.
    if (memmem(data.bytes, data.length, marker, sizeof(marker) - 1) == NULL &&
        memmem(data.bytes, data.length, DNYTChipBarTag().data(), DNYTChipBarTag().size()) == NULL) return data;
    std::string message((const char *)data.bytes, data.length);
    if (!DNYTRewriteMessage(message, 0, order, hidden)) return data;
    return [NSData dataWithBytes:message.data() length:message.size()];
}

static IMP OriginalGetWatchInit;
static IMP OriginalGetWatchMerge;
static IMP OriginalWatchNextInit;
static IMP OriginalSearchInit;
static IMP OriginalBrowseInit;

static id DNYTGetWatchInit(id receiver, SEL selector, NSData *data, id registry, NSError **error) {
    return ((id (*)(id, SEL, id, id, NSError **))OriginalGetWatchInit)(
        receiver, selector, DNYTRewrittenResponse(data), registry, error);
}

static void DNYTGetWatchMerge(id receiver, SEL selector, NSData *data, id registry) {
    ((void (*)(id, SEL, id, id))OriginalGetWatchMerge)(receiver, selector, DNYTRewrittenResponse(data), registry);
}

static id DNYTWatchNextInit(id receiver, SEL selector, NSData *data, id registry, NSError **error) {
    return ((id (*)(id, SEL, id, id, NSError **))OriginalWatchNextInit)(
        receiver, selector, DNYTRewrittenResponse(data), registry, error);
}

static id DNYTSearchInit(id receiver, SEL selector, NSData *data, id registry, NSError **error) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Enabled")) data = DNYTWithoutProducts(data, @"search");
    return ((id (*)(id, SEL, id, id, NSError **))OriginalSearchInit)(receiver, selector, data, registry, error);
}

static id DNYTBrowseInit(id receiver, SEL selector, NSData *data, id registry, NSError **error) {
    if (DNYTFeatureEnabled(@"DNYT.Preference.Enabled")) data = DNYTWithoutProducts(data, @"browse");
    return ((id (*)(id, SEL, id, id, NSError **))OriginalBrowseInit)(receiver, selector, data, registry, error);
}

__attribute__((constructor)) static void DNYTInstallActionBarModelHooks(void) {
    DNYTInstallInstanceHook(@"YTISearchResponse", @"initWithData:extensionRegistry:error:",
                              (IMP)DNYTSearchInit, &OriginalSearchInit);
    DNYTInstallInstanceHook(@"YTIBrowseResponse", @"initWithData:extensionRegistry:error:",
                              (IMP)DNYTBrowseInit, &OriginalBrowseInit);
    DNYTInstallInstanceHook(@"YTIGetWatchResponse", @"initWithData:extensionRegistry:error:",
                              (IMP)DNYTGetWatchInit, &OriginalGetWatchInit);
    DNYTInstallInstanceHook(@"YTIGetWatchResponse", @"mergeFromData:extensionRegistry:",
                              (IMP)DNYTGetWatchMerge, &OriginalGetWatchMerge);
    DNYTInstallInstanceHook(@"YTEntityStorePendingEdits", @"addOrReplaceEntity:options:",
                              (IMP)DNYTPendingAddEntity, &OriginalPendingAddEntity);
    DNYTInstallInstanceHook(@"YTEntityStorePendingEdits", @"updateEntity:options:mask:maskMergeOptions:",
                              (IMP)DNYTPendingUpdateEntity, &OriginalPendingUpdateEntity);
    DNYTInstallInstanceHook(@"YTIWatchNextResponse", @"initWithData:extensionRegistry:error:",
                              (IMP)DNYTWatchNextInit, &OriginalWatchNextInit);
}
