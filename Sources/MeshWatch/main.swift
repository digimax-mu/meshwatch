import AppKit
import MeshCore
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let monitor = Monitor()
    let updates = Updates()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        monitor.start()
        updates.mayRestart = { [weak self] in self.map { !$0.monitor.testing && $0.window?.isVisible != true } ?? true }
        updates.start()
    }
    func applicationWillTerminate(_ notification: Notification) { monitor.stop() }

    func showReport() {
        if window == nil {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 720), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            made.title = "MeshWatch Report"
            made.isReleasedWhenClosed = false
            made.delegate = self
            made.center()
            window = made
        }
        // Made afresh each time, so that the report is always of now.
        window!.contentView = NSHostingView(rootView: ReportWindow(monitor: monitor))
        NSApp.activate(ignoringOtherApps: true)
        window!.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) { window?.contentView = nil }
}

struct MeshWatchApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra { Panel(monitor: delegate.monitor, updates: delegate.updates, showReport: delegate.showReport) } label: { MenuIcon(monitor: delegate.monitor) }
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
    let nodes = await Tool.findNodes(gateway: route.gateway, sweep: true)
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
    for scheme in [ColorScheme.light, .dark] {
        let name = scheme == .light ? "light" : "dark"
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let back = scheme == .light ? Color.white : Color(white: 0.1)
        try png(Panel(monitor: monitor, updates: Updates(), showReport: {}).environment(\.colorScheme, scheme).background(back), folder.appendingPathComponent("panel-\(name).png"))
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
} else if let index = arguments.firstIndex(of: "--snapshot"), index + 1 < arguments.count {
    try snapshot(URL(fileURLWithPath: arguments[index + 1]))
} else {
    MeshWatchApp.main()
}
