import AppKit
import CoreLocation
import CoreWLAN
import MeshCore
import Security

/// macOS treats the identity of a WiFi unit as a location, so telling units apart needs that permission.
/// MeshWatch never asks for the location itself.
@MainActor
final class Permission: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus
    private let manager = CLLocationManager()
    override init() { status = manager.authorizationStatus; super.init(); manager.delegate = self }
    var given: Bool { status == .authorizedAlways }
    func ask() {
        if status == .notDetermined { manager.requestWhenInUseAuthorization() }
        else { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!) }
    }
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let now = manager.authorizationStatus
        Task { @MainActor in self.status = now }
    }
}

enum Radio {
    /// Listens on every channel, about eight seconds. Units send out their presence all the time, so nothing has to be switched on.
    /// Nil when macOS hides which unit is which.
    static func listen(keys: [String]) async -> [String: Heard]? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let found = try? CWWiFiClient.shared().interface()?.scanForNetworks(withSSID: nil, includeHidden: true),
                      found.contains(where: { $0.bssid != nil }) else { done.resume(returning: nil); return }
                var units: [String: Heard] = [:]
                for one in found where one.rssiValue < 0 {
                    if let radio = one.bssid, let key = MAC.unit(of: radio, among: keys) { units[key, default: Heard()].take(one.rssiValue, channel: one.wlanChannel?.channelNumber ?? 0) }
                }
                done.resume(returning: units)
            }
        }
    }
    /// The unit this Mac's traffic goes through now, with its signal. Nil on a cable, or when macOS hides the unit.
    static func now(keys: [String], interface: String) -> (unit: String, signal: Int)? {
        guard let wifi = CWWiFiClient.shared().interface(), wifi.interfaceName == interface, let unit = connected(keys: keys), wifi.rssiValue() < 0 else { return nil }
        return (unit, wifi.rssiValue())
    }
    static func connected(keys: [String]) -> String? { CWWiFiClient.shared().interface()?.bssid().flatMap { MAC.unit(of: $0, among: keys) } }
}

/// Asks the router for its layout, over HTTPS only. It signs in, reads, and signs out; it changes nothing.
struct RouterReader {
    enum Trouble: LocalizedError {
        case unreachable(String), refused, locked, unreadable
        var errorDescription: String? {
            switch self {
            case .unreachable(let why): "The router's secure page did not answer (\(why)). In the ASUS app or web page, HTTPS access from the home network has to be on."
            case .refused: "The router did not accept that name and password. After five wrong tries it stops answering for a while, so check them in the ASUS app first."
            case .locked: "The router has locked sign-in after too many wrong tries. Wait five minutes before trying again."
            case .unreadable: "The router let MeshWatch in but sent no layout it could read."
            }
        }
    }

    /// The router signs its own certificate, so nobody vouches for it; accept it from the router's address only.
    private final class OwnCertificate: NSObject, URLSessionDelegate, @unchecked Sendable {
        let host: String
        init(host: String) { self.host = host }
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard challenge.protectionSpace.host == host, let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
            return (.useCredential, URLCredential(trust: trust))
        }
    }
    private let session: URLSession, base: String

    init(address: String) {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 12
        settings.httpShouldSetCookies = false
        settings.connectionProxyDictionary = [:]
        session = URLSession(configuration: settings, delegate: OwnCertificate(host: address), delegateQueue: nil)
        base = "https://\(address):8443/"
    }

    private func send(_ page: String, _ body: String?, token: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: base + page)!)
        // The name ASUS's own app goes by; the router then leaves an open web page signed in.
        request.setValue("asusrouter-Android-DUTUtil-1.0.0.245", forHTTPHeaderField: "User-Agent")
        if let token { request.setValue("asus_token=\(token)", forHTTPHeaderField: "Cookie") }
        if let body { request.httpMethod = "POST"; request.httpBody = Data(body.utf8); request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type") }
        do {
            let (data, reply) = try await session.data(for: request)
            return (data, reply as! HTTPURLResponse)
        } catch { throw Trouble.unreachable(error.localizedDescription) }
    }

    /// Whether the secure page answers. No password involved.
    func answers() async throws -> Int { try await send("Main_Login.asp", nil).1.statusCode }

    /// One try. A wrong password is never sent twice.
    func read(name: String, password: String, keys: [String]) async throws -> (links: [MeshLink], facts: RouterFacts, units: [MeshUnit]) {
        let login = Data("\(name):\(password)".utf8).base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let (answer, reply) = try await send("login.cgi", "login_authorization=\(login)")
        let cookie = reply.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        var token = cookie.range(of: "asus_token=").map { String(cookie[$0.upperBound...].prefix { $0 != ";" && $0 != "," }) } ?? ""
        let said = try? JSONSerialization.jsonObject(with: answer) as? [String: Any]
        if token.isEmpty { token = said?["asus_token"] as? String ?? "" }
        guard !token.isEmpty else {
            let status = (said?["error_status"] as? String) ?? (said?["error_status"] as? NSNumber)?.stringValue
            throw status == "7" || status == "11" ? Trouble.locked : Trouble.refused
        }
        func ask(_ hook: String) async throws -> Data {
            try await send("appGet.cgi", "hook=" + hook.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!, token: token).0
        }
        let layout: Result<Data, Error>
        do { layout = .success(try await ask(RouterFacts.layoutHook)) } catch { layout = .failure(error) }
        // The rest is worth having but not worth failing for.
        var settings: Data?, devices: Data?, log: Data?
        if case .success = layout {
            settings = try? await ask(RouterFacts.settingsHook); devices = try? await ask(RouterFacts.devicesHook); log = try? await ask(RouterFacts.logHook)
        }
        _ = try? await send("Logout.asp", nil, token: token)
        let found = try layout.get()
        guard let links = RouterMesh.read(found, keys: keys) else { throw Trouble.unreadable }
        return (links, RouterFacts(at: Date(), layout: found, settings: settings, devices: devices, log: log, keys: keys), RouterMesh.units(found, devices: devices, keys: keys))
    }
}

/// The router's sign-in, kept in this Mac's login keychain and only there.
enum RouterLogin {
    private static let service = "mu.digimax.meshwatch.router"
    private static func query(_ more: [CFString: Any] = [:]) -> CFDictionary { more.merging([kSecClass: kSecClassGenericPassword, kSecAttrService: service]) { a, _ in a } as CFDictionary }
    /// Whether a sign-in is kept, without reading it: reading makes macOS ask for permission after an update, and everything waits until that is answered.
    static var isSaved: Bool { SecItemCopyMatching(query([kSecReturnAttributes: true]), nil) == errSecSuccess }
    static func saved() -> (name: String, password: String)? {
        var item: CFTypeRef?
        guard SecItemCopyMatching(query([kSecReturnData: true, kSecReturnAttributes: true]), &item) == errSecSuccess, let found = item as? [CFString: Any],
              let name = found[kSecAttrAccount] as? String, let data = found[kSecValueData] as? Data else { return nil }
        return (name, String(decoding: data, as: UTF8.self))
    }
    @discardableResult static func save(_ name: String, _ password: String) -> Bool {
        forget()
        return SecItemAdd(query([kSecAttrAccount: name, kSecValueData: Data(password.utf8)]), nil) == errSecSuccess
    }
    static func forget() { SecItemDelete(query()) }
}
