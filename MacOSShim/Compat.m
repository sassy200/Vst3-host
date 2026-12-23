// macOS system functions that iOS does not export. tools/plugins.py points plug-ins here.
#import "ShimBase.h"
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
