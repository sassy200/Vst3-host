#!/bin/bash
# Test branch only: the simulator job calls "ci/build.sh setup".
set -eo pipefail
[ "$1" = setup ] || exit 0

# The test script must survive a frozen launch (stopping it can be refused).
sed -i '' 's/except ProcessLookupError:/except (ProcessLookupError, PermissionError):/' tools/simtest.py

# Two fixes to tools/sfz.py: look for folders only, and point libcurl (not on iOS) at do-nothing stand-ins.
python3 - <<'PY'
import pathlib
p = pathlib.Path("tools/sfz.py")
s = p.read_text()
for old, new in [
    ("hits = sorted(X.glob(pattern))", "hits = sorted(h for h in X.glob(pattern) if h.is_dir())"),
    ('        new, flat = plugins.analyse(copy / "Contents/MacOS" / exe.name, sdk, have)\n',
     '        program = str(copy / "Contents/MacOS" / exe.name)\n'
     '        curl = set(re.findall(r"external (\\S+) \\(from libcurl\\)", sh("xcrun", "nm", "-m", "-arch", "arm64", program)))\n'
     '        if curl:\n'
     '            sh("install_name_tool", "-change", "/usr/lib/libcurl.4.dylib", "@rpath/" + "./" * 9 + "MacOSShim.framework/MacOSShim", program)\n'
     '            print(name, "libcurl stand-ins:", *sorted(curl))\n'
     '        new, flat = plugins.analyse(pathlib_path(program), sdk, have)\n'
     '        new, flat = new | curl, flat | curl\n'),
    ("X = Path(", "pathlib_path = Path\nX = Path("),
]:
    assert old in s, old
    s = s.replace(old, new)
p.write_text(s)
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
