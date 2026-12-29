#!/bin/bash
# Test branch sim/melda only: the simulator job calls "ci/build.sh setup".
set -eo pipefail
[ "$1" = setup ] || exit 0

# The test script must survive a frozen launch (stopping it can be refused), and keep the warm-up's output.
# The stand-ins for the Mac's old file calls (FS...) must say "file not found" (-43): "success" with nothing read loops for ever.
# Each stand-in names itself on stderr the first time it is called, which lands in the plug-in's test log.
# FSPathMakeRef also prints the path it was asked for.
python3 - <<'PY'
import pathlib
def edit(path, pairs):
    p = pathlib.Path(path)
    s = p.read_text()
    for old, new in pairs:
        assert old in s, old
        s = s.replace(old, new)
    p.write_text(s)
edit("tools/simtest.py", [("except ProcessLookupError:", "except (ProcessLookupError, PermissionError):"),
    ('launch(udid, 180, SELFTEST="warm up")', '(OUT / "warmup.log").write_text(str(launch(udid, 180, SELFTEST="warm up")))')])
fix = r'''
gen = plugins.ROOT / "MacOSShim/Generated.m"
text, n = re.subn(r'(__asm__\("_FS(?!Event)\w+"\);\s*long f\d+\(void\) \{ return )0;', r"\g<1>-43;", gen.read_text())
print("file calls now failing:", n)
assert n
text, n = re.subn(r'(__asm__\("([\w$]+)"\);\s*long f\d+\(void\) \{ )(return -?\d+;)',
    lambda m: m[1] + 'static int once; if (!once++) fputs("STUB ' + m[2] + '\\n", stderr); ' + m[3], text)
print("stand-ins that report themselves:", n)
text, n = re.subn(r'long (f\d+)\(void\) __asm__\("_FSPathMakeRef"\);\s*long \1\(void\) \{[^\n]*\}',
    lambda m: 'long ' + m[1] + '(const char *p) __asm__("_FSPathMakeRef");\nlong ' + m[1] + '(const char *p) { fprintf(stderr, "PATH %s\\n", p); return -43; }', text)
print("path lookup printing:", n)
assert n
gen.write_text("#include <stdio.h>\n" + text)
'''
edit("tools/melda.py", [("\npatch(collect())\n", "\npatch(collect())\n" + fix)])
PY

if [ ! -d third_party/vst3sdk/pluginterfaces/base ]; then
  rm -rf third_party/vst3sdk
  U=https://github.com/steinbergmedia/vst3sdk.git
  git clone --depth 1 --branch v3.7.12_build_20 $U third_party/vst3sdk || git clone --depth 1 $U third_party/vst3sdk
  git -C third_party/vst3sdk submodule update --init --depth 1 pluginterfaces public.sdk
fi
curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/xg.zip
unzip -qo /tmp/xg.zip -d /tmp
/tmp/xcodegen/bin/xcodegen generate

rc=0
{ pip3 install -q --break-system-packages zstandard && python3 tools/melda.py; } > /tmp/melda.txt 2>&1 || rc=$?
echo "exit $rc" >> /tmp/melda.txt
cat /tmp/melda.txt
# Also leave the log on a branch of its own, where it can be read without the run's log.
tail -c 60000 /tmp/melda.txt > /tmp/melda-tail.txt
blob=$(git hash-object -w /tmp/melda-tail.txt)
tree=$(printf '100644 blob %s\tmelda-build.txt\n' "$blob" | git mktree)
commit=$(git -c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com commit-tree "$tree" -m "Melda build log")
git push -qf origin "$commit:refs/heads/melda-log" || echo "::warning::could not save the log"
exit $rc
