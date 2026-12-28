#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'PKG/BINEffectsMac/*' -d /tmp/m
pip install -q zstandard lief
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, io, re, zipfile, zstandard, lief
lief.logging.disable()

def unpack(f):
    data, out = open(f, 'rb').read(), bytearray()
    while data[:4] == b'\x28\xb5\x2f\xfd':
        d = zstandard.ZstdDecompressor().decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out)

def look(label, body, pattern, limit):
    open('/tmp/b', 'wb').write(body)
    for b in lief.MachO.parse('/tmp/b'):
        if 'ARM64' not in str(b.header.cpu_type):
            continue
        print('#####', label, 'arm64')
        print('libraries:', [l.name for l in b.libraries])
        imports = sorted(s.name for s in b.imported_symbols)
        print(len(imports), 'imports')
        print(' '.join(i for i in imports if re.search(r'dl(open|sym)|Bundle|NSModule|NSAddImage|Folder|Directory|mmap|mprotect|vm_|ptrace|sysctl|SecCode|SecStatic|IOService|IORegistry', i)))
        print('exports:', len(b.exported_symbols), ' '.join(s.name for s in list(b.exported_symbols)[:30]))
        content = bytes(b.content_from_virtual_address(0, 0)) if False else None
    strings = sorted({s.decode() for s in re.findall(rb'[ -~]{5,200}', body) if re.search(pattern, s)})
    print(len(strings), 'matching strings')
    print('\n'.join(strings[:limit]))

data = unpack(glob.glob('PKG/BINEffectsMac/bin/*.pkgm')[0])
start = 0
while (end := data.find(b'PK\x05\x06', start)) >= 0:
    stop = end + 22 + int.from_bytes(data[end + 20:end + 22], 'little')
    z = zipfile.ZipFile(io.BytesIO(data[start:stop]))
    start = stop
    if 'Contents/MacOS/MAutoPitch.bin' in z.namelist():
        look('MAutoPitch shell', z.read('Contents/MacOS/MAutoPitch.bin'), rb'(?i)kernel|melda|library|application support|\.dylib|\.bin|pace|eden', 80)
        print('rsrc', z.read('Contents/Resources/MAutoPitch.bin.rsrc'))
kernel = unpack(glob.glob('PKG/BINEffectsMac/binkernel/*.pkgm')[0])
look('engine', kernel, rb'(?i)application support|MeldaProduction/|pace|ilok|eden', 60)
PY
exit 0
