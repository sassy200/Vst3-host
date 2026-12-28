#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
echo "curl exit $?"
unzip -q -o /tmp/m.zip 'PKG/BINEffectsMac/*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, io, zipfile, zstandard

def unpack(f):
    data, out = open(f, 'rb').read(), bytearray()
    while data[:4] == b'\x28\xb5\x2f\xfd':
        d = zstandard.ZstdDecompressor().decompressobj()
        out += d.decompress(data)
        data = d.unused_data
    return bytes(out)

data = unpack(glob.glob('PKG/BINEffectsMac/bin/*.pkgm')[0])
start = 0
while (end := data.find(b'PK\x05\x06', start)) >= 0:
    stop = end + 22 + int.from_bytes(data[end + 20:end + 22], 'little')
    z = zipfile.ZipFile(io.BytesIO(data[start:stop]))
    start = stop
    if 'Contents/MacOS/MAutoPitch.bin' in z.namelist():
        open('/tmp/shell', 'wb').write(z.read('Contents/MacOS/MAutoPitch.bin'))
        print('rsrc', z.read('Contents/Resources/MAutoPitch.bin.rsrc'))
open('/tmp/engine', 'wb').write(unpack(glob.glob('PKG/BINEffectsMac/binkernel/*.pkgm')[0]))
PY
tool() { ls /usr/bin/$1 /usr/bin/$1-[0-9]* 2>/dev/null | tail -1; }
OTOOL=$(tool llvm-otool); NM=$(tool llvm-nm); echo "tools: $OTOOL $NM"
for f in /tmp/shell /tmp/engine; do
  echo "##### $f"
  $OTOOL -arch arm64 -L $f
  echo "imports: $($NM --arch=arm64 -u $f | wc -l)"
  $NM --arch=arm64 -u $f | grep -Ei 'dlopen|dlsym|Bundle|NSAddImage|Folder|Directory|mmap|mprotect|vm_|ptrace|sysctl|SecCode|SecStatic|IOService|IORegistry' | tr '\n' ' '; echo
  echo "exports:"; $NM --arch=arm64 -gU $f | head -30
  echo "strings:"
  strings -a -n 5 $f | grep -Ei 'kernel|meldaproduction|application support|\.dylib|pace|ilok|eden' | sort -u | head -60
done
exit 0
