import AppKit
import UpdateKit

/// Keeps MeshWatch up to date. A new version is only ever put in place when its signature matches `releaseKey`.
@MainActor
final class Updates: ObservableObject {
    /// The public half of the release key, as `update-keygen` prints it. Empty means updates are off in this build.
    static let releaseKey = "E9xbJqHHXbzdZU8ibyx44Bfa5mZCL1lAupfQRcnvJxY="
    static let feed = URL(string: "https://github.com/digimax-mu/meshwatch/releases/latest/download/meshwatch.json")!

    @Published private(set) var words = "Updates are not switched on yet"
    @Published private(set) var waiting: UpdateFeed?
    @Published private(set) var busy = false
    @Published var automatic: Bool { didSet { UpdateSwitch(key: "automaticUpdates").isOn = automatic } }
    /// False while something is on that a restart would interrupt.
    var mayRestart: () -> Bool = { true }

    private let app: InstalledApp?
    private var state: UpdateState?
    private var timer: Timer?

    var isOn: Bool { !Updates.releaseKey.isEmpty && app != nil }
    var version: String { app?.version.description ?? "development copy" }

    init() {
        automatic = UpdateSwitch(key: "automaticUpdates").isOn
        app = try? InstalledApp(.main)
        state = app.map { UpdateState(current: $0.version) }
    }

    func start() {
        guard isOn else { return }
        words = "Version \(version)"
        // Hourly, so that a check missed in sleep is caught up; UpdateState keeps it to one question a day.
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in Task { @MainActor in await self?.routine() } }
        Task { await routine() }
    }

    private func routine() async {
        guard automatic, let state else { return }
        if state.shouldAsk() { await check() }
        if waiting != nil, mayRestart() { await install() }
    }

    func check() async {
        guard isOn, !busy, let app else { return }
        busy = true
        state?.record(await UpdateChecker(feedAddress: Updates.feed, app: app).check())
        busy = false
        waiting = state?.waiting
        words = state?.summary ?? words
    }

    func install() async {
        guard isOn, !busy, let app, let waiting else { return }
        busy = true
        words = "Installing \(waiting.version)…"
        do {
            let installer = try UpdateInstaller(publicKey: Updates.releaseKey)
            let done = try await installer.install(waiting, replacing: app)
            try installer.reopen(done.bundle)
            NSApp.terminate(nil)
        } catch {
            words = "Not updated: \(error.localizedDescription)"
            // Do not try the same file every hour.
            self.waiting = nil
        }
        busy = false
    }
}
