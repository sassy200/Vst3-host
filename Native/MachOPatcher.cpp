#include "MachOPatcher.h"
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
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

// A function iOS also has, under a name only the shim answers. Both names are the same length.
void rename(uint8_t *at, const std::string &name) {
    if (name == "_dlopen") memcpy(at, "_SHopen", name.size());
    // Shrub's file calls, so the folders it makes in /Library land in the app's own storage (Compat.m).
    static const char *files[][2] = {{"_mkdir", "_SHmkd"}, {"_access", "_SHaces"}, {"_chmod", "_SHchm"},
        {"_fopen", "_SHfop"}, {"_open", "_SHop"}, {"_remove", "_SHremv"}, {"_rename", "_SHrenm"},
        {"_rmdir", "_SHrmd"}, {"_stat", "_SHst"}, {"_statfs", "_SHstfs"}, {"_unlink", "_SHunlk"}, {"_utimes", "_SHutim"}};
    for (auto &f : files)
        if (name == f[0]) memcpy(at, f[1], name.size());
    if (name == "_CFURLCreateFromFSRef") memcpy(at, "_SHURLCreateFromFSRef", name.size());
    if (name == "_CFBundleGetBundleWithIdentifier") memcpy(at, "_SHBundleGetBundleWithIdentifier", name.size());
    if (name == "_CFBundleCopyBundleURL") memcpy(at, "_SHBundleCopyBundleURL", name.size());
}

// There is no OpenGL here. JUCE plug-ins mostly use it only to speed up ordinary drawing, and draw
// the normal way if their context is never attached, so make the function that attaches it return
// at once. Without this their windows stay blank.
bool disableOpenGL(Bytes &b) {
    mach_header_64 h; memcpy(&h, b.data(), sizeof h);
    symtab_command sym{};
    segment_command_64 text{};
    for (size_t p = sizeof h, i = 0; i < h.ncmds && p + sizeof(load_command) <= b.size(); i++) {
        load_command lc; memcpy(&lc, b.data() + p, sizeof lc);
        if (lc.cmdsize < 8 || p + lc.cmdsize > b.size()) return false;
        if (lc.cmd == LC_SYMTAB && lc.cmdsize >= sizeof sym) memcpy(&sym, b.data() + p, sizeof sym);
        if (lc.cmd == LC_SEGMENT_64 && lc.cmdsize >= sizeof text && !strncmp((const char *)b.data() + p + 8, "__TEXT", 16))
            memcpy(&text, b.data() + p, sizeof text);
        p += lc.cmdsize;
    }
    static const char attach[] = "__ZN4juce13OpenGLContext10Attachment6attachEv";
    bool done = false;
    for (uint32_t i = 0; i < sym.nsyms; i++) {
        size_t at = sym.symoff + (size_t)i * sizeof(nlist_64);
        if (at + sizeof(nlist_64) > b.size()) break;
        nlist_64 n; memcpy(&n, b.data() + at, sizeof n);
        size_t name = (size_t)sym.stroff + n.n_un.n_strx;
        if ((n.n_type & N_STAB) || (n.n_type & N_TYPE) != N_SECT || name + sizeof attach > b.size()) continue;
        if (memcmp(b.data() + name, attach, sizeof attach)) continue;
        if (n.n_value < text.vmaddr || n.n_value - text.vmaddr + 4 > text.filesize) continue;
        const uint32_t ret = 0xD65F03C0;
        memcpy(b.data() + text.fileoff + (n.n_value - text.vmaddr), &ret, sizeof ret);
        done = true;
    }
    return done;
}

// dyld rejects duplicate load paths, so each redirected library gets a distinct spelling.
std::string mapPath(const std::string &p, int &shimCount) {
    static const char *gone[] = {"/AppKit.framework", "/Cocoa.framework", "/Carbon.framework", "/OpenGL.framework",
        "/ApplicationServices.framework", "/IOKit.framework", "/DiscRecording.framework", "/AudioUnit.framework"};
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
        rename(base + s, name);
        base[at] = 0xFE;  // BIND_SPECIAL_DYLIB_FLAT_LOOKUP (-2)
        if (h.imports_format == 3) base[at + 1] = 0xFF;
    }
}

// LC_DYLD_INFO binaries: the library ordinal is opcode-stream state, not a field per import.
size_t skipLeb(const Bytes &b, size_t i) { while (i < b.size() && (b[i++] & 0x80)) {} return i; }

// Points each symbol in `flat` at flat lookup. Lazy streams keep their size, because stub helpers
// hold offsets into them; the normal bind stream is rebuilt and may grow.
bool rebind(const Bytes &in, const std::set<std::string> &flat, bool lazy, Bytes &out) {
    Bytes ordinal;               // the ordinal opcode in force in the original stream
    size_t ordinalAt = 0;        // where it was written to `out`
    bool forced = false;         // `out` is currently on flat lookup
    const uint8_t FLAT = BIND_OPCODE_SET_DYLIB_SPECIAL_IMM | 0x0E;  // -2
    for (size_t i = 0; i < in.size();) {
        uint8_t op = in[i] & BIND_OPCODE_MASK;
        size_t end = i + 1;
        if (op == BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM) {
            while (end < in.size() && in[end]) end++;
            if (end >= in.size()) return false;
            std::string name((const char *)in.data() + i + 1, end - i - 1);
            end++;
            bool want = flat.count(name) != 0;
            if (lazy) {
                if (want) {
                    if (ordinal.empty()) return false;
                    out[ordinalAt] = FLAT;
                    // The rest of a longer opcode is filled by saying the same again: newer dyld
                    // refuses anything else here that does not belong in a lazy stream.
                    for (size_t k = 1; k < ordinal.size(); k++) out[ordinalAt + k] = FLAT;
                }
            } else if (want && !forced) {
                out.push_back(FLAT); forced = true;
            } else if (!want && forced) {
                out.insert(out.end(), ordinal.begin(), ordinal.end()); forced = false;
            }
        } else if (op == BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB || op == BIND_OPCODE_SET_ADDEND_SLEB ||
                   op == BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB || op == BIND_OPCODE_ADD_ADDR_ULEB ||
                   op == BIND_OPCODE_DO_BIND_ADD_ADDR_ULEB) {
            end = skipLeb(in, end);
        } else if (op == BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB) {
            end = skipLeb(in, skipLeb(in, end));
        } else if (op > BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB) {
            return false;        // threaded binds (arm64e) are not handled
        }
        if (op == BIND_OPCODE_SET_DYLIB_ORDINAL_IMM || op == BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB ||
            op == BIND_OPCODE_SET_DYLIB_SPECIAL_IMM) {
            ordinal.assign(in.begin() + i, in.begin() + end);
            ordinalAt = out.size(); forced = false;
        }
        out.insert(out.end(), in.begin() + i, in.begin() + end);
        if (op == BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM) {
            std::string name((const char *)in.data() + i + 1);
            if (flat.count(name)) rename(out.data() + out.size() - (end - i) + 1, name);
        }
        i = end;
    }
    return true;
}

// Rewrites the bind streams, shifting everything after them in __LINKEDIT if the bind stream grew.
// Also drops the old code signature; the bundle is signed again at packaging time.
const char *retargetOpcodes(Bytes &b, const std::set<std::string> &flat) {
    mach_header_64 h; memcpy(&h, b.data(), sizeof h);
    size_t info = 0, linkedit = 0, sig = 0;
    for (size_t p = sizeof h, i = 0; i < h.ncmds; i++) {
        load_command lc; memcpy(&lc, b.data() + p, sizeof lc);
        if (lc.cmd == LC_DYLD_INFO || lc.cmd == LC_DYLD_INFO_ONLY) info = p;
        if (lc.cmd == LC_CODE_SIGNATURE) sig = p;
        if (lc.cmd == LC_SEGMENT_64 && !strncmp((const char *)b.data() + p + 8, "__LINKEDIT", 16)) linkedit = p;
        p += lc.cmdsize;
    }
    if (!info || !linkedit) return "symbols need flat lookup but binary has no bind information";

    dyld_info_command d; memcpy(&d, b.data() + info, sizeof d);
    if ((uint64_t)d.bind_off + d.bind_size > b.size() || (uint64_t)d.lazy_bind_off + d.lazy_bind_size > b.size())
        return "bind information out of range";
    Bytes bind, lazy;
    if (!rebind(Bytes(b.begin() + d.bind_off, b.begin() + d.bind_off + d.bind_size), flat, false, bind) ||
        !rebind(Bytes(b.begin() + d.lazy_bind_off, b.begin() + d.lazy_bind_off + d.lazy_bind_size), flat, true, lazy))
        return "unsupported bind opcodes";
    std::copy(lazy.begin(), lazy.end(), b.begin() + d.lazy_bind_off);

    segment_command_64 seg; memcpy(&seg, b.data() + linkedit, sizeof seg);
    if (sig) {
        linkedit_data_command s; memcpy(&s, b.data() + sig, sizeof s);
        if (s.dataoff < seg.fileoff || s.dataoff > b.size()) return "bad code signature offset";
        b.resize(s.dataoff);
        // Remove the load command: close the gap and zero the freed tail.
        size_t end = sizeof h + h.sizeofcmds;
        memmove(b.data() + sig, b.data() + sig + s.cmdsize, end - sig - s.cmdsize);
        memset(b.data() + end - s.cmdsize, 0, s.cmdsize);
        h.ncmds--; h.sizeofcmds -= s.cmdsize;
        memcpy(b.data(), &h, sizeof h);
        if (info > sig) info -= s.cmdsize;
        if (linkedit > sig) linkedit -= s.cmdsize;
    }

    uint32_t start = d.bind_off, oldEnd = d.bind_off + d.bind_size, delta = 0;
    if (bind.size() > d.bind_size) delta = (uint32_t)((bind.size() - d.bind_size + 7) & ~size_t(7));
    bind.resize(d.bind_size + delta, 0);
    b.erase(b.begin() + start, b.begin() + oldEnd);
    b.insert(b.begin() + start, bind.begin(), bind.end());

    auto shift = [&](uint32_t &off) { if (off >= oldEnd) off += delta; };
    size_t stringsEnd = 0;
    for (size_t p = sizeof h, i = 0; i < h.ncmds; i++) {
        load_command lc; memcpy(&lc, b.data() + p, sizeof lc);
        uint8_t *at = b.data() + p;
        if (p == info) {
            d.bind_size += delta;
            shift(d.rebase_off); shift(d.weak_bind_off); shift(d.lazy_bind_off); shift(d.export_off);
            memcpy(at, &d, sizeof d);
        } else if (lc.cmd == LC_SYMTAB) {
            symtab_command s; memcpy(&s, at, sizeof s);
            shift(s.symoff); shift(s.stroff); memcpy(at, &s, sizeof s);
            stringsEnd = (size_t)s.stroff + s.strsize;
        } else if (lc.cmd == LC_DYSYMTAB) {
            dysymtab_command s; memcpy(&s, at, sizeof s);
            shift(s.tocoff); shift(s.modtaboff); shift(s.extrefsymoff); shift(s.indirectsymoff);
            shift(s.extreloff); shift(s.locreloff); memcpy(at, &s, sizeof s);
        } else if (lc.cmd == LC_FUNCTION_STARTS || lc.cmd == LC_DATA_IN_CODE || lc.cmd == LC_SEGMENT_SPLIT_INFO) {
            linkedit_data_command s; memcpy(&s, at, sizeof s);
            shift(s.dataoff); memcpy(at, &s, sizeof s);
        }
        p += lc.cmdsize;
    }
    // Drop the padding that preceded the signature: the string table must end __LINKEDIT.
    if (sig && stringsEnd && stringsEnd < b.size() && b.size() - stringsEnd < 16) b.resize(stringsEnd);
    seg.filesize = b.size() - seg.fileoff;
    seg.vmsize = (seg.filesize + 0x3fff) & ~uint64_t(0x3fff);
    memcpy(b.data() + linkedit, &seg, sizeof seg);
    return nullptr;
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
    if (disableOpenGL(b)) printf("OpenGL drawing turned off\n");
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
    if (sizeof h + cmds.size() > limit) return fail(err, errLen, "not enough header padding");
    size_t oldEnd = sizeof h + h.sizeofcmds;
    if (oldEnd > sizeof h + cmds.size()) memset(b.data() + sizeof h + cmds.size(), 0, oldEnd - sizeof h - cmds.size());
    h.sizeofcmds = (uint32_t)cmds.size();
    memcpy(b.data(), &h, sizeof h);
    memcpy(b.data() + sizeof h, cmds.data(), cmds.size());
    if (!flat.empty() && !chained)
        if (const char *e = retargetOpcodes(b, flat)) return fail(err, errLen, e);
    std::ofstream o(out, std::ios::binary | std::ios::trunc);
    o.write((const char *)b.data(), b.size());
    return o ? 0 : fail(err, errLen, "write failed");
}
