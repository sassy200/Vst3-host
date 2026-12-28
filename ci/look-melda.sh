#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'MINSTALLERDATABASE.mbx' 'PKG/BINEffectsMac/*' 'PKG/REDIST/*' -d /tmp/m
cd /tmp/m || exit 0
echo "== checksum files (they may name what each package holds)"
for f in PKG/BINEffectsMac/*/*.md5 PKG/REDIST/*.md5; do
  echo "-- $f"; head -c 3000 "$f"; echo
done
echo "== package headers"
for f in PKG/BINEffectsMac/*/*.pkgm PKG/REDIST/*.pkgm; do
  echo "-- $f"; file "$f"; xxd -l 512 "$f"
  7z l "$f" 2>&1 | head -40
done
echo "== installer database"
file MINSTALLERDATABASE.mbx
head -c 5000 MINSTALLERDATABASE.mbx
exit 0
