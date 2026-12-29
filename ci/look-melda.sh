#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'PKG/BINEffectsMac/binkernel/*' 'PKG/GLOBAL/*' MINSTALLERDATABASE.mbx -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
NM=$(ls /usr/bin/llvm-nm* | tail -1)
python3 - <<'PY'
import glob, zlib, zstandard
def frames(data):
    out = bytearray()
    while data[:4] == b'\x28\xb5\x2f\xfd':
        d = zstandard.ZstdDecompressor().decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out), data
open('/tmp/engine', 'wb').write(frames(open(glob.glob('PKG/BINEffectsMac/binkernel/*.pkgm')[0], 'rb').read())[0])
print('== engine file calls')
PY
$NM --arch=arm64 -u /tmp/engine | awk '{print $NF}' | grep -E '^_(FS|PB|CFURL|CFBundle)|Resource|Alias' | tr '\n' ' '; echo
python3 - <<'PY'
import glob, zlib, zstandard
md5 = open(glob.glob('PKG/GLOBAL/*.md5')[0], 'rb').read()
print('== md5 index', len(md5)); print(md5[:1500])
raw = open(glob.glob('PKG/GLOBAL/*.pkgm')[0], 'rb').read()
out = bytearray(); data = raw
while data[:4] == b'\x28\xb5\x2f\xfd':
    d = zstandard.ZstdDecompressor().decompressobj()
    out += d.decompress(data); data = d.unused_data
out = bytes(out)
print('== GLOBAL raw head', raw[:64].hex(), '\nunpacked', len(out), 'trailer', data.hex())
print('head', out[:96].hex())
for w in ('Onyx', 'mstyle', 'MTexturedStyles'):
    for enc in ('utf-8', 'utf-16-le'):
        i = out.find(w.encode(enc))
        print(w, enc, out.count(w.encode(enc)), out[max(0, i-80):i+120] if i >= 0 else '')
db = open('MINSTALLERDATABASE.mbx', 'rb').read(); text = b''
while db[:1] == b'x':
    d = zlib.decompressobj(); text += d.decompress(db); db = d.unused_data
for w in (b'Onyx', b'mstyle', b'GLOBAL'):
    print('== database', w, text.count(w))
    i = -1
    for _ in range(3):
        i = text.find(w, i + 1)
        if i < 0: break
        print(text[max(0, i-250):i+350])
PY
exit 0
