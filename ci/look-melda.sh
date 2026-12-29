#!/bin/bash
# Writes what it finds to melda-listing.txt. Errors are kept in the file, not fatal.
exec > melda-listing.txt 2>&1
curl -fsSL --retry 3 -o /tmp/m.zip https://meldaproduction.b-cdn.net/download/offline/maudioplugins_18_00_02.zip
unzip -q -o /tmp/m.zip 'PKG/GLOBAL/*' -d /tmp/m
pip install -q zstandard
cd /tmp/m || exit 0
python3 - <<'PY'
import glob, re, struct, zlib, zstandard
data = open(glob.glob('PKG/GLOBAL/*.pkgm')[0], 'rb').read()
out = bytearray()
while data[:4] == b'\x28\xb5\x2f\xfd':
    d = zstandard.ZstdDecompressor().decompressobj()
    out += d.decompress(data); data = d.unused_data
out = bytes(out)
packed = struct.unpack_from('<I', out, 4)[0]
xml = zlib.decompress(out[12:12 + packed]).decode('utf-8', 'replace')
print('header', struct.unpack_from('<III', out), 'data starts at', 12 + packed, 'of', len(out))
print('== tags', {t: len(re.findall('<' + t + r'\b', xml)) for t in set(re.findall(r'<(\w+)', xml))})
print(re.sub(r'(<resourceHRTF\w[^>]*/>)+', '<hrtf.../>', xml))
PY
exit 0
