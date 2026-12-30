// macOS system functions that iOS does not export. tools/plugins.py points plug-ins here.
#import "ShimBase.h"
#import <UIKit/UIKit.h>
#import <libkern/OSCacheControl.h>
#include <dlfcn.h>
#include <stdint.h>
#include <fcntl.h>
#include <objc/runtime.h>
#include <stdarg.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/time.h>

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

// Shrub unpacks into /Library/Caches, and Vital keeps its list of folders in /Library/Application Support. A Mac
// allows that; an iPad refuses, so nothing was saved. Plug-ins' file calls come here and those paths move into
// the app's own Library. Other paths pass through untouched.
// (The simulator runs on a Mac, where the original paths work, so it cannot show this fault.)
static const char *SHPath(const char *path, char *moved) {
    static const char *roots[] = {"/Library/Caches", "/Library/Application Support", "/Library/Preferences", "/Library/Audio"};
    for (int i = 0; path && i < 4; i++)
        if (!strncmp(path, roots[i], strlen(roots[i]))) {
            snprintf(moved, PATH_MAX, "%s%s", NSHomeDirectory().fileSystemRepresentation, path);
            return moved;
        }
    return path;
}
// Folders are listed through NSFileManager rather than those calls, so the two listing methods are moved too.
static NSString *MovedPath(NSString *path) {
    char moved[PATH_MAX];
    const char *from = path.fileSystemRepresentation, *to = from ? SHPath(from, moved) : NULL;
    return to && to != from ? @(to) : path;
}
__attribute__((constructor)) static void MoveListings(void) {
    Method method = class_getInstanceMethod(NSFileManager.class, @selector(enumeratorAtPath:));
    IMP walk = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^id(id manager, NSString *path) {
        return ((id (*)(id, SEL, id))walk)(manager, @selector(enumeratorAtPath:), MovedPath(path));
    }));
    method = class_getInstanceMethod(NSFileManager.class, @selector(contentsOfDirectoryAtPath:error:));
    IMP list = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^id(id manager, NSString *path, NSError **error) {
        return ((id (*)(id, SEL, id, NSError **))list)(manager, @selector(contentsOfDirectoryAtPath:error:), MovedPath(path), error);
    }));
}
#define MOVED(path) char path##Moved[PATH_MAX]; path = SHPath(path, path##Moved)

SHIM_EXPORT int SHMkdir(const char *path, mode_t mode) __asm__("_SHmkd");
int SHMkdir(const char *path, mode_t mode) { MOVED(path); return mkdir(path, mode); }
SHIM_EXPORT int SHAccess(const char *path, int mode) __asm__("_SHaces");
int SHAccess(const char *path, int mode) { MOVED(path); return access(path, mode); }
SHIM_EXPORT int SHChmod(const char *path, mode_t mode) __asm__("_SHchm");
int SHChmod(const char *path, mode_t mode) { MOVED(path); return chmod(path, mode); }
SHIM_EXPORT FILE *SHFopen(const char *path, const char *mode) __asm__("_SHfop");
FILE *SHFopen(const char *path, const char *mode) { MOVED(path); return fopen(path, mode); }
SHIM_EXPORT int SHOpenFile(const char *path, int flags, ...) __asm__("_SHop");
int SHOpenFile(const char *path, int flags, ...) {
    int mode = 0;
    if (flags & O_CREAT) { va_list more; va_start(more, flags); mode = va_arg(more, int); va_end(more); }
    MOVED(path);
    return open(path, flags, mode);
}
SHIM_EXPORT int SHRemove(const char *path) __asm__("_SHremv");
int SHRemove(const char *path) { MOVED(path); return remove(path); }
SHIM_EXPORT int SHRename(const char *from, const char *to) __asm__("_SHrenm");
int SHRename(const char *from, const char *to) { MOVED(from); MOVED(to); return rename(from, to); }
SHIM_EXPORT int SHRmdir(const char *path) __asm__("_SHrmd");
int SHRmdir(const char *path) { MOVED(path); return rmdir(path); }
SHIM_EXPORT int SHStat(const char *path, struct stat *out) __asm__("_SHst");
int SHStat(const char *path, struct stat *out) { MOVED(path); return stat(path, out); }
SHIM_EXPORT int SHStatfs(const char *path, struct statfs *out) __asm__("_SHstfs");
int SHStatfs(const char *path, struct statfs *out) { MOVED(path); return statfs(path, out); }
SHIM_EXPORT int SHUnlink(const char *path) __asm__("_SHunlk");
int SHUnlink(const char *path) { MOVED(path); return unlink(path); }
SHIM_EXPORT int SHUtimes(const char *path, const struct timeval *times) __asm__("_SHutim");
int SHUtimes(const char *path, const struct timeval *times) { MOVED(path); return utimes(path, times); }
