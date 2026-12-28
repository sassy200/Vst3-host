#!/usr/bin/env python3
"""Test branch only: builds an IPA holding just MAutoPitch and the engine it needs, in place of the
downloaded one, so that the simulator test tries those."""
import hashlib, io, json, plistlib, re, shutil, subprocess, zipfile
from pathlib import Path
import zstandard
import plugins
from collect import OUT

URL = "https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip"
SHA1 = "3a5dc894411abd4c6e7b0658d5272a83874f8c53"
OLD = "/Library/Application Support/MeldaProduction/LIB/libMeldaProductionAudioPluginKernelV11.dylib"
NEW = "@rpath/VST_MeldaEngine.framework/VST_MeldaEngine"
DD = ".build/dd"

def sh(*a):
    print("+", *a, flush=True)
    r = subprocess.run(a, capture_output=True, text=True, timeout=1500)
    if r.returncode:
        print((r.stdout + r.stderr)[-12000:])
        raise SystemExit(f"{a[0]} failed")
    return r.stdout

def unpack(data):
    out = bytearray()
    while data[:4] == b"\x28\xb5\x2f\xfd":
        d = zstandard.ZstdDecompressor().decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out)

def bundle(name, binary, exe_name):
    path = OUT / "effects" / f"{name}.vst3"
    (path / "Contents/MacOS").mkdir(parents=True)
    exe = path / "Contents/MacOS" / exe_name
    exe.write_bytes(binary)
    with open(path / "Contents/Info.plist", "wb") as f:
        plistlib.dump({"CFBundleExecutable": exe_name, "CFBundleIdentifier": f"com.meldaproduction.{name}"}, f)
    return path, exe

def collect():
    sh("curl", "-fsSL", "--retry", "3", "-o", "/tmp/melda.zip", URL)
    with open("/tmp/melda.zip", "rb") as f:
        if hashlib.file_digest(f, "sha1").hexdigest() != SHA1:
            raise SystemExit("Melda's download changed")
    shutil.rmtree(OUT, ignore_errors=True)
    pack = zipfile.ZipFile("/tmp/melda.zip")
    def package(folder):
        name = next(n for n in pack.namelist() if n.startswith(f"PKG/BINEffectsMac/{folder}/") and n.endswith(".pkgm"))
        return unpack(pack.read(name))
    data, start, shell = package("bin"), 0, None
    while (end := data.find(b"PK\x05\x06", start)) >= 0:
        stop = end + 22 + int.from_bytes(data[end + 20:end + 22], "little")
        z = zipfile.ZipFile(io.BytesIO(data[start:stop]))
        start = stop
        if "Contents/MacOS/MAutoPitch.bin" in z.namelist():
            shell = z.read("Contents/MacOS/MAutoPitch.bin")
    plug, exe = bundle("MAutoPitch", shell, "MAutoPitch.bin")
    engine, engine_exe = bundle("MeldaEngine", package("binkernel"), "MeldaEngine")
    sh("install_name_tool", "-change", OLD, NEW, str(exe))
    sh("install_name_tool", "-id", NEW, str(engine_exe))
    return [("MAutoPitch", "MAutoPitch", plug, exe), ("MeldaEngine", "Melda engine (not a plug-in)", engine, engine_exe)]

def patch(items):
    sdk = sh("xcrun", "--sdk", "iphoneos", "--show-sdk-path").strip()
    work = plugins.WORK
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    tool = plugins.ROOT / "build/macho_patch"
    sh("xcrun", "--sdk", "macosx", "clang++", "-std=c++17", "Native/MachOPatcher.cpp", "tools/macho_patch_main.cpp", "-o", str(tool))
    have, stubs, manifest = plugins.handwritten(), set(), []
    for name, title, source, exe in items:
        new, flat = plugins.analyse(exe, sdk, have)
        # Names the Mac's C library has and the iPad's does not: listed all at once, not one crash at a time.
        listing = sh("xcrun", "nm", "-m", "-arch", "arm64", str(exe))
        lacking = {m[1] for m in re.finditer(r"\(undefined\) external (\S+) \(from libSystem\)", listing)
                   if m[1] not in plugins.system_symbols(sdk)}
        print(f"{name}: iOS's C library lacks:", *sorted(lacking))
        flat |= lacking & {"_syslog$DARWIN_EXTSN"}
        flatfile = work / f"{name}.flat"
        flatfile.write_text("\n".join(sorted(flat)))
        print(sh(str(tool), str(exe), str(work / name), str(flatfile)))
        print(f"{name}: {len(new)} stubs")
        stubs |= new
        manifest.append({"name": name, "kind": "effects", "source": str(source), "title": title})
    (work / "manifest.json").write_text(json.dumps(manifest))
    plugins.write_stubs(stubs)
    with open(plugins.ROOT / "MacOSShim/Generated.m", "a") as f:
        f.write('#include <stdarg.h>\n#include <syslog.h>\n'
                'SHIM_EXPORT void sh_syslog(int p, const char *m, ...) __asm__("_syslog$DARWIN_EXTSN");\n'
                'void sh_syslog(int p, const char *m, ...) { va_list a; va_start(a, m); vsyslog(p, m, a); va_end(a); }\n')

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
    for old in Path("ipa").glob("*.ipa"):
        old.unlink()
    Path("ipa").mkdir(exist_ok=True)
    sh("bash", "-c", "cd build/ipa && zip -qry ../../ipa/melda.ipa Payload")

patch(collect())
build()
print("Melda test IPA built")
