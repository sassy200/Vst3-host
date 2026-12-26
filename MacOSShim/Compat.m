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
