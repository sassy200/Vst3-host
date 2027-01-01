// The simulated iPad test (tools/simtest.py): loads the one plug-in named in SELFTEST, plays it,
// opens its window, photographs it, and exits. Not part of the build that goes on an iPad.
#if targetEnvironment(simulator) && !APPEX
import SwiftUI
import Compression
import AVFoundation
import AudioToolbox
import WebKit

enum SelfTest {
    static let plugin = ProcessInfo.processInfo.environment["SELFTEST"]
    static let folder: URL = {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("selftest")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()

    /// Written at once, so that whatever comes before a crash is kept.
    static func note(_ key: String, _ value: String) {
        let file = folder.appendingPathComponent("\(plugin ?? "none").txt")
        let line = "\(key)\t\(value.replacingOccurrences(of: "\n", with: " "))\n"
        if let h = try? FileHandle(forWritingTo: file) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }

    /// Plays 100 buffers and returns the loudest sample.
    static func play(_ unit: HostAudioUnit) -> Float {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        out.frameLength = 512
        let render = unit.renderBlock
        var time = AudioTimeStamp()
        time.mFlags = .sampleTimeValid
        var flags = AudioUnitRenderActionFlags()
        var peak: Float = 0
        let input: AURenderPullInputBlock = { _, _, frames, _, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                let p = buffer.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(frames) { p[i] = Float.random(in: -0.25...0.25) }
            }
            return noErr
        }
        for _ in 0..<100 {
            if render(&flags, &time, 512, 0, out.mutableAudioBufferList, input) != noErr { return -1 }
            for c in 0..<2 { for i in 0..<512 { peak = max(peak, abs(out.floatChannelData![c][i])) } }
            time.mSampleTime += 512
        }
        return peak
    }

    static func unit(_ plugin: String, effect: Bool) -> HostAudioUnit? {
        let d = AudioComponentDescription(componentType: effect ? kAudioUnitType_Effect : kAudioUnitType_MusicDevice,
            componentSubType: 0x76336c63, componentManufacturer: 0x53617373, componentFlags: 0, componentFlagsMask: 0)
        guard let u = try? HostAudioUnit(componentDescription: d, options: []),
              let p = Storage.list().first(where: { $0.name == plugin }), u.loadPlugin(at: p.path) else { return nil }
        return u
    }

    /// Renders some buffers of the given outputs, returning the loudest sample of each.
    @MainActor static func run(_ u: HostAudioUnit, buses: Int, rounds: Int, at time: inout AudioTimeStamp) async -> [Float] {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        out.frameLength = 512
        let input: AURenderPullInputBlock = { _, _, frames, _, list in
            for buffer in UnsafeMutableAudioBufferListPointer(list) {
                let q = buffer.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<Int(frames) { q[i] = Float.random(in: -0.25...0.25) }
            }
            return noErr
        }
        let render = u.renderBlock
        var flags = AudioUnitRenderActionFlags()
        var peaks = [Float](repeating: 0, count: buses)
        for _ in 0..<rounds {
            for bus in 0..<buses {
                if render(&flags, &time, 512, bus, out.mutableAudioBufferList, input) != noErr { peaks[bus] = -1; continue }
                for i in 0..<512 { peaks[bus] = max(peaks[bus], abs(out.floatChannelData![0][i])) }
            }
            time.mSampleTime += 512
            try? await Task.sleep(nanoseconds: 3_000_000)
        }
        return peaks
    }

    /// An archive with one stored and one compressed file, with or without the records used past 4 GB.
    static func archive(_ files: [(String, Data, Bool)], zip64: Bool) throws -> Data {
        var body = Data(), list = Data()
        func put(_ d: inout Data, _ v: Int, _ bytes: Int) { for i in 0..<bytes { d.append(UInt8((UInt64(truncatingIfNeeded: v) >> (8 * i)) & 0xff)) } }
        for (name, data, squeeze) in files {
            var packed = data
            if squeeze {
                var out = Data()
                let filter = try OutputFilter(.compress, using: .zlib) { if let d = $0 { out.append(d) } }
                try filter.write(data); try filter.finalize()
                packed = out
            }
            let local = body.count, title = Data(name.utf8), method = squeeze ? 8 : 0
            put(&body, 0x04034b50, 4); put(&body, 20, 2); put(&body, 0, 2); put(&body, method, 2); put(&body, 0, 8)
            put(&body, packed.count, 4); put(&body, data.count, 4); put(&body, title.count, 2); put(&body, 0, 2)
            body += title; body += packed
            put(&list, 0x02014b50, 4); put(&list, 20, 2); put(&list, 20, 2); put(&list, 0, 2); put(&list, method, 2); put(&list, 0, 8)
            put(&list, zip64 ? 0xffffffff : packed.count, 4); put(&list, zip64 ? 0xffffffff : data.count, 4)
            put(&list, title.count, 2); put(&list, zip64 ? 28 : 0, 2); put(&list, 0, 10); put(&list, zip64 ? 0xffffffff : local, 4)
            list += title
            if zip64 { put(&list, 1, 2); put(&list, 24, 2); put(&list, data.count, 8); put(&list, packed.count, 8); put(&list, local, 8) }
        }
        var all = body + list
        if zip64 {
            let end = all.count
            put(&all, 0x06064b50, 4); put(&all, 44, 8); put(&all, 45, 2); put(&all, 45, 2); put(&all, 0, 8)
            put(&all, files.count, 8); put(&all, files.count, 8); put(&all, list.count, 8); put(&all, body.count, 8)
            put(&all, 0x07064b50, 4); put(&all, 0, 4); put(&all, end, 8); put(&all, 1, 4)
        }
        put(&all, 0x06054b50, 4); put(&all, 0, 4)
        put(&all, zip64 ? 0xffff : files.count, 2); put(&all, zip64 ? 0xffff : files.count, 2)
        put(&all, zip64 ? 0xffffffff : list.count, 4); put(&all, zip64 ? 0xffffffff : body.count, 4); put(&all, 0, 2)
        return all
    }

    /// The fixes and new features that a simulator can exercise.
    @MainActor static func more(_ window: UIWindow) async {
        func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        var time = AudioTimeStamp(); time.mFlags = .sampleTimeValid

        note("step", "zip import")
        for zip64 in [false, true] {
            let small = Data("kept as it is".utf8), large = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 / 7) })
            let name = zip64 ? "big64" : "plain"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".zip")
            do {
                try archive([("a/small.txt", small, false), ("a/large.bin", large, true)], zip64: zip64).write(to: url)
                let said = try Importer.add(url)
                let at = Storage.root.appendingPathComponent("Sounds/\(name)/a")
                let same = (try? Data(contentsOf: at.appendingPathComponent("small.txt"))) == small
                    && (try? Data(contentsOf: at.appendingPathComponent("large.bin"))) == large
                note("wrotezip-\(name)", "\(said) contents right: \(same)")
            } catch { note("wrotezip-\(name)", "failed: \(error.localizedDescription)") }
        }

        note("step", "automation")
        for (plugin, effect) in [("ST Comp", true), ("Surge XT", false)] {
            guard let u = unit(plugin, effect: effect), (try? u.allocateRenderResources()) != nil else { note("wroteauto-\(plugin)", "could not load"); continue }
            _ = await run(u, buses: 1, rounds: 2, at: &time)
            let params = Array((u.parameterTree?.allParameters ?? []).prefix(8))
            var aimed: [(AUParameter, AUValue, AUValue)] = params.map { ($0, $0.value, $0.value > 0.5 ? 0.1 : 0.9) }
            let schedule = u.scheduleParameterBlock
            for (p, _, target) in aimed { schedule(AUEventSampleTimeImmediate, 0, p.address, target) }
            _ = await run(u, buses: 1, rounds: 4, at: &time)
            await pause(0.5)
            let moved = aimed.filter { abs($0.0.value - $0.1) > 0.05 }.count
            let trail = u.diagnostics.components(separatedBy: "AUTO ").dropFirst().map { String($0.prefix(while: { $0 != ";" })) }
            note("wroteauto-\(plugin)", "\(moved) of \(aimed.count) controls followed the automation; aimed \(aimed.map { "\($0.0.address):\($0.1)>\($0.2)=\($0.0.value)" }) trail \(trail.suffix(12))")
            aimed = []
            u.isRenderingOffline = true
            let peaks = await run(u, buses: 1, rounds: 40, at: &time)
            if !effect { u.sendMIDI(0x90, data1: 60, data2: 100) }
            let after = await run(u, buses: 1, rounds: 40, at: &time)
            note("wroteexport-\(plugin)", "marked as export, peak \(max(peaks[0], after[0]))")
            u.deallocateRenderResources()
        }

        note("step", "extra outputs")
        for p in Storage.list().filter({ $0.kind == "instruments" && ["Surge XT", "Vital", "Odin2", "Dexed", "sfizz", "OB-Xf"].contains($0.name) }) {
            guard let u = unit(p.name, effect: false), (try? u.allocateRenderResources()) != nil else { note("wroteouts-\(p.name)", "could not load"); continue }
            _ = await run(u, buses: 8, rounds: 3, at: &time)
            await pause(0.5)
            u.sendMIDI(0x90, data1: 60, data2: 100)
            let peaks = await run(u, buses: 8, rounds: 60, at: &time)
            let log = u.diagnostics.components(separatedBy: "SWITCHED ").dropFirst().map { $0.prefix(while: { $0 != ";" }) }
            note("wroteouts-\(p.name)", "peaks \(peaks) switched \(log)")
            u.deallocateRenderResources()
        }

        note("step", "sidechain switching")
        if let u = unit("ST Comp", effect: true), (try? u.allocateRenderResources()) != nil {
            _ = await run(u, buses: 1, rounds: 3, at: &time)
            await pause(0.5)
            let peaks = await run(u, buses: 1, rounds: 30, at: &time)
            let log = u.diagnostics.components(separatedBy: "SWITCHED ").dropFirst().map { $0.prefix(while: { $0 != ";" }) }
            note("wroteside", "switched \(log), still plays: peak \(peaks[0])")
            u.deallocateRenderResources()
        }

        note("step", "two windows")
        if let a = unit("ST Comp", effect: true), let b = unit("ST Comp", effect: true), let va = a.openEditor(), let vb = b.openEditor(),
           let pa = va.subviews.first, let pb = vb.subviews.first {
            va.frame.origin = .zero; vb.frame.origin = CGPoint(x: 0, y: 300)
            window.addSubview(va); window.addSubview(vb)
            await pause(1)
            let point = NSSelectorFromString("eventAt:type:"), ask = NSSelectorFromString("convertRectToScreen:")
            typealias Point = @convention(c) (AnyObject, Selector, CGPoint, Int) -> UnsafeRawPointer?
            typealias Ask = @convention(c) (AnyObject, Selector, CGRect) -> CGRect
            var seen: [String] = []
            for (view, label) in [(pa, "first"), (pb, "second"), (pa, "first")] {
                _ = unsafeBitCast(view.method(for: point), to: Point.self)(view, point, .zero, 5)
                let r = unsafeBitCast(window.method(for: ask), to: Ask.self)(window, ask, .zero)
                seen.append("\(label) -> \(Int(r.origin.y - UIScreen.main.bounds.height))")
            }
            note("wrotewindows", "pop-ups follow the window pointed at (0 then 300 then 0): \(seen.joined(separator: ", "))")
            a.closeEditor(); b.closeEditor(); va.removeFromSuperview(); vb.removeFromSuperview()
        } else { note("wrotewindows", "could not open two windows") }

        note("step", "audio restart")
        let player = Player()
        player.start()
        await pause(3)
        let before = player.engine.isRunning
        for (label, name) in [("headphones", AVAudioSession.routeChangeNotification), ("device change", Notification.Name.AVAudioEngineConfigurationChange)] {
            player.engine.stop()
            NotificationCenter.default.post(name: name, object: name == .AVAudioEngineConfigurationChange ? player.engine : nil)
            await pause(1)
            note("wroterestart-\(label)", "was running \(before), after stopping and the notice: running \(player.engine.isRunning)")
        }
        player.engine.stop()
        note("step", "done")
    }

    /// How many clearly different shades the picture has. A blank window has one or two.
    static func shades(_ image: UIImage) -> Int {
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        guard let cg = image.cgImage,
              let c = CGContext(data: &pixels, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return 0 }
        c.draw(cg, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        var seen = Set<Int>()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            seen.insert(Int(pixels[i] >> 4) << 8 | Int(pixels[i + 1] >> 4) << 4 | Int(pixels[i + 2] >> 4))
        }
        return seen.count
    }

    /// The list is libraries, an empty line, then symbol names. Writes the names that are nowhere.
    static func findMissing() {
        guard let path = ProcessInfo.processInfo.environment["SELFTEST_WANTED"],
              let list = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let parts = list.components(separatedBy: "\n\n")
        for library in parts[0].split(separator: "\n") {
            print("opening \(library)")
            fflush(stdout)
            dlopen(String(library), RTLD_NOW | RTLD_GLOBAL)
        }
        let anywhere = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        let missing = parts.last!.split(separator: "\n").filter { dlsym(anywhere, String($0.dropFirst())) == nil }
        try? missing.joined(separator: "\n").write(to: folder.appendingPathComponent("missing.txt"),
                                                   atomically: true, encoding: .utf8)
    }

    /// Hover, wheel and right-click on the plug-in's outermost view, which is the first that answers.
    @MainActor static func mouse(_ view: UIView) {
        let act = NSSelectorFromString("shimTryMouse")
        if view.responds(to: act) { view.perform(act); return }
        view.subviews.forEach { mouse($0) }
    }

    /// The views in the plug-in's window, and what any web page among them holds.
    @MainActor static func describe(_ view: UIView, _ depth: Int = 0) async {
        note("tree", "\(depth) \(type(of: view)) \(view.frame) hidden \(view.isHidden) alpha \(view.alpha)")
        if "\(type(of: view))".contains("VSTGUI") {
            var count: UInt32 = 0
            if let methods = class_copyMethodList(type(of: view), &count) {
                note("tree", "methods " + (0..<Int(count)).map { NSStringFromSelector(method_getName(methods[$0])) }.joined(separator: " "))
                free(methods)
            }
            func layers(_ layer: CALayer, _ level: Int) {
                note("tree", "layer \(level) \(type(of: layer)) \(layer.frame) hidden \(layer.isHidden) contents \(layer.contents != nil) delegate \(String(describing: layer.delegate.map { type(of: $0) }))")
                if level < 4 { for child in (layer.sublayers ?? []).prefix(8) { layers(child, level + 1) } }
            }
            layers(view.layer, 0)
        }
        if let web = view as? WKWebView {
            note("web", "url \(web.url?.absoluteString.prefix(120) ?? "none") loading \(web.isLoading) title \(web.title ?? "")")
            let script = "document.readyState + ' elements ' + document.getElementsByTagName('*').length"
            do {
                let page = try await web.evaluateJavaScript(script)
                note("web", "page \(page)")
            }
            catch { note("web", "page error \(error.localizedDescription)") }
            let text = "(document.body.innerText || '').slice(0, 700).replace(/\\s+/g, ' ') + ' canvases ' + document.getElementsByTagName('canvas').length + ' frames ' + document.getElementsByTagName('iframe').length"
            if let found = try? await web.evaluateJavaScript(text) { note("web", "text \(found)") }
            if let picture = try? await web.takeSnapshot(configuration: nil) {
                try? picture.jpegData(compressionQuality: 0.8)?.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("web.jpg"))
                note("web", "snapshot shades \(shades(picture))") }
        }
        if depth < 6 { for child in view.subviews { await describe(child, depth + 1) } }
    }

    @MainActor static func run(_ name: String) async {
        func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
        await pause(1)
        if name == "symbols" { findMissing(); exit(0) }
        if let stubs = ProcessInfo.processInfo.environment["SELFTEST_STUBS"] { dlopen(stubs, RTLD_NOW | RTLD_GLOBAL) }
        guard let p = Storage.list().first(where: { ($0.path as NSString).lastPathComponent == name }),
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first,
              let root = window.rootViewController?.view else { note("result", "NOT FOUND"); exit(0) }
        let effect = p.kind == "effects"
        let d = AudioComponentDescription(componentType: effect ? kAudioUnitType_Effect : kAudioUnitType_MusicDevice,
                                          componentSubType: 0x76336c63, componentManufacturer: 0x53617373,
                                          componentFlags: 0, componentFlagsMask: 0)
        guard let unit = try? HostAudioUnit(componentDescription: d, options: []) else { note("result", "NO UNIT"); exit(0) }
        // A plug-in can end the app without crashing it. This records who asked.
        atexit { SelfTest.note("exit", Thread.callStackSymbols.prefix(14).joined(separator: " / ")) }
        if name.contains("Vital") {
            let pack = NSHomeDirectory() + "/Documents/SeededPack/My Tables"
            try? FileManager.default.createDirectory(atPath: pack, withIntermediateDirectories: true)
            var wav = Data("RIFF".utf8)
            func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
            put(UInt32(36 + 4096)); wav.append(Data("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
            put(UInt32(44100)); put(UInt32(88200)); put(UInt16(2)); put(UInt16(16)); wav.append(Data("data".utf8)); put(UInt32(4096))
            for k in 0..<2048 { put(Int16(12000 * sin(Double(k) * .pi / 1024))) }
            for n in ["Seeded Sine.wav", "Seeded Other.wav"] { try? wav.write(to: URL(fileURLWithPath: pack + "/" + n)) }
            let root = NSHomeDirectory() + "/Documents/SeededPack"
            let settings = "{\"wavetable_folders\": [\"\(root)\"], \"sample_folders\": [\"\(root)\"]}"
            for who in ["vital", "vial"] {
                let at = NSHomeDirectory() + "/Library/Application Support/" + who
                try? FileManager.default.createDirectory(atPath: at, withIntermediateDirectories: true)
                try? settings.write(toFile: at + "/" + (who == "vital" ? "Vital" : "Vial") + ".config", atomically: true, encoding: .utf8)
            }
        }
        note("step", "loading")
        guard unit.loadPlugin(at: p.path) else {
            note("diagnostics", unit.diagnostics)
            note("result", "LOAD FAILED")
            exit(0)
        }
        if name.contains("sfizz") {
            // A large library in Sounds: 4,000 files the picker must look through, and one real SFZ library.
            let sounds = NSHomeDirectory() + "/Documents/Sounds"
            for a in 0..<20 {
                for b in 0..<10 {
                    let d = "\(sounds)/Big \(a)/sub \(b)"
                    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
                    for c in 0..<20 { FileManager.default.createFile(atPath: "\(d)/s\(c).wav", contents: Data()) }
                }
            }
            try? FileManager.default.createDirectory(atPath: sounds + "/My Piano", withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: sounds + "/My Piano/piano.sfz", contents: Data())
            // The picker belongs over an open plug-in window, as when a person asks for it.
            if let editor = unit.openEditor(), let window = root.window {
                root.addSubview(editor)
                await pause(5)
                if let type = NSClassFromString("NSOpenPanel") as? NSObject.Type,
                   let panel = type.perform(NSSelectorFromString("openPanel"))?.takeUnretainedValue() as? NSObject {
                    panel.perform(NSSelectorFromString("setAllowedFileTypes:"), with: ["sfz"])
                    let done: @convention(block) (Int) -> Void = { answer in note("picker", "plug-in heard back: \(answer)") }
                    panel.perform(NSSelectorFromString("beginWithCompletionHandler:"), with: done)
                    await pause(3)
                    var top = window.rootViewController
                    while let next = top?.presentedViewController { top = next }
                    let list = (top as? UINavigationController)?.topViewController
                    note("picker", "showing \(top.map { String(describing: Swift.type(of: $0 as AnyObject)) } ?? "nothing"), list \(list.map { String(describing: Swift.type(of: $0 as AnyObject)) } ?? "none")")
                    var shots: [UIImage] = []
                    func shoot() {
                        guard let view = top?.view else { return }
                        shots.append(UIGraphicsImageRenderer(bounds: view.bounds).image { _ in _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) })
                    }
                    shoot()
                    if let search = list?.navigationItem.searchController {
                        search.isActive = true
                        await pause(1)
                        search.searchBar.text = "piano"
                        await pause(7)
                        let table = (list as? UITableViewController)?.tableView
                        note("picker", "searching piano found \(table?.numberOfSections == 1 ? table?.numberOfRows(inSection: 0) ?? -1 : -1) row(s)")
                        shoot()
                        // Tap the file among the results, as a person would: the whole list should close.
                        if let t = table, t.numberOfSections == 1 {
                            for row in 0..<t.numberOfRows(inSection: 0) {
                                let at = IndexPath(row: row, section: 0)
                                guard t.dataSource?.tableView(t, cellForRowAt: at).textLabel?.text == "piano.sfz" else { continue }
                                t.delegate?.tableView?(t, didSelectRowAt: at)
                                await pause(4)
                                var still: [String] = []
                                var next = window.rootViewController?.presentedViewController
                                while let shown = next { still.append(String(describing: Swift.type(of: shown as AnyObject))); next = shown.presentedViewController }
                                note("picker", "after tapping a result, still showing: \(still.isEmpty ? "nothing" : still.joined(separator: " > "))")
                                break
                            }
                        }
                    } else { note("picker", "no search bar") }
                    if !shots.isEmpty {
                        let w = shots[0].size.width, h = shots[0].size.height
                        let both = UIGraphicsImageRenderer(size: CGSize(width: w * Double(shots.count), height: h)).image { _ in
                            for (k, shot) in shots.enumerated() { shot.draw(at: CGPoint(x: w * Double(k), y: 0)) }
                        }
                        try? both.jpegData(compressionQuality: 0.7)?.write(to: folder.appendingPathComponent("\(name).jpg"))
                    }
                }
            }
            if let window = root.window, let type = NSClassFromString("NSOpenPanel") as? NSObject.Type,
               let panel = type.perform(NSSelectorFromString("openPanel"))?.takeUnretainedValue() as? NSObject {
                panel.perform(NSSelectorFromString("setAllowedFileTypes:"), with: ["sfz"])
                var answer = -99
                let ask = NSSelectorFromString("runModal")
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
                    typealias Run = @convention(c) (AnyObject, Selector) -> Int
                    answer = unsafeBitCast(panel.method(for: ask), to: Run.self)(panel, ask)
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
                await pause(3)
                var top = window.rootViewController
                while let next = top?.presentedViewController { top = next }
                var shots: [UIImage] = []
                var said: [String] = []
                if let nav = top as? UINavigationController, let list = nav.topViewController as? UITableViewController {
                    let t: UITableView = list.tableView
                    func rows() -> [(IndexPath, String)] {
                        (0..<t.numberOfSections).flatMap { s in (0..<t.numberOfRows(inSection: s)).map { r in
                            (IndexPath(row: r, section: s), t.dataSource!.tableView(t, cellForRowAt: IndexPath(row: r, section: s)).textLabel?.text ?? "") } }
                    }
                    func shoot() {
                        shots.append(UIGraphicsImageRenderer(bounds: nav.view.bounds).image { _ in _ = nav.view.drawHierarchy(in: nav.view.bounds, afterScreenUpdates: true) })
                    }
                    func tap(_ text: String) async {
                        guard let row = rows().first(where: { $0.1 == text }) else { said.append("no row \(text)"); return }
                        t.delegate?.tableView?(t, didSelectRowAt: row.0)
                        await pause(2)
                        said.append("tapped \(text): title \(list.title ?? "-"), \(rows().count) rows")
                    }
                    shoot()
                    await tap("My Piano"); shoot()
                    if let back = list.navigationItem.leftBarButtonItems?.first, let action = back.action {
                        _ = (back.target as? NSObject)?.perform(action)
                        await pause(2)
                        said.append("back: title \(list.title ?? "-"), \(rows().count) rows")
                        shoot()
                    }
                    await tap("My Piano"); await tap("piano.sfz")
                    await pause(3)
                } else { said.append("no list") }
                note("picker-modal", "\(said.joined(separator: "; ")); plug-in heard \(answer)")
                if !shots.isEmpty {
                    let w = shots[0].size.width, h = shots[0].size.height
                    let all = UIGraphicsImageRenderer(size: CGSize(width: w * Double(shots.count), height: h)).image { _ in
                        for (k, shot) in shots.enumerated() { shot.draw(at: CGPoint(x: w * Double(k), y: 0)) }
                    }
                    try? all.jpegData(compressionQuality: 0.7)?.write(to: folder.appendingPathComponent("web.jpg"))
                }
            }
            // What a DAW project keeps when it asks for a plug-in this build does not have.
            let d = AudioComponentDescription(componentType: kAudioUnitType_MusicDevice, componentSubType: 0x76336c63,
                                              componentManufacturer: 0x53617373, componentFlags: 0, componentFlagsMask: 0)
            if let lost = try? HostAudioUnit(componentDescription: d, options: []) {
                lost.fullState = ["vst3.name": "VST_NotInThisBuild", "vst3.component": Data([1, 2, 3]), "vst3.controller": Data()]
                await pause(2)
                let kept = (lost.fullState ?? [:]).keys.filter { $0.hasPrefix("vst3.") }.sorted()
                note("wrotelost", "saving after a missing plug-in keeps: \(kept.isEmpty ? "nothing" : kept.joined(separator: ", "))")
            }
            // The new buses, driven as a DAW would.
            for (kind, plug) in [("instrument", "sfizz"), ("effect", "ST Comp")] {
                let desc = AudioComponentDescription(componentType: kind == "effect" ? kAudioUnitType_Effect : kAudioUnitType_MusicDevice,
                    componentSubType: 0x76336c63, componentManufacturer: 0x53617373, componentFlags: 0, componentFlagsMask: 0)
                guard let u = try? HostAudioUnit(componentDescription: desc, options: []),
                      let p = Storage.list().first(where: { $0.name == plug }), u.loadPlugin(at: p.path) else { note("wrotebus-\(kind)", "could not load \(plug)"); continue }
                for channels in [2, 1] {
                    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(channels))!
                    do {
                        try u.outputBusses[0].setFormat(format)
                        if kind == "effect" { try u.inputBusses[0].setFormat(format) }
                        try u.allocateRenderResources()
                    } catch { note("wrotebus-\(kind)\(channels)", "refused: \(error.localizedDescription)"); continue }
                    var pulled = Set<Int>()
                    let input: AURenderPullInputBlock = { _, _, frames, bus, list in
                        pulled.insert(bus)
                        for buffer in UnsafeMutableAudioBufferListPointer(list) {
                            let q = buffer.mData!.assumingMemoryBound(to: Float.self)
                            for i in 0..<Int(frames) { q[i] = Float.random(in: -0.25...0.25) }
                        }
                        return noErr
                    }
                    let render = u.renderBlock
                    var time = AudioTimeStamp(); time.mFlags = .sampleTimeValid
                    var flags = AudioUnitRenderActionFlags()
                    var statuses = Set<OSStatus>()
                    var peak: Float = 0
                    u.sendMIDI(0x90, data1: 60, data2: 100)
                    for round in 0..<60 {
                        for bus in 0..<(kind == "effect" ? 1 : 8) {
                            let out = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(bus == 0 ? channels : 2))!, frameCapacity: 512)!
                            out.frameLength = 512
                            statuses.insert(render(&flags, &time, 512, bus, out.mutableAudioBufferList, input))
                            if bus == 0 { for i in 0..<512 { peak = max(peak, abs(out.floatChannelData![0][i])) } }
                        }
                        time.mSampleTime += 512
                        if round == 10 { await pause(1) }  // lets the extra buses be switched on
                    }
                    note("wrotebus-\(kind)\(channels)", "\(plug), \(channels) ch: statuses \(statuses.sorted()), inputs pulled \(pulled.sorted()), peak \(peak)")
                    u.deallocateRenderResources()
                }
            }
            unit.closeEditor()
            await pause(1)
        }
        note("step", "playing")
        try? unit.allocateRenderResources()
        if !effect { unit.sendMIDI(0x90, data1: 60, data2: 100) }
        note("peak", "\(play(unit))")
        for attempt in 1...2 {
            note("step", "opening window, time \(attempt)")
            guard let editor = unit.openEditor() else { note("window\(attempt)", "none"); break }
            let size = editor.bounds.size
            let scale = min(1, root.bounds.width / max(size.width, 1), root.bounds.height / max(size.height, 1))
            root.addSubview(editor)
            editor.transform = CGAffineTransform(scaleX: scale, y: scale)
            editor.center = CGPoint(x: root.bounds.midX, y: root.bounds.midY)
            await pause(attempt == 1 ? 5 : 2)
            _ = play(unit)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            func snapshot() -> UIImage {
                UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    editor.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
                }
            }
            var image = snapshot()
            // A window drawn as a web page (Shrub) can take much longer to appear than the others.
            var waited = 0
            while attempt == 1 && shades(image) <= 2 && waited < 30 {
                await pause(5)
                waited += 5
                note("slow", "\(waited)")
                image = snapshot()
            }
            note("window\(attempt)", "\(Int(size.width))x\(Int(size.height)) shades \(shades(image))")
            if attempt == 1 { try? image.jpegData(compressionQuality: 0.5)?.write(to: folder.appendingPathComponent("\(name).jpg")) }
            if attempt == 1 { await describe(editor) }
            if attempt == 1 {
                func first(_ v: UIView) -> UIView? {
                    v.responds(to: NSSelectorFromString("shimClick:")) ? v : v.subviews.lazy.compactMap(first).first
                }
                func views(_ v: UIView, _ depth: Int) -> String {
                    "\(depth):\(type(of: v)) \(v.frame) hidden \(v.isHidden); " + (depth < 2 ? v.subviews.map { views($0, depth + 1) }.joined() : "")
                }
                var shots: [UIImage] = []
                func shoot() {
                    shots.append(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                        _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    })
                }
                func click(_ x: Double, _ y: Double, _ wait: Double) async {
                    note("step", "clicking \(x) \(y)")
                    first(editor)?.perform(NSSelectorFromString("shimClick:"), with: NSValue(cgPoint: CGPoint(x: x, y: y)))
                    await pause(wait)
                }
                if name.contains("VOCALETTE") {
                    for n in 1...20 { await click(248.0 / 900, 25.0 / 643, 0.6); note("arrows", "\(n) clicks survived") }
                    shoot()
                }
                if name.contains("sfizz"), let volume = unit.parameterTree?.allParameters.first(where: { $0.displayName == "Controller 7" }) {
                    shoot()
                    for target: AUValue in [1] {
                        unit.scheduleParameterBlock(AUEventSampleTimeImmediate, 0, volume.address, target)
                        _ = play(unit); await pause(2); shoot()
                        note("wroteknob-\(target)", "scheduled \(volume.displayName) to \(target), plug-in has \(unit.parameterTree!.implementorValueProvider(volume))")
                    }
                    unit.sendMIDI(0xB0, data1: 7, data2: 40); _ = play(unit); await pause(2); shoot()
                    note("wrotemidi", "MIDI controller 7 sent as 40, plug-in has \(unit.parameterTree!.implementorValueProvider(volume))")
                    volume.value = 0.8; _ = play(unit); await pause(2); shoot()
                    // The top right corner of each picture, where the volume knob is: 1 as loaded, 2 after
                    // automating to 1.0, 3 after MIDI controller 7 = 40, 4 after setting 0.8 directly.
                    let r = editor.convert(editor.bounds, to: window)
                    let part = CGRect(x: r.maxX - r.width * 0.3, y: r.minY, width: r.width * 0.3, height: r.height * 0.22)
                    let grid = UIGraphicsImageRenderer(size: CGSize(width: part.width * 2, height: part.height * 2), format: format).image { context in
                        for (k, shot) in shots.suffix(4).enumerated() {
                            let at = CGRect(x: part.width * Double(k % 2), y: part.height * Double(k / 2), width: part.width, height: part.height)
                            context.cgContext.saveGState()
                            context.cgContext.clip(to: at)
                            shot.draw(at: CGPoint(x: at.minX - part.minX, y: at.minY - part.minY))
                            context.cgContext.restoreGState()
                            UIColor.red.setStroke(); context.stroke(at)
                        }
                    }
                    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? grid.jpegData(compressionQuality: 0.9)?.write(to: documents.appendingPathComponent("web.jpg"))
                }
                if name.hasPrefix("VST_ST") {
                    var spot = (0.0, 0.0)
                    if name.contains("Comp") { spot = (40.0 / 900, 68.0 / 597) }
                    if name.contains("Sat") { spot = (325.0 / 900, 433.0 / 597) }
                    if name.contains("Split") { spot = (390.0 / 900, 72.0 / 597) }
                    if spot.0 > 0 { await click(spot.0, spot.1, 4); shoot(); note("wrotedrop-\(name)", "still running after the drop-down click") }
                }
                if name.contains("Shrub") {
                    func find(_ v: UIView) -> WKWebView? { v as? WKWebView ?? v.subviews.lazy.compactMap { find($0) }.first }
                    await pause(5)
                    if let web = find(editor) {
                        func js(_ code: String) async -> String {
                            do { return "\(try await web.evaluateJavaScript(code) ?? "nil")" } catch { return "error \(error.localizedDescription)" }
                        }
                        // The switches that did not answer for the owner, beside ones that do. The page redraws later, so wait.
                        func state() async -> String { await js("[...document.querySelectorAll('header.panel-title')].map(h=>h.textContent.trim().slice(0,6)+'='+h.className.replace('panel-title','').trim()+'/'+h.parentElement.className.replace('panel module','').trim()).join(', ')") }
                        note("wroteswitch-0", await state())
                        for (label, n) in [("SUB", "SUB"), ("OSCA", "OSC A"), ("NOISE", "NOISE"), ("OSCB", "OSC B")] {
                            let hit = await js("(()=>{const h=[...document.querySelectorAll('header.panel-title')].find(e=>e.textContent.trim().startsWith('\(n)')); if(!h) return 'no header'; const r=h.getBoundingClientRect(); const x=r.left+12,y=r.top+r.height/2; const e=document.elementFromPoint(x,y); const o={bubbles:true,cancelable:true,button:0,buttons:1,clientX:x,clientY:y,pointerId:1,isPrimary:true}; e.dispatchEvent(new PointerEvent('pointerdown',o)); e.dispatchEvent(new MouseEvent('mousedown',o)); e.dispatchEvent(new PointerEvent('pointerup',o)); e.dispatchEvent(new MouseEvent('mouseup',o)); e.dispatchEvent(new MouseEvent('click',o)); return 'on top: '+e.tagName+'.'+e.className+' lamp size '+getComputedStyle(h,'::before').width})()")
                            await pause(2)
                            note("wroteswitch-\(label)", "\(hit) | now \(await state())")
                        }
                        _ = await js("[...document.querySelectorAll('button,div,span')].find(e=>e.textContent.trim()==='DRUMS')?.click()")
                        await pause(3)
                        let buttons = await js("[...document.querySelectorAll('button,[role=button]')].filter(e=>/midi|export/i.test(e.textContent+e.title)).map(e=>e.textContent.trim()+'/'+e.title).join(' ; ')")
                        note("wrotedrumbuttons", buttons)
                        let clicked = await js("(()=>{const b=[...document.querySelectorAll('button,[role=button]')].find(e=>/midi/i.test(e.textContent+e.title)&&/export|save|⤓|↓/i.test(e.textContent+e.title)); if(!b) return 'none'; b.click(); return b.textContent.trim()+'/'+b.title})()")
                        note("wroteexport", "clicked \(clicked)")
                        await pause(4)
                        shoot()
                        var top = window.rootViewController
                        while let next = top?.presentedViewController { top = next }
                        if let picker = top as? UIDocumentPickerViewController {
                            let out = FileManager.default.temporaryDirectory.appendingPathComponent("midiout")
                            try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
                            picker.delegate?.documentPicker?(picker, didPickDocumentsAt: [out])
                            picker.dismiss(animated: false)
                            await pause(4)
                            let files = (try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []
                            note("wrotesaved", "Save window shown; files written: \(files.map { "\($0) \((try? Data(contentsOf: out.appendingPathComponent($0)).count) ?? 0) bytes" })")
                        } else { note("wrotesaved", "no Save window; top is \(String(describing: top.map { type(of: $0) }))") }
                    } else { note("wroteexport", "no web view") }
                }
                if name.contains("Vital") {
                    await click(0.615, 0.573, 3); shoot()
                    for spot in [(Double, Double)]() { await click(spot.0, spot.1, 3); shoot() }
                }
                if !shots.isEmpty {
                    let w = window.bounds.width, h = window.bounds.height
                    let tall = UIGraphicsImageRenderer(size: CGSize(width: w, height: h * Double(shots.count)), format: format).image { _ in
                        for (k, shot) in shots.enumerated() { shot.draw(at: CGPoint(x: 0, y: h * Double(k))) }
                    }
                    try? tall.jpegData(compressionQuality: 0.6)?.write(to: folder.appendingPathComponent("\(name).jpg"))
                }
            }
            if attempt == 2 {
                // Last, so that a fault here is told apart from one in opening the window.
                note("step", "using the mouse")
                mouse(editor)
                await pause(1)
            }
            unit.closeEditor()
            await pause(0.5)
        }
        if name.contains("Shrub") {
            // The simulator lets Shrub write to /Library/Caches; an iPad does not. This shows where its engine went.
            let moved = NSHomeDirectory() + "/Library/Caches/VST_Shrub/SHRUB-engine"
            note("moved", "\((try? FileManager.default.contentsOfDirectory(atPath: moved)) ?? [])")
        }
        // Where did the plug-in write? Under the app's own home, or the system /Library an iPad refuses?
        for (label, base) in [("home", NSHomeDirectory() + "/Library"), ("system", "/Library")] {
            for sub in ["/Application Support", "/Caches", "/Preferences", ""] {
                let found = ((try? FileManager.default.contentsOfDirectory(atPath: base + sub)) ?? []).filter { $0.lowercased().contains("vital") || $0.lowercased().contains("vial") }
                for item in found {
                    note("wrote", "\(label) \(base + sub)/\(item): \((try? FileManager.default.contentsOfDirectory(atPath: base + sub + "/" + item)) ?? [])")
                }
            }
        }
        note("tilde", ("~/Library" as NSString).expandingTildeInPath + " HOME=" + String(cString: getenv("HOME") ?? strdup("unset")))
        if let editor = unit.openEditor() {
            // What an open, idle window costs: processor time used over five seconds, the old way and the new.
            root.addSubview(editor)
            func used() -> Double {
                var u = rusage()
                getrusage(RUSAGE_SELF, &u)
                return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
            }
            await pause(8)
            var costs = ""
            for (mode, label) in [(1, "performance"), (0, "normal"), (2, "saver")] {
                UserDefaults.standard.set(mode, forKey: "SHMode")
                await pause(2)
                let from = used()
                await pause(5)
                costs += String(format: "%@ %.2fs, ", label, used() - from)
            }
            UserDefaults.standard.removeObject(forKey: "SHMode")
            note("cpu", costs + "over 5s")
            unit.closeEditor()
        }
        note("diagnostics", unit.diagnostics)
        note("result", "FINISHED")
        exit(0)
    }
}
#endif
