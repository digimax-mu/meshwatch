import Foundation

/// Where a dropout most likely was. Worked out from who still answers, so it is "likely", never certain.
public struct Fault: Codable, Equatable, Sendable {
    public enum Place: String, Codable, Sendable { case mac, router, internet, nodes }
    public var place: Place
    /// The nodes that went quiet, by key, when `place` is `.nodes`.
    public var units: [String]
    public init(_ place: Place, units: [String] = []) { self.place = place; self.units = units }

    public static let internetKey = "internet"

    /// Reads one round of pings.
    public static func read(_ round: [String: Reading], router: String) -> Fault? {
        func down(_ key: String) -> Bool { round[key]?.isDown ?? false }
        let nodes = round.keys.filter { $0 != router && $0 != internetKey }.sorted()
        let quiet = nodes.filter(down)
        // Internet replies pass through the router, so while they arrive the router is only too busy to answer pings.
        let internetUp = round[internetKey].map { !$0.isDown } ?? false
        if down(router) && !internetUp {
            return quiet.count == nodes.count ? Fault(.mac) : Fault(.router)
        }
        if down(internetKey) { return Fault(.internet) }
        return quiet.isEmpty ? nil : Fault(.nodes, units: quiet)
    }
}

public struct Dropout: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var fault: Fault
    public var seconds: TimeInterval { end.timeIntervalSince(start) }
    public init(start: Date, end: Date, fault: Fault) { self.start = start; self.end = end; self.fault = fault }
}

/// When the Mac moves to another unit it goes on sending to nodes by the way it knew before, for a minute or a few.
/// Until macOS learns the new way those nodes seem silent while nothing is wrong with them.
public struct Roaming: Sendable {
    public static let settles: TimeInterval = 300
    private var unit: String?, moved: Date?
    public init() {}

    /// The unit the Mac is on now. Nil (unknown, or no WiFi for a moment) says nothing.
    public mutating func on(_ now: String?, at date: Date) {
        guard let now else { return }
        if let unit, unit != now { moved = date }
        unit = now
    }

    /// A round without the nodes whose silence proves nothing. A round in which the router is out of reach is left whole:
    /// that is a fault of its own, and the nodes tell where.
    public func trusted(_ round: [String: Reading], router: String, at date: Date) -> [String: Reading] {
        guard let moved, date.timeIntervalSince(moved) < Roaming.settles,
              !(round[router]?.isDown ?? false) || !(round[Fault.internetKey]?.isDown ?? true) else { return round }
        return round.filter { $0.key == router || $0.key == Fault.internetKey || !$0.value.isDown }
    }
}

/// Turns rounds into dropouts. Two bad rounds in a row make one, so a single lost burst is not reported.
public struct DropoutTracker: Sendable {
    public private(set) var current: Dropout?
    private var suspect: Dropout?
    public init() {}

    /// Returns the dropout that this round ended, if it ended one.
    public mutating func take(_ fault: Fault?, at now: Date) -> Dropout? {
        guard let fault else {
            suspect = nil
            guard var done = current else { return nil }
            current = nil
            done.end = now
            return done
        }
        if current != nil {
            current!.end = now
            // Something worse came along: the wider fault explains the narrower one.
            if DropoutTracker.width(fault) > DropoutTracker.width(current!.fault) { current!.fault = fault }
        } else if var started = suspect {
            started.end = now
            if DropoutTracker.width(fault) > DropoutTracker.width(started.fault) { started.fault = fault }
            current = started
            suspect = nil
        } else {
            suspect = Dropout(start: now, end: now, fault: fault)
        }
        return nil
    }

    /// Forgets anything open: the Mac slept or changed network, so nobody saw how it ended.
    public mutating func forget() { current = nil; suspect = nil }

    private static func width(_ fault: Fault) -> Int {
        switch fault.place { case .nodes: 1; case .internet: 2; case .router: 3; case .mac: 4 }
    }
}

public enum Health: String, Sendable {
    case good, weak, down, paused
    /// `recent` is the last few minutes per unit.
    public static func judge(open: Dropout?, recent: [Reading]) -> Health {
        if open != nil { return .down }
        let tried = recent.filter { $0.sent > 0 }
        if tried.isEmpty { return .paused }
        return tried.contains { $0.loss >= 0.03 || ($0.average ?? 0) > 150 } ? .weak : .good
    }
}
