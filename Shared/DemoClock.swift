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
                Button { left = Self.period } label: {
                    Text("DEMO fade in ~\(Int(left.rounded(.up)))s")
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(left <= 5 ? .black : Theme.amber)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(left <= 5 ? Theme.amber : Theme.panel, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .onReceive(timer) { now in update(now) }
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

/// Puts the badge at the top of the window. It takes no space unless a demo is loaded.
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
