import SwiftUI
import AVFoundation
import CoreAudioKit
import CoreMIDI

final class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var unit: HostAudioUnit?
    private var pill: ViewPill?

    // Keeps the system's three-finger editing gestures from competing with ours.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    func createAudioUnit(with d: AudioComponentDescription) throws -> AUAudioUnit {
        let u = try HostAudioUnit(componentDescription: d, options: [])
        // A host can restore a saved project before it ever opens our UI.
        u.resolver = { name in Storage.list().first { ($0.path as NSString).lastPathComponent == name }?.path }
        unit = u
        DispatchQueue.main.async { self.attach() }
        return u
    }
    override func viewDidLoad() { super.viewDidLoad(); attach() }
    private func attach() {
        guard isViewLoaded, pill == nil, let u = unit else { return }
        u.note("ui: attaching")
        pill = embedPluginView(Model(unit: u), in: self)
        u.note("ui: attached")
    }
}

#if !APPEX
final class Player: ObservableObject {
    let engine = AVAudioEngine()
    @Published var model: Model?
    private var midiClient = MIDIClientRef(), midiPort = MIDIPortRef()
    private var played: HostAudioUnit?
    private var watching: [NSObjectProtocol] = []

    /// Plays the loaded instrument from any connected keyboard. A DAW does this for the extensions; on its
    /// own the app has to listen itself.
    private func listenToMIDI() {
        MIDIClientCreateWithBlock("VST3 Host" as CFString, &midiClient) { [weak self] message in
            if message.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connectSources() } }
        }
        MIDIInputPortCreateWithProtocol(midiClient, "In" as CFString, ._1_0, &midiPort) { [weak self] list, _ in
            var messages: [(UInt8, UInt8, UInt8)] = []
            for packet in list.unsafeSequence() {
                let words = Mirror(reflecting: packet.pointee.words).children.prefix(Int(packet.pointee.wordCount))
                for case let (_, word as UInt32) in words where word >> 28 == 2 {  // a MIDI 1.0 channel message
                    messages.append((UInt8(word >> 16 & 0xff), UInt8(word >> 8 & 0x7f), UInt8(word & 0x7f)))
                }
            }
            if messages.isEmpty { return }
            // Straight from the MIDI thread: waiting for the main thread made notes late while a window was drawing.
            for m in messages { self?.played?.sendMIDI(m.0, data1: m.1, data2: m.2) }
        }
        connectSources()
    }

    private func connectSources() {
        for i in 0..<MIDIGetNumberOfSources() { MIDIPortConnectSource(midiPort, MIDIGetSource(i), nil) }
    }

    /// A call, Siri, or headphones or an interface coming or going stops the engine. Nothing else restarts it.
    func resume() {
        guard played != nil, !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
    }

    private func watchAudio() {
        let centre = NotificationCenter.default
        for name in [AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification,
                     AVAudioSession.mediaServicesWereResetNotification, .AVAudioEngineConfigurationChange] {
            watching.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
                if began { return }
                // The change is still settling when this arrives.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.resume() }
            })
        }
    }

    func start() {
        guard model == nil else { return }
        let d = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0x76336c63,
                                          componentManufacturer: 0x53617373, componentFlags: 0, componentFlagsMask: 0)
        AUAudioUnit.registerSubclass(HostAudioUnit.self, as: d, name: "Local VST3", version: 1)
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        AVAudioUnit.instantiate(with: d, options: []) { node, _ in
            DispatchQueue.main.async {
                guard let node = node, let u = node.auAudioUnit as? HostAudioUnit else { return }
                self.engine.attach(node)
                self.engine.connect(node, to: self.engine.mainMixerNode, format: nil)
                try? self.engine.start()
                let model = Model(unit: u)
                self.model = model
                self.played = u
                self.watchAudio()
                self.listenToMIDI()
                self.reopen(model)
            }
        }
    }
}

extension Player {
    private static let lastKey = "lastSession"
    /// Keeps the loaded plug-in and its settings for the next launch.
    func remember() {
        guard let u = model?.unit, let data = Presets.capture(u) else { return }
        UserDefaults.standard.set(data, forKey: Player.lastKey)
    }
    fileprivate func reopen(_ model: Model) {
        guard let data = UserDefaults.standard.data(forKey: Player.lastKey) else { return }
        // Forgotten first: if reopening crashes, the next launch starts clean.
        UserDefaults.standard.removeObject(forKey: Player.lastKey)
        UserDefaults.standard.synchronize()
        Presets.apply(data, to: model.unit)
        // The restore is queued on the main thread ahead of this.
        DispatchQueue.main.async {
            model.refresh()
            if model.unit.pluginPath != nil { model.openEditor(); self.remember() }
        }
    }
}

final class RootViewController: UIViewController {
    private let model: Model
    private var pill: ViewPill?
    init(model: Model) {
        self.model = model
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override func viewDidLoad() {
        super.viewDidLoad()
        pill = embedPluginView(model, in: self)
    }
}

struct RootView: UIViewControllerRepresentable {
    let model: Model
    func makeUIViewController(context: Context) -> RootViewController { RootViewController(model: model) }
    func updateUIViewController(_ c: RootViewController, context: Context) {}
}

@main
struct HostApp: App {
    @StateObject private var player = Player()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            if let name = SelfTest.plugin {
                Color.black.ignoresSafeArea().task { await SelfTest.run(name) }
            } else {
                main
            }
            #else
            main
            #endif
        }
    }
    private var main: some View {
        Group {
            if let m = player.model { RootView(model: m).ignoresSafeArea() } else { ProgressView() }
        }
        .statusBarHidden(true)
        .onAppear {
            // Shows up in the Files app under this app's name: the place to drop sample libraries.
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: documents.appendingPathComponent("Sounds"), withIntermediateDirectories: true)
            player.start()
        }
        .onChange(of: phase) { if $0 != .active { player.remember() } else { player.resume() } }
    }
}
#endif
