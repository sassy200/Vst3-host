import Foundation

struct PluginRef: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let kind: String  // "instruments", "effects" or "imported"
    let maker: String
}

enum Storage {
    /// AltStore and SideStore rename App Groups and list the real ids under ALTAppGroups.
    static var root: URL {
        let groups = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []) + ["group.com.sassy200.vst3host"]
        for g in groups {
            if let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) { return u }
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var plugins: URL {
        let u = root.appendingPathComponent("Plugins", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var appBundle: URL {
        let u = Bundle.main.bundleURL
        return u.pathExtension == "appex" ? u.deletingLastPathComponent().deletingLastPathComponent() : u
    }
    static func list() -> [PluginRef] {
        var out: [PluginRef] = []
        let fm = FileManager.default
        for dir in [appBundle.appendingPathComponent("Frameworks"), plugins] {
            for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                guard let info = NSDictionary(contentsOf: u.appendingPathComponent("Info.plist")),
                      let name = info["Vst3Name"] as? String, let exe = info["CFBundleExecutable"] as? String else { continue }
                out.append(PluginRef(name: name, path: u.appendingPathComponent(exe).path, kind: info["Vst3Kind"] as? String ?? "imported",
                                     maker: info["Vst3Maker"] as? String ?? "Imported"))
            }
        }
        return out.sorted { $0.name < $1.name }
    }
}
