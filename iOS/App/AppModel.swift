import Foundation
import SwiftUI
import Combine
import PassthroughCore

/// Everything the iOS screens observe. Starts the proxy on a `ProxyHost`
/// (the VPN extension, or this process), and owns pairing and usage.
/// Passthrough Remote runs only the control channel, in this process,
/// whenever the app is open (as an iPad does): it never shares internet.
@MainActor
final class AppModel: ObservableObject {
    enum Hosting: String, CaseIterable, Identifiable {
        case background, foreground
        var id: String { rawValue }
        #if !PT_REMOTE
        var title: String { self == .background ? "Background (VPN extension)" : "Foreground only" }
        #endif
    }

    enum ServiceState: Equatable {
        case stopped, starting, running, stopping
        case failed(String)
        var isActive: Bool { self == .starting || self == .running }
    }

    static let groupDefaults = UserDefaults(suiteName: PassthroughProtocol.appGroup) ?? .standard
    let registry = PairingRegistry(defaults: AppModel.groupDefaults, secrets: KeychainSecrets(accessGroup: PassthroughProtocol.appGroup))
    let log = PassthroughLog.shared
    let shell = ShellModel()
    #if !PT_REMOTE
    /// iPad only: "Internet through iPhone".
    let hotspot: HotspotModel? = ThisDevice.isPad ? HotspotModel() : nil
    #endif
    /// The app serves computers whenever it's open, with no switch: an iPad,
    /// and Passthrough Remote. Only the full app on an iPhone shares internet.
    static var servesWhileOpen: Bool { ThisDevice.isPad || AppEdition.isRemote }
    /// Set by the app scene; the shell reads its evaluated context after unlock.
    weak var lock: AppLock?

    @Published private(set) var state: ServiceState = .stopped
    @Published private(set) var meter = TrafficMeter()
    @Published private(set) var stats = ProviderStats(rx: 0, tx: 0, active: 0, totalConnections: 0, macs: [], startedAt: nil)
    /// iPads paired with this iPhone (they use its internet over its hotspot).
    @Published private(set) var pairedIPads: [PairedClient] = []

    /// Splits the registry: Macs (everything Mac-facing reads `pairedClients`) and iPads.
    private func reloadClients() {
        let all = registry.clients
        pairedClients = all.filter { !$0.isIPad }
        pairedIPads = all.filter(\.isIPad)
        refreshPairingTrouble()
    }

    /// Paired computers that no longer take this app's pairing (`PairingTrouble`):
    /// the screens say so, and how to pair again.
    @Published private(set) var pairingTrouble: Set<String> = []
    private let trouble = PairingTrouble(defaults: AppModel.groupDefaults)

    /// The service notes it, perhaps from the extension: read on each tick.
    private func refreshPairingTrouble() {
        let now = trouble.clientIDs
        if now != pairingTrouble { pairingTrouble = now }
    }

    /// The Macs paired with this device.
    @Published private(set) var pairedClients: [PairedClient] = [] {
        didSet {
            #if DEBUG
            // Demo only (`-PTDemoShell`): the two demo Macs are the paired Macs.
            if let demo = ShellModel.demoState, demo != "noAccess", pairedClients != ShellModel.demoPaired { pairedClients = ShellModel.demoPaired }
            #endif
        }
    }
    @Published private(set) var pairingCode: (code: String, expiry: Date)?
    /// The code shown was withdrawn after too many wrong guesses (by whichever process checks codes).
    @Published private(set) var pairingCodeWithdrawn = false
    @Published private(set) var radio: String?
    @Published private(set) var batteryLevel: Double?
    /// "Cellular only" is on but the phone is on Wi-Fi, so Macs get its Wi-Fi.
    @Published private(set) var sharingWiFiInsteadOfCellular = false
    @Published private(set) var extensionAvailable = true
    @Published private(set) var logEntries: [PassthroughLog.Entry] = []
    @Published var usage = UsageLedger(defaults: AppModel.groupDefaults)

    // Settings live in the App Group so the extension sees them.
    @AppStorage(SharedKeys.deviceName, store: AppModel.groupDefaults) var deviceName = ThisDevice.name
    @AppStorage(SharedKeys.cellularOnly, store: AppModel.groupDefaults) var cellularOnly = true
    @AppStorage(SharedKeys.allowUDP, store: AppModel.groupDefaults) var allowUDP = true
    @AppStorage(SharedKeys.socksPort, store: AppModel.groupDefaults) var socksPort = Int(PassthroughProtocol.defaultSOCKSPort)
    @AppStorage(SharedKeys.controlPort, store: AppModel.groupDefaults) var controlPort = Int(PassthroughProtocol.defaultControlPort)
    @AppStorage(SharedKeys.wireless, store: AppModel.groupDefaults) var wireless = false
    @AppStorage(SharedKeys.peerToPeer, store: AppModel.groupDefaults) var peerToPeer = false
    @AppStorage("hosting", store: AppModel.groupDefaults) var hostingRaw = Hosting.background.rawValue
    var hosting: Hosting {
        get { Hosting(rawValue: hostingRaw) ?? .background }
        set { hostingRaw = newValue.rawValue }
    }

    #if !PT_REMOTE
    private let extensionHost = ExtensionHost()
    #endif
    private lazy var inProcessHost = InProcessHost(defaults: Self.groupDefaults, registry: registry)
    /// The host serving now. The extension can be running from an earlier launch.
    private var activeHost: any ProxyHost {
        #if PT_REMOTE
        inProcessHost
        #else
        inProcessIsActive ? inProcessHost : extensionHost
        #endif
    }
    private var inProcessIsActive = false
    /// Start again once the current run has stopped (a setting that needs a restart changed).
    private var restartWhenStopped = false
    private let facts = DeviceFacts()
    private var ticker: AnyCancellable?
    private var lastUsageSnapshot: (rx: Int64, tx: Int64)?
    private var cancellables: Set<AnyCancellable> = []

    private var logFileDate: Date?

    init() {
        // The name other devices see comes from the App Group (the extension and
        // the in-app service read it there). With none chosen it fell back to
        // "iPhone" even on an iPad; store this device's own default.
        if Self.groupDefaults.string(forKey: SharedKeys.deviceName)?.isEmpty ?? true {
            Self.groupDefaults.set(ThisDevice.name, forKey: SharedKeys.deviceName)
        }
        reloadClients()
        // The servers run in the tunnel extension, a separate process, so the
        // log lives in a shared file both processes append to.
        if let url = PassthroughProtocol.sharedLogURL { log.attachFile(url) }
        refreshLog(force: true)
        log.onAppend = { [weak self] entry in
            Task { @MainActor in
                guard let self else { return }
                self.logEntries.append(entry)
                if self.logEntries.count > 400 { self.logEntries.removeFirst(self.logEntries.count - 400) }
            }
        }
        registry.onChange = { [weak self] in Task { @MainActor in self?.reloadClients() } }
        facts.onChange = { [weak self] in self?.refreshDeviceFacts() }
        refreshDeviceFacts()
        #if !PT_REMOTE
        extensionHost.onStateChange = { [weak self] state in
            guard let self, !self.inProcessIsActive else { return }
            self.hostStateChanged(state)
        }
        #endif
        inProcessHost.onStateChange = { [weak self] state in self?.hostStateChanged(state) }
        Task { await bootstrap() }
        ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        // A Mac granted (or re-granted) the shell while the app is open: adopt the key now.
        $pairedClients
            .map { Dictionary($0.compactMap { c in c.shell.map { (c.id, $0) } }, uniquingKeysWith: { a, _ in a }) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in Task { @MainActor in self?.refreshShell() } }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in Task { @MainActor in
                if Self.servesWhileOpen { self?.inProcessHost.setListening(true) }
                await self?.bootstrap()
            } }
            .store(in: &cancellables)
        // An app that serves only while open (an iPad's, and Passthrough Remote)
        // gives up the control port in the background: Passthrough and Passthrough
        // Remote use the same one, and iOS keeps a suspended app's port, so the
        // app in front could never take it. A phone serving internet in the
        // foreground keeps its port, as before.
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in Task { @MainActor in
                if Self.servesWhileOpen { self?.inProcessHost.setListening(false) }
            } }
            .store(in: &cancellables)
    }

    // MARK: Lifecycle

    private func bootstrap() async {
        #if !PT_REMOTE
        await hotspot?.load()
        #endif
        reloadClients()
        refreshShell()
        refreshDeviceFacts()
        #if targetEnvironment(simulator)
        extensionAvailable = false
        if hosting == .background { hosting = .foreground }
        #endif
        // On an iPad the extension is "Internet through iPhone" (`HotspotModel`).
        // What a Mac reaches over the cable (pairing, the shell key) is served
        // by the app whenever it's open: an iPad never carries a Mac's internet.
        // Passthrough Remote likewise, on an iPhone too: it never carries internet.
        if Self.servesWhileOpen {
            extensionAvailable = false
            if !state.isActive { start() }
            return
        }
        #if !PT_REMOTE
        guard hosting == .background else { return }
        do {
            try await extensionHost.load()
        } catch {
            log.log(.warning, "Tunnel configuration unavailable: \(error.localizedDescription)")
            extensionAvailable = false
        }
        #endif
    }

    func toggle() {
        state.isActive ? stop() : start()
    }

    func start() {
        guard !state.isActive else { return }
        state = .starting
        meter.reset()
        lastUsageSnapshot = nil
        inProcessIsActive = !(hosting == .background && extensionAvailable)
        var options = PassthroughService.Options()
        options.socksPort = UInt16(socksPort)
        options.controlPort = UInt16(controlPort)
        options.cellularOnly = cellularOnly && !ThisDevice.isPad   // an iPad has no cellular to prefer
        options.allowUDP = allowUDP
        options.wireless = wireless
        options.peerToPeer = peerToPeer
        options.sharesInternet = !AppEdition.isRemote
        let host = activeHost
        Task {
            do {
                try await host.start(options)
            } catch {
                log.log(.error, "Could not start: \(error.localizedDescription)")
                state = .failed(friendly(error))
            }
        }
    }

    func stop() {
        guard state.isActive else { return }
        state = .stopping
        let host = activeHost
        Task { await host.stop() }
    }

    /// Applies a setting that only takes effect at start: restarts a running proxy.
    func restartIfRunning() {
        guard state.isActive else { return }
        restartWhenStopped = true
        stop()
    }

    private func hostStateChanged(_ host: HostState) {
        switch host {
        case .running: state = .running
        case .starting: state = .starting
        case .stopping: state = .stopping
        case .stopped:
            if case .failed = state { restartWhenStopped = false; return }
            state = .stopped
            inProcessIsActive = false
            stats = ProviderStats(rx: stats.rx, tx: stats.tx, active: 0, totalConnections: stats.totalConnections, macs: [], startedAt: nil)
            if restartWhenStopped {
                restartWhenStopped = false
                start()
            }
        }
    }

    // MARK: Ticking

    /// Re-reads the shared log when the extension has written to it.
    func refreshLog(force: Bool = false) {
        let stamp = log.persistedModificationDate
        guard force || stamp != logFileDate else { return }
        logFileDate = stamp
        let persisted = log.loadPersisted()
        logEntries = persisted.isEmpty ? log.snapshot() : persisted
    }

    func clearLog() {
        log.clear()
        logEntries = []
        logFileDate = log.persistedModificationDate
    }

    private var logTick = 0

    private func tick() async {
        refreshDeviceFacts()
        refreshPairingTrouble()
        logTick += 1
        if logTick % 2 == 0 { refreshLog() }
        if let pairingCode, pairingCode.expiry <= Date() { self.pairingCode = nil }
        if pairingCode != nil, registry.codeWasWithdrawn { pairingCode = nil; pairingCodeWithdrawn = true }
        guard state == .running, let fresh = await activeHost.stats() else { return }
        // A computer that just paired connects: the code is spent. (An iPad linking says nothing about it.)
        if stats.connectedComputers.count < fresh.connectedComputers.count, pairingCode != nil { pairingCode = nil }
        stats = fresh
        meter.record(ByteCounter.Snapshot(rx: fresh.rx, tx: fresh.tx, active: fresh.active, totalConnections: fresh.totalConnections))
        if let last = lastUsageSnapshot {
            usage.add(rx: max(0, fresh.rx - last.rx), tx: max(0, fresh.tx - last.tx))
        }
        lastUsageSnapshot = (fresh.rx, fresh.tx)
        reloadClients()
    }

    /// Publishes the radio and battery, and hands them to whichever process hosts the service.
    private func refreshDeviceFacts() {
        let defaults = Self.groupDefaults
        let egress = defaults.string(forKey: SharedKeys.egress).flatMap(Egress.init(rawValue:)) ?? .cellular
        // Only what changed: this runs every second, and each assignment, same value or
        // not, publishes the whole model and redraws everything that observes it.
        let radio = facts.radio(cellularOnly: cellularOnly, running: state == .running, egress: egress)
        if radio != self.radio { self.radio = radio }
        let onWiFi = cellularOnly && facts.onWiFi
        if onWiFi != sharingWiFiInsteadOfCellular { sharingWiFiInsteadOfCellular = onWiFi }
        let battery = facts.battery
        if battery != batteryLevel { batteryLevel = battery }
        // Cross-process defaults writes are not free; only when something changed.
        if defaults.string(forKey: SharedKeys.radio) != radio { defaults.set(radio, forKey: SharedKeys.radio) }
        if defaults.object(forKey: SharedKeys.battery) as? Double != batteryLevel { defaults.set(batteryLevel, forKey: SharedKeys.battery) }
    }

    // MARK: Pairing

    func beginPairing() {
        pairingCode = registry.issueCode()
        pairingCodeWithdrawn = false
    }

    func endPairing() {
        registry.clearCode()
        pairingCode = nil
        pairingCodeWithdrawn = false
    }

    /// Adds an iPad from the code it showed: issues its token and link key,
    /// then hands them to it over this phone's hotspot (`IPadEnrollment`). It's
    /// paired only once the iPad has taken them; until then an earlier pairing
    /// of the same iPad keeps working.
    #if !PT_REMOTE
    func addIPad(_ invitation: IPadEnrollment.Invitation) async -> Result<Void, IPadEnrollment.EnrollmentError> {
        guard let new = registry.prepareClient(id: invitation.clientID, name: invitation.name, kind: .ipad,
                                               certificateSHA256: invitation.certSHA256, linkKey: WirelessLink.randomBytes(32)) else {
            return .failure(.refused("that code names a device already paired as a computer"))
        }
        let registry = self.registry
        var result: Result<Void, IPadEnrollment.EnrollmentError> = await withCheckedContinuation { continuation in
            IPadEnrollment.enroll(invitation, phoneID: registry.phoneID, phoneName: ThisDevice.displayName, token: new.token, linkKey: new.linkKey) {
                continuation.resume(returning: $0)
            }
        }
        if case .success = result, !registry.commit(new) {
            result = .failure(.failed("this iPhone couldn't store the iPad's key. Pair again."))
        }
        reloadClients()
        switch result {
        case .success: log.log(.info, "Paired \(invitation.name)")
        case .failure(let error): log.log(.warning, "Pairing \(invitation.name) didn't finish: \(error.localizedDescription)")
        }
        return result
    }
    #endif

    func revoke(_ client: PairedClient) {
        trouble.clear(client.id)
        registry.revoke(clientID: client.id)
        shell.forget(macID: client.id)
        reloadClients()
    }

    func revokeAll() {
        trouble.clearAll()
        registry.revokeAll()
        shell.forgetAll()
        reloadClients()
    }

    // MARK: Remote shell

    /// On every unlock, relock and return to the foreground. While locked
    /// the shell drops its keys and connection.
    func refreshShell() {
        guard let lock else { return }
        shell.refresh(lock: lock, registry: registry)
    }

    var connectedMacIDs: Set<String> { Set(stats.connectedMacs.map(\.id)) }
    /// Every Mac this iPhone serves right now is on the wireless link.
    var servingWirelessly: Bool {
        let macs = stats.connectedMacs
        return !macs.isEmpty && macs.allSatisfy { stats.isWireless($0) }
    }

    var sessionDuration: TimeInterval? {
        guard let start = stats.startedAt, state == .running else { return nil }
        return Date().timeIntervalSince(start)
    }

    private func friendly(_ error: Error) -> String {
        let text = error.localizedDescription
        #if !PT_REMOTE
        if text.localizedCaseInsensitiveContains("permission") || text.contains("NEVPNErrorDomain") {
            return "iOS did not allow the VPN configuration. Approve it in Settings, or switch to foreground hosting."
        }
        #endif
        return text
    }
}
