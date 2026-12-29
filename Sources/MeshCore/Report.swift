import Foundation

/// Everything the report shows, worked out once from the history.
public struct Report: Sendable {
    public struct Point: Identifiable, Sendable {
        public var id: String { "\(unit)-\(at.timeIntervalSince1970)" }
        public let at: Date
        public let unit: String
        public let reading: Reading
    }
    public struct Flow: Identifiable, Sendable { public var id: Date { at }; public let at: Date; public let bytes: Bytes }
    public struct Test: Identifiable, Sendable { public var id: Date { at }; public let at: Date; public let result: SpeedTest }

    public let from: Date
    public let to: Date
    public let step: TimeInterval
    public let totals: [String: Reading]
    public let points: [Point]
    public let flows: [Flow]
    public let traffic: Bytes
    public let dropouts: [Dropout]
    /// Time with at least one dropout open. Two at the same time count once.
    public let dropped: TimeInterval
    public let tests: [Test]
    public let apps: [(name: String, bytes: Bytes)]
    /// Share of the period that was actually watched, 0 to 1: a sleeping Mac sees nothing.
    public let watched: Double

    public init(_ entries: [Entry], from: Date, to: Date, step: TimeInterval) {
        self.from = from; self.to = to; self.step = step
        var totals: [String: Reading] = [:], buckets: [Date: [String: Reading]] = [:], flows: [Date: Bytes] = [:]
        var apps: [String: Bytes] = [:], traffic = Bytes(), minutes = Set<Int>()
        for entry in entries {
            if let minute = entry.minute {
                let slot = Date(timeIntervalSince1970: (entry.at.timeIntervalSince1970 / step).rounded(.down) * step)
                for (unit, reading) in minute.units {
                    totals[unit] = totals[unit]?.adding(reading) ?? reading
                    buckets[slot, default: [:]][unit] = buckets[slot]?[unit]?.adding(reading) ?? reading
                }
                flows[slot] = (flows[slot] ?? Bytes()) + minute.traffic
                traffic = traffic + minute.traffic
                minutes.insert(Int(entry.at.timeIntervalSince1970 / 60))
            }
            for (name, bytes) in entry.apps ?? [:] { apps[name] = (apps[name] ?? Bytes()) + bytes }
        }
        self.totals = totals
        points = buckets.flatMap { slot, units in units.map { Point(at: slot, unit: $0.key, reading: $0.value) } }
            .sorted { ($0.at, $0.unit) < ($1.at, $1.unit) }
        self.flows = flows.map { Flow(at: $0.key, bytes: $0.value) }.sorted { $0.at < $1.at }
        self.traffic = traffic
        dropouts = entries.compactMap(\.dropout).sorted { $0.start > $1.start }
        var seconds = 0.0, reached = Date.distantPast
        for drop in dropouts.reversed() where drop.end > reached {
            seconds += drop.end.timeIntervalSince(max(drop.start, reached)); reached = drop.end
        }
        dropped = seconds
        tests = entries.compactMap { entry in entry.speed.map { Test(at: entry.at, result: $0) } }.sorted { $0.at > $1.at }
        self.apps = apps.map { (name: $0.key, bytes: $0.value) }.sorted { ($1.bytes.total, $0.name) < ($0.bytes.total, $1.name) }
        watched = min(1, Double(minutes.count) * 60 / max(60, to.timeIntervalSince(from)))
    }
}
