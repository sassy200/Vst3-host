#!/bin/bash
# Test branch sim/melda only: run by the simulator job's Mac. This round only looks at Melda's own installer,
# saves what it finds on the "melda-log" branch, and stops before the simulator part.
[ "$1" = setup ] || exit 0
R=/tmp/out; W=/tmp/mel; mkdir -p $R $W
{
  cd $W
  curl -fsSL --retry 3 -o m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip; echo "curl $?"
  echo "== installers in the pack"; unzip -l m.zip | grep -Ei 'setup|install|manager|\.(dmg|pkg)' | head -30
  unzip -q m.zip -d pack; rm m.zip
  for z in $(find pack -iname '*mac*.zip' -o -iname '*.dmg' | head -5); do
    echo "== $z"; d=x/$(basename "$z"); mkdir -p $d
    case "$z" in *.zip) ditto -xk "$z" $d;; *.dmg) hdiutil attach -nobrowse -readonly -mountpoint /tmp/dmg "$z" && cp -R /tmp/dmg/. $d; hdiutil detach /tmp/dmg;; esac
  done
  find x -maxdepth 5 | head -40
  for p in $(find x -name '*.pkg'); do echo "== installing $p"; sudo installer -pkg "$p" -target / 2>&1 | tail -5; done
  APP=$(find /Applications x -maxdepth 5 -iname '*PluginManager*.app' -o -maxdepth 5 -iname 'setup*.app' | head -1)
  echo "app: $APP"
  EXE="$APP/Contents/MacOS/$(defaults read "$(cd "$APP" && pwd)/Contents/Info" CFBundleExecutable)"
  echo "== options it may accept"; strings -a "$EXE" | grep -Ei '^-{1,2}[a-z]|silent|unattended|command ?line|offline' | sort -u | head -60
  echo "== launching"; "$EXE" > run.txt 2>&1 &
  sleep 60; screencapture -x $R/screen.png; echo "screencapture $?"; sips -Z 1400 $R/screen.png > /dev/null
  head -30 run.txt
  echo "== can scripts click?"; osascript -e 'tell application "System Events" to get name of every window of (every process whose background only is false)' 2>&1 | head
  echo "== installed folder"; find "/Library/Application Support/MeldaProduction" "$HOME/Library/Application Support/MeldaProduction" -maxdepth 2 2>&1 | head -40
} > $R/look.txt 2>&1
cd "$GITHUB_WORKSPACE"
cat $R/look.txt
tree=$(for f in $R/*; do printf '100644 blob %s\t%s\n' "$(git hash-object -w $f)" "$(basename $f)"; done | git mktree)
commit=$(git -c user.name=github-actions[bot] -c user.email=41898282+github-actions[bot]@users.noreply.github.com commit-tree "$tree" -m "Melda installer look")
git push -qf origin "$commit:refs/heads/melda-log"
echo "Stopping here on purpose: nothing to test in the simulator this round."
exit 1
