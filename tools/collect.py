#!/usr/bin/env python3
"""collect: unpack BundledPlugins/ installers and reference releases into build/collected/.
   smoke <binary>: run Vst3SmokeTest on each collected (unpatched, macOS) bundle."""
import json, os, plistlib, re, shutil, subprocess, sys, urllib.parse, urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "collected"
DOWNLOADS = ROOT / "build" / "downloads"
SUPPORT = ROOT / "build" / "support"
REFERENCE = [("asb2m10/dexed", "instruments"),
             ("jatinchowdhury18/AnalogTapeModel", "effects"),
             # None: the smoke test works out whether each one is an instrument or an effect.
             ("surge-synthesizer/releases-xt", None), ("surge-synthesizer/OB-Xf", "instruments"),
             ("TheWaveWarden/odin2", "instruments"), ("Chowdhury-DSP/BYOD", "effects"),
             ("Chowdhury-DSP/ChowMatrix", "effects"), ("jatinchowdhury18/KlonCentaur", "effects"),
             ("Chowdhury-DSP/ChowMultiTool", "effects"), ("jerryuhoo/Fire", "effects"),
             ("vvvar/PeakEater", "effects"),
             # tilr's plug-ins (AGPL-3.0).
             ("tiagolr/filtr", "effects"), ("tiagolr/gate12", "effects"), ("tiagolr/time12", "effects"),
             ("tiagolr/reevr", "effects"), ("tiagolr/qdelay", "effects"), ("tiagolr/sirial", "effects"),
             ("tiagolr/ripplerx", "instruments"),
             ("werman/noise-suppression-for-voice", "effects"), ("reales/OB-Xd", "instruments"),
             # Airwindows Consolidated (MIT) is published under a fixed tag, not as the latest release.
             ("baconpaul/airwin2rack", "effects", "DAWPlugin")]
# Free plug-ins fetched from the publisher's own download links.
DIRECT = [("https://www.tokyodawn.net/labs/Nova/2.2.3/TDR%20Nova.zip", "effects"),
          ("https://www.tokyodawn.net/labs/Kotelnikov/1.6.7/TDR%20Kotelnikov.zip", "effects"),
          ("https://www.tokyodawn.net/labs/SlickEQ/1.3.9/TDR%20VOS%20SlickEQ.zip", "effects"),
          ("https://tal-software.com/downloads/plugins/TAL-Reverb-4-installer_macos.zip", "effects"),
          ("https://tal-software.com/downloads/plugins/TAL-NoiseMaker-installer_macos.zip", "instruments"),
          ("https://tal-software.com/downloads/plugins/TAL-Chorus-LX-installer_macos.zip", "effects"),
          # Klanghelm sends a zip holding a disk image.
          ("https://klanghelm.com/free/IVGI2dl.php?id=3", "effects", "IVGI2.zip"),
          ("https://klanghelm.com/free/DC1A3dl.php?id=3", "effects", "DC1A3.zip"),
          # Lemus' TB-303 (AGPL-3.0). Its sequencer needs a ROM the person supplies.
          ("https://github.com/lemus-dev/lemus/releases/download/ro-mono-303-v0.5.0/ro-mono-303-0.5.0-mac.pkg", "instruments"),
          # Serum 2 is not listed: its download link is a sign-in page, not a file.
]
# 13x Audio's free effects. Their synth, ZGR, has no open download link.
DIRECT += [(f"https://13x.audio/api/download/{n}?os=macos", "effects", f"13x-{n}.zip")
           for n in ("aurora", "colony", "loft", "moi", "meltdown", "throwback", "heatwave-mb", "vocalette")]
# All of ZL Audio's plug-ins with a macOS build: (repository, release), None for the latest.
# The ones from ZLInflator on are retired by ZL but still downloadable.
ZL = [("ZLEqualizer", None), ("ZLCompressor", None), ("ZLSplitter", None), ("ZLLimiter", None),
      ("ZLSpectrumEqualizer", None), ("ZLEqualizer", "0.6.2"), ("ZLWarm", None), ("ZLInflator", None),
      ("ZLLMatch", None), ("ZLLMakeup", None), ("ZLEComp", None)]
INSTALLERS = (".dmg", ".pkg", ".zip")
found = []

def warn(msg):
    print(f"::warning::{msg}", flush=True)

def executable(bundle):
    macos = bundle / "Contents" / "MacOS"
    try:
        with open(bundle / "Contents" / "Info.plist", "rb") as f:
            exe = macos / plistlib.load(f)["CFBundleExecutable"]
        if exe.is_file():
            return exe
    except Exception:
        pass
    return next((p for p in sorted(macos.glob("*")) if p.is_file()), None)

def add(bundle, name, kind):
    if name == "Shrub Editor":  # Shrub's name from 2.90; saved projects and the manual know it by the old one
        name = "Shrub"
    key = re.sub(r"[^A-Za-z0-9]", "", name)
    if not executable(bundle):
        return warn(f"{name}: no Mach-O in Contents/MacOS, skipped")
    if any(p["key"] == key for p in found):
        return warn(f"{name}: duplicate name, second copy skipped")
    dest = OUT / (kind or "unsorted") / f"{name}.vst3"
    shutil.copytree(bundle, dest, symlinks=True)
    found.append({"key": key, "path": str(dest), "kind": kind})
    print(f"collected {name}.vst3", flush=True)

def payload_bundles(tree, kind):
    """pkg components whose install-location is the .vst3 itself leave a bare Payload/Contents."""
    for info in tree.rglob("PackageInfo"):
        location = ET.parse(info).getroot().get("install-location", "").rstrip("/")
        payload = info.parent / "Payload"
        if location.endswith(".vst3") and (payload / "Contents" / "MacOS").is_dir():
            add(payload, Path(location).stem, kind)

def walk(tree, kind, depth):
    for dirpath, dirs, files in os.walk(tree):
        here = Path(dirpath)
        for d in list(dirs):
            if d.endswith(".vst3"):
                add(here / d, d[:-5], kind)
            # An "Install ….app" carries its plug-ins inside itself.
            payload = here / d / "Contents" / "Resources" / "payload"
            if d.endswith(".app") and payload.is_dir():
                walk(payload, kind, depth)
                # VOCALETTE's installer also puts these in Application Support; ci/build.sh ships them.
                if (payload / "VOCALETTE.vst3").is_dir():
                    for extra in ("models", "dictionaries", "licences"):
                        if (payload / extra).is_dir():
                            shutil.copytree(payload / extra, SUPPORT / "13x Audio" / "VOCALETTE" / extra, dirs_exist_ok=True)
            if d.endswith((".vst3", ".vst", ".component", ".aaxplugin", ".app")) or d == "__MACOSX":
                dirs.remove(d)
        for f in files:
            p = here / f
            if f.lower().endswith(INSTALLERS) and p.is_file() and not p.is_symlink():
                unpack(p, kind, depth + 1)

def scratch(name, depth):
    path = Path(f"/tmp/{name}" + (f"_{depth}" if depth else ""))
    shutil.rmtree(path, ignore_errors=True)
    return path

def unpack(archive, kind, depth=0):
    if depth > 3:
        return
    ext = archive.suffix.lower()
    print(f"unpacking {archive.name}", flush=True)
    try:
        if ext == ".dmg":
            mount = scratch("vst3_dmg", depth)
            mount.mkdir()
            try:
                # "yes" answers licence prompts; PAGER=cat stops the licence opening in a pager.
                subprocess.run(["bash", "-c", 'yes | hdiutil attach -nobrowse -readonly -mountpoint "$1" "$2" >/dev/null',
                                "attach", str(mount), str(archive)], check=True, timeout=300, env={**os.environ, "PAGER": "cat"})
                walk(mount, kind, depth)
            finally:
                subprocess.run(["hdiutil", "detach", str(mount)]).returncode and \
                    subprocess.run(["hdiutil", "detach", "-force", str(mount)])
        elif ext == ".pkg":
            dest = scratch("vst3_pkg_expanded", depth)
            subprocess.run(["pkgutil", "--expand-full", str(archive), str(dest)], check=True, timeout=600)
            payload_bundles(dest, kind)
            walk(dest, kind, depth)
            # plugdata's fonts and library are one file that its installer drops into each plug-in afterwards.
            for data in dest.rglob("plugdata-resources.bin"):
                for p in found:
                    if Path(p["path"]).stem.startswith("plugdata"):
                        folder = Path(p["path"]) / "Contents/Resources/plugdata.lproj"
                        folder.mkdir(parents=True, exist_ok=True)
                        shutil.copy(data, folder / data.name)
        else:
            dest = scratch("vst3_zip_expanded", depth)
            subprocess.run(["unzip", "-q", "-o", str(archive), "-d", str(dest)], check=True, timeout=300)
            walk(dest, kind, depth)
    except Exception as e:
        warn(f"could not unpack {archive.name}: {e}")

def download(repo, tag=None):
    headers = {"Accept": "application/vnd.github+json"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {os.environ['GH_TOKEN']}"
    request = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases/{f'tags/{tag}' if tag else 'latest'}", headers=headers)
    release = json.load(urllib.request.urlopen(request, timeout=60))
    names = [a["name"] for a in release["assets"]]
    mac = [a for a in release["assets"]
           if re.search(r"mac|osx", a["name"], re.I) and a["name"].lower().endswith(INSTALLERS)]
    # A .pkg is a Mac installer whatever it is called (OB-Xd's says nothing about macOS).
    mac = mac or [a for a in release["assets"] if a["name"].lower().endswith(".pkg")]
    if not mac:
        raise RuntimeError(f"no macOS asset among {names}")
    asset = min(mac, key=lambda a: ("universal" not in a["name"].lower(), INSTALLERS[::-1].index(Path(a["name"]).suffix.lower())))
    print(f"{repo} {release['tag_name']}: {asset['name']}", flush=True)
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    dest = DOWNLOADS / asset["name"]
    with urllib.request.urlopen(asset["browser_download_url"], timeout=300) as r, open(dest, "wb") as f:
        shutil.copyfileobj(r, f)
    return dest

def fetch(url, name=None):
    DOWNLOADS.mkdir(parents=True, exist_ok=True)
    dest = DOWNLOADS / (name or url.rsplit("/", 1)[-1].replace("%20", " "))
    # Voxengo's site is often out of reach from the build machines, so SPAN's installer is kept from the
    # last build that got it (the workflow caches the folder).
    kept = ROOT / "build" / "keep" / dest.name if "voxengo.com" in url else None
    try:
        subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", str(dest), url], check=True, timeout=600)
    except subprocess.SubprocessError:
        if not (kept and kept.is_file()):
            raise
        warn(f"download failed for {url}: using the copy kept from an earlier build")
        shutil.copy(kept, dest)
    if kept:
        kept.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy(dest, kept)
    return dest

def release_of(repo, tag=None):
    headers = {"Accept": "application/vnd.github+json"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {os.environ['GH_TOKEN']}"
    where = f"tags/{tag}" if tag else "latest"
    request = urllib.request.Request(f"https://api.github.com/repos/{repo}/releases/{where}", headers=headers)
    return json.load(urllib.request.urlopen(request, timeout=60))

def zl(repo, tag):
    """ZL ships Apple Silicon and Intel apart. The iPad needs the first and the smoke test, on an
    Intel Mac, the second, so the two are joined into one universal binary."""
    global OUT, found
    release = release_of(f"ZL-Audio/{repo}", tag)
    images = {a["name"]: a["browser_download_url"] for a in release["assets"] if a["name"].endswith(".dmg")}
    arm = next((n for n in images if re.search(r"macOS-arm", n)), None)
    intel = next((n for n in images if re.search(r"macOS-x86", n)), None)
    if not arm:  # the older releases have a single image for both
        arm = next(iter(images), None)
    if not arm:
        raise RuntimeError("no macOS disk image")
    print(f"ZL-Audio/{repo} {release['tag_name']}: {arm}", flush=True)
    start = len(found)
    unpack(fetch(images[arm], arm), "effects")
    added = found[start:]
    if not intel or not added:
        return
    saved = OUT, found
    OUT, found = Path("/tmp/zl_intel"), []
    try:
        shutil.rmtree(OUT, ignore_errors=True)
        unpack(fetch(images[intel], intel), "effects")
        others = {p["key"]: executable(Path(p["path"])) for p in found}
    finally:
        OUT, found = saved
    for p in added:
        ours, theirs = executable(Path(p["path"])), others.get(p["key"])
        if theirs:
            subprocess.run(["lipo", "-create", str(ours), str(theirs), "-output", str(ours)], check=True)

def shrub():
    # Xfer's page lists the current installer in this file.
    site = "https://shrub.audio/plugin/"
    listing = json.loads(fetch(site + "releases.json", "shrub.json").read_text())
    name = listing["files"]["macOS"]["file"]
    unpack(fetch(site + urllib.parse.quote(name), Path(name).name), "instruments")

def st():
    """Stokarski's plug-ins (AGPL-3.0): the newest full bundle from the maker's releases."""
    headers = {"Accept": "application/vnd.github+json"}
    if os.environ.get("GH_TOKEN"):
        headers["Authorization"] = f"Bearer {os.environ['GH_TOKEN']}"
    url = "https://api.github.com/repos/davidstokarski/st-shell/releases?per_page=100"
    releases = json.load(urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=60))
    newest = max((r for r in releases if r["tag_name"].startswith("bundle-") and not r["draft"]),
                 key=lambda r: r["published_at"])
    unpack(download("davidstokarski/st-shell", newest["tag_name"]), None)

def collect():
    shutil.rmtree(OUT, ignore_errors=True)
    OUT.mkdir(parents=True)
    shutil.rmtree(SUPPORT, ignore_errors=True)
    bundled = ROOT / "BundledPlugins"
    # "mine" goes first, so the owner's copy of a plug-in replaces the one the build would fetch.
    for sub in ("mine", "", "instruments", "effects"):
        kind = sub if sub in ("instruments", "effects") else None  # None: the smoke test works it out
        for p in sorted((bundled / sub).glob("*")):
            if p.name.endswith(".vst3") and p.is_dir():
                add(p, p.stem, kind)
            # The copy of the ST plug-ins on this repository's release is older than the maker's: it is
            # only used (further down) if the newer one cannot be had.
            elif p.suffix.lower() in INSTALLERS and p.is_file() and not p.name.startswith("Storkarski"):
                # This licence does not allow handing the program on, and this app is downloadable by anyone.
                # SPAN and plugdata are left out until they work on an iPad.
                if "voxengo" in p.name.lower() or "plugdata" in p.name.lower():
                    continue
                if "bleass" in p.name.lower():
                    warn(f"{p.name}: left out, its licence does not allow sharing it")
                    continue
                unpack(p, kind)
    try:
        st()
    except Exception as e:
        warn(f"newest ST plug-ins unavailable, using the older copy: {e}")
        for p in bundled.glob("Storkarski*"):
            unpack(p, None)
    for repo, kind, *tag in REFERENCE:
        try:
            unpack(download(repo, *tag), kind)
        except Exception as e:
            warn(f"reference plug-in {repo} unavailable: {e}")
    for url, kind, *name in DIRECT:
        try:
            unpack(fetch(url, *name), kind)
        except Exception as e:
            warn(f"download failed for {url}: {e}")
    for repo, tag in ZL:
        try:
            zl(repo, tag)
        except Exception as e:
            warn(f"ZL plug-in {repo} {tag or ''} unavailable: {e}")
    try:
        shrub()
    except Exception as e:
        warn(f"Shrub unavailable: {e}")
    (OUT / "manifest.json").write_text(json.dumps(found, indent=1))
    print(f"{len(found)} VST3 bundle(s) collected")
    if not found:
        warn("no VST3 bundles collected; the IPA will contain none")

def shortened(text, keep=20):
    """A synth can list ten thousand parameters, which only clogs the log."""
    lines = text.splitlines()
    ids = [i for i, l in enumerate(lines) if l.lstrip().startswith("id=")]
    if len(ids) <= keep:
        return text
    drop = set(ids[keep:])
    lines[ids[keep]] = f"  ... and {len(drop)} more parameters"
    drop.discard(ids[keep])
    return "\n".join(l for i, l in enumerate(lines) if i not in drop)

def smoke(binary):
    plugins = json.loads((OUT / "manifest.json").read_text())
    rows = []
    for p in plugins:
        name = Path(p["path"]).stem
        print(f"::group::{name}", flush=True)
        try:
            r = subprocess.run([binary, str(executable(Path(p["path"]))), p["path"], p["kind"] or "auto"],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=180)
            text, code = r.stdout.decode(errors="replace"), r.returncode
        except subprocess.TimeoutExpired as e:
            text, code = (e.stdout or b"").decode(errors="replace"), "timeout"
        print(shortened(text))
        print("::endgroup::", flush=True)
        if not p["kind"]:
            m = re.search(r"^KIND (instruments|effects)$", text, re.M)
            p["kind"] = m.group(1) if m else "effects"
        result = {0: "PASS", 1: "LOAD FAILED", 2: "SILENT OR NON-FINITE OUTPUT", "timeout": "HUNG"}.get(code, f"CRASHED ({code})")
        rows.append(f"| {name} | {p['kind']} | {result} |")
        if code != 0:
            warn(f"smoke test {name}: {result} (see its log group)")
    (OUT / "manifest.json").write_text(json.dumps(plugins, indent=1))
    table = "\n".join(["| Plug-in | Kind | Smoke test (macOS) |", "|---|---|---|"] + rows)
    print(table)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(table + "\n")

if __name__ == "__main__":
    collect() if sys.argv[1] == "collect" else smoke(sys.argv[2])
