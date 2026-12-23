import Foundation

/// A place on the plan, as shares of its width and height, so that a map survives any window size.
public struct Spot: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = min(1, max(0, x)); self.y = min(1, max(0, y)) }
    /// Distance in plan widths. `aspect` is width over height.
    public func distance(to other: Spot, aspect: Double) -> Double { hypot(x - other.x, (y - other.y) / aspect) }
}

public struct Measurement: Codable, Equatable, Sendable {
    public var spot: Spot
    public var at: Date
    /// dBm; nearer nought is stronger.
    public var signal: Int
    public var noise: Int
    public var channel: Int
    /// Pings to the router from this spot, when it could be asked.
    public var router: Reading?
    public init(spot: Spot, at: Date, signal: Int, noise: Int, channel: Int, router: Reading?) {
        self.spot = spot; self.at = at; self.signal = signal; self.noise = noise; self.channel = channel; self.router = router
    }
}

public struct SignalMap: Codable, Equatable, Sendable {
    public struct Wall: Codable, Equatable, Sendable {
        public var from: Spot, to: Spot
        public init(from: Spot, to: Spot) { self.from = from; self.to = to }
    }
    /// Width over height of the plan.
    public var aspect: Double
    public var walls: [Wall] = []
    /// Unit key → where it stands.
    public var units: [String: Spot] = [:]
    public var measurements: [Measurement] = []
    public init(aspect: Double) { self.aspect = aspect }

    /// How far one measurement speaks for the floor around it, in plan widths.
    public static let reach = 0.16

    /// The likely signal at a spot, from the measurements near it, the nearest counting most.
    /// Nil where nobody has measured close by: an unmeasured corner stays blank.
    public func signal(at spot: Spot) -> Double? {
        var sum = 0.0, weights = 0.0
        for one in measurements {
            let distance = one.spot.distance(to: spot, aspect: aspect)
            guard distance <= SignalMap.reach else { continue }
            if distance < 0.0005 { return Double(one.signal) }
            let weight = 1 / (distance * distance)
            sum += Double(one.signal) * weight; weights += weight
        }
        return weights > 0 ? sum / weights : nil
    }

    /// A wall drawn nearly level or nearly upright is meant to be exactly so.
    public static func straightened(from: Spot, to: Spot, aspect: Double) -> Wall {
        let across = abs(to.x - from.x), down = abs(to.y - from.y) / aspect
        if down < across * 0.15 { return Wall(from: from, to: Spot(to.x, from.y)) }
        if across < down * 0.15 { return Wall(from: from, to: Spot(from.x, to.y)) }
        return Wall(from: from, to: to)
    }
}

public enum Strength: Int, CaseIterable, Sendable {
    case strong, fair, weak, poor
    public init(_ signal: Double) { self = signal >= -60 ? .strong : signal >= -70 ? .fair : signal >= -80 ? .weak : .poor }
    public var words: String { ["Strong", "Fair", "Weak", "Very weak"][rawValue] }
    public var range: String { ["-60 dBm or better", "-61 to -70", "-71 to -80", "below -80"][rawValue] }
}

public enum Middle {
    /// The middle value: one odd sample does not move it.
    public static func of(_ values: [Int]) -> Int? { values.isEmpty ? nil : values.sorted()[values.count / 2] }
}
