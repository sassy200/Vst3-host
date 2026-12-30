#!/usr/bin/env python3
"""prepare: patch the bundles listed by collect.py and generate shim stubs.
   embed <App.app>: add the patched binaries to Frameworks/ so sideloaders sign them."""
import json, plistlib, re, shutil, subprocess, sys
from pathlib import Path
from collect import OUT, executable, warn

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / "build" / "plugins"
SHIMMED = {"AppKit", "Cocoa", "Carbon", "OpenGL", "ApplicationServices", "IOKit", "DiscRecording"}
# Missing from iOS system libraries; implemented in MacOSShim/Compat.m.
COMPAT = {"___clear_cache", "_NSAddImage", "_NSLookupSymbolInImage", "_NSAddressOfSymbol", "_NSIsSymbolNameDefinedInImage"}
# Implemented in MacOSShim/DisplayLink.m.
COMPAT |= {"_CVDisplayLink" + n for n in (
    "CreateWithCGDisplay", "CreateWithActiveCGDisplays", "SetOutputCallback", "SetCurrentCGDisplay", "GetCurrentCGDisplay",
    "Start", "Stop", "IsRunning", "Retain", "Release", "GetNominalOutputVideoRefreshPeriod", "GetActualOutputVideoRefreshPeriod")}
# Carbon timers, which some plug-ins redraw from: implemented in MacOSShim/Timers.m.
COMPAT |= {"_GetMainEventLoop", "_InstallEventLoopTimer", "_RemoveEventLoopTimer"}
# Quartz events and Carbon folders, where an empty stub makes a plug-in release a null object and crash:
# implemented in MacOSShim/Compat.m. _CFURLCreateFromFSRef is renamed by the patcher to reach the shim.
COMPAT |= {"_CGEventCreate", "_CGEventCreateMouseEvent", "_CGEventGetLocation", "_CGDisplayBounds",
           "_FSFindFolder", "_CFURLCreateFromFSRef", "_CFBundleGetBundleWithIdentifier", "_CFBundleCopyBundleURL"}
COMPAT |= {"_ColorSyncProfileCreateWithDisplayID"}
# Stand-ins written by hand for names that stay bound to the shim itself, so no empty stub is made. (Not in
# COMPAT: that would look them up everywhere, and iOS's own IOKit would answer first.)
HANDWRITTEN = {"_IORegistryEntryCreateCFProperty"}
# AppKit classes that UIKit also defines: stubbing them would be a duplicate definition.
UIKIT_CLASSES = {"NSShadow", "NSParagraphStyle", "NSMutableParagraphStyle", "NSStringDrawingContext", "NSTextAttachment",
                 "NSLayoutManager", "NSTextContainer", "NSTextStorage", "NSTextTab", "NSLayoutConstraint",
                 "NSLayoutAnchor", "NSLayoutXAxisAnchor", "NSLayoutYAxisAnchor", "NSLayoutDimension", "NSDataAsset"}

def run(*a):
    r = subprocess.run(a, capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(f"{Path(a[0]).name} failed: {r.stderr.strip()}")
    return r.stdout

def handwritten():
    text = (ROOT / "MacOSShim" / "Shim.m").read_text()
    classes = re.findall(r"@implementation (\w+)", text)
    names = {p + n for n in classes for p in ("_OBJC_CLASS_$_", "_OBJC_METACLASS_$_")}
    return names | {"_NSApp"} | {"_" + n for n in re.findall(r"^SHIM [^(\n]*?(\w+)\([^)\n]*\)", text, re.M)}

def tbd_tokens(sdk, lib, cache={}):
    if lib not in cache:
        p = Path(sdk) / "System/Library/Frameworks" / f"{lib}.framework" / f"{lib}.tbd"
        cache[lib] = set(re.findall(r"[A-Za-z0-9_$]+", p.read_text())) if p.exists() else None
    return cache[lib]

def system_symbols(sdk, cache={}):
    """What iOS's own C library exports. A Mac binary can import these through a framework we
    replace (ApplicationServices, say), and an empty stub would then take the real function's place."""
    if sdk not in cache:
        lib = Path(sdk) / "usr/lib"
        cache[sdk] = {t for p in [*lib.glob("libSystem*.tbd"), *lib.glob("system/*.tbd")]
                      for t in re.findall(r"[A-Za-z0-9_$]+", p.read_text())}
        missing = {"_exp2", "_log2", "_modff"} - cache[sdk]
        if missing:
            raise SystemExit(f"cannot read the iOS C library's exports, missing {sorted(missing)}")
    return cache[sdk]

def analyse(exe, sdk, have):
    stubs, flat = set(), set()
    for line in run("xcrun", "otool", "-arch", "arm64", "-L", str(exe)).splitlines()[1:]:
        path = line.split(" (")[0].strip()
        if not path.startswith(("/System/", "/usr/lib/")) or path.endswith(", weak"):
            continue
        short = re.sub(r"/Versions/[^/]+", "", path)
        if Path(short).name in SHIMMED | {"AudioUnit"}:
            continue
        if not any(Path(sdk + short + ext).exists() for ext in ("", ".tbd")) and not Path(sdk + short).with_suffix(".tbd").exists():
            warn(f"{exe.name}: needs {path}, which iOS does not have")
    for line in run("xcrun", "nm", "-m", "-arch", "arm64", str(exe)).splitlines():
        m = re.search(r"\(undefined\).*?external (\S+) \(from (\w+)\)", line)
        if not m:
            continue
        sym, lib = m.groups()
        if sym in COMPAT:
            flat.add(sym)
            continue
        if lib != "libSystem" and sym in system_symbols(sdk) and (
                lib in SHIMMED | {"AudioUnit"} or sym not in (tbd_tokens(sdk, lib) or set())):
            print(f"system {sym} imported via {lib}", flush=True)
            flat.add(sym)
            continue
        if lib == "AudioUnit":
            flat.add(sym)
            if sym not in (tbd_tokens(sdk, "AudioToolbox") or set()) and sym not in have:
                stubs.add(sym)
            continue
        short = sym.split("_$_")[-1].split(".")[0]
        if lib in SHIMMED:
            if short in UIKIT_CLASSES or re.match(r"_NS\w+AttributeName$", sym):
                flat.add(sym)
            elif sym not in have:
                stubs.add(sym)
            continue
        tokens = tbd_tokens(sdk, lib)
        if tokens is not None and sym not in tokens and short not in tokens:
            flat.add(sym)
            if sym not in have:
                stubs.add(sym)
    return stubs, flat

def embedded_engine(exe):
    """The arm64 library that `exe` carries inside itself, as a universal file packed among its data."""
    code = exe.read_bytes()
    at = code.find(b"\xca\xfe\xba\xbe", 1)
    while at >= 0:
        count = int.from_bytes(code[at + 4:at + 8], "big")
        for i in range(count if 0 < count < 5 else 0):
            cpu, _, offset, size = (int.from_bytes(code[at + 8 + 20 * i + n:at + 12 + 20 * i + n], "big") for n in (0, 4, 8, 12))
            part = code[at + offset:at + offset + size]
            if cpu == 0x0100000C and part[:4] == b"\xcf\xfa\xed\xfe" and int.from_bytes(part[12:16], "little") in (6, 8):
                return part
        at = code.find(b"\xca\xfe\xba\xbe", at + 1)
    return None

def prepare():
    sdk = run("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    shutil.rmtree(WORK, ignore_errors=True)
    WORK.mkdir(parents=True)
    tool = ROOT / "build" / "macho_patch"
    run("xcrun", "--sdk", "macosx", "clang++", "-std=c++17", str(ROOT / "Native/MachOPatcher.cpp"),
        str(ROOT / "tools/macho_patch_main.cpp"), "-o", str(tool))
    have, stubs, manifest = handwritten() | HANDWRITTEN, set(), []
    for p in json.loads((OUT / "manifest.json").read_text()):
        bundle, name = Path(p["path"]), p["key"]
        try:
            exe = executable(bundle)
            new, flat = analyse(exe, sdk, have)
            if name == "Shrub":
                if engine := embedded_engine(exe):
                    (WORK / "engine.mac").write_bytes(engine)
                    more, lookups = analyse(WORK / "engine.mac", sdk, have)
                    (WORK / "engine.flat").write_text("\n".join(sorted(lookups)))
                    run(str(tool), str(WORK / "engine.mac"), str(WORK / "SHRUBEngine"), str(WORK / "engine.flat"))
                    new |= more
                    flat.add("_dlopen")
                    print(f"Shrub: took out its engine, {len(engine)} bytes")
                else:
                    warn("Shrub: its engine was not found inside it, so it will make no sound")
            # Plug-ins built with JUCE save settings, presets and caches under /Library here (their "~" comes out
            # empty), which iOS refuses. Their file calls go to Compat.m, which moves those paths into the app.
            flat |= {"_mkdir", "_access", "_chmod", "_fopen", "_open", "_remove", "_rename",
                     "_rmdir", "_stat", "_statfs", "_unlink", "_utimes"}
            flatfile = WORK / f"{name}.flat"
            flatfile.write_text("\n".join(sorted(flat)))
            if said := run(str(tool), str(exe), str(WORK / name), str(flatfile)).strip():
                print(f"{name}: {said}")
        except Exception as e:
            warn(f"{name}: not patched, left out of the IPA: {e}")
            continue
        stubs |= new
        manifest.append({"name": name, "kind": p["kind"] or "effects", "source": str(bundle), "title": bundle.stem})
        print(f"::group::{name}: patched ({len(new)} no-op stubs, {len(flat)} flat lookups)")
        print("\n".join([f"stub {s}" for s in sorted(new)] + [f"flat {s}" for s in sorted(flat)]))
        print("::endgroup::")
    (WORK / "manifest.json").write_text(json.dumps(manifest))
    write_stubs(stubs)

# Names that are constants (strings) rather than functions. A function standing where a plug-in
# expects a string crashes it: it put one into a dictionary while loading Mac mouse pointers.
DATA = re.compile(r"_(k[A-Z]|NSImageHint|NS(?!AccessibilityPost)\w*"
                  r"(Name|Key|Notification|Type|Mode|Role|Subrole|Attribute|Pboard|ColorSpace|Resolution|Aqua)$)")

def write_stubs(stubs):
    out, classes, n = ['#import "ShimBase.h"', "// Generated by tools/plugins.py"], set(), 0
    for s in sorted(stubs):
        m = re.match(r"_OBJC_(?:META)?CLASS_\$_(\w+)$", s)
        if m:
            classes.add(m.group(1))
        elif re.match(r"_[A-Za-z0-9_]+$", s):
            n += 1
            if DATA.match(s):
                out.append(f'SHIM_EXPORT CFStringRef const d{n} __asm__("{s}");\nCFStringRef const d{n} = CFSTR("{s[1:]}");')
            else:
                out.append(f'SHIM_EXPORT long f{n}(void) __asm__("{s}");\nlong f{n}(void) {{ return 0; }}')
    for c in sorted(classes):
        out.append(f"SHIM_EXPORT\n@interface {c} : SHStub\n@end\n@implementation {c}\n@end")
    (ROOT / "MacOSShim/Generated.m").write_text("\n".join(out) + "\n")

def point_plugdata_at_data(exe, framework):
    """The Mac build reads <binary>/../../Resources/plugdata.lproj/plugdata-resources.bin, which from a framework is a
    folder that is not there: no fonts, and it crashed as it loaded. The path is rewritten in the binary to the
    file beside it. The new one is no longer than the old, so nothing else in the binary moves."""
    old = b"Resources/plugdata.lproj/plugdata-resources.bin"
    new = f"{framework}/plugdata-resources.bin".encode()
    code = exe.read_bytes()
    assert len(new) <= len(old)
    if old + b"\0" not in code:
        warn(f"{exe.name}: could not point it at its data file")
        return
    exe.write_bytes(code.replace(old + b"\0", new.ljust(len(old) + 1, b"\0")))

def embed(app):
    if (engine := WORK / "SHRUBEngine").exists():
        fw = Path(app) / "Frameworks/SHRUBEngine.framework"
        fw.mkdir(parents=True, exist_ok=True)
        shutil.copy(engine, fw / "SHRUBEngine")
        with open(fw / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleExecutable": "SHRUBEngine", "CFBundleIdentifier": "com.sassy200.vst3host.shrubengine",
                           "CFBundlePackageType": "FMWK", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                           "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}, f)
    for p in json.loads((WORK / "manifest.json").read_text()):
        name = p["name"]
        fw = Path(app) / "Frameworks" / f"VST_{name}.framework"
        fw.mkdir(parents=True, exist_ok=True)
        shutil.copy(WORK / name, fw / f"VST_{name}")
        res = Path(p["source"]) / "Contents/Resources"
        if res.exists():
            # Never "Resources": iOS would then look for Info.plist inside it and refuse to install.
            shutil.copytree(res, fw / "PluginResources", dirs_exist_ok=True)
            # sfizz's window looks for its theme, fonts and pictures beside its binary, where a Mac has Resources.
            if name == "sfizz":
                shutil.copytree(res, fw, dirs_exist_ok=True, ignore=shutil.ignore_patterns("Info.plist"))
            # plugdata also looks for its data file beside its binary, as its LV2 build is installed.
            if (data := fw / "PluginResources/plugdata.lproj/plugdata-resources.bin").exists():
                data.rename(fw / data.name)
                point_plugdata_at_data(fw / f"VST_{name}", fw.name)
        with open(Path(p["source"]) / "Contents/Info.plist", "rb") as f:
            original = plistlib.load(f).get("CFBundleIdentifier", "")
        with open(fw / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleExecutable": f"VST_{name}", "CFBundleIdentifier": f"com.sassy200.vst3host.p.{name}",
                           "CFBundlePackageType": "FMWK", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                           "CFBundleSupportedPlatforms": ["iPhoneOS"],
                           "MinimumOSVersion": "16.0", "Vst3Kind": p["kind"], "Vst3Name": p["title"],
                           "Vst3Maker": maker(p["title"]), "Vst3OriginalID": original}, f)

# How the picker groups plug-ins, told by name.
MAKERS = [("ZL ", "ZL Audio"), ("ro-mono", "Lemus"), ("sfizz", "SFZTools"), ("ST ", "Stokarski"), ("Valhalla", "Valhalla DSP"), ("TDR ", "Tokyo Dawn"), ("SPAN", "Voxengo"),
          ("TAL-", "TAL Software"), ("IVGI", "Klanghelm"), ("DC1A", "Klanghelm"),
          ("OTT", "Xfer Records"), ("Shrub", "Xfer Records"), ("13x ", "13x Audio"), ("Colony", "13x Audio"),
          ("LOFT", "13x Audio"), ("MELTDOWN", "13x Audio"), ("THROWBACK", "13x Audio"), ("VOCALETTE", "13x Audio"),
          ("Chow", "Chowdhury DSP"), ("CHOW", "Chowdhury DSP"), ("BYOD", "Chowdhury DSP"), ("Surge", "Surge Synth Team"),
          ("OB-Xf", "Surge Synth Team"), ("Dexed", "Digital Suburban"), ("Odin", "The Wave Warden"),
          ("Vital", "Vital Audio"), ("RipplerX", "tilr"), ("OB-Xd", "discoDSP"), ("plugdata", "plugdata"),
          ("Airwindows", "Airwindows"), ("rnnoise", "werman"),
          *((n, "tilr") for n in ("FILT", "Filt", "GATE", "Gate", "TIME", "Time", "REEV", "Reev", "Rippler",
                                  "QDelay", "QDELAY", "Sirial", "SIRIAL")), ("Fire", "Wings"), ("peakeater", "vvvar")]

def maker(title):
    return next((who for start, who in MAKERS if title.startswith(start)), "Other")

if __name__ == "__main__":
    prepare() if sys.argv[1] == "prepare" else embed(sys.argv[2])
