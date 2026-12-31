#import <UIKit/UIKit.h>
#define SHIM_EXPORT __attribute__((visibility("default")))
// Absorbs unknown AppKit messages and returns zero/nil instead of throwing.
SHIM_EXPORT @interface SHStub : NSObject @end
// The speed chosen in the host: 0 normal, 1 performance, 2 battery saver. Redraws a second that go with it.
static inline NSInteger SHMode(void) { return [NSUserDefaults.standardUserDefaults integerForKey:@"SHMode"]; }
<<<<<<< HEAD
=======
// Set while the app is in the background, where nothing needs drawing.
extern BOOL SHAppHidden;
>>>>>>> v38
static inline int SHFramesPerSecond(void) { NSInteger mode = SHMode(); return mode == 1 ? 60 : mode == 2 ? 12 : 30; }
