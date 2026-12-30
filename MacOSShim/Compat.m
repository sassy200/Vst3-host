// macOS system functions that iOS does not export. tools/plugins.py points plug-ins here.
#import "ShimBase.h"
#import <UIKit/UIKit.h>
#import <libkern/OSCacheControl.h>
#include <dlfcn.h>
#include <stdint.h>

SHIM_EXPORT void SHClearCache(void *start, void *end) __asm__("___clear_cache");
void SHClearCache(void *start, void *end) { sys_icache_invalidate(start, (size_t)((char *)end - (char *)start)); }

// The old dyld lookup API, answered with dlopen/dlsym.
SHIM_EXPORT const void *SHAddImage(const char *path, uint32_t options) __asm__("_NSAddImage");
const void *SHAddImage(const char *path, uint32_t options) { return dlopen(path, RTLD_LAZY); }

SHIM_EXPORT void *SHLookup(const void *image, const char *name, uint32_t options) __asm__("_NSLookupSymbolInImage");
void *SHLookup(const void *image, const char *name, uint32_t options) {
    return name && name[0] == '_' ? dlsym(RTLD_DEFAULT, name + 1) : NULL;
}

SHIM_EXPORT void *SHAddress(void *symbol) __asm__("_NSAddressOfSymbol");
void *SHAddress(void *symbol) { return symbol; }

SHIM_EXPORT bool SHDefined(const void *image, const char *name) __asm__("_NSIsSymbolNameDefinedInImage");
bool SHDefined(const void *image, const char *name) { return SHLookup(image, name, 0) != NULL; }

// Quartz events. Plug-ins release what they are given, so this has to be a real object.
SHIM_EXPORT CFTypeRef SHEventCreate(CFTypeRef source) __asm__("_CGEventCreate");
CFTypeRef SHEventCreate(CFTypeRef source) { return CFDataCreate(NULL, NULL, 0); }

SHIM_EXPORT CFTypeRef SHMouseEvent(CFTypeRef source, uint32_t type, CGPoint at, uint32_t button) __asm__("_CGEventCreateMouseEvent");
CFTypeRef SHMouseEvent(CFTypeRef source, uint32_t type, CGPoint at, uint32_t button) { return CFDataCreate(NULL, NULL, 0); }

SHIM_EXPORT CGPoint SHEventLocation(CFTypeRef event) __asm__("_CGEventGetLocation");
CGPoint SHEventLocation(CFTypeRef event) { return CGPointZero; }

SHIM_EXPORT CGRect SHDisplayBounds(uint32_t display) __asm__("_CGDisplayBounds");
CGRect SHDisplayBounds(uint32_t display) { return UIScreen.mainScreen.bounds; }

// The colours of the Mac's screen, which OTT draws with. Without them it had none and drew nothing: its
// window stayed black. Answered with sRGB's profile, which CoreGraphics makes a colour space from again.
SHIM_EXPORT CFTypeRef SHDisplayProfile(uint32_t display) __asm__("_ColorSyncProfileCreateWithDisplayID");
CFTypeRef SHDisplayProfile(uint32_t display) {
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CFDataRef profile = CGColorSpaceCopyICCData(srgb);
    CGColorSpaceRelease(srgb);
    return profile;
}

// What a Mac tells about its hardware: names and serial numbers, asked for to tell one computer from
// another. BYOD crashed as it loaded on getting nothing. Every answer is the same word here.
SHIM_EXPORT CFTypeRef SHRegistryValue(uint32_t entry, CFStringRef key, CFAllocatorRef allocator, uint32_t options)
    __asm__("_IORegistryEntryCreateCFProperty");
CFTypeRef SHRegistryValue(uint32_t entry, CFStringRef key, CFAllocatorRef allocator, uint32_t options) {
    NSLog(@"hardware value asked for: %@", (__bridge NSString *)key);
    return CFStringCreateWithCString(NULL, "iPad", kCFStringEncodingUTF8);
}

// Carbon folder lookup, as OTT uses it to find its settings file. The "FSRef" (80 bytes) only carries a mark,
// and every such folder is the same one inside the sandbox.
static const char FolderMark[] = "SHFolder";

SHIM_EXPORT int32_t SHFindFolder(int16_t volume, uint32_t type, uint8_t create, void *ref) __asm__("_FSFindFolder");
int32_t SHFindFolder(int16_t volume, uint32_t type, uint8_t create, void *ref) {
    memset(ref, 0, 80);
    memcpy(ref, FolderMark, sizeof FolderMark);
    return 0;
}

// Not the system's name: tools/plugins.py and Native/MachOPatcher.cpp point plug-ins here.
SHIM_EXPORT CFURLRef SHURLFromRef(CFAllocatorRef allocator, const void *ref) __asm__("_SHURLCreateFromFSRef");
CFURLRef SHURLFromRef(CFAllocatorRef allocator, const void *ref) {
    if (memcmp(ref, FolderMark, sizeof FolderMark)) {
        CFURLRef (*real)(CFAllocatorRef, const void *) = dlsym(RTLD_DEFAULT, "CFURLCreateFromFSRef");
        return real ? real(allocator, ref) : NULL;
    }
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *support = [files URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *folder = [support URLByAppendingPathComponent:@"Preferences" isDirectory:YES];
    [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
    return (CFURLRef)CFBridgingRetain(folder);
}

// A plug-in may look itself up by the identifier it has on a Mac (SPAN does, as it loads, and crashed
// on the empty answer). Here it is a framework under another identifier, which keeps the old one in
// Vst3OriginalID.
SHIM_EXPORT CFBundleRef SHBundleWithIdentifier(CFStringRef identifier) __asm__("_SHBundleGetBundleWithIdentifier");
CFBundleRef SHBundleWithIdentifier(CFStringRef identifier) {
    CFBundleRef found = CFBundleGetBundleWithIdentifier(identifier);
    if (found || !identifier) return found;
    static NSMutableDictionary<NSString *, id> *bundles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ bundles = [NSMutableDictionary dictionary]; });
    NSString *wanted = (__bridge NSString *)identifier;
    @synchronized (bundles) {
        if (bundles[wanted]) return (__bridge CFBundleRef)bundles[wanted];
        NSString *frameworks = NSBundle.mainBundle.privateFrameworksPath;
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:frameworks error:NULL]) {
            NSString *path = [frameworks stringByAppendingPathComponent:name];
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
            if (![info[@"Vst3OriginalID"] isEqual:wanted]) continue;
            CFBundleRef bundle = CFBundleCreate(NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:path isDirectory:YES]);
            if (bundle) bundles[wanted] = CFBridgingRelease(bundle);
            return bundle;
        }
    }
    NSLog(@"no bundle with identifier %@", wanted);
    return NULL;
}

SHIM_EXPORT CFURLRef SHBundleURL(CFBundleRef bundle) __asm__("_SHBundleCopyBundleURL");
CFURLRef SHBundleURL(CFBundleRef bundle) {
    if (bundle) return CFBundleCopyBundleURL(bundle);
    NSLog(@"asked for the folder of no bundle");  // A crash in the system's own version.
    return CFBundleCopyBundleURL(CFBundleGetMainBundle());
}

// Shrub unpacks its sound engine into a cache folder and loads it from there. iOS runs no code that was not
// signed with the app, so the build takes the engine out beforehand and ships it as SHRUBEngine.framework.
// Shrub's calls to dlopen are pointed here by the patcher.
SHIM_EXPORT void *SHOpen(const char *path, int mode) __asm__("_SHopen");
void *SHOpen(const char *path, int mode) {
    Dl_info shim;
    if (path && strstr(path, "/SHRUB-engine/") && dladdr((const void *)SHOpen, &shim) && shim.dli_fname) {
        NSString *frameworks = @(shim.dli_fname).stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        return dlopen([frameworks stringByAppendingPathComponent:@"SHRUBEngine.framework/SHRUBEngine"].fileSystemRepresentation, mode);
    }
    return dlopen(path, mode);
}
