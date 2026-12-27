#!/usr/bin/env python3
"""simtest.py <App.app for the simulator> <App.app from the IPA>: on a simulated iPad, load every
plug-in in the IPA, play it, open its window and photograph it. Writes build/ipadtest/.

It finds plug-ins that crash, fail to load or show no window. It cannot show how touch feels, how
much memory a real iPad allows, or how a DAW behaves."""
import json, os, plistlib, shutil, subprocess, sys, time
from pathlib import Path

APP, IPA = Path(sys.argv[1]), Path(sys.argv[2])
OUT = Path("build/ipadtest")
ID = "com.sassy200.vst3host"
REPORTS = Path.home() / "Library/Logs/DiagnosticReports"

def run(*args, **kw):
    return subprocess.run(args, check=True, capture_output=True, text=True, **kw).stdout

def move_to_simulator():
    """The plug-ins are the very binaries in the IPA, relabelled from iPad to iPad simulator."""
    for extra in ("SurgeData", "SupportData"):
        if (IPA / extra).is_dir():
            shutil.copytree(IPA / extra, APP / extra, dirs_exist_ok=True)
    plugins = []
    for fw in sorted((IPA / "Frameworks").glob("VST_*.framework")):
        dest = APP / "Frameworks" / fw.name
        shutil.copytree(fw, dest, dirs_exist_ok=True, ignore=shutil.ignore_patterns("_CodeSignature"))
        exe = dest / fw.stem
        run("xcrun", "vtool", "-set-build-version", "iossim", "16.0", "26.0", "-replace", "-output", str(exe), str(exe))
        run("codesign", "-f", "-s", "-", str(dest))
        with open(dest / "Info.plist", "rb") as f:
            plugins.append((fw.stem, plistlib.load(f).get("Vst3Name", fw.stem)))
    run("codesign", "-f", "-s", "-", str(APP / "Frameworks/MacOSShim.framework"))
    run("codesign", "-f", "-s", "-", str(APP))
    return plugins

def boot():
    devices = json.loads(run("xcrun", "simctl", "list", "-j", "devices", "available"))["devices"]
    pads = [(runtime, d) for runtime, ds in devices.items() if "iOS" in runtime for d in ds if "iPad" in d["name"]]
    runtime, device = sorted(pads, key=lambda p: ("Pro" not in p[1]["name"], p[0]))[0]
    print(f"Simulated device: {device['name']}, {runtime.rsplit('.', 1)[-1]}", flush=True)
    subprocess.run(["xcrun", "simctl", "boot", device["udid"]], capture_output=True)
    run("xcrun", "simctl", "bootstatus", device["udid"], "-b", timeout=600)
    return device["udid"]

def crash_report(since):
    """The top of the crashing thread, from the report macOS writes for a simulated app."""
    for _ in range(20):
        new = [p for p in REPORTS.glob("Vst3Host*.ips") if p.stat().st_mtime >= since]
        if new:
            try:
                text = max(new, key=lambda p: p.stat().st_mtime).read_text()
                body = json.loads(text.split("\n", 1)[1])
                thread = body["threads"][body.get("faultingThread", 0)]
                images = body["usedImages"]
                frames = [f"{images[f['imageIndex']].get('name', '?')} {f.get('symbol', hex(f['imageOffset']))}"
                          for f in thread["frames"][:14]]
                reason = body.get("exception", {}).get("signal", "")
                last = " ".join(f"{x.get('symbol', '?')}" for x in body.get("lastExceptionBacktrace", [])[:0])
                asi = " ".join(s for v in body.get("asi", {}).values() for s in v)
                return f"{reason} {asi} {last}\n  " + "\n  ".join(frames)
            except (ValueError, KeyError, IndexError) as e:
                return f"unreadable crash report: {e}"
        time.sleep(0.5)
    return "no crash report"

def test(udid, name):
    started = time.time()
    env = dict(os.environ, SIMCTL_CHILD_SELFTEST=name)
    try:
        r = subprocess.run(["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", udid, ID],
                           env=env, capture_output=True, timeout=120)
        console, hung = (r.stdout + r.stderr).decode(errors="replace"), False
    except subprocess.TimeoutExpired as e:
        console, hung = (e.stdout or b"").decode(errors="replace"), True
        subprocess.run(["xcrun", "simctl", "terminate", udid, ID], capture_output=True)
    data = Path(run("xcrun", "simctl", "get_app_container", udid, ID, "data").strip())
    result = data / "Documents/selftest" / f"{name}.txt"
    notes = {}
    for line in result.read_text().splitlines() if result.exists() else []:
        key, _, value = line.partition("\t")
        notes[key] = value
    picture = result.with_suffix(".jpg")
    if picture.exists():
        shutil.copy(picture, OUT / picture.name)
    detail = ""
    if "result" not in notes:
        status = f"{'HUNG' if hung else 'CRASHED'} while {notes.get('step', 'starting')}"
        detail = crash_report(started) if not hung else ""
        exceptions = [l for l in console.splitlines() if "exception" in l.lower() or "dyld" in l]
        detail += "\n" + "\n".join(exceptions[:8])
    elif notes["result"] != "FINISHED":
        status, detail = notes["result"], notes.get("diagnostics", "")[-1500:]
    else:
        window = notes.get("window1", "none")
        if window == "none":
            status = "NO WINDOW"
        elif int(window.split()[-1]) <= 2:
            status = "BLANK WINDOW"
        elif notes.get("window2", "none") == "none":
            status = "NO WINDOW the second time"
        else:
            status = "OK"
        if name != "" and float(notes.get("peak", 0)) <= 0:
            status += ", silent"
        diagnostics = notes.get("diagnostics", "")
        now = diagnostics[diagnostics.rfind("NOW"):]
        if "exception" in now:
            detail = now[now.find("exception") - 10:][:600]
    log = OUT / f"{name}.log"
    log.write_text("\n".join(f"{k}\t{v}" for k, v in notes.items()) + "\n\nCONSOLE\n" + console[-20000:])
    return status, detail.strip()

def main():
    OUT.mkdir(parents=True, exist_ok=True)
    plugins = move_to_simulator()
    only = os.environ.get("ONLY")
    if only:
        plugins = [p for p in plugins if p[1] in only.split(",")]
    udid = boot()
    run("xcrun", "simctl", "install", udid, str(APP))
    rows = []
    for name, title in sorted(plugins, key=lambda p: p[1].lower()):
        status, detail = test(udid, name)
        print(f"{title}: {status}", flush=True)
        if detail:
            print(f"::group::{title} details\n{detail}\n::endgroup::", flush=True)
        rows.append(f"| {title} | {status} |")
    table = "\n".join(["| Plug-in | Simulated iPad |", "|---|---|"] + rows)
    print(table)
    (OUT / "results.md").write_text(table + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(table + "\n")

main()
