#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
@interface HostAudioUnit : AUAudioUnit
@property (nonatomic, readonly) NSString *diagnostics;
@property (nonatomic, readonly, nullable) NSString *pluginPath;
/// Why the last load failed, or nil.
@property (nonatomic, readonly, nullable) NSString *loadError;
- (void)note:(NSString *)step;
/// Maps a saved plug-in name back to a path; set by the Swift layer.
@property (nonatomic, copy, nullable) NSString * _Nullable (^resolver)(NSString *name);
- (BOOL)loadPluginAt:(NSString *)path;
- (void)sendMIDI:(uint8_t)status data1:(uint8_t)d1 data2:(uint8_t)d2;
/// The plug-in's own window, or nil (see diagnostics). Main thread only.
- (nullable UIView *)openEditor;
- (void)closeEditor;
@end
NS_ASSUME_NONNULL_END
