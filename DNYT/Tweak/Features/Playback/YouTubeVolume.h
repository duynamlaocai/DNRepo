#import <Foundation/Foundation.h>

// YouTube-only volume, 1.0 = 100%. Doesn't touch the phone's volume.
double DNYTYouTubeVolume(void);
double DNYTYouTubeVolumeMax(void);
void DNYTSetYouTubeVolume(double level);
void DNYTInstallYouTubeVolumeHooks(void);
