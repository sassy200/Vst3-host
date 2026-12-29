import SwiftUI
import UIKit
import ObjectiveC

/// Valhalla's demos fade the audio out and back in every 45 seconds. This counts down to the next fade.
/// The plug-in does not report its own timer, so tap the badge when a fade is heard to line it up.
struct DemoClock: View {
    @ObservedObject var model: Model
    @State private var left = 45.0
    @State private var path: String?
    @State private var last = Date()
    @State private var shown = false

    private static let period = 45.0
    private static let demos = ["valhalladelay", "valhallafutureverb", "valhallaplate", "valhallaroom",
                                "valhallashimmer", "valhallavintageverb"]
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            if shown {
                Button { left = Self.period } label: { island }
                    .buttonStyle(.plain)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .accessibilityLabel("Demo fade in about \(Int(left.rounded(.up))) seconds. Tap to sync, drag to move.")
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: shown)
        .onReceive(timer) { now in update(now) }
    }

    /// A small black pill with a ring that empties. It widens for the last 5 seconds.
    private var island: some View {
        let soon = left <= 5
        return HStack(spacing: 6) {
            Circle()
                .trim(from: 0, to: left / Self.period)
                .stroke(Theme.amber, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 11, height: 11)
                .animation(.linear(duration: 0.25), value: left)
            if soon {
                Text("fade").font(.system(size: 11, weight: .medium)).foregroundColor(.white)
                    .transition(.opacity)
            }
            Text("\(Int(left.rounded(.up)))")
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(Theme.amber)
                .frame(minWidth: 16, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.black, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
        // A little room around the pill makes it easier to catch with a finger.
        .padding(6)
        .contentShape(Rectangle())
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: soon)
    }

    private func update(_ now: Date) {
        let passed = now.timeIntervalSince(last)
        last = now
        let name = (model.current?.name ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        shown = Self.demos.contains { name.hasPrefix($0) }
        if path != model.unit.pluginPath {
            path = model.unit.pluginPath
            left = Self.period
        } else if shown && model.unit.telemetry.running {
            left -= passed
            while left <= 0 { left += Self.period }
        }
    }
}

/// Moves the pill with a finger and remembers where it was left.
private final class DemoDrag: NSObject {
    private let x: NSLayoutConstraint, y: NSLayoutConstraint
    private var start = CGPoint.zero

    init(x: NSLayoutConstraint, y: NSLayoutConstraint) {
        self.x = x
        self.y = y
    }

    /// Where the pill is now, in the terms the two constraints use. Unaffected by its scale.
    private func position(_ pill: UIView, _ parent: UIView) -> CGPoint {
        CGPoint(x: pill.center.x - parent.bounds.midX,
                y: pill.center.y - pill.bounds.height / 2 - parent.safeAreaLayoutGuide.layoutFrame.minY)
    }

    private func lift(_ pill: UIView, _ on: Bool) {
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            pill.transform = on ? CGAffineTransform(scaleX: 1.12, y: 1.12) : .identity
        }
    }

    @objc func pan(_ g: UIPanGestureRecognizer) {
        guard let pill = g.view, let parent = pill.superview else { return }
        if g.state == .began {
            start = position(pill, parent)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            lift(pill, true)
        }
        let move = g.translation(in: parent)
        x.constant = start.x + move.x
        y.constant = start.y + move.y
        if g.state == .ended || g.state == .cancelled || g.state == .failed {
            parent.layoutIfNeeded()
            let p = position(pill, parent)
            x.constant = p.x
            y.constant = p.y
            UserDefaults.standard.set(Double(p.x), forKey: "demoPillX")
            UserDefaults.standard.set(Double(p.y), forKey: "demoPillY")
            lift(pill, false)
        }
    }
}

private var dragKey: UInt8 = 0

/// Puts the pill at the top of the window, or where it was last dragged.
/// It takes no space unless a demo is loaded.
func addDemoClock(_ model: Model, to parent: UIViewController) {
    let host = UIHostingController(rootView: DemoClock(model: model))
    host.sizingOptions = .intrinsicContentSize
    host.view.backgroundColor = .clear
    host.view.translatesAutoresizingMaskIntoConstraints = false
    parent.addChild(host)
    parent.view.addSubview(host.view)
    let safe = parent.view.safeAreaLayoutGuide
    let x = host.view.centerXAnchor.constraint(equalTo: parent.view.centerXAnchor,
                                               constant: UserDefaults.standard.double(forKey: "demoPillX"))
    let saved = UserDefaults.standard.object(forKey: "demoPillY") as? Double ?? 0
    let y = host.view.topAnchor.constraint(equalTo: safe.topAnchor, constant: saved)
    // Just below required, so the edges of the window win and the pill can never leave it.
    x.priority = UILayoutPriority(999)
    y.priority = UILayoutPriority(999)
    NSLayoutConstraint.activate([
        x, y,
        host.view.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor),
        host.view.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor),
        host.view.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor),
        host.view.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor)
    ])
    let drag = DemoDrag(x: x, y: y)
    host.view.addGestureRecognizer(UIPanGestureRecognizer(target: drag, action: #selector(DemoDrag.pan(_:))))
    // The recogniser does not keep its target alive, so the view does.
    objc_setAssociatedObject(host.view!, &dragKey, drag, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    host.didMove(toParent: parent)
}
