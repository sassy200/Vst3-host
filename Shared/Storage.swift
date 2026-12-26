import Foundation

struct PluginRef: Identifiable, Hashable {
    var id: String { path }
    let name: String
    let path: String
    let kind: String  // "instruments", "effects" or "imported"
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
    private static var localVital: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Vital", isDirectory: true)
    }
    /// Where Vital keeps its presets. Resolved, so writes go through the link into the shared folder.
    static var vital: URL {
        try? FileManager.default.createDirectory(at: localVital, withIntermediateDirectories: true)
        return localVital.resolvingSymlinksInPath()
    }
    /// The app and each Audio Unit have their own Music folder. Link Vital's to one in the App Group.
    static func shareContent() {
        let fm = FileManager.default
        // Without an App Group there is nowhere all of them can reach.
        guard root != fm.urls(for: .documentDirectory, in: .userDomainMask)[0] else { return }
        let local = localVital
        let shared = root.appendingPathComponent("Content/Vital", isDirectory: true)
        try? fm.createDirectory(at: shared, withIntermediateDirectories: true)
        if let destination = try? fm.destinationOfSymbolicLink(atPath: local.path) {
            if destination == shared.path { return }
            try? fm.removeItem(at: local)  // only the old link: the App Group's path can change on reinstall
        }
        try? fm.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: local.path) {
            merge(local, into: shared)
            if isEmpty(local) {
                try? fm.removeItem(at: local)
            } else {
                // Files that exist in both places are set aside, not deleted.
                let aside = local.deletingLastPathComponent().appendingPathComponent("Vital old " + UUID().uuidString)
                try? fm.moveItem(at: local, to: aside)
            }
        }
        try? fm.createSymbolicLink(at: local, withDestinationURL: shared)
    }
    private static func isEmpty(_ folder: URL) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? false
    }
    private static func merge(_ from: URL, into to: URL) {
        let fm = FileManager.default
        for item in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? [] {
            let target = to.appendingPathComponent(item.lastPathComponent)
            if !fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: item, to: target)
            } else if item.hasDirectoryPath {
                merge(item, into: target)
                if isEmpty(item) { try? fm.removeItem(at: item) }
            }
        }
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
                out.append(PluginRef(name: name, path: u.appendingPathComponent(exe).path, kind: info["Vst3Kind"] as? String ?? "imported"))
            }
        }
        return out.sorted { $0.name < $1.name }
    }
}
