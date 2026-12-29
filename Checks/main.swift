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
check(tracker.take(Fault(.router), at: t0).isEmpty && tracker.current == nil, "one bad round is not a dropout")
check(tracker.take(nil, at: t0 + 10).isEmpty, "and it leaves nothing behind")
_ = tracker.take(Fault(.nodes, units: ["a"]), at: t0 + 20)
_ = tracker.take(Fault(.router), at: t0 + 30)
check(tracker.current?.start == t0 + 20 && tracker.current?.fault.place == .router, "two make one, from the first, named by the wider fault")
_ = tracker.take(Fault(.nodes, units: ["a"]), at: t0 + 40)
check(tracker.current?.fault.place == .router, "a narrower fault does not rename it")
check(tracker.take(nil, at: t0 + 50).map(\.seconds) == [30], "length")
_ = tracker.take(Fault(.mac), at: t0 + 60); _ = tracker.take(Fault(.mac), at: t0 + 70); 
check(tracker.close().isEmpty && tracker.take(nil, at: t0 + 80).isEmpty, "a Mac without WiFi that goes to sleep was carried away: no dropout")

// Long dropouts. Each letter is a round of ten seconds: n node, i internet, r router, m this Mac, . all well
func play(_ rounds: String, close: Bool = false) -> [String] {
    var tracker = DropoutTracker(), ended: [Dropout] = []
    for (step, letter) in rounds.enumerated() {
        let fault: Fault? = switch letter { case "n": Fault(.nodes, units: ["a"]); case "i": Fault(.internet); case "r": Fault(.router); case "m": Fault(.mac); default: nil }
        ended += tracker.take(fault, at: t0 + Double(step) * 10)
    }
    if close { ended += tracker.close() }
    return ended.map { "\($0.fault.place.rawValue) \(Int($0.start.timeIntervalSince(t0)))-\(Int($0.end.timeIntervalSince(t0)))" }
}
let hour = String(repeating: "n", count: 360)
check(play(hour + "rrr" + hour + ".") == ["router 3600-3630", "nodes 0-7230"], "a node silent for hours keeps its name when the router drops for a moment")
check(play(hour + "r" + hour + ".") == ["nodes 0-7210"], "one round of a wider fault changes nothing")
check(play(hour + "rrr.") == ["nodes 0-3630", "router 3600-3630"], "both end together")
check(play("nnrrr.") == ["router 0-50"], "a fault that spreads in its first minute is one dropout")
check(play("rrr" + hour + ".") == ["router 0-30", "nodes 30-3630"], "a node that stays away after the router is back is a dropout of its own")
check(play("rrnrr.") == ["router 0-50"], "one narrower round does not split a dropout")
check(play(hour + "iiiiiiii" + "rr" + "nn.") == ["internet 3600-3700", "router 3680-3700", "nodes 0-3720"], "three deep")
check(play(hour, close: true) == ["nodes 0-3590"], "sleep keeps an open dropout up to the last round that saw it")
check(play(hour + "mm", close: true) == ["nodes 0-3610"], "and leaves out the Mac's own")
check(play("n", close: true) == [], "one bad round before sleep is no dropout")

let nested = Report([Entry(at: t0, dropout: Dropout(start: t0, end: t0 + 100, fault: Fault(.nodes))), Entry(at: t0, dropout: Dropout(start: t0 + 50, end: t0 + 70, fault: Fault(.router))),
                     Entry(at: t0, dropout: Dropout(start: t0 + 90, end: t0 + 130, fault: Fault(.internet)))], from: t0, to: t0 + 200, step: 900)
check(nested.dropped == 130, "dropouts at the same time count once")

// The Mac carried from one unit to another
let mute = Reading(sent: 5, got: 0), fine = Reading(sent: 5, got: 5, average: 9)
func rounds(_ moves: Bool, _ last: Int, _ round: [String: Reading]) -> Dropout? {
    var roaming = Roaming(), tracker = DropoutTracker()
    roaming.on("a", at: t0); roaming.on(nil, at: t0 + 5); roaming.on(moves ? "b" : "a", at: t0 + 10)
    for step in 1...last { _ = tracker.take(Fault.read(roaming.trusted(round, router: "r", at: t0 + Double(step) * 10), router: "r"), at: t0 + Double(step) * 10) }
    return tracker.current
}
let left = ["r": fine, Fault.internetKey: fine, "a": mute, "b": fine]
check(rounds(true, 24, left) == nil, "a node left behind is quiet for four minutes: no dropout")
check(rounds(false, 3, left)?.fault == Fault(.nodes, units: ["a"]), "the same quiet without a move is one")
check(rounds(true, 40, left)?.start == t0 + 310, "still quiet after five minutes is one")
check(rounds(true, 3, ["r": mute, Fault.internetKey: mute, "a": mute, "b": fine])?.fault.place == .router, "a router out of reach counts at once")
check(rounds(true, 3, ["r": fine, Fault.internetKey: mute, "a": mute, "b": fine])?.fault == Fault(.internet), "so does the internet line")
check(rounds(true, 3, ["r": mute, Fault.internetKey: mute, "a": mute, "b": mute])?.fault.place == .mac, "and this Mac's own link")

check(Health.judge(open: nil, recent: [ok]) == .good && Health.judge(open: nil, recent: []) == .paused, "health good, paused")
check(Health.judge(open: nil, recent: [Reading(sent: 100, got: 95, average: 5)]) == .weak, "health weak")

// Signal map
func measured(_ x: Double, _ y: Double, _ signal: Int, _ units: [String: Heard]? = nil, _ later: Double = 0) -> MeshCore.Measurement {
    .init(spot: Spot(x, y), at: t0 + later, signal: signal, noise: -94, channel: 36, router: nil, units: units)
}
var map = SignalMap(aspect: 2, metres: 50)
check(map.signal(at: Spot(0.5, 0.5)) == nil, "an unmeasured map is blank")
map.measurements = [measured(0.44, 0.5, -40, ["a": Heard(two: -70, five: -80)]), measured(0.5, 0.5, -80)]
check(map.signal(at: Spot(0.44, 0.5)) == -40, "a measured spot shows its own value")
check(abs(map.signal(at: Spot(0.47, 0.5))! + 60) < 0.01, "halfway is halfway")
check(map.signal(at: Spot(0.61, 0.5)) == nil && map.signal(at: Spot(0.59, 0.5)) != nil, "five metres of reach")
check(map.signal(at: Spot(0.44, 0.69)) != nil && map.signal(at: Spot(0.44, 0.71)) == nil, "reach is round on a wide plan")
check(map.signal(at: Spot(0.5, 0.5), of: "a") == -70, "one unit's map leaves out spots that did not hear it")
check([-40, -60, -61, -70, -71, -80, -81].map { Strength($0) } == [.strong, .strong, .fair, .fair, .weak, .weak, .poor], "bands")
check(SignalMap.straightened(from: Spot(0.1, 0.1), to: Spot(0.8, 0.12), aspect: 1).to == Spot(0.8, 0.1), "a nearly level wall is level")
check(SignalMap.straightened(from: Spot(0.1, 0.1), to: Spot(0.5, 0.5), aspect: 1).to == Spot(0.5, 0.5), "a slanted wall stays slanted")
check(Middle.of([-50, -90, -51]) == -51 && Middle.of([]) == nil, "one odd sample does not matter")
check(try JSONDecoder().decode(SignalMap.self, from: JSONEncoder().encode(map)) == map, "a map saves and opens")
let earlier = try JSONDecoder().decode(SignalMap.self, from: Data(#"{"aspect":1.5,"walls":[],"units":{"r":{"x":0.2,"y":0.3}},"measurements":[{"spot":{"x":0.1,"y":0.1},"at":1,"signal":-50,"noise":-90,"channel":36}]}"#.utf8))
check(earlier.metres == 60 && earlier.units["r"] == Spot(0.2, 0.3) && earlier.measurements.count == 1, "a map from 0.2 opens")
let near = map.snapped(Spot(0.1234, 0.5))
check(abs(near.x * 50 - 6) < 1e-9 && abs(near.y * 25 - 12.5) < 1e-9, "corners land on half metres")
var sheet = SignalMap(aspect: 2, metres: 40)
sheet.houses = [.init(from: Spot(0.5, 0.8), to: Spot(0.25, 0.4), name: "Main")]
sheet.walls = [.init(from: Spot(0.3, 0.4), to: Spot(0.3, 0.8))]
let larger = sheet.resized(to: 80)!
check(abs(larger.metres(larger.houses[0].from, larger.houses[0].to) - sheet.metres(sheet.houses[0].from, sheet.houses[0].to)) < 1e-9, "a larger sheet keeps metres")
check(larger.houses[0].to.x == 0.25 && sheet.resized(to: 10) == nil, "a sheet too small is refused")
check(sheet.houses[0].holds(Spot(0.3, 0.5)) && !sheet.houses[0].holds(Spot(0.6, 0.5)), "inside a house")
var plan = sheet
plan.houses = [.init(from: Spot(0, 0), to: Spot(0.5, 0.5), name: "House 1"), .init(from: Spot(0.1, 0.1), to: Spot(0.2, 0.2), name: "House 20"),
               .init(from: Spot(0.6, 0.6), to: Spot(0.7, 0.7), name: "House 20"), .init(from: Spot(0.8, 0.8), to: Spot(0.9, 0.9), name: "Kitchen")]
check(plan.nextName(room: false) == "House 21" && plan.nextName(room: true) == "Room 1", "a number is never used twice")
check(plan.box(at: Spot(0.15, 0.15)) == 1 && plan.box(at: Spot(0.3, 0.3)) == 0 && plan.box(at: Spot(0.55, 0.55)) == nil, "the room before the house around it")
for index in plan.houses.indices { plan.turn(index, intoRoom: true) }
check(plan.houses.map(\.name) == ["Room 1", "Room 2", "Room 3", "Kitchen"] && plan.houses.allSatisfy(\.isRoom), "boxes become rooms, typed names stay")
check(plan.resized(to: 80)!.houses.allSatisfy(\.isRoom), "a room stays a room on a larger sheet")
let boxes = try JSONDecoder().decode(SignalMap.House.self, from: Data(#"{"from":{"x":0,"y":0},"to":{"x":1,"y":1},"name":"House 1"}"#.utf8))
check(!boxes.isRoom, "a box from 0.3.0 is a house")
var rubbed = sheet
check(!rubbed.erase(at: Spot(0.4, 0.6), within: 0.5) && rubbed == sheet, "rubbing empty floor does nothing")
check(rubbed.erase(at: Spot(0.3, 0.6), within: 0.5) && rubbed.walls.isEmpty && rubbed.houses.count == 1, "rubs out the wall")
check(rubbed.erase(at: Spot(0.5, 0.6), within: 0.5) && rubbed.houses.isEmpty, "rubs out the house")

// Units by radio, and links
let keys = ["22:33:44:55:9", "22:33:44:77:0"]
check(MAC.unit(of: "10:22:33:44:55:98", among: keys) == keys[0] && MAC.unit(of: "1a:22:33:44:55:a0", among: keys) == keys[0], "a radio finds its unit")
check(MAC.unit(of: "10:22:33:44:55:b0", among: keys) == nil && MAC.unit(of: "10:22:33:44:55:80", among: keys) == nil, "a neighbour's radio does not")
var site = SignalMap(aspect: 1, metres: 100)
site.units = ["r": Spot(0.1, 0.1), "a": Spot(0.4, 0.1), "b": Spot(0.8, 0.1)]
check(site.likelyLinks(router: "r", nodes: ["a", "b"]).isEmpty, "no links before measuring beside units")
site.measurements = [measured(0.4, 0.11, -40, ["r": Heard(two: -60, five: -75), "a": Heard(five: -20)]),
                     measured(0.8, 0.1, -40, ["r": Heard(two: -88), "a": Heard(five: -81)]), measured(0.6, 0.1, -40, ["b": Heard(five: -30), "r": Heard(five: -31)])]
let links = site.likelyLinks(router: "r", nodes: ["a", "b"])
check(links == [MeshLink(node: "a", to: "r", signal: -75, way: "5 GHz"), MeshLink(node: "b", to: "a", signal: -81, way: "5 GHz")], "the likely layout follows the strongest links, from beside units only")
site.measurements.append(measured(0.4, 0.1, -40, ["r": Heard(five: -65)], 60))
check(site.likelyLinks(router: "r", nodes: ["a", "b"]).first?.signal == -65, "the newest measurement beside a unit counts")
check(Tree.order(router: "r", nodes: ["b", "a", "c"], links: links).map { "\($0.key)\($0.depth ?? -1)" } == ["r0", "a1", "b2", "c-1"], "layout order")
check(Tree.order(router: "r", nodes: ["a", "b"], links: [MeshLink(node: "a", to: "b", signal: nil, way: ""), MeshLink(node: "b", to: "a", signal: nil, way: "")]).count == 3, "a loop ends")
let told = Data(#"{"get_cfg_clientlist":[{"mac":"10:22:33:44:55:90","online":"1","re_path":"0"},{"mac":"10:22:33:44:77:00","online":"1","re_path":"4","rssi5g":"-80","pap5g":"10:22:33:44:55:94","rssi2g":""},{"mac":"10:22:33:44:88:00","online":"1","re_path":"2","rssi2g":"-84","pap2g":"12:22:33:44:77:01"},{"mac":"10:22:33:44:99:00","online":"0","re_path":"4","pap5g":"10:22:33:44:55:94"},{"mac":"10:22:33:44:AA:00","online":"1","re_path":"1"}]}"#.utf8)
check(RouterMesh.read(told, keys: keys) == [MeshLink(node: keys[1], to: keys[0], signal: -80, way: "5 GHz"), MeshLink(node: "22:33:44:88:0", to: keys[1], signal: -84, way: "2.4 GHz"),
                                            MeshLink(node: "22:33:44:aa:0", to: keys[0], signal: nil, way: "Cable")], "the router's own layout")
check(RouterMesh.read(Data("<HTML>login".utf8), keys: keys) == nil, "a login page is not a layout")

// The router's settings, devices and log
let stamps = DateFormatter(); stamps.locale = Locale(identifier: "en_US_POSIX"); stamps.dateFormat = "yyyy MMM d HH:mm:ss"
let asked = stamps.date(from: "2026 Jan 1 01:00:00")!
var logText = "{\n\"nvram_dump-syslog.log\":Dec 31 23:00:00 kernel: 7986@C11L1ra0,header_packet_process() 7304: CheckRxError!\n"
for second in 10..<30 { logText += "Dec 31 23:30:\(second) roamast: [EXAP]Deauth old sta in 1 0: 02:AA:00:00:00:C1\nDec 31 23:30:\(second) roamast: rax0: disconnect weak signal strength station [02:aa:00:00:00:c1]\n" }
logText += """
Dec 31 23:40:00 roamast: ra0: disconnect weak signal strength station [02:aa:00:00:00:d2]
Dec 31 23:50:00 kernel: 7986@C08L3rax0,ap_cmm_peer_assoc_req_action() 1777:  Recv Assoc from STA - 16:22:33:44:77:0a
Dec 31 23:50:20 kernel: 7986@C08L3rax0,ap_cmm_peer_assoc_req_action() 1777:  Recv Assoc from STA - 16:22:33:44:77:08
Jan  1 00:30:00 kernel: 7986@C08L3rax0,ap_cmm_peer_assoc_req_action() 1777:  Recv Assoc from STA - 16:22:33:44:77:0a
Jan  1 00:30:05 HTTPD: [LOGIN][https][Web] successful (10.0.0.9)

}
"""
let nodesJSON = #"{"get_cfg_clientlist":[{"mac":"10:22:33:44:55:90","online":"1","re_path":"0","fwver":"1","newfwver":""},{"mac":"10:22:33:44:77:00","online":"1","re_path":"4","rssi5g":"-83","rssi2g":"-56","pap5g":"10:22:33:44:55:94","fwver":"1","newfwver":""}]}"#
let settingsJSON = #"{"smart_connect_x":"1","wl0_channel":"0","wl1_channel":"0","wl0_user_rssi":"-70","wl1_user_rssi":"-70","wl0_txpower":"100","wl1_txpower":"100","wl1_bw":"1","acs_dfs":"1","webs_state_flag":"0","wl_control_channel":["5", "36"]}"#
let clientsJSON = #"{"get_clientlist":{"maclist":["x"],"ClientAPILevel":"5","02:AA:00:00:00:C1":{"name":"phone","nickName":"Kitchen phone","isOnline":"1","isWL":"2","rssi":"-75","amesh_papMac":"10:22:33:44:55:94"},"02:AA:00:00:00:E3":{"name":"iPad","isOnline":"1","isWL":"1","rssi":"176","amesh_papMac":"10:22:33:44:77:00"},"02:AA:00:00:00:D2":{"name":"Tablet","nickName":"","isOnline":"0","isWL":"0","rssi":""},"10:22:33:44:77:00":{"name":"node","isOnline":"1","isWL":"1","rssi":"-56","amesh_isRe":"1"}}}"#
func facts(_ settings: String?, _ log: String?) -> RouterFacts {
    RouterFacts(at: asked, layout: Data(nodesJSON.utf8), settings: settings.map { Data($0.utf8) }, devices: Data(clientsJSON.utf8), log: log.map { Data($0.utf8) }, keys: keys)
}
let read = facts(settingsJSON, logText)
check(read.kicked == [.init(name: "Kitchen phone", times: 20), .init(name: "Tablet", times: 1)], "who was sent away, each once per time")
check(read.logFrom == stamps.date(from: "2025 Dec 31 23:00:00") && abs(read.logHours - 1.5) < 0.01, "a log over new year")
check(read.rejoined == [keys[1]: 2] && read.lastRejoin == stamps.date(from: "2026 Jan 1 00:30:00"), "one return counts once")
check(read.devices == [.init(name: "iPad", unit: keys[1], band: "2.4 GHz", signal: -80), .init(name: "Kitchen phone", unit: keys[0], band: "5 GHz", signal: -75)], "devices on now, without the nodes")
check(read.nodes.count == 2 && read.nodes[1].way == "5 GHz" && read.nodes[1].two == -56 && read.nodes[0].way == nil, "units")
check(read.channelFive == 36 && read.lines.first { $0.name == "5 GHz channel" }?.value == "Automatic, now 36" && read.lines.count == 8, "settings in words")
check(read.advice.map(\.title) == ["Loosen the roaming limit to -80 dBm on both bands", "Fix the 5 GHz channel at 36", "Let {\(keys[1])} prefer 2.4 GHz for its link"], "advice")
check(facts(settingsJSON.replacingOccurrences(of: "\"-70\"", with: "\"-80\"").replacingOccurrences(of: "\"wl1_channel\":\"0\"", with: "\"wl1_channel\":\"36\""), nil).advice.isEmpty, "no advice once it is done")
check(facts(nil, "<HTML>login").lines.isEmpty && facts(nil, nil).kicks == 0 && facts(nil, nil).nodes.count == 2, "missing answers leave gaps, not failures")
check(try JSONDecoder().decode(RouterFacts.self, from: JSONEncoder().encode(read)) == read, "a reading saves and opens")
check(![RouterFacts.settingsHook, RouterFacts.logHook, RouterFacts.devicesHook].contains { $0.contains("psk") || $0.contains("passw") || $0.contains("key") }, "never asks for a password")

let later = RouterFacts(at: asked + 7200, layout: Data(nodesJSON.utf8), settings: nil, devices: nil, log: Data(logText.utf8), keys: keys)
check(later.advice.isEmpty, "a node that has settled is left alone")

// Units that answer under another unit's hardware address
let view = "56:22:33:44:77:0a", house = "22:33:44:88:0", viewKey = MAC.unitKey(view)
for _ in 0..<20 {
    check(NodeFinder.assign(["10.0.0.54": view, "10.0.0.139": view], saved: [viewKey: "10.0.0.54", house: "10.0.0.139"]) == [viewKey: "10.0.0.54"], "a unit behind another is not taken for it")
}
check(NodeFinder.assign(["10.0.0.60": view, "10.0.0.139": view], saved: [viewKey: "10.0.0.54", house: "10.0.0.139"]) == [viewKey: "10.0.0.60"], "a new address beside a unit behind it")
check(NodeFinder.assign(["10.0.0.60": view, "10.0.0.61": view], saved: [viewKey: "10.0.0.54"]).isEmpty, "no guessing between two")
check(NodeFinder.assign(["10.0.0.139": view, "10.0.0.70": "56:" + house + "2"], saved: [viewKey: "10.0.0.54", house: "10.0.0.139"]) == [viewKey: "10.0.0.139", house: "10.0.0.70"], "addresses handed on")
check(NodeFinder.assign(["10.0.0.4": view], saved: [:]) == [viewKey: "10.0.0.4"], "a unit seen for the first time")
let listed = #"{"get_cfg_clientlist":[{"mac":"10:22:33:44:55:90","online":"1","alias":"Main","ip":"10.0.0.1"},{"mac":"10:22:33:44:77:00","online":"1","alias":"Pool","ip":"10.0.0.54"},{"mac":"10:22:33:44:88:00","online":"1","alias":"10:22:33:44:88:00"},{"mac":"10:22:33:44:99:00","online":"0","alias":"Off","ip":"10.0.0.9"}]}"#
let beside = #"{"get_clientlist":{"10:22:33:44:88:00":{"ip":"10.0.0.139","amesh_isRe":"1"}}}"#
check(RouterMesh.units(Data(listed.utf8), devices: Data(beside.utf8), keys: keys) == [.init(key: viewKey, name: "Pool", address: "10.0.0.54"), .init(key: house, name: nil, address: "10.0.0.139")], "the router's own list of units")
check(RouterMesh.units(Data("<HTML>".utf8), devices: nil, keys: keys).isEmpty, "a login page lists no units")

// Speed through each unit
func ran(_ minute: Double, _ unit: String?, _ down: Double?, _ signal: Int = -50) -> (at: Date, result: SpeedTest) {
    (asked + minute * 60, SpeedTest(down: down, up: down.map { $0 + 1 }, busy: [:], unit: unit, signal: signal))
}
let sided = SpeedByUnit.compare([ran(1, "a", 500), ran(5, "a", 90, -61), ran(3, "a", 100), ran(4, "a", 30), ran(2, "b", 200), ran(6, "b", 220), ran(7, nil, 999), ran(8, "c", nil)])
check(sided == [SpeedByUnit(unit: "b", down: 210, up: 211, tests: 2, last: asked + 360, signal: -50), SpeedByUnit(unit: "a", down: 90, up: 91, tests: 4, last: asked + 300, signal: -61)],
      "the middle of the last three, unknown units and unfinished tests left out")
check(SpeedByUnit.compare([]).isEmpty, "no tests, no units")
let older = try JSONDecoder().decode(SpeedTest.self, from: Data(#"{"down":100,"up":90,"busy":{}}"#.utf8))
check(older.unit == nil && older.down == 100, "a test from 0.4.1 opens")
check(try JSONDecoder().decode(SpeedTest.self, from: JSONEncoder().encode(ran(1, "a", 5).result)) == ran(1, "a", 5).result, "the unit is kept")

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
