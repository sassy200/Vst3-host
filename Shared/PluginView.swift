import SwiftUI
import Combine
import UniformTypeIdentifiers
import AudioToolbox
import os

final class Model: ObservableObject {
    let unit: HostAudioUnit
    let kind: String
    @Published var plugins: [PluginRef] = []
    @Published var params: [AUParameter] = []
    @Published var log = ""
    @Published var tick = 0
    @Published var editor: UIView?
    @Published var loading: String?
    @Published var browsing = false
    /// Set by the floating pill, which owns the info popover.
    var openInfo: (() -> Void)?
    var keyboardVisible = false
    /// Four times a second, for the floating control. Screens are only redrawn when they show live figures.
    let beat = PassthroughSubject<Void, Never>()
    var infoShown = false
    @Published var importing = false
    private var shownError: String?
    private var timer: Timer?

    init(unit: HostAudioUnit) {
        self.unit = unit
        kind = unit.componentDescription.componentType == kAudioUnitType_Effect ? "effects" : "instruments"
        unit.resolver = { name in Storage.list().first { ($0.path as NSString).lastPathComponent == name }?.path }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.params != self.unit.parameterTree?.allParameters ?? [] { self.editor = nil; self.refresh() }
            self.beat.send()
            if self.infoShown || (self.editor == nil && self.unit.pluginPath != nil) { self.tick &+= 1 }
            if self.unit.loadError != self.shownError { self.shownError = self.unit.loadError; self.tick &+= 1 }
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
    func showInfo() { refresh(); openInfo?() }
    func browse() { refresh(); browsing = true }
    /// Takes in whatever was picked and says where each thing went. Large libraries take a while, so it is
    /// done off the main thread.
    func add(_ urls: [URL], done: @escaping (String) -> Void) {
        importing = true
        DispatchQueue.global(qos: .userInitiated).async {
            let lines = urls.map { url -> String in
                do { return try Importer.add(url) } catch { return "\(url.lastPathComponent): \(error.localizedDescription)" }
            }
            DispatchQueue.main.async {
                self.log += lines.map { "import: \($0)\n" }.joined()
                self.importing = false
                done(lines.joined(separator: "\n"))
            }
        }
    }
}

struct PluginView: View {
    @StateObject var model: Model
    @State private var search = ""
    /// Plug-ins whose keyboard setting the user has switched away from the default.
    @AppStorage("keyboardToggled") private var toggled = ""

    private var wantsKeyboard: Bool { KeyboardPreference.wants(model.current?.name, toggled: toggled) }
    // The sliders page has no other way to play, so it always gets the keyboard.
    private var showsKeyboard: Bool { model.kind == "instruments" && (model.editor == nil || wantsKeyboard) }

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
        .sheet(isPresented: $model.browsing) { PluginBrowser(model: model) }
    }

    private func banner(_ text: String) -> some View {
        Button { model.showInfo() } label: {
            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(text).font(.caption).lineLimit(3).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundColor(.black)
            .padding(10)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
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
                Image(systemName: model.kind == "instruments" ? "pianokeys" : "waveform")
                    .font(.system(size: 30, weight: .light))
                    .foregroundColor(Theme.accent)
                    .frame(width: 68, height: 68)
                    .background(Theme.background, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
                Text("No plug-in loaded").font(.title3.weight(.semibold))
                Text(model.kind == "instruments" ? "VST3 INSTRUMENT" : "VST3 EFFECT")
                    .font(.caption2.weight(.semibold))
                    .tracking(1)
                    .foregroundColor(.secondary)
                Button { model.browse() } label: {
                    Text("Browse plug-ins").font(.headline).foregroundColor(Theme.background)
                        .padding(.horizontal, 22).padding(.vertical, 11)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(28)
            .frame(maxWidth: 340)
            .card(radius: 18)
            .padding()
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
            .card()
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

/// Matte black and white, nothing else: the host itself is black, and whatever pops up over it is white, like a Mac menu.
enum Theme {
    private static func pair(_ dark: CGFloat, _ light: CGFloat, alpha: CGFloat = 1) -> Color {
        Color(UIColor { UIColor(white: $0.userInterfaceStyle == .dark ? dark : light, alpha: alpha) })
    }
    static let background = pair(0.055, 1)
    static let panel = pair(0.095, 1)
    static let border = pair(1, 0, alpha: 0.12)
    static let accent = pair(1, 0)
}

extension View {
    /// The elevated card: flat fill with a hairline border.
    func card(radius: CGFloat = 10) -> some View {
        background(Theme.panel, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.border, lineWidth: 1))
    }
}

enum KeyboardPreference {
    /// These draw a keyboard of their own, so ours starts hidden.
    private static let ownKeyboard: Set<String> = ["Vital", "Dexed"]
    private static func names(_ toggled: String) -> Set<String> { Set(toggled.split(separator: "|").map(String.init)) }
    static func wants(_ name: String?, toggled: String) -> Bool {
        ownKeyboard.contains(name ?? "") == names(toggled).contains(name ?? "")
    }
    static func toggle(_ name: String, in toggled: String) -> String {
        var set = names(toggled)
        if set.remove(name) == nil { set.insert(name) }
        return set.sorted().joined(separator: "|")
    }
}

struct PluginBrowser: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("favourites") private var stored = ""
    @State private var search = ""
    @State private var picking: Picking?
    @State private var report: String?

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
                    Section { ForEach(starred) { row($0) } } header: { heading("Favourites") }
                }
                if search.isEmpty {
                    Section {
                        ForEach(makers, id: \.0) { maker, its in
                            NavigationLink { group(maker, its) } label: {
                                HStack {
                                    Image(systemName: its.contains { $0.path == model.unit.pluginPath } ? "folder.fill" : "folder")
                                        .frame(width: 24)
                                    Text(maker)
                                    Spacer()
                                    Text("\(its.count)").font(.caption.monospacedDigit()).foregroundColor(.secondary)
                                }
                            }
                            .listRowBackground(Theme.panel)
                            .listRowSeparatorTint(Theme.border)
                        }
                    } header: { heading(model.kind == "instruments" ? "Instruments" : "Effects") }
                } else {
                    Section { ForEach(found) { row($0) } } header: { heading("Results") }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .overlay { if model.importing { ProgressView("Importing…").padding(24).card() } }
            .interactiveDismissDisabled(model.importing)
            .navigationTitle("Plug-ins")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu("Import") {
                        Button { picking = .files } label: { Label("Files or zip…", systemImage: "doc") }
                        Button { picking = .folder } label: { Label("Folder…", systemImage: "folder") }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) { NavigationLink("Manual") { ManualView() } }
            }
            .sheet(item: $picking) { kind in
                FilePicker(folder: kind == .folder) { urls in model.add(urls) { report = $0 } }
            }
            .alert("Import", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil; model.refresh() } })) {
                Button("OK") {}
            } message: { Text(report ?? "") }
        }
        .preferredColorScheme(.light)
        .tint(Theme.accent)
    }

    /// Makers in alphabetical order, each with its plug-ins.
    private var makers: [(String, [PluginRef])] {
        Dictionary(grouping: found, by: \.maker).map { ($0.key, $0.value) }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }
    private func group(_ maker: String, _ plugins: [PluginRef]) -> some View {
        List { ForEach(plugins) { row($0) } }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .navigationTitle(maker)
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased()).font(.caption2.weight(.semibold)).tracking(1)
    }

    private func row(_ p: PluginRef) -> some View {
        HStack {
            Button {
                dismiss()
                model.load(p)
            } label: {
                HStack {
                    Circle().fill(p.path == model.unit.pluginPath ? Theme.accent : Theme.border).frame(width: 7, height: 7)
                    Text(p.name).foregroundColor(.primary)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                var f = favourites
                if f.remove(key(p)) == nil { f.insert(key(p)) }
                stored = f.sorted().joined(separator: "|")
            } label: {
                Image(systemName: favourites.contains(key(p)) ? "star.fill" : "star")
                    .foregroundColor(favourites.contains(key(p)) ? Theme.accent : .secondary)
            }
            .buttonStyle(.borderless)
        }
        .listRowBackground(Theme.panel)
        .listRowSeparatorTint(Theme.border)
    }
}

/// The numbers shown in the pill and the info popover.
struct Readout {
    let load: String, rate: String, shortRate: String, frames: String, latency: String
    let level: Int  // 0 normal, 1 high, 2 near the limit

    init(_ t: HostTelemetry) {
        load = t.running ? "\(Int((t.load * 100).rounded()))%" : "–"
        let k = t.sampleRate / 1000
        shortRate = (k == k.rounded() ? String(format: "%.0f", k) : String(format: "%.1f", k)) + "k"
        rate = String(format: "%.1f kHz", k)
        frames = "\(t.frames)"
        latency = String(format: "%.1f ms", Double(t.frames) / t.sampleRate * 1000)
        level = t.load >= 0.85 ? 2 : t.load >= 0.6 ? 1 : 0
    }
}

struct InfoPanel: View {
    @ObservedObject var model: Model
    /// Closes the popover, then opens the plug-in list.
    let choose: () -> Void
    @AppStorage("keyboardToggled") private var toggled = ""
    @AppStorage("typingKeyboard") private var typing = false
    @State private var copied = false
    @State private var presetName = ""
    @State private var presetError: String?
    @State private var presets: [String] = []

    var body: some View {
        // model.tick changes four times a second, which keeps these live.
        let t = model.unit.telemetry
        let r = Readout(t)
        ScrollView {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    tile("CPU", r.load, Theme.accent)
                    tile("RATE", r.rate, Theme.accent)
                    tile("BUFFER", r.frames, Theme.accent, note: r.latency)
                    tile("FREE MB", "\(os_proc_available_memory() >> 20)", Theme.accent)
                }
                Button(action: choose) {
                    HStack {
                        Image(systemName: model.kind == "instruments" ? "pianokeys" : "waveform").foregroundColor(Theme.accent)
                        Text(model.current?.name ?? "Choose plug-in").lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    }
                    .padding(12)
                    .card()
                }
                .buttonStyle(.plain)
                if let plugin = model.current?.name { presetCard(plugin) }
                HStack {
                    Text("Tempo")
                    Spacer()
                    Text("\(Int(t.tempo.rounded())) BPM").font(.body.monospacedDigit()).foregroundColor(Theme.accent)
                    if t.hostTempo {
                        Text("from host").font(.caption2).foregroundColor(.secondary)
                    } else {
                        Stepper("Tempo", value: Binding(get: { model.unit.tempo }, set: { model.unit.tempo = $0; model.tick &+= 1 }),
                                in: 20...300, step: 1).labelsHidden()
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .card()
                if model.kind == "instruments" {
                    Button { model.unit.allNotesOff() } label: {
                        Label("Stop all notes", systemImage: "speaker.slash").frame(maxWidth: .infinity).padding(10).card()
                    }
                    .buttonStyle(.plain)
                }
                if model.kind == "instruments", model.editor != nil, let name = model.current?.name {
                    Toggle("On-screen keyboard", isOn: Binding(
                        get: { KeyboardPreference.wants(name, toggled: toggled) },
                        set: { _ in toggled = KeyboardPreference.toggle(name, in: toggled) }))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .card()
                }
                Toggle(isOn: $typing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Typing keyboard")
                        Text("Double-tap a text box in the plug-in to type").font(.caption2).foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .card()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("DIAGNOSTICS").font(.caption2.weight(.semibold)).tracking(1).foregroundColor(.secondary)
                        Spacer()
                        Button(copied ? "Copied" : "Copy all") { UIPasteboard.general.string = model.log; copied = true }
                            .font(.caption)
                    }
                    Text(model.log)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .card()
                Text("Sassy VST3 Host \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                    .font(.caption2).foregroundColor(.secondary)
            }
            .padding(12)
        }
        .background(Theme.background.ignoresSafeArea())
        .preferredColorScheme(.light)
        .tint(Theme.accent)
        .onAppear { model.infoShown = true }
        .onDisappear { model.infoShown = false }
    }

    private func presetCard(_ plugin: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MY PRESETS").font(.caption2.weight(.semibold)).tracking(1).foregroundColor(.secondary)
            HStack {
                TextField("Name (optional)", text: $presetName).disableAutocorrection(true)
                Button("Save") {
                    presetError = Presets.save(model.unit, plugin: plugin, name: presetName)
                    if presetError == nil { presetName = "" }
                    presets = Presets.list(plugin)
                }
                .buttonStyle(.bordered)
            }
            if let presetError { Text(presetError).font(.caption2.weight(.bold)) }
            ForEach(presets, id: \.self) { name in
                HStack {
                    Button { Presets.load(name, plugin: plugin, into: model.unit) } label: {
                        Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button { Presets.delete(name, plugin: plugin); presets = Presets.list(plugin) } label: {
                        Image(systemName: "trash").foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete \(name)")
                }
                .padding(.vertical, 3)
            }
        }
        .padding(12)
        .card()
        .onAppear { presets = Presets.list(plugin) }
        .onChange(of: plugin) { presets = Presets.list($0) }
    }

    private func tile(_ title: String, _ value: String, _ color: Color, note: String? = nil) -> some View {
        VStack(spacing: 3) {
            Text(title).font(.system(size: 9, weight: .medium)).tracking(1).foregroundColor(.secondary)
            Text(value).font(.system(size: 17, weight: .semibold).monospacedDigit()).foregroundColor(color)
                .lineLimit(1).minimumScaleFactor(0.7)
            Text(note ?? " ").font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .card()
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
        .card()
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
        if down { return .gray }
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
