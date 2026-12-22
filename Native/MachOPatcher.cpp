#include "MachOPatcher.h"
#include <mach-o/loader.h>
#include <mach-o/fat.h>
#include <mach-o/fixup-chains.h>
#include <libkern/OSByteOrder.h>
#include <cstdio>
#include <cstring>
#include <cstdint>
#include <fstream>
#include <iterator>
#include <set>
#include <string>
#include <vector>

namespace {
using Bytes = std::vector<uint8_t>;

int fail(char *err, size_t n, const char *m) { if (err) snprintf(err, n, "%s", m); return 1; }

bool thinArm64(Bytes &b) {
    if (b.size() < sizeof(mach_header_64)) return false;
    uint32_t magic; memcpy(&magic, b.data(), 4);
    if (OSSwapBigToHostInt32(magic) == FAT_MAGIC) {
        uint32_t n = OSReadBigInt32(b.data(), 4);
        for (uint32_t i = 0; i < n && 8 + (i + 1) * sizeof(fat_arch) <= b.size(); i++) {
            size_t a = 8 + i * sizeof(fat_arch);
            uint32_t cpu = OSReadBigInt32(b.data(), a), sub = OSReadBigInt32(b.data(), a + 4) & 0xffffff;
            uint64_t off = OSReadBigInt32(b.data(), a + 8), size = OSReadBigInt32(b.data(), a + 12);
            if (cpu == CPU_TYPE_ARM64 && sub == CPU_SUBTYPE_ARM64_ALL && off + size <= b.size() && size >= sizeof(mach_header_64)) {
                b = Bytes(b.begin() + off, b.begin() + off + size);
                return true;
            }
        }
        return false;
    }
    mach_header_64 h; memcpy(&h, b.data(), sizeof h);
    return h.magic == MH_MAGIC_64 && h.cputype == CPU_TYPE_ARM64;
}

// dyld rejects duplicate load paths, so each redirected library gets a distinct spelling.
std::string mapPath(const std::string &p, int &shimCount) {
    static const char *gone[] = {"/AppKit.framework", "/Cocoa.framework", "/Carbon.framework", "/OpenGL.framework",
        "/ApplicationServices.framework", "/IOKit.framework", "/DiscRecording.framework"};
    for (auto g : gone)
        if (p.find(g) != std::string::npos) {
            std::string s = "@rpath/";
            for (int i = 0; i < shimCount; i++) s += "./";
            shimCount++;
            return s + "MacOSShim.framework/MacOSShim";
        }
    auto v = p.find(".framework/Versions/");
    if (v != std::string::npos) return p.substr(0, v + 11) + p.substr(p.rfind('/') + 1);
    return p;
}

void retarget(Bytes &b, uint32_t off, uint32_t size, const std::set<std::string> &flat) {
    if ((uint64_t)off + size > b.size() || size < sizeof(dyld_chained_fixups_header)) return;
    uint8_t *base = b.data() + off;
    dyld_chained_fixups_header h; memcpy(&h, base, sizeof h);
    size_t stride = h.imports_format == 1 ? 4 : h.imports_format == 2 ? 8 : 16;
    for (uint32_t i = 0; i < h.imports_count; i++) {
        size_t at = h.imports_offset + i * stride;
        if (at + stride > size) return;
        uint64_t raw = 0; memcpy(&raw, base + at, h.imports_format == 3 ? 8 : 4);
        uint32_t nameOff = h.imports_format == 3 ? (uint32_t)(raw >> 32) : (uint32_t)(raw >> 9);
        size_t s = (size_t)h.symbols_offset + nameOff;
        if (s >= size) continue;
        std::string name((const char *)base + s, strnlen((const char *)base + s, size - s));
        if (!flat.count(name)) continue;
        base[at] = 0xFE;  // BIND_SPECIAL_DYLIB_FLAT_LOOKUP (-2)
        if (h.imports_format == 3) base[at + 1] = 0xFF;
    }
}
}

extern "C" int mp_patch(const char *in, const char *out, const char *flatList, char *err, size_t errLen) {
    std::ifstream f(in, std::ios::binary);
    if (!f) return fail(err, errLen, "cannot open input");
    Bytes b((std::istreambuf_iterator<char>(f)), std::istreambuf_iterator<char>());
    if (!thinArm64(b)) return fail(err, errLen, "no arm64 (non-arm64e) Mach-O slice");

    std::set<std::string> flat;
    if (flatList) { std::ifstream l(flatList); std::string s; while (std::getline(l, s)) if (!s.empty()) flat.insert(s); }

    mach_header_64 h; memcpy(&h, b.data(), sizeof h);
    if (sizeof h + (uint64_t)h.sizeofcmds > b.size()) return fail(err, errLen, "truncated load commands");
    Bytes cmds;
    size_t p = sizeof h, limit = b.size();
    int shim = 0; bool tagged = false, chained = false;
    for (uint32_t i = 0; i < h.ncmds; i++) {
        if (p + sizeof(load_command) > sizeof h + h.sizeofcmds) return fail(err, errLen, "bad ncmds");
        load_command lc; memcpy(&lc, b.data() + p, sizeof lc);
        if (lc.cmdsize < 8 || p + lc.cmdsize > sizeof h + h.sizeofcmds) return fail(err, errLen, "bad cmdsize");
        Bytes c(b.begin() + p, b.begin() + p + lc.cmdsize);
        if (lc.cmd == LC_SEGMENT_64) {
            segment_command_64 s; memcpy(&s, c.data(), sizeof s);
            for (uint32_t j = 0; j < s.nsects && sizeof s + (j + 1) * sizeof(section_64) <= c.size(); j++) {
                section_64 sec; memcpy(&sec, c.data() + sizeof s + j * sizeof sec, sizeof sec);
                if (sec.offset && sec.offset < limit) limit = sec.offset;
            }
        } else if (lc.cmd == LC_BUILD_VERSION) {
            auto *v = (build_version_command *)c.data();
            v->platform = PLATFORM_IOS; v->minos = 0x00100000; v->sdk = 0x00100000; tagged = true;
        } else if (lc.cmd == LC_VERSION_MIN_MACOSX) {
            auto *v = (version_min_command *)c.data();
            v->cmd = LC_VERSION_MIN_IPHONEOS; v->version = v->sdk = 0x00100000; tagged = true;
        } else if (lc.cmd == LC_LOAD_DYLIB || lc.cmd == LC_LOAD_WEAK_DYLIB || lc.cmd == LC_REEXPORT_DYLIB || lc.cmd == LC_LOAD_UPWARD_DYLIB) {
            dylib_command d; memcpy(&d, c.data(), sizeof d);
            uint32_t no = d.dylib.name.offset;
            if (no >= c.size()) return fail(err, errLen, "bad dylib name");
            std::string old((const char *)c.data() + no, strnlen((const char *)c.data() + no, c.size() - no));
            std::string nw = mapPath(old, shim);
            if (nw != old) {
                size_t need = (no + nw.size() + 1 + 7) & ~size_t(7);
                if (need > c.size()) c.resize(need, 0);
                memset(c.data() + no, 0, c.size() - no);
                memcpy(c.data() + no, nw.data(), nw.size());
                ((dylib_command *)c.data())->cmdsize = (uint32_t)c.size();
            }
        } else if (lc.cmd == LC_DYLD_CHAINED_FIXUPS) {
            linkedit_data_command l; memcpy(&l, c.data(), sizeof l);
            chained = true;
            retarget(b, l.dataoff, l.datasize, flat);
        }
        cmds.insert(cmds.end(), c.begin(), c.end());
        p += lc.cmdsize;
    }
    if (!tagged) return fail(err, errLen, "no platform load command");
    if (!flat.empty() && !chained) return fail(err, errLen, "symbols need flat lookup but binary has no chained fixups");
    if (sizeof h + cmds.size() > limit) return fail(err, errLen, "not enough header padding");
    size_t oldEnd = sizeof h + h.sizeofcmds;
    if (oldEnd > sizeof h + cmds.size()) memset(b.data() + sizeof h + cmds.size(), 0, oldEnd - sizeof h - cmds.size());
    h.sizeofcmds = (uint32_t)cmds.size();
    memcpy(b.data(), &h, sizeof h);
    memcpy(b.data() + sizeof h, cmds.data(), cmds.size());
    std::ofstream o(out, std::ios::binary | std::ios::trunc);
    o.write((const char *)b.data(), b.size());
    return o ? 0 : fail(err, errLen, "write failed");
}
