#import <UIKit/UIKit.h>

// Adds the hold-to-open-a-link gesture to the top bar's search button (once).
void DNYTAttachOpenLink(UIView *searchButton);

// Opens a YouTube link inside this app (watch, playlist or channel), without
// going through iOS, which could hand it to another YouTube app.
void DNYTOpenYouTubeLink(NSURL *URL, UIView *view);

// Offers to open a YouTube link copied before the app came to the front.
void DNYTWatchCopiedLinks(void);
