import SwiftUI
import AVFoundation
import CoreAudioKit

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
                self.model = Model(unit: u)
            }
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
    var body: some Scene {
        WindowGroup {
            Group {
                if let m = player.model { RootView(model: m).ignoresSafeArea() } else { ProgressView() }
            }
            .statusBarHidden(true)
            .onAppear { player.start() }
        }
    }
}
#endif
