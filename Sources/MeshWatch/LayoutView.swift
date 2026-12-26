import MeshCore
import SwiftUI

/// Who hangs on whom, with dBm for each link.
struct LayoutWindow: View {
    @ObservedObject var map: MapModel
    @ObservedObject var monitor: Monitor
    var showMap: () -> Void
    @State private var asking = false
    @State private var name = "admin"
    @State private var password = ""
    @State private var keep = true
    @State private var busy = false
    @State private var problem: String?
    @State private var added: String?
    @State private var hasLogin = RouterLogin.saved() != nil

    enum Tab: String, CaseIterable { case layout = "Layout", settings = "Settings", devices = "Devices", log = "Sent Away", speed = "Speed" }
    @State var tab = Tab.layout

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let home = monitor.home {
                header.padding([.horizontal, .top], 20).padding(.bottom, 12)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch tab {
                        case .layout: told(home); Divider(); judged(home); MapLegend()
                        case .speed: SpeedPage(monitor: monitor, home: home)
                        default:
                            if let facts = map.facts { FactsPage(facts: facts, home: home, tab: tab) }
                            else { Text("Nothing read yet. Click \(hasLogin ? "Read Again" : "Read From Router…") above.").foregroundStyle(.secondary) }
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Text("Choose Watch This Network in the panel first.").padding(20) }
        }
        .frame(minWidth: 680, minHeight: 480, alignment: .topLeading)
        .sheet(isPresented: $asking) { signIn }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("View", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(hasLogin ? "Read Again" : "Read From Router…") {
                    if let login = RouterLogin.saved() { read(login.name, login.password, keep: true) } else { asking = true }
                }.disabled(busy || monitor.place != .home)
                Menu("More") {
                    Button("Open the Router's Page") { if let address = monitor.home?.router.address, let page = URL(string: "https://\(address):8443/") { NSWorkspace.shared.open(page) } }
                    Button("Forget Sign-In") { RouterLogin.forget(); hasLogin = false }.disabled(!hasLogin)
                }.fixedSize()
            }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let added { Label(added, systemImage: "checkmark.circle") }
            if let at = map.facts?.at ?? map.told?.at { Text("Read \(at.formatted(date: .abbreviated, time: .shortened)). MeshWatch only reads; it changes nothing on the router.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func told(_ home: Home) -> some View {
        Text("As the router reports it").font(.title3.bold())
        if let told = map.told {
            LinkTree(home: home, links: told.links)
        } else {
            Text("The router knows which unit connects through which, and how strongly. Reading that needs the name and password you use in the ASUS app.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func judged(_ home: Home) -> some View {
        let links = map.likely(home)
        HStack {
            Text("As this Mac hears it").font(.title3.bold())
            Spacer()
            Button("Open Signal Map") { showMap() }
        }
        Text("An estimate: the strongest way from the router to each unit, from measurements taken within \(Int(SignalMap.beside)) metres of a unit.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if !links.isEmpty { LinkTree(home: home, links: links) }
        let missing = home.units.filter { map.map?.heardBeside($0.key) == nil }
        if !missing.isEmpty {
            Text("Still to do: place and measure right beside \(missing.map(\.name).formatted()).").fixedSize(horizontal: false, vertical: true)
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to the router").font(.title3.bold())
            Text("Use the name and password from the ASUS app. MeshWatch sends them only to the router at \(monitor.home?.router.address ?? ""), encrypted, reads the layout, WiFi settings, device list and log, and signs out. It changes nothing.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
            SecureField("Password", text: $password)
            Toggle("Keep in this Mac's keychain", isOn: $keep)
            HStack {
                Spacer()
                Button("Cancel") { password = ""; asking = false }.keyboardShortcut(.cancelAction)
                Button("Read") { asking = false; read(name, password, keep: keep); password = "" }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || password.isEmpty)
            }
        }.padding(20).frame(width: 420)
    }

    private func read(_ name: String, _ password: String, keep: Bool) {
        guard let home = monitor.home, !busy else { return }
        busy = true; problem = nil; added = nil
        Task {
            do {
                let (links, facts, units) = try await RouterReader(address: home.router.address).read(name: name, password: password, keys: home.units.map(\.key))
                map.tell(links, facts)
                let new = monitor.adopt(units)
                if !new.isEmpty { added = "Now also watching \(new.formatted())." }
                if keep, !RouterLogin.save(name, password) { problem = "The layout was read, but the sign-in could not be kept in the keychain." }
            } catch {
                // A saved password that stopped working must not be sent again and again.
                if case RouterReader.Trouble.refused = error { RouterLogin.forget() }
                problem = error.localizedDescription
            }
            hasLogin = RouterLogin.saved() != nil
            busy = false
        }
    }
}

struct LinkTree: View {
    let home: Home
    let links: [MeshLink]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Tree.order(router: home.router.key, nodes: home.nodes.map(\.key), links: links), id: \.key) { row in
                let link = links.first { $0.node == row.key }
                HStack(spacing: 8) {
                    if let depth = row.depth, depth > 0 { Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).padding(.leading, Double(depth - 1) * 28 + 6) }
                    Image(systemName: "wifi.router.fill")
                    Text(home.name(row.key)).fontWeight(.semibold)
                    if let link {
                        if let signal = link.signal {
                            Circle().fill(Strength(Double(signal)).colour).frame(width: 10, height: 10)
                            Text("\(signal) dBm").monospacedDigit()
                            Text("\(Strength(Double(signal)).words.lowercased()), \(link.way)").foregroundStyle(.secondary)
                        } else { Text(link.way == "Cable" ? "cable" : "\(link.way), strength not given").foregroundStyle(.secondary) }
                    } else if row.depth == nil { Text("link not known").foregroundStyle(.secondary) }
                }
            }
        }
    }
}

struct FactsPage: View {
    let facts: RouterFacts
    let home: Home
    let tab: LayoutWindow.Tab

    var body: some View {
        switch tab {
        case .settings, .layout: settings
        case .devices: devices
        case .log: log
        case .speed: EmptyView()
        }
    }

    private func dot(_ signal: Int) -> some View {
        HStack(spacing: 6) { Circle().fill(Strength(Double(signal)).colour).frame(width: 9, height: 9); Text("\(signal) dBm").monospacedDigit() }
    }
    /// Advice names a unit by its key in braces.
    private func named(_ text: String) -> String { home.units.reduce(text) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.name) } }

    @ViewBuilder private var settings: some View {
        Text("Worth changing").font(.title3.bold())
        if facts.advice.isEmpty { Text("Nothing stands out.").foregroundStyle(.secondary) }
        ForEach(Array(facts.advice.enumerated()), id: \.offset) { _, one in
            VStack(alignment: .leading, spacing: 3) {
                Text(named(one.title)).fontWeight(.semibold)
                Text(named(one.why))
                Text("On the router's page: \(one.where_)").foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }
        if !facts.advice.isEmpty { Text("Change one thing at a time. WiFi restarts for a minute or two after each.").font(.callout).foregroundStyle(.secondary) }
        Divider()
        Text("WiFi settings").font(.title3.bold())
        if facts.lines.isEmpty { Text("The router did not give its settings.").foregroundStyle(.secondary) }
        Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 9) {
            ForEach(facts.lines, id: \.name) { line in
                GridRow { Text(line.name); Text(line.value).fontWeight(.semibold); Text(line.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        Divider()
        Text("Units").font(.title3.bold())
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
            GridRow { Text("Unit"); Text("Link uses"); Text("5 GHz"); Text("2.4 GHz"); Text("Firmware") }.font(.caption).foregroundStyle(.secondary)
            ForEach(facts.nodes, id: \.key) { node in
                GridRow {
                    Text(home.name(node.key)).fontWeight(.semibold)
                    Text(node.way ?? "–")
                    if let five = node.five { dot(five) } else { Text("–") }
                    if let two = node.two { dot(two) } else { Text("–") }
                    Text(node.newer == nil ? "No update reported" : "Update waiting").foregroundStyle(node.newer == nil ? .secondary : .primary)
                }
            }
        }
    }

    @ViewBuilder private var devices: some View {
        Text("On WiFi, weakest first").font(.title3.bold())
        if facts.devices.isEmpty { Text("The router did not list any.").foregroundStyle(.secondary) }
        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
            ForEach(Array(facts.devices.enumerated()), id: \.offset) { _, one in
                GridRow { Text(one.name).fontWeight(.semibold).lineLimit(1); dot(one.signal); Text(one.band); Text(one.unit.map(home.name) ?? "–").foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var log: some View {
        Text("Devices the router sent away").font(.title3.bold())
        if let from = facts.logFrom, let to = facts.logTo {
            Text("\(facts.kicks) times between \(from.formatted(date: .abbreviated, time: .shortened)) and \(to.formatted(date: .abbreviated, time: .shortened)), for being weaker than the roaming limit.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            let most = Double(facts.kicked.first?.times ?? 1)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(facts.kicked, id: \.name) { one in
                    GridRow {
                        Text(one.name).lineLimit(1)
                        Text("\(one.times)").monospacedDigit().gridColumnAlignment(.trailing)
                        RoundedRectangle(cornerRadius: 3).fill(Color.accentColor).frame(width: max(3, 260 * Double(one.times) / most), height: 11).accessibilityHidden(true)
                    }
                }
            }
            Divider()
            Text("Units that joined again").font(.title3.bold())
            if facts.rejoined.isEmpty { Text("None in this time.").foregroundStyle(.secondary) }
            ForEach(facts.rejoined.sorted { $0.value > $1.value }, id: \.key) { key, times in Text("\(home.name(key)): \(times)").monospacedDigit() }
            if let last = facts.lastRejoin { Text("Last one \(last.formatted(date: .abbreviated, time: .shortened)).").foregroundStyle(.secondary) }
        } else { Text("The router did not give its log.").foregroundStyle(.secondary) }
    }
}
