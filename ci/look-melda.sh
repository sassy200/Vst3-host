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
out = memoryview(bytes(out))
whole = bytes(out)
found = 0
for m in re.finditer(rb'x\xda', whole):
    try:
        head = zlib.decompressobj().decompress(out[m.start():m.start() + 4096], 300)
    except zlib.error:
        continue
    if not head.lstrip(b'\xef\xbb\xbf').startswith(b'<'):
        continue
    d = zlib.decompressobj()
    xml = d.decompress(out[m.start():m.start() + 4000000]).decode('utf-8', 'replace')
    if len(xml) < 600 and found > 5:
        continue
    found += 1
    tags = {t: len(re.findall('<' + t + r'\b', xml)) for t in set(re.findall(r'<(\w+)', xml))}
    print('== at', m.start(), 'before', whole[max(0, m.start() - 24):m.start()].hex(), 'length', len(xml))
    print(sorted(tags.items(), key=lambda x: -x[1])[:8])
    print(xml[:500])
    for n in re.findall(r'[^"<>\n]*(?:mstyle|Onyx)[^"<>\n]*', xml)[:15]:
        print('  MATCH', n[:200])
    if found >= 60:
        break
print('indexes shown', found)
PY
exit 0
