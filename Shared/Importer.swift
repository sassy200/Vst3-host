import Foundation

enum Importer {
    struct Failure: LocalizedError { let errorDescription: String? }

    static func importPlugin(from src: URL) throws {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        // A Vital bank is a zip of preset and wavetable folders.
        if src.pathExtension.lowercased() == "vitalbank" {
            try unzip(src, to: Storage.vital)
            return
        }
        var bundle = src
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        if src.pathExtension.lowercased() == "zip" {
            try unzip(src, to: temp)
            let all = fm.enumerator(at: temp, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            let banks = all.filter { $0.pathExtension.lowercased() == "vitalbank" }
            if !banks.isEmpty {
                for bank in banks { try unzip(bank, to: Storage.vital) }
                return
            }
            guard let found = all.first(where: { $0.pathExtension == "vst3" }) else { throw Failure(errorDescription: "No .vst3 or .vitalbank in zip") }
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

    private static func unzip(_ zip: URL, to dir: URL) throws {
        let d = try Data(contentsOf: zip, options: .mappedIfSafe)
        let corrupt = Failure(errorDescription: "Corrupt zip")
        // Out-of-range reads return 0; the checks below reject the resulting bad records.
        func n(_ at: Int, _ len: Int) -> Int {
            guard at >= 0, at + len <= d.count else { return 0 }
            var v = 0
            for i in 0..<len { v |= Int(d[d.startIndex + at + i]) << (8 * i) }
            return v
        }
        var end = d.count - 22
        while end >= 0 && n(end, 4) != 0x06054b50 { end -= 1 }
        guard end >= 0 else { throw corrupt }
        var p = n(end + 16, 4)
        for _ in 0..<n(end + 10, 2) {
            guard n(p, 4) == 0x02014b50 else { throw corrupt }
            let method = n(p + 10, 2), size = n(p + 20, 4), nameLen = n(p + 28, 2), local = n(p + 42, 4)
            guard p + 46 + nameLen <= d.count else { throw corrupt }
            let name = String(decoding: d.subdata(in: (p + 46)..<(p + 46 + nameLen)), as: UTF8.self)
            let extra = n(p + 30, 2), comment = n(p + 32, 2)
            p += 46 + nameLen + extra + comment
            if name.hasSuffix("/") || name.split(separator: "/").contains("..") || name.hasPrefix("__MACOSX") { continue }
            let localName = n(local + 26, 2), localExtra = n(local + 28, 2)
            let start = local + 30 + localName + localExtra
            guard start + size <= d.count else { throw corrupt }
            var body = d.subdata(in: start..<(start + size))
            if method == 8 && size > 0 { body = try (body as NSData).decompressed(using: .zlib) as Data }
            let out = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: out)
        }
    }
}
