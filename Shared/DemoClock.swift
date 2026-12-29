import SwiftUI
import UIKit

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
                    .accessibilityLabel("Demo fade in about \(Int(left.rounded(.up))) seconds. Tap to sync.")
            }
        }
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
            if soon {
                Text("fade").font(.system(size: 11, weight: .medium)).foregroundColor(.white)
            }
            Text("\(Int(left.rounded(.up)))")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(Theme.amber)
                .frame(minWidth: 16, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Color.black, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border, lineWidth: 1))
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: soon)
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

/// Puts the pill at the top of the window. It takes no space unless a demo is loaded.
func addDemoClock(_ model: Model, to parent: UIViewController) {
    let host = UIHostingController(rootView: DemoClock(model: model))
    host.sizingOptions = .intrinsicContentSize
    host.view.backgroundColor = .clear
    host.view.translatesAutoresizingMaskIntoConstraints = false
    parent.addChild(host)
    parent.view.addSubview(host.view)
    NSLayoutConstraint.activate([
        host.view.centerXAnchor.constraint(equalTo: parent.view.centerXAnchor),
        host.view.topAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.topAnchor, constant: 4)
    ])
    host.didMove(toParent: parent)
}
