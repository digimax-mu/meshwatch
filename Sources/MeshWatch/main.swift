import AppKit
import MeshCore
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let monitor = Monitor()
    let updates = Updates()
    lazy var map = MapModel()
    private var windows: [String: NSWindow] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.start()
        updates.mayRestart = { [weak self] in self.map { me in !me.monitor.testing && !me.windows.values.contains { $0.isVisible } } ?? true }
        updates.start()
        if CommandLine.arguments.contains("--map") { showMap() }
    }
    /// Opened again while it runs. macOS hides menu bar icons when there is no room, so this has to work without the icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let open = windows.values.first(where: { $0.isVisible || $0.isMiniaturized }) {
            open.deminiaturize(nil)
            NSApp.activate(ignoringOtherApps: true)
            open.makeKeyAndOrderFront(nil)
        } else { showLayout() }
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { monitor.stop() }

    // Made afresh each time, so that the report is always of now.
    func showReport() { show("MeshWatch Report", ReportWindow(monitor: monitor)) }
    func showMap() { show("MeshWatch Signal Map", MapWindow(map: map, monitor: monitor, showLayout: showLayout), wide: 1240, high: 900) }
    func showLayout() { show("MeshWatch Mesh and Router", LayoutWindow(map: map, monitor: monitor, showMap: showMap)) }

    private func show(_ title: String, _ view: some View, wide: Double = 860, high: Double = 720) {
        let room = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let window = windows[title] ?? {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: min(wide, room.width - 40), height: min(high, room.height - 60)), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            made.title = title
            made.isReleasedWhenClosed = false
            made.delegate = self
            made.center()
            windows[title] = made
            return made
        }()
        window.contentView = NSHostingView(rootView: view)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { (notification.object as? NSWindow)?.contentView = nil }
}

struct MeshWatchApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra { Panel(monitor: delegate.monitor, updates: delegate.updates, showReport: delegate.showReport, showMap: delegate.showMap, showLayout: delegate.showLayout) } label: { MenuIcon(monitor: delegate.monitor) }
            .menuBarExtraStyle(.window)
    }
}

private struct MenuIcon: View {
    @ObservedObject var monitor: Monitor
    var body: some View { Image(nsImage: monitor.health.icon) }
}

/// `--check`: finds the router and nodes and pings them once, in a terminal, without saving anything.
func checkOnce() async {
    guard let route = await Tool.route(fallback: nil) else { print("No network."); return }
    let home = UserDefaults.standard.data(forKey: "home").flatMap { try? JSONDecoder().decode(Home.self, from: $0) }
    let saved = home?.router.address == route.gateway ? home!.addresses : [:]
    let nodes = saved.merging(await Tool.findNodes(gateway: route.gateway, sweep: true, saved: saved)) { $1 }
    var targets = nodes; targets["router"] = route.gateway; targets[Fault.internetKey] = Monitor.internet
    for (key, reading) in await Tool.pingAll(targets, count: 10, every: 0.2, within: 5).sorted(by: { $0.key < $1.key }) {
        print("\(key)  \(targets[key]!)  \(Words.percent(reading.loss)) lost  \(Words.ms(reading.average))")
    }
    print("traffic counters: \(Tool.counters(of: route.interface).map { "\($0.into) in, \($0.out) out" } ?? "none")")
}

/// `--snapshot <folder>`: pictures of the panel and the report, drawn from made-up readings.
@MainActor func snapshot(_ folder: URL) throws {
    let monitor = Monitor(folder: folder.appendingPathComponent("pretend-history"))
    monitor.pretend()
    let now = Date(), from = now - 86400
    var entries: [Entry] = []
    for minute in stride(from: 0, to: 1440, by: 1) where !(500...800).contains(minute) {
        let bad = (1000...1030).contains(minute)
        entries.append(Entry(at: from + Double(minute) * 60, minute: Minute(units: [
            "r": Reading(sent: 30, got: bad ? 24 : 30, average: 8, worst: 80), "a": Reading(sent: 30, got: 30, average: 5, worst: 20),
            "b": Reading(sent: 30, got: minute % 90 == 0 ? 20 : 30, average: 22, worst: 200), Fault.internetKey: Reading(sent: 30, got: bad ? 25 : 30, average: 24, worst: 300)],
            traffic: Bytes(into: Int64(minute % 200) * 90_000, out: Int64(minute % 130) * 30_000))))
    }
    entries.append(Entry(at: now - 25000, dropout: Dropout(start: now - 25020, end: now - 25000, fault: Fault(.router))))
    entries.append(Entry(at: now - 7200, speed: SpeedTest(down: 86, up: 111, busy: ["r": Reading(sent: 50, got: 39)])))
    entries.append(Entry(at: now - 600, apps: ["Safari": Bytes(into: 812_000_000, out: 22_000_000), "Dropbox": Bytes(into: 9_000_000, out: 300_000_000)]))
    let map = MapModel(folder: folder.appendingPathComponent("pretend-map"))
    map.pretend()
    try png(MapPage(map: map, home: monitor.home!).environment(\.colorScheme, .light).frame(width: 720).background(.white), folder.appendingPathComponent("map.png"))
    try png(LinkTree(home: monitor.home!, links: map.likely(monitor.home!)).environment(\.colorScheme, .light).padding(20).background(.white), folder.appendingPathComponent("tree.png"))
    var facts = RouterFacts(at: now, layout: Data(), settings: nil, devices: nil, log: nil, keys: [])
    facts.settings = ["smart_connect_x": "1", "wl0_channel": "0", "wl1_channel": "0", "wl0_bw": "1", "wl1_bw": "1", "wl0_user_rssi": "-70", "wl1_user_rssi": "-70", "wl0_txpower": "100", "wl1_txpower": "100", "acs_dfs": "1"]
    facts.channelTwo = 5; facts.channelFive = 36
    facts.nodes = [.init(key: "r", way: nil, two: nil, five: nil, firmware: "1", newer: nil), .init(key: "a", way: "5 GHz", two: -56, five: -83, firmware: "1", newer: nil), .init(key: "b", way: "5 GHz", two: -67, five: -84, firmware: "1", newer: nil)]
    facts.devices = [.init(name: "Kitchen tablet", unit: "r", band: "5 GHz", signal: -79), .init(name: "Phone", unit: "a", band: "2.4 GHz", signal: -64), .init(name: "Television", unit: "b", band: "5 GHz", signal: -48)]
    facts.kicked = [.init(name: "Kitchen tablet", times: 79), .init(name: "Phone", times: 23), .init(name: "Watch", times: 4)]
    facts.rejoined = ["b": 3]; facts.rejoinedAt = ["b": now - 3000]; facts.logFrom = now - 21600; facts.logTo = now
    for scheme in [ColorScheme.light, .dark] {
        let name = scheme == .light ? "light" : "dark"
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let back = scheme == .light ? Color.white : Color(white: 0.1)
        try png(Panel(monitor: monitor, updates: Updates(), showReport: {}, showMap: {}, showLayout: {}).environment(\.colorScheme, scheme).background(back), folder.appendingPathComponent("panel-\(name).png"))
        let pages = HStack(alignment: .top, spacing: 0) {
            ForEach([LayoutWindow.Tab.settings, .devices, .log], id: \.self) { tab in
                VStack(alignment: .leading, spacing: 18) { FactsPage(facts: facts, home: monitor.home!, tab: tab) }.fixedSize(horizontal: false, vertical: true).padding(20).frame(width: 680, alignment: .topLeading)
            }
        }
        try png(pages.environment(\.colorScheme, scheme).background(back), folder.appendingPathComponent("router-\(name).png"))
        try png(SpeedTable(rows: SpeedByUnit.compare(monitor.tests), home: monitor.home!).padding(20).environment(\.colorScheme, scheme).background(back), folder.appendingPathComponent("speed-\(name).png"))
        try png(ReportPage(report: Report(entries, from: from, to: now, step: 900), home: monitor.home!).environment(\.colorScheme, scheme).frame(width: 720).background(back), folder.appendingPathComponent("report-\(name).png"))
    }
}
@MainActor private func png(_ view: some View, _ file: URL) throws {
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.cgImage, let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: file)
}

let arguments = CommandLine.arguments
if arguments.contains("--check") {
    await checkOnce()
} else if arguments.contains("--router") {
    // Only whether the router's secure page answers; nobody signs in.
    let route = await Tool.route(fallback: nil)
    do { print("secure page: \(try await RouterReader(address: route?.gateway ?? "").answers())") } catch { print(error.localizedDescription) }
} else if arguments.contains("--measure") {
    let route = await Tool.route(fallback: nil)
    print(await MapModel.measure(at: Spot(0, 0), router: route?.gateway).map { "\($0.signal) dBm, noise \($0.noise), channel \($0.channel), router \($0.router.map { "\($0.got)/\($0.sent) \(Words.ms($0.average))" } ?? "not asked")" } ?? "This Mac is not on WiFi.")
} else if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    try snapshot(URL(fileURLWithPath: arguments[index + 1]))
} else {
    MeshWatchApp.main()
}
