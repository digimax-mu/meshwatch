import AppKit
import MeshCore
import UserNotifications

struct Unit: Codable, Identifiable, Equatable {
    var key: String
    var name: String
    var address: String
    var id: String { key }
}

/// The network someone chose to watch. Kept in this Mac's preferences and nowhere else.
struct Home: Codable, Equatable {
    var router: Unit
    var interface: String
    var nodes: [Unit]
    var units: [Unit] { [router] + nodes }
    var addresses: [String: String] { Dictionary(nodes.map { ($0.key, $0.address) }) { a, _ in a } }
    func name(_ key: String) -> String {
        key == Fault.internetKey ? "Internet" : units.first { $0.key == key }?.name ?? "Removed unit"
    }
}

@MainActor
final class Monitor: ObservableObject {
    enum Place { case unset, looking, home, away, offline }
    static let every: TimeInterval = 10
    nonisolated static let internet = "1.1.1.1"

    @Published private(set) var home: Home?
    @Published private(set) var place = Place.unset
    @Published private(set) var latest: [String: Reading] = [:]
    @Published private(set) var health = Health.paused
    @Published private(set) var open: Dropout?
    @Published private(set) var lastDropout: Dropout?
    @Published private(set) var lastTest: (at: Date, result: SpeedTest)?
    @Published private(set) var testing = false
    /// The speed tests of the last seven days.
    @Published private(set) var tests: [(at: Date, result: SpeedTest)] = []
    @Published private(set) var rate = (down: 0.0, up: 0.0)
    @Published private(set) var problem: String?
    @Published var alerts = UserDefaults.standard.bool(forKey: "alerts") {
        didSet {
            UserDefaults.standard.set(alerts, forKey: "alerts")
            if alerts { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }
        }
    }
    @Published var dailyTest = UserDefaults.standard.object(forKey: "dailyTest") as? Bool ?? true {
        didSet { UserDefaults.standard.set(dailyTest, forKey: "dailyTest") }
    }

    let history: History?
    private var tracker = DropoutTracker()
    private var roaming = Roaming()
    private var recent: [(at: Date, round: [String: Reading])] = []
    private var minute: (start: Int, units: [String: Reading], traffic: Bytes)?
    private var counters: (interface: String, at: Date, bytes: Bytes)?
    private var appTotals: [String: Bytes]?, appsLooked = Date.distantPast
    private var appsMoved: [String: Bytes] = [:], appsSaved = Date()
    private var pretending = false
    private var lookedForNodes = Date.distantPast
    private var ticking = false, asleep = false
    /// Goes up at each sleep and wake, so that a round the Mac slept through can be thrown away.
    private var spell = 0
    private var quietUntil = Date.distantPast
    private var loop: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private let started = Date()

    init(folder: URL = Monitor.historyFolder) {
        history = try? History(folder: folder)
        if history == nil { problem = "History cannot be saved in \(folder.path)." }
        if let data = UserDefaults.standard.data(forKey: "home") { home = try? JSONDecoder().decode(Home.self, from: data) }
        place = home == nil ? .unset : .looking
        let past = history?.entries(from: Date().addingTimeInterval(-7 * 86400), to: Date()) ?? []
        lastDropout = past.compactMap(\.dropout).last
        tests = past.compactMap { entry in entry.speed.map { (entry.at, $0) } }
        if let entry = past.last(where: { $0.speed?.down != nil }) { lastTest = (entry.at, entry.speed!) }
    }

    nonisolated static var historyFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MeshWatch/history")
    }

    func start() {
        // Without this macOS slows a menu bar app's timers to minutes. The Mac may still sleep.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Watching the network")
        let centre = NSWorkspace.shared.notificationCenter
        centre.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.slept() }
        }
        centre.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        }
        history?.prune()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                let began = Date()
                await self?.tick()
                try? await Task.sleep(for: .seconds(max(1, Monitor.every - Date().timeIntervalSince(began))))
            }
        }
    }

    /// Listening on other channels delays the Mac's own traffic; that is not a fault of the network.
    func hold(for seconds: TimeInterval) { quietUntil = max(quietUntil, Date().addingTimeInterval(seconds)); spell += 1 }

    func stop() { loop?.cancel(); saveMinute(); saveApps(); closeDropouts() }

    // MARK: Choosing the network

    /// Watch the network this Mac is on now.
    func watchThisNetwork() async {
        place = .looking
        problem = nil
        closeDropouts()
        guard let route = await Tool.route(fallback: nil) else { fail("This Mac has no network connection to watch."); return }
        _ = await Tool.ping(route.gateway, count: 1, every: 1, within: 2)
        guard let mac = await Tool.arp()[route.gateway] else { fail("The router's hardware address could not be read."); return }
        let known = home
        let nodes = await Tool.findNodes(gateway: route.gateway, sweep: true, saved: known?.router.key == MAC.unitKey(mac) ? known!.addresses : [:])
        home = Home(router: Unit(key: MAC.unitKey(mac), name: "Router", address: route.gateway), interface: route.interface, nodes: [])
        if let known, known.router.key == home!.router.key { home = known; home!.router.address = route.gateway; home!.interface = route.interface }
        merge(nodes)
        lookedForNodes = Date()
        closeDropouts(); recent = []; latest = [:]
        place = .home
        saveHome()
    }

    private func fail(_ words: String) { problem = words; place = home == nil ? .unset : .offline }

    func rename(_ key: String, to name: String) {
        guard home != nil else { return }
        if home!.router.key == key { home!.router.name = name }
        if let index = home!.nodes.firstIndex(where: { $0.key == key }) { home!.nodes[index].name = name }
        saveHome()
    }

    func remove(_ key: String) {
        home?.nodes.removeAll { $0.key == key }
        latest[key] = nil
        recent = recent.map { ($0.at, $0.round.filter { $0.key != key }) }
        saveHome()
    }

    private func merge(_ nodes: [String: String]) {
        for (key, address) in nodes.sorted(by: { $0.key < $1.key }) {
            if let index = home!.nodes.firstIndex(where: { $0.key == key }) { home!.nodes[index].address = address }
            else { home!.nodes.append(Unit(key: key, name: "Node \(home!.nodes.count + 1)", address: address)) }
        }
        saveHome()
    }

    /// The router's own list settles who is where. Returns the names of units not watched until now.
    @discardableResult func adopt(_ units: [MeshUnit]) -> [String] {
        guard home != nil else { return [] }
        var new: [String] = []
        for unit in units {
            if let index = home!.nodes.firstIndex(where: { $0.key == unit.key }) {
                home!.nodes[index].address = unit.address
                // A name the app made up gives way; one that was typed stays.
                if let name = unit.name, home!.nodes[index].name.wholeMatch(of: #/Node \d+/#) != nil { home!.nodes[index].name = name }
            } else {
                let name = unit.name ?? "Node \(home!.nodes.count + 1)"
                home!.nodes.append(Unit(key: unit.key, name: name, address: unit.address)); new.append(name)
            }
        }
        lookedForNodes = Date()
        saveHome()
        return new
    }

    private func saveHome() {
        guard !pretending else { return }
        if let home, let data = try? JSONEncoder().encode(home) { UserDefaults.standard.set(data, forKey: "home") }
    }

    // MARK: Watching

    private func tick() async {
        guard !asleep, !testing, !ticking, place != .unset, let home else { return }
        guard Date() >= quietUntil else { return }
        ticking = true
        defer { ticking = false }
        let spell = spell

        guard let route = await Tool.route(fallback: home.interface) else {
            if spell == self.spell { offline() }
            return
        }
        if let mac = await Tool.arp()[route.gateway] {
            if MAC.unitKey(mac) != home.router.key { goneAway(); return }
        } else if route.gateway != home.router.address { goneAway(); return }
        if self.home?.router.address != route.gateway { self.home?.router.address = route.gateway; saveHome() }

        var targets = Dictionary(uniqueKeysWithValues: (self.home?.units ?? []).map { ($0.key, $0.address) })
        targets[Fault.internetKey] = Monitor.internet
        let round = await Tool.pingAll(targets, count: 5, every: 0.2, within: 4)
        guard spell == self.spell, !testing else { return }
        place = .home
        let now = Date()
        roaming.on(Radio.now(keys: self.home!.units.map(\.key), interface: route.interface)?.unit, at: now)
        let known = round.filter { key, _ in key == Fault.internetKey || self.home!.units.contains { $0.key == key } }
        take(roaming.trusted(known, router: self.home!.router.key, at: now), at: now)
        traffic(route.interface, at: now)
        await lookAtApps()
        await lookForNodes(round, gateway: route.gateway)
        if dailyTest, now.timeIntervalSince(started) > 300, now.timeIntervalSince(lastTest?.at ?? .distantPast) > 86400,
           now.timeIntervalSince(lastTried) > 6 * 3600, tracker.current == nil {
            ticking = false
            await testSpeed()
        }
    }

    private func take(_ round: [String: Reading], at now: Date) {
        latest = round
        recent.append((now, round))
        recent.removeAll { now.timeIntervalSince($0.at) > 600 }
        note(Fault.read(round, router: home!.router.key), at: now)
        let stamp = Int(now.timeIntervalSince1970 / 60)
        if minute?.start != stamp { saveMinute(); minute = (stamp, [:], Bytes()) }
        for (key, reading) in round { minute!.units[key] = minute!.units[key]?.adding(reading) ?? reading }
        judge()
    }

    private func note(_ fault: Fault?, at now: Date) {
        let before = tracker.open.map(\.start)
        let ended = tracker.take(fault, at: now)
        open = tracker.current
        for one in ended {
            keep(one)
            alert("Back after \(Words.length(one.seconds))", Words.place(one.fault, home))
        }
        for one in tracker.open where !before.contains(one.start) { alert("Connection dropped", Words.place(one.fault, home)) }
    }
    private func keep(_ dropout: Dropout) {
        lastDropout = dropout
        save(Entry(at: dropout.end, dropout: dropout))
    }
    /// Watching stops here: what is still open is kept up to the last round that saw it.
    private func closeDropouts() { tracker.close().forEach(keep); open = nil }

    /// Ten minutes of rounds per unit.
    var tenMinutes: [String: Reading] {
        recent.reduce(into: [:]) { sums, item in for (key, reading) in item.round { sums[key] = sums[key]?.adding(reading) ?? reading } }
    }
    private func judge() { health = Health.judge(open: open, recent: Array(tenMinutes.values)) }

    private func offline() {
        place = .offline
        latest = [:]
        // A long absence is somebody taking the Mac out, not a dropout.
        if let open, open.fault.place == .mac, open.seconds > 1800 { closeDropouts(); recent = []; health = .paused; return }
        if !recent.isEmpty { note(Fault(.mac), at: Date()); judge() }
    }

    private func goneAway() {
        place = .away
        closeDropouts(); latest = [:]; recent = []; counters = nil; appTotals = nil; rate = (0, 0); health = .paused
    }

    private func slept() {
        asleep = true; spell += 1
        saveMinute(); closeDropouts(); counters = nil; appTotals = nil
    }
    private func woke() {
        asleep = false; spell += 1
        recent = []
        // WiFi needs a moment to come back; that is not a dropout.
        quietUntil = Date().addingTimeInterval(20)
    }

    private func traffic(_ interface: String, at now: Date) {
        guard let bytes = Tool.counters(of: interface) else { return }
        if let before = counters, before.interface == interface {
            let moved = bytes.sinceRolling(before.bytes), seconds = max(1, now.timeIntervalSince(before.at))
            rate = (Double(moved.into) * 8 / seconds / 1_000_000, Double(moved.out) * 8 / seconds / 1_000_000)
            let sum = (minute?.traffic ?? Bytes()) + moved
            minute?.traffic = sum
        }
        counters = (interface, now, bytes)
    }

    private func lookAtApps() async {
        guard Date().timeIntervalSince(appsLooked) >= 60 else { return }
        appsLooked = Date()
        let now = await Tool.apps()
        guard !now.isEmpty else { return }
        if let before = appTotals { for (name, bytes) in AppTraffic.between(before, now) { appsMoved[name] = (appsMoved[name] ?? Bytes()) + bytes } }
        appTotals = now
        if Date().timeIntervalSince(appsSaved) >= 600 { saveApps() }
    }

    /// Nodes are given new addresses now and then. Look again every half hour, and sooner when one goes quiet.
    private func lookForNodes(_ round: [String: Reading], gateway: String) async {
        let since = Date().timeIntervalSince(lookedForNodes)
        let missing = home!.nodes.contains { round[$0.key]?.isDown ?? true } && !(round[home!.router.key]?.isDown ?? true)
        guard since > 1800 || (missing && since > 180) else { return }
        lookedForNodes = Date()
        let nodes = await Tool.findNodes(gateway: gateway, sweep: missing, saved: home!.addresses)
        if place == .home { merge(nodes) }
    }

    // MARK: Speed

    private var lastTried = Date.distantPast

    func testSpeed() async {
        guard !testing, place == .home, let home else { return }
        testing = true
        lastTried = Date()
        while ticking { try? await Task.sleep(for: .milliseconds(200)) }
        let spell = spell
        let targets = Dictionary(uniqueKeysWithValues: home.units.map { ($0.key, $0.address) })
        let interface = await Tool.route(fallback: home.interface)?.interface ?? home.interface
        let before = Radio.now(keys: home.units.map(\.key), interface: interface)
        async let output = Tool.run("/usr/bin/networkQuality", ["-c", "-s", "-M", "15"], timeout: 40)
        try? await Task.sleep(for: .seconds(1))
        async let pings = Tool.pingAll(targets, count: 52, every: 0.25, within: 14)
        let speed = Parse.speed(await output), busy = await pings
        testing = false
        counters = nil
        guard spell == self.spell else { return }
        // A Mac that moved to another unit halfway measured neither.
        let after = Radio.now(keys: home.units.map(\.key), interface: interface), stayed = before != nil && before?.unit == after?.unit
        roaming.on(after?.unit, at: Date())
        let result = SpeedTest(down: speed?.down, up: speed?.up, busy: roaming.trusted(busy, router: home.router.key, at: Date()), unit: stayed ? after?.unit : nil, signal: stayed ? after?.signal : nil)
        lastTest = (Date(), result)
        tests = tests.filter { $0.at > Date() - 7 * 86400 } + [(Date(), result)]
        save(Entry(at: Date(), speed: result))
    }

    // MARK: Keeping

    private func saveMinute() {
        if let minute, !minute.units.isEmpty { save(Entry(at: Date(timeIntervalSince1970: Double(minute.start) * 60), minute: Minute(units: minute.units, traffic: minute.traffic))) }
        minute = nil
    }
    private func saveApps() {
        if !appsMoved.isEmpty { save(Entry(at: Date(), apps: appsMoved)) }
        appsMoved = [:]; appsSaved = Date()
    }
    private func save(_ entry: Entry) {
        do { try history?.add(entry) } catch { problem = "History could not be saved: \(error.localizedDescription)" }
    }

    func report(days: Int) -> Report {
        saveMinute(); saveApps()
        let now = Date(), from = now.addingTimeInterval(-Double(days) * 86400)
        return Report(history?.entries(from: from, to: now) ?? [], from: from, to: now, step: days == 1 ? 900 : 7200)
    }

    private func alert(_ title: String, _ body: String) {
        guard alerts else { return }
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Made-up readings for pictures of the window (`--snapshot`). Never saved.
    func pretend() {
        pretending = true
        let units = [Unit(key: "r", name: "Router", address: "10.0.0.1"), Unit(key: "a", name: "Node 1", address: "10.0.0.2"), Unit(key: "b", name: "Node 2", address: "10.0.0.3")]
        home = Home(router: units[0], interface: "en0", nodes: Array(units[1...]))
        place = .home
        latest = ["r": Reading(sent: 5, got: 5, average: 4, worst: 9), "a": Reading(sent: 5, got: 5, average: 3, worst: 8),
                  "b": Reading(sent: 5, got: 4, average: 24, worst: 90), Fault.internetKey: Reading(sent: 5, got: 5, average: 21, worst: 33)]
        recent = [(Date(), latest)]
        health = .weak; rate = (12.4, 1.8); problem = nil
        lastDropout = Dropout(start: Date() - 3600, end: Date() - 3580, fault: Fault(.router))
        lastTest = (Date() - 7200, SpeedTest(down: 86, up: 111, busy: ["r": Reading(sent: 50, got: 39)]))
        let made: [(String, Double, Double, Int)] = [("r", 240, 210, -45), ("r", 228, 215, -47), ("a", 124, 140, -52), ("a", 157, 155, -55)]
        tests = made.enumerated().map { index, one in
            (Date() - Double(7200 - index * 60), SpeedTest(down: one.1, up: one.2, busy: [:], unit: one.0, signal: one.3))
        }
    }
}

enum Words {
    static func length(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded())
        if whole < 90 { return "\(whole) s" }
        return whole < 5400 ? "\(Int((seconds / 60).rounded())) min" : String(format: "%.1f h", seconds / 3600)
    }
    static func place(_ fault: Fault, _ home: Home?) -> String {
        switch fault.place {
        case .mac: "This Mac's WiFi connection"
        case .router: "Link to \(home?.router.name ?? "the router")"
        case .internet: "Internet line"
        case .nodes: fault.units.map { home?.name($0) ?? "a node" }.joined(separator: ", ")
        }
    }
    static func percent(_ share: Double) -> String {
        share == 0 ? "0%" : share < 0.01 ? "<1%" : "\(Int((share * 100).rounded()))%"
    }
    static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal) }
    static func ms(_ value: Double?) -> String { value.map { $0 < 1 ? "<1 ms" : "\(Int($0.rounded())) ms" } ?? "–" }
    static func mbps(_ value: Double?) -> String { value.map { $0 < 10 ? String(format: "%.1f", $0) : "\(Int($0.rounded()))" } ?? "–" }
}
