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


# The window project (1.2.3) is older than the library the streaming patch needs: join the two build setups.
def prepend(file, text):
    f = Path(sys.argv[1]) / file
    f.write_text(text + f.read_text())

prepend("library/cmake/SfizzConfig.cmake", "include_guard(GLOBAL)\n")  # both halves include it
prepend("plugins/editor/cmake/Vstgui.cmake", "if(NOT COMMAND gw_target_warn)\nfunction(gw_target_warn)\nendfunction()\nendif()\n")
prepend("plugins/CMakeLists.txt", "if(NOT TARGET sfizz::pugixml)\nadd_library(sfizz_pugixml_alias INTERFACE)\n"
        "target_link_libraries(sfizz_pugixml_alias INTERFACE pugixml::pugixml)\n"
        "add_library(sfizz::pugixml ALIAS sfizz_pugixml_alias)\nendif()\n")
