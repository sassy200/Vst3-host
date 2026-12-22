#import "ShimBase.h"
#define SHIM SHIM_EXPORT

static NSMethodSignature *AnySig(void) { return [NSMethodSignature signatureWithObjCTypes:"@@:"]; }
static void Swallow(NSInvocation *i) { void *zero = NULL; [i setReturnValue:&zero]; }

@implementation SHStub
+ (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: AnySig(); }
+ (void)forwardInvocation:(NSInvocation *)i { Swallow(i); }
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: AnySig(); }
- (void)forwardInvocation:(NSInvocation *)i { Swallow(i); }
@end

#define FORWARDING \
- (NSMethodSignature *)methodSignatureForSelector:(SEL)s { return [super methodSignatureForSelector:s] ?: AnySig(); } \
- (void)forwardInvocation:(NSInvocation *)i { Swallow(i); }

SHIM @interface NSView : UIView @end
@implementation NSView
FORWARDING
@end
SHIM @interface NSOpenGLView : NSView @end
@implementation NSOpenGLView @end
SHIM @interface NSWindow : SHStub @end
@implementation NSWindow @end
SHIM @interface NSApplication : SHStub @end
@implementation NSApplication
+ (instancetype)sharedApplication { static NSApplication *a; static dispatch_once_t o; dispatch_once(&o, ^{ a = [self new]; }); return a; }
@end
SHIM @interface NSEvent : SHStub @end
@implementation NSEvent @end
SHIM @interface NSColor : SHStub @end
@implementation NSColor @end
SHIM @interface NSFont : SHStub @end
@implementation NSFont @end
SHIM @interface NSWorkspace : SHStub @end
@implementation NSWorkspace
+ (instancetype)sharedWorkspace { static NSWorkspace *w; static dispatch_once_t o; dispatch_once(&o, ^{ w = [self new]; }); return w; }
@end

SHIM id NSApp = nil;
SHIM UInt32 GetCurrentKeyModifiers(void) { return 0; }
SHIM UInt32 GetCurrentEventKeyModifiers(void) { return 0; }
SHIM UInt8 LMGetKbdType(void) { return 0; }
SHIM void *TISCopyCurrentKeyboardLayoutInputSource(void) { return NULL; }
SHIM void *TISGetInputSourceProperty(void) { return NULL; }
SHIM int SetSystemUIMode(void) { return 0; }
