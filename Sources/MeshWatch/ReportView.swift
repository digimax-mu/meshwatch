import AppKit
import Charts
import MeshCore
import SwiftUI

private func shade(_ light: UInt32, _ dark: UInt32) -> Color {
    func colour(_ hex: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1) }
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? colour(dark) : colour(light) })
}
private let blue = shade(0x257DE0, 0x338CED), orange = shade(0xF47230, 0xE76624), surface = shade(0xFFFFFF, 0x191919)

struct ReportWindow: View {
    @ObservedObject var monitor: Monitor
    @State private var days = 1
    @State private var report: Report?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Period", selection: $days) { Text("24 hours").tag(1); Text("7 days").tag(7) }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
                Spacer()
                Button("Refresh") { report = monitor.report(days: days) }
                Button("Export PDF…") { export() }.disabled(report == nil)
            }.padding(12)
            Divider()
            ScrollView { if let report, let home = monitor.home { ReportPage(report: report, home: home) } else { Text("Nothing recorded yet").padding(40) } }
        }
        .frame(minWidth: 680, minHeight: 500)
        .background(surface)
        .task(id: days) { report = monitor.report(days: days) }
    }

    private func export() {
        guard let report, let home = monitor.home else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "MeshWatch \(Date().formatted(.iso8601.year().month().day())).pdf"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        if !ReportPage(report: report, home: home).environment(\.colorScheme, .light).frame(width: 720).background(.white).writePDF(to: file) {
            let alert = NSAlert(); alert.messageText = "The report could not be saved there."; alert.runModal()
        }
    }
}

extension View {
    /// One long page, so that no chart is cut in two.
    @MainActor func writePDF(to file: URL) -> Bool {
        var saved = false
        ImageRenderer(content: self).render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let context = CGContext(file as CFURL, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil); draw(context); context.endPDFPage(); context.closePDF()
            saved = true
        }
        return saved
    }
}

struct ReportPage: View {
    let report: Report
    let home: Home

    private var keys: [String] { home.units.map(\.key) + [Fault.internetKey] }
    private var range: ClosedRange<Date> { report.from...report.to }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Network report").font(.title2.bold())
                Text("\(report.from.formatted(date: .abbreviated, time: .shortened)) to \(report.to.formatted(date: .abbreviated, time: .shortened)). Watched \(Words.percent(report.watched)) of that time; nothing is recorded while the Mac sleeps or is elsewhere.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 28) {
                figure("\(report.dropouts.count)", report.dropouts.count == 1 ? "dropout" : "dropouts")
                figure(Words.length(report.dropouts.reduce(0) { $0 + $1.seconds }), "without connection")
                figure(Words.bytes(report.traffic.into), "downloaded by this Mac")
                figure(Words.bytes(report.traffic.out), "uploaded by this Mac")
            }
            section("Replies from each unit", "Pings every 10 seconds, with the line in normal use") {
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
                    GridRow { Text("Unit").gridColumnAlignment(.leading); Text("Lost"); Text("Average"); Text("Slowest"); Text("Pings") }
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(keys, id: \.self) { key in
                        let total = report.totals[key]
                        GridRow { Text(home.name(key)); Text(total.map { Words.percent($0.loss) } ?? "–"); Text(Words.ms(total?.average)); Text(Words.ms(total?.worst)); Text("\(total?.sent ?? 0)") }.monospacedDigit()
                    }
                }
            }
            section("Packets lost over time", "Share of pings lost. A gap means the Mac was not watching") {
                ForEach(keys, id: \.self) { key in LossChart(name: home.name(key), points: report.points.filter { $0.unit == key }, step: report.step, range: range) }
            }
            section("Traffic on this Mac", "All data in and out of this Mac, not the whole house. Speed tests are left out") { TrafficChart(flows: report.flows, step: report.step, range: range) }
            section("Apps using the most", "Approximate: short connections between looks are missed") {
                if report.apps.isEmpty { none("Collected every 10 minutes; nothing yet") }
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
                    if !report.apps.isEmpty { GridRow { Text("App").gridColumnAlignment(.leading); Text("Down"); Text("Up") }.font(.caption).foregroundStyle(.secondary) }
                    ForEach(report.apps.prefix(10), id: \.name) { app in GridRow { Text(app.name); Text(Words.bytes(app.bytes.into)); Text(Words.bytes(app.bytes.out)) }.monospacedDigit() }
                }
            }
            section("Dropouts", "The place is worked out from which units still answered, so it is likely, not certain") {
                if report.dropouts.isEmpty { none("None recorded") }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    ForEach(Array(report.dropouts.prefix(40).enumerated()), id: \.offset) { _, drop in
                        GridRow { Text(drop.start.formatted(date: .abbreviated, time: .standard)); Text(Words.length(drop.seconds)); Text(Words.place(drop.fault, home)) }.monospacedDigit()
                    }
                }
                if report.dropouts.count > 40 { none("and \(report.dropouts.count - 40) earlier") }
            }
            section("Speed tests", "Lost while busy: pings to the router lost while the line was full") {
                if report.tests.isEmpty { none("None yet") }
                Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 6) {
                    if !report.tests.isEmpty { GridRow { Text("When").gridColumnAlignment(.leading); Text("Down Mbps"); Text("Up Mbps"); Text("Lost while busy") }.font(.caption).foregroundStyle(.secondary) }
                    ForEach(report.tests.prefix(20)) { test in
                        GridRow {
                            Text(test.at.formatted(date: .abbreviated, time: .shortened))
                            Text(test.result.down.map { Words.mbps($0) } ?? "did not finish"); Text(Words.mbps(test.result.up))
                            Text(test.result.busy[home.router.key].map { Words.percent($0.loss) } ?? "–")
                        }.monospacedDigit()
                    }
                }
            }
        }
        .padding(24).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func figure(_ value: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(value).font(.title3.weight(.semibold)); Text(words).font(.caption).foregroundStyle(.secondary) }
    }
    private func none(_ words: String) -> some View { Text(words).font(.callout).foregroundStyle(.secondary) }
    private func section<Content: View>(_ title: String, _ note: String?, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            content()
        }
    }
}

private struct LossChart: View {
    let name: String
    let points: [Report.Point]
    let step: TimeInterval
    let range: ClosedRange<Date>
    @State private var hover: Date?

    var body: some View {
        // One small chart a unit, on one scale unless something is worse than 20%.
        let top = max(0.2, points.map(\.reading.loss).max() ?? 0)
        let at = hover.flatMap { date in points.first { date >= $0.at && date < $0.at + step } }
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name).font(.caption)
                Spacer()
                if let at { Text("\(at.at.formatted(date: .abbreviated, time: .shortened)): \(Words.percent(at.reading.loss)) lost, \(Words.ms(at.reading.average))").font(.caption).foregroundStyle(.secondary) }
            }
            Chart {
                ForEach(points) { point in
                    // Watched and nothing lost still shows as a thin line on the floor; not watched shows nothing.
                    RectangleMark(xStart: .value("From", max(point.at, range.lowerBound)), xEnd: .value("To", point.at + step * 0.85),
                                  yStart: .value("Floor", 0), yEnd: .value("Lost", max(point.reading.loss, top * 0.025)))
                        .foregroundStyle(blue.opacity(point.reading.loss == 0 ? 0.35 : 1))
                }
            }
            .chartXScale(domain: range, range: .plotDimension(endPadding: 22)).chartYScale(domain: 0...top)
            .chartYAxis { AxisMarks(values: [0, top]) { value in AxisGridLine(); AxisValueLabel { Text(Words.percent(value.as(Double.self) ?? 0)).frame(width: 34, alignment: .leading) } } }
            .chartXSelection(value: $hover)
            .frame(height: 58)
        }
    }
}

private struct TrafficChart: View {
    let flows: [Report.Flow]
    let step: TimeInterval
    let range: ClosedRange<Date>
    @State private var hover: Date?

    var body: some View {
        let at = hover.flatMap { date in flows.first { date >= $0.at && date < $0.at + step } }
        Text(at.map { "\($0.at.formatted(date: .abbreviated, time: .shortened)): \(Words.bytes($0.bytes.into)) down, \(Words.bytes($0.bytes.out)) up" } ?? " ").font(.caption).foregroundStyle(.secondary)
        Chart {
            ForEach(flows) { flow in
                bar(flow, 0.02, 0.45, flow.bytes.into, "Down")
                bar(flow, 0.5, 0.93, flow.bytes.out, "Up")
            }
        }
        .chartForegroundStyleScale(["Down": blue, "Up": orange])
        .chartXScale(domain: range, range: .plotDimension(endPadding: 22))
        .chartYAxis { AxisMarks { value in AxisGridLine(); AxisValueLabel { Text(Words.bytes(Int64(value.as(Double.self) ?? 0))) } } }
        .chartXSelection(value: $hover)
        .frame(height: 150)
    }
    private func bar(_ flow: Report.Flow, _ start: Double, _ end: Double, _ bytes: Int64, _ name: String) -> some ChartContent {
        RectangleMark(xStart: .value("From", max(flow.at + step * start, range.lowerBound)), xEnd: .value("To", max(flow.at + step * end, range.lowerBound)),
                      yStart: .value("Floor", 0.0), yEnd: .value("Data", Double(bytes))).foregroundStyle(by: .value("Direction", name))
    }
}
