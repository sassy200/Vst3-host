// Needed by Metal-drawn plug-ins with a login screen (Vital).
#import "ShimBase.h"
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Implemented in Shim.m.
@interface NSEvent : SHStub
@property CGPoint locationInWindow;
@property NSUInteger type;
@property NSTimeInterval timestamp;
@end
@interface NSView : UIView @end
@interface NSWorkspace : SHStub @end

// ---- Keyboard: a hidden UIKit responder that forwards typing to the plug-in's view.
@interface SHKeyEvent : NSEvent
@property (copy) NSString *characters;
@property (copy) NSString *charactersIgnoringModifiers;
@property unsigned short keyCode;
@end
@implementation SHKeyEvent
- (NSUInteger)modifierFlags { return 0; }
- (BOOL)isARepeat { return NO; }
@end

@interface SHKeyInput : UIView <UIKeyInput>
@property (weak) UIView *target;
@end
@implementation SHKeyInput
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }
- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (void)send:(NSString *)chars code:(unsigned short)code {
    for (NSUInteger type = 10; type <= 11; type++) {
        SHKeyEvent *e = [SHKeyEvent new];
        e.type = type; e.keyCode = code; e.characters = chars; e.charactersIgnoringModifiers = chars;
        e.timestamp = NSProcessInfo.processInfo.systemUptime;
        SEL s = NSSelectorFromString(type == 10 ? @"keyDown:" : @"keyUp:");
        if ([self.target respondsToSelector:s]) ((void (*)(id, SEL, id))objc_msgSend)(self.target, s, e);
    }
}
- (void)insertText:(NSString *)text {
    if ([text isEqualToString:@"\n"]) { [self send:@"\r" code:36]; return; }
    SEL s = NSSelectorFromString(@"insertText:");
    if ([self.target respondsToSelector:s]) ((void (*)(id, SEL, id))objc_msgSend)(self.target, s, text);
}
- (void)deleteBackward { [self send:@"\x7f" code:51]; }
@end

// ---- Metal layer hosting and a two-finger tap that shows or hides the keyboard.
static char kMetal, kInput;

@implementation NSView (Metal)
- (void)setLayer:(CALayer *)layer {
    [objc_getAssociatedObject(self, &kMetal) removeFromSuperlayer];
    objc_setAssociatedObject(self, &kMetal, layer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!layer) return;
    layer.frame = self.bounds;
    [self.layer addSublayer:layer];
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CALayer *metal = objc_getAssociatedObject(self, &kMetal);
    if (!metal) return;
    metal.frame = self.bounds;
    UIView *top = self;
    while ([top.superview isKindOfClass:[NSView class]]) top = top.superview;
    if (objc_getAssociatedObject(top, &kInput)) return;
    SHKeyInput *input = [[SHKeyInput alloc] initWithFrame:CGRectZero];
    input.target = top;
    [top addSubview:input];
    objc_setAssociatedObject(top, &kInput, input, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:top action:@selector(shToggleKeyboard)];
    tap.numberOfTouchesRequired = 2;
    top.multipleTouchEnabled = YES;
    [top addGestureRecognizer:tap];
}
- (void)shToggleKeyboard {
    SHKeyInput *input = objc_getAssociatedObject(self, &kInput);
    if (input.isFirstResponder) { [input resignFirstResponder]; return; }
    [self becomeFirstResponder]; // lets the plug-in record that it has focus
    [input becomeFirstResponder];
}
@end

// ---- Links such as "create account". Extensions are not allowed to open them.
@implementation NSWorkspace (OpenURL)
- (BOOL)openURL:(NSURL *)url {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return NO;
    id app = [NSClassFromString(@"UIApplication") valueForKey:@"sharedApplication"];
    SEL s = NSSelectorFromString(@"openURL:options:completionHandler:");
    if (!url || ![app respondsToSelector:s]) return NO;
    ((void (*)(id, SEL, NSURL *, NSDictionary *, id))objc_msgSend)(app, s, url, @{}, nil);
    return YES;
}
@end

// ---- Mac-only Metal calls. "Managed" storage (1) does not exist on iOS; use shared (0).
static NSUInteger Shared(NSUInteger options) {
    return (options & 0xF0) == (1 << 4) ? options & ~(NSUInteger)0xF0 : options;
}
typedef id (*LengthFn)(id, SEL, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*BytesFn)(id, SEL, const void *, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
static LengthFn origLength;
static BytesFn origBytes;
static void (*origStorage)(id, SEL, NSUInteger);
static void (*origOptions)(id, SEL, NSUInteger);

static id NewLength(id me, SEL s, NSUInteger n, NSUInteger o) __attribute__((ns_returns_retained));
static id NewLength(id me, SEL s, NSUInteger n, NSUInteger o) { return origLength(me, s, n, Shared(o)); }
static id NewBytes(id me, SEL s, const void *p, NSUInteger n, NSUInteger o) __attribute__((ns_returns_retained));
static id NewBytes(id me, SEL s, const void *p, NSUInteger n, NSUInteger o) { return origBytes(me, s, p, n, Shared(o)); }
static void SetStorage(id me, SEL s, NSUInteger mode) { origStorage(me, s, mode == 1 ? 0 : mode); }
static void SetOptions(id me, SEL s, NSUInteger o) { origOptions(me, s, Shared(o)); }

static IMP Swap(Class c, NSString *name, IMP imp) {
    Method m = class_getInstanceMethod(c, NSSelectorFromString(name));
    return m ? method_setImplementation(m, imp) : NULL;
}

__attribute__((constructor)) static void PatchMetal(void) {
    @autoreleasepool {
        class_addMethod([CAMetalLayer class], NSSelectorFromString(@"setDisplaySyncEnabled:"),
                        imp_implementationWithBlock(^(id me, BOOL on) {}), "v@:B");
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) return;
        Class d = object_getClass(device);
        origLength = (LengthFn)Swap(d, @"newBufferWithLength:options:", (IMP)NewLength);
        origBytes = (BytesFn)Swap(d, @"newBufferWithBytes:length:options:", (IMP)NewBytes);
        Class t = object_getClass([MTLTextureDescriptor new]);
        origStorage = (void (*)(id, SEL, NSUInteger))Swap(t, @"setStorageMode:", (IMP)SetStorage);
        origOptions = (void (*)(id, SEL, NSUInteger))Swap(t, @"setResourceOptions:", (IMP)SetOptions);
        id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
        id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
        if (blit)
            class_addMethod(object_getClass(blit), NSSelectorFromString(@"synchronizeResource:"),
                            imp_implementationWithBlock(^(id me, id resource) {}), "v@:@");
        [blit endEncoding];
    }
}
