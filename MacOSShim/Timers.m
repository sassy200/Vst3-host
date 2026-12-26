// Carbon's event loop timers, run on the main run loop. Without them a plug-in that redraws from one
// never repaints. The function names are listed in COMPAT in tools/plugins.py.
#import "ShimBase.h"

typedef void (*TimerProc)(void *timer, void *userData);

SHIM_EXPORT void *GetMainEventLoop(void) {
    static char loop;
    return &loop;
}
SHIM_EXPORT int32_t InstallEventLoopTimer(void *loop, double delay, double interval, TimerProc proc,
                                          void *userData, void **outTimer) {
    if (!proc || !outTimer) return -50;  // paramErr
    // An interval of zero means the timer fires once.
    NSTimer *timer = [[NSTimer alloc] initWithFireDate:[NSDate dateWithTimeIntervalSinceNow:delay]
        interval:interval repeats:interval > 0 block:^(NSTimer *t) { proc((__bridge void *)t, userData); }];
    *outTimer = (void *)CFBridgingRetain(timer);
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    return 0;
}
SHIM_EXPORT int32_t RemoveEventLoopTimer(void *p) {
    if (!p) return -50;
    NSTimer *timer = CFBridgingRelease(p);
    [timer invalidate];
    return 0;
}
