#!/bin/bash
# Test branch sim/melda only: run by the simulator job's Mac. Opens Melda's plugin manager, waits for its window,
# saves pictures, its log and settings on the "melda-log" branch, and stops before the simulator part.
[ "$1" = setup ] || exit 0
R=/tmp/out; W=/tmp/mel; mkdir -p $R $W
{
  cd $W
  curl -fsSL --retry 3 -o m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip; echo "curl $?"
  unzip -q m.zip -d pack; rm m.zip
  ditto -xk pack/MPluginManager_*_setupmac.zip setup
  sudo installer -pkg setup/*.pkg -target / | tail -2
  cat > windows.swift <<'SWIFT'
import CoreGraphics
for w in (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? [] {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    if owner.contains("Plugin") || owner.contains("Melda") || owner.hasPrefix("setup") {
        print(owner, w[kCGWindowBounds as String] ?? "", "layer", w[kCGWindowLayer as String] ?? "", "onscreen", w[kCGWindowIsOnscreen as String] ?? 0)
    }
}
SWIFT
  swiftc windows.swift -o windows
  open -a /Applications/MeldaProduction/MPluginManager.app
  for t in 1 2 3 4; do
    sleep 90
    echo "== after $((t*90)) s"
    osascript -e 'tell application "MPluginManager" to activate' 2>&1
    sleep 3
    ./windows
    pgrep -fl -i 'melda|MPluginManager'
    screencapture -x $R/screen$t.png; sips -Z 1400 $R/screen$t.png > /dev/null
  done
  D="$HOME/Library/Application Support/MeldaProduction"
  for f in "$D"/Downloader/log*.txt "$D"/Downloader/Settings*.xml "$D"/MPluginManager/*; do
    [ -f "$f" ] && { echo "== $f ($(wc -c < "$f") bytes)"; head -c 3000 "$f"; echo; echo ...; tail -c 1500 "$f"; echo; }
  done
} > $R/look.txt 2>&1
cd "$GITHUB_WORKSPACE"
cat $R/look.txt
tree=$(for f in $R/*; do printf '100644 blob %s\t%s\n' "$(git hash-object -w $f)" "$(basename $f)"; done | git mktree)
commit=$(git -c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com commit-tree "$tree" -m "Melda manager window")
git push -qf origin "$commit:refs/heads/melda-log"
echo "Stopping here on purpose: nothing to test in the simulator this round."
exit 1
