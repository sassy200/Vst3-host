// Temporary: records why a Metal plug-in window stays blank. Read it under EARLIER STEPS after reopening the app.
#import "ShimBase.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static void Trace(NSString *line) {
    static NSMutableSet *seen;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ seen = [NSMutableSet set]; });
    NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
    @synchronized (u) {
        if (line.length > 300) line = [line substringToIndex:300];
        if ([seen containsObject:line]) return;
        [seen addObject:line];
        NSMutableArray *steps = [([u stringArrayForKey:@"steps"] ?: @[]) mutableCopy];
        [steps addObject:[@"draw: " stringByAppendingString:line]];
        while (steps.count > 40) [steps removeObjectAtIndex:0];
        [u setObject:steps forKey:@"steps"];
        [u synchronize];
    }
}

static IMP Swap(Class c, SEL s, IMP with) {
    Method m = c ? class_getInstanceMethod(c, s) : NULL;
    if (!m) return NULL;
    IMP old = method_getImplementation(m);
    class_replaceMethod(c, s, with, method_getTypeEncoding(m));
    return old;
}

static void Dump(UIView *v, int depth) {
    if (depth > 3) return;
    NSMutableString *s = [NSMutableString stringWithFormat:@"%d %@ %.0fx%.0f hidden %d window %d", depth, NSStringFromClass(v.class),
        v.bounds.size.width, v.bounds.size.height, v.hidden, v.window != nil];
    for (CALayer *l in v.layer.sublayers) {
        if (![l isKindOfClass:[CAMetalLayer class]]) continue;
        CAMetalLayer *m = (CAMetalLayer *)l;
        [s appendFormat:@" | metal %.0fx%.0f drawable %.0fx%.0f format %lu device %d", m.bounds.size.width, m.bounds.size.height,
            m.drawableSize.width, m.drawableSize.height, (unsigned long)m.pixelFormat, m.device != nil];
    }
    if ([v.layer isKindOfClass:[CAMetalLayer class]]) [s appendString:@" | own layer is metal"];
    Trace(s);
    for (UIView *child in v.subviews) Dump(child, depth + 1);
}

typedef id (*SourceIMP)(id, SEL, NSString *, id, NSError **) __attribute__((ns_returns_retained));
typedef id (*DataIMP)(id, SEL, id, NSError **) __attribute__((ns_returns_retained));
typedef id (*PipelineIMP)(id, SEL, id, NSError **) __attribute__((ns_returns_retained));
typedef id (*ReflectIMP)(id, SEL, id, NSUInteger, void *, NSError **) __attribute__((ns_returns_retained));
static SourceIMP fromSource;
static DataIMP fromData;
static PipelineIMP pipeline;
static ReflectIMP reflectPipeline;

static void Result(NSString *what, id made, NSError *error) {
    Trace(made ? [what stringByAppendingString:@" ok"] : [NSString stringWithFormat:@"%@ FAILED %@", what, error.localizedDescription]);
}
__attribute__((ns_returns_retained)) static id SHSource(id self, SEL cmd, NSString *source, id options, NSError **error) {
    NSError *e = nil; id made = fromSource(self, cmd, source, options, &e);
    Result(@"shader source", made, e); if (error) *error = e; return made;
}
__attribute__((ns_returns_retained)) static id SHData(id self, SEL cmd, id data, NSError **error) {
    NSError *e = nil; id made = fromData(self, cmd, data, &e);
    Result(@"compiled shader", made, e); if (error) *error = e; return made;
}
__attribute__((ns_returns_retained)) static id SHPipeline(id self, SEL cmd, id descriptor, NSError **error) {
    NSError *e = nil; id made = pipeline(self, cmd, descriptor, &e);
    Result(@"pipeline", made, e); if (error) *error = e; return made;
}
__attribute__((ns_returns_retained)) static id SHReflect(id self, SEL cmd, id descriptor, NSUInteger options, void *reflection, NSError **error) {
    NSError *e = nil; id made = reflectPipeline(self, cmd, descriptor, options, reflection, &e);
    Result(@"pipeline", made, e); if (error) *error = e; return made;
}

// Vital writes each pack's address and any install error here. Queries are cut off: they can carry a token.
static void VitalLog(void) {
    NSString *music = NSSearchPathForDirectoriesInDomains(NSMusicDirectory, NSUserDomainMask, YES).firstObject;
    NSString *text = [NSString stringWithContentsOfFile:[music stringByAppendingPathComponent:@"Vital/errors.txt"]
        encoding:NSUTF8StringEncoding error:NULL];
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    for (NSUInteger i = lines.count > 6 ? lines.count - 6 : 0; i < lines.count; i++) {
        NSString *line = [lines[i] componentsSeparatedByString:@"?"].firstObject;
        if (line.length) Trace([@"vital log: " stringByAppendingString:line]);
    }
}

// ---- What a plug-in's web requests did. The query is left out: it can carry a login token.
static void Report(NSURLSessionTask *task, int seconds) {
    NSURL *url = task.originalRequest.URL;
    NSHTTPURLResponse *reply = (NSHTTPURLResponse *)task.response;
    NSInteger status = [reply isKindOfClass:[NSHTTPURLResponse class]] ? reply.statusCode : 0;
    Trace([NSString stringWithFormat:@"net %ds: %@%@ state %ld status %ld got %lld bytes %@ %@", seconds, url.host, url.path,
        (long)task.state, (long)status, task.countOfBytesReceived, NSStringFromClass([task class]),
        task.error.localizedDescription ?: @""]);
    VitalLog();
}
static void Watch(Class c) {
    SEL s = @selector(resume);
    Method m = c ? class_getInstanceMethod(c, s) : NULL;
    if (!m) return;
    void (*old)(id, SEL) = (void (*)(id, SEL))method_getImplementation(m);
    class_replaceMethod(c, s, imp_implementationWithBlock(^(NSURLSessionTask *task) {
        old(task, s);
        for (NSNumber *after in @[@5, @30])
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, after.intValue * NSEC_PER_SEC), dispatch_get_global_queue(0, 0), ^{
                Report(task, after.intValue);
            });
    }), method_getTypeEncoding(m));
}
static void WatchRequests(void) {
    NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionTask *sample = [session dataTaskWithURL:[NSURL URLWithString:@"https://localhost"]];
    Class data = object_getClass(sample);
    [session invalidateAndCancel];
    Watch(data);
    // File downloads use their own task classes, with and without a background session.
    Watch(NSClassFromString(@"__NSCFLocalDownloadTask"));
    Watch(NSClassFromString(@"__NSCFBackgroundDownloadTask"));
}

__attribute__((constructor)) static void StartTracing(void) {
    WatchRequests();
    Class view = NSClassFromString(@"NSView");
    SEL setLayer = NSSelectorFromString(@"setLayer:");
    __block IMP oldSetLayer = Swap(view, setLayer, imp_implementationWithBlock(^(id me, CALayer *layer) {
        Trace([NSString stringWithFormat:@"setLayer %@ on %@", NSStringFromClass([layer class]), NSStringFromClass([me class])]);
        if (oldSetLayer) ((void (*)(id, SEL, CALayer *))oldSetLayer)(me, setLayer, layer);
    }));
    SEL moved = @selector(didMoveToWindow);
    __block IMP oldMoved = Swap(view, moved, imp_implementationWithBlock(^(UIView *me) {
        if (oldMoved) ((void (*)(id, SEL))oldMoved)(me, moved);
        if (!me.window || [me.superview isKindOfClass:view]) return;
        __weak UIView *weak = me;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (weak.superview) Dump(weak.superview, 0);
        });
    }));

    SEL next = @selector(nextDrawable);
    __block IMP oldNext = Swap([CAMetalLayer class], next, imp_implementationWithBlock(^id(id me) {
        id drawable = ((id (*)(id, SEL))oldNext)(me, next);
        Trace(drawable ? @"got a frame to draw into" : @"no frame available");
        return drawable;
    }));

    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return;
    Class c = object_getClass(device);
    fromSource = (SourceIMP)Swap(c, @selector(newLibraryWithSource:options:error:), (IMP)SHSource);
    fromData = (DataIMP)Swap(c, @selector(newLibraryWithData:error:), (IMP)SHData);
    pipeline = (PipelineIMP)Swap(c, @selector(newRenderPipelineStateWithDescriptor:error:), (IMP)SHPipeline);
    reflectPipeline = (ReflectIMP)Swap(c, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:), (IMP)SHReflect);
}
