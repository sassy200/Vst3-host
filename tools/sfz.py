#!/usr/bin/env python3
"""Test branch only: an IPA holding sforzando, its ARIA engine, files and settings, in place of the
downloaded one, so that the simulator test tries those."""
import json, os, plistlib, re, shutil, subprocess
from pathlib import Path
import plugins
from collect import OUT

X = Path("/tmp/sfz/x")
DD = ".build/dd"

def sh(*a, **kw):
    print("+", *a, flush=True)
    r = subprocess.run(a, capture_output=True, text=True, timeout=1500, **kw)
    if r.returncode:
        print((r.stdout + r.stderr)[-12000:])
        raise SystemExit(f"{a[0]} failed")
    return r.stdout

def found(pattern):
    hits = sorted(X.glob(pattern))
    if not hits:
        raise SystemExit(f"nothing matches {pattern}")
    return hits[0]

def expand():
    sh("git", "lfs", "pull", "--include=plugins/MAC_sforzando*")
    shutil.rmtree(X.parent, ignore_errors=True)
    X.parent.mkdir(parents=True)
    dmg = next(Path("plugins").glob("MAC_sforzando*.dmg"))
    sh("hdiutil", "attach", "-nobrowse", "-readonly", "-mountpoint", "/tmp/sfz/mnt", str(dmg), input="y\n")
    sh("pkgutil", "--expand-full", str(next(Path("/tmp/sfz/mnt").glob("*.pkg"))), str(X))

# Name here, and the Mac bundle whose program it is.
def programs():
    aria = found("AriaMain.pkg/Payload/**/Aria.bundle")
    return [("sforzando", "sforzando", found("*VST3*/Payload/**/sforzando.vst3")),
            ("AriaEngine", "ARIA engine (not a plug-in)", aria),
            ("AriaPLAF", "ARIA PLAF (not a plug-in)", aria / "Contents/Resources/PLAF.bundle"),
            ("AriaSndfile", "ARIA libsndfile (not a plug-in)", aria / "Contents/Resources/libsndfile.bundle")]

def patch():
    sdk = sh("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    shutil.rmtree(OUT, ignore_errors=True)
    work = plugins.WORK
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    tool = plugins.ROOT / "build/macho_patch"
    sh("xcrun", "--sdk", "macosx", "clang++", "-std=c++17", "Native/MachOPatcher.cpp", "tools/macho_patch_main.cpp", "-o", str(tool))
    have, stubs, manifest = plugins.handwritten(), set(), []
    alert = "_CFUserNotificationDisplayAlert"
    for name, title, source in programs():
        exe = next((source / "Contents/MacOS").iterdir())
        copy = OUT / "effects" / f"{name}.vst3"
        shutil.copytree(source, copy, symlinks=True)
        with open(copy / "Contents/Info.plist", "rb") as f:
            info = plistlib.load(f)
        info["CFBundleExecutable"] = exe.name
        with open(copy / "Contents/Info.plist", "wb") as f:
            plistlib.dump(info, f)
        new, flat = plugins.analyse(copy / "Contents/MacOS" / exe.name, sdk, have)
        flat.add(alert)
        flatfile = work / f"{name}.flat"
        flatfile.write_text("\n".join(sorted(flat)))
        print(sh(str(tool), str(copy / "Contents/MacOS" / exe.name), str(work / name), str(flatfile)))
        print(f"{name}: stubs", *sorted(new))
        stubs |= new
        manifest.append({"name": name, "kind": "effects", "source": str(copy), "title": title})
    (work / "manifest.json").write_text(json.dumps(manifest))
    plugins.write_stubs(stubs - {alert})
    with open(plugins.ROOT / "MacOSShim/Generated.m", "a") as f:
        f.write(SETTINGS)

# What the installer's scripts write on a Mac, pointed inside the app; and error pop-ups go to the log.
SETTINGS = r'''
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>
SHIM_EXPORT int sh_alert(double t, unsigned long flags, void *icon, void *sound, void *loc, CFStringRef head, CFStringRef text,
                         void *b1, void *b2, void *b3, unsigned long *answer) __asm__("_CFUserNotificationDisplayAlert");
int sh_alert(double t, unsigned long flags, void *icon, void *sound, void *loc, CFStringRef head, CFStringRef text,
             void *b1, void *b2, void *b3, unsigned long *answer) {
    fprintf(stderr, "ALERT %s: %s\n", [(__bridge NSString *)head ?: @"" UTF8String], [(__bridge NSString *)text ?: @"" UTF8String]);
    if (answer) *answer = 0;
    return 0;
}
static void sh_put(NSString *domain, NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)domain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
}
__attribute__((constructor)) static void sh_sforzando_settings(void) {
    @autoreleasepool {
        Dl_info me;
        if (!dladdr((const void *)&sh_sforzando_settings, &me)) return;
        NSString *app = [[[@(me.dli_fname) stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        NSString *data = [app stringByAppendingPathComponent:@"SfzData"];
        if (![NSFileManager.defaultManager fileExistsAtPath:data]) return;
        NSString *aria = [data stringByAppendingPathComponent:@"Aria"], *sfz = [data stringByAppendingPathComponent:@"sforzando"];
        NSString *table = [data stringByAppendingPathComponent:@"TableWarp2"];
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *vendor = @"Plogue Art et Technologie, Inc";
        NSString *sfzDomain = [NSString stringWithFormat:@"com.%@.sforzando", vendor];
        NSString *tableDomain = [NSString stringWithFormat:@"com.%@.TableWarp2", vendor];
        sh_put(@"com.plogue.aria", @"base_dir", aria);
        sh_put(@"com.plogue.aria", @"path", [aria stringByAppendingPathComponent:@"Aria.bundle"]);
        sh_put(@"com.plogue.aria", @"Products", @{@"1014": @{@"product": @"sforzando", @"vendor": vendor},
                                                 @"3103": @{@"product": @"TableWarp2", @"vendor": vendor}});
        sh_put(sfzDomain, @"base_dir", sfz);
        sh_put(sfzDomain, @"sample_dir", [docs stringByAppendingPathComponent:@"sforzando"]);
        sh_put(sfzDomain, @"version", @"1982");
        sh_put(tableDomain, @"install_dir", table);
        sh_put(tableDomain, @"version", @"1905");
        sh_put(tableDomain, @"Banks", @{@"TableWarp2": @{@"bank_path": [table stringByAppendingPathComponent:@"TableWarp2.bank.xml"]}});
        fprintf(stderr, "sforzando settings point into %s\n", data.UTF8String);
    }
}
'''

def add_data(app):
    data = app / "SfzData"
    aria = data / "Aria/Aria.bundle"
    shutil.copytree(found("AriaMain.pkg/Payload/**/Aria.bundle"), aria, symlinks=True, ignore=shutil.ignore_patterns("_CodeSignature"))
    shutil.copytree(found("*Files*/Payload/**/sforzando"), data / "sforzando", symlinks=True)
    shutil.copytree(found("TableWarp2Bank*/Payload/**/TableWarp2"), data / "TableWarp2", symlinks=True)
    # Where each program sits on a Mac, a link to its patched copy in Frameworks.
    for name, inside in [("AriaEngine", ""), ("AriaPLAF", "Contents/Resources/PLAF.bundle"),
                         ("AriaSndfile", "Contents/Resources/libsndfile.bundle")]:
        exe = next((aria / inside / "Contents/MacOS").iterdir())
        target = app / f"Frameworks/VST_{name}.framework/VST_{name}"
        assert target.exists(), target
        exe.unlink()
        exe.symlink_to(os.path.relpath(target, exe.parent))

def build():
    sh("/tmp/xcodegen/bin/xcodegen", "generate")
    sh("xcodebuild", "-project", "Vst3Host.xcodeproj", "-scheme", "Vst3Host", "-configuration", "Release", "-sdk", "iphoneos",
       "-destination", "generic/platform=iOS", "-derivedDataPath", DD, "CODE_SIGNING_ALLOWED=NO", "build")
    payload = Path("build/ipa/Payload")
    shutil.rmtree(payload.parent, ignore_errors=True)
    payload.mkdir(parents=True)
    app = payload / "Vst3Host.app"
    shutil.copytree(f"{DD}/Build/Products/Release-iphoneos/Vst3Host.app", app, symlinks=True)
    plugins.embed(app)
    add_data(app)
    Path("ipa").mkdir(exist_ok=True)
    for old in Path("ipa").glob("*.ipa"):
        old.unlink()
    sh("bash", "-c", "cd build/ipa && zip -qry ../../ipa/sfz.ipa Payload")

expand()
patch()
build()
print("sforzando test IPA built")
