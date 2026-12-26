import Foundation

public struct Minute: Codable, Equatable, Sendable {
    public var units: [String: Reading]
    public var traffic: Bytes
    public init(units: [String: Reading], traffic: Bytes) { self.units = units; self.traffic = traffic }
}

public struct SpeedTest: Codable, Equatable, Sendable {
    /// Megabits a second; nil when the test did not finish.
    public var down: Double?
    public var up: Double?
    /// Pings sent while the line was busy.
    public var busy: [String: Reading]
    /// The unit this Mac was on from start to finish, and how strongly it heard it (dBm). Nil when not known, on a cable, or on tests from before 0.5.0.
    public var unit: String?
    public var signal: Int?
    public init(down: Double?, up: Double?, busy: [String: Reading], unit: String? = nil, signal: Int? = nil) {
        self.down = down; self.up = up; self.busy = busy; self.unit = unit; self.signal = signal
    }
}

/// How fast the internet was through one unit.
public struct SpeedByUnit: Equatable, Sendable {
    public var unit: String
    /// The middle of the last three finished tests: one test alone can be far off.
    public var down: Double, up: Double
    public var tests: Int, last: Date, signal: Int?
    public init(unit: String, down: Double, up: Double, tests: Int, last: Date, signal: Int?) {
        self.unit = unit; self.down = down; self.up = up; self.tests = tests; self.last = last; self.signal = signal
    }

    public static func compare(_ tests: [(at: Date, result: SpeedTest)]) -> [SpeedByUnit] {
        func middle(_ values: [Double]) -> Double {
            let sorted = values.sorted(), half = sorted.count / 2
            return sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
        }
        let done = tests.filter { $0.result.unit != nil && $0.result.down != nil && $0.result.up != nil }.sorted { $0.at > $1.at }
        return Dictionary(grouping: done, by: { $0.result.unit! }).map { unit, all in
            let recent = all.prefix(3)
            return SpeedByUnit(unit: unit, down: middle(recent.map { $0.result.down! }), up: middle(recent.map { $0.result.up! }),
                             tests: all.count, last: all[0].at, signal: all[0].result.signal)
        }.sorted { ($1.down, $0.unit) < ($0.down, $1.unit) }
    }
}

/// One line of the history file. Exactly one of the optional parts is filled.
public struct Entry: Codable, Equatable, Sendable {
    public var at: Date
    public var minute: Minute?
    public var dropout: Dropout?
    public var speed: SpeedTest?
    public var apps: [String: Bytes]?
    public init(at: Date, minute: Minute? = nil, dropout: Dropout? = nil, speed: SpeedTest? = nil, apps: [String: Bytes]? = nil) {
        self.at = at; self.minute = minute; self.dropout = dropout; self.speed = speed; self.apps = apps
    }
}

/// One file a day, one JSON line an entry, on this Mac only. A line cut short by a crash spoils only itself.
public final class History: @unchecked Sendable {
    public static let keptDays = 30
    public let folder: URL
    private let lock = NSLock()

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func dayName(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }
    private func file(_ date: Date) -> URL { folder.appendingPathComponent(History.dayName(date) + ".jsonl") }

    public func add(_ entry: Entry) throws {
        lock.lock(); defer { lock.unlock() }
        var line = try JSONEncoder().encode(entry)
        line.append(0x0A)
        let file = file(entry.at)
        guard FileManager.default.fileExists(atPath: file.path) else { try line.write(to: file); return }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        if end > 0 {
            try handle.seek(toOffset: end - 1)
            if try handle.read(upToCount: 1) != Data([0x0A]) { line.insert(0x0A, at: 0) }
        }
        try handle.write(contentsOf: line)
    }

    public func entries(from: Date, to: Date) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        var found: [Entry] = []
        let calendar = Calendar(identifier: .gregorian)
        var day = calendar.startOfDay(for: from)
        while day <= to {
            if let data = try? Data(contentsOf: file(day)) {
                for line in data.split(separator: 0x0A) {
                    if let entry = try? JSONDecoder().decode(Entry.self, from: line), entry.at >= from, entry.at <= to { found.append(entry) }
                }
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return found
    }

    /// Removes day files older than `keptDays`. Only files named as this class names them are touched.
    public func prune(now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let oldest = History.dayName(now.addingTimeInterval(-Double(History.keptDays) * 86400))
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == "jsonl", name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil, name < oldest else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
