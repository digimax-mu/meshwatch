import AppKit
import MeshCore
import ServiceManagement
import SwiftUI

extension Health {
    var colour: NSColor { switch self { case .good: .systemGreen; case .weak: .systemOrange; case .down: .systemRed; case .paused: .secondaryLabelColor } }
    /// The shape changes too, so the state does not rest on colour alone.
    var symbol: String { switch self { case .good: "wifi"; case .weak: "wifi.exclamationmark"; case .down: "wifi.slash"; case .paused: "wifi.circle" } }
    var words: String { switch self { case .good: "Steady"; case .weak: "Losing some packets or slow to answer"; case .down: "Connection dropped"; case .paused: "Not watching" } }
    var icon: NSImage {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "MeshWatch: \(words)")!
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium).applying(.init(paletteColors: [colour])))!
        image.isTemplate = false
        return image
    }
}

struct Panel: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var updates: Updates
    var showReport: () -> Void
    var showMap: () -> Void
    var showLayout: () -> Void
    @State private var settings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if let problem = monitor.problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if monitor.home != nil && monitor.place != .looking { units; facts }
            buttons
            if settings { Divider(); SettingsList(monitor: monitor, updates: updates) }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    private var title: String {
        switch monitor.place {
        case .unset: "Choose a network to watch"
        case .looking: "Looking for the router and nodes…"
        case .away: "On another network, not watching"
        case .offline: "This Mac is offline"
        case .home: monitor.health.words
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: monitor.health.symbol).foregroundStyle(Color(nsColor: monitor.health.colour)).font(.title3)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                if monitor.place == .home {
                    Text("This Mac now: \(Words.mbps(monitor.rate.down)) down, \(Words.mbps(monitor.rate.up)) up Mbps")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
        }
    }

    private var units: some View {
        let sums = monitor.tenMinutes
        return Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 5) {
            GridRow {
                Text("Last 10 minutes").gridColumnAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Text("Reply"); Text("Lost")
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(monitor.home!.units.map(\.key) + [Fault.internetKey], id: \.self) { key in
                GridRow {
                    Text(monitor.home!.name(key)).lineLimit(1)
                    Text(monitor.latest[key]?.isDown == true ? "no answer" : Words.ms(sums[key]?.average))
                    Text(sums[key].map { Words.percent($0.loss) } ?? "–")
                        .foregroundStyle((sums[key]?.loss ?? 0) >= 0.03 ? Color.red : Color.primary)
                }.monospacedDigit()
            }
        }
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let open = monitor.open {
                Text("Dropped since \(open.start.formatted(date: .omitted, time: .shortened)): \(Words.place(open.fault, monitor.home))").foregroundStyle(.red)
            } else if let last = monitor.lastDropout {
                Text("Last dropout: \(last.start.formatted(.relative(presentation: .named))), \(Words.length(last.seconds)). \(Words.place(last.fault, monitor.home))")
            } else { Text("No dropouts recorded yet") }
            if let test = monitor.lastTest {
                if let down = test.result.down {
                    let lost = monitor.home.flatMap { test.result.busy[$0.router.key]?.loss }
                    Text("Speed: \(Words.mbps(down)) down, \(Words.mbps(test.result.up)) up Mbps" + (lost.map { ", \(Words.percent($0)) lost while busy" } ?? ""))
                } else { Text("The last speed test did not finish") }
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var buttons: some View {
        if monitor.home == nil {
            Text("MeshWatch looks for the router and its mesh nodes on the network this Mac is using now.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button("Watch This Network") { Task { await monitor.watchThisNetwork() } }
                .buttonStyle(.borderedProminent).disabled(monitor.place == .looking)
        } else {
            HStack {
                Button(monitor.testing ? "Testing…" : "Speed") { Task { await monitor.testSpeed() } }
                    .disabled(monitor.testing || monitor.place != .home)
                Button("Report") { showReport() }
                Button("Map") { showMap() }
                Button("Mesh") { showLayout() }
                Spacer()
                Button { settings.toggle() } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(updates.words).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            Spacer()
            if let waiting = updates.waiting { Button("Update to \(waiting.version.description)") { Task { await updates.install() } }.disabled(updates.busy) }
            Button("Quit") { NSApp.terminate(nil) }
        }.controlSize(.small)
    }
}

private struct SettingsList: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var updates: Updates
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(monitor.home?.units ?? []) { unit in
                HStack {
                    TextField("Name", text: Binding(get: { monitor.home?.name(unit.key) ?? "" }, set: { monitor.rename(unit.key, to: $0) }))
                        .textFieldStyle(.roundedBorder)
                    Text(unit.address).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if unit.key != monitor.home?.router.key {
                        Button { monitor.remove(unit.key) } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                            .accessibilityLabel("Stop watching \(unit.name)")
                    }
                }
            }
            Toggle("Tell me when the connection drops", isOn: $monitor.alerts)
            Toggle("Test speed once a day", isOn: $monitor.dailyTest)
            Toggle("Open at login", isOn: $atLogin).onChange(of: atLogin) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { atLogin = SMAppService.mainApp.status == .enabled }
            }
            Toggle("Install updates by itself", isOn: $updates.automatic).disabled(!updates.isOn)
            HStack {
                Button("Check for Updates") { Task { await updates.check() } }.disabled(!updates.isOn || updates.busy)
                Button("Look for Nodes Again") { Task { await monitor.watchThisNetwork() } }.disabled(monitor.testing)
            }.controlSize(.small)
        }
    }
}
