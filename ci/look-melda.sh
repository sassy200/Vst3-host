#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'PKG/BINEffectsMac/binkernel/*' 'PKG/GLOBAL*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, io, os, zipfile, zlib, zstandard

def unpack(data):
    out = bytearray()
    while data[:4] == b'\x28\xb5\x2f\xfd' or data[:1] == b'x':
        d = zstandard.ZstdDecompressor().decompressobj() if data[:1] != b'x' else zlib.decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out), data

open('/tmp/engine', 'wb').write(unpack(open(glob.glob('PKG/BINEffectsMac/binkernel/*.pkgm')[0], 'rb').read())[0])
for f in sorted(glob.glob('PKG/GLOBAL*/**/*', recursive=True)):
    if not os.path.isfile(f):
        continue
    raw = open(f, 'rb').read()
    print('==', f, len(raw))
    if f.endswith('.md5'):
        continue
    out, left = unpack(raw)
    print('unpacked', len(out), 'left', len(left), 'start', out[:48] or raw[:48])
    hits, start, names = [], 0, []
    while (end := out.find(b'PK\x05\x06', start)) >= 0:
        stop = end + 22 + int.from_bytes(out[end + 20:end + 22], 'little')
        try:
            names += zipfile.ZipFile(io.BytesIO(out[start:stop])).namelist()
        except Exception as e:
            print('zip error', e); break
        start = stop
    hits = [n for n in names if 'onyx' in n.lower() or 'mstyle' in n.lower()]
    print(len(names), 'names; first:', names[:12])
    print('style files:', hits[:20])
    print('mentions of Onyx.mstyle18:', out.count(b'Onyx.mstyle18'))
PY
NM=$(ls /usr/bin/llvm-nm* | tail -1)
echo "== engine file calls"
$NM --arch=arm64 -u /tmp/engine | grep -E ' _(FS|PB|CFURL|CFBundle)|Resource|Alias' | awk '{print $NF}' | tr '\n' ' '
echo
exit 0
