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
# The newer library uses the compiler's own file paths; the window asks for the header of the library it replaced.
for folder in ("plugins/common/ghc", "plugins/editor/src/ghc"):
    (Path(sys.argv[1]) / folder).mkdir(exist_ok=True)
    (Path(sys.argv[1]) / folder / "fs_std.hpp").write_text(
        "#pragma once\n#include <filesystem>\n#include <fstream>\n#include <string>\nnamespace fs {\n"
        "using namespace std::filesystem;\nusing ifstream = std::ifstream;\nusing ofstream = std::ofstream;\n"
        "using fstream = std::fstream;\n}\n")

# On a Mac the window draws in the screen's own colour space, which an iPad does not hand out: every colour
# came out empty and drawing the first button's fade crashed. The iOS branch of the toolkit does the right thing.
p = Path(sys.argv[1]) / "plugins/editor/external/vstgui4/vstgui/lib/platform/mac/macglobals.cpp"
s = p.read_text()
start = s.index("CreateMainDisplayColorSpace ()\n")
head, tail = s[:start], s[start:]
assert "#if TARGET_OS_IPHONE" in tail, "the toolkit changed: the colour patch no longer fits"
p.write_text(head + tail.replace("#if TARGET_OS_IPHONE", "#if 1", 1))
