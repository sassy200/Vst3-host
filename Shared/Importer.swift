import Compression
import Foundation

enum Importer {
    struct Failure: LocalizedError { let errorDescription: String? }

    /// One button for everything picked in Files: plug-ins, Vital's banks and presets, and sample libraries.
    static func add(_ src: URL) throws -> String {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let name = src.lastPathComponent, type = src.pathExtension.lowercased()
        // Vital keeps everything in Music/Vital, as on a Mac. A bank is a zip with that layout inside.
        let vital = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Music/Vital", isDirectory: true)
        if type == "vitalbank" {
            try unzip(src, to: vital)
            return "\(name): added to Vital. Reopen Vital to see it."
        }
        let vitalFolders = ["vital": "Presets", "vitallfo": "LFOs", "vitaltable": "Wavetables"]
        if let folder = vitalFolders[type] {
            try copy(src, into: vital.appendingPathComponent("User/" + folder, isDirectory: true))
            return "\(name): added to Vital. Reopen Vital to see it."
        }
        if type == "vst3" {
            try importPlugin(from: src)
            return imported(name)
        }
        // Everything else is for the Sounds folder, the shared one so that other hosts see it too.
        let sounds = Storage.root.appendingPathComponent("Sounds", isDirectory: true)
        if type == "zip" {
            do {
                try importPlugin(from: src)
                return imported(name)
            } catch let e as Failure where e.errorDescription == noPlugin {
                try unzip(src, to: sounds.appendingPathComponent(src.deletingPathExtension().lastPathComponent, isDirectory: true))
                return "\(name): unpacked into Sounds."
            }
        }
        try fm.createDirectory(at: sounds, withIntermediateDirectories: true)
        try copy(src, into: sounds)
        return "\(name): copied into Sounds."
    }

    private static let noPlugin = "No .vst3 in zip"

    private static func imported(_ name: String) -> String {
        "\(name): added under Imported, but iPadOS only loads it where the app has JIT. Otherwise add it to your \u{201C}My plug-ins\u{201D} draft release and build."
    }

    private static func copy(_ src: URL, into folder: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(src.lastPathComponent)
        try? fm.removeItem(at: dest)
        try fm.copyItem(at: src, to: dest)
    }

    static func importPlugin(from src: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        var bundle = src
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        if src.pathExtension.lowercased() == "zip" {
            try unzip(src, to: temp)
            let all = fm.enumerator(at: temp, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            guard let found = all.first(where: { $0.pathExtension == "vst3" }) else { throw Failure(errorDescription: noPlugin) }
            bundle = found
        }
        let macos = bundle.appendingPathComponent("Contents/MacOS")
        guard let exe = try fm.contentsOfDirectory(at: macos, includingPropertiesForKeys: nil).first else { throw Failure(errorDescription: "No binary") }
        let name = bundle.deletingPathExtension().lastPathComponent
        let dest = Storage.plugins.appendingPathComponent(name + ".framework")
        try? fm.removeItem(at: dest)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        var err = [CChar](repeating: 0, count: 256)
        let capacity = err.count
        guard mp_patch(exe.path, dest.appendingPathComponent(name).path, nil, &err, capacity) == 0 else {
            throw Failure(errorDescription: String(cString: err))
        }
        let res = bundle.appendingPathComponent("Contents/Resources")
        if fm.fileExists(atPath: res.path) { try fm.copyItem(at: res, to: dest.appendingPathComponent("Resources")) }
        let info: NSDictionary = ["CFBundleExecutable": name, "Vst3Name": name, "CFBundleIdentifier": "imported." + UUID().uuidString]
        info.write(to: dest.appendingPathComponent("Info.plist"), atomically: true)
    }

    /// Unpacks a piece at a time, so that a library larger than memory still fits. Reads Zip64, for archives over 4 GB.
    private static func unzip(_ zip: URL, to dir: URL) throws {
        let d = try Data(contentsOf: zip, options: .alwaysMapped)
        let corrupt = Failure(errorDescription: "Corrupt zip")
        // Out-of-range reads return 0; the checks below reject the resulting bad records.
        func n(_ at: Int, _ len: Int) -> Int {
            guard at >= 0, at + len <= d.count else { return 0 }
            var v: UInt64 = 0
            for i in 0..<len { v |= UInt64(d[d.startIndex + at + i]) << (8 * i) }
            return Int(truncatingIfNeeded: v)
        }
        var end = d.count - 22
        while end >= 0 && n(end, 4) != 0x06054b50 { end -= 1 }
        guard end >= 0 else { throw corrupt }
        var p = n(end + 16, 4), entries = n(end + 10, 2)
        if n(end - 20, 4) == 0x07064b50 {
            let big = n(end - 12, 8)
            guard n(big, 4) == 0x06064b50 else { throw corrupt }
            entries = n(big + 32, 8)
            p = n(big + 48, 8)
        }
        let piece = 1 << 20
        for _ in 0..<entries {
            guard n(p, 4) == 0x02014b50 else { throw corrupt }
            let method = n(p + 10, 2), nameLen = n(p + 28, 2), extra = n(p + 30, 2), comment = n(p + 32, 2)
            var size = n(p + 20, 4), full = n(p + 24, 4), local = n(p + 42, 4)
            guard p + 46 + nameLen <= d.count else { throw corrupt }
            let name = String(decoding: d.subdata(in: (p + 46)..<(p + 46 + nameLen)), as: UTF8.self)
            // Values too large for their field are in the Zip64 extra, in this order.
            var at = p + 46 + nameLen
            while at + 4 <= p + 46 + nameLen + extra {
                if n(at, 2) == 1 {
                    var v = at + 4
                    if full == 0xffffffff { full = n(v, 8); v += 8 }
                    if size == 0xffffffff { size = n(v, 8); v += 8 }
                    if local == 0xffffffff { local = n(v, 8) }
                }
                at += 4 + n(at + 2, 2)
            }
            p += 46 + nameLen + extra + comment
            if name.hasSuffix("/") || name.split(separator: "/").contains("..") || name.hasPrefix("__MACOSX") { continue }
            let start = local + 30 + n(local + 26, 2) + n(local + 28, 2)
            guard size >= 0, start + size <= d.count, method == 0 || method == 8 else { throw corrupt }
            let out = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: out.path, contents: nil) else { throw Failure(errorDescription: "Could not write \(name)") }
            let file = try FileHandle(forWritingTo: out)
            defer { try? file.close() }
            let inflate = method == 8 && size > 0 ? try OutputFilter(.decompress, using: .zlib) { data in
                if let data { try file.write(contentsOf: data) }
            } : nil
            for from in stride(from: start, to: start + size, by: piece) {
                try autoreleasepool {
                    let chunk = d.subdata(in: from..<min(from + piece, start + size))
                    if let inflate { try inflate.write(chunk) } else { try file.write(contentsOf: chunk) }
                }
            }
            try inflate?.finalize()
        }
    }
}
