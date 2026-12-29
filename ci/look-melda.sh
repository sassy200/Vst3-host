#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
unzip -q -o /tmp/m.zip 'PKG/GLOBAL/*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, re, zlib, zstandard
raw = open(glob.glob('PKG/GLOBAL/*.pkgm')[0], 'rb').read()
out = bytearray(); data = raw
while data[:4] == b'\x28\xb5\x2f\xfd':
    d = zstandard.ZstdDecompressor().decompressobj()
    out += d.decompress(data); data = d.unused_data
out = bytes(out)
print('unpacked', len(out), 'trailer', len(data), data.hex())
print('== last 3000 bytes of the unpacked data'); print(out[-3000:])
i = -1
for w in (b'Onyx', b'.mstyle', b'O\0n\0y\0x\0', b'O\0\0\0n\0\0\0y\0\0\0x\0\0\0'):
    print(w, out.count(w), raw.count(w))
print('== walk')
pos = 0
for n in range(8):
    print('at', pos, out[pos:pos+48].hex(), repr(out[pos:pos+48]))
    j = out.find(b'x\xda', pos)
    d = zlib.decompressobj()
    body = d.decompress(out[j:])
    used = len(out) - j - len(d.unused_data)
    print('  stream at', j, 'packed', used, 'unpacked', len(body), repr(body[:200]))
    pos = j + used
PY
exit 0
