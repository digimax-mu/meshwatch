import Foundation

/// What one burst of pings to one address came to. Times are milliseconds; nil when nothing came back.
public struct Reading: Codable, Equatable, Sendable {
    public var sent: Int
    public var got: Int
    public var average: Double?
    public var worst: Double?

    public init(sent: Int, got: Int, average: Double? = nil, worst: Double? = nil) {
        self.sent = sent; self.got = got; self.average = average; self.worst = worst
    }

    /// Share of pings lost, 0 to 1.
    public var loss: Double { sent == 0 ? 0 : Double(sent - got) / Double(sent) }
    /// More than half of a burst lost counts as "not answering".
    public var isDown: Bool { sent > 0 && loss >= 0.6 }

    /// Two bursts as one. The average is weighted by the replies behind it.
    public func adding(_ other: Reading) -> Reading {
        let replies = got + other.got
        let sum = (average ?? 0) * Double(got) + (other.average ?? 0) * Double(other.got)
        return Reading(sent: sent + other.sent, got: replies, average: replies > 0 ? sum / Double(replies) : nil,
                       worst: [worst, other.worst].compactMap { $0 }.max())
    }
}

public enum Parse {
    /// The summary lines of /sbin/ping. `expected` stands in for the count when ping could not send at all
    /// ("No route to host"), which is a loss and must not be read as "nothing was tried".
    public static func ping(_ text: String, expected: Int) -> Reading {
        var sent = 0, got = 0
        var average: Double?, worst: Double?
        for line in text.split(separator: "\n") {
            if line.contains("packets transmitted") {
                let numbers = line.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }) }
                if numbers.count >= 2 { sent = numbers[0] ?? 0; got = numbers[1] ?? 0 }
            } else if line.contains("min/avg/max"), let values = line.split(separator: "=").last {
                let parts = values.trimmingCharacters(in: .whitespaces).split(separator: "/")
                if parts.count >= 3 { average = Double(parts[1]); worst = Double(parts[2]) }
            }
        }
        if sent == 0 { return Reading(sent: expected, got: 0) }
        return Reading(sent: sent, got: min(got, sent), average: average, worst: worst)
    }

    /// `arp -an` as address → hardware address, leaving out incomplete entries.
    public static func arp(_ text: String) -> [String: String] {
        var table: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let words = line.split(separator: " ")
            guard words.count > 3, words[2] == "at", let mac = MAC.normal(String(words[3])) else { continue }
            table[words[1].trimmingCharacters(in: CharacterSet(charactersIn: "()"))] = mac
        }
        return table
    }

    /// `route -n get default` as gateway and interface.
    public static func route(_ text: String) -> (gateway: String, interface: String)? {
        var found: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { found[parts[0]] = parts[1] }
        }
        guard let gateway = found["gateway"], let interface = found["interface"], IPv4.isAddress(gateway) else { return nil }
        return (gateway, interface)
    }

    /// Whether a web reply is the page an AiMesh node shows ("log in to the main router instead").
    /// A phone or a television behind a node shares its hardware address, so the address alone cannot tell.
    public static func isMeshNode(_ reply: String) -> Bool {
        let text = reply.lowercased()
        return text.contains("server: httpd/") && text.contains("message.htm")
    }

    /// networkQuality's -c output. Nil when the test did not finish.
    public static func speed(_ text: String) -> (down: Double, up: Double)? {
        guard let start = text.firstIndex(of: "{"),
              let object = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any],
              let down = (object["dl_throughput"] as? NSNumber)?.doubleValue,
              let up = (object["ul_throughput"] as? NSNumber)?.doubleValue, down > 0 || up > 0 else { return nil }
        return (down / 1_000_000, up / 1_000_000)
    }

    /// `nettop -P -L 1 -x -J bytes_in,bytes_out` as "name.pid" → running totals.
    public static func nettop(_ text: String) -> [String: Bytes] {
        var table: [String: Bytes] = [:]
        for line in text.split(separator: "\n") {
            var parts = line.split(separator: ",", omittingEmptySubsequences: false)
            if parts.last?.isEmpty == true { parts.removeLast() }
            guard parts.count >= 3, let out = Int64(parts[parts.count - 1]), let into = Int64(parts[parts.count - 2]) else { continue }
            table[parts.dropLast(2).joined(separator: ",")] = Bytes(into: into, out: out)
        }
        return table
    }
}

public struct Bytes: Codable, Equatable, Sendable {
    public var into: Int64
    public var out: Int64
    public init(into: Int64 = 0, out: Int64 = 0) { self.into = into; self.out = out }
    public var total: Int64 { into + out }
    public static func + (a: Bytes, b: Bytes) -> Bytes { Bytes(into: a.into + b.into, out: a.out + b.out) }

    /// What moved between two looks at one app's total. nettop adds up open connections only, so the total dips
    /// each time one closes: a dip is nothing moved, never a fresh start.
    public func since(_ earlier: Bytes) -> Bytes { Bytes(into: max(0, into - earlier.into), out: max(0, out - earlier.out)) }

    /// The same for the interface counters: macOS hands ordinary apps only their low 32 bits, so they roll over
    /// every 4.3 GB. Looks are seconds apart, so a step of more than 2 GB means the counter restarted instead.
    public func sinceRolling(_ earlier: Bytes) -> Bytes {
        func step(_ now: Int64, _ before: Int64) -> Int64 {
            if now >= before { return now - before }
            let rolled = now + (1 << 32) - before
            return (0..<(1 << 31)).contains(rolled) ? rolled : now
        }
        return Bytes(into: step(into, earlier.into), out: step(out, earlier.out))
    }
}

public enum AppTraffic {
    /// Traffic per app between two nettop looks. A program first seen now is left out: its total may be days old.
    public static func between(_ earlier: [String: Bytes], _ now: [String: Bytes]) -> [String: Bytes] {
        var result: [String: Bytes] = [:]
        for (process, total) in now {
            guard let before = earlier[process] else { continue }
            let moved = total.since(before)
            guard moved.total > 0 else { continue }
            var name = process
            if let dot = process.lastIndex(of: "."), Int(process[process.index(after: dot)...]) != nil { name = String(process[..<dot]) }
            name = name.trimmingCharacters(in: .whitespaces)
            result[name] = (result[name] ?? Bytes()) + moved
        }
        return result
    }
}

public enum AppName {
    /// "/Applications/Google Chrome.app/…/Google Chrome Helper.app/…" is Google Chrome to the person using it.
    public static func from(path: String) -> String? {
        let parts = path.split(separator: "/")
        if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return parts.last.map(String.init)
    }
}

public enum MAC {
    /// arp drops leading noughts ("0:1c:…"); put them back. Nil for "(incomplete)".
    public static func normal(_ text: String) -> String? {
        let parts = text.lowercased().split(separator: ":")
        guard parts.count == 6 else { return nil }
        let numbers = parts.compactMap { UInt8($0, radix: 16) }
        guard numbers.count == 6 else { return nil }
        return numbers.map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    /// One name for one unit. A node changes the first byte and the last digit of its address when its uplink
    /// changes between cable and WiFi (50:…:60 and 56:…:62), so neither is part of the name.
    public static func unitKey(_ mac: String) -> String { String(mac.dropFirst(3).dropLast(1)) }

    /// Which of `keys` a radio belongs to. A unit's radios count up from its own address (…:9c, …:a0),
    /// so the digit before the last may be one higher.
    public static func unit(of radio: String, among keys: [String]) -> String? {
        guard let mac = normal(radio) else { return nil }
        func number(_ key: String) -> Int? { Int(key.replacingOccurrences(of: ":", with: ""), radix: 16) }
        let key = unitKey(mac)
        if keys.contains(key) { return key }
        return keys.first { one in number(one).map { $0 + 1 } == number(key) }
    }
}

public enum IPv4 {
    public static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }
    /// The 254 addresses beside `address`. Home routers hand out a /24; a larger network is not swept.
    public static func neighbours(of address: String) -> [String] {
        guard isAddress(address) else { return [] }
        let stem = address.split(separator: ".").dropLast().joined(separator: ".")
        return (1...254).map { "\(stem).\($0)" }
    }
}

public enum NodeFinder {
    /// Which unit is at which address, from the hardware address each mesh page answered under.
    /// A node behind another node can answer under that one's hardware address, so two units may share one.
    /// `saved` is unit key → address as last known.
    public static func assign(_ found: [String: String], saved: [String: String]) -> [String: String] {
        let groups = Dictionary(grouping: found.keys, by: { MAC.unitKey(found[$0]!) })
        var result: [String: String] = [:]
        for (key, addresses) in groups {
            let free = addresses.filter { address in
                // Taken, unless the unit last seen there now answers under its own name somewhere else.
                !saved.contains { $0.value == address && $0.key != key && groups[$0.key] == nil }
            }
            if let old = saved[key], free.contains(old) { result[key] = old }
            else if free.count == 1 { result[key] = free[0] }
            else if saved[key] == nil { result[key] = free.min { $0.compare($1, options: .numeric) == .orderedAscending } }
        }
        return result
    }
}

/// One node as the router lists it.
public struct MeshUnit: Equatable, Sendable {
    public var key: String, name: String?, address: String
    public init(key: String, name: String?, address: String) { self.key = key; self.name = name; self.address = address }
}

/// The router's own account of its mesh (`get_cfg_clientlist()`).
public enum RouterMesh {
    /// The nodes that are on now, with the names given in the ASUS app. The router itself is left out.
    /// `devices` (`get_clientlist()`) fills in an address the mesh list does not give.
    public static func units(_ layout: Data, devices: Data?, keys: [String]) -> [MeshUnit] {
        func object(_ data: Data?) -> [String: Any] { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
        func text(_ item: [String: Any]?, _ name: String) -> String { ((item?[name] as? String) ?? "").trimmingCharacters(in: .whitespaces) }
        var addresses: [String: String] = [:]
        for (radio, value) in object(devices)["get_clientlist"] as? [String: Any] ?? [:] {
            if let item = value as? [String: Any], let mac = MAC.normal(radio), text(item, "amesh_isRe") == "1" { addresses[mac] = text(item, "ip") }
        }
        return (object(layout)["get_cfg_clientlist"] as? [[String: Any]] ?? []).dropFirst().compactMap { item in
            guard let mac = MAC.normal(text(item, "mac")), text(item, "online") == "1",
                  let address = [text(item, "ip"), addresses[mac] ?? ""].first(where: IPv4.isAddress) else { return nil }
            let name = text(item, "alias")
            return MeshUnit(key: MAC.unit(of: mac, among: keys) ?? MAC.unitKey(mac), name: name.isEmpty || MAC.normal(name) != nil ? nil : name, address: address)
        }
    }

    /// The links it reports, and the names it has for the units. Nil when the reply is something else, such as the login page.
    public static func read(_ data: Data, keys: [String]) -> [MeshLink]? {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = reply["get_cfg_clientlist"] as? [[String: Any]] else { return nil }
        func text(_ item: [String: Any], _ name: String) -> String { (item[name] as? String) ?? (item[name] as? NSNumber)?.stringValue ?? "" }
        let known = list.compactMap { item in MAC.normal(text(item, "mac")).map { MAC.unit(of: $0, among: keys) ?? MAC.unitKey($0) } }
        return list.compactMap { item in
            guard let mac = MAC.normal(text(item, "mac")), text(item, "online") == "1", let path = Int(text(item, "re_path")), path > 0 else { return nil }
            let node = MAC.unit(of: mac, among: known) ?? MAC.unitKey(mac)
            // 1, 16, 32 and 64 are cables; 2 is 2.4 GHz; 128 and 512 are 6 GHz; the rest involve 5 GHz.
            if [1, 16, 32, 64].contains(path) { return MeshLink(node: node, to: known.first ?? node, signal: nil, way: "Cable") }
            let (way, signals, parent) = path == 2 ? ("2.4 GHz", ["rssi2g"], "pap2g")
                : path == 128 || path == 512 ? ("6 GHz", ["rssi6g", "rssi6gl", "rssi6gh"], "pap6g") : ("5 GHz", ["rssi5g", "rssi5gh", "rssi5gl"], "pap5g")
            guard let to = MAC.unit(of: text(item, parent), among: known), to != node else { return nil }
            return MeshLink(node: node, to: to, signal: signals.compactMap { Int(text(item, $0)) }.first { $0 < 0 }, way: way)
        }
    }
}
