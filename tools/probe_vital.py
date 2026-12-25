#!/usr/bin/env python3
"""Temporary: print which functions in Vital start, resize and advance its bgfx renderer."""
import json, re, subprocess
from pathlib import Path
from collect import OUT, executable

def run(*a, **kw):
    return subprocess.run(a, capture_output=True, text=True, errors="replace", check=True, **kw).stdout

def demangle(lines):
    return run("xcrun", "c++filt", input="\n".join(lines)).splitlines()

item = next(p for p in json.loads((OUT / "manifest.json").read_text()) if p["key"] == "Vital")
exe = str(executable(Path(item["path"])))

bodies, name = {}, None
for line in run("xcrun", "otool", "-arch", "arm64", "-tV", exe).splitlines():
    if line.endswith(":") and not line.startswith("0"):
        name = line[:-1]
        bodies[name] = []
    elif name:
        bodies[name].append(line.split("\t", 1)[-1])

def callers(pattern):
    found = {}
    for f, body in bodies.items():
        for i in body:
            m = re.match(r"(?:bl|b)\t(\S+)", i)
            if m and re.search(pattern, m.group(1)):
                found.setdefault(f, set()).add(m.group(1))
    return found

print(f"PROBE functions: {len(bodies)}")
engine = callers(r"^__ZN4bgfx(4init|5reset|5frame|11setViewRect|15setPlatformData|11renderFrame|17createFrameBuffer)E")
ours = {f: c for f, c in engine.items() if not f.startswith("__ZN4bgfx")}
for f, c in list(ours.items())[:20]:
    print("PROBE uses " + " | ".join(demangle([f] + sorted(c))))
for f in list(ours)[:8]:
    above = callers("^" + re.escape(f) + "$")
    print("PROBE called by " + " | ".join(demangle([f] + list(above)[:8])))
names = dict(zip(bodies, demangle(list(bodies))))
wanted = [f for f in bodies if f in ours or names[f].startswith("Renderer::")]
peer = re.compile(r"NSViewComponentPeer::(isShowing|isMinimised|isFullScreen)\(")
wanted = [f for f in bodies if peer.search(names[f])] + wanted
budget = 2500
for f in wanted:
    body = bodies[f][:min(900, budget)]
    budget -= len(body)
    if not body:
        break
    print(f"PROBE code of {names[f]} ({len(bodies[f])} instructions)")
    print("\n".join(demangle(body)))
