#!/bin/bash
# Test branch only: the simulator job calls "ci/build.sh setup".
set -eo pipefail
[ "$1" = setup ] || exit 0

# Changes to the test scripts for this branch:
# simtest.py must survive a frozen launch, and must copy SfzData (keeping its links) into the simulator app.
# sfz.py must look for folders only, and point libcurl (not on iOS) at do-nothing stand-ins.
# Logging: every library opened (dyld's own printing), image and symbol lookups (Compat.m), stand-ins called,
# and which loading and settings functions sforzando imports.
python3 - <<'PY'
import pathlib
def edit(path, pairs):
    p = pathlib.Path(path)
    s = p.read_text()
    for old, new in pairs:
        assert old in s, old
        s = s.replace(old, new)
    p.write_text(s)
edit("tools/simtest.py", [
    ("except ProcessLookupError:", "except (ProcessLookupError, PermissionError):"),
    ('    for extra in ("SurgeData", "SupportData"):\n',
     '    if (IPA / "SfzData").is_dir():\n'
     '        shutil.copytree(IPA / "SfzData", APP / "SfzData", symlinks=True, dirs_exist_ok=True)\n'
     '    for extra in ("SurgeData", "SupportData"):\n'),
    ('    console, hung = launch(udid, 90, SELFTEST=name, SELFTEST_STUBS=stubs)\n',
     '    console, hung = launch(udid, 90, SELFTEST=name, SELFTEST_STUBS=stubs, DYLD_PRINT_LIBRARIES="1", DYLD_PRINT_APIS="1")\n'
     '    console = "\\n".join(l for l in console.splitlines() if not l.startswith("dyld[") or "Vst3Host.app" in l or "SfzData" in l)\n'),
])
edit("MacOSShim/Compat.m", [
    ("{ return dlopen(path, RTLD_LAZY); }",
     '{ void *h = dlopen(path, RTLD_LAZY); fprintf(stderr, "IMAGE %s %s\\n", path, h ? "ok" : dlerror()); return h; }'),
    ('    return name && name[0] == \'_\' ? dlsym(RTLD_DEFAULT, name + 1) : NULL;',
     '    void *f = name && name[0] == \'_\' ? dlsym(RTLD_DEFAULT, name + 1) : NULL;\n'
     '    fprintf(stderr, "SYMBOL %s %s\\n", name ?: "(none)", f ? "found" : "MISSING");\n'
     '    return f;'),
])
trace = r'''
    gen = plugins.ROOT / "MacOSShim/Generated.m"
    text, n = re.subn(r'(__asm__\("([\w$]+)"\);\s*long f\d+\(void\) \{ )(return 0;)',
        lambda m: m[1] + 'static int once; if (!once++) fputs("STUB ' + m[2] + '\\n", stderr); ' + m[3], gen.read_text())
    print("stand-ins that report themselves:", n)
    gen.write_text("#include <stdio.h>\n" + text)
'''
edit("tools/sfz.py", [
    ("    plugins.write_stubs(stubs - {alert})\n", "    plugins.write_stubs(stubs - {alert})" + trace),
    ("hits = sorted(X.glob(pattern))", "hits = sorted(h for h in X.glob(pattern) if h.is_dir())"),
    ('        new, flat = plugins.analyse(copy / "Contents/MacOS" / exe.name, sdk, have)\n',
     '        program = str(copy / "Contents/MacOS" / exe.name)\n'
     '        if name == "sforzando":\n'
     '            print("sforzando imports:", *[w for w in sh("xcrun", "nm", "-u", "-arch", "arm64", program).split()\n'
     '                                          if re.search("Bundle|^_dl|NSAdd|NSModule|Preferences|stat|access|Gestalt|SecCode|SecStatic", w)])\n'
     '        curl = set(re.findall(r"external (\\S+) \\(from libcurl\\)", sh("xcrun", "nm", "-m", "-arch", "arm64", program)))\n'
     '        if curl:\n'
     '            sh("install_name_tool", "-change", "/usr/lib/libcurl.4.dylib", "@rpath/" + "./" * 9 + "MacOSShim.framework/MacOSShim", program)\n'
     '        new, flat = plugins.analyse(Path(program), sdk, have)\n'
     '        new, flat = new | curl, flat | curl\n'),
])
PY

rm -rf third_party/vst3sdk
git clone -q --depth 1 --branch v3.7.12_build_20 https://github.com/steinbergmedia/vst3sdk.git third_party/vst3sdk
git -C third_party/vst3sdk submodule update -q --init --depth 1 pluginterfaces public.sdk
curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/xg.zip
unzip -qo /tmp/xg.zip -d /tmp
/tmp/xcodegen/bin/xcodegen generate

rc=0
python3 tools/sfz.py > /tmp/sfz.txt 2>&1 || rc=$?
echo "exit $rc" >> /tmp/sfz.txt
cat /tmp/sfz.txt
tail -c 60000 /tmp/sfz.txt > /tmp/sfz-tail.txt
blob=$(git hash-object -w /tmp/sfz-tail.txt)
tree=$(printf '100644 blob %s\tsfz-build.txt\n' "$blob" | git mktree)
commit=$(git -c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com commit-tree "$tree" -m "sforzando build log")
git push -qf origin "$commit:refs/heads/melda-log" || echo "::warning::could not save the log"
exit $rc
