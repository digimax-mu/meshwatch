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
    /// The unit whose signal is coloured; nil for the connection this Mac had.
    @Published var showing: String? { didSet { draw() } }
    /// The layout the router last gave.
    @Published private(set) var told: Told?
    /// Its settings, devices and log from the same reading.
    @Published private(set) var facts: RouterFacts?
    struct Told: Codable { var at: Date, links: [MeshLink] }
    private var before: [SignalMap] = []
    private let folder: URL
    var canUndo: Bool { !before.isEmpty && measuring == nil }

    init(folder: URL = Monitor.historyFolder.deletingLastPathComponent().appendingPathComponent("map")) {
        self.folder = folder
        told = (try? Data(contentsOf: folder.appendingPathComponent("links.json"))).flatMap { try? JSONDecoder().decode(Told.self, from: $0) }
        facts = (try? Data(contentsOf: folder.appendingPathComponent("router.json"))).flatMap { try? JSONDecoder().decode(RouterFacts.self, from: $0) }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("map.json")) else { return }
        do {
            map = try JSONDecoder().decode(SignalMap.self, from: data)
            plan = NSImage(contentsOf: folder.appendingPathComponent("plan.png"))
            draw()
        } catch { problem = "The saved map could not be read. Starting a new one replaces it." }
    }

    func tell(_ links: [MeshLink], _ facts: RouterFacts) {
        self.facts = facts
        let new = Told(at: Date(), links: links)
        told = new
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(new).write(to: folder.appendingPathComponent("links.json"), options: .atomic)
            try JSONEncoder().encode(facts).write(to: folder.appendingPathComponent("router.json"), options: .atomic)
        } catch { problem = "The layout could not be saved: \(error.localizedDescription)" }
    }
    func likely(_ home: Home) -> [MeshLink] { map?.likelyLinks(router: home.router.key, nodes: home.nodes.map(\.key)) ?? [] }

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
    func add(_ house: SignalMap.House) { change { $0.houses.append(house) } }
    func name(_ house: Int, _ name: String) { if map?.houses.indices.contains(house) == true, map?.houses[house].name != name { change { $0.houses[house].name = name } } }
    func turn(_ index: Int, intoRoom room: Bool) { change { $0.turn(index, intoRoom: room) } }
    func turnAllIntoRooms() { change { for index in $0.houses.indices { $0.turn(index, intoRoom: true) } } }
    func erase(at spot: Spot, within far: Double) { if var next = map, next.erase(at: spot, within: far) { change { $0 = next } } }
    /// A drawing gets a larger or smaller sheet; a picture is only told how wide it really is.
    func resize(to metres: Double) {
        guard let map else { return }
        if plan != nil { change { $0.metres = metres } } else if let next = map.resized(to: metres) { change { $0 = next } }
    }
    func fits(_ metres: Double) -> Bool { plan != nil || map?.resized(to: metres) != nil }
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

    func measure(at spot: Spot, router: String?, keys: [String], listening: () -> Void) async {
        guard measuring == nil, map != nil else { return }
        measuring = spot; problem = nil
        var one = await MapModel.measure(at: spot, router: router)
        if one != nil {
            one!.on = Radio.connected(keys: keys)
            listening()
            one!.units = await Radio.listen(keys: keys)
        }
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
                guard let signal = map.signal(at: Spot((Double(column) + 0.5) / Double(wide), (Double(row) + 0.5) / Double(high)), of: showing) else { continue }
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
        add(SignalMap.House(from: Spot(0.06, 0.1), to: Spot(0.36, 0.5), name: "Main house"))
        add(SignalMap.House(from: Spot(0.48, 0.12), to: Spot(0.68, 0.4), name: "Cottage"))
        add(SignalMap.House(from: Spot(0.6, 0.62), to: Spot(0.9, 0.9), name: "Pool house"))
        add(SignalMap.House(from: Spot(0.06, 0.1), to: Spot(0.2, 0.35), name: "Study", isRoom: true))
        add(SignalMap.House(from: Spot(0.2, 0.1), to: Spot(0.36, 0.35), name: "Living room", isRoom: true))
        place("r", at: Spot(0.12, 0.2)); place("a", at: Spot(0.55, 0.22)); place("b", at: Spot(0.72, 0.74))
        for (x, y, signal, r, a, b) in [(0.13, 0.26, -42, -41, -76, -91), (0.28, 0.2, -55, -55, -70, -90), (0.25, 0.43, -58, -58, -74, -88), (0.42, 0.3, -66, -69, -66, -84),
                                        (0.57, 0.27, -45, -76, -45, -80), (0.62, 0.5, -72, -84, -72, -73), (0.76, 0.76, -48, -90, -81, -48)] {
            change { $0.measurements.append(.init(spot: Spot(x, y), at: Date(), signal: signal, noise: -94, channel: 36, router: Reading(sent: 12, got: 12, average: 8),
                                                  units: ["r": Heard(five: r), "a": Heard(five: a), "b": Heard(five: b)], on: signal == r ? "r" : signal == a ? "a" : "b")) }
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
    var draft: [SignalMap.Wall] = []
    var links: [MeshLink] = []
    private let ink = Color(white: 0.1)

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack {
                Color.white
                if let plan = map.plan { Image(nsImage: plan).resizable() } else { grid(size) }
                if let heat = map.heat { Image(decorative: heat, scale: 1).resizable().interpolation(.none) }
                Path { path in
                    for wall in (map.map?.walls ?? []) + (map.map?.houses.filter { !$0.isRoom }.flatMap(\.sides) ?? []) + draft { path.move(to: point(wall.from, size)); path.addLine(to: point(wall.to, size)) }
                }.stroke(ink, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                Path { path in
                    for wall in map.map?.houses.filter(\.isRoom).flatMap(\.sides) ?? [] { path.move(to: point(wall.from, size)); path.addLine(to: point(wall.to, size)) }
                }.stroke(ink.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                ForEach(Array((map.map?.houses.filter(\.isRoom) ?? []).enumerated()), id: \.offset) { _, room in
                    // Inside the room, cut short rather than running over the next one.
                    Text(room.name).font(.caption).foregroundStyle(ink.opacity(0.8)).lineLimit(1).frame(width: max(0, (room.to.x - room.from.x) * size.width - 6))
                        .position(x: (room.from.x + room.to.x) / 2 * size.width, y: room.from.y * size.height + 10)
                }
                ForEach(Array((map.map?.houses.filter { !$0.isRoom } ?? []).enumerated()), id: \.offset) { _, house in
                    Text(house.name).font(.callout.weight(.semibold)).foregroundStyle(ink).fixedSize().position(x: (house.from.x + house.to.x) / 2 * size.width, y: max(10, house.from.y * size.height - 13))
                }
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in linkLine(link, size) }
                ForEach(Array((map.map?.measurements ?? []).enumerated()), id: \.offset) { _, one in
                    let signal = one.signal(of: map.showing)
                    label(signal.map { "\($0)" } ?? "–", signal.map { Strength(Double($0)).colour } ?? .gray).position(point(one.spot, size))
                }
                ForEach((map.map?.units ?? [:]).sorted { $0.key < $1.key }, id: \.key) { key, spot in
                    HStack(spacing: 4) { Image(systemName: "wifi.router.fill"); Text(home?.name(key) ?? "Unit") }
                        .font(.caption.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(ink, in: Capsule()).fixedSize().position(point(spot, size))
                }
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in linkLabel(link, size) }
                if let spot = map.measuring { ProgressView().controlSize(.small).padding(6).background(.white, in: Circle()).shadow(radius: 2).position(point(spot, size)).environment(\.colorScheme, .light) }
            }
        }
        .aspectRatio(map.map?.aspect ?? 4.0 / 3, contentMode: .fit)
        .clipped().border(Color.gray.opacity(0.4))
    }

    @ViewBuilder private func linkLine(_ link: MeshLink, _ size: CGSize) -> some View {
        if let a = map.map?.units[link.node], let b = map.map?.units[link.to] {
            let from = point(a, size), to = point(b, size), colour = link.signal.map { Strength(Double($0)).colour } ?? .gray
            Path { $0.move(to: from); $0.addLine(to: to) }.stroke(ink, lineWidth: 5)
            Path { $0.move(to: from); $0.addLine(to: to) }.stroke(colour, lineWidth: 3)
        }
    }
    /// On top of everything and dark, so that a link is not taken for a reading.
    @ViewBuilder private func linkLabel(_ link: MeshLink, _ size: CGSize) -> some View {
        if let a = map.map?.units[link.node], let b = map.map?.units[link.to] {
            HStack(spacing: 4) {
                Circle().fill(link.signal.map { Strength(Double($0)).colour } ?? .gray).frame(width: 9, height: 9)
                Text(link.signal.map { "\($0) dBm" } ?? link.way).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
            }.padding(.horizontal, 6).padding(.vertical, 3).background(ink, in: RoundedRectangle(cornerRadius: 5)).fixedSize()
                .position(x: (a.x + b.x) / 2 * size.width, y: (a.y + b.y) / 2 * size.height)
        }
    }
    private func point(_ spot: Spot, _ size: CGSize) -> CGPoint { CGPoint(x: spot.x * size.width, y: spot.y * size.height) }
    private func label(_ text: String, _ colour: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(colour).frame(width: 9, height: 9); Text(text).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(ink) }
            .padding(.horizontal, 6).padding(.vertical, 3).background(.white, in: Capsule()).overlay(Capsule().stroke(ink.opacity(0.35))).fixedSize()
    }
    /// How many metres one square of the paper is.
    static func square(_ metres: Double) -> Double { metres <= 24 ? 1 : metres <= 48 ? 2 : metres <= 120 ? 5 : 10 }
    private func grid(_ size: CGSize) -> some View {
        Path { path in
            guard size.width > 0 else { return }
            let step = size.width / (map.map?.metres ?? 60) * MapDrawing.square(map.map?.metres ?? 60)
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
            Text("Signal in dBm from \(map.showing.map { home?.name($0) ?? "one unit" } ?? "the unit this Mac was using"), \(Date().formatted(date: .abbreviated, time: .omitted)). Colour between the measured spots is an estimate.").font(.callout).foregroundStyle(.secondary)
            MapDrawing(map: map, home: home, links: home.map { map.told?.links ?? map.likely($0) } ?? [])
            MapLegend()
        }.padding(24)
    }
}

struct MapWindow: View {
    private enum Mode: Hashable { case houses, rooms, walls, erase, unit(String), measure }
    @ObservedObject var map: MapModel
    @ObservedObject var monitor: Monitor
    var showLayout: () -> Void
    @StateObject private var permission = Permission()
    @State private var mode = Mode.measure
    @State private var draft: [SignalMap.Wall] = []
    @State private var chosen: MeshCore.Measurement?
    @State private var house: Int?
    @State private var houseName = ""
    @State private var showLinks = true
    @State private var zoom = 1.0
    @State private var pinchedFrom: Double?
    @State private var startingOver: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if map.map == nil { welcome } else {
                bar
                HStack { Text(hint).font(.callout).foregroundStyle(.secondary); Spacer(); size }
                if !permission.given { asking }
                canvas; detail; MapLegend()
            }
            if let problem = map.problem { Text(problem).font(.callout).foregroundStyle(.red) }
        }
        .padding(16)
        .frame(minWidth: 900, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity, alignment: .top)
        .confirmationDialog("Start a new map? This one will be deleted.", isPresented: Binding(get: { startingOver != nil }, set: { if !$0 { startingOver = nil } })) {
            Button("Delete and Start Again", role: .destructive) { let start = startingOver; startingOver = nil; DispatchQueue.main.async { start?(); chosen = nil; house = nil; mode = map.plan == nil ? .houses : .measure } }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Text("Map the WiFi signal around your home").font(.title3.bold())
            Text("Draw your houses from memory, or start with a floor plan. Then walk around with this Mac and click where you are standing.").foregroundStyle(.secondary)
            HStack {
                Button("Draw My Own") { map.startBlank(); mode = .houses }.buttonStyle(.borderedProminent)
                Button("Choose a Floor Plan…") { map.choosePlan() }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var asking: some View {
        HStack {
            Image(systemName: "info.circle")
            Text("To hear each unit separately, macOS needs you to allow Location for MeshWatch. It uses this only to tell your units apart.").fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(permission.status == .notDetermined ? "Allow…" : "Open Settings") { permission.ask() }
        }.font(.callout).padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private var bar: some View {
        HStack {
            Picker("Click to", selection: $mode) {
                Text("Measure here").tag(Mode.measure)
                Divider()
                Text("Draw houses").tag(Mode.houses)
                Text("Draw rooms").tag(Mode.rooms)
                Text("Draw walls").tag(Mode.walls)
                Text("Erase").tag(Mode.erase)
                Divider()
                ForEach(monitor.home?.units ?? []) { Text("Place \($0.name)").tag(Mode.unit($0.key)) }
            }.frame(width: 210)
            Button("Undo") { map.undo(); chosen = nil; house = nil }.disabled(!map.canUndo)
            Picker("Show", selection: $map.showing) {
                Text("My connection").tag(String?.none)
                ForEach(monitor.home?.units ?? []) { Text($0.name).tag(Optional($0.key)) }
            }.frame(width: 190)
            Toggle("Links", isOn: $showLinks)
            Spacer()
            Button("Mesh and Router") { showLayout() }
            Menu("Map") {
                Button("New Drawing") { startingOver = { map.startBlank() } }
                Button("New From a Floor Plan…") { startingOver = { map.choosePlan() } }
                Button("Turn All Houses Into Rooms") { map.turnAllIntoRooms(); house = nil }.disabled(!(map.map?.houses.contains { !$0.isRoom } ?? false))
                Button("Remove All Measurements") { map.clearMeasurements(); chosen = nil }.disabled(map.map?.measurements.isEmpty ?? true)
                Divider()
                Button("Export PDF…") { export() }
            }.frame(width: 75)
        }.disabled(map.measuring != nil)
    }

    private var size: some View {
        HStack(spacing: 6) {
            Menu("\(Int(map.map?.metres ?? 0)) m wide") {
                ForEach([15, 20, 30, 40, 60, 80, 100, 150, 200], id: \.self) { metres in
                    Button("\(metres) m wide") { map.resize(to: Double(metres)); chosen = nil }.disabled(!map.fits(Double(metres)))
                }
            }.fixedSize().disabled(map.measuring != nil)
            Button { zoom = max(1, zoom / 1.5) } label: { Image(systemName: "minus.magnifyingglass") }.disabled(zoom <= 1).accessibilityLabel("Zoom out")
            Text("\(Int((zoom * 100).rounded()))%").monospacedDigit().frame(width: 42)
            Button { zoom = min(8, zoom * 1.5) } label: { Image(systemName: "plus.magnifyingglass") }.disabled(zoom >= 8).accessibilityLabel("Zoom in")
        }.controlSize(.small)
    }

    private var hint: String {
        if map.measuring != nil { return permission.given ? "Measuring. Stand still for about ten seconds…" : "Measuring. Stand still for a few seconds…" }
        let paper = map.plan == nil ? " Squares are \(Int(MapDrawing.square(map.map?.metres ?? 60))) m." : ""
        switch mode {
        case .houses: return "Drag from corner to corner of each house, then type its name. Click one to change it." + paper
        case .rooms: return "Drag from corner to corner of each room, then type its name. Click one to change it." + paper
        case .walls: return "Drag to draw each wall." + paper
        case .erase: return "Click a wall, or the edge of a room or house, to remove it."
        case .unit(let key): return "Click where \(monitor.home?.name(key) ?? "the unit") stands."
        case .measure: return "Stand somewhere, then click that place. Also measure right beside each unit."
        }
    }

    private var canvas: some View {
        GeometryReader { space in
            let aspect = map.map?.aspect ?? 4.0 / 3
            let wide = min(space.size.width, space.size.height * aspect) * zoom
            ScrollView([.horizontal, .vertical]) {
                MapDrawing(map: map, home: monitor.home, draft: draft, links: showLinks ? links : [])
                    .overlay(GeometryReader { space in
                        Color.clear.contentShape(Rectangle()).gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { drag in draft = drawing(drag, space.size) }
                                .onEnded { drag in finish(drag, space.size) })
                    })
                    .frame(width: wide, height: wide / aspect)
                    .frame(minWidth: space.size.width, minHeight: space.size.height)
            }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { pinch in pinchedFrom = pinchedFrom ?? zoom; zoom = min(8, max(1, pinchedFrom! * pinch.magnification)) }
                .onEnded { _ in pinchedFrom = nil })
        }
    }
    private var links: [MeshLink] { map.told?.links ?? monitor.home.map { map.likely($0) } ?? [] }

    private func spot(_ point: CGPoint, _ size: CGSize) -> Spot { Spot(point.x / size.width, point.y / size.height) }
    private func corner(_ point: CGPoint, _ size: CGSize) -> Spot {
        let spot = spot(point, size)
        return map.plan == nil ? map.map?.snapped(spot) ?? spot : spot
    }
    private func drawing(_ drag: DragGesture.Value, _ size: CGSize) -> [SignalMap.Wall] {
        let from = corner(drag.startLocation, size), to = corner(drag.location, size)
        switch mode {
        case .houses, .rooms: return SignalMap.House(from: from, to: to, name: "").sides
        case .walls: return [SignalMap.straightened(from: from, to: to, aspect: map.map?.aspect ?? 1)]
        default: return []
        }
    }

    private func finish(_ drag: DragGesture.Value, _ size: CGSize) {
        let drawn = drawing(drag, size)
        draft = []
        guard map.measuring == nil, let plan = map.map else { return }
        let here = spot(drag.location, size), metre = size.width / plan.metres
        let far = hypot(drag.translation.width, drag.translation.height) > 8
        house = nil
        switch mode {
        case .houses, .rooms:
            let room = mode == .rooms
            let new = SignalMap.House(from: corner(drag.startLocation, size), to: corner(drag.location, size), name: plan.nextName(room: room), isRoom: room)
            if far, new.to.x > new.from.x, new.to.y > new.from.y { map.add(new); pick(plan.houses.count) }
            else if let index = plan.box(at: here) { pick(index) }
        case .walls: if far, let wall = drawn.first, wall.from != wall.to { map.add(wall) }
        case .erase: map.erase(at: here, within: 10 / metre)
        case .unit(let key): map.place(key, at: here)
        case .measure:
            let near = plan.measurements.first { abs($0.spot.x * size.width - drag.location.x) < 24 && abs($0.spot.y * size.height - drag.location.y) < 13 }
            if let near { chosen = near; return }
            chosen = nil
            let already = plan.measurements.count
            Task {
                await map.measure(at: here, router: monitor.place == .home ? monitor.home?.router.address : nil, keys: monitor.home?.units.map(\.key) ?? []) { monitor.hold(for: 12) }
                if let all = map.map?.measurements, all.count > already { chosen = all.last }
            }
        }
    }
    private func pick(_ index: Int) { house = index; houseName = map.map?.houses[index].name ?? "" }

    @ViewBuilder private var detail: some View {
        HStack {
            if let wall = draft.first, let plan = map.map {
                let lengths = draft.prefix(2).map { String(format: "%.1f m", plan.metres($0.from, $0.to)) }
                Text(draft.count == 1 ? plan.metres(wall.from, wall.to).formatted(.number.precision(.fractionLength(1))) + " m" : lengths.joined(separator: " by ")).monospacedDigit()
            } else if let house {
                TextField("Name", text: $houseName).frame(width: 200).onSubmit { map.name(house, houseName); self.house = nil }
                Picker("Kind", selection: Binding(get: { map.map?.houses.indices.contains(house) == true && map.map!.houses[house].isRoom },
                                                 set: { map.name(house, houseName); map.turn(house, intoRoom: $0); houseName = map.map?.houses[house].name ?? "" })) {
                    Text("House").tag(false); Text("Room").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Button("Done") { map.name(house, houseName); self.house = nil }.controlSize(.small)
            } else if let chosen {
                Text(words(chosen)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                Button("Remove") { map.remove(chosen); self.chosen = nil }.controlSize(.small)
            } else { Text("Places measured: \(map.map?.measurements.count ?? 0). Colour between them is an estimate.") }
        }.font(.callout).frame(minHeight: 24)
    }

    private func words(_ one: MeshCore.Measurement) -> String {
        var parts = ["\(one.signal) dBm\(one.on.map { " from \(monitor.home?.name($0) ?? "a unit")" } ?? ""), \(Strength(Double(one.signal)).words.lowercased())"]
        if let router = one.router { parts.append("router \(Words.percent(router.loss)) lost, \(Words.ms(router.average))") }
        if let units = one.units {
            parts.append("Heard: " + (monitor.home?.units ?? []).map { unit in "\(unit.name) \(units[unit.key]?.best.map { "\($0)" } ?? "not heard")" }.joined(separator: ", "))
        }
        return parts.joined(separator: ". ") + ". \(one.at.formatted(date: .abbreviated, time: .shortened))"
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "WiFi signal map.pdf"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        if !MapPage(map: map, home: monitor.home).environment(\.colorScheme, .light).frame(width: 1100).background(.white).writePDF(to: file) {
            let alert = NSAlert(); alert.messageText = "The map could not be saved there."; alert.runModal()
        }
    }
}
