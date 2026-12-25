#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Saved playlists in the Downloads tab. Items are keys: the video ID of a
// YouTube download, or "file:<path under Downloads>" for files without one.
// A playlist downloaded from YouTube is grouped into one row in "All".
@interface DNYTDownloadPlaylist : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy, nullable) NSString *youtubeID;
@property(nonatomic, assign) BOOL downloaded;
@property(nonatomic, strong) NSDate *created;
@property(nonatomic, strong) NSMutableArray<NSString *> *items;
@end

@interface DNYTDownloadPlaylistStore : NSObject

+ (instancetype)sharedStore;

@property(nonatomic, copy, readonly) NSArray<DNYTDownloadPlaylist *> *playlists;

- (nullable DNYTDownloadPlaylist *)playlistWithIdentifier:(NSString *)identifier;
- (DNYTDownloadPlaylist *)createPlaylistWithTitle:(NSString *)title;
// Groups a playlist download. Downloading the same playlist again adds the
// new videos to the existing group.
- (void)recordDownloadOfPlaylist:(NSString *)groupID
                           title:(NSString *)title
                        videoIDs:(NSArray<NSString *> *)videoIDs
                       audioOnly:(BOOL)audioOnly;
// The key an item of a playlist download gets (audio copies are kept apart).
- (NSString *)keyForVideoID:(NSString *)videoID audioOnly:(BOOL)audioOnly;
- (nullable NSURL *)URLForKey:(NSString *)key library:(NSDictionary<NSString *, NSURL *> *)library;
- (void)renamePlaylist:(DNYTDownloadPlaylist *)playlist title:(NSString *)title;
- (void)deletePlaylist:(DNYTDownloadPlaylist *)playlist;
- (void)addKeys:(NSArray<NSString *> *)keys toPlaylist:(DNYTDownloadPlaylist *)playlist;
- (void)removeKey:(NSString *)key fromPlaylist:(DNYTDownloadPlaylist *)playlist;
- (void)setItems:(NSArray<NSString *> *)items forPlaylist:(DNYTDownloadPlaylist *)playlist;
- (void)moveItemInPlaylist:(DNYTDownloadPlaylist *)playlist
                 fromIndex:(NSUInteger)from
                   toIndex:(NSUInteger)to;
// A file without a video ID was renamed or deleted (destination nil).
- (void)fileMovedFrom:(NSURL *)source to:(nullable NSURL *)destination;

- (NSString *)keyForURL:(NSURL *)URL;
// Every downloaded media file, keyed like playlist items.
- (NSDictionary<NSString *, NSURL *> *)libraryFilesByKey;
- (NSArray<NSURL *> *)resolvedURLsForPlaylist:(DNYTDownloadPlaylist *)playlist
                                      library:(NSDictionary<NSString *, NSURL *> *)library;

@end

FOUNDATION_EXPORT NSURL *DNYTDownloadsRootDirectory(void);
FOUNDATION_EXPORT NSArray<NSURL *> *DNYTDownloadedMediaFiles(NSArray<NSString *> *categories);
FOUNDATION_EXPORT void DNYTDeleteDownloadedFile(NSURL *URL);
FOUNDATION_EXPORT void DNYTPostDownloadLibraryChanged(void);

// Thumbnail ("thumb", 16:9), "duration", "channel", "resolution" and "audio"
// for a downloaded file, loaded off the main thread and cached.
FOUNDATION_EXPORT NSDictionary * _Nullable DNYTCachedMediaInfo(NSURL *URL);
FOUNDATION_EXPORT void DNYTLoadMediaInfo(NSURL *URL, void (^completion)(NSDictionary *info));
FOUNDATION_EXPORT NSString *DNYTMediaDurationText(NSTimeInterval duration);

NS_ASSUME_NONNULL_END
