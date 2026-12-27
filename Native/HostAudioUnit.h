#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
/// Live figures from the audio thread.
typedef struct {
    double load;        ///< This plug-in's processing time as a fraction of the time one buffer lasts.
    double sampleRate;
    uint32_t frames;    ///< Size of the last buffer rendered.
    bool running;       ///< Audio was rendered within the last second.
    double tempo;       ///< What the plug-in is being told.
    bool hostTempo;     ///< The tempo comes from the host app, so ours is not used.
} HostTelemetry;

@interface HostAudioUnit : AUAudioUnit
@property (nonatomic, readonly) HostTelemetry telemetry;
@property (nonatomic, readonly) NSString *diagnostics;
@property (nonatomic, readonly, nullable) NSString *pluginPath;
/// Why the last load failed, or nil.
@property (nonatomic, readonly, nullable) NSString *loadError;
- (void)note:(NSString *)step;
/// Maps a saved plug-in name back to a path; set by the Swift layer.
@property (nonatomic, copy, nullable) NSString * _Nullable (^resolver)(NSString *name);
- (BOOL)loadPluginAt:(NSString *)path;
- (void)sendMIDI:(uint8_t)status data1:(uint8_t)d1 data2:(uint8_t)d2;
/// Releases every note, for one that has stuck.
- (void)allNotesOff;
/// Used when the host has no tempo of its own, as in our app.
@property (nonatomic) double tempo;
/// The plug-in's own window, or nil (see diagnostics). Main thread only.
- (nullable UIView *)openEditor;
- (void)closeEditor;
@end
NS_ASSUME_NONNULL_END
