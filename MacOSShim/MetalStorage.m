// Mac renderers ask for "managed" memory and 24-bit depth. iOS aborts on both, so translate them.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

// Mac values, spelled as numbers because the iOS SDK does not declare them.
enum { Managed = 1, Depth24Stencil8 = 255, Depth32Stencil8 = 260, X24Stencil8 = 262, X32Stencil8 = 261 };

typedef id (*TextureIMP)(id, SEL, MTLTextureDescriptor *) __attribute__((ns_returns_retained));
typedef id (*LengthIMP)(id, SEL, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
typedef id (*BytesIMP)(id, SEL, const void *, NSUInteger, NSUInteger) __attribute__((ns_returns_retained));
static TextureIMP newTexture;
static LengthIMP newBuffer;
static BytesIMP newBufferBytes;

// Keeps only the latest request in the diagnostics, so a crash shows what was being created.
static void Remember(MTLTextureDescriptor *d) {
    NSUserDefaults *u = NSUserDefaults.standardUserDefaults;
    @synchronized (u) {
        // Only the first of each kind: writing this down for every picture slowed windows that make many.
        static NSMutableSet<NSString *> *seen;
        if (!seen) seen = [NSMutableSet set];
        NSString *kind = [NSString stringWithFormat:@"%lu %lu %lu %lu %lu", (unsigned long)d.pixelFormat, (unsigned long)d.textureType,
                          (unsigned long)d.sampleCount, (unsigned long)d.storageMode, (unsigned long)d.usage];
        if ([seen containsObject:kind]) return;
        [seen addObject:kind];
        NSMutableArray *steps = [([u stringArrayForKey:@"steps"] ?: @[]) mutableCopy];
        if ([steps.lastObject hasPrefix:@"texture:"]) [steps removeLastObject];
        [steps addObject:[NSString stringWithFormat:@"texture: format %lu type %lu size %lux%lux%lu samples %lu mips %lu storage %lu usage %lu",
            (unsigned long)d.pixelFormat, (unsigned long)d.textureType, (unsigned long)d.width, (unsigned long)d.height,
            (unsigned long)d.depth, (unsigned long)d.sampleCount, (unsigned long)d.mipmapLevelCount,
            (unsigned long)d.storageMode, (unsigned long)d.usage]];
        [u setObject:steps forKey:@"steps"];
        [u synchronize];
    }
}

static NSUInteger Options(NSUInteger options) {
    return ((options >> 4) & 0xF) == Managed ? options & ~(NSUInteger)0xF0 : options;  // shared
}

__attribute__((ns_returns_retained)) static id SHNewTexture(id self, SEL cmd, MTLTextureDescriptor *original) {
    MTLTextureDescriptor *d = [original copy];
    if ((NSUInteger)d.storageMode == Managed)
        d.storageMode = d.sampleCount > 1 ? MTLStorageModePrivate : MTLStorageModeShared;
    if ((NSUInteger)d.pixelFormat == Depth24Stencil8) d.pixelFormat = (MTLPixelFormat)Depth32Stencil8;
    if ((NSUInteger)d.pixelFormat == X24Stencil8) d.pixelFormat = (MTLPixelFormat)X32Stencil8;
    Remember(d);
    return newTexture(self, cmd, d);
}
__attribute__((ns_returns_retained)) static id SHNewBuffer(id self, SEL cmd, NSUInteger length, NSUInteger options) {
    return newBuffer(self, cmd, length, Options(options));
}
__attribute__((ns_returns_retained)) static id SHNewBufferBytes(id self, SEL cmd, const void *bytes, NSUInteger length, NSUInteger options) {
    return newBufferBytes(self, cmd, bytes, length, Options(options));
}

static IMP Replace(Class c, SEL s, IMP with) {
    Method m = class_getInstanceMethod(c, s);
    if (!m) return NULL;
    IMP old = method_getImplementation(m);
    class_replaceMethod(c, s, with, method_getTypeEncoding(m));
    return old;
}

__attribute__((constructor)) static void TranslateMacStorage(void) {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    if (!device) return;
    Class c = object_getClass(device);
    newTexture = (TextureIMP)Replace(c, @selector(newTextureWithDescriptor:), (IMP)SHNewTexture);
    newBuffer = (LengthIMP)Replace(c, @selector(newBufferWithLength:options:), (IMP)SHNewBuffer);
    newBufferBytes = (BytesIMP)Replace(c, @selector(newBufferWithBytes:length:options:), (IMP)SHNewBufferBytes);

    // Copying managed memory back to the CPU is unnecessary with shared memory.
    id<MTLCommandBuffer> commands = [[device newCommandQueue] commandBuffer];
    id<MTLBlitCommandEncoder> blit = [commands blitCommandEncoder];
    IMP one = imp_implementationWithBlock(^(id me, id resource) {});
    IMP three = imp_implementationWithBlock(^(id me, id texture, NSUInteger slice, NSUInteger level) {});
    class_addMethod(object_getClass(blit), NSSelectorFromString(@"synchronizeResource:"), one, "v@:@");
    class_addMethod(object_getClass(blit), NSSelectorFromString(@"synchronizeTexture:slice:level:"), three, "v@:@QQ");
    [blit endEncoding];
}
