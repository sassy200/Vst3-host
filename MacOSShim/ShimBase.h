#import <UIKit/UIKit.h>
#define SHIM_EXPORT __attribute__((visibility("default")))
// Absorbs unknown AppKit messages and returns zero/nil instead of throwing.
SHIM_EXPORT @interface SHStub : NSObject @end
