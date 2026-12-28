import SwiftUI

/// The built-in manual. It lists whatever is installed, so new plug-ins show up by themselves.
/// Write-ups are Shared/Manual/guide-<key>.txt and pictures shot-<key>.jpg, where <key> is
/// the framework's name without "VST_".
struct ManualView: View {
    @State private var search = ""
    private let all = Storage.list()

    static func key(_ p: PluginRef) -> String {
        let file = (p.path as NSString).lastPathComponent
        return file.hasPrefix("VST_") ? String(file.dropFirst(4)) : file
    }
    static func guide(_ p: PluginRef) -> URL? { Bundle.main.url(forResource: "guide-" + key(p), withExtension: "txt") }

    private var makers: [(String, [PluginRef])] {
        let found = search.isEmpty ? all : all.filter { "\($0.name) \($0.maker)".localizedCaseInsensitiveContains(search) }
        return Dictionary(grouping: found, by: \.maker)
            .map { ($0.key, $0.value.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        List {
            ForEach(makers, id: \.0) { maker, plugins in
                Section {
                    ForEach(plugins) { p in
                        NavigationLink { GuideView(plugin: p) } label: {
                            HStack {
                                Text(p.name)
                                Spacer()
                                if Self.guide(p) != nil { Image(systemName: "book.fill").foregroundColor(Theme.accent) }
                            }
                        }
                        .listRowBackground(Theme.panel)
                    }
                } header: { Text(maker) }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
        .navigationTitle("Manual")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One plug-in's page: its window, then the write-up.
struct GuideView: View {
    let plugin: PluginRef

    private var picture: UIImage? {
        Bundle.main.url(forResource: "shot-" + ManualView.key(plugin), withExtension: "jpg")
            .flatMap { UIImage(contentsOfFile: $0.path) }
    }
    private var lines: [String] {
        guard let url = ManualView.guide(plugin), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return ["\(plugin.name) by \(plugin.maker).", "The full guide for this plug-in has not been written yet."]
        }
        return text.components(separatedBy: "\n")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if let picture = picture {
                    Image(uiImage: picture).resizable().scaledToFit().card().frame(maxWidth: 640)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationTitle(plugin.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Just enough Markdown: "## " and "### " headings, "- " bullets, **bold**.
    @ViewBuilder private func row(_ line: String) -> some View {
        if line.hasPrefix("## ") {
            Text(line.dropFirst(3)).font(.title3.weight(.semibold)).foregroundColor(Theme.accent).padding(.top, 12)
        } else if line.hasPrefix("### ") {
            Text(line.dropFirst(4)).font(.headline).padding(.top, 6)
        } else if line.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundColor(.secondary)
                Text(inline(String(line.dropFirst(2))))
            }
        } else if !line.isEmpty {
            Text(inline(line))
        }
    }
    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s)) ?? AttributedString(s)
    }
}
