import Foundation

/// What the router said about itself in one reading: only what bears on whether WiFi stays connected.
public struct RouterFacts: Codable, Equatable, Sendable {
    public struct Node: Codable, Equatable, Sendable {
        public var key: String
        /// "5 GHz", "2.4 GHz", "6 GHz", "Cable", or nil for the router itself.
        public var way: String?
        /// dBm to the unit it hangs on, on each band.
        public var two: Int?, five: Int?
        public var firmware: String, newer: String?
        public init(key: String, way: String?, two: Int?, five: Int?, firmware: String, newer: String?) {
            self.key = key; self.way = way; self.two = two; self.five = five; self.firmware = firmware; self.newer = newer
        }
    }
    public struct Device: Codable, Equatable, Sendable {
        public var name: String, unit: String?, band: String, signal: Int
        public init(name: String, unit: String?, band: String, signal: Int) { self.name = name; self.unit = unit; self.band = band; self.signal = signal }
    }
    public struct Count: Codable, Equatable, Sendable {
        public var name: String, times: Int
        public init(name: String, times: Int) { self.name = name; self.times = times }
    }
    public var at: Date
    public var settings: [String: String]
    /// The channels in use now.
    public var channelTwo: Int?, channelFive: Int?
    public var nodes: [Node], devices: [Device]
    /// Devices the router sent away for being weaker than its roaming limit.
    public var kicked: [Count]
    /// Unit key → times it joined again, and when it last did.
    public var rejoined: [String: Int], rejoinedAt: [String: Date]
    public var lastRejoin: Date? { rejoinedAt.values.max() }
    public var logFrom: Date?, logTo: Date?

    public static let settingNames = ["smart_connect_x", "wl0_channel", "wl1_channel", "wl0_bw", "wl1_bw", "wl0_user_rssi", "wl1_user_rssi",
                                      "wl0_txpower", "wl1_txpower", "acs_dfs", "webs_state_flag"]
    /// The questions to put to the router. None of them asks for a password or key.
    public static let layoutHook = "get_cfg_clientlist()"
    public static let settingsHook = settingNames.map { "nvram_get(\($0))" }.joined(separator: ";") + ";wl_control_channel()"
    public static let devicesHook = "get_clientlist()"
    public static let logHook = "nvram_dump(\"syslog.log\",\"syslog.sh\")"

    public init(at: Date, layout: Data, settings: Data?, devices: Data?, log: Data?, keys: [String]) {
        self.at = at
        func object(_ data: Data?) -> [String: Any] { data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:] }
        func text(_ value: Any?) -> String { ((value as? String) ?? (value as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespaces) }

        let list = object(layout)["get_cfg_clientlist"] as? [[String: Any]] ?? []
        let known = keys + list.compactMap { MAC.normal(text($0["mac"])).map(MAC.unitKey) }.filter { !keys.contains($0) }
        nodes = list.compactMap { item in
            guard text(item["online"]) == "1", let mac = MAC.normal(text(item["mac"])) else { return nil }
            let path = Int(text(item["re_path"])) ?? 0, newer = text(item["newfwver"])
            let way = path == 0 ? nil : [1, 16, 32, 64].contains(path) ? "Cable" : path == 2 ? "2.4 GHz" : path == 128 || path == 512 ? "6 GHz" : "5 GHz"
            func signal(_ name: String) -> Int? { Int(text(item[name])).flatMap { $0 < 0 ? $0 : nil } }
            return Node(key: MAC.unit(of: mac, among: known) ?? MAC.unitKey(mac), way: way, two: signal("rssi2g"), five: signal("rssi5g"),
                        firmware: text(item["fwver"]), newer: newer.isEmpty ? nil : newer)
        }

        let said = object(settings)
        self.settings = Dictionary(uniqueKeysWithValues: RouterFacts.settingNames.compactMap { name in said[name].map { (name, text($0)) } })
        let channels = (said["wl_control_channel"] as? [Any] ?? []).map { Int(text($0)) ?? 0 }
        channelTwo = channels.first.flatMap { $0 > 0 ? $0 : nil }
        channelFive = channels.count > 1 && channels[1] > 0 ? channels[1] : nil

        let clients = object(devices)["get_clientlist"] as? [String: Any] ?? [:]
        var names: [String: String] = [:]
        self.devices = clients.compactMap { address, value -> Device? in
            guard let item = value as? [String: Any], let mac = MAC.normal(address) else { return nil }
            let name = [text(item["nickName"]), text(item["name"])].first { !$0.isEmpty } ?? "Unknown device"
            names[mac] = name
            guard text(item["isOnline"]) == "1", text(item["amesh_isRe"]) != "1", let said = Int(text(item["rssi"])), said != 0 else { return nil }
            // The router now and then gives the same byte without its sign: 176 for -80.
            let signal = said > 127 ? said - 256 : said
            guard signal < 0 else { return nil }
            let band = ["1": "2.4 GHz", "2": "5 GHz", "3": "5 GHz", "4": "6 GHz"][text(item["isWL"])] ?? "WiFi"
            return Device(name: name, unit: MAC.unit(of: text(item["amesh_papMac"]), among: known), band: band, signal: signal)
        }.sorted { ($0.signal, $0.name) < ($1.signal, $1.name) }

        var kicks: [String: Int] = [:], joins: [String: Int] = [:], seen: [String: Date] = [:], from: Date?, to: Date?
        let reader = LogDates(now: at)
        for line in String(decoding: log ?? Data(), as: UTF8.self).split(separator: "\n") {
            // The first line has the answer's name glued to its front.
            let line = line.range(of: "syslog.log\":").map { line[$0.upperBound...] } ?? line
            guard let date = reader.date(of: line) else { continue }
            from = from ?? date; to = date
            guard let radio = line.split(whereSeparator: { " []".contains($0) }).first(where: { $0.count == 17 }).flatMap({ MAC.normal(String($0)) }) else { continue }
            if line.contains("disconnect weak signal") {
                kicks[MAC.unit(of: radio, among: known) == nil ? names[radio] ?? "Unknown device" : "A mesh node", default: 0] += 1
            } else if line.contains("Recv Assoc"), let node = MAC.unit(of: radio, among: known) {
                // One return to the mesh is logged several times over.
                if let before = seen[node], date.timeIntervalSince(before) < 60 { seen[node] = date; continue }
                seen[node] = date
                joins[node, default: 0] += 1
            }
        }
        kicked = kicks.map { Count(name: $0.key, times: $0.value) }.sorted { ($1.times, $0.name) < ($0.times, $1.name) }
        rejoined = joins; rejoinedAt = seen; logFrom = from; logTo = to
    }

    public var kicks: Int { kicked.reduce(0) { $0 + $1.times } }
    public var logHours: Double { logFrom.flatMap { from in logTo.map { max(0, $0.timeIntervalSince(from) / 3600) } } ?? 0 }
    /// The roaming limit on one band in dBm. Nil when it is off or was not given.
    public func limit(_ band: Int) -> Int? { settings["wl\(band)_user_rssi"].flatMap(Int.init).flatMap { $0 < 0 ? $0 : nil } }

    // MARK: In words

    public struct Line: Equatable, Sendable { public var name: String, value: String, note: String }
    public var lines: [Line] {
        var lines: [Line] = []
        func add(_ name: String, _ value: String?, _ note: String) { if let value { lines.append(Line(name: name, value: value, note: note)) } }
        func channel(_ band: Int, _ now: Int?) -> String? {
            settings["wl\(band)_channel"].map { $0 == "0" ? "Automatic\(now.map { ", now \($0)" } ?? "")" : "Fixed at \($0)" }
        }
        let limits = [0, 1].map { band in settings["wl\(band)_user_rssi"].map { _ in limit(band).map { "\($0) dBm" } ?? "Off" } }
        add("Roaming limit, 2.4 GHz", limits[0], "Weaker devices are sent away to find a closer unit.")
        add("Roaming limit, 5 GHz", limits[1], "The same for 5 GHz.")
        add("2.4 GHz channel", channel(0, channelTwo), "1, 6 and 11 do not overlap.")
        add("5 GHz channel", channel(1, channelFive), "When it changes, wireless nodes have to follow.")
        add("Radar channels", settings["acs_dfs"].map { $0 == "1" ? "Allowed" : "Not used" }, "On these the router must leave at once if it hears radar.")
        add("5 GHz width", settings["wl1_bw"].map { ["0": "20 MHz", "1": "Automatic", "2": "40 MHz", "3": "80 MHz", "5": "160 MHz"][$0] ?? "Setting \($0)" }, "Narrower is slower but holds on better at a distance.")
        add("One name for both bands", settings["smart_connect_x"].map { $0 == "0" ? "Off" : "On" }, "Smart Connect: the router moves devices between bands.")
        add("Sending power", settings["wl1_txpower"].map { five in settings["wl0_txpower"].map { $0 == five ? "\(five)%" : "\($0)% and \(five)%" } ?? "\(five)%" }, "Less than 100% shortens the reach.")
        return lines
    }

    public struct Advice: Equatable, Sendable { public var title: String, why: String, where_: String }
    public var advice: [Advice] {
        var all: [Advice] = []
        let strict = [0, 1].compactMap(limit).filter { $0 > -78 }
        if !strict.isEmpty, kicks >= 10, logHours >= 0.5, Double(kicks) / logHours >= 4 {
            all.append(Advice(title: "Loosen the roaming limit to -80 dBm on both bands",
                              why: "The router sent devices away \(kicks) times in \(Int(logHours.rounded())) h for being weaker than \(strict.max()!) dBm. Where no closer unit exists they come straight back.",
                              where_: "Wireless > Professional > Roaming assistant, once for each band"))
        }
        if settings["wl1_channel"] == "0", nodes.contains(where: { $0.way == "5 GHz" }) {
            let now = channelFive.flatMap { (36...48).contains($0) ? $0 : nil } ?? 36
            all.append(Advice(title: "Fix the 5 GHz channel at \(now)", why: "It is on automatic. Each change can make every wireless node reconnect.", where_: "Wireless > General > 5 GHz > Control channel"))
        }
        for node in nodes where node.way == "5 GHz" {
            guard let five = node.five, let two = node.two, five < -80, two >= -70, let last = rejoinedAt[node.key], at.timeIntervalSince(last) < 3600, (rejoined[node.key] ?? 0) > 1 else { continue }
            all.append(Advice(title: "Let {\(node.key)} prefer 2.4 GHz for its link", why: "It joined the mesh again \(rejoined[node.key]!) times. Its 5 GHz link is \(five) dBm, 2.4 GHz is \(two) dBm: slower, but steadier.",
                              where_: "AiMesh > the node > Management > Backhaul connection priority"))
        }
        if settings["webs_state_flag"].map({ $0 != "0" && !$0.isEmpty }) == true || nodes.contains(where: { $0.newer != nil }) {
            all.append(Advice(title: "Install the waiting firmware", why: "The router reports a newer version.", where_: "Administration > Firmware Upgrade"))
        }
        return all
    }
}

/// The router's log gives no year.
private struct LogDates {
    let now: Date, year: Int, format = DateFormatter()
    init(now: Date) {
        self.now = now
        year = Calendar(identifier: .gregorian).component(.year, from: now)
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy MMM d HH:mm:ss"
    }
    func date(of line: Substring) -> Date? {
        let words = line.prefix(20).split(separator: " ")
        guard words.count >= 3, words[2].count == 8, let date = format.date(from: "\(year) \(words[0]) \(words[1]) \(words[2])") else { return nil }
        return date > now.addingTimeInterval(86400) ? format.date(from: "\(year - 1) \(words[0]) \(words[1]) \(words[2])") : date
    }
}
