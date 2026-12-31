// The Mac screen-refresh signal (CVDisplayLink), driven by a timer, plus the notices that go with it.
// The function names are listed in COMPAT in tools/plugins.py so that no empty stubs are generated.
#import "ShimBase.h"
#import <CoreVideo/CVBase.h>
#import <mach/mach_time.h>
#import <objc/runtime.h>

typedef int32_t (*LinkCallback)(void *link, const CVTimeStamp *now, const CVTimeStamp *output, uint64_t flags, uint64_t *flagsOut, void *context);

@interface SHDisplayLink : NSObject {
@public
    LinkCallback callback;
    void *context;
    uint32_t display;
    dispatch_queue_t queue;
    dispatch_source_t timer;
    int64_t frame;
    int fps;
}
@end
@implementation SHDisplayLink @end

BOOL SHAppHidden;
static char QueueKey;
#define LINK(p) ((__bridge SHDisplayLink *)(p))

static void Pace(SHDisplayLink *link) {
    link->fps = SHFramesPerSecond();
    dispatch_source_set_timer(link->timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / link->fps, NSEC_PER_MSEC);
}
static void Tick(SHDisplayLink *link) {
    if (link->timer && link->fps != SHFramesPerSecond()) Pace(link);
<<<<<<< HEAD
    if (!link->callback) return;
=======
    if (!link->callback || SHAppHidden) return;
>>>>>>> v38
    CVTimeStamp t = {0};
    t.videoTimeScale = 1000 * link->fps;
    t.videoRefreshPeriod = 1000;
    t.videoTime = ++link->frame * 1000;
    t.hostTime = mach_absolute_time();
    t.rateScalar = 1;
    t.flags = kCVTimeStampVideoTimeValid | kCVTimeStampHostTimeValid | kCVTimeStampRateScalarValid | kCVTimeStampVideoRefreshPeriodValid;
    uint64_t out = 0;
    link->callback((__bridge void *)link, &t, &t, 0, &out, link->context);
}

SHIM_EXPORT int32_t CVDisplayLinkCreateWithCGDisplay(uint32_t display, void **result) {
    SHDisplayLink *link = [SHDisplayLink new];
    link->display = display;
    link->queue = dispatch_queue_create("shim.displaylink", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_set_specific(link->queue, &QueueKey, (__bridge void *)link, NULL);
    *result = (void *)CFBridgingRetain(link);
    return 0;
}
SHIM_EXPORT int32_t CVDisplayLinkCreateWithActiveCGDisplays(void **result) { return CVDisplayLinkCreateWithCGDisplay(1, result); }
SHIM_EXPORT int32_t CVDisplayLinkSetOutputCallback(void *p, LinkCallback callback, void *context) {
    LINK(p)->callback = callback;
    LINK(p)->context = context;
    return 0;
}
SHIM_EXPORT int32_t CVDisplayLinkSetCurrentCGDisplay(void *p, uint32_t display) { LINK(p)->display = display; return 0; }
SHIM_EXPORT uint32_t CVDisplayLinkGetCurrentCGDisplay(void *p) { return LINK(p)->display; }
SHIM_EXPORT int32_t CVDisplayLinkStart(void *p) {
    SHDisplayLink *link = LINK(p);
    if (link->timer) return 0;
    link->timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, link->queue);
    Pace(link);
    __weak SHDisplayLink *weak = link;
    dispatch_source_set_event_handler(link->timer, ^{ SHDisplayLink *l = weak; if (l) Tick(l); });
    dispatch_resume(link->timer);
    return 0;
}
SHIM_EXPORT int32_t CVDisplayLinkStop(void *p) {
    SHDisplayLink *link = LINK(p);
    if (!link->timer) return 0;
    dispatch_source_cancel(link->timer);
    link->timer = nil;
    // As on the Mac, no callback is still running once this returns.
    if (dispatch_get_specific(&QueueKey) != p) dispatch_sync(link->queue, ^{});
    return 0;
}
SHIM_EXPORT Boolean CVDisplayLinkIsRunning(void *p) { return LINK(p)->timer != nil; }
SHIM_EXPORT void *CVDisplayLinkRetain(void *p) { if (p) CFRetain(p); return p; }
SHIM_EXPORT void CVDisplayLinkRelease(void *p) {
    if (!p) return;
    if (CFGetRetainCount(p) == 1) CVDisplayLinkStop(p);
    CFRelease(p);
}
SHIM_EXPORT CVTime CVDisplayLinkGetNominalOutputVideoRefreshPeriod(void *p) {
    CVTime t = {0};
    t.timeValue = 1000;
    t.timeScale = 1000 * SHFramesPerSecond();
    return t;
}
SHIM_EXPORT double CVDisplayLinkGetActualOutputVideoRefreshPeriod(void *p) { return 1.0 / SHFramesPerSecond(); }

// ---- Which screen: plug-ins match the refresh signal to a window by this number.
static NSDictionary *Description(id me, SEL cmd) { return @{@"NSScreenNumber": @1}; }

// ---- Plug-ins resize their drawing when told a view's frame changed. UIKit never says so.
__attribute__((constructor)) static void StartNotices(void) {
    // Only the app is told these; an Audio Unit is put to sleep by the system instead.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { SHAppHidden = YES; }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) { SHAppHidden = NO; }];
    class_addMethod(NSClassFromString(@"NSScreen"), NSSelectorFromString(@"deviceDescription"), (IMP)Description, "@@:");
    class_addMethod([UIScreen class], NSSelectorFromString(@"deviceDescription"), (IMP)Description, "@@:");

    Class view = NSClassFromString(@"NSView");
    SEL s = @selector(layoutSubviews);
    Method m = view ? class_getInstanceMethod(view, s) : NULL;
    if (!m) return;
    void (*old)(id, SEL) = (void (*)(id, SEL))method_getImplementation(m);
    class_replaceMethod(view, s, imp_implementationWithBlock(^(UIView *me) {
        old(me, s);
        [NSNotificationCenter.defaultCenter postNotificationName:@"NSViewFrameDidChangeNotification" object:me];
    }), method_getTypeEncoding(m));
}
