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

static CGPoint lastPoint;
static NSUInteger buttons;

SHIM @interface NSEvent : SHStub
@property CGPoint locationInWindow;
@property NSUInteger type;
@property NSInteger clickCount;
@property float pressure;
@property NSTimeInterval timestamp;
@end
@implementation NSEvent
- (NSInteger)buttonNumber { return 0; }
- (NSUInteger)modifierFlags { return 0; }
+ (NSUInteger)modifierFlags { return 0; }
+ (NSUInteger)pressedMouseButtons { return buttons; }
+ (CGPoint)mouseLocation { return lastPoint; }
@end

// The plug-in's own view class is created at run time as a subclass of this one.
SHIM @interface NSView : UIView @end
@implementation NSView { NSTimer *_redraw; }
FORWARDING
- (instancetype)initWithFrame:(CGRect)r {
    if ((self = [super initWithFrame:r])) { self.opaque = NO; self.backgroundColor = UIColor.clearColor; self.contentMode = UIViewContentModeRedraw; }
    return self;
}
// Mac display links are stubbed, so repaint on a timer while on screen.
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_redraw invalidate]; _redraw = nil;
    if (!self.window) return;
    __weak NSView *weak = self;
    _redraw = [NSTimer scheduledTimerWithTimeInterval:1.0 / 20 repeats:YES block:^(NSTimer *t) { [weak setNeedsDisplay]; }];
}
- (void)setNeedsDisplay:(BOOL)flag { if (flag) [self setNeedsDisplay]; }
- (void)setFrameSize:(CGSize)s { CGRect f = self.frame; f.size = s; self.frame = f; }
- (void)setFrameOrigin:(CGPoint)p { CGRect f = self.frame; f.origin = p; self.frame = f; }
// AppKit's hitTest: takes a point in the superview's coordinates.
- (UIView *)hitTest:(CGPoint)p {
    for (UIView *v in self.subviews.reverseObjectEnumerator)
        if ([v isKindOfClass:[NSView class]]) {
            UIView *hit = [(NSView *)v hitTest:[self convertPoint:p fromView:self.superview]];
            if (hit) return hit;
        }
    return CGRectContainsPoint(self.frame, p) ? self : nil;
}
- (void)mouseDown:(id)e {}
- (void)mouseDragged:(id)e {}
- (void)mouseUp:(id)e {}
- (NSEvent *)eventFor:(UITouch *)t type:(NSUInteger)type {
    NSEvent *e = [NSEvent new];
    lastPoint = [t locationInView:nil];
    e.locationInWindow = lastPoint; e.type = type; e.clickCount = t.tapCount; e.pressure = 1; e.timestamp = t.timestamp;
    return e;
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev { buttons = 1; [self mouseDown:[self eventFor:t.anyObject type:1]]; }
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev { [self mouseDragged:[self eventFor:t.anyObject type:6]]; }
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev { buttons = 0; [self mouseUp:[self eventFor:t.anyObject type:2]]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev { [self touchesEnded:t withEvent:ev]; }
@end
SHIM @interface NSOpenGLView : NSView @end
@implementation NSOpenGLView @end

// view.window is a real UIWindow; ignore AppKit-only messages sent to it.
@implementation UIWindow (Shim)
FORWARDING
@end

SHIM @interface NSGraphicsContext : SHStub @end
@implementation NSGraphicsContext
+ (instancetype)currentContext { static NSGraphicsContext *c; static dispatch_once_t o; dispatch_once(&o, ^{ c = [self new]; }); return c; }
- (CGContextRef)CGContext { return UIGraphicsGetCurrentContext(); }
- (CGContextRef)graphicsPort { return UIGraphicsGetCurrentContext(); }
@end

SHIM @interface NSScreen : SHStub @end
@implementation NSScreen
+ (instancetype)mainScreen { static NSScreen *s; static dispatch_once_t o; dispatch_once(&o, ^{ s = [self new]; }); return s; }
+ (NSArray *)screens { return @[[self mainScreen]]; }
- (CGRect)frame { return UIScreen.mainScreen.bounds; }
- (CGRect)visibleFrame { return UIScreen.mainScreen.bounds; }
- (CGFloat)backingScaleFactor { return UIScreen.mainScreen.scale; }
@end

SHIM @interface NSWindow : SHStub @end
@implementation NSWindow @end
SHIM @interface NSApplication : SHStub @end
@implementation NSApplication
+ (instancetype)sharedApplication { static NSApplication *a; static dispatch_once_t o; dispatch_once(&o, ^{ a = [self new]; }); return a; }
@end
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
