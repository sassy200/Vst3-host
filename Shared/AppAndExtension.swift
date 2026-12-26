import SwiftUI
import AVFoundation
import CoreAudioKit

// Shows what a plug-in asks for: its file pickers, and links. Extensions may not launch Safari, so there
// a link is offered for copying.
private func watchPlugin(_ vc: UIViewController) {
    NotificationCenter.default.addObserver(forName: Notification.Name("SHPresent"), object: nil, queue: .main) { [weak vc] note in
        guard let vc = vc, vc.view.window != nil, vc.presentedViewController == nil,
              let picker = note.object as? UIViewController, picker.presentingViewController == nil else { return }
        vc.present(picker, animated: true)
    }
    NotificationCenter.default.addObserver(forName: Notification.Name("SHOpenLink"), object: nil, queue: .main) { [weak vc] note in
        guard let vc = vc, vc.view.window != nil, vc.presentedViewController == nil, let url = note.object as? URL else { return }
        #if APPEX
        let alert = UIAlertController(title: "Plug-in link", message: url.absoluteString, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Copy", style: .default) { _ in UIPasteboard.general.url = url })
        alert.addAction(UIAlertAction(title: "Close", style: .cancel))
        vc.present(alert, animated: true)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

final class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var unit: HostAudioUnit?
    private var pill: ViewPill?

    // Keeps the system's three-finger editing gestures from competing with ours.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    func createAudioUnit(with d: AudioComponentDescription) throws -> AUAudioUnit {
        Storage.shareContent()  // before any plug-in looks for its presets
        let u = try HostAudioUnit(componentDescription: d, options: [])
        // A host can restore a saved project before it ever opens our UI.
        u.resolver = { name in Storage.list().first { ($0.path as NSString).lastPathComponent == name }?.path }
        unit = u
        DispatchQueue.main.async { self.attach() }
        return u
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        watchPlugin(self)
        attach()
    }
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
        Storage.shareContent()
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
        watchPlugin(self)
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
