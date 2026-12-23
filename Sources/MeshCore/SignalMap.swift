import Foundation

/// A place on the plan, as shares of its width and height, so that a map survives any window size.
public struct Spot: Codable, Equatable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = min(1, max(0, x)); self.y = min(1, max(0, y)) }
    /// Distance in plan widths. `aspect` is width over height.
    public func distance(to other: Spot, aspect: Double) -> Double { hypot(x - other.x, (y - other.y) / aspect) }
    /// Distance in plan widths to the line between two spots.
    public func distance(toLine from: Spot, _ to: Spot, aspect: Double) -> Double {
        let (dx, dy) = (to.x - from.x, (to.y - from.y) / aspect), (px, py) = (x - from.x, (y - from.y) / aspect)
        let length = dx * dx + dy * dy, along = length == 0 ? 0 : min(1, max(0, (px * dx + py * dy) / length))
        return hypot(px - along * dx, py - along * dy)
    }
}

/// What the Mac heard from one unit, in dBm, on each band.
public struct Heard: Codable, Equatable, Sendable {
    public var two: Int?, five: Int?
    public init(two: Int? = nil, five: Int? = nil) { self.two = two; self.five = five }
    public var best: Int? { [two, five].compactMap { $0 }.max() }
    public mutating func take(_ signal: Int, channel: Int) {
        if channel <= 14 { two = max(two ?? signal, signal) } else { five = max(five ?? signal, signal) }
    }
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
    /// Every unit heard here, by unit key. Nil when macOS did not let the app tell units apart.
    public var units: [String: Heard]?
    /// The unit this Mac was connected to.
    public var on: String?
    public init(spot: Spot, at: Date, signal: Int, noise: Int, channel: Int, router: Reading?, units: [String: Heard]? = nil, on: String? = nil) {
        self.spot = spot; self.at = at; self.signal = signal; self.noise = noise; self.channel = channel; self.router = router
        self.units = units; self.on = on
    }
    /// dBm of one unit, or of the connection when `unit` is nil.
    public func signal(of unit: String?) -> Int? { unit.map { units?[$0]?.best } ?? signal }
}

/// A radio link between two units.
public struct MeshLink: Codable, Equatable, Sendable {
    public var node: String, to: String
    /// Nil for a cable, or when the router did not say.
    public var signal: Int?
    /// "5 GHz", "2.4 GHz", "6 GHz" or "Cable".
    public var way: String
    public init(node: String, to: String, signal: Int?, way: String) { self.node = node; self.to = to; self.signal = signal; self.way = way }
}

public struct SignalMap: Codable, Equatable, Sendable {
    public struct Wall: Codable, Equatable, Sendable {
        public var from: Spot, to: Spot
        public init(from: Spot, to: Spot) { self.from = from; self.to = to }
    }
    public struct House: Codable, Equatable, Sendable {
        public var from: Spot, to: Spot, name: String
        /// Nil on maps from before 0.3.1, which had houses only.
        private var room: Bool?
        public var isRoom: Bool { get { room ?? false } set { room = newValue } }
        public init(from: Spot, to: Spot, name: String, isRoom: Bool = false) {
            room = isRoom
            self.from = Spot(min(from.x, to.x), min(from.y, to.y)); self.to = Spot(max(from.x, to.x), max(from.y, to.y)); self.name = name
        }
        public var sides: [Wall] {
            let a = Spot(to.x, from.y), b = Spot(from.x, to.y)
            return [Wall(from: from, to: a), Wall(from: a, to: to), Wall(from: to, to: b), Wall(from: b, to: from)]
        }
        public func holds(_ spot: Spot) -> Bool { (from.x...to.x).contains(spot.x) && (from.y...to.y).contains(spot.y) }
    }
    /// Width over height of the plan.
    public var aspect: Double
    /// How many metres the plan is wide.
    public var metres: Double
    public var houses: [House] = []
    public var walls: [Wall] = []
    /// Unit key → where it stands.
    public var units: [String: Spot] = [:]
    public var measurements: [Measurement] = []
    public init(aspect: Double, metres: Double = 60) { self.aspect = aspect; self.metres = metres }

    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        aspect = try box.decode(Double.self, forKey: .aspect)
        // Maps from 0.2 had neither a size nor houses.
        metres = try box.decodeIfPresent(Double.self, forKey: .metres) ?? 60
        houses = try box.decodeIfPresent([House].self, forKey: .houses) ?? []
        walls = try box.decode([Wall].self, forKey: .walls)
        units = try box.decode([String: Spot].self, forKey: .units)
        measurements = try box.decode([Measurement].self, forKey: .measurements)
    }

    /// How far one measurement speaks for the floor around it, in metres.
    public static let reach = 5.0
    /// A measurement this near a unit, in metres, hears about what the unit hears.
    public static let beside = 3.0

    public func metres(_ a: Spot, _ b: Spot) -> Double { a.distance(to: b, aspect: aspect) * metres }

    /// The likely signal at a spot, from the measurements near it, the nearest counting most.
    /// Nil where nobody has measured close by: an unmeasured corner stays blank.
    public func signal(at spot: Spot, of unit: String? = nil) -> Double? {
        var sum = 0.0, weights = 0.0
        for one in measurements {
            guard let signal = one.signal(of: unit) else { continue }
            let distance = metres(one.spot, spot)
            guard distance <= SignalMap.reach else { continue }
            if distance < 0.02 { return Double(signal) }
            let weight = 1 / (distance * distance)
            sum += Double(signal) * weight; weights += weight
        }
        return weights > 0 ? sum / weights : nil
    }

    // MARK: Drawing

    /// A wall drawn nearly level or nearly upright is meant to be exactly so.
    public static func straightened(from: Spot, to: Spot, aspect: Double) -> Wall {
        let across = abs(to.x - from.x), down = abs(to.y - from.y) / aspect
        if down < across * 0.15 { return Wall(from: from, to: Spot(to.x, from.y)) }
        if across < down * 0.15 { return Wall(from: from, to: Spot(from.x, to.y)) }
        return Wall(from: from, to: to)
    }

    /// The nearest half metre, so that corners meet and lengths are round.
    public func snapped(_ spot: Spot) -> Spot {
        let step = 0.5
        return Spot((spot.x * metres / step).rounded() * step / metres, (spot.y * metres / aspect / step).rounded() * step / (metres / aspect))
    }

    /// The same drawing on a larger or smaller sheet: everything keeps its size in metres. Nil if it would not fit.
    public func resized(to wide: Double) -> SignalMap? {
        let share = metres / wide
        let all = houses.flatMap { [$0.from, $0.to] } + walls.flatMap { [$0.from, $0.to] } + Array(units.values) + measurements.map(\.spot)
        guard all.allSatisfy({ $0.x * share <= 1.0001 && $0.y * share <= 1.0001 }) else { return nil }
        func moved(_ spot: Spot) -> Spot { Spot(spot.x * share, spot.y * share) }
        var new = self
        new.metres = wide
        new.houses = houses.map { House(from: moved($0.from), to: moved($0.to), name: $0.name, isRoom: $0.isRoom) }
        new.walls = walls.map { Wall(from: moved($0.from), to: moved($0.to)) }
        new.units = units.mapValues(moved)
        new.measurements = measurements.map { var one = $0; one.spot = moved($0.spot); return one }
        return new
    }

    /// "Room 4" when Room 3 is the highest in use, so that a name never comes twice.
    public func nextName(room: Bool) -> String {
        let word = room ? "Room " : "House "
        return word + "\((houses.compactMap { $0.name.hasPrefix(word) ? Int($0.name.dropFirst(word.count)) : nil }.max() ?? 0) + 1)"
    }

    /// The smallest box around a spot: a room rather than the house it is in.
    public func box(at spot: Spot) -> Int? {
        func area(_ index: Int) -> Double { (houses[index].to.x - houses[index].from.x) * (houses[index].to.y - houses[index].from.y) }
        return houses.indices.filter { houses[$0].holds(spot) }.min { area($0) < area($1) }
    }

    /// Turns one box into a room or back. A name the app gave is replaced; one that was typed stays.
    public mutating func turn(_ index: Int, intoRoom room: Bool) {
        guard houses[index].isRoom != room else { return }
        let parts = houses[index].name.split(separator: " ")
        if parts.count == 2, parts[0] == (room ? "House" : "Room"), Int(parts[1]) != nil { houses[index].name = nextName(room: room) }
        houses[index].isRoom = room
    }

    /// Rubs out the wall or house whose line is nearest to `spot`, within `metres`. False if there is none.
    public mutating func erase(at spot: Spot, within far: Double) -> Bool {
        func away(_ wall: Wall) -> Double { spot.distance(toLine: wall.from, wall.to, aspect: aspect) * metres }
        let wall = walls.indices.min { away(walls[$0]) < away(walls[$1]) }.map { ($0, away(walls[$0])) }
        let house = houses.indices.map { index in (index, houses[index].sides.map(away).min()!) }.min { $0.1 < $1.1 }
        if let wall, wall.1 <= far, wall.1 <= house?.1 ?? .infinity { walls.remove(at: wall.0); return true }
        if let house, house.1 <= far { houses.remove(at: house.0); return true }
        return false
    }

    // MARK: Links

    /// What passes between units, judged from measurements taken right beside them: for each unit
    /// the newest such measurement says how loud every other unit is there.
    public func heardBeside(_ unit: String) -> [String: Heard]? {
        guard let place = units[unit] else { return nil }
        return measurements.filter { $0.units != nil && metres($0.spot, place) <= SignalMap.beside }.max { $0.at < $1.at }?.units?.filter { $0.key != unit }
    }

    /// The likely layout: starting at the router, always the strongest link to a unit not yet reached.
    public func likelyLinks(router: String, nodes: [String]) -> [MeshLink] {
        var pairs: [Set<String>: MeshLink] = [:]
        for one in [router] + nodes {
            for (other, heard) in heardBeside(one) ?? [:] where other == router || nodes.contains(other) {
                guard let signal = heard.five ?? heard.two else { continue }
                let link = MeshLink(node: one, to: other, signal: signal, way: heard.five != nil ? "5 GHz" : "2.4 GHz")
                if let known = pairs[[one, other]], known.signal! >= signal { continue }
                pairs[[one, other]] = link
            }
        }
        var reached: Set = [router], links: [MeshLink] = []
        while let next = pairs.values.filter({ reached.contains($0.node) != reached.contains($0.to) }).max(by: { ($0.signal!, $0.node) < ($1.signal!, $1.node) }) {
            let (new, old) = reached.contains(next.to) ? (next.node, next.to) : (next.to, next.node)
            links.append(MeshLink(node: new, to: old, signal: next.signal, way: next.way))
            reached.insert(new)
        }
        return links
    }
}

public enum Tree {
    /// The units in the order a layout is read, with how deep each one hangs. Units that hang on nothing known come last, depth nil.
    public static func order(router: String, nodes: [String], links: [MeshLink]) -> [(key: String, depth: Int?)] {
        var rows: [(key: String, depth: Int?)] = [], seen: Set<String> = []
        func visit(_ key: String, _ depth: Int) {
            guard seen.insert(key).inserted else { return }
            rows.append((key, depth))
            for link in links where link.to == key && nodes.contains(link.node) { visit(link.node, depth + 1) }
        }
        visit(router, 0)
        return rows + nodes.filter { !seen.contains($0) }.map { ($0, nil) }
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
