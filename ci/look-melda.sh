#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'MINSTALLERDATABASE.mbx' 'PKG/BINEffectsMac/*' -d /tmp/m
cd /tmp/m || exit 0
for f in PKG/BINEffectsMac/*/*.pkgm; do
  echo "== $f"
  zstd -q -d -f "$f" -o /tmp/p.zip
  unzip -l /tmp/p.zip > /tmp/l.txt
  wc -l < /tmp/l.txt
  head -60 /tmp/l.txt; echo ...; tail -15 /tmp/l.txt
done
echo "== installer database"
python3 - <<'PY'
import re, zlib
data = open('MINSTALLERDATABASE.mbx', 'rb').read()
out = b''
while data[:1] == b'x':
    d = zlib.decompressobj()
    out += d.decompress(data)
    data = d.unused_data
text = out.decode('utf-8', 'replace')
print(len(text), 'characters,', len(data), 'bytes left over')
print(text[:5000])
for word in ('MFreeFXBundle', 'BINEffectsMac', 'MAutoPitch', '.vst3'):
    hits = [m.start() for m in re.finditer(re.escape(word), text)]
    print('=====', word, len(hits))
    for i in hits[:5]:
        print('---', text[max(0, i - 300):i + 900])
PY
exit 0
