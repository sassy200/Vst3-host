"""Where does Shrub keep the engine it unpacks while running?"""
import re, struct, sys
from pathlib import Path

root = Path(sys.argv[1])
for f in sorted(root.rglob("*")):
    if f.is_file():
        print(f.relative_to(root), f.stat().st_size, f.read_bytes()[:8].hex())
code = (root / "VST_Shrub").read_bytes()
for magic in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
    for m in re.finditer(re.escape(magic), code):
        at = m.start()
        a, b, c = struct.unpack_from("<III", code, at + 4)
        if magic[0] == 0xca or (a == 0x0100000C and c in (2, 6, 8)):
            print("mach-o at", at, "type", c, "cpu", hex(a))
for word in (b"SHRUB-engine", b"Could not make", b"/Library", b"Library/Caches", b"Caches", b"engine didn't load"):
    seen = 0
    for m in re.finditer(re.escape(word), code):
        print(word, m.start(), re.sub(rb"[^ -~]+", b" | ", code[max(0, m.start() - 160):m.start() + 160]).decode())
        seen += 1
        if seen == 8:
            break
