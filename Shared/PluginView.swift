import SwiftUI
import UniformTypeIdentifiers
import AudioToolbox

final class Model: ObservableObject {
    let unit: HostAudioUnit
    let kind: String
    @Published var plugins: [PluginRef] = []
    @Published var params: [AUParameter] = []
    @Published var log = ""
    @Published var tick = 0
    @Published var editor: UIView?
    @Published var loading: String?
    @Published var showingInfo = false
    var keyboardVisible = false
    private var timer: Timer?

    init(unit: HostAudioUnit) {
        self.unit = unit
        kind = unit.componentDescription.componentType == kAudioUnitType_Effect ? "effects" : "instruments"
        unit.resolver = { name in Storage.list().first { ($0.path as NSString).lastPathComponent == name }?.path }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.params != self.unit.parameterTree?.allParameters ?? [] { self.editor = nil; self.refresh() }
            self.tick &+= 1
        }
    }
    deinit { timer?.invalidate() }

    var current: PluginRef? { plugins.first { $0.path == unit.pluginPath } }

    func refresh() {
        plugins = Storage.list().filter { $0.kind == kind || $0.kind == "imported" }
        params = unit.parameterTree?.allParameters ?? []
        log = unit.diagnostics + "storage: \(Storage.root.path)\n"
    }
    /// Loads a plug-in picked by the user and shows its window.
    func load(_ p: PluginRef) {
        closeEditor()
        loading = p.name
        // Give the spinner a moment to appear: loading blocks the main thread.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let ok = self.unit.loadPlugin(at: p.path)
            self.refresh()
            self.loading = nil
            if ok { self.openEditor() }
        }
    }
    func openEditor() { editor = unit.openEditor(); refresh() }
    func closeEditor() { unit.closeEditor(); editor = nil }
    func toggleView() {
        guard unit.pluginPath != nil, loading == nil else { return }
        if editor == nil { openEditor() } else { closeEditor() }
    }
    func showInfo() { refresh(); showingInfo = true }
    func add(_ url: URL) {
        do { try Importer.importPlugin(from: url); refresh() } catch { log += "import: \(error.localizedDescription)\n" }
    }
}

struct PluginView: View {
    @StateObject var model: Model
    @State private var browsing = false
    /// Set when the info sheet should be followed by the plug-in list.
    @State private var browseNext = false
    @State private var search = ""
    /// Plug-ins whose keyboard setting the user has switched away from the default.
    @AppStorage("keyboardToggled") private var toggled = ""

    /// These draw a keyboard of their own, so ours starts hidden.
    private static let ownKeyboard: Set<String> = ["Vital", "Dexed"]
    private var toggledNames: Set<String> { Set(toggled.split(separator: "|").map(String.init)) }
    private var wantsKeyboard: Bool {
        let name = model.current?.name ?? ""
        return Self.ownKeyboard.contains(name) == toggledNames.contains(name)
    }
    // The sliders page has no other way to play, so it always gets the keyboard.
    private var showsKeyboard: Bool { model.kind == "instruments" && (model.editor == nil || wantsKeyboard) }

    private func toggleKeyboard() {
        guard let name = model.current?.name else { return }
        var names = toggledNames
        if names.remove(name) == nil { names.insert(name) }
        toggled = names.sorted().joined(separator: "|")
    }

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.unit.loadError { banner(error) }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsKeyboard { Keyboard(unit: model.unit) }
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .onAppear { model.keyboardVisible = showsKeyboard }
        .onChange(of: showsKeyboard) { model.keyboardVisible = $0 }
        .sheet(isPresented: $browsing) { PluginBrowser(model: model) }
        .sheet(isPresented: $model.showingInfo, onDismiss: {
            if browseNext { browseNext = false; browsing = true }
        }) {
            DiagnosticsView(model: model,
                            choose: { browseNext = true; model.showingInfo = false },
                            keyboard: model.kind == "instruments" && model.editor != nil
                                ? Binding(get: { wantsKeyboard }, set: { if $0 != wantsKeyboard { toggleKeyboard() } })
                                : nil)
        }
    }

    private func banner(_ text: String) -> some View {
        Button { model.showInfo() } label: {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(text).font(.caption).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundColor(.white)
            .padding(10)
            .background(Color.red.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.horizontal, 10)
    }

    @ViewBuilder private var content: some View {
        if let name = model.loading {
            ProgressView("Loading \(name)…")
        } else if let editor = model.editor {
            EditorView(content: editor).id(ObjectIdentifier(editor)).ignoresSafeArea()
        } else if model.unit.pluginPath == nil {
            VStack(spacing: 14) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 44)).foregroundColor(.secondary)
                Text("No plug-in loaded").font(.title3)
                Button("Browse plug-ins") { model.refresh(); browsing = true }.buttonStyle(.borderedProminent)
            }
        } else {
            sliders
        }
    }

    private var shownParams: [AUParameter] {
        search.isEmpty ? model.params : model.params.filter { $0.displayName.localizedCaseInsensitiveContains(search) }
    }

    private var sliders: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Find a control", text: $search).disableAutocorrection(true)
            }
            .padding(8)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 90)
            .padding(.top, 6)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 10)], spacing: 10) {
                    ForEach(shownParams, id: \.address) { ParameterRow(model: model, parameter: $0) }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 44)
            }
        }
    }
}

enum Theme {
    static let background = Color(red: 0.07, green: 0.08, blue: 0.10)
    static let panel = Color(red: 0.13, green: 0.14, blue: 0.18)
    static let accent = Color(red: 0.25, green: 0.78, blue: 0.85)
}

struct PluginBrowser: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("favourites") private var stored = ""
    @State private var search = ""
    @State private var importing = false

    private func key(_ p: PluginRef) -> String { (p.path as NSString).lastPathComponent }
    private var favourites: Set<String> { Set(stored.split(separator: "|").map(String.init)) }
    private var found: [PluginRef] {
        let all = model.plugins.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                let starred = found.filter { favourites.contains(key($0)) }
                if !starred.isEmpty {
                    Section("Favourites") { ForEach(starred) { row($0) } }
                }
                Section(model.kind == "instruments" ? "Instruments" : "Effects") {
                    ForEach(found.filter { !favourites.contains(key($0)) }) { row($0) }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Plug-ins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) { Button("Import…") { importing = true } }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .zip, .bundle, .package]) { r in
                if case .success(let u) = r { model.add(u) }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func row(_ p: PluginRef) -> some View {
        HStack {
            Button {
                dismiss()
                model.load(p)
            } label: {
                HStack {
                    Text(p.name).foregroundColor(.primary)
                    Spacer()
                    if p.path == model.unit.pluginPath { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                var f = favourites
                if f.remove(key(p)) == nil { f.insert(key(p)) }
                stored = f.sorted().joined(separator: "|")
            } label: {
                Image(systemName: favourites.contains(key(p)) ? "star.fill" : "star").foregroundColor(.yellow)
            }
            .buttonStyle(.borderless)
        }
    }
}

struct DiagnosticsView: View {
    @ObservedObject var model: Model
    let choose: () -> Void
    let keyboard: Binding<Bool>?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    Button(action: choose) {
                        Label(model.current?.name ?? "Choose plug-in",
                              systemImage: model.kind == "instruments" ? "pianokeys" : "waveform")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    if let keyboard = keyboard { Toggle("On-screen keyboard", isOn: keyboard) }
                }
                .padding([.horizontal, .top])
                Text(model.log)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Info")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(copied ? "Copied" : "Copy all") { UIPasteboard.general.string = model.log; copied = true }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Scales the plug-in's fixed-size window to fit the space available.
final class FitView: UIView {
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let child = subviews.first, child.bounds.width > 0, child.bounds.height > 0 else { return }
        let s = min(bounds.width / child.bounds.width, bounds.height / child.bounds.height)
        child.transform = CGAffineTransform(scaleX: s, y: s)
        child.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }
}

struct EditorView: UIViewRepresentable {
    let content: UIView
    func makeUIView(context: Context) -> FitView {
        let v = FitView()
        v.clipsToBounds = true
        v.addSubview(content)
        return v
    }
    func updateUIView(_ v: FitView, context: Context) { v.setNeedsLayout() }
}

struct ParameterRow: View {
    @ObservedObject var model: Model
    let parameter: AUParameter
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(parameter.displayName).font(.caption).lineLimit(1)
                Spacer()
                Text("\(Int((parameter.value * 100).rounded()))%").font(.caption.monospacedDigit()).foregroundColor(.secondary)
            }
            Slider(value: Binding<Double>(get: { Double(parameter.value) },
                                          set: { parameter.value = AUValue($0); model.tick &+= 1 }), in: 0...1)
        }
        .padding(10)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Keyboard: View {
    let unit: HostAudioUnit
    @State private var octave = 4
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Button { octave = max(octave - 1, 1) } label: { Image(systemName: "minus").frame(width: 20, height: 28) }
                Text("C\(octave)").font(.caption.monospacedDigit())
                Button { octave = min(octave + 1, 7) } label: { Image(systemName: "plus").frame(width: 20, height: 28) }
            }
            .buttonStyle(.bordered)
            HStack(spacing: 2) {
                ForEach(0..<25, id: \.self) { i in Key(unit: unit, note: UInt8((octave + 1) * 12 + i)) }
            }
            .id(octave)
        }
        .frame(height: 48)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

struct Key: View {
    let unit: HostAudioUnit
    let note: UInt8
    @State private var down = false
    private var color: Color {
        if down { return .accentColor }
        return [1, 3, 6, 8, 10].contains(Int(note) % 12) ? .black : .white
    }
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(color)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; unit.sendMIDI(0x90, data1: note, data2: 100) } }
                .onEnded { _ in down = false; unit.sendMIDI(0x80, data1: note, data2: 0) })
            .onDisappear { if down { unit.sendMIDI(0x80, data1: note, data2: 0) } }
    }
}
