// Metal plug-in windows (bgfx, as used by Vital) and on-screen keyboard input.
#import "ShimBase.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

@interface NSView : UIView @end
@interface NSEvent : SHStub
@property NSUInteger type;
@end

// ---- Mac-only Metal calls. class_addMethod leaves anything iOS already implements alone.
__attribute__((constructor)) static void PatchMetal(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return;
    IMP no = imp_implementationWithBlock(^BOOL(id me) { return NO; });
    for (NSString *name in @[@"isDepth24Stencil8PixelFormatSupported", @"isLowPower", @"isHeadless", @"isRemovable"])
        class_addMethod(object_getClass(device), NSSelectorFromString(name), no, "B@:");
    id<MTLBuffer> buffer = [device newBufferWithLength:16 options:0];
    class_addMethod(object_getClass(buffer), NSSelectorFromString(@"didModifyRange:"),
                    imp_implementationWithBlock(^(id me, NSRange range) {}), "v@:{_NSRange=QQ}");
    class_addMethod([CAMetalLayer class], NSSelectorFromString(@"setDisplaySyncEnabled:"),
                    imp_implementationWithBlock(^(id me, BOOL on) {}), "v@:B");
}

@implementation UIWindow (ShimScale)
- (CGFloat)backingScaleFactor { return UIScreen.mainScreen.scale; }
@end

// ---- AppKit lets a plug-in give a view its own layer. Here it becomes a sublayer that follows the view.
static char HostedLayer;

@implementation NSView (ShimLayer)
- (void)setWantsLayer:(BOOL)wants {}
- (void)setLayer:(CALayer *)layer {
    dispatch_block_t attach = ^{
        [(CALayer *)objc_getAssociatedObject(self, &HostedLayer) removeFromSuperlayer];
        objc_setAssociatedObject(self, &HostedLayer, layer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!layer) return;
        layer.contentsScale = UIScreen.mainScreen.scale;
        layer.frame = self.bounds;
        [self.layer addSublayer:layer];
    };
    // The renderer calls this from its own thread, and the main thread may be waiting for it.
    if (NSThread.isMainThread) attach(); else dispatch_async(dispatch_get_main_queue(), attach);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    ((CALayer *)objc_getAssociatedObject(self, &HostedLayer)).frame = self.bounds;
}
- (void)keyDown:(id)event {}
- (void)keyUp:(id)event {}
@end

// ---- Typing, off unless switched on in the info popover: double-tap then shows the keyboard and each key reaches the plug-in as a Mac key event.
@interface SHKeyEvent : NSEvent
@property (copy) NSString *characters;
@property (copy) NSString *charactersIgnoringModifiers;
@property unsigned short keyCode;
@property BOOL isARepeat;
@end
@implementation SHKeyEvent @end

@interface SHKeys : UIView <UIKeyInput>
@property (weak) NSView *target;
@end
@implementation SHKeys
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }
- (UITextAutocorrectionType)autocorrectionType { return UITextAutocorrectionTypeNo; }
- (UITextAutocapitalizationType)autocapitalizationType { return UITextAutocapitalizationTypeNone; }
- (UITextSpellCheckingType)spellCheckingType { return UITextSpellCheckingTypeNo; }
- (void)send:(NSString *)text code:(unsigned short)code {
    for (NSUInteger type = 10; type <= 11; type++) {  // key down, key up
        SHKeyEvent *e = [SHKeyEvent new];
        e.type = type; e.characters = text; e.charactersIgnoringModifiers = text; e.keyCode = code;
        NSString *selector = type == 10 ? @"keyDown:" : @"keyUp:";
        NSView *view = self.target;
        SEL s = NSSelectorFromString(selector);
        if (view) ((void (*)(id, SEL, id))[view methodForSelector:s])(view, s, e);
    }
}
- (void)insertText:(NSString *)text {
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *c, NSRange a, NSRange b, BOOL *stop) {
        if ([c isEqualToString:@"\n"]) [self send:@"\r" code:36];
        else if ([c isEqualToString:@"\t"]) [self send:c code:48];
        else [self send:c code:0xFFFF];
    }];
}
- (void)deleteBackward { [self send:@"\x7f" code:51]; }
@end

@implementation NSView (ShimKeyboard)
+ (void)load {
    method_exchangeImplementations(class_getInstanceMethod(self, @selector(touchesEnded:withEvent:)),
                                   class_getInstanceMethod(self, @selector(sh_touchesEnded:withEvent:)));
}
- (void)sh_touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self sh_touchesEnded:touches withEvent:event];  // the original, after the exchange
    if (touches.anyObject.phase != UITouchPhaseEnded || touches.anyObject.tapCount != 2) return;
    // Knobs are often double-tapped to reset them, so typing has to be asked for.
    if (![NSUserDefaults.standardUserDefaults boolForKey:@"typingKeyboard"]) return;
    UIView *root = self;
    while ([root isKindOfClass:[NSView class]] && root.superview) root = root.superview;
    SHKeys *keys = nil;
    for (UIView *v in root.subviews) if ([v isKindOfClass:[SHKeys class]]) keys = (SHKeys *)v;
    if (!keys) { keys = [[SHKeys alloc] initWithFrame:CGRectZero]; [root addSubview:keys]; }
    keys.target = self;
    [keys becomeFirstResponder];
}
@end
