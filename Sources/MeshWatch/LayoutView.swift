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
    @State private var hasLogin = RouterLogin.saved() != nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let home = monitor.home {
                    told(home)
                    Divider()
                    judged(home)
                    MapLegend()
                } else { Text("Choose Watch This Network in the panel first.") }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 620, minHeight: 440)
        .sheet(isPresented: $asking) { signIn }
    }

    @ViewBuilder private func told(_ home: Home) -> some View {
        HStack {
            Text("As the router reports it").font(.title3.bold())
            Spacer()
            if busy { ProgressView().controlSize(.small) }
            if hasLogin { Button("Forget Sign-In") { RouterLogin.forget(); hasLogin = false }.controlSize(.small) }
            Button(hasLogin ? "Read Again" : "Read From Router…") {
                if let login = RouterLogin.saved() { read(login.name, login.password, keep: true) } else { asking = true }
            }.disabled(busy || monitor.place != .home)
        }
        if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        if let told = map.told {
            LinkTree(home: home, links: told.links)
            Text("Read \(told.at.formatted(date: .abbreviated, time: .shortened)).").font(.caption).foregroundStyle(.secondary)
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
            Text("Use the name and password from the ASUS app. MeshWatch sends them only to the router at \(monitor.home?.router.address ?? ""), encrypted, reads the layout, and signs out. It changes nothing.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
            SecureField("Password", text: $password)
            Toggle("Keep in this Mac's keychain", isOn: $keep)
            HStack {
                Spacer()
                Button("Cancel") { password = ""; asking = false }.keyboardShortcut(.cancelAction)
                Button("Read Layout") { asking = false; read(name, password, keep: keep); password = "" }.keyboardShortcut(.defaultAction).disabled(name.isEmpty || password.isEmpty)
            }
        }.padding(20).frame(width: 420)
    }

    private func read(_ name: String, _ password: String, keep: Bool) {
        guard let home = monitor.home, !busy else { return }
        busy = true; problem = nil
        Task {
            do {
                let links = try await RouterReader(address: home.router.address).links(name: name, password: password, keys: home.units.map(\.key))
                map.tell(links)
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
