#!/bin/bash
# Test branch only: run by the simulator job's Mac. Runs sforzando's smoke test before and after its own
# installer, samples where it freezes, saves the result on the "melda-log" branch and stops.
[ "$1" = setup ] || exit 0
R=/tmp/out; mkdir -p $R /tmp/sfz
{
  git lfs pull --include='plugins/MAC_sforzando*' 2>&1 | tail -2
  ls -l plugins/MAC_sforzando*
  rm -rf third_party/vst3sdk
  git clone -q --depth 1 --branch v3.7.12_build_20 https://github.com/steinbergmedia/vst3sdk.git third_party/vst3sdk
  git -C third_party/vst3sdk submodule update -q --init --depth 1 pluginterfaces public.sdk
  curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip -o /tmp/xg.zip && unzip -qo /tmp/xg.zip -d /tmp
  /tmp/xcodegen/bin/xcodegen generate
  xcodebuild -project Vst3Host.xcodeproj -scheme Vst3SmokeTest -configuration Release -destination 'platform=macOS' \
    -derivedDataPath .build/dd CODE_SIGNING_ALLOWED=NO build > /tmp/xcb.log 2>&1 || tail -30 /tmp/xcb.log
  T=$PWD/.build/dd/Build/Products/Release/Vst3SmokeTest; codesign -f -s - $T
  hdiutil attach -nobrowse -readonly -mountpoint /tmp/sfz/mnt plugins/MAC_sforzando*.dmg <<< y > /dev/null
  PKG=$(find /tmp/sfz/mnt -name '*.pkg' | head -1); echo "pkg: $PKG"
  pkgutil --expand-full "$PKG" /tmp/sfz/x
  try() {
    echo "===== $1: $2"
    exe="$2/Contents/MacOS/$(ls "$2/Contents/MacOS" | head -1)"
    $T "$exe" "$2" auto > /tmp/run.log 2>&1 & pid=$!
    sleep 45
    if kill -0 $pid 2>/dev/null; then
      echo "STILL RUNNING after 45 s"
      sample $pid 3 -file /tmp/sample.txt > /dev/null 2>&1
      awk '/Call graph/{f=1} /Total number in stack/{exit} f' /tmp/sample.txt | cut -c1-220 | head -70
      kill -9 $pid
    else
      wait $pid; echo "exit $?"
    fi
    grep -v '  id=' /tmp/run.log | head -30
  }
  try "without installing" "$(find /tmp/sfz/x -type d -name sforzando.vst3 | head -1)"
  sudo installer -pkg "$PKG" -target / | tail -2
  try "after its installer" "/Library/Audio/Plug-Ins/VST3/sforzando.vst3"
  echo "===== what the installer adds"
  for id in $(pkgutil --pkgs | grep -iE 'plogue|aria|sforzando|tablewarp'); do
    echo "-- $id at $(pkgutil --pkg-info $id | awk '/location/{print $2}')"; pkgutil --files $id | grep -vE '\.(vst|vst3|component|aaxplugin|app)/' | head -30
  done
  echo "-- settings files"; find /Library/Preferences "$HOME/Library/Preferences" /Library/Application\ Support/Plogue* 2>/dev/null | grep -iE 'plogue|aria' | head -20
  for p in $(find /tmp/sfz/x -name '*install' -path '*Scripts*'); do echo "-- script $p"; head -c 2500 "$p"; done
} > $R/sfz.txt 2>&1
cat $R/sfz.txt
blob=$(git hash-object -w $R/sfz.txt)
tree=$(printf '100644 blob %s\tsfz.txt\n' "$blob" | git mktree)
commit=$(git -c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com commit-tree "$tree" -m "sforzando look")
git push -qf origin "$commit:refs/heads/melda-log"
echo "Stopping here on purpose: nothing to test in the simulator this round."
exit 1
