import SwiftUI
import UIKit
import Combine

/// The small floating control over the plug-in: Window/Sliders and info.
/// It is a direct subview of the root view, so every touch outside it reaches the plug-in.
final class ViewPill: NSObject, UIGestureRecognizerDelegate {
    private static let cornerKey = "pillCorner"
    private enum Corner: Int { case topLeft, topRight, bottomLeft, bottomRight }

    private let model: Model
    private weak var root: UIView?
    private let pill = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let toggle = UIButton(type: .system)
    private let info = UIButton(type: .system)
    private var position: [NSLayoutConstraint] = []
    private var fade: DispatchWorkItem?
    private var watching = Set<AnyCancellable>()
    private var corner = Corner(rawValue: UserDefaults.standard.object(forKey: ViewPill.cornerKey) as? Int ?? 1) ?? .topRight

    init(model: Model, root: UIView) {
        self.model = model
        self.root = root
        super.init()

        pill.layer.cornerRadius = 14
        pill.clipsToBounds = true
        pill.translatesAutoresizingMaskIntoConstraints = false

        toggle.addAction(UIAction { [weak self] _ in self?.model.toggleView() }, for: .touchUpInside)
        info.addAction(UIAction { [weak self] _ in self?.model.showInfo() }, for: .touchUpInside)
        info.accessibilityLabel = "Info"
        setIcon(info, "info.circle")
        for b in [toggle, info] {
            b.tintColor = .white
            b.widthAnchor.constraint(equalToConstant: 36).isActive = true
            b.addAction(UIAction { [weak self] _ in self?.wake(stay: true) }, for: .touchDown)
            b.addAction(UIAction { [weak self] _ in self?.wake() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
        let stack = UIStackView(arrangedSubviews: [toggle, info])
        stack.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(stack)
        root.addSubview(pill)
        NSLayoutConstraint.activate([
            pill.heightAnchor.constraint(equalToConstant: 28),
            stack.topAnchor.constraint(equalTo: pill.contentView.topAnchor),
            stack.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor),
        ])
        place()

        pill.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag)))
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
        model.$tick.sink { [weak self] _ in
            guard let self = self else { return }
            self.toggle.isEnabled = self.model.unit.pluginPath != nil
        }.store(in: &watching)
        wake()
    }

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
        guard !stay else { return }
        let work = DispatchWorkItem { [weak self] in
            UIView.animate(withDuration: 0.3, delay: 0, options: .allowUserInteraction) { self?.pill.alpha = 0.35 }
        }
        fade = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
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

    @objc private func threeFingerTap() {
        model.toggleView()
        wake()
    }

    // Three notes played together on our own keyboard must not switch views.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let root = root, model.keyboardVisible else { return true }
        return touch.location(in: root).y < root.bounds.height - root.safeAreaInsets.bottom - 56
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
    return ViewPill(model: model, root: parent.view)
}
