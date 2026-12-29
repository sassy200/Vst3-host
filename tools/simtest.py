#!/usr/bin/env python3
"""simtest.py <App.app for the simulator> <App.app from the IPA>: on a simulated iPad, load every
plug-in in the IPA, play it, open its window and photograph it. Writes build/ipadtest/.

It finds plug-ins that crash, fail to load or show no window. It cannot show how touch feels, how
much memory a real iPad allows, or how a DAW behaves."""
import base64, json, os, plistlib, re, shutil, signal, subprocess, sys, tempfile, time
from pathlib import Path

APP, IPA = Path(sys.argv[1]), Path(sys.argv[2])
OUT = Path("build/ipadtest")
ID = "com.sassy200.vst3host"
REPORTS = Path.home() / "Library/Logs/DiagnosticReports"

def run(*args, **kw):
    kw.setdefault("timeout", 600)  # Nothing may wait for ever.
    return subprocess.run(args, check=True, capture_output=True, text=True, **kw).stdout

def move_to_simulator():
    """The plug-ins, and the AppKit stand-in they are bound to, are the very binaries in the IPA,
    relabelled from iPad to iPad simulator. (The stand-in built along with the simulator app lacks
    what the real build generates for it.)"""
    for extra in ("SurgeData", "SupportData"):
        if (IPA / extra).is_dir():
            shutil.copytree(IPA / extra, APP / extra, dirs_exist_ok=True)
    plugins = []
    shim = [] if os.environ.get("SHIM") == "source" else [IPA / "Frameworks/MacOSShim.framework"]
    for fw in shim + sorted((IPA / "Frameworks").glob("VST_*.framework")):
        dest = APP / "Frameworks" / fw.name
        shutil.copytree(fw, dest, dirs_exist_ok=True, ignore=shutil.ignore_patterns("_CodeSignature"))
        exe = dest / fw.stem
        run("xcrun", "vtool", "-set-build-version", "iossim", "16.0", "26.0", "-replace", "-output", str(exe), str(exe))
        if fw.stem.startswith("VST_plugdata"):
            from plugins import point_plugdata_at_data
            point_plugdata_at_data(exe, fw.name)
        run("codesign", "-f", "-s", "-", str(dest))
        if fw.stem.startswith("VST_"):
            with open(dest / "Info.plist", "rb") as f:
                plugins.append((fw.stem, plistlib.load(f).get("Vst3Name", fw.stem)))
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

def simulator_clang(*args):
    run("xcrun", "-sdk", "iphonesimulator", "clang", "-target", "arm64-apple-ios16.0-simulator", *args)

def imports(listing):
    """The names in `nm -u -m` output, leaving out those a binary can do without."""
    found = (re.search(r"\(undefined[^)]*\) (.*?)external (?:\[[^]]*\] )?(\S+)", l) for l in listing.splitlines())
    return {m[2] for m in found if m and "weak" not in m[1]}

def stand_ins(udid, plugins):
    """The simulator has less in it than a real iPad. Whatever the plug-ins ask for that it lacks
    gets an empty stand-in, so that they can load here as they do on the device."""
    wanted, libraries = set(), {str((APP / "Frameworks/MacOSShim.framework/MacOSShim").resolve())}
    for name, _ in plugins:
        exe = str(APP / "Frameworks" / f"{name}.framework" / name)
        libraries |= {l.split()[0] for l in run("xcrun", "otool", "-L", exe).splitlines()[1:]
                      if l.strip().startswith(("/System", "/usr"))}
        # Every symbol it takes from elsewhere. The patcher changes where they are looked up
        # without changing what nm says about that, so all of them are asked for.
        wanted |= imports(run("xcrun", "nm", "-u", "-m", exe))
    if not wanted:
        sys.exit("Could not read what the plug-ins use")
    work = Path(".build/stubs").resolve()
    work.mkdir(parents=True, exist_ok=True)
    (work / "wanted.txt").write_text("\n".join(sorted(libraries)) + "\n\n" + "\n".join(sorted(wanted)) + "\n")
    print(f"Asking the simulator for {len(wanted)} things the plug-ins use", flush=True)
    # The app itself looks them up, and writes down those it cannot find.
    console, _ = launch(udid, 240, SELFTEST="symbols", SELFTEST_WANTED=str(work / "wanted.txt"))
    answer = results(udid) / "missing.txt"
    if not answer.exists():
        sys.exit("The simulator could not be asked:\n" + console[-4000:])
    missing = answer.read_text().split()
    source = ["#import <Foundation/Foundation.h>"]
    for i, symbol in enumerate(missing):
        if symbol.startswith("_OBJC_CLASS_$_"):
            c = symbol.split("$_", 1)[1]
            source.append(f"@interface {c} : NSObject @end @implementation {c} @end")
        elif symbol.startswith(("_OBJC_", "__Z")):
            continue
        elif symbol.startswith("_k") or symbol.endswith(("Notification", "Key", "Name", "Domain", "Mode", "Type")):
            source.append(f'CFStringRef stub{i} __asm__("{symbol}") = CFSTR("{symbol[1:]}");')
        else:
            source.append(f'long stub{i}(void) __asm__("{symbol}"); long stub{i}(void) {{ return 0; }}')
    (work / "stubs.m").write_text("\n".join(source) + "\n")
    library = work / "SimStubs.dylib"
    simulator_clang("-dynamiclib", "-fobjc-arc", "-framework", "Foundation", str(work / "stubs.m"), "-o", str(library))
    run("codesign", "-f", "-s", "-", str(library))
    print(f"::group::{len(missing)} things the simulator lacks, stood in for\n" + "\n".join(missing) + "\n::endgroup::",
          flush=True)
    return str(library)

def quietly(seconds, *args):
    """A tool that may itself hang or fail, without taking the test with it."""
    try:
        return subprocess.run(args, capture_output=True, timeout=seconds).stdout.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return ""

def launch(udid, seconds, **settings):
    """Runs the app until it exits. Returns what it printed, and whether it had to be stopped."""
    env = dict(os.environ, **{f"SIMCTL_CHILD_{k}": v for k, v in settings.items()})
    # To a file, not a pipe: whatever still holds a pipe open keeps the reader waiting.
    with tempfile.TemporaryFile() as out:
        app = subprocess.Popen(["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process", udid, ID],
                               env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
        stack, hung = "", False
        try:
            app.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            hung = True
            # Where it is stuck, before stopping it.
            stack = quietly(90, "sample", "Vst3Host", "2")
            stack = stack[stack.find("Call graph:"):][:6000]
            quietly(30, "xcrun", "simctl", "terminate", udid, ID)
            quietly(30, "pkill", "-9", "-x", "Vst3Host")
            try:
                os.killpg(app.pid, signal.SIGKILL)
            except OSError:  # Already gone, or macOS will not allow it.
                app.kill()
        out.seek(0)
        return out.read().decode(errors="replace") + "\n" + stack, hung

def restart(udid):
    """A frozen app can leave the simulator unable to start the next one."""
    quietly(120, "xcrun", "simctl", "shutdown", udid)
    quietly(120, "xcrun", "simctl", "boot", udid)
    quietly(300, "xcrun", "simctl", "bootstatus", udid, "-b")

def debug(udid, name, stubs):
    """Runs one plug-in under the debugger, for those that crash without saying why."""
    env = dict(os.environ, SIMCTL_CHILD_SELFTEST=name, SIMCTL_CHILD_SELFTEST_STUBS=stubs)
    out = run("xcrun", "simctl", "launch", "--wait-for-debugger", "--terminate-running-process", udid, ID, env=env)
    ask = ["thread backtrace", "register read x0 x1 x2 lr pc", "disassemble --pc --count 12", "image lookup -a $pc",
           "process kill", "quit"]
    args = ["lldb", "--batch", "-o", f"process attach --pid {out.split()[-1]}", "-o", "process continue"]
    for command in ask:
        args += ["-o", command]
    for command in ask:
        args += ["-k", command]
    text = quietly(240, *args)
    quietly(30, "pkill", "-9", "-x", "Vst3Host")
    print(f"::group::debugger on {name}\n{text[-9000:]}\n::endgroup::", flush=True)

def results(udid):
    return Path(run("xcrun", "simctl", "get_app_container", udid, ID, "data").strip()) / "Documents/selftest"

def crash_report(since):
    """The top of the crashing thread, from the report macOS writes for a simulated app."""
    for _ in range(60):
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

def test(udid, name, stubs):
    started = time.time()
    # The app's own record of a crash, for when the system writes none.
    own = results(udid).parents[1] / "Library/Caches/last-crash.txt"
    own.unlink(missing_ok=True)
    console, hung = launch(udid, 90, SELFTEST=name, SELFTEST_STUBS=stubs)
    result = results(udid) / f"{name}.txt"
    notes = {}
    for line in result.read_text().splitlines() if result.exists() else []:
        key, _, value = line.partition("\t")
        # Every view and web page is kept, not only the last.
        notes[key] = notes[key] + " | " + value if key in ("tree", "web") and key in notes else value
    picture = result.with_suffix(".jpg")
    if picture.exists():
        shutil.copy(picture, OUT / picture.name)
        # A small copy in the log, which can be read without downloading the artifact.
        small = OUT / "small.jpg"
        run("sips", "-Z", "360", "-s", "formatOptions", "45", str(picture), "--out", str(small))
        print(f"::group::picture of {name}\nPICTURE {name} {base64.b64encode(small.read_bytes()).decode()}\n::endgroup::")
        small.unlink()
    # A window drawn as a web page does not show in the picture above; the web view's own is taken too.
    web = results(udid).parent / "web.jpg"
    if web.exists():
        shutil.copy(web, OUT / f"{name}-web.jpg")
        small = OUT / "small.jpg"
        run("sips", "-Z", "480", "-s", "formatOptions", "40", str(web), "--out", str(small))
        print(f"::group::web picture of {name}\nPICTURE {name}_web {base64.b64encode(small.read_bytes()).decode()}\n::endgroup::")
        small.unlink()
        web.unlink()
    detail = ""
    if "result" not in notes:
        status = f"{'HUNG' if hung else 'CRASHED'} while {notes.get('step', 'starting')}"
        detail = crash_report(started) if not hung else ""
        exceptions = [l for l in console.splitlines() if "exception" in l.lower() or "dyld" in l]
        detail += "\n" + "\n".join(exceptions[:8])
        if "exit" in notes:
            detail += "\nThe app was ended by: " + notes["exit"].replace(" / ", "\n  ")
        if own.exists():
            detail += "\nThe app's record:\n" + own.read_text()[:3000]
        detail += "\nLast it printed:\n" + "\n".join(console.strip().splitlines()[-(150 if hung else 12):])
    elif notes["result"] != "FINISHED":
        diagnostics = notes.get("diagnostics", "")
        status, detail = notes["result"], diagnostics[diagnostics.rfind("NOW"):][-900:]
        missing = re.search(r"[Ss]ymbol not found[^_]*(_[\w$]+)", diagnostics[diagnostics.rfind("NOW"):])
        if missing:
            status += f": {missing[1]} not found"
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
    launch(udid, 180, SELFTEST="warm up")  # The first launch on a fresh simulator is very slow.
    stubs = stand_ins(udid, plugins)
    rows, summary = [], []
    for name, title in sorted(plugins, key=lambda p: p[1].lower()):
        print(f"... {title}", flush=True)  # So that the running log shows which one is being tried.
        try:
            status, detail = test(udid, name, stubs)
            if title == "Shrub":
                data = results(udid).parents[1]
                print("::group::Shrub engine")
                for f in sorted((data / "Library/Caches").rglob("*")):
                    if f.is_file() and "engine" in str(f).lower():
                        print(f.relative_to(data), f.stat().st_size, quietly(30, "file", "-b", str(f)).strip()[:200])
                        if f.stat().st_size > 100000:
                            print(quietly(60, "xcrun", "otool", "-L", str(f))[:2000])
                            print(quietly(60, "xcrun", "vtool", "-show-build", str(f))[:600])
                print((OUT / f"{name}.log").read_text()[-9000:])
                print("::endgroup::", flush=True)
        except (subprocess.SubprocessError, OSError) as e:
            status, detail = "NOT TESTED", str(e)[:1500]
        if status.startswith(("HUNG", "NOT TESTED")):
            restart(udid)
        print(f"{title}: {status}", flush=True)
        if not status.startswith("OK") or only:
            log = OUT / f"{name}.log"
            notes = log.read_text().split("\n\nCONSOLE\n") if log.exists() else [""]
            print(f"::group::{title} notes\n" + "\n".join(l[:3000] for l in notes[0].splitlines()
                  if l.startswith(("tree", "web", "slow", "step", "peak", "window", "diagnostics"))) +
                  "\n" + "\n".join(l[:200] for l in notes[-1].splitlines() if "asked for" in l or "WebKit" in l) +
                  "\n::endgroup::", flush=True)
        if status.startswith("CRASHED"):
            try:
                debug(udid, name, stubs)
            except (subprocess.SubprocessError, OSError) as e:
                print(f"no debugger: {e}", flush=True)
        if detail:
            print(f"::group::{title} details\n{detail}\n::endgroup::", flush=True)
        rows.append(f"| {title} | {status} |")
        summary.append({"name": name, "title": title, "status": status})
        (OUT / "results.json").write_text(json.dumps(summary))
    table = "\n".join(["| Plug-in | Simulated iPad |", "|---|---|"] + rows)
    print(table)
    (OUT / "results.md").write_text(table + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(table + "\n")

main()
