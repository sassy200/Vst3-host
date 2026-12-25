// Mac plug-ins ask AppKit for sizes in real pixels. Unanswered, they get nothing back and draw at 1x1.
#import "ShimBase.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

@interface NSView : UIView @end
@interface NSScreen : SHStub @end

static CGFloat Scale(void) { return UIScreen.mainScreen.scale; }

#define BACKING \
- (CGRect)convertRectToBacking:(CGRect)r { CGFloat s = Scale(); return CGRectMake(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s); } \
- (CGRect)convertRectFromBacking:(CGRect)r { CGFloat s = Scale(); return CGRectMake(r.origin.x / s, r.origin.y / s, r.size.width / s, r.size.height / s); } \
- (CGSize)convertSizeToBacking:(CGSize)z { return CGSizeMake(z.width * Scale(), z.height * Scale()); } \
- (CGSize)convertSizeFromBacking:(CGSize)z { return CGSizeMake(z.width / Scale(), z.height / Scale()); } \
- (CGPoint)convertPointToBacking:(CGPoint)p { return CGPointMake(p.x * Scale(), p.y * Scale()); } \
- (CGPoint)convertPointFromBacking:(CGPoint)p { return CGPointMake(p.x / Scale(), p.y / Scale()); }

@implementation NSView (ShimBacking)
BACKING
@end
@implementation UIWindow (ShimBacking)
BACKING
@end
@implementation NSScreen (ShimBacking)
BACKING
@end

// ---- Diagnostics, so the same build shows what is still missing if the window stays blank.
static void Note(NSString *prefix, NSString *item) {
    static NSMutableDictionary<NSString *, NSMutableOrderedSet *> *notes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ notes = [NSMutableDictionary dictionary]; });
    NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
    @synchronized (u) {
        if (!notes[prefix]) notes[prefix] = [NSMutableOrderedSet orderedSet];
        if ([notes[prefix] containsObject:item] || notes[prefix].count >= 40) return;
        [notes[prefix] addObject:item];
        NSMutableArray *steps = [([u stringArrayForKey:@"steps"] ?: @[]) mutableCopy];
        for (NSInteger i = (NSInteger)steps.count - 1; i >= 0; i--)
            if ([steps[i] hasPrefix:prefix]) [steps removeObjectAtIndex:i];
        [steps addObject:[prefix stringByAppendingString:[notes[prefix].array componentsJoinedByString:@" "]]];
        while (steps.count > 40) [steps removeObjectAtIndex:0];
        [u setObject:steps forKey:@"steps"];
        [u synchronize];
    }
}

static void WatchUnanswered(Class c) {
    SEL s = @selector(forwardInvocation:);
    Method m = c ? class_getInstanceMethod(c, s) : NULL;
    if (!m) return;
    void (*old)(id, SEL, NSInvocation *) = (void (*)(id, SEL, NSInvocation *))method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(^(id me, NSInvocation *i) {
        Note(@"missing: ", [NSString stringWithFormat:@"%@.%@", NSStringFromClass([me class]), NSStringFromSelector(i.selector)]);
        old(me, s, i);
    }), method_getTypeEncoding(m));
}

__attribute__((constructor)) static void StartSizeDiagnostics(void) {
    WatchUnanswered(NSClassFromString(@"NSView"));
    WatchUnanswered(NSClassFromString(@"SHStub"));
    WatchUnanswered(NSClassFromString(@"NSWindow"));
    WatchUnanswered([UIWindow class]);

    SEL s = @selector(setDrawableSize:);
    Method m = class_getInstanceMethod([CAMetalLayer class], s);
    if (!m) return;
    void (*old)(id, SEL, CGSize) = (void (*)(id, SEL, CGSize))method_getImplementation(m);
    class_replaceMethod([CAMetalLayer class], s, imp_implementationWithBlock(^(id me, CGSize size) {
        Note(@"sizes: ", [NSString stringWithFormat:@"%.0fx%.0f", size.width, size.height]);
        old(me, s, size);
    }), method_getTypeEncoding(m));
}
