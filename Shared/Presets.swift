import Foundation

/// The user's own saved settings for each plug-in. They live in the shared container, so a sound
/// saved in one of the app, the instrument or the effect can be opened from the others.
enum Presets {
    private static let keys = ["vst3.name", "vst3.component", "vst3.controller"]

    private static func folder(_ plugin: String) -> URL {
        Storage.root.appendingPathComponent("Presets", isDirectory: true).appendingPathComponent(plugin, isDirectory: true)
    }
    private static func file(_ plugin: String, _ name: String) -> URL {
        folder(plugin).appendingPathComponent(name).appendingPathExtension("preset")
    }
    static func list(_ plugin: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(plugin), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "preset" }.map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    /// The loaded plug-in and its settings, ready to write to disk.
    static func capture(_ unit: HostAudioUnit) -> Data? {
        let state = (unit.fullState ?? [:]).filter { keys.contains($0.key) }
        guard state["vst3.component"] != nil else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }
    static func apply(_ data: Data, to unit: HostAudioUnit) {
        guard let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        unit.fullState = state
    }
    /// Saves under the typed name, or "Preset N". Returns why it could not, or nil.
    static func save(_ unit: HostAudioUnit, plugin: String, name: String) -> String? {
        guard let data = capture(unit) else { return "This plug-in gave no settings to save." }
        var title = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        if title.isEmpty {
            let taken = Set(list(plugin))
            var n = 1
            while taken.contains("Preset \(n)") { n += 1 }
            title = "Preset \(n)"
        }
        do {
            try FileManager.default.createDirectory(at: folder(plugin), withIntermediateDirectories: true)
            try data.write(to: file(plugin, title), options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
    static func load(_ name: String, plugin: String, into unit: HostAudioUnit) {
        if let data = try? Data(contentsOf: file(plugin, name)) { apply(data, to: unit) }
    }
    static func delete(_ name: String, plugin: String) {
        try? FileManager.default.removeItem(at: file(plugin, name))
    }
}
