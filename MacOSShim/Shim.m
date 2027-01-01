#import "ShimBase.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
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

// The plug-in's "screen" is the editor's own coordinate space, so pop-ups land inside it and scale with it.
static __weak UIView *editorRoot;
static CGPoint lastPoint;
static NSUInteger buttons;
// Shift, control, option and command as last reported. UIKit and AppKit number them alike.
static NSUInteger modifiers;

static CGFloat ScreenHeight(void) { return UIScreen.mainScreen.bounds.size.height; }
// AppKit screen rectangles have their origin at the bottom left.
static CGRect Flip(CGRect r) { r.origin.y = ScreenHeight() - CGRectGetMaxY(r); return r; }

SHIM @interface NSEvent : SHStub
@property CGPoint locationInWindow;
@property NSUInteger type;
@property NSInteger clickCount;
@property float pressure;
@property NSTimeInterval timestamp;
@property NSInteger buttonNumber;
@property NSUInteger modifierFlags;
// The wheel. Decimals have to be answered properly: what an unknown message leaves behind is noise.
@property CGFloat deltaX, deltaY, deltaZ, scrollingDeltaX, scrollingDeltaY, magnification;
@property BOOL hasPreciseScrollingDeltas, isDirectionInvertedFromDevice;
@property NSUInteger phase, momentumPhase;
@end
@implementation NSEvent
+ (NSUInteger)modifierFlags { return modifiers; }
+ (NSUInteger)pressedMouseButtons { return buttons; }
+ (CGPoint)mouseLocation { return lastPoint; }
@end

// The plug-in's own view class is created at run time as a subclass of this one.
SHIM @interface NSView : UIView @end
@implementation NSView { NSTimer *_redraw; CFTimeInterval _nextRedraw; BOOL _rightButton, _pointerWatched; __weak NSView *_hovered; NSInteger _asks; CFTimeInterval _lastFull; BOOL _timing; int _fps; CGRect _held; BOOL _holding; }
FORWARDING
// Which parts to redraw. VSTGUI (OTT) asks, and reads whatever is left in its variables if unanswered.
- (void)getRectsBeingDrawn:(const CGRect **)rects count:(NSInteger *)count {
    static CGRect dirty;
    CGContextRef context = UIGraphicsGetCurrentContext();
    dirty = context ? CGContextGetClipBoundingBox(context) : self.bounds;
    if (rects) *rects = &dirty;
    if (count) *count = 1;
}
- (BOOL)needsToDrawRect:(CGRect)r { return YES; }
- (instancetype)initWithFrame:(CGRect)r {
    if ((self = [super initWithFrame:r])) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.contentMode = UIViewContentModeRedraw;
    }
    return self;
}
// Mac display links are stubbed, so repaint on a timer while on screen.
- (void)willMoveToWindow:(UIWindow *)window {
    [super willMoveToWindow:window];
    [self tell:@"viewWillMoveToWindow:" with:window];
}
// AppKit's names for these differ. JUCE only learns which window it is in from them.
- (void)tell:(NSString *)name with:(id)argument {
    SEL s = NSSelectorFromString(name);
    if (![self respondsToSelector:s]) return;
    IMP f = [self methodForSelector:s];
    if ([name hasSuffix:@":"]) ((void (*)(id, SEL, id))f)(self, s, argument);
    else ((void (*)(id, SEL))f)(self, s);
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self tell:@"viewDidMoveToWindow" with:nil];
    [_redraw invalidate]; _redraw = nil;
    if (!self.window) return;
    if (self.superview && ![self.superview isKindOfClass:[NSView class]]) {
        editorRoot = self.superview;
        [self watchPointer];
    }
    [self startRedrawing];
}
// As many times a second as the chosen speed allows. Slow drawing still backs off below.
- (void)startRedrawing {
    [_redraw invalidate];
    _fps = SHFramesPerSecond();
    __weak NSView *weak = self;
    _redraw = [NSTimer scheduledTimerWithTimeInterval:1.0 / _fps repeats:YES block:^(NSTimer *t) { [weak timedRedraw]; }];
    _redraw.tolerance = 0.2 / _fps;
}
- (void)timedRedraw {
    if (_fps != SHFramesPerSecond()) [self startRedrawing];  // the speed was changed
    // What the battery saver held back since the last turn.
    if (_holding) { _holding = NO; [super setNeedsDisplayInRect:_held]; }
    CFTimeInterval now = CACurrentMediaTime();
    if (SHAppHidden || now < _nextRedraw || self.isHiddenOrHasHiddenAncestor) return;
    // A window that keeps asking for the parts it changes is left to do so, with a whole repaint twice a second
    // in case it misses something. Repainting all of it 30 times a second as well cost CPU for nothing.
    if (_asks > 20 && now - _lastFull < 0.5 && !getenv("SH_FULL_REDRAW")) return;  // the variable is for measuring
    _lastFull = now;
    _timing = YES;
    [self setNeedsDisplay];
    _timing = NO;
}
// AppKit measures from the bottom unless a view says it is flipped; UIKit always measures from the top.
- (BOOL)isFlipped { return NO; }
- (BOOL)isHiddenOrHasHiddenAncestor {
    for (UIView *v = self; v; v = v.superview) if (v.hidden) return YES;
    return NO;
}
- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)context {
    CFTimeInterval start = CACurrentMediaTime();
    CGContextSaveGState(context);
    if (![self isFlipped]) {
        CGContextTranslateCTM(context, 0, CGRectGetMinY(self.bounds) + CGRectGetMaxY(self.bounds));
        CGContextScaleCTM(context, 1, -1);
    }
    [super drawLayer:layer inContext:context];
    CGContextRestoreGState(context);
    // A large window drawn in software can take longer than the timer's interval. Leave the main
    // thread free for four times as long as the last draw, or touches and loading never get a turn.
    // Performance leaves it free for only as long as the draw took.
    CFTimeInterval end = CACurrentMediaTime();
    _nextRedraw = end + (SHMode() == 1 ? 1 : 4) * (end - start);
}
// Touch positions arrive as window coordinates and need the same flip.
- (CGPoint)convertPoint:(CGPoint)p fromView:(UIView *)view {
    CGPoint q = [super convertPoint:p fromView:view];
    if (!view && ![self isFlipped]) q.y = CGRectGetMinY(self.bounds) + CGRectGetMaxY(self.bounds) - q.y;
    return q;
}
- (CGPoint)convertPoint:(CGPoint)p toView:(UIView *)view {
    if (!view && ![self isFlipped]) p.y = CGRectGetMinY(self.bounds) + CGRectGetMaxY(self.bounds) - p.y;
    return [super convertPoint:p toView:view];
}
- (void)setNeedsDisplay:(BOOL)flag { if (flag) { _asks++; [self setNeedsDisplay]; } }
// A view that measures from the bottom asks for a repaint in those terms. Unturned, the wrong strip is redrawn.
- (void)setNeedsDisplayInRect:(CGRect)r {
    if (!_timing) _asks++;
    if (![self isFlipped]) r.origin.y = CGRectGetMinY(self.bounds) + CGRectGetMaxY(self.bounds) - CGRectGetMaxY(r);
    // Battery saver: the plug-in's own requests wait for the next slow turn, and are drawn together.
    if (SHMode() == 2 && _redraw) {
        _held = _holding ? CGRectUnion(_held, r) : r;
        _holding = YES;
        return;
    }
    [super setNeedsDisplayInRect:r];
}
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
- (void)rightMouseDown:(id)e {}
- (void)rightMouseDragged:(id)e {}
- (void)rightMouseUp:(id)e {}
- (void)mouseMoved:(id)e {}
- (void)mouseEntered:(id)e {}
- (void)mouseExited:(id)e {}
- (void)scrollWheel:(id)e {}
// An event at a place given in window coordinates.
- (NSEvent *)eventAt:(CGPoint)w type:(NSUInteger)type {
    UIView *outermost = self;
    while ([outermost.superview isKindOfClass:[NSView class]]) outermost = outermost.superview;
    if (outermost.superview.window) editorRoot = outermost.superview;
    NSEvent *e = [NSEvent new];
    CGPoint g = editorRoot ? [editorRoot convertPoint:w fromView:nil] : w;
    lastPoint = CGPointMake(g.x, ScreenHeight() - g.y);
    e.locationInWindow = w; e.type = type; e.modifierFlags = modifiers;
    e.timestamp = NSProcessInfo.processInfo.systemUptime;
    return e;
}
- (NSEvent *)eventFor:(UITouch *)t type:(NSUInteger)type {
    NSEvent *e = [self eventAt:[t locationInView:nil] type:type];
    e.clickCount = t.tapCount; e.pressure = 1; e.timestamp = t.timestamp;
    e.buttonNumber = _rightButton ? 1 : 0;
    return e;
}
- (void)touchesBegan:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev {
    modifiers = ev.modifierFlags;
    _rightButton = (ev.buttonMask & UIEventButtonMaskSecondary) != 0;
    buttons = _rightButton ? 2 : 1;
    if (_rightButton) [self rightMouseDown:[self eventFor:t.anyObject type:3]];
    else [self mouseDown:[self eventFor:t.anyObject type:1]];
}
- (void)touchesMoved:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev {
    modifiers = ev.modifierFlags;
    if (_rightButton) [self rightMouseDragged:[self eventFor:t.anyObject type:7]];
    else [self mouseDragged:[self eventFor:t.anyObject type:6]];
}
- (void)touchesEnded:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev {
    modifiers = ev.modifierFlags;
    buttons = 0;
    if (_rightButton) [self rightMouseUp:[self eventFor:t.anyObject type:4]];
    else [self mouseUp:[self eventFor:t.anyObject type:2]];
}
- (void)touchesCancelled:(NSSet<UITouch *> *)t withEvent:(UIEvent *)ev { [self touchesEnded:t withEvent:ev]; }

// A mouse or trackpad also moves without a button down, and has a wheel. Neither arrives as a touch,
// so the outermost view of the plug-in watches for both and passes them to whichever view is there.
- (void)watchPointer {
    if (_pointerWatched) return;
    _pointerWatched = YES;
    [self addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hovered:)]];
    UIPanGestureRecognizer *wheel = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(wheeled:)];
    wheel.allowedScrollTypesMask = UIScrollTypeMaskAll;
    wheel.allowedTouchTypes = @[];  // The wheel only: dragging is left to the touch methods above.
    [self addGestureRecognizer:wheel];
}
- (NSView *)viewUnder:(CGPoint)w {
    UIView *hit = [self hitTest:[self.superview convertPoint:w fromView:nil]];
    return [hit isKindOfClass:[NSView class]] ? (NSView *)hit : nil;
}
- (void)pointerAt:(CGPoint)w inside:(BOOL)inside {
    NSView *now = inside ? [self viewUnder:w] : nil, *before = _hovered;
    if (now != before) {
        [before mouseExited:[self eventAt:w type:9]];
        [now mouseEntered:[self eventAt:w type:8]];
        _hovered = now;
    }
    [now mouseMoved:[self eventAt:w type:5]];
}
- (void)hovered:(UIHoverGestureRecognizer *)g {
    modifiers = g.modifierFlags;
    BOOL inside = g.state == UIGestureRecognizerStateBegan || g.state == UIGestureRecognizerStateChanged;
    [self pointerAt:[g locationInView:nil] inside:inside];
}
- (void)wheelAt:(CGPoint)w by:(CGPoint)d {
    NSEvent *e = [self eventAt:w type:22];
    e.hasPreciseScrollingDeltas = YES;
    e.scrollingDeltaX = d.x; e.scrollingDeltaY = d.y;
    e.deltaX = d.x / 10; e.deltaY = d.y / 10;
    [[self viewUnder:w] scrollWheel:e];
}
- (void)wheeled:(UIPanGestureRecognizer *)g {
    modifiers = g.modifierFlags;
    CGPoint d = [g translationInView:self];
    [g setTranslation:CGPointZero inView:self];
    if (d.x || d.y) [self wheelAt:[g locationInView:nil] by:d];
}
// For the simulator test, which has no mouse: everything one can do, in the middle of the window.
- (void)shimTryMouse {
    CGPoint w = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds)) toView:nil];
    [self pointerAt:w inside:YES];
    [self wheelAt:w by:CGPointMake(0, 20)];
    [self wheelAt:w by:CGPointMake(0, -20)];
    [self pointerAt:w inside:NO];
    NSView *under = [self viewUnder:w];
    [under rightMouseDown:[self eventAt:w type:3]];
    [under rightMouseUp:[self eventAt:w type:4]];
}
@end
SHIM @interface NSOpenGLView : NSView @end
@implementation NSOpenGLView @end

// AppKit's ordered insert. JUCE sends it to the host's own plain views as well as to NSViews.
@implementation UIView (Shim)
- (void)addSubview:(UIView *)view positioned:(NSInteger)place relativeTo:(UIView *)other {
    BOOL below = place < 0;
    if (other && other != view && other.superview == self) {
        if (below) [self insertSubview:view belowSubview:other];
        else [self insertSubview:view aboveSubview:other];
    } else if (below) [self insertSubview:view atIndex:0];
    else [self addSubview:view];
}
@end

// view.window is a real UIWindow; answer the screen conversions and ignore other AppKit-only messages.
@implementation UIWindow (Shim)
FORWARDING
// Plug-ins only draw into a window that says it is on screen. Unanswered, these all read as "no".
- (BOOL)isVisible { return !self.hidden; }
- (BOOL)isMiniaturized { return NO; }
- (NSUInteger)occlusionState { return 1 << 1; }  // NSWindowOcclusionStateVisible
- (CGRect)convertRectToScreen:(CGRect)r { return Flip(editorRoot ? [editorRoot convertRect:r fromView:nil] : r); }
- (CGRect)convertRectFromScreen:(CGRect)r { CGRect g = Flip(r); return editorRoot ? [editorRoot convertRect:g toView:nil] : g; }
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

// A real window's screen is a UIScreen, which lacks NSScreen's names.
static CGRect ScreenFrame(UIScreen *me, SEL cmd) { return me.bounds; }
static CGFloat ScreenScale(UIScreen *me, SEL cmd) { return me.scale; }
__attribute__((constructor)) static void NameScreenSizes(void) {
    const char *rect = @encode(CGRect);
    NSString *frameTypes = [NSString stringWithFormat:@"%s@:", rect];
    class_addMethod([UIScreen class], NSSelectorFromString(@"frame"), (IMP)ScreenFrame, frameTypes.UTF8String);
    class_addMethod([UIScreen class], NSSelectorFromString(@"visibleFrame"), (IMP)ScreenFrame, frameTypes.UTF8String);
    class_addMethod([UIScreen class], NSSelectorFromString(@"backingScaleFactor"), (IMP)ScreenScale, "d@:");
}

// Plug-ins that draw their window as a web page (Shrub) put a WKWebView in it, and treat it, like
// any other view, as an NSView.
@implementation UIView (ShimAppKit)
- (void)setPostsFrameChangedNotifications:(BOOL)post {}
- (void)setPostsBoundsChangedNotifications:(BOOL)post {}
- (BOOL)isFlipped { return YES; }
- (void)setFrameSize:(CGSize)s { CGRect f = self.frame; f.size = s; self.frame = f; }
- (void)setFrameOrigin:(CGPoint)p { CGRect f = self.frame; f.origin = p; self.frame = f; }
- (void)setAlphaValue:(CGFloat)a { self.alpha = a; }
- (CGFloat)alphaValue { return self.alpha; }
@end

// Mac-only web settings are set by name; ignore the ones iOS does not have.
#define IGNORE_UNKNOWN(C) @implementation C (ShimKeys) \
- (void)setValue:(id)value forUndefinedKey:(NSString *)key {} \
@end
IGNORE_UNKNOWN(WKWebView)
IGNORE_UNKNOWN(WKWebViewConfiguration)
IGNORE_UNKNOWN(WKPreferences)

// Stands between a view and an extra layer it draws into (see shim_setDelegate:).
@interface SHLayerDelegate : NSObject <CALayerDelegate> { @public __weak id view; } @end
@implementation SHLayerDelegate
- (void)drawLayer:(CALayer *)layer inContext:(CGContextRef)context {
    UIGraphicsPushContext(context);
    [(id<CALayerDelegate>)view drawLayer:layer inContext:context];
    UIGraphicsPopContext();
}
- (id<CAAction>)actionForLayer:(CALayer *)layer forKey:(NSString *)key { return (id<CAAction>)NSNull.null; }
@end

// Newer JUCE (13x MOI, ZL Inflator) hands its view's layer to a helper that draws with Metal, and
// crashes on finding an ordinary layer. Refused the layer, it draws the usual way, in drawRect:.
@implementation CALayer (ShimDelegate)
- (void)shim_setDelegate:(id)delegate {
    if (delegate && strstr(object_getClassName(delegate), "JuceCALayerDelegate")) return;
    // VSTGUI (sfizz) makes its view the delegate of a second layer inside the view's own. AppKit
    // allows that; UIKit takes such a layer for a subview, so the view ends up inside itself and
    // attaching it recurses until the app dies.
    if (delegate && strstr(object_getClassName(delegate), "VSTGUI_NSView") && [(UIView *)delegate layer] != self) {
        SHLayerDelegate *proxy = [SHLayerDelegate new];
        proxy->view = delegate;
        static char key;
        objc_setAssociatedObject(self, &key, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);  // delegate is weak
        delegate = proxy;
    }
    [self shim_setDelegate:delegate];  // The system's own, after the exchange below.
}
+ (void)load {
    method_exchangeImplementations(class_getInstanceMethod(self, @selector(setDelegate:)),
                                   class_getInstanceMethod(self, @selector(shim_setDelegate:)));
}
@end

// JUCE 8 sets this Metal layer property on whatever layer its view has.
@implementation CALayer (ShimPresent)
- (void)setPresentsWithTransaction:(BOOL)on {}
@end

// JUCE brings a view to the front, as it does when one is first touched, by handing its parent the
// reordered list through AppKit's setSubviews:. UIView has no such method.
@interface UIView (ShimReorder) @end
@implementation UIView (ShimReorder)
- (void)setSubviews:(NSArray<UIView *> *)views {
    for (UIView *v in views) [self bringSubviewToFront:v];
}
@end

// A separate Mac window (a pop-up menu) becomes a subview of the editor.
SHIM @interface NSWindow : SHStub @end
@implementation NSWindow { UIView *_content; CGRect _frame; }
- (instancetype)initWithContentRect:(CGRect)r styleMask:(NSUInteger)m backing:(NSUInteger)b defer:(BOOL)d {
    if ((self = [super init])) _frame = r;
    return self;
}
- (UIView *)contentView { return _content; }
- (void)setContentView:(UIView *)v { [_content removeFromSuperview]; _content = v; }
- (CGRect)frame { return _frame; }
- (CGRect)frameRectForContentRect:(CGRect)r { return r; }
- (CGRect)contentRectForFrameRect:(CGRect)r { return r; }
- (void)setFrame:(CGRect)f display:(BOOL)d { _frame = f; if (_content.superview) [self place]; }
- (void)place {
    CGRect r = Flip(_frame), b = editorRoot.bounds;
    r.origin.x = MAX(0, MIN(r.origin.x, b.size.width - r.size.width));
    r.origin.y = MAX(0, MIN(r.origin.y, b.size.height - r.size.height));
    _content.frame = r;
}
- (void)show {
    UIView *root = editorRoot;
    if (!root || !_content) return;
    [root addSubview:_content];
    [self place];
}
- (void)orderFront:(id)sender { [self show]; }
- (void)makeKeyAndOrderFront:(id)sender { [self show]; }
- (void)orderFrontRegardless { [self show]; }
- (void)orderOut:(id)sender { [_content removeFromSuperview]; }
- (void)close { [_content removeFromSuperview]; }
- (BOOL)isVisible { return _content.superview != nil; }
@end
// JUCE opens temporary windows such as menus as panels.
SHIM @interface NSPanel : NSWindow @end
@implementation NSPanel @end
// What the person has picked stays readable the next time: iOS forgets unless a bookmark is kept.
static NSString *const kPicked = @"SHPicked";
static void Remember(NSURL *url) {
    NSData *mark = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    if (!mark) return;
    NSMutableArray *all = [[NSUserDefaults.standardUserDefaults arrayForKey:kPicked] mutableCopy] ?: [NSMutableArray array];
    [all removeObject:mark];
    [all addObject:mark];
    while (all.count > 40) [all removeObjectAtIndex:0];
    [NSUserDefaults.standardUserDefaults setObject:all forKey:kPicked];
}
__attribute__((constructor)) static void Reopen(void) {
    for (NSData *mark in [NSUserDefaults.standardUserDefaults arrayForKey:kPicked]) {
        BOOL stale = NO;
        [[NSURL URLByResolvingBookmarkData:mark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:NULL] startAccessingSecurityScopedResource];
    }
}

// The sample folders that need no permission from iOS: "Sounds" in the app's own folder, which the Files app
// shows, and "Sounds" in the store the app shares with its Audio Units, which other hosts can reach.
static BOOL InExtension(void) { return [NSBundle.mainBundle.bundlePath.pathExtension isEqualToString:@"appex"]; }
static NSURL *SharedSounds(void) {
    NSMutableArray *groups = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"ALTAppGroups"] mutableCopy] ?: [NSMutableArray array];
    [groups addObject:@"group.com.sassy200.vst3host"];
    for (NSString *group in groups) {
        NSURL *root = [NSFileManager.defaultManager containerURLForSecurityApplicationGroupIdentifier:group];
        if (!root) continue;
        NSURL *sounds = [root URLByAppendingPathComponent:@"Sounds" isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:sounds withIntermediateDirectories:YES attributes:nil error:NULL];
        return sounds;
    }
    return nil;
}
static NSURL *OwnSounds(void) {
    if (InExtension()) return nil;  // an Audio Unit's own folder is out of the person's reach
    NSURL *documents = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return [documents URLByAppendingPathComponent:@"Sounds" isDirectory:YES];
}

// Folders the person has added to the list. A DAW's copy cannot see the app's own Sounds folder, but after being
// shown it once it can keep a bookmark to it, and everything in it appears from then on.
// Opened once each and left open: the plug-in reads from them whenever it likes. iOS limits how many times over.
static NSURL *Opened(NSData *bookmark) {
    static NSMutableDictionary<NSData *, NSURL *> *open;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ open = [NSMutableDictionary dictionary]; });
    @synchronized (open) {
        NSURL *url = open[bookmark];
        if (url) return url;
        BOOL stale = NO;
        url = [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:NULL];
        if (!url) return nil;
        [url startAccessingSecurityScopedResource];
        open[bookmark] = url;
        return url;
    }
}
static NSArray<NSURL *> *AddedFolders(NSString *key) {
    NSMutableArray<NSURL *> *folders = [NSMutableArray array];
    for (NSData *data in [NSUserDefaults.standardUserDefaults arrayForKey:key]) {
        NSURL *url = Opened(data);
        if (url) [folders addObject:url];
    }
    return folders;
}
static void AddFolder(NSString *key, NSURL *url) {
    [url startAccessingSecurityScopedResource];
    NSData *data = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:NULL];
    if (!data) return;
    NSMutableArray *kept = [NSMutableArray arrayWithObject:data];
    for (NSData *old in [NSUserDefaults.standardUserDefaults arrayForKey:key]) {
        BOOL stale = NO;
        NSURL *other = [NSURL URLByResolvingBookmarkData:old options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:NULL];
        if (other && ![other.path isEqualToString:url.path]) [kept addObject:old];
    }
    [NSUserDefaults.standardUserDefaults setObject:kept forKey:key];
}
// A plug-in remembers the path of a folder it was given, but iOS's permission ends with the app. Folders
// picked for a plug-in are bookmarked, and opened again each time the shim loads.
__attribute__((constructor)) static void ReopenFolders(void) {
    @autoreleasepool {
        AddedFolders(@"SHGrants");
        // And the folders added to each plug-in's list: a reopened project reads from them before any list is shown.
        for (NSString *key in NSUserDefaults.standardUserDefaults.dictionaryRepresentation.allKeys)
            if ([key hasPrefix:@"SHFolders."]) AddedFolders(key);
    }
}
// Kinds of file for plug-ins that do not say what they open, as when they ask for a folder.
static NSArray<NSString *> *KnownKinds(NSString *owner) {
    if ([owner isEqualToString:@"VST_Vital"]) return @[@"vital", @"vitalbank", @"vitaltable", @"vitallfo", @"vitalskin"];
    if ([owner isEqualToString:@"VST_sfizz"]) return @[@"sfz"];
    return nil;
}
// Whether a folder holds a file the plug-in can open, looking a few hundred entries deep at most.
static BOOL Holds(NSURL *folder, BOOL (^accepts)(NSURL *), CFTimeInterval until) {
    NSDirectoryEnumerator *all = [NSFileManager.defaultManager enumeratorAtURL:folder includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
    int seen = 0;
    for (NSURL *url in all) {
        NSNumber *directory = nil;
        [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
        if (!directory.boolValue && accepts(url)) return YES;
        if (++seen >= 600 || CACurrentMediaTime() > until) return YES;  // too big to be sure: show it
    }
    return NO;
}

@interface SHBrowser : UITableViewController <UISearchResultsUpdating>
@property (copy) NSURL *folder;  // nil for the list of the places above
@property BOOL folders;          // the plug-in wants a folder, not a file
@property (copy) NSString *key;  // where this plug-in's added folders are kept
@property (copy) BOOL (^accepts)(NSURL *);  // nil when any file will do
@property (copy) void (^chosen)(NSURL *);  // nil for Cancel
@property (copy) void (^elsewhere)(void);
@property (copy) void (^add)(void);
@property NSUInteger search;  // counts searches, so a newer one stops the older
@end
@implementation SHBrowser {
    NSMutableArray<NSString *> *_titles; NSMutableArray<NSMutableArray<NSURL *> *> *_rows;
    NSString *_query;  // what is typed in the search bar, empty or nil when not searching
    NSMutableArray *_trail;  // the folders gone through to get here; NSNull is the list of places
}
- (void)add:(NSURL *)folder titled:(NSString *)title {
    NSArray<NSURL *> *items = [NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL] ?: @[];
    // Only what this plug-in can use: its own kinds of file, and in the shared places only folders holding them.
    BOOL shared = !self.folder && ([folder isEqual:OwnSounds()] || [folder isEqual:SharedSounds()]);
    NSMutableArray<NSURL *> *wanted = [NSMutableArray array];
    CFTimeInterval until = CACurrentMediaTime() + 0.25;  // for the whole list, however large the libraries are
    for (NSURL *url in items) {
        if ([self isFolder:url]) { if (!shared || !self.accepts || Holds(url, self.accepts, until)) [wanted addObject:url]; }
        else if (!self.folders && (!self.accepts || self.accepts(url))) [wanted addObject:url];
    }
    items = wanted;
    items = [items sortedArrayUsingComparator:^(NSURL *a, NSURL *b) { return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent]; }];
    [_titles addObject:title];
    [_rows addObject:[items mutableCopy]];
}
// Search looks through the folders inside folders too, off the main thread: libraries run to thousands of files.
- (void)updateSearchResultsForSearchController:(UISearchController *)controller {
    NSString *query = [controller.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if ([query isEqualToString:_query ?: @""]) return;
    _query = query;
    NSUInteger this = ++self.search;
    if (!query.length) { [self reload]; return; }
    NSMutableArray<NSURL *> *places = [NSMutableArray array];
    if (self.folder) [places addObject:self.folder];
    else {
        if (OwnSounds()) [places addObject:OwnSounds()];
        if (SharedSounds()) [places addObject:SharedSounds()];
        [places addObjectsFromArray:AddedFolders(self.key)];
    }
    BOOL folders = self.folders;
    __weak SHBrowser *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSURL *> *found = [NSMutableArray array];
        CFTimeInterval until = CACurrentMediaTime() + 5;
        for (NSURL *place in places) {
            NSDirectoryEnumerator *all = [NSFileManager.defaultManager enumeratorAtURL:place includingPropertiesForKeys:@[NSURLIsDirectoryKey]
                options:NSDirectoryEnumerationSkipsHiddenFiles errorHandler:nil];
            for (NSURL *url in all) {
                if (found.count >= 2000 || CACurrentMediaTime() > until || weak.search != this) break;
                if (![url.lastPathComponent localizedStandardContainsString:query]) continue;
                NSNumber *directory = nil;
                [url getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
                if (!folders || directory.boolValue) [found addObject:url];
            }
        }
        // Not the main queue: that stands still while a plug-in waits for its answer from inside one of its blocks.
        CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ [weak show:found search:this]; });
        CFRunLoopWakeUp(CFRunLoopGetMain());
    });
}
// The plug-in's own filter is asked here, on the main thread, where it expects to be called.
- (void)show:(NSArray<NSURL *> *)found search:(NSUInteger)search {
    if (search != self.search) return;
    NSMutableArray<NSURL *> *wanted = [NSMutableArray array];
    for (NSURL *url in found) {
        if (![self isFolder:url] && self.accepts && !self.accepts(url)) continue;
        [wanted addObject:url];
        if (wanted.count == 200) break;
    }
    [wanted sortUsingComparator:^(NSURL *a, NSURL *b) { return [a.lastPathComponent localizedStandardCompare:b.lastPathComponent]; }];
    _titles = [NSMutableArray arrayWithObject:wanted.count ? @"Found" : @"Nothing found"];
    _rows = [NSMutableArray arrayWithObject:wanted];
    [self.tableView reloadData];
}
- (void)reload {
    if (_query.length) return;  // coming back to a search keeps its results
    _titles = [NSMutableArray array];
    _rows = [NSMutableArray array];
    if (self.folder) [self add:self.folder titled:@""];
    else {
        if (OwnSounds()) [self add:OwnSounds() titled:@"Files app: On My iPad › this app › Sounds"];
        if (SharedSounds()) [self add:SharedSounds() titled:@"Shared with other hosts (AUM and others)"];
        for (NSURL *added in AddedFolders(self.key))
            [self add:added titled:[NSString stringWithFormat:@"Added folder: %@", added.lastPathComponent]];
        if (!_rows.count) {
            [_titles addObject:@"Tap “Add folder” and choose your sounds folder once. It will be listed here from then on."];
            [_rows addObject:[NSMutableArray array]];
        }
    }
    [self.tableView reloadData];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    _trail = [NSMutableArray array];
    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.hidesNavigationBarDuringPresentation = NO;
    self.navigationItem.searchController = search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    if (@available(iOS 16.0, *)) self.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementStacked;
    self.definesPresentationContext = YES;
    [self label];
}
// The title and buttons for the folder now shown.
- (void)label {
    self.title = self.folder.lastPathComponent ?: @"Sounds";
    self.navigationItem.searchController.searchBar.placeholder = self.folder ? @"Search this folder" : @"Search sounds";
    NSMutableArray *right = [NSMutableArray arrayWithObject:[[UIBarButtonItem alloc] initWithTitle:@"Other place…"
        style:UIBarButtonItemStylePlain target:self action:@selector(other)]];
    if (self.folders && self.folder)
        [right addObject:[[UIBarButtonItem alloc] initWithTitle:@"Use this folder" style:UIBarButtonItemStyleDone target:self action:@selector(use)]];
    if (!self.folder)
        [right addObject:[[UIBarButtonItem alloc] initWithTitle:@"Add folder" style:UIBarButtonItemStylePlain target:self action:@selector(addOne)]];
    self.navigationItem.rightBarButtonItems = right;
    UIBarButtonItem *cancel = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.leftBarButtonItems = self.folder
        ? @[[[UIBarButtonItem alloc] initWithTitle:@"‹ Back" style:UIBarButtonItemStylePlain target:self action:@selector(back)], cancel] : @[cancel];
}
// Folders open in this same list. A new screen sliding in can stall, and the whole host with it, while a
// plug-in waits for its answer in the middle of handling a click (Vital's Import Bank does).
- (void)open:(NSURL *)folder {
    self.folder = folder;
    self.search++;
    _query = nil;
    self.navigationItem.searchController.searchBar.text = @"";
    [self label];
    [self reload];
    [self.tableView setContentOffset:CGPointMake(0, -self.tableView.adjustedContentInset.top) animated:NO];
}
- (void)back {
    id last = _trail.lastObject;
    [_trail removeLastObject];
    [self open:last == NSNull.null ? nil : last];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self reload]; }
- (void)cancel { self.chosen(nil); }
- (void)use { self.chosen(self.folder); }
- (void)other { self.elsewhere(); }
- (void)addOne { self.add(); }
- (BOOL)isFolder:(NSURL *)url { NSNumber *is = nil; [url getResourceValue:&is forKey:NSURLIsDirectoryKey error:NULL]; return is.boolValue; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t { return _rows.count; }
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { return _rows[s].count; }
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s { return _titles[s].length ? _titles[s] : nil; }
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s {
    return _rows[s].count || _query.length ? nil : @"Empty. Copy a sound library's whole folder into Sounds with the Files app.";
}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)at {
    UITableViewCell *cell = [t dequeueReusableCellWithIdentifier:@"f"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"f"];
    NSURL *url = _rows[at.section][at.row];
    BOOL folder = [self isFolder:url];
    cell.textLabel.text = url.lastPathComponent;
    cell.detailTextLabel.text = _query.length ? url.URLByDeletingLastPathComponent.lastPathComponent : nil;  // which folder it is in
    cell.imageView.image = [UIImage systemImageNamed:folder ? @"folder" : @"doc"];
    // A library's cover picture, where it has one.
    for (NSString *name in folder ? @[@"cover.png", @"cover.jpg", @"artwork.png", @"artwork.jpg", @"folder.png", @"folder.jpg"] : @[]) {
        UIImage *cover = [UIImage imageWithContentsOfFile:[url URLByAppendingPathComponent:name].path];
        if (!cover) continue;
        cell.imageView.image = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(44, 44)] imageWithActions:^(UIGraphicsImageRendererContext *c) {
            [cover drawInRect:CGRectMake(0, 0, 44, 44)];
        }];
        break;
    }
    cell.accessoryType = folder ? UITableViewCellAccessoryDisclosureIndicator : UITableViewCellAccessoryNone;
    return cell;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)at {
    NSURL *url = _rows[at.section][at.row];
    [t deselectRowAtIndexPath:at animated:YES];
    if (![self isFolder:url]) { if (!self.folders) self.chosen(url); return; }
    [_trail addObject:self.folder ?: (id)NSNull.null];
    [self open:url];
}
// Hosts other than this app see only the shared place. Moving there is instant and takes no extra space.
- (UISwipeActionsConfiguration *)tableView:(UITableView *)t trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)at {
    NSURL *url = _rows[at.section][at.row], *shared = SharedSounds();
    if (self.folder || _query.length || !shared || !OwnSounds() || at.section != 0) return [UISwipeActionsConfiguration configurationWithActions:@[]];
    UIContextualAction *move = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal title:@"Share with other hosts"
        handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) {
            done([NSFileManager.defaultManager moveItemAtURL:url toURL:[shared URLByAppendingPathComponent:url.lastPathComponent] error:NULL]);
            [self reload];
        }];
    return [UISwipeActionsConfiguration configurationWithActions:@[move]];
}
@end

// The Mac's "choose a file" box becomes the iPad's file picker. Plug-ins use it to load samples and ROMs.
// Saving is not offered: it answers as if the person pressed Cancel, which is what the empty stand-in did.
SHIM @interface NSSavePanel : NSPanel @end
@interface NSSavePanel () <UIDocumentPickerDelegate>
- (UIViewController *)top;
@end
// "Save as". iPadOS asks for the folder and the plug-in writes the file into it under the name it suggested.
// The answer must come later, never from inside the call: a plug-in told at once that it was cancelled throws
// away the object it is still setting up, and crashes a moment afterwards (Shrub's Export MIDI did).
@implementation NSSavePanel {
    NSString *_name;
    NSArray<NSString *> *_extensions;
    NSURL *_url;
    void (^_saved)(NSInteger);
    id _held;  // the plug-in may let go of the panel while the picker is still up
}
+ (instancetype)savePanel { return [self new]; }
- (void)setNameFieldStringValue:(NSString *)name { _name = [name copy]; }
- (NSString *)nameFieldStringValue { return _name ?: @""; }
- (void)setAllowedFileTypes:(NSArray *)types { _extensions = [types copy]; }
- (void)setAllowedContentTypes:(NSArray<UTType *> *)types {
    NSMutableArray *extensions = [NSMutableArray array];
    for (UTType *type in types) if (type.preferredFilenameExtension) [extensions addObject:type.preferredFilenameExtension];
    _extensions = extensions;
}
- (NSURL *)URL { return _url; }
- (UIViewController *)top {
    UIViewController *top = nil;
    for (UIResponder *r = editorRoot; r; r = r.nextResponder)
        if ([r isKindOfClass:UIViewController.class]) { top = (UIViewController *)r; break; }
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    return top;
}
- (void)beginWithCompletionHandler:(void (^)(NSInteger))done {
    _saved = [done copy];
    _held = self;
    _url = nil;
    [self performSelector:@selector(askWhere) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}
- (void)askWhere {
    UIViewController *top = [self top];
    if (!top) { [self answer:0]; return; }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
    picker.delegate = self;
    picker.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    [top presentViewController:picker animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *folder = urls.firstObject;
    if (!folder) { [self answer:0]; return; }
    [folder startAccessingSecurityScopedResource];
    NSString *name = _name.length ? _name.lastPathComponent : @"Untitled";
    NSString *extension = name.pathExtension;
    if (_extensions.count && ![_extensions containsObject:extension.lowercaseString]) {
        extension = _extensions.firstObject;
        name = [name stringByAppendingPathExtension:extension] ?: name;
    }
    // Never over a file that is already there: the person was not asked.
    NSString *stem = name.stringByDeletingPathExtension;
    NSURL *url = [folder URLByAppendingPathComponent:name];
    for (int n = 2; [NSFileManager.defaultManager fileExistsAtPath:url.path]; n++) {
        NSString *next = [NSString stringWithFormat:@"%@ %d", stem, n];
        url = [folder URLByAppendingPathComponent:extension.length ? [next stringByAppendingPathExtension:extension] : next];
    }
    _url = url;
    [self answer:1];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker { [self answer:0]; }
- (void)answer:(NSInteger)answer {
    void (^done)(NSInteger) = _saved;
    _saved = nil;
    if (done) done(answer);
    _held = nil;
}
- (void)beginSheetModalForWindow:(id)window completionHandler:(void (^)(NSInteger))done { [self beginWithCompletionHandler:done]; }
- (NSInteger)runModal {
    __block NSInteger answer = -1;
    [self beginWithCompletionHandler:^(NSInteger r) { answer = r; }];
    while (answer < 0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return answer;
}
@end

SHIM @interface NSOpenPanel : NSSavePanel <UIDocumentPickerDelegate> @end
@implementation NSOpenPanel {
    BOOL _files, _folders, _many;
    NSArray<NSURL *> *_urls;
    void (^_done)(NSInteger);
    id _keep;  // the plug-in may let go of the panel while the picker is still up
    BOOL _askingFolder, _addingFolder;
    NSString *_owner;
    NSArray<NSString *> *_kinds;
    __weak id _delegate;
}
+ (instancetype)openPanel {
    NSOpenPanel *panel = [self new];
    Dl_info caller;  // the plug-in's own binary, such as VST_Vital
    if (dladdr(__builtin_return_address(0), &caller) && caller.dli_fname) panel->_owner = @(caller.dli_fname).lastPathComponent;
    return panel;
}
- (void)setAllowedFileTypes:(NSArray *)types { _kinds = [types copy]; }
- (void)setAllowedContentTypes:(NSArray<UTType *> *)types {
    NSMutableArray *kinds = [NSMutableArray array];
    for (UTType *type in types) if (type.preferredFilenameExtension) [kinds addObject:type.preferredFilenameExtension];
    _kinds = kinds;
}
- (void)setDelegate:(id)delegate { _delegate = delegate; }
// The plug-in's own filter if it gave one, else the kinds of file it is known to open.
- (BOOL (^)(NSURL *))filter {
    NSArray<NSString *> *kinds = _kinds.count ? _kinds : KnownKinds(_owner);
    NSMutableSet<NSString *> *lower = [NSMutableSet set];
    for (NSString *kind in kinds) [lower addObject:kind.lowercaseString];
    id delegate = _delegate;
    SEL asks = NSSelectorFromString(@"panel:shouldEnableURL:");
    BOOL delegated = !_folders && [delegate respondsToSelector:asks];
    if (!delegated && (!lower.count || [lower containsObject:@"*"])) return nil;
    __weak id panel = self;
    return ^BOOL(NSURL *url) {
        if (delegated) return ((BOOL (*)(id, SEL, id, id))objc_msgSend)(delegate, asks, panel, url);
        return [lower containsObject:url.pathExtension.lowercaseString];
    };
}
- (instancetype)init { if ((self = [super init])) _files = YES; return self; }
- (void)setCanChooseFiles:(BOOL)b { _files = b; }
- (void)setCanChooseDirectories:(BOOL)b { _folders = b; }
- (void)setAllowsMultipleSelection:(BOOL)b { _many = b; }
- (NSArray<NSURL *> *)URLs { return _urls ?: @[]; }
- (NSURL *)URL { return _urls.firstObject; }
- (void)beginWithCompletionHandler:(void (^)(NSInteger))done {
    UIViewController *top = [self top];
    if (!top) { if (done) done(0); return; }
    _urls = nil;
    _askingFolder = NO;
    _done = [done copy];
    _keep = self;
    _addingFolder = NO;
    [self showList];
}
- (void)showList {
    UIViewController *top = [self top];
    if (!top) { [self finish:0]; return; }
    SHBrowser *list = [[SHBrowser alloc] initWithStyle:UITableViewStyleInsetGrouped];
    list.folders = _folders && !_files;
    list.key = [@"SHFolders." stringByAppendingString:_owner ?: @""];
    list.accepts = [self filter];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:list];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;  // white with black, like every pop-up in the host
    nav.view.tintColor = UIColor.blackColor;
    nav.modalInPresentation = YES;  // closed only by choosing or Cancel, so the plug-in always hears back
    __weak UINavigationController *shown = nav;
    list.chosen = ^(NSURL *url) {
        [shown dismissViewControllerAnimated:YES completion:^{
            self->_urls = url ? @[url] : nil;
            [self finish:url ? 1 : 0];
        }];
    };
    list.elsewhere = ^{ [shown dismissViewControllerAnimated:YES completion:^{ [self systemPicker]; }]; };
    list.add = ^{
        [shown dismissViewControllerAnimated:YES completion:^{
            UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
            picker.delegate = self;
            picker.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
            self->_addingFolder = YES;
            [[self top] presentViewController:picker animated:YES completion:nil];
        }];
    };
    [top presentViewController:nav animated:YES completion:nil];
}
// Back to the list, once the folder picker has gone.
- (void)backToList {
    _addingFolder = NO;
    [self performSelector:@selector(showList) withObject:nil afterDelay:1 inModes:@[NSRunLoopCommonModes]];
}
// iOS's own picker, for files kept anywhere else.
- (void)systemPicker {
    UIViewController *top = [self top];
    if (!top) { [self finish:0]; return; }
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    if (_files || !_folders) [types addObject:UTTypeItem];
    if (_folders) [types addObject:UTTypeFolder];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types];
    picker.delegate = self;
    picker.allowsMultipleSelection = _many;
    picker.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    [top presentViewController:picker animated:YES completion:nil];
}
- (void)beginSheetModalForWindow:(id)window completionHandler:(void (^)(NSInteger))done { [self beginWithCompletionHandler:done]; }
- (NSInteger)runModal {
    __block NSInteger answer = -1;
    [self beginWithCompletionHandler:^(NSInteger r) { answer = r; }];
    while (answer < 0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return answer;
}
- (void)finish:(NSInteger)answer {
    void (^done)(NSInteger) = _done;
    _done = nil;
    if (done) done(answer);
    _keep = nil;
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_addingFolder) {
        if (urls.firstObject) AddFolder([@"SHFolders." stringByAppendingString:_owner ?: @""], urls.firstObject);
        [self backToList];
        return;
    }
    // Left open on purpose: the plug-in keeps the path and reads from it whenever it likes.
    for (NSURL *u in urls) {
        [u startAccessingSecurityScopedResource];
        Remember(u);
        NSNumber *directory = nil;
        [u getResourceValue:&directory forKey:NSURLIsDirectoryKey error:NULL];
        if (directory.boolValue) AddFolder(@"SHGrants", u);
    }
    if (_askingFolder) { _askingFolder = NO; [self finish:1]; return; }  // the file is already in _urls
    _urls = urls;
    // An SFZ instrument is a list of the sounds beside it, and picking the list alone does not let them be read.
    NSURL *file = urls.firstObject, *folder = file.URLByDeletingLastPathComponent;
    if ([file.pathExtension.lowercaseString isEqualToString:@"sfz"] &&
        ![NSFileManager.defaultManager contentsOfDirectoryAtURL:folder includingPropertiesForKeys:nil options:0 error:NULL]) {
        // Once the first picker has gone.
        [self performSelector:@selector(askFor:) withObject:folder afterDelay:1 inModes:@[NSRunLoopCommonModes]];
        return;
    }
    [self finish:1];
}
- (void)askFor:(NSURL *)folder {
    UIViewController *top = [self top];
    if (!top) { [self finish:1]; return; }
    UIAlertController *why = [UIAlertController alertControllerWithTitle:@"Allow the sound folder"
        message:[NSString stringWithFormat:@"This instrument's sounds are in “%@”. On the next screen, go into that folder and tap Open.", folder.lastPathComponent]
        preferredStyle:UIAlertControllerStyleAlert];
    why.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
    why.view.tintColor = UIColor.blackColor;
    [why addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { [self finish:0]; }]];
    [why addAction:[UIAlertAction actionWithTitle:@"Choose folder" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeFolder]];
        picker.delegate = self;
        picker.directoryURL = folder;
        self->_askingFolder = YES;
        [[self top] presentViewController:picker animated:YES completion:nil];
    }]];
    [top presentViewController:why animated:YES completion:nil];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)picker {
    if (_addingFolder) { [self backToList]; return; }
    _askingFolder = NO;
    [self finish:0];
}
@end
SHIM @interface NSApplication : SHStub @end
@implementation NSApplication
+ (instancetype)sharedApplication { static NSApplication *a; static dispatch_once_t o; dispatch_once(&o, ^{ a = [self new]; }); return a; }
// JUCE dismisses menus when the application is not active.
- (BOOL)isActive { return YES; }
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
__attribute__((constructor)) static void StartApplication(void) { NSApp = [NSApplication sharedApplication]; }
SHIM UInt32 GetCurrentKeyModifiers(void) { return 0; }
SHIM UInt32 GetCurrentEventKeyModifiers(void) { return 0; }
SHIM UInt8 LMGetKbdType(void) { return 0; }
SHIM void *TISCopyCurrentKeyboardLayoutInputSource(void) { return NULL; }
// plugdata reads which keyboard layout is in use from its name, and crashed on getting none. Everything
// else asked about the keyboard still gets no answer.
SHIM const void *TISGetInputSourceProperty(const void *source, CFStringRef key) {
    if (key && CFStringFind(key, CFSTR("InputSourceID"), 0).location != kCFNotFound) return CFSTR("com.apple.keylayout.US");
    return NULL;
}
SHIM int SetSystemUIMode(void) { return 0; }

// ---- Drop-down menus. VSTGUI (sfizz, and others like it) builds an NSMenu and waits for the answer, then reads
// which item called its target. Nothing stood in for NSMenu, so those menus never appeared. This draws a white
// list beside the control and waits for a tap.
@interface NSMenu : SHStub
@property (nonatomic, strong) NSMutableArray *items;
@property (nonatomic, weak) NSMenu *supermenu;
@property (nonatomic, copy) NSString *title;
@property (nonatomic) CGFloat minimumWidth;
@end

@interface NSMenuItem : SHStub
@property (nonatomic, copy) NSString *title;
@property (nonatomic) SEL action;
@property (nonatomic, weak) id target;
@property (nonatomic) NSInteger tag, state, indentationLevel;
@property (nonatomic, strong) NSMenu *submenu;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic) BOOL separator;
@end

@implementation NSMenuItem
- (instancetype)init {
    if ((self = [super init])) { _enabled = YES; _title = @""; }
    return self;
}
- (instancetype)initWithTitle:(NSString *)title action:(SEL)action keyEquivalent:(NSString *)key {
    if ((self = [self init])) { self.title = title; _action = action; }
    return self;
}
+ (instancetype)separatorItem {
    NSMenuItem *item = [NSMenuItem new];
    item.separator = YES;
    return item;
}
- (BOOL)isSeparatorItem { return _separator; }
// A heading over a group of choices. A class method nobody answers ends the app, unlike an instance one.
+ (instancetype)sectionHeaderWithTitle:(NSString *)title {
    NSMenuItem *item = [NSMenuItem new];
    item.title = title;
    item.enabled = NO;
    return item;
}
@end

@interface SHMenuList : UIControl
- (instancetype)initWithMenu:(NSMenu *)menu in:(UIView *)window at:(CGPoint)point;
@property (nonatomic, strong) NSMenuItem *chosen;
@property (nonatomic) BOOL done;
@end

@implementation SHMenuList {
    NSMenu *_menu;
    CGPoint _point;
    UIScrollView *_panel;
    NSMutableArray<NSMenuItem *> *_rows;
}
- (instancetype)initWithMenu:(NSMenu *)menu in:(UIView *)window at:(CGPoint)point {
    if ((self = [super initWithFrame:window.bounds])) {
        _point = point;
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
        [window addSubview:self];
        [self show:menu];
    }
    return self;
}
- (void)dismiss { _done = YES; }
- (void)show:(NSMenu *)menu {
    _menu = menu;
    _rows = [NSMutableArray array];
    [_panel removeFromSuperview];
    _panel = [UIScrollView new];
    _panel.backgroundColor = UIColor.whiteColor;
    _panel.layer.cornerRadius = 8;
    _panel.layer.borderWidth = 1;
    _panel.layer.borderColor = [UIColor colorWithWhite:0 alpha:0.2].CGColor;
    CGFloat y = 4, width = MIN(MAX(menu.minimumWidth, 180), self.bounds.size.width - 16);
    UIFont *font = [UIFont systemFontOfSize:15];
    for (NSMenuItem *item in menu.items)
        width = MIN(MAX(width, [item.title sizeWithAttributes:@{NSFontAttributeName: font}].width + 70), self.bounds.size.width - 16);
    NSMutableArray *entries = [menu.items mutableCopy] ?: [NSMutableArray array];
    if (menu.supermenu) [entries insertObject:NSNull.null atIndex:0];  // the way back
    for (id entry in entries) {
        NSMenuItem *item = entry == NSNull.null ? nil : entry;
        if (item.separator) {
            UIView *line = [[UIView alloc] initWithFrame:CGRectMake(10, y + 4, width - 20, 1)];
            line.backgroundColor = [UIColor colorWithWhite:0 alpha:0.12];
            [_panel addSubview:line];
            y += 9;
            continue;
        }
        BOOL usable = !item || item.enabled;
        if (item.target && [item.target respondsToSelector:@selector(validateMenuItem:)])
            usable = ((BOOL (*)(id, SEL, id))objc_msgSend)(item.target, @selector(validateMenuItem:), item);
        NSString *text = !item ? @"‹  Back" : [NSString stringWithFormat:@"%@ %@%@", item.state == 1 ? @"✓" : @"   ",
                                              item.title, item.submenu ? @"  ›" : @""];
        UIButton *row = [UIButton buttonWithType:UIButtonTypeSystem];
        row.frame = CGRectMake(0, y, width, 36);
        row.tintColor = UIColor.blackColor;
        row.titleLabel.font = font;
        row.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
        row.titleEdgeInsets = UIEdgeInsetsMake(0, 10 + 10 * item.indentationLevel, 0, 8);
        [row setTitle:text forState:UIControlStateNormal];
        row.enabled = usable;
        row.pointerInteractionEnabled = YES;  // lights up under the mouse pointer
        row.tag = item ? (NSInteger)_rows.count : -1;
        if (item) [_rows addObject:item];
        [row addTarget:self action:@selector(pick:) forControlEvents:UIControlEventTouchUpInside];
        [_panel addSubview:row];
        y += 36;
    }
    CGFloat height = MIN(y + 4, self.bounds.size.height - 16);
    _panel.contentSize = CGSizeMake(width, y + 4);
    _panel.frame = CGRectMake(MAX(8, MIN(_point.x, self.bounds.size.width - width - 8)),
                              MAX(8, MIN(_point.y, self.bounds.size.height - height - 8)), width, height);
    [self addSubview:_panel];
}
- (void)pick:(UIButton *)row {
    if (row.tag < 0) { [self show:_menu.supermenu]; return; }
    NSMenuItem *item = _rows[row.tag];
    if (item.submenu) { [self show:item.submenu]; return; }
    _chosen = item;
    _done = YES;
}
@end

@implementation NSMenu
- (instancetype)init {
    if ((self = [super init])) _items = [NSMutableArray array];
    return self;
}
- (instancetype)initWithTitle:(NSString *)title {
    if ((self = [self init])) self.title = title;
    return self;
}
- (void)addItem:(NSMenuItem *)item { item.submenu.supermenu = self; [_items addObject:item]; }
- (void)insertItem:(NSMenuItem *)item atIndex:(NSInteger)i {
    item.submenu.supermenu = self;
    [_items insertObject:item atIndex:MIN((NSUInteger)i, _items.count)];
}
- (NSMenuItem *)addItemWithTitle:(NSString *)title action:(SEL)action keyEquivalent:(NSString *)key {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    [_items addObject:item];
    return item;
}
- (void)setSubmenu:(NSMenu *)menu forItem:(NSMenuItem *)item { menu.supermenu = self; item.submenu = menu; }
- (NSMenuItem *)itemAtIndex:(NSInteger)i { return i >= 0 && (NSUInteger)i < _items.count ? _items[i] : nil; }
- (NSMenuItem *)itemWithTag:(NSInteger)tag {
    for (NSMenuItem *item in _items) if (!item.separator && item.tag == tag) return item;
    return nil;
}
- (NSInteger)numberOfItems { return _items.count; }
- (NSArray *)itemArray { return _items; }
- (void)removeAllItems { [_items removeAllObjects]; }
- (BOOL)popUpMenuPositioningItem:(NSMenuItem *)selected atLocation:(CGPoint)location inView:(UIView *)view {
    UIView *window = view.window;
    if (!window) return NO;
    SHMenuList *list = [[SHMenuList alloc] initWithMenu:self in:window at:[view convertPoint:location toView:window]];
    while (!list.done && list.window)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    [list removeFromSuperview];
    NSMenuItem *item = list.chosen;
    if (item.action && item.target) ((void (*)(id, SEL, id))objc_msgSend)(item.target, item.action, item);
    return item != nil;
}
@end

// Mac JUCE passes every name from the disk, and the home folder, through this old converter (to precomposed
// Unicode). iOS does not have it, and the generated stand-in "succeeded" with no text: plug-ins got an empty home
// folder and nameless files, so presets and banks did not show and some of them crashed or hung.
SHIM uint32_t CreateTextEncoding(uint32_t base, uint32_t variant, uint32_t format) { return base; }
SHIM int32_t CreateUnicodeToTextInfo(const void *mapping, void **info) { if (info) *info = (void *)1; return 0; }
SHIM int32_t DisposeUnicodeToTextInfo(void **info) { if (info) *info = NULL; return 0; }
// Lengths are in bytes, both ways. The signature stays on one line: tools/plugins.py reads it from here.
SHIM int32_t ConvertFromUnicodeToText(void *info, unsigned long bytes, const uint16_t *text, uint32_t flags, unsigned long offsets, const void *offsetsIn, void *offsetsOut, void *offsetsMade, unsigned long room, unsigned long *read, unsigned long *written, void *out) {
    @autoreleasepool {
        NSUInteger length = bytes / 2;
        while (length && !text[length - 1]) length--;
        NSString *composed = [NSString stringWithCharacters:text length:length].precomposedStringWithCanonicalMapping;
        NSUInteger kept = MIN(composed.length, room / 2);
        [composed getCharacters:(unichar *)out range:NSMakeRange(0, kept)];
        if (read) *read = bytes;
        if (written) *written = kept * 2;
    }
    return 0;
}
