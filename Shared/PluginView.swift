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
    func refresh() {
        plugins = Storage.list().filter { $0.kind == kind || $0.kind == "imported" }
        params = unit.parameterTree?.allParameters ?? []
        log = unit.diagnostics + "storage: \(Storage.root.path)\n"
    }
    func load(_ p: PluginRef) { closeEditor(); _ = unit.loadPlugin(at: p.path); refresh() }
    func openEditor() { editor = unit.openEditor(); refresh() }
    func closeEditor() { unit.closeEditor(); editor = nil }
    func add(_ url: URL) {
        do { try Importer.importPlugin(from: url); refresh() } catch { log += "import: \(error.localizedDescription)\n" }
    }
}

struct PluginView: View {
    @StateObject var model: Model
    @State private var importing = false

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Menu(model.unit.pluginPath.map { ($0 as NSString).lastPathComponent } ?? "Choose plug-in") {
                    ForEach(model.plugins) { p in Button(p.name) { model.load(p) } }
                }
                Spacer()
                if model.editor != nil {
                    Button("Sliders") { model.closeEditor() }
                } else if model.unit.pluginPath != nil {
                    Button("Plug-in window") { model.openEditor() }
                }
                Button("Import .vst3…") { importing = true }
            }
            if let error = model.unit.loadError {
                Text(error).font(.caption).foregroundColor(.red).textSelection(.enabled)
            }
            if let editor = model.editor {
                EditorView(content: editor).id(ObjectIdentifier(editor))
            } else {
                List {
                    ForEach(model.params.indices, id: \.self) { i in
                        ParameterRow(model: model, parameter: model.params[i])
                    }
                    DisclosureGroup("Diagnostics") {
                        Text(model.log).font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .listStyle(.plain)
            }
            if model.kind == "instruments" { Keyboard(unit: model.unit) }
        }
        .padding(8)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .zip, .bundle, .package]) { r in
            if case .success(let u) = r { model.add(u) }
        }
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
        VStack(alignment: .leading) {
            Text(parameter.displayName).font(.caption)
            Slider(value: Binding<Double>(get: { Double(parameter.value) },
                                          set: { parameter.value = AUValue($0); model.tick &+= 1 }), in: 0...1)
        }
    }
}

struct Keyboard: View {
    let unit: HostAudioUnit
    var body: some View {
        HStack(spacing: 2) { ForEach(60..<73, id: \.self) { Key(unit: unit, note: UInt8($0)) } }
            .frame(height: 90)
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
        Rectangle()
            .fill(color)
            .border(Color.gray)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !down { down = true; unit.sendMIDI(0x90, data1: note, data2: 100) } }
                .onEnded { _ in down = false; unit.sendMIDI(0x80, data1: note, data2: 0) })
            .onDisappear { if down { unit.sendMIDI(0x80, data1: note, data2: 0) } }
    }
}
