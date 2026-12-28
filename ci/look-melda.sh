#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'MINSTALLERDATABASE.mbx' 'PKG/BINEffectsMac/*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, io, re, zipfile, zlib, zstandard
for f in sorted(glob.glob('PKG/BINEffectsMac/*/*.pkgm')):
    data, out, frames = open(f, 'rb').read(), bytearray(), 0
    try:
        while data[:4] == b'\x28\xb5\x2f\xfd':
            d = zstandard.ZstdDecompressor().decompressobj()
            out += d.decompress(data)
            data, frames = d.unused_data, frames + 1
    except Exception as e:
        print('error', e)
    print('==', f, 'frames', frames, 'unpacked', len(out), 'left', len(data))
    print('start', bytes(out[:64]))
    print('rest', data[:64])
    print('local zip headers', out.count(b'PK\x03\x04'), 'end records', out.count(b'PK\x05\x06'))
    try:
        names = zipfile.ZipFile(io.BytesIO(bytes(out))).namelist()
        print(len(names), 'entries')
        print('\n'.join(names[:80]))
    except Exception as e:
        print('not one zip:', e)
        for m in list(re.finditer(rb'PK\x03\x04', bytes(out)))[:60]:
            n = int.from_bytes(out[m.start() + 26:m.start() + 28], 'little')
            print(bytes(out[m.start() + 30:m.start() + 30 + n]).decode('utf-8', 'replace'))

data, out = open('MINSTALLERDATABASE.mbx', 'rb').read(), b''
while data[:1] == b'x':
    d = zlib.decompressobj()
    out += d.decompress(data)
    data = d.unused_data
text = out.decode('utf-8', 'replace')
for word in ('MAutopan', 'MFreeFX', 'sFree', 'Afree', 'Xplugins', 'Xproduct'):
    hits = [m.start() for m in re.finditer(word, text)]
    print('=====', word, len(hits))
    for i in hits[:3]:
        print('---', text[max(0, i - 400):i + 600])
PY
exit 0
