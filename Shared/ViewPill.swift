import SwiftUI
import UIKit
import Combine

/// The small floating control over the plug-in: Window/Sliders and info.
/// It is a direct subview of the root view, so every touch outside it reaches the plug-in.
final class ViewPill: NSObject, UIGestureRecognizerDelegate, UIPopoverPresentationControllerDelegate {
    private static let cornerKey = "pillCorner"
    private enum Corner: Int { case topLeft, topRight, bottomLeft, bottomRight }

    private let model: Model
    private weak var parent: UIViewController?
    private weak var root: UIView?
    private let load = ViewPill.badge(width: 50)
    private let rate = ViewPill.badge(width: 38)
    private let frames = ViewPill.badge(width: 32)
    private let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let toggle = UIButton(type: .system)
    private let info = UIButton(type: .system)
    private let speed = UIButton(type: .system)
    private var position: [NSLayoutConstraint] = []
    private var fade: DispatchWorkItem?
    private var watching = Set<AnyCancellable>()
    private var sizes = ""
    private var corner = Corner(rawValue: UserDefaults.standard.object(forKey: ViewPill.cornerKey) as? Int ?? 1) ?? .topRight

    init(model: Model, parent: UIViewController) {
        let root: UIView = parent.view
        self.model = model
        self.parent = parent
        self.root = root
        super.init()

        pill.layer.cornerRadius = 14
        pill.clipsToBounds = true
        pill.layer.borderWidth = 1
        pill.layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        pill.contentView.backgroundColor = UIColor(Theme.background).withAlphaComponent(0.55)
        pill.translatesAutoresizingMaskIntoConstraints = false

        toggle.addAction(UIAction { [weak self] _ in self?.model.toggleView() }, for: .touchUpInside)
        info.addAction(UIAction { [weak self] _ in self?.model.showInfo() }, for: .touchUpInside)
        info.accessibilityLabel = "Info"
        setIcon(info, "info.circle")
        speed.showsMenuAsPrimaryAction = true
        speed.overrideUserInterfaceStyle = .light  // a white menu, like the rest of the host's
        speed.accessibilityLabel = "Speed"
        showSpeed()
        for b in [toggle, speed, info] {
            b.tintColor = UIColor(Theme.accent)
            b.widthAnchor.constraint(equalToConstant: 34).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.wake(stay: true) }, for: .touchDown)
            b.addAction(UIAction { [weak self] _ in self?.wake() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        let stack = UIStackView(arrangedSubviews: [toggle, speed, load, rate, frames, info])
        stack.alignment = .center
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(stack)
        root.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: 28),
            toggle.heightAnchor.constraint(equalToConstant: 28),
            info.heightAnchor.constraint(equalToConstant: 28),
            speed.heightAnchor.constraint(equalToConstant: 28),
            stack.topAnchor.constraint(equalTo: pill.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor),
        ])
        place()

        pill.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
        pill.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(threeFingerTap))
        tap.numberOfTouchesRequired = 3
        tap.delaysTouchesEnded = false
        tap.delegate = self
        root.addGestureRecognizer(tap)

        // Published values arrive just before they change, so use the ones delivered.
        model.$editor.sink { [weak self] editor in
            guard let self = self else { return }
            self.setIcon(self.toggle, editor == nil ? "macwindow" : "slider.horizontal.3")
            self.toggle.accessibilityLabel = editor == nil ? "Show plug-in window" : "Show sliders"
        }.store(in: &watching)
        model.beat.sink { [weak self] _ in
            guard let self = self else { return }
            self.toggle.isEnabled = self.model.unit.pluginPath != nil
            self.updateBadges()
            self.noteSizes()
        }.store(in: &watching)
        model.openInfo = { [weak self] in self?.presentInfo() }
        updateBadges()
        wake()
    }

    private static func badge(width: CGFloat) -> UILabel {
        let l = UILabel()
        l.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        l.textAlignment = .center
        l.adjustsFontSizeToFitWidth = true
        l.backgroundColor = UIColor(Theme.panel)
        l.layer.cornerRadius = 5
        l.clipsToBounds = true
        l.translatesAutoresizingMaskIntoConstraints = false
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        l.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return l
    }

    private func updateBadges() {
        let r = Readout(model.unit.telemetry)
        load.text = "CPU \(r.load)"
        load.textColor = .white
        rate.text = r.shortRate
        rate.textColor = .white
        frames.text = r.frames
        frames.textColor = .white
        load.accessibilityLabel = "CPU load \(r.load)"
        rate.accessibilityLabel = "Sample rate \(r.rate)"
        frames.accessibilityLabel = "Buffer size \(r.frames) samples"
    }

    /// For a DAW window that cuts the plug-in off: what size the DAW gave us, kept in the diagnostics.
    private func noteSizes() {
        guard let root = root, let window = root.window else { return }
        var frame = root.convert(root.bounds, to: window)
        // Minimised and opened again, rem daw could be left with the host drawn bigger than its window, every
        // edge off screen. In a DAW our view never has a reason to be larger than the window it is in.
        if parent is AudioUnitViewController, root.transform.isIdentity, let above = root.superview,
           frame.width > window.bounds.width + 1 || frame.height > window.bounds.height + 1 {
            model.unit.note("size: was \(Int(frame.width))x\(Int(frame.height)), put back to the window")
            root.frame = above.convert(window.bounds, from: window)
            frame = window.bounds
        }
        let text = "size: view \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height)) "
            + "window \(Int(window.bounds.width))x\(Int(window.bounds.height)) screen \(Int(window.screen.bounds.width))x\(Int(window.screen.bounds.height)) "
            + "scale \(root.transform.a) \(window.transform.a)"
        if text != sizes { sizes = text; model.unit.note(text) }
    }

    /// How hard the host draws plug-in windows. The shim reads this setting; the sound is not affected.
    private func showSpeed() {
        let chosen = UserDefaults.standard.integer(forKey: "SHMode")
        let modes: [(value: Int, name: String, note: String, icon: String)] = [
            (1, "Performance", "Smoothest, uses more battery", "bolt.fill"),
            (0, "Normal", "The usual balance", "gauge.medium"),
            (2, "Battery saver", "Slower meters, saves power", "leaf.fill")]
        setIcon(speed, modes.first { $0.value == chosen }?.icon ?? "gauge.medium")
        speed.menu = UIMenu(title: "Screen speed", children: modes.map { mode in
            UIAction(title: mode.name, subtitle: mode.note, image: UIImage(systemName: mode.icon),
                     state: mode.value == chosen ? .on : .off) { [weak self] _ in
                UserDefaults.standard.set(mode.value, forKey: "SHMode")
                self?.showSpeed()
                self?.wake()
            }
        })
    }

    private func presentInfo() {
        guard let parent = parent, parent.presentedViewController == nil else { return }
        let panel = UIHostingController(rootView: InfoPanel(model: model, choose: { [weak self] in
            self?.parent?.dismiss(animated: true) { self?.model.browse() }
        }))
        panel.modalPresentationStyle = .popover
        panel.overrideUserInterfaceStyle = .light
        panel.preferredContentSize = CGSize(width: 340, height: 460)
        panel.popoverPresentationController?.sourceView = info
        panel.popoverPresentationController?.sourceRect = info.bounds
        panel.popoverPresentationController?.backgroundColor = .white
        panel.popoverPresentationController?.delegate = self
        parent.present(panel, animated: true)
    }

    // Stay a popover in narrow AUv3 windows instead of turning into a full-screen sheet.
    func adaptivePresentationStyle(for c: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    private func setIcon(_ button: UIButton, _ name: String) {
        let size = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        button.setImage(UIImage(systemName: name, withConfiguration: size), for: .normal)
    }

    private func place() {
        guard let root = root else { return }
        NSLayoutConstraint.deactivate(position)
        let area = root.safeAreaLayoutGuide
        let left = corner == .topLeft || corner == .bottomLeft
        let top = corner == .topLeft || corner == .topRight
        position = [
            left ? pill.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 8)
                 : pill.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -8),
            top ? pill.topAnchor.constraint(equalTo: area.topAnchor, constant: 8)
                : pill.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -8),
        ]
        NSLayoutConstraint.activate(position)
    }

    /// Full opacity now, faded after three idle seconds unless a finger is still on it.
    private func wake(stay: Bool = false) {
        fade?.cancel()
        pill.alpha = 1
        // While a finger is down the pill keeps its size, so a button cannot move from under it.
        guard !stay else { return }
        showBadges(true)
        let work = DispatchWorkItem { [weak self] in
            self?.showBadges(false)
            UIView.animate(withDuration: 0.3, delay: 0, options: .allowUserInteraction) { self?.pill.alpha = 0.35 }
        }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Idle, the pill shrinks to its two buttons so it covers less of the plug-in.
    private func showBadges(_ shown: Bool) {
        guard load.isHidden == shown else { return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            for badge in [self.load, self.rate, self.frames] {
                badge.isHidden = !shown
                badge.alpha = shown ? 1 : 0
            }
            self.root?.layoutIfNeeded()
        }
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        guard let root = root else { return }
        let t = pan.translation(in: root)
        switch pan.state {
        case .began, .changed:
            wake(stay: true)
            pill.transform = CGAffineTransform(translationX: t.x, y: t.y)
        case .ended:
            // A flick carries on a little way past where the finger left.
            let v = pan.velocity(in: root)
            let end = CGPoint(x: pill.center.x + t.x + v.x * 0.1, y: pill.center.y + t.y + v.y * 0.1)
            let right = end.x > root.bounds.midX, bottom = end.y > root.bounds.midY
            corner = bottom ? (right ? .bottomRight : .bottomLeft) : (right ? .topRight : .topLeft)
            UserDefaults.standard.set(corner.rawValue, forKey: Self.cornerKey)
            settle()
        default:
            settle()
        }
    }

    private func settle() {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .curveEaseOut]) {
            self.pill.transform = .identity
            self.place()
            self.root?.layoutIfNeeded()
        }
        wake()
    }

    /// A mouse resting on the faded control brings it back.
    @objc private func hover(_ pointer: UIHoverGestureRecognizer) {
        switch pointer.state {
        case .began: wake(stay: true); showBadges(true)
        case .ended, .cancelled: wake()
        default: break
        }
    }

    @objc private func threeFingerTap() {
        model.toggleView()
        wake()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Fills a root view controller with the plug-in view and puts the pill on top.
func embedPluginView(_ model: Model, in parent: UIViewController) -> ViewPill {
    let h = UIHostingController(rootView: PluginView(model: model))
    parent.addChild(h)
    h.view.frame = parent.view.bounds
    h.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    parent.view.addSubview(h.view)
    h.didMove(toParent: parent)
    return ViewPill(model: model, parent: parent)
}
