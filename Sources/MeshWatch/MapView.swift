import AppKit
import CoreWLAN
import MeshCore
import SwiftUI
import UniformTypeIdentifiers

/// The one map, kept beside the history on this Mac: map.json, and plan.png when a picture was chosen.
@MainActor
final class MapModel: ObservableObject {
    @Published private(set) var map: SignalMap?
    @Published private(set) var plan: NSImage?
    @Published private(set) var heat: CGImage?
    @Published private(set) var measuring: Spot?
    @Published private(set) var problem: String?
    private var before: [SignalMap] = []
    private let folder: URL
    var canUndo: Bool { !before.isEmpty && measuring == nil }

    init(folder: URL = Monitor.historyFolder.deletingLastPathComponent().appendingPathComponent("map")) {
        self.folder = folder
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("map.json")) else { return }
        do {
            map = try JSONDecoder().decode(SignalMap.self, from: data)
            plan = NSImage(contentsOf: folder.appendingPathComponent("plan.png"))
            draw()
        } catch { problem = "The saved map could not be read. Starting a new one replaces it." }
    }

    // MARK: The plan

    func startBlank() { begin(SignalMap(aspect: 4.0 / 3), plan: nil) }

    func choosePlan() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .pdf]
        panel.message = "Choose a floor plan: a picture, a photo of a sketch, or a PDF"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        guard let image = NSImage(contentsOf: file), image.size.width > 0, image.size.height > 0 else { problem = "That file could not be opened as a picture."; return }
        // A copy at a sensible size, so that the map does not depend on the original staying where it is.
        let scale = min(2400 / max(image.size.width, image.size.height), 4)
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        guard let copy = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                          hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: copy)
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        guard let png = copy.representation(using: .png, properties: [:]) else { problem = "That picture could not be copied."; return }
        begin(SignalMap(aspect: size.width / size.height), plan: png)
    }

    private func begin(_ new: SignalMap, plan png: Data?) {
        let file = folder.appendingPathComponent("plan.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let png { try png.write(to: file, options: .atomic) } else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } catch { problem = "The plan could not be saved: \(error.localizedDescription)"; return }
        plan = png.flatMap { NSImage(data: $0) }
        before = []; problem = nil
        map = new
        changed()
    }

    // MARK: Changing it

    private func change(_ edit: (inout SignalMap) -> Void) {
        guard var next = map else { return }
        before.append(next)
        edit(&next)
        map = next
        changed()
    }
    func add(_ wall: SignalMap.Wall) { change { $0.walls.append(wall) } }
    func place(_ unit: String, at spot: Spot) { change { $0.units[unit] = spot } }
    func remove(_ one: MeshCore.Measurement) { change { $0.measurements.removeAll { $0 == one } } }
    func clearMeasurements() { change { $0.measurements = [] } }
    func undo() { if let last = before.popLast() { map = last; changed() } }

    private func changed() {
        draw()
        guard let map else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(map).write(to: folder.appendingPathComponent("map.json"), options: .atomic)
        } catch { problem = "The map could not be saved: \(error.localizedDescription)" }
    }

    // MARK: Measuring

    func measure(at spot: Spot, router: String?) async {
        guard measuring == nil, map != nil else { return }
        measuring = spot; problem = nil
        let one = await MapModel.measure(at: spot, router: router)
        measuring = nil
        if let one { change { $0.measurements.append(one) } } else { problem = "This Mac is not on WiFi, so there was no signal to measure." }
    }

    /// Three seconds at one spot: the middle of twelve signal readings, and pings to the router meanwhile.
    nonisolated static func measure(at spot: Spot, router: String?) async -> MeshCore.Measurement? {
        async let pings: Reading? = { if let router { await Tool.ping(router, count: 12, every: 0.2, within: 4) } else { nil } }()
        var signals: [Int] = [], noises: [Int] = [], channel = 0
        for _ in 0..<12 {
            if let wifi = CWWiFiClient.shared().interface(), wifi.rssiValue() < 0 {
                signals.append(wifi.rssiValue()); noises.append(wifi.noiseMeasurement()); channel = wifi.wlanChannel()?.channelNumber ?? channel
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        let router = await pings
        guard let signal = Middle.of(signals), let noise = Middle.of(noises) else { return nil }
        return MeshCore.Measurement(spot: spot, at: Date(), signal: signal, noise: noise, channel: channel, router: router)
    }

    // MARK: Colouring

    private func draw() {
        heat = nil
        guard let map, !map.measurements.isEmpty else { return }
        let wide = 240, high = max(1, Int(240 / map.aspect))
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        for row in 0..<high {
            for column in 0..<wide {
                guard let signal = map.signal(at: Spot((Double(column) + 0.5) / Double(wide), (Double(row) + 0.5) / Double(high))) else { continue }
                let colour = Strength(signal).hex, alpha = 0.5, at = (row * wide + column) * 4
                for part in 0..<3 { pixels[at + part] = UInt8(Double(colour >> (16 - 8 * part) & 255) * alpha) }
                pixels[at + 3] = UInt8(255 * alpha)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return }
        heat = CGImage(width: wide, height: high, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: wide * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Made-up readings for pictures of the window (`--snapshot`).
    func pretend() {
        startBlank()
        func wall(_ a: Double, _ b: Double, _ c: Double, _ d: Double) { add(.init(from: Spot(a, b), to: Spot(c, d))) }
        wall(0.08, 0.1, 0.92, 0.1); wall(0.92, 0.1, 0.92, 0.9); wall(0.92, 0.9, 0.08, 0.9); wall(0.08, 0.9, 0.08, 0.1); wall(0.5, 0.1, 0.5, 0.6); wall(0.5, 0.75, 0.92, 0.75)
        place("r", at: Spot(0.18, 0.2)); place("a", at: Spot(0.84, 0.82))
        for (x, y, signal) in [(0.2, 0.32, -42), (0.4, 0.3, -55), (0.25, 0.65, -58), (0.45, 0.8, -66), (0.62, 0.3, -72), (0.82, 0.25, -83), (0.7, 0.6, -76), (0.75, 0.83, -52)] {
            change { $0.measurements.append(.init(spot: Spot(x, y), at: Date(), signal: signal, noise: -94, channel: 36, router: Reading(sent: 12, got: 12, average: 8))) }
        }
    }
}

extension Strength {
    var hex: UInt32 { [0x0AAC23, 0xFBB315, 0xF18A59, 0xDC3C3D][rawValue] }
    var colour: Color { Color(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}

/// The plan with everything on it. Always on white: plans are drawn on paper.
struct MapDrawing: View {
    @ObservedObject var map: MapModel
    let home: Home?
    var draft: SignalMap.Wall?
    private let ink = Color(white: 0.1)

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack {
                Color.white
                if let plan = map.plan { Image(nsImage: plan).resizable() } else { grid(size) }
                if let heat = map.heat { Image(decorative: heat, scale: 1).resizable().interpolation(.none) }
                Path { path in
                    for wall in (map.map?.walls ?? []) + [draft].compactMap({ $0 }) { path.move(to: point(wall.from, size)); path.addLine(to: point(wall.to, size)) }
                }.stroke(ink, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                ForEach(Array((map.map?.measurements ?? []).enumerated()), id: \.offset) { _, one in
                    label("\(one.signal)", Strength(Double(one.signal)).colour).position(point(one.spot, size))
                }
                ForEach((map.map?.units ?? [:]).sorted { $0.key < $1.key }, id: \.key) { key, spot in
                    HStack(spacing: 4) { Image(systemName: "wifi.router.fill"); Text(home?.name(key) ?? "Unit") }
                        .font(.caption.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(ink, in: Capsule()).fixedSize().position(point(spot, size))
                }
                if let spot = map.measuring { ProgressView().controlSize(.small).padding(6).background(.white, in: Circle()).shadow(radius: 2).position(point(spot, size)).environment(\.colorScheme, .light) }
            }
        }
        .aspectRatio(map.map?.aspect ?? 4.0 / 3, contentMode: .fit)
        .clipped().border(Color.gray.opacity(0.4))
    }

    private func point(_ spot: Spot, _ size: CGSize) -> CGPoint { CGPoint(x: spot.x * size.width, y: spot.y * size.height) }
    private func label(_ text: String, _ colour: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(colour).frame(width: 9, height: 9); Text(text).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(ink) }
            .padding(.horizontal, 6).padding(.vertical, 3).background(.white, in: Capsule()).overlay(Capsule().stroke(ink.opacity(0.35))).fixedSize()
    }
    private func grid(_ size: CGSize) -> some View {
        Path { path in
            guard size.width > 0 else { return }
            let step = size.width / 24
            for x in stride(from: step, to: size.width, by: step) { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: size.height)) }
            for y in stride(from: step, to: size.height, by: step) { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: size.width, y: y)) }
        }.stroke(Color(white: 0.9), lineWidth: 1)
    }
}

struct MapLegend: View {
    var body: some View {
        HStack(spacing: 16) {
            ForEach(Strength.allCases, id: \.self) { band in
                HStack(spacing: 5) { RoundedRectangle(cornerRadius: 3).fill(band.colour).frame(width: 14, height: 14); Text("\(band.words), \(band.range)") }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

/// What is exported.
struct MapPage: View {
    @ObservedObject var map: MapModel
    let home: Home?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("WiFi signal map").font(.title2.bold())
            Text("Signal in dBm as this Mac received it, \(Date().formatted(date: .abbreviated, time: .omitted)). Colour between the measured spots is an estimate.").font(.callout).foregroundStyle(.secondary)
            MapDrawing(map: map, home: home)
            MapLegend()
        }.padding(24)
    }
}

struct MapWindow: View {
    private enum Mode: Hashable { case walls, unit(String), measure }
    @ObservedObject var map: MapModel
    @ObservedObject var monitor: Monitor
    @State private var mode = Mode.measure
    @State private var draft: SignalMap.Wall?
    @State private var chosen: MeshCore.Measurement?
    @State private var startingOver: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if map.map == nil { welcome } else { bar; Text(hint).font(.callout).foregroundStyle(.secondary); canvas; detail; MapLegend() }
            if let problem = map.problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .padding(16)
        .frame(minWidth: 780, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .top)
        .confirmationDialog("Start a new map? This one will be deleted.", isPresented: Binding(get: { startingOver != nil }, set: { if !$0 { startingOver = nil } })) {
            Button("Delete and Start Again", role: .destructive) { let start = startingOver; startingOver = nil; DispatchQueue.main.async { start?(); mode = map.plan == nil ? .walls : .measure } }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Text("Map the WiFi signal around your home").font(.title3.bold())
            Text("Start with a floor plan. Then walk around with this Mac and click where you are standing.").foregroundStyle(.secondary)
            HStack {
                Button("Choose a Floor Plan…") { map.choosePlan() }.buttonStyle(.borderedProminent)
                Button("Draw My Own") { map.startBlank(); mode = .walls }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var bar: some View {
        HStack {
            Picker("Click to", selection: $mode) {
                Text("Measure here").tag(Mode.measure)
                Text("Draw walls").tag(Mode.walls)
                ForEach(monitor.home?.units ?? []) { Text("Place \($0.name)").tag(Mode.unit($0.key)) }
            }.frame(width: 260)
            Button("Undo") { map.undo(); chosen = nil }.disabled(!map.canUndo)
            Spacer()
            Menu("Map") {
                Button("New From a Floor Plan…") { startingOver = { map.choosePlan() } }
                Button("New Drawing") { startingOver = { map.startBlank() } }
                Button("Remove All Measurements") { map.clearMeasurements(); chosen = nil }.disabled(map.map?.measurements.isEmpty ?? true)
            }.frame(width: 80)
            Button("Export PDF…") { export() }.disabled(map.map?.measurements.isEmpty ?? true)
        }.disabled(map.measuring != nil)
    }

    private var hint: String {
        if map.measuring != nil { return "Measuring for three seconds. Stand still…" }
        switch mode {
        case .walls: return "Drag to draw each wall."
        case .unit(let key): return "Click where \(monitor.home?.name(key) ?? "the unit") stands."
        case .measure: return "Stand somewhere, wait a few seconds for WiFi to settle, then click that place on the plan. Click a reading to see more."
        }
    }

    private var canvas: some View {
        MapDrawing(map: map, home: monitor.home, draft: draft)
            .overlay(GeometryReader { space in
                Color.clear.contentShape(Rectangle()).gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in if mode == .walls { draft = wall(drag, space.size) } }
                        .onEnded { drag in finish(drag, space.size) })
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func spot(_ point: CGPoint, _ size: CGSize) -> Spot { Spot(point.x / size.width, point.y / size.height) }
    private func wall(_ drag: DragGesture.Value, _ size: CGSize) -> SignalMap.Wall {
        SignalMap.straightened(from: spot(drag.startLocation, size), to: spot(drag.location, size), aspect: map.map?.aspect ?? 1)
    }

    private func finish(_ drag: DragGesture.Value, _ size: CGSize) {
        defer { draft = nil }
        guard map.measuring == nil else { return }
        switch mode {
        case .walls: if hypot(drag.translation.width, drag.translation.height) > 8 { map.add(wall(drag, size)) }
        case .unit(let key): map.place(key, at: spot(drag.location, size))
        case .measure:
            let near = map.map?.measurements.first { abs($0.spot.x * size.width - drag.location.x) < 24 && abs($0.spot.y * size.height - drag.location.y) < 13 }
            if let near { chosen = near; return }
            chosen = nil
            let already = map.map?.measurements.count ?? 0
            Task {
                await map.measure(at: spot(drag.location, size), router: monitor.place == .home ? monitor.home?.router.address : nil)
                if let all = map.map?.measurements, all.count > already { chosen = all.last }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        HStack {
            if let chosen {
                Text("\(chosen.signal) dBm, \(Strength(Double(chosen.signal)).words.lowercased()). \(chosen.signal - chosen.noise) dB above the noise, channel \(chosen.channel)."
                    + (chosen.router.map { " Router: \(Words.percent($0.loss)) lost, \(Words.ms($0.average))." } ?? "") + " \(chosen.at.formatted(date: .abbreviated, time: .shortened))").monospacedDigit()
                Button("Remove") { map.remove(chosen); self.chosen = nil }.controlSize(.small)
            } else { Text("Places measured: \(map.map?.measurements.count ?? 0). Colour between them is an estimate.") }
        }.font(.callout).frame(minHeight: 22)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "WiFi signal map.pdf"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        if !MapPage(map: map, home: monitor.home).environment(\.colorScheme, .light).frame(width: 800).background(.white).writePDF(to: file) {
            let alert = NSAlert(); alert.messageText = "The map could not be saved there."; alert.runModal()
        }
    }
}
