import Foundation
import MeshCore

var failures = 0, count = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    count += 1
    if !ok { failures += 1; print("FAILED (line \(line)): \(what)") }
}
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
let ok = Reading(sent: 5, got: 5, average: 5, worst: 9), lost = Reading(sent: 5, got: 0)

// Reading tool output
let ping = """
5 packets transmitted, 4 packets received, 20.0% packet loss
round-trip min/avg/max/stddev = 3.902/27.113/686.200/12.000 ms
"""
let reading = Parse.ping(ping, expected: 5)
check(reading == Reading(sent: 5, got: 4, average: 27.113, worst: 686.2), "ping summary")
check(Parse.ping("ping: sendto: No route to host", expected: 5) == lost, "ping that could not send is a loss")
check(Parse.ping("5 packets transmitted, 0 packets received, 100.0% packet loss", expected: 5).isDown, "all lost is down")
let arp = Parse.arp("? (10.0.0.5) at 2:0:5e:0:53:62 on en0 ifscope [ethernet]\n? (10.0.0.9) at (incomplete) on en0 ifscope [ethernet]")
check(arp == ["10.0.0.5": "02:00:5e:00:53:62"], "arp pads and skips incomplete")
check(MAC.unitKey("50:00:5e:00:53:60") == MAC.unitKey("56:00:5e:00:53:62"), "a node keeps its name when its uplink changes")
check(MAC.unitKey("50:00:5e:00:53:60") != MAC.unitKey("50:00:5e:00:54:60"), "two nodes differ")
let route = Parse.route("   route to: default\n    gateway: 10.0.0.1\n  interface: en0\n")
check(route?.gateway == "10.0.0.1" && route?.interface == "en0", "route")
check(Parse.route("route: writing to routing socket: not in table") == nil, "no route")
check(Parse.isMeshNode("HTTP/1.0 200 OK\r\nServer: httpd/2.0\r\n\r\n<meta content=\"0; url=message.htm\">"), "mesh node page")
check(!Parse.isMeshNode("HTTP/1.0 200 OK\r\nServer: httpd/3.0\r\n\r\n/Main_Login.asp"), "the main router is not a node")
check(!Parse.isMeshNode("HTTP/1.0 401 Unauthorized\r\nServer: HTTPD\r\n"), "some other device is not a node")
let speed = Parse.speed("note\n{\"dl_throughput\": 86000000, \"ul_throughput\": 111000000}")
check(speed?.down == 86 && speed?.up == 111, "speed in megabits")
check(Parse.speed("{\"error_code\": -1009}") == nil, "failed speed test")
let top = Parse.nettop(",bytes_in,bytes_out,\nSafari.12,100,20,\nA, B.7,5,6,\n")
check(top == ["Safari.12": Bytes(into: 100, out: 20), "A, B.7": Bytes(into: 5, out: 6)], "nettop, with a comma in a name")
check(IPv4.neighbours(of: "10.0.0.7").count == 254 && IPv4.neighbours(of: "nope").isEmpty, "neighbours")

// Traffic
let moved = AppTraffic.between(["Safari.1": Bytes(into: 100, out: 10), "Mail.2": Bytes(into: 900, out: 0)],
                               ["Safari.1": Bytes(into: 150, out: 10), "Mail.2": Bytes(into: 30, out: 0), "New.3": Bytes(into: 9999, out: 0)])
check(moved == ["Safari": Bytes(into: 50, out: 0)], "a dip when a connection closes is no traffic, and a newcomer is left out")
check(AppName.from(path: "/Applications/Google Chrome.app/Contents/Frameworks/X/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper") == "Google Chrome", "a helper belongs to its app")
check(AppName.from(path: "/usr/sbin/mDNSResponder") == "mDNSResponder", "a system program")

check(Bytes(into: 1000, out: 7).sinceRolling(Bytes(into: (1 << 32) - 500, out: 5)) == Bytes(into: 1500, out: 2), "a counter that rolled over at 4.3 GB")
check(Bytes(into: 1000, out: 0).sinceRolling(Bytes(into: 50_000, out: 0)).into == 1000, "a counter that restarted")

// Where a dropout is
func round(_ router: Reading, _ a: Reading, _ b: Reading, _ net: Reading) -> [String: Reading] { ["r": router, "a": a, "b": b, "internet": net] }
check(Fault.read(round(ok, ok, ok, ok), router: "r") == nil, "all well")
check(Fault.read(round(lost, lost, lost, lost), router: "r")?.place == .mac, "nobody answers: this Mac's WiFi")
check(Fault.read(round(lost, ok, lost, lost), router: "r")?.place == .router, "a node answers, the router does not: router link")
check(Fault.read(round(lost, ok, ok, ok), router: "r") == nil, "internet works, so the router is only busy")
check(Fault.read(round(ok, ok, ok, lost), router: "r")?.place == .internet, "internet line")
check(Fault.read(round(ok, ok, lost, ok), router: "r") == Fault(.nodes, units: ["b"]), "one node")

// Dropouts
var tracker = DropoutTracker()
check(tracker.take(Fault(.router), at: t0) == nil && tracker.current == nil, "one bad round is not a dropout")
check(tracker.take(nil, at: t0 + 10) == nil, "and it leaves nothing behind")
_ = tracker.take(Fault(.nodes, units: ["a"]), at: t0 + 20)
_ = tracker.take(Fault(.router), at: t0 + 30)
check(tracker.current?.start == t0 + 20 && tracker.current?.fault.place == .router, "two make one, from the first, named by the wider fault")
_ = tracker.take(Fault(.nodes, units: ["a"]), at: t0 + 40)
check(tracker.current?.fault.place == .router, "a narrower fault does not rename it")
check(tracker.take(nil, at: t0 + 50)?.seconds == 30, "length")
_ = tracker.take(Fault(.mac), at: t0 + 60); _ = tracker.take(Fault(.mac), at: t0 + 70); tracker.forget()
check(tracker.take(nil, at: t0 + 80) == nil, "sleep forgets an open dropout")

check(Health.judge(open: nil, recent: [ok]) == .good && Health.judge(open: nil, recent: []) == .paused, "health good, paused")
check(Health.judge(open: nil, recent: [Reading(sent: 100, got: 95, average: 5)]) == .weak, "health weak")

// Signal map
func measured(_ x: Double, _ y: Double, _ signal: Int) -> MeshCore.Measurement { .init(spot: Spot(x, y), at: t0, signal: signal, noise: -94, channel: 36, router: nil) }
var map = SignalMap(aspect: 2)
check(map.signal(at: Spot(0.5, 0.5)) == nil, "an unmeasured map is blank")
map.measurements = [measured(0.4, 0.5, -40), measured(0.5, 0.5, -80)]
check(map.signal(at: Spot(0.4, 0.5)) == -40, "a measured spot shows its own value")
check(abs(map.signal(at: Spot(0.45, 0.5))! + 60) < 0.01, "halfway is halfway")
check(map.signal(at: Spot(0.9, 0.5)) == nil, "far from any measurement stays blank")
check(map.signal(at: Spot(0.4, 0.8)) != nil && map.signal(at: Spot(0.4, 0.9)) == nil, "reach is round on a wide plan")
check([-40, -60, -61, -70, -71, -80, -81].map { Strength($0) } == [.strong, .strong, .fair, .fair, .weak, .weak, .poor], "bands")
check(SignalMap.straightened(from: Spot(0.1, 0.1), to: Spot(0.8, 0.12), aspect: 1).to == Spot(0.8, 0.1), "a nearly level wall is level")
check(SignalMap.straightened(from: Spot(0.1, 0.1), to: Spot(0.5, 0.5), aspect: 1).to == Spot(0.5, 0.5), "a slanted wall stays slanted")
check(Middle.of([-50, -90, -51]) == -51 && Middle.of([]) == nil, "one odd sample does not matter")
check(try JSONDecoder().decode(SignalMap.self, from: JSONEncoder().encode(map)) == map, "a map saves and opens")

// History and report
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("meshcheck-\(UUID().uuidString)")
let history = try History(folder: folder)
defer { try? FileManager.default.removeItem(at: folder) }
let drop = Dropout(start: t0, end: t0 + 20, fault: Fault(.router))
try history.add(Entry(at: t0, minute: Minute(units: ["r": Reading(sent: 30, got: 30, average: 10, worst: 20)], traffic: Bytes(into: 100, out: 50))))
let day = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)[0]
let cut = try FileHandle(forWritingTo: day); try cut.seekToEnd(); try cut.write(contentsOf: Data("{\"at\":1".utf8)); try cut.close()
try history.add(Entry(at: t0 + 60, minute: Minute(units: ["r": Reading(sent: 30, got: 15, average: 40, worst: 90)], traffic: Bytes(into: 1, out: 1))))
try history.add(Entry(at: t0 + 61, dropout: drop))
try history.add(Entry(at: t0 + 62, apps: ["Safari": Bytes(into: 5, out: 5)]))
let entries = history.entries(from: t0, to: t0 + 120)
check(entries.count == 4, "a line cut short spoils only itself")
let report = Report(entries, from: t0, to: t0 + 120, step: 900)
check(report.totals["r"] == Reading(sent: 60, got: 45, average: 20, worst: 90), "totals, average weighted by replies")
check(report.traffic == Bytes(into: 101, out: 51) && report.dropouts == [drop] && report.apps.first?.name == "Safari", "traffic, dropouts, apps")
check(report.watched == 1, "watched all of it")
let old = folder.appendingPathComponent("2020-01-01.jsonl"), other = folder.appendingPathComponent("notes.jsonl")
try Data().write(to: old); try Data().write(to: other)
history.prune(now: t0)
check(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: other.path), "prune takes old days only")

print(failures == 0 ? "meshcheck: \(count) checks passed" : "meshcheck: \(failures) of \(count) FAILED")
if failures > 0 { try? FileManager.default.removeItem(at: folder); exit(1) }
