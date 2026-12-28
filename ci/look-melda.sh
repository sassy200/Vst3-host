#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'PKG/BINEffectsMac/*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, io, plistlib, zipfile, zstandard

def unpack(f):
    data, out = open(f, 'rb').read(), bytearray()
    while data[:4] == b'\x28\xb5\x2f\xfd':
        d = zstandard.ZstdDecompressor().decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out)

data = unpack(glob.glob('PKG/BINEffectsMac/bin/*.pkgm')[0])
start, names, shown = 0, [], 0
while (end := data.find(b'PK\x05\x06', start)) >= 0:
    stop = end + 22 + int.from_bytes(data[end + 20:end + 22], 'little')
    z = zipfile.ZipFile(io.BytesIO(data[start:stop]))
    start = stop
    for i in z.infolist():
        if '/MacOS/' in i.filename and i.file_size and 'Pace' not in i.filename:
            names.append(i.filename.split('/')[-1])
            if shown < 3:
                shown += 1
                body = z.read(i)
                print(i.filename, len(body), body[:32].hex(), 'GetPluginFactory' if b'GetPluginFactory' in body else 'no VST3 entry')
                for j in z.infolist():
                    print('   ', j.filename, j.file_size)
                print(plistlib.loads(z.read('Contents/Info.plist')))
print(len(names), 'effects:', ' '.join(sorted(names)))
kernel = unpack(glob.glob('PKG/BINEffectsMac/binkernel/*.pkgm')[0])
for word in (b'GetPluginFactory', b'bundleEntry', b'/Library/Application Support', b'MeldaProduction/', b'.bin.rsrc', b'PACE'):
    print(word, kernel.count(word))
PY
exit 0
