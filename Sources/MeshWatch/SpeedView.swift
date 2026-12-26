import MeshCore
import SwiftUI

/// Speed through each unit, side by side. A test only covers the unit the Mac is on, so the Mac has to be carried round.
struct SpeedPage: View {
    @ObservedObject var monitor: Monitor
    let home: Home
    @StateObject private var permission = Permission()
    @State private var here: (unit: String, signal: Int)?
    @State private var looked = false

    var body: some View {
        Text("This Mac is on").font(.title3.bold())
        HStack(spacing: 10) {
            if let here {
                Text(home.name(here.unit)).fontWeight(.semibold)
                Circle().fill(Strength(Double(here.signal)).colour).frame(width: 9, height: 9).accessibilityHidden(true)
                Text("\(here.signal) dBm").monospacedDigit()
            } else if looked { Text("Unknown unit").foregroundStyle(.secondary) }
            Spacer()
            if monitor.testing { ProgressView().controlSize(.small) }
            Button(monitor.testing ? "Testing…" : "Test Speed Here") { Task { await monitor.testSpeed() } }.disabled(monitor.testing || monitor.place != .home)
        }
        .task {
            while !Task.isCancelled {
                let route = await Tool.route(fallback: home.interface)
                here = Radio.now(keys: home.units.map(\.key), interface: route?.interface ?? home.interface)
                looked = true
                try? await Task.sleep(for: .seconds(3))
            }
        }
        if looked, here == nil {
            if permission.given {
                Text("The Mac is on a cable, or on a unit MeshWatch does not know yet: click Read Again above.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack { Text("macOS needs you to allow Location before it tells units apart.").foregroundStyle(.secondary); Button("Allow…") { permission.ask() } }
            }
        } else if let here, here.signal < -65 {
            Text("Move within 2 or 3 metres of a unit first. If the Mac stays on a far one, turn its WiFi off and on.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Divider()
        Text("Speed through each unit").font(.title3.bold())
        SpeedTable(rows: SpeedByUnit.compare(monitor.tests), home: home)
        Text("Megabits a second, from the last 7 days: the middle of each unit's last three tests. Test each unit two or three times while nobody is streaming.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct SpeedTable: View {
    let rows: [SpeedByUnit]
    let home: Home

    var body: some View {
        let most = max(1, rows.map { max($0.down, $0.up) }.max() ?? 1)
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
            GridRow { Text("Unit"); Text("Download"); Text("Upload"); Text("Signal"); Text("Tests"); Text("Last") }.font(.caption).foregroundStyle(.secondary)
            ForEach(rows, id: \.unit) { row in
                GridRow {
                    Text(home.name(row.unit)).fontWeight(.semibold).lineLimit(1)
                    bar(row.down, of: most)
                    bar(row.up, of: most)
                    Text(row.signal.map { "\($0) dBm" } ?? "–").monospacedDigit()
                    Text("\(row.tests)").monospacedDigit()
                    Text(row.last.formatted(.dateTime.day().month().hour().minute())).foregroundStyle(.secondary).fixedSize()
                }
            }
            ForEach(home.units.filter { unit in !rows.contains { $0.unit == unit.key } }) { unit in
                GridRow { Text(unit.name).fontWeight(.semibold).lineLimit(1); Text("Not tested yet").foregroundStyle(.secondary).gridCellColumns(5) }
            }
        }
    }
    private func bar(_ value: Double, of most: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(Words.mbps(value)).monospacedDigit()
            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor).frame(width: max(3, 100 * value / most), height: 6).accessibilityHidden(true)
        }.frame(width: 100, alignment: .leading)
    }
}
