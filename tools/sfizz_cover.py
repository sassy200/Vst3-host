"""An SFZ can name its background (image=). When it does not, show the cover picture lying beside it."""
import sys
from pathlib import Path

p = Path(sys.argv[1]) / "plugins/vst/SfizzVstEditor.cpp"
s = p.read_text()
old = "const fs::path imagePath = rootPath / fs::u8path(desc.image);"
assert old in s, "sfizz's editor changed: the cover patch no longer fits"
s = s.replace(old, '''fs::path imagePath = rootPath / fs::u8path(desc.image);
        if (desc.image.empty()) {
            std::error_code ec;
            for (const char* name : { "cover.png", "cover.jpg", "artwork.png", "artwork.jpg",
                                      "background.png", "background.jpg", "folder.png", "folder.jpg" })
                if (fs::exists(rootPath / name, ec)) { imagePath = rootPath / name; break; }
        }''')
p.write_text(s)
