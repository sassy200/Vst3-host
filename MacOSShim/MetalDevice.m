// Mac-only Metal methods that Vital's renderer calls. Without them iOS throws "unrecognized selector".
#import "ShimBase.h"
#import <Metal/Metal.h>
#import <objc/runtime.h>

__attribute__((constructor)) static void AddMacMetalMethods(void) {
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) return;
        Class d = object_getClass(device);
        IMP no = imp_implementationWithBlock(^BOOL(id me) { return NO; });
        class_addMethod(d, NSSelectorFromString(@"isDepth24Stencil8PixelFormatSupported"), no, "B@:");
        class_addMethod(d, NSSelectorFromString(@"isRemovable"), no, "B@:");

        id<MTLCommandBuffer> buffer = [[device newCommandQueue] commandBuffer];
        id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
        if (blit)
            class_addMethod(object_getClass(blit), NSSelectorFromString(@"synchronizeTexture:slice:level:"),
                            imp_implementationWithBlock(^(id me, id texture, NSUInteger slice, NSUInteger level) {}),
                            "v@:@QQ");
        [blit endEncoding];
    }
}
