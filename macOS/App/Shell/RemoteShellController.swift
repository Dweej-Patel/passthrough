import AppKit
import ClipSync
import Foundation
import Combine
import IrohTransport
import PassthroughCore
import PhoneTransport
import ScreenHost
import ShellHost

/// The Mac's remote shell, for the app: a listener while the setting is on,
/// the sessions it hosts, the phones allowed in, and the recorded history.
/// The engine is `ShellHost`; this only wires it up and publishes its state.
@MainActor
final class RemoteShellController: ObservableObject {
    /// Clipboard sync with the computers viewing this Mac's screen (both listeners').
    let clipSync = ClipSyncHost { id, x, y in ScreenStreamDisplays.point(x: x, y: y, for: id) }
    /// Who of the screen's viewers syncs the clipboard now (for their row in the panel).
    @Published private(set) var clipSyncing: Set<String> = []
    /// Tells whoever is at this Mac that a viewer is dropping files (the pointer moves by itself meanwhile).
    private let dropNotice = NotchNotice()
    @Published private(set) var sessions: [ShellSessionInfo] = []
    /// The running sessions with who is looking at each: a phone, a terminal window on this Mac, or both.
    @Published private(set) var terminals: [ShellSessionDetail] = []
    /// "Show new terminals on my phones": the hook is in the shell's startup
    /// file (`TerminalHook`), so every new terminal window is a session. The
    /// file is the truth: this is read from it, and setting it rewrites it.
    @Published private(set) var sharesNewTerminals = false
    /// Passthrough's lines are in the startup file, but the choice that turns
    /// them on isn't saved (an older version wrote them, or something else did).
    @Published private(set) var hookWithoutChoice = false
    /// Why the last change to that setting, or the terminals' socket, failed.
    @Published private(set) var terminalsError: String?
    @Published private(set) var phones: [ShellPhone] = []
    /// Screen-only passes phones got this Mac to issue for other Macs (`ScreenPass`), newest first.
    @Published private(set) var screenGuests: [ShellPhone] = []
    /// Passes a phone handed this Mac to see other Macs' screens, newest first.
    @Published private(set) var screenPasses: [ReceivedScreenPass] = []
    nonisolated let passStore = ScreenPassStore(secrets: KeychainSecretStore())
    /// Computers phones gave access to this Mac (`Computers`), newest first.
    @Published private(set) var computerGuests: [ShellPhone] = []
    /// Access to other computers phones handed this Mac, newest first.
    @Published private(set) var reachableComputers: [ReachableComputer] = []
    nonisolated let reachStore = ComputerReachStore(secrets: KeychainSecretStore())
    /// This Mac's identity key as a computer (`ComputerIdentity`): made on first need, off the main
    /// actor, while Remote shell is on. Until then `host` carries no `idKey`, so phones don't hand
    /// this Mac access it couldn't prove.
    private let computerIdentity = Locked<ComputerIdentity?>(nil)
    /// The key this Mac signs with when it reaches another computer (a `computer.` credential); nil until Remote shell made it.
    nonisolated var identityForReaching: (any ComputerIdentitySigning)? { computerIdentity.get() }
    private let passNotice = NotchNotice()
    /// Notices to phones through Apple's push service.
    let notifications = PhoneNotifications()

    /// Running sessions a phone is using: the ones phones started, and a
    /// terminal window's of this Mac's that a phone is attached to.
    var phoneShells: [ShellSessionDetail] { terminals.filter { $0.origin == .phone || $0.phoneAttached } }

    /// What quitting would end for phones and computers, for the question before it: their running
    /// shells (quitting ends every session) and their views of the screen. Nil when there is nothing.
    var quitWarning: String? {
        var parts: [String] = []
        let shells = phoneShells
        if !shells.isEmpty {
            let computers = shells.contains { $0.openedBy.map(Computers.isComputerID) ?? false }
            let from = computers ? "your phones and computers" : "your phones"
            parts.append(shells.count == 1 ? "1 shell from \(from) ends." : "\(shells.count) shells from \(from) end.")
        }
        switch screenViewers.count {
        case 0: break
        case 1: parts.append("\(screenViewers[0].label) stops viewing this screen.")
        case let viewers: parts.append("\(viewers) viewers of this screen are disconnected.")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Phones' sessions waiting on a question. A terminal window on this Mac
    /// asking is in front of whoever is at the Mac already, so not one of
    /// them, unless a phone is attached to it.
    var phonesAsking: [ShellSessionInfo] { sessions.filter { $0.isAsking && isPhones($0) } }

    /// A session a phone started, or a terminal window's a phone has been attached to.
    func isPhones(_ session: ShellSessionInfo) -> Bool {
        !session.isOnMac || phoneHasBeenIn.contains(session.id)
    }

    /// Mac terminals' sessions a phone attached to at some point: kept past
    /// the session's end, so what it did is still the phone's then.
    private var phoneHasBeenIn: Set<String> = []
    @Published private(set) var history: [ShellHistoryEntry] = []
    @Published private(set) var historyBytes: Int64 = 0
    @Published private(set) var listenerError: String?
    /// Phones seeing the screen right now, through Screen Sharing.
    @Published private(set) var screenViewers: [ScreenViewer] = []
    /// Whether macOS's own Screen Sharing is on (and only it listens on its
    /// port); nil until checked.
    @Published private(set) var screenSharingOn: Bool?
    /// Why phones can't be relayed to Screen Sharing even though something
    /// may be listening (an impostor on its port, or no helper to check).
    @Published private(set) var screenSharingProblem: String?
    /// Asks the root helper who listens on Screen Sharing's port (nil: no
    /// answer). Set before `start`: the listeners relay a phone to Screen
    /// Sharing only once it says `.genuine`.
    var screenSharingCheck: (@Sendable () async -> ScreenSharingCheck.Result?)?
    /// What streaming the screen itself needs (Screen Recording, Accessibility); without both, phones fall back to Screen Sharing.
    @Published private(set) var screenVideo = ScreenVideoAccess(capture: false, control: false)

    struct ScreenVideoAccess: Equatable {
        var capture: Bool
        var control: Bool
        var ready: Bool { capture && control }
    }

    struct ScreenViewer: Equatable, Identifiable {
        let phoneID: String
        var label: String
        /// A phone may have more than one view open.
        var connections: Int
        var id: String { phoneID }
    }

    /// "Reach this Mac from anywhere (built-in)": an iroh endpoint beside the
    /// TLS listener while Remote shell is on. Turning it off closes iroh
    /// connections; sessions and the TLS listener carry on.
    @Published var reachAnywhere: Bool = UserDefaults.standard.object(forKey: RemoteShellController.reachAnywhereKey) as? Bool ?? true {
        didSet {
            guard reachAnywhere != oldValue else { return }
            UserDefaults.standard.set(reachAnywhere, forKey: Self.reachAnywhereKey)
            updateReach { $0.reachAnywhere = reachAnywhere }
            if reachAnywhere { startIroh() } else { stopIroh() }
        }
    }
    /// The relays the endpoint uses (n0's public ones unless a URL is set),
    /// handed to phones in grants and `macInfo`. A change restarts the endpoint.
    @Published var relay: IrohRelayConfig = RemoteShellController.loadRelay() {
        didSet {
            guard relay != oldValue else { return }
            saveRelay()
            updateReach { $0.relay = relay }
            restartIroh()
        }
    }
    @Published private(set) var irohStatus = IrohStatus()

    /// How long finished sessions' transcripts are kept. Pruned at launch,
    /// when this changes and whenever a session ends (`pruneHistory`).
    @Published var historyRetention: HistoryRetention = RemoteShellController.loadRetention() {
        didSet {
            guard historyRetention != oldValue else { return }
            UserDefaults.standard.set(historyRetention.rawValue, forKey: Self.historyRetentionKey)
            pruneHistory()
        }
    }

    enum HistoryRetention: Int, CaseIterable, Identifiable {
        case week = 7, month = 30, quarter = 90
        case forever = 0
        static let standard = HistoryRetention.month
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .week: "7 days"
            case .month: "30 days"
            case .quarter: "90 days"
            case .forever: "Forever"
            }
        }
        /// "kept for 30 days", for copy about the recordings.
        var keptFor: String { self == .forever ? "kept until you delete them" : "kept for \(title)" }
        /// Sessions that ended before this go; nil: none for their age (the size cap still holds).
        func cutoff(now: Date = Date()) -> Date? {
            self == .forever ? nil : now.addingTimeInterval(-TimeInterval(rawValue) * 86_400)
        }
    }

    struct IrohStatus: Equatable {
        enum State: Equatable { case off, starting, running, failed(String) }
        var state = State.off
        var endpointID: String?
        var homeRelay: String?
        /// Phones connected over iroh, by phone ID.
        var paths: [String: IrohPath] = [:]
        var shortID: String? { endpointID.map { String($0.prefix(10)) } }
    }

    nonisolated private static let reachAnywhereKey = "remoteShellReachAnywhere"
    nonisolated private static let relayURLKey = "remoteShellRelayURL"
    nonisolated private static let secretKeyAccount = "iroh.secretKey"
    nonisolated private static let relayTokenAccount = "iroh.relayToken"
    nonisolated private static let historyRetentionKey = "remoteShellHistoryRetentionDays"
    nonisolated private static let terminalThemeKey = "remoteShellTerminalTheme"
    /// The theme last written to the defaults.
    private var savedTerminalTheme: ShellTheme?

    private let store = ShellAccessStore(secrets: KeychainSecretStore())
    /// What `macInfo` and grants say, kept current here and read on the
    /// listeners' queues (cached values only). Written on the main actor.
    private let reach = Locked(ShellReach(reachAnywhere: true))
    /// The running iroh endpoint and its listener; a new one on each start.
    private var iroh: IrohRun?
    private var statusRefresh: Task<Void, Never>?
    private let transcripts: TranscriptStore?
    private let manager: ShellSessionManager?
    /// A stopped listener cannot start again: each start makes a new one.
    private var listener: ShellListener?
    /// Where terminal windows on this Mac connect (`passthrough-term`), while Remote shell is on.
    private var terminalServer: LocalTerminalServer?
    /// What the terminals socket lets in: new sessions only while
    /// `sharesNewTerminals`, a running one only in a window "Open in Terminal" opened.
    private let terminalAccess = LocalTerminalAccess()
    /// Tells the owner when a window's token was used twice.
    private let contestedNotice = TerminalContestedNotice()
    /// Shared by both listeners, so the caps on views of the screen hold across them.
    private let screenViews = ScreenViewLimit()
    /// Shared by both listeners, so a phone's list says a computer is connected whichever path it came in on.
    private let computerPresence = ComputerPresence()
    /// Phones' addresses that proved a shell key lately, kept across launches
    /// for the LAN/Tailscale listener's reserved handshake slots.
    private let provenPeers = FileProvenAddressStore.inApplicationSupport(named: "ProvenShellPeers")
    /// Starts and stops in order, off the main thread (ending sessions waits for them).
    private let lifecycle = DispatchQueue(label: "\(PassthroughProtocol.identifier).shell-lifecycle")
    /// History reads: at most one a second from session changes, and only the latest one's result is kept.
    private static let historyRefreshInterval: TimeInterval = 1
    private var historyRefreshScheduled = false
    private var lastHistoryRefresh = Date.distantPast
    private var historyReads = 0

    /// Shell access was revoked (from Settings or a forgotten pairing), with
    /// the pairing slots of the phones that lost it.
    var onAccessRevoked: ((Set<String>) -> Void)?

    /// What happened on this Mac, for phones' timelines (`MacEventRecorder` writes it).
    let events: MacEventLog = (try? MacEventLog.defaultFile()).map { MacEventLog(file: $0) } ?? MacEventLog(file: nil)

    /// A phone allowed to change Keep awake and the VPN asked to (`MacStateBridge` carries it out).
    var onMacControl: ((_ label: String, _ change: MacControl) -> Void)?
    /// The Mac's state as phones see it, without each phone's own `control`;
    /// read on the listeners' queues. Nil until the app sets one.
    private let macState = Locked<MacState?>(nil)

    /// The port the listener is on, once listening.
    var port: UInt16? { listener?.port }

    init() {
        // A quit while a phone was this Mac's microphone left the Mac on that input: its own comes back.
        MacInput.recover()
        do {
            let transcripts = try TranscriptStore(directory: TranscriptStore.defaultDirectory())
            let manager = ShellSessionManager(transcripts: transcripts)
            self.transcripts = transcripts
            self.manager = manager
            manager.onChange = { [weak self] in
                Task { @MainActor in
                    self?.refreshSessions()
                    // Phones hear of new, ended and waiting sessions without asking.
                    self?.listener?.pushSessions()
                    self?.iroh?.listener?.pushSessions()
                }
            }
            // The Mac terminal's colours, kept across launches, for sessions phones start.
            manager.defaultTheme = (UserDefaults.standard.data(forKey: Self.terminalThemeKey))
                .flatMap { try? JSONDecoder().decode(ShellTheme.self, from: $0) }
            // Through Apple's push service, when a session needs a phone or is done.
            manager.onStatusChange = notifications.statusHandler()
            manager.onViewersChange = { [weak self] in
                Task { @MainActor in self?.refreshTerminals() }
            }
        } catch {
            ptLog(.error, "shell: could not open the history folder: \(error.localizedDescription)")
            transcripts = nil
            manager = nil
            listenerError = "Could not open the shell history folder: \(error.localizedDescription)"
        }
        reach.set(ShellReach(reachAnywhere: reachAnywhere, relay: relay))
        refreshPhones()
        refreshScreenPasses()
        refreshReachableComputers()
        pruneHistory()
        refreshSharesNewTerminals()
        terminalAccess.onContested = { [weak self] session in
            Task { @MainActor in
                guard let self else { return }
                ptLog(.warning, "terminals: two windows asked to show one session with one token")
                // Whichever was let in may be the wrong one: off the Mac's windows, then the owner hears why.
                self.terminalServer?.stopShowing(session)
                self.contestedNotice.show(self.title(of: session))
            }
        }
        clipSync.onSyncingChanged = { [weak self] ids in self?.clipSyncing = ids }
        clipSync.onDropNotice = { [weak self] viewer, count, point in
            let items = count == 1 ? "1 item" : "\(count) items"
            self?.dropNotice.show(.quiet(title: point == nil ? "\(viewer) put \(items) in Downloads" : "\(viewer) dropped \(items) here",
                                         detail: nil, symbol: "tray.and.arrow.down"))
        }
    }

    private func title(of session: String) -> String {
        sessions.first { $0.id == session }?.title ?? "the session"
    }

    /// Windows on this Mac showing a session a phone started stop showing it; the session carries on.
    func stopShowingHere(_ id: String) {
        terminalServer?.stopShowing(id)
        ptLog(.info, "terminals: stopped showing a session here")
    }

    // MARK: Listener

    func start(identity: MacIdentity) {
        guard listener == nil else { return }
        guard let manager, let transcripts else { return }
        let store = self.store, reach = self.reach, computerIdentity = self.computerIdentity
        updateReach { $0.addresses = Self.localAddresses() }
        lifecycle.async {
            if computerIdentity.get() == nil { computerIdentity.set(ComputerIdentity.loadOrCreate()) }
        }
        let listener = ShellListener(
            identity: identity, manager: manager, transcripts: transcripts,
            shellKeys: { store.candidateKeys(forPhone: $0) },
            keyConfirmed: { store.confirmCurrentKey(phoneID: $0, proven: $1) },
            phoneLabel: { id in store.phones.first { $0.phoneID == id }?.label ?? "Phone" },
            provenAddresses: provenPeers,
            macInfo: { reach.get().macInfo() })
        listener.onSessionEvent = { text in ptLog(.info, "shell: \(text)") }
        listener.screenAllowed = { store.screenAllowed(forPhone: $0) }
        listener.hostInfo = { Self.hostInfo(for: $0, store: store, idKey: computerIdentity.get()?.publicKeyHex) }
        listener.screenSharingVerified = screenSharingVerifier()
        listener.screenVideo = Self.screenVideoSource
        let clipSync = self.clipSync
        listener.clipSync = { clipSync.source(for: $0, label: $1) }
        listener.screenViews = screenViews
        listener.onScreenViewer = screenViewerHandler()
        listener.macState = macStateProvider()
        listener.onMacControl = macControlHandler()
        listener.onPushRegistration = notifications.registrationHandler()
        listener.macEvents = macEventsProvider()
        listener.screenOnly = { store.isScreenOnly($0) }
        listener.onScreenGrant = screenGrantHandler()
        listener.onScreenPass = screenPassHandler()
        listener.onScreenRevoke = screenRevokeHandler()
        listener.onScreenPassUsed = screenPassUsedHandler()
        listener.computerKey = { store.computerKey($0) }
        listener.computerScopes = { store.scopes(of: $0) }
        listener.computerList = { store.computers(grantedBy: $0) }
        listener.computerPresence = computerPresence
        listener.onComputerUsed = computerUsedHandler()
        listener.onComputerGrant = computerGrantHandler()
        listener.onComputerPass = computerPassHandler()
        listener.onComputerRevoke = computerRevokeHandler()
        listener.onFailure = { [weak self, weak listener] error in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                self.listenerError = "Remote shell stopped: \(error.localizedDescription). Turn it off and on to try again."
            }
        }
        self.listener = listener
        listenerError = nil
        // After any earlier stop has finished, so its port is free again.
        lifecycle.async {
            do {
                try listener.start()
                ptLog(.info, "shell: listener started")
            } catch {
                ptLog(.error, "shell: listener could not start: \(error.localizedDescription)")
                Task { @MainActor [weak self] in
                    guard let self, self.listener === listener else { return }
                    self.listenerError = "Remote shell could not start: \(error.localizedDescription)"
                }
            }
        }
        startIroh()
        startStatusRefresh()
        startTerminals()
    }

    /// Ends every session, then stops listening, then ends any session a phone
    /// opened meanwhile: no shell outlives the setting. Returns at once; `wait`
    /// (quitting) also ends the sessions before returning, so transcripts get
    /// their end time, without queueing behind an iroh bind or waiting for the
    /// teardown (the process exiting closes the sockets).
    func stop(wait: Bool = false) {
        guard let listener else { return }
        self.listener = nil
        listenerError = nil
        statusRefresh?.cancel(); statusRefresh = nil
        let run = detachIroh()
        let manager = self.manager
        let terminals = terminalServer
        terminalServer = nil
        terminalAccess.revokeAll()
        let work = {
            // First, so no terminal window starts a session while the rest end.
            terminals?.stop()
            manager?.closeAll()
            // Done once the port is free (so a restart can bind it) and no
            // connection is left to open a session.
            let released = DispatchSemaphore(value: 0)
            listener.stop { released.signal() }
            if released.wait(timeout: .now() + 5) == .timedOut {
                ptLog(.warning, "shell: the listener took too long to stop")
            }
            run?.teardown()
            manager?.closeAll()
            ptLog(.info, "shell: listener stopped")
        }
        lifecycle.async(execute: work)
        if wait {
            // Ahead of `work`, which may wait behind an iroh bind: each window hears that Passthrough
            // stopped, and the Mac has its own microphone back before the app is gone.
            terminals?.stop()
            MacInput.restoreForQuit()
            manager?.closeAll()
        }
        screenViewers = []
        clipSync.endAll()
    }

    // MARK: Reach from anywhere (iroh)

    /// The iroh details for a cable grant: nil unless the endpoint is up.
    var irohGrant: ShellReach.Iroh? { reach.get().iroh }

    private func updateReach(_ change: (inout ShellReach) -> Void) {
        var value = reach.get()
        change(&value)
        reach.set(value)
    }

    /// While Remote shell is on and the setting is: a new endpoint (from the
    /// stored secret key) and its listener, set up on `lifecycle` after any
    /// earlier one is torn down.
    private func startIroh() {
        guard iroh == nil, listener != nil, reachAnywhere, let manager, let transcripts else { return }
        let run = IrohRun()
        iroh = run
        irohStatus = IrohStatus(state: .starting)
        let store = self.store, reach = self.reach, relay = self.relay, onScreenViewer = screenViewerHandler()
        let screenViews = self.screenViews, clipSync = self.clipSync
        let macState = macStateProvider(), onMacControl = macControlHandler(), macEvents = macEventsProvider()
        let onPushRegistration = notifications.registrationHandler()
        let screenSharingVerified = screenSharingVerifier()
        let onScreenGrant = screenGrantHandler(), onScreenPass = screenPassHandler(), onScreenRevoke = screenRevokeHandler()
        let onScreenPassUsed = screenPassUsedHandler()
        let onComputerGrant = computerGrantHandler(), onComputerPass = computerPassHandler(), onComputerRevoke = computerRevokeHandler()
        let onComputerUsed = computerUsedHandler(), computerPresence = self.computerPresence
        let computerIdentity = self.computerIdentity
        lifecycle.async { [weak self] in
            let host: IrohEndpointHost
            do {
                let key = try Self.loadOrCreateSecretKey()
                host = try IrohRun.bind(secretKey: key, relay: relay)
            } catch {
                ptLog(.error, "iroh: endpoint could not start: \(error.localizedDescription)")
                Task { @MainActor [weak self] in
                    guard let self, self.iroh === run else { return }
                    self.irohStatus = IrohStatus(state: .failed("Could not start: \(error.localizedDescription)"))
                }
                return
            }
            // n0's relays: give the endpoint a moment to pick its home relay,
            // so the first phones told about it hear of the relay too.
            // Bounded (5 s) and cut short by a stop, so quitting never waits on it.
            if relay.url == nil {
                for _ in 0..<20 where host.homeRelay == nil && !run.isStopped {
                    Thread.sleep(forTimeInterval: 0.25)
                }
            }
            if run.isStopped {
                IrohRun.shutdown(host)
                return
            }
            let listener = IrohShellListener(
                host: host, manager: manager, transcripts: transcripts,
                shellKeys: { store.candidateKeys(forPhone: $0) },
                keyConfirmed: { store.confirmCurrentKey(phoneID: $0, proven: $1) },
                phoneLabel: { id in store.phones.first { $0.phoneID == id }?.label ?? "Phone" },
                macInfo: { reach.get().macInfo() })
            listener.onSessionEvent = { text in ptLog(.info, "shell: \(text)") }
            listener.screenAllowed = { store.screenAllowed(forPhone: $0) }
            listener.hostInfo = { Self.hostInfo(for: $0, store: store, idKey: computerIdentity.get()?.publicKeyHex) }
            listener.screenSharingVerified = screenSharingVerified
            listener.screenVideo = Self.screenVideoSource
            listener.clipSync = { clipSync.source(for: $0, label: $1) }
            listener.screenViews = screenViews
            listener.onScreenViewer = onScreenViewer
            listener.macState = macState
            listener.onMacControl = onMacControl
            listener.onPushRegistration = onPushRegistration
            listener.macEvents = macEvents
            listener.screenOnly = { store.isScreenOnly($0) }
            listener.onScreenGrant = onScreenGrant
            listener.onScreenPass = onScreenPass
            listener.onScreenRevoke = onScreenRevoke
            listener.onScreenPassUsed = onScreenPassUsed
            listener.computerKey = { store.computerKey($0) }
            listener.computerScopes = { store.scopes(of: $0) }
            listener.computerList = { store.computers(grantedBy: $0) }
            listener.computerPresence = computerPresence
            listener.onComputerUsed = onComputerUsed
            listener.onComputerGrant = onComputerGrant
            listener.onComputerPass = onComputerPass
            listener.onComputerRevoke = onComputerRevoke
            listener.onFailure = { [weak self] error in
                Task { @MainActor in
                    guard let self, self.iroh === run else { return }
                    // No more handing out a dead endpoint in grants and macInfo.
                    self.updateReach { $0.endpointID = nil; $0.homeRelay = nil }
                    self.irohStatus.state = .failed("Stopped: \(error.localizedDescription). Turn it off and on to try again.")
                }
            }
            guard run.attach(host: host, listener: listener) else {
                // Stopped meanwhile.
                IrohRun.shutdown(host)
                return
            }
            listener.start()
            let id = host.endpointID, home = host.homeRelay
            ptLog(.info, "iroh: endpoint \(id.prefix(10)) started, home relay \(ptPrivate(home ?? "none yet"))")
            Task { @MainActor [weak self] in
                guard let self, self.iroh === run else { return }
                self.loggedHomeRelay = home   // logged with the start
                self.updateReach { $0.endpointID = id; $0.homeRelay = home }
                self.irohStatus = IrohStatus(state: .running, endpointID: id, homeRelay: home)
            }
        }
    }

    /// Stops the iroh listener and shuts the endpoint down (on `lifecycle`).
    private func stopIroh() {
        guard let run = detachIroh() else { return }
        lifecycle.async { run.teardown() }
    }

    /// Forgets the running endpoint here; the caller tears it down.
    private func detachIroh() -> IrohRun? {
        guard let run = iroh else { return nil }
        iroh = nil
        run.markStopped()
        updateReach { $0.endpointID = nil; $0.homeRelay = nil }
        irohStatus = IrohStatus()
        return run
    }

    private func restartIroh() {
        guard iroh != nil else { return }
        stopIroh()
        startIroh()
    }

    /// Deletes the endpoint's secret key: phones' iroh details for this Mac
    /// stop working until they hear the new id. A running endpoint restarts
    /// with a new key.
    func resetIrohIdentity() {
        let running = iroh != nil
        stopIroh()
        lifecycle.async {
            KeychainSecretStore().delete(Self.secretKeyAccount)
            ptLog(.info, "iroh: built-in identity reset")
        }
        if running { startIroh() }
    }

    /// The stored endpoint key, or a new one stored first. Never logged.
    private nonisolated static func loadOrCreateSecretKey() throws -> Data {
        let secrets = KeychainSecretStore()
        if let key = secrets.read(secretKeyAccount) {
            guard key.count == 32 else { throw IrohSetupError.unreadableKey }
            return key
        }
        let key = IrohEndpointHost.newSecretKey()
        guard secrets.write(key, account: secretKeyAccount) else { throw IrohSetupError.cannotStoreKey }
        return key
    }

    private static func loadRelay() -> IrohRelayConfig {
        guard let url = UserDefaults.standard.string(forKey: relayURLKey), !url.isEmpty else { return IrohRelayConfig() }
        let token = KeychainSecretStore().read(relayTokenAccount).flatMap { String(data: $0, encoding: .utf8) }
        return IrohRelayConfig(url: url, token: token?.isEmpty == true ? nil : token)
    }

    private func saveRelay() {
        let secrets = KeychainSecretStore()
        if let url = relay.url {
            UserDefaults.standard.set(url, forKey: Self.relayURLKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.relayURLKey)
        }
        if let token = relay.token, !token.isEmpty, relay.url != nil {
            if !secrets.write(Data(token.utf8), account: Self.relayTokenAccount) {
                listenerError = "Could not save the relay token in the Keychain."
            }
        } else {
            secrets.delete(Self.relayTokenAccount)
        }
    }

    /// While Remote shell is on: this Mac's addresses, the endpoint's home
    /// relay and how each phone is connected, every few seconds.
    private func startStatusRefresh() {
        statusRefresh?.cancel()
        statusRefresh = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.refreshStatus()
            }
        }
    }

    private func refreshStatus() async {
        let run = iroh
        let (addresses, home, paths) = await Task.detached(priority: .utility) {
            let addresses = Self.localAddresses()
            guard let host = run?.host, let listener = run?.listener else { return (addresses, nil as String?, [String: IrohPath]()) }
            let paths = await withCheckedContinuation { done in listener.connectionPaths { done.resume(returning: $0) } }
            return (addresses, host.homeRelay, paths)
        }.value
        guard listener != nil else { return }
        updateReach { $0.addresses = addresses }
        guard let run, iroh === run, irohStatus.state == .running else { return }
        // The home relay moves when the Mac goes online another way (the tunnel
        // through a phone coming up or going down): phones dial the one they
        // were last told, so keep that current. Read here, every refresh: iroh's
        // relay watchers can't be used from Swift (iroh-ffi 1.1.0's
        // watchHomeRelay and watchNetworkChange panic outside its runtime).
        if home != loggedHomeRelay {
            ptLog(home == nil ? .warning : .info, "iroh: home relay is now \(home.map { ptPrivate($0) } ?? "none: not reachable from anywhere") (was \(ptPrivate(loggedHomeRelay ?? "none")))")
            loggedHomeRelay = home
        }
        if let home { updateReach { $0.homeRelay = home } }
        var status = irohStatus
        if let home { status.homeRelay = home }
        status.paths = paths
        if status != irohStatus { irohStatus = status }
        startReachCheck(run, home: home, phonesConnected: !paths.isEmpty)
    }

    /// The home relay last logged (`refreshStatus` logs each change once).
    private var loggedHomeRelay: String?

    // An endpoint can go deaf to its relay (after the Mac's way online
    // changed under it, say when the tunnel through a phone went away) and
    // still name that relay as its home: phones away from the Mac then can't
    // reach it, and nothing here shows it. So once a minute the Mac asks its
    // own endpoint through the relay, as a phone would, and starts a new one
    // when it doesn't answer twice running. Not while a phone is connected
    // over it (it works). After a restart that didn't help (the Mac may be
    // offline, or on a network that blocks the relay) the next waits twice
    // as long, from five minutes up to an hour; an answer resets that.
    // The check runs beside the status refresh, never inside it: a deaf
    // endpoint takes the full timeout to say so.
    private var reachTicks = 0
    private var reachFailures = 0
    private var reachCheckRunning = false
    private var lastReachRestart = Date.distantPast
    private var reachRestartGap = RemoteShellController.reachRestartMinGap
    private static let reachCheckEvery = 12   // status refreshes: one minute
    private static let reachRestartMinGap: TimeInterval = 300
    private static let reachRestartMaxGap: TimeInterval = 3600

    private func startReachCheck(_ run: IrohRun, home: String?, phonesConnected: Bool) {
        reachTicks += 1
        guard reachTicks >= Self.reachCheckEvery, !reachCheckRunning else { return }
        reachTicks = 0
        guard !phonesConnected, let home, let id = run.host?.endpointID else { reachFailures = 0; return }
        let token = relay.url == nil ? nil : relay.token
        reachCheckRunning = true
        Task { @MainActor [weak self] in
            let answered = await IrohDialer.answers(id: id, relayURL: home, token: token)
            guard let self else { return }
            self.reachCheckRunning = false
            self.reachCheckEnded(run, home: home, answered: answered)
        }
    }

    private func reachCheckEnded(_ run: IrohRun, home: String, answered: Bool) {
        guard iroh === run else { return }
        if answered {
            if reachFailures > 0 { ptLog(.info, "iroh: reachable through \(ptPrivate(home)) again") }
            reachFailures = 0
            reachRestartGap = Self.reachRestartMinGap   // it works: the next trouble starts the wait over
            lastReachRestart = .distantPast
            return
        }
        reachFailures += 1
        ptLog(.warning, "iroh: this Mac does not answer through its relay \(ptPrivate(home)) (\(reachFailures) in a row)")
        // A phone that got in while the check ran shows the endpoint works: it is kept.
        guard reachFailures >= 2, irohStatus.paths.isEmpty,
              Date().timeIntervalSince(lastReachRestart) > reachRestartGap else { return }
        if lastReachRestart != .distantPast {
            reachRestartGap = min(reachRestartGap * 2, Self.reachRestartMaxGap)   // the last one didn't help
        }
        reachFailures = 0
        reachTicks = 0
        lastReachRestart = Date()
        ptLog(.warning, "iroh: starting a new endpoint: the old one stopped answering through its relay (next restart no sooner than \(Int(reachRestartGap / 60)) min)")
        restartIroh()
    }

    // MARK: Sessions

    func close(_ id: String) {
        manager?.close(id)
        ptLog(.info, "shell: closed a session from this Mac")
    }

    /// Ends several sessions at once (the Shells window's Clean Up).
    func close(_ ids: [String]) {
        guard let manager, !ids.isEmpty else { return }
        for id in ids { manager.close(id) }
        ptLog(.info, "shell: closed \(ids.count) sessions from this Mac")
    }

    /// Names a session, here and for every phone and computer listing it. An empty name goes back to its title.
    func rename(_ id: String, to name: String) { manager?.rename(id, to: name) }

    // MARK: The Shells window

    /// The session the Shells window shows next: the panel's Open sets it, then opens the window.
    @Published var shellsWindowFocus: String?

    /// The running sessions as they are this moment, with when each last
    /// printed anything: `terminals` is only refreshed as sessions open, end
    /// or change hands, so its times can be old.
    func freshTerminals() -> [ShellSessionDetail] {
        (manager?.details ?? []).filter(\.info.running)
    }

    /// Running sessions with no output for at least `idle`: nobody has typed
    /// in them (typing echoes) and nothing in them has run since.
    func idleTerminals(for idle: TimeInterval, now: Date = Date()) -> [ShellSessionDetail] {
        let cutoff = now.timeIntervalSince1970 - idle
        return freshTerminals().filter { $0.info.lastOutputAt <= cutoff }
    }

    /// Shows a session in a view inside this app, beside whoever else has it,
    /// as a terminal window on this Mac does. False if it's gone.
    func attachHere(_ id: String, client: ShellAttachment, cols: Int, rows: Int) -> Bool {
        guard let manager else { return false }
        do {
            // Watching: looking at a shell in the window changes nothing in it until it is typed into.
            try manager.attach(id, client: client, cols: cols, rows: rows, shared: true, watching: true)
            return true
        } catch {
            return false
        }
    }

    func detachHere(_ client: ShellAttachment) { manager?.detach(client: client) }

    func typeHere(_ id: String, _ data: Data, from client: ShellAttachment) { manager?.input(id, data, from: client) }

    func resizeHere(_ id: String, cols: Int, rows: Int, from client: ShellAttachment) {
        manager?.resize(id, cols: cols, rows: rows, from: client)
    }

    /// The view has more output waiting to draw than it should hold: the shell waits meanwhile.
    nonisolated func pauseHere(_ id: String, _ paused: Bool, by client: ShellAttachment) {
        manager?.setOutputPaused(id, paused, by: client)
    }

    // MARK: Terminals on this Mac

    nonisolated private static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(PassthroughProtocol.identifier, isDirectory: true)
    }

    /// The script the startup hook and "Open in Terminal" call; it runs the app's own tool with the app's socket.
    nonisolated private static var terminalScript: URL { supportFolder.appendingPathComponent("bin/passthrough-term") }

    /// The socket: in the app's own folder, or the user's temporary folder when that path is too long for one.
    nonisolated private static var terminalSocket: String {
        let preferred = supportFolder.appendingPathComponent("terminals.sock").path
        if LocalTerminalServer.fits(preferred) { return preferred }
        return FileManager.default.temporaryDirectory.appendingPathComponent("\(PassthroughProtocol.identifier).terminals.sock").path
    }

    /// The shell startup file the hook goes in; nil for a login shell it isn't
    /// written for. Found again whenever the setting is read or changed.
    private var startupFile: URL? = RemoteShellController.findStartupFile()

    private static func findStartupFile() -> URL? {
        TerminalHook.startupFile(shell: LoginShell.command().executable, home: FileManager.default.homeDirectoryForCurrentUser,
                                 zdotdir: zshStartupFolder)
    }

    /// zsh's `ZDOTDIR` (where its `.zshrc` is), as `~/.zshenv` sets it; nil for another shell.
    private static var zshStartupFolder: URL? {
        guard URL(fileURLWithPath: LoginShell.command().executable).lastPathComponent == "zsh" else { return nil }
        return TerminalHook.zshDirectory(home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Keychain account holding the owner's choice to show new terminals on
    /// phones. The lines in the startup file alone don't count: any program of
    /// the user's can write those, and the setting lets the socket start shells
    /// with Passthrough's permissions; only Passthrough can write this item.
    private static let sharingChoiceAccount = "terminals.shareNew"

    /// Why new terminals can't be shown, when the login shell is one the hook isn't written for.
    var terminalsUnsupported: String? {
        startupFile == nil ? TerminalHook.HookError.unsupportedShell(URL(fileURLWithPath: LoginShell.command().executable).lastPathComponent).localizedDescription : nil
    }

    /// The startup file's name, for copy ("~/.zshrc", "~/.config/zsh/.zshrc").
    var startupFileName: String { startupFile.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "your shell's startup file" }

    private func refreshSharesNewTerminals() {
        startupFile = Self.findStartupFile()
        let chosen = Keychain.read(Self.sharingChoiceAccount) == "on"
        let installed = startupFile.map { TerminalHook.isInstalled(in: $0) } ?? false
        sharesNewTerminals = chosen && installed
        hookWithoutChoice = installed && !chosen
        terminalAccess.isSharing = sharesNewTerminals
    }

    /// Puts the hook in the shell's startup file, or takes it out. Terminals
    /// already open stay as they are: only a new one reads the file.
    func setSharesNewTerminals(_ on: Bool) {
        terminalsError = nil
        do {
            startupFile = Self.findStartupFile()
            guard let file = startupFile else {
                throw TerminalHook.HookError.unsupportedShell(URL(fileURLWithPath: LoginShell.command().executable).lastPathComponent)
            }
            if on {
                try writeTerminalScript()
                try TerminalHook.install(in: file, script: Self.terminalScript.path)
                // Only once the lines are in: a choice left saved without them would let lines anyone writes turn it on.
                guard Keychain.write("on", account: Self.sharingChoiceAccount) else {
                    try? TerminalHook.remove(from: file)
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Passthrough could not save the setting in its keychain."])
                }
            } else {
                Keychain.delete(Self.sharingChoiceAccount)
                try TerminalHook.remove(from: file)
            }
            ptLog(.info, "terminals: showing new terminals turned \(on ? "on" : "off")")
        } catch {
            terminalsError = error.localizedDescription
            ptLog(.error, "terminals: could not change the startup file: \(error.localizedDescription)")
        }
        refreshSharesNewTerminals()
    }

    /// At every start, so the script follows the app when it moves or is updated.
    private func writeTerminalScript() throws {
        guard let tool = Bundle.main.url(forAuxiliaryExecutable: "passthrough-term") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "This copy of Passthrough has no terminal tool in it."])
        }
        try TerminalHook.writeScript(at: Self.terminalScript, tool: tool.path, socket: Self.terminalSocket)
    }

    private func startTerminals() {
        guard terminalServer == nil, let manager else { return }
        refreshSharesNewTerminals()
        let access = terminalAccess
        let server = LocalTerminalServer(path: Self.terminalSocket, manager: manager) { access.admits($0) }
        terminalServer = server
        terminalsError = nil
        // After any earlier stop has removed its socket.
        lifecycle.async {
            do {
                try FileManager.default.createDirectory(at: Self.supportFolder, withIntermediateDirectories: true)
                try server.start()
                ptLog(.info, "terminals: listening for this Mac's terminal windows")
            } catch {
                ptLog(.error, "terminals: could not listen: \(error.localizedDescription)")
                Task { @MainActor [weak self] in
                    guard let self, self.terminalServer === server else { return }
                    self.terminalsError = "This Mac's terminals can't be shared: \(error.localizedDescription)"
                }
            }
        }
        do {
            try writeTerminalScript()
        } catch {
            ptLog(.error, "terminals: could not write the script: \(error.localizedDescription)")
        }
        Self.removeOpenCommands()
    }

    private func refreshTerminals() {
        if let theme = manager?.defaultTheme, theme != savedTerminalTheme, let data = try? JSONEncoder().encode(theme) {
            savedTerminalTheme = theme
            UserDefaults.standard.set(data, forKey: Self.terminalThemeKey)
        }
        let details = manager?.details ?? []
        phoneHasBeenIn.formUnion(details.filter(\.phoneAttached).map(\.id))
        phoneHasBeenIn.formIntersection(details.map(\.id))   // only sessions still listed
        let updated = details.filter(\.info.running)
        if updated != terminals { terminals = updated }
    }

    private static var openCommandsFolder: URL { supportFolder.appendingPathComponent("Open", isDirectory: true) }

    private static func removeOpenCommands() {
        try? FileManager.default.removeItem(at: openCommandsFolder)
    }

    /// Shows a running session in a new terminal window on this Mac, beside
    /// any phone attached to it: a `.command` file the default terminal app
    /// opens, which runs the tool's `attach` with a one-time token for that
    /// session (`LocalTerminalAccess`). False if it could not be opened.
    @discardableResult
    func openInTerminal(_ id: String) -> Bool {
        guard terminalServer != nil, !id.isEmpty, id.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return false }
        do {
            try writeTerminalScript()
            let folder = Self.openCommandsFolder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent("Passthrough session \(id.prefix(8)) \(UUID().uuidString.prefix(8)).command")
            // The window's own shell must stay plain to run that command, when the hook would make it a session.
            let token = terminalAccess.grant(session: id, file: file, plain: sharesNewTerminals)
            let script = "'" + Self.terminalScript.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let text = "#!/bin/sh\n# Written by Passthrough: shows one of its sessions in this window. Good once, for a minute.\nexec \(script) attach \(id) \(token)\n"
            do {
                // Made with only the user's access, before anything is in it.
                guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o700]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.write(contentsOf: Data(text.utf8))
            } catch {
                terminalAccess.revoke(token)
                throw error
            }
            let opened = NSWorkspace.shared.open(file)
            if !opened { terminalAccess.revoke(token) }
            // A window that never came: its file and token go once they run out.
            let access = terminalAccess
            DispatchQueue.global().asyncAfter(deadline: .now() + LocalTerminalAccess.lifetime + 1) { access.sweep() }
            ptLog(.info, "terminals: opened a session in a terminal window")
            return opened
        } catch {
            terminalsError = "Could not open the session in a terminal: \(error.localizedDescription)"
            ptLog(.error, "terminals: could not open a session in a terminal: \(error.localizedDescription)")
            return false
        }
    }

    /// The history changes when a session opens or ends, not when it gets
    /// its title (that only renames an entry) or is pruned (its entry stays).
    private func refreshSessions() {
        let updated = manager?.sessions ?? []
        // What a history row shows of a session: that it is there, whether it runs, and its title (a rename, or its first command).
        let rows = { (list: [ShellSessionInfo]) in Set(list.map { "\($0.id) \($0.running) \($0.title)" }) }
        let historyChanged = !rows(updated).isSubset(of: rows(sessions))
        let wasRunning = Set(sessions.filter(\.running).map(\.id))
        let ended = updated.contains { !$0.running && wasRunning.contains($0.id) }
        sessions = updated
        refreshTerminals()
        // A session that ended may be what takes the folder past its size cap.
        if ended { pruneHistory() } else if historyChanged { scheduleHistoryRefresh() }
    }

    // MARK: Phones

    func record(_ phone: ShellPhone) {
        // Granted access again: passes it hands this Mac are kept again.
        passStore.allowSender(phone.phoneID)
        reachStore.allowSender(phone.phoneID)
        if store.record(phone) {
            ptLog(.info, "shell: granted access to \(phone.label)")
        } else {
            ptLog(.error, "shell: could not store access for \(phone.label); it cannot open a shell")
            listenerError = "Could not save shell access for \(phone.label). Plug it in again to retry."
        }
        refreshPhones()
    }

    /// A phone's status names it differently than when it was granted access
    /// (renamed, or an iPad that once called itself "iPhone"): show its name now.
    func relabel(pairingSlot: String, label: String) {
        guard store.relabel(pairingSlot: pairingSlot, label: label) else { return }
        ptLog(.info, "shell: a phone with access is now called \(label)")
        refreshPhones()
    }

    /// The phone's pairing moved to another slot; its access follows (see `ShellAccessStore.move`).
    func movePairing(phoneID: String, fromSlot: String, toSlot: String) {
        guard store.move(phoneID: phoneID, fromSlot: fromSlot, toSlot: toSlot) else { return }
        ptLog(.info, "shell: moved a phone's access to its own pairing")
        refreshPhones()
    }

    /// The key goes first, so the phone cannot prove itself again, then its
    /// connections and the sessions it opened (other phones' stay, even
    /// ones it was attached to).
    func revoke(_ phoneID: String) {
        let entry = store.phones.first { $0.phoneID == phoneID }
        let label = entry?.label ?? (ScreenPass.isViewerID(phoneID) ? "that Mac" : Computers.isComputerID(phoneID) ? "that computer" : "a phone")
        // The phone and the screen passes it granted (which go with it), as the store removed them.
        let (done, removed) = store.revokeReporting(phoneID: phoneID)
        if !done {
            ptLog(.error, "shell: could not remove \(label)'s access")
            listenerError = "Could not remove \(label)'s access."
        } else {
            ptLog(.info, "shell: revoked access for \(label)")
        }
        disconnectAll(Set(removed.map(\.phoneID) + [phoneID]))
        notifications.forget([phoneID])
        forgetPassesHandedOver(by: [phoneID])
        refreshPhones()
        // Only a phone's own access is its pairing's: removing a screen pass or a computer leaves the phone's grant alone.
        let slots = Set(removed.filter { !$0.isScreenOnly && !$0.isComputer }.map(\.pairingSlot))
        if !slots.isEmpty { onAccessRevoked?(slots) }
    }

    /// Cuts these phones' and passes' connections, and the sessions they opened.
    private func disconnectAll(_ ids: Set<String>) {
        for id in ids {
            listener?.disconnect(phoneID: id)
            iroh?.listener?.disconnect(phoneID: id)
            // The listeners also end one being opened as this runs; this covers them being off.
            manager?.closeSessions(openedBy: id)
        }
    }

    /// Every phone granted through this pairing (it was forgotten).
    func revoke(pairingSlot: String) {
        let (done, removed) = store.revokeReporting(pairingSlot: pairingSlot)
        if !done {
            ptLog(.error, "shell: could not remove the forgotten phone's access")
            listenerError = "Could not remove the forgotten phone's shell access."
        } else if !removed.isEmpty {
            ptLog(.info, "shell: revoked access for \(removed.map(\.label).joined(separator: ", "))")
        }
        notifications.forget(removed.map(\.phoneID))
        disconnectAll(Set(removed.map(\.phoneID)))
        forgetPassesHandedOver(by: Set(removed.filter { !$0.isScreenOnly && !$0.isComputer }.map(\.phoneID)))
        refreshPhones()
        onAccessRevoked?([pairingSlot])
    }

    private func refreshPhones() {
        let all = store.phones.sorted { $0.grantedAt > $1.grantedAt }
        phones = all.filter { !$0.isScreenOnly && !$0.isComputer }
        screenGuests = all.filter(\.isScreenOnly)
        // One row a computer: an earlier grant waiting to be retired is the newer one's.
        let waiting = store.waitingComputerIDs
        computerGuests = all.filter { $0.isComputer && !waiting.contains($0.phoneID) }
        // Phones that asked for their computers hear the change.
        listener?.pushComputerLists()
        iroh?.listener?.pushComputerLists()
    }

    /// The label of the phone that granted a screen pass, if it still has access.
    func granterLabel(of guest: ShellPhone) -> String? {
        guard let id = guest.grantedBy else { return nil }
        return phones.first { $0.phoneID == id }?.label
    }

    // MARK: Screen passes

    /// A phone (allowed the screen itself) asking for a screen-only pass for
    /// another Mac. Runs on a listener's work queue.
    private func screenGrantHandler() -> @Sendable (String, String, String, String) -> Result<(id: String, key: Data), ShellError> {
        let store = self.store
        return { [weak self] phoneID, label, name, viewer in
            switch store.grantViewer(by: phoneID, name: name, viewer: viewer) {
            case let .success(granted):
                ptLog(.info, "shell: \(label) let \(name) see the screen")
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for id in granted.replaced {
                        self.listener?.disconnect(phoneID: id)
                        self.iroh?.listener?.disconnect(phoneID: id)
                    }
                    self.refreshPhones()
                    // Said out loud here too: whoever is at this Mac learns another can now see and control it.
                    self.passNotice.show(.quiet(title: "\(label) gave \(ScreenPass.cleanName(name)) a pass to this screen",
                                                detail: "It can see and control this Mac. Remove it in Passthrough's Remote Shell settings.",
                                                symbol: "display"))
                }
                return .success((granted.id, granted.key))
            case let .failure(error):
                ptLog(.warning, "shell: refused \(label)'s screen pass for \(name): \(error.rawValue)")
                return .failure(error)
            }
        }
    }

    /// A phone handing this Mac a pass to another Mac's screen. Runs on a listener's work queue.
    private func screenPassHandler() -> @Sendable (String, String, ShellCredential) -> Bool {
        let passes = passStore, store = self.store
        return { [weak self] phoneID, label, credential in
            // Revoked while this waited on the work queue: keep nothing from it.
            guard !store.candidateKeys(forPhone: phoneID).isEmpty, !store.isScreenOnly(phoneID) else { return false }
            let (kept, replaced) = passes.save(ReceivedScreenPass(credential: credential, from: label, fromPhoneID: phoneID,
                                                                  receivedAt: Date()))
            ptLog(kept ? .info : .error, kept ? "shell: \(label) handed over a pass to \(credential.macName)'s screen"
                                             : "shell: could not keep a pass to \(credential.macName)'s screen")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshScreenPasses()
                guard kept else { return }
                // An open view of that Mac reconnects with the new pass (or, if its pass had gone, comes back).
                Self.passChanged(credential.macID)
                // Said out loud: any phone with access here can hand this Mac a pass, or replace one.
                self.passNotice.show(.quiet(title: replaced != nil ? "Pass to \(credential.macName) replaced" : "You can now see \(credential.macName)",
                                            detail: "From \(label). Open it from Passthrough's menu.", symbol: "display"))
            }
            return kept
        }
    }

    /// A phone taking back a pass it granted and couldn't hand over. Runs on a listener's work queue.
    private func screenRevokeHandler() -> @Sendable (String, String) -> Bool {
        let store = self.store
        return { [weak self] phoneID, viewerID in
            let (_, removed) = store.revokeViewer(viewerID, grantedBy: phoneID)
            guard !removed.isEmpty else { return false }
            // Cut even if the removal couldn't be saved: the store keeps it out in memory.
            Task { @MainActor [weak self] in
                self?.disconnectAll(Set(removed.map(\.phoneID)))
                self?.refreshPhones()
            }
            return true
        }
    }

    /// A pass connected, so its Mac has it: the earlier passes the same phone
    /// granted that Mac go (they were kept in case the hand-over failed).
    /// Runs off the listener's queue.
    private func screenPassUsedHandler() -> @Sendable (String) -> Void {
        let store = self.store
        return { [weak self] viewerID in
            let gone = store.supersede(by: viewerID)
            guard !gone.isEmpty else { return }
            Task { @MainActor [weak self] in
                self?.disconnectAll(Set(gone.map(\.phoneID)))
                self?.refreshPhones()
            }
        }
    }

    func refreshScreenPasses() {
        screenPasses = passStore.passes
    }

    func removeScreenPass(_ macID: String) {
        if !passStore.remove(macID: macID) {
            listenerError = "Could not remove that screen pass from the Keychain."
        }
        Self.passChanged(macID)
        refreshScreenPasses()
    }

    /// Phones that lost access here: forget the passes they handed this Mac, and close those views.
    private func forgetPassesHandedOver(by phoneIDs: Set<String>) {
        guard !phoneIDs.isEmpty else { return }
        let (done, macIDs) = passStore.remove(fromPhones: phoneIDs)
        if !done { listenerError = "Could not remove the screen passes that phone handed over." }
        macIDs.forEach(Self.passChanged)
        refreshScreenPasses()
        let reach = reachStore.remove(fromPhones: phoneIDs)
        if !reach.done {
            listenerError = "Could not remove the access to other computers that phone handed over."
        }
        refreshReachableComputers()
        // The Windows logins saved for computers this Mac can no longer reach go with them.
        let kept = Set(reachableComputers.map(\.id))
        for hostID in Set(reach.hostIDs) where !kept.contains(hostID) { WindowsLoginStore.delete(hostID: hostID) }
    }

    func refreshReachableComputers() {
        reachableComputers = reachStore.computers
    }

    /// What a PC said about its screen for this Mac when it was reached: the panel's "waiting for its owner"
    /// follows it (the hand-over only recorded how things stood then).
    func noteScreen(allowed: Bool, hostID: String) {
        guard reachStore.noteScreen(allowed: allowed, hostID: hostID) else { return }
        refreshReachableComputers()
    }

    /// The owner forgets this Mac's access to another computer, and the Windows login saved for it.
    /// That computer still lists this Mac until it is removed there too.
    func removeReachableComputer(_ hostID: String) {
        if !reachStore.remove(hostID: hostID) {
            listenerError = "Could not remove the access to that computer from the Keychain."
        }
        WindowsLoginStore.delete(hostID: hostID)
        refreshReachableComputers()
    }

    // MARK: Computers

    /// Who opened a running session: by the id it opened with (a computer's id says so, whatever its
    /// name), named as it is now, else as the session's recording has it. Nil for one of this Mac's own
    /// terminals.
    func opener(of terminal: ShellSessionDetail) -> SessionOpener? {
        guard terminal.origin == .phone else { return nil }
        if let id = terminal.openedBy {
            let computer = Computers.isComputerID(id)
            let name = (computer ? computerGuests : phones).first { $0.phoneID == id }?.label
                ?? history.first { $0.id == terminal.id }?.phoneLabel
            return name.map { SessionOpener(name: $0, isComputer: computer) }
        }
        guard let name = history.first(where: { $0.id == terminal.id })?.phoneLabel else { return nil }
        let computer = computerGuests.contains { $0.label == name }, phone = phones.contains { $0.label == name }
        return SessionOpener(name: name, isComputer: computer == phone ? nil : computer)
    }

    struct SessionOpener: Equatable {
        let name: String
        /// Nil when a phone and a computer with access share that name, or neither has it any more.
        let isComputer: Bool?
    }

    /// What a computer with access may do now (`Computers.scopeShell`, `scopeScreen`), as each of its requests is checked.
    func computerScopes(_ id: String) -> Set<String> {
        store.scopes(of: id)
    }

    /// Stop: ends a computer's connections, its view of the screen and the shells it opened, now.
    /// Its access stays, so it may connect again; `revokeComputer` takes that away.
    func disconnectComputer(_ id: String) {
        guard Computers.isComputerID(id) else { return }
        ptLog(.info, "shell: ended \(computerGuests.first { $0.phoneID == id }?.label ?? "a computer")'s connections")
        // Also an earlier grant of its still waiting to be retired: it may be connected with that one.
        disconnectAll(Set(store.sameComputer(as: id) + [id]))
    }

    /// Stop, for a phone: as `disconnectComputer`, its connections, its view of the screen and the
    /// shells it opened end now; its access stays (and the phone may connect again by itself).
    func disconnectPhone(_ id: String) {
        guard let phone = phones.first(where: { $0.phoneID == id }) else { return }
        ptLog(.info, "shell: ended \(phone.label)'s connections")
        disconnectAll([id])
    }

    /// The owner takes a computer's access away, whichever phone gave it. As `revoke`: the key goes
    /// first, so it cannot prove itself again, then its connections and the shells it opened; the
    /// phones that asked for their computers hear the new list.
    func revokeComputer(_ id: String) {
        guard Computers.isComputerID(id) else { return }
        let label = computerGuests.first { $0.phoneID == id }?.label ?? "that computer"
        let (done, removed) = store.revokeComputer(id)
        if !done {
            ptLog(.error, "shell: could not remove \(label)'s access")
            listenerError = "Could not remove \(label)'s access."
        } else {
            ptLog(.info, "shell: revoked access for \(label)")
        }
        // Cut even if the removal couldn't be saved: the store keeps it out in memory.
        disconnectAll(Set(removed.map(\.phoneID) + [id]))
        notifications.forget([id])
        refreshPhones()
    }

    /// "May share access with other computers": lets the phone give another of its computers access
    /// to this Mac, or stops it. Stopping removes nothing it already gave, and holds even when it
    /// can't be saved (`ShellAccessStore.setShareAllowed`), until Passthrough quits.
    func setShareAllowed(_ allowed: Bool, for phoneID: String) {
        let label = phones.first { $0.phoneID == phoneID }?.label ?? "a phone"
        if store.setShareAllowed(allowed, forPhone: phoneID) {
            ptLog(.info, "shell: \(allowed ? "allowed" : "stopped allowing") \(label) to share access with other computers")
        } else if allowed {
            ptLog(.error, "shell: could not let \(label) share access")
            listenerError = "Could not let \(label) share access with other computers."
        } else {
            ptLog(.error, "shell: could not save that \(label) may no longer share access; off until Passthrough quits")
            listenerError = "\(label) can no longer share access, but that could not be saved in the Keychain: "
                + "it may come back when Passthrough restarts. Turn it off again, or remove the phone."
        }
        refreshPhones()
    }

    /// A phone (that may share) giving another computer access to this Mac. Runs on a listener's work queue.
    private func computerGrantHandler() -> @Sendable (String, String, ComputerGrantRequest) -> Result<(id: String, key: Data, scopes: [String]), ShellError> {
        let store = self.store
        return { [weak self] phoneID, label, request in
            switch store.grantComputer(by: phoneID, name: request.name, viewer: request.viewer, kind: request.kind,
                                       identityKey: request.identityKey, scopes: Set(request.scopes)) {
            case let .success(granted):
                ptLog(.info, "shell: \(label) gave \(request.name) access")
                let shell = granted.scopes.contains(Computers.scopeShell)
                // As the store keeps it, and said to be a computer: a name alone could pass for a phone's.
                let name = ScreenPass.cleanName(request.name)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Only grants the store dropped now: the one before this stays until this one is used.
                    self.disconnectAll(Set(granted.replaced))
                    self.refreshPhones()
                    // Stays until dismissed: whoever is at this Mac learns another computer can now get in.
                    let id = granted.id
                    let remove = "Revoke it in Passthrough's settings ▸ Remote Shell ▸ Computers with access."
                    self.passNotice.show(.lowered(
                        title: shell ? "\(label) gave \(name) (a computer) access to this Mac"
                                     : "\(label) gave \(name) (a computer) access to this Mac's screen",
                        detail: shell ? "It can open shells as you\(granted.scopes.contains(Computers.scopeScreen) ? " and see the screen" : ""). \(remove)"
                                      : "It can see and control this Mac. \(remove)",
                        action: "Revoke") { [weak self] in self?.revokeComputer(id) })
                }
                return .success((granted.id, granted.key, granted.scopes))
            case let .failure(error):
                ptLog(.warning, "shell: refused \(label)'s access for \(request.name): \(error.rawValue)")
                return .failure(error)
            }
        }
    }

    /// A computer connected with a grant, so it has it: the earlier grant the same phone made for it
    /// goes now, with its connections and shells (it was kept in case the hand-over failed). Runs off
    /// the listener's queue.
    private func computerUsedHandler() -> @Sendable (String) -> Void {
        let store = self.store
        return { [weak self] computerID in
            let gone = store.retireComputers(supersededBy: computerID)
            guard !gone.isEmpty else { return }
            ptLog(.info, "shell: a computer used its new access; its earlier access is gone")
            Task { @MainActor [weak self] in
                self?.disconnectAll(Set(gone.map(\.phoneID)))
                self?.refreshPhones()
            }
        }
    }

    /// A phone taking back a computer's access it got and couldn't hand over. Runs on a listener's work queue.
    private func computerRevokeHandler() -> @Sendable (String, String) -> Bool {
        let store = self.store
        return { [weak self] phoneID, computerID in
            let (_, removed) = store.revokeComputer(computerID, grantedBy: phoneID)
            guard !removed.isEmpty else { return false }
            // Cut even if the removal couldn't be saved: the store keeps it out in memory.
            Task { @MainActor [weak self] in
                self?.disconnectAll(Set(removed.map(\.phoneID)))
                self?.refreshPhones()
            }
            return true
        }
    }

    /// A phone handing this Mac access to another computer. Any phone with shell access here may;
    /// a pass or a computer may not. Runs on a listener's work queue.
    private func computerPassHandler() -> @Sendable (String, String, ShellCredential, [String], [String]) -> ShellError? {
        let reach = reachStore, store = self.store
        return { [weak self] phoneID, label, credential, scopes, pending in
            // Revoked while this waited on the work queue, or not a phone: keep nothing from it.
            guard !store.candidateKeys(forPhone: phoneID).isEmpty, !store.isScreenOnly(phoneID), !Computers.isComputerID(phoneID) else {
                return .passNotSaved
            }
            let result = reach.save(ReachableComputer(credential: credential, scopes: scopes, pending: pending.isEmpty ? nil : pending,
                                                      from: label, fromPhoneID: phoneID, receivedAt: Date()))
            let name = credential.macName
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshReachableComputers()
                switch result {
                case .saved:
                    self.passNotice.show(.quiet(title: "You can now reach \(name)", detail: "From \(label). Find it under Your computers.",
                                                symbol: "desktopcomputer"))
                case .conflict:
                    self.passNotice.show(.lowered(title: "\(label) tried to replace this Mac's access to \(name) with different details",
                                                  detail: "Nothing was changed.", action: "OK") {})
                case .notUsable, .failed:
                    break
                }
            }
            switch result {
            case .saved:
                ptLog(.info, "shell: \(label) handed over access to \(name)")
                return nil
            case .conflict:
                ptLog(.warning, "shell: \(label) tried to replace the access to \(name) with different details; kept the old")
                return .passConflict
            case .notUsable:
                return .badRequest
            case .failed:
                ptLog(.error, "shell: could not keep access to \(name)")
                return .passNotSaved
            }
        }
    }

    /// Open views of that Mac's screen look at its pass again (removed: they close).
    static func passChanged(_ macID: String) {
        NotificationCenter.default.post(name: .passthroughScreenPassChanged, object: nil, userInfo: ["macID": macID])
    }

    // MARK: Screen

    /// Lets the phone see and control the screen, or stops it (ending any
    /// view it has open). Stopping holds even when it can't be saved
    /// (`ShellAccessStore.setScreenAllowed`), until Passthrough quits.
    func setScreenAllowed(_ allowed: Bool, for phoneID: String) {
        let label = phones.first { $0.phoneID == phoneID }?.label ?? "a phone"
        if store.setScreenAllowed(allowed, forPhone: phoneID) {
            ptLog(.info, "shell: \(allowed ? "allowed" : "stopped allowing") \(label) to see the screen")
        } else if allowed {
            ptLog(.error, "shell: could not change \(label)'s screen access")
            listenerError = "Could not change \(label)'s screen access."
        } else {
            ptLog(.error, "shell: could not save that \(label) may no longer see the screen; off until Passthrough quits")
            listenerError = "Screen is off for \(label), but that could not be saved in the Keychain: "
                + "it may come back when Passthrough restarts. Turn it off again, or remove the phone."
        }
        if !allowed {
            // Its screen passes may only see what it may (`ShellAccessStore.screenAllowed`): their views end too.
            for id in [phoneID] + store.viewers(grantedBy: phoneID) { endScreen(for: id) }
        }
        refreshPhones()
    }

    // MARK: Mac state and control

    /// The Mac's state changed: tell every connected phone.
    func updateMacState(_ state: MacState) {
        guard macState.get() != state else { return }
        macState.set(state)
        pushMacState()
    }

    private func pushMacState() {
        listener?.pushMacState()
        iroh?.listener?.pushMacState()
    }

    private func macStateProvider() -> @Sendable (String) -> MacState? {
        let store = self.store, macState = self.macState
        return { phoneID in
            guard var state = macState.get() else { return nil }
            state.control = store.controlAllowed(forPhone: phoneID)
            return state
        }
    }

    /// The timeline since a time. Every phone with shell access reads the
    /// same one, so the listeners' phone ID goes unused.
    private func macEventsProvider() -> @Sendable (String, Double) -> (events: [MacEvent], battery: [BatterySample]) {
        let events = self.events
        return { _, since in events.since(since) }
    }

    private func macControlHandler() -> @Sendable (String, String, MacControl) -> ShellError? {
        let store = self.store, macState = self.macState
        return { [weak self] phoneID, label, change in
            guard store.controlAllowed(forPhone: phoneID) else { return .notAllowed }
            if change == .vpn(true), macState.get()?.vpn == nil { return .vpnNotSetUp }
            Task { @MainActor in self?.onMacControl?(label, change) }
            return nil
        }
    }

    /// Lets the phone change Keep awake and the VPN, or stops it; as
    /// `setScreenAllowed`, stopping holds even when it can't be saved.
    func setControlAllowed(_ allowed: Bool, for phoneID: String) {
        let label = phones.first { $0.phoneID == phoneID }?.label ?? "a phone"
        if store.setControlAllowed(allowed, forPhone: phoneID) {
            ptLog(.info, "shell: \(allowed ? "allowed" : "stopped allowing") \(label) to change Keep awake and the VPN")
        } else if allowed {
            ptLog(.error, "shell: could not change what \(label) may change")
            listenerError = "Could not let \(label) change Keep awake and the VPN."
        } else {
            ptLog(.error, "shell: could not save that \(label) may no longer change Keep awake and the VPN; off until Passthrough quits")
            listenerError = "\(label) can no longer change Keep awake and the VPN, but that could not be saved in the Keychain: "
                + "it may come back when Passthrough restarts. Turn it off again, or remove the phone."
        }
        refreshPhones()
        pushMacState()
    }

    /// Ends the phone's views of the screen; its shells stay.
    func endScreen(for phoneID: String) {
        listener?.disconnectScreen(phoneID: phoneID)
        iroh?.listener?.disconnectScreen(phoneID: phoneID)
    }

    func refreshScreenSharing() async {
        let result = await screenSharingCheck?()
        screenSharingOn = result == .genuine
        screenSharingProblem = Self.screenSharingProblem(result)
        refreshScreenVideo()
    }

    private static func screenSharingProblem(_ result: ScreenSharingCheck.Result?) -> String? {
        switch result {
        case .genuine, .off: return nil
        case .impostor: return "Another app is listening on Screen Sharing's port (5900). Phones are not relayed to it: it could collect your Mac's password."
        case nil: return "Passthrough's helper isn't running, so it can't check that Screen Sharing is really macOS's. Phones are not relayed to it until it is."
        }
    }

    /// For both listeners: true only when the helper says macOS's own Screen
    /// Sharing alone listens on its port; logs why when not.
    private func screenSharingVerifier() -> @Sendable () async -> Bool {
        let check = screenSharingCheck
        return {
            let result = await check?()
            switch result {
            case .genuine: return true
            case .off: ptLog(.info, "shell: Screen Sharing is off")
            case .impostor: ptLog(.error, "shell: something other than Screen Sharing listens on port \(ScreenSharingCheck.port); not relaying a phone to it")
            case nil: ptLog(.warning, "shell: the helper did not answer, so Screen Sharing can't be checked; not relaying a phone to it")
            }
            return false
        }
    }

    func refreshScreenVideo() {
        screenVideo = ScreenVideoAccess(capture: ScreenVideoPermissions.canCapture, control: ScreenVideoPermissions.canControl)
    }

    /// For both listeners: what this Mac says about itself to a phone (`host`). It names its one shell
    /// (the login shell), both ways to see its screen, and what that phone may do. It is sent once per
    /// connection: a phone learns a changed Screen switch at its next connection (the switch ends views at
    /// once either way). No `lock`: on a Mac, Lock follows `macState.control`, which is re-sent on change.
    /// A phone also hears whether it may share access with other computers (`access.share`), and
    /// `idKey` when this Mac can keep access to other computers; a computer hears its scopes, and
    /// gets no shells without the shell scope.
    nonisolated static func hostInfo(for phoneID: String, store: ShellAccessStore, idKey: String?) -> HostInfo {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let shell = (ProcessInfo.processInfo.environment["SHELL"] as NSString?)?.lastPathComponent ?? "zsh"
        let computer = Computers.isComputerID(phoneID)
        let scopes = computer ? store.scopes(of: phoneID) : []
        let shellAllowed = !computer || scopes.contains(Computers.scopeShell)
        return HostInfo(kind: HostInfo.kindMac,
                        os: "macOS \(version.majorVersion).\(version.minorVersion)",
                        shells: shellAllowed ? [HostShell(id: HostShell.loginID, name: shell.isEmpty ? "zsh" : shell, default: true)] : nil,
                        screens: [HostInfo.screenVideo, HostInfo.screenRFB],
                        access: HostAccess(shell: shellAllowed, screen: store.screenAllowed(forPhone: phoneID),
                                           share: computer ? nil : store.shareAllowed(forPhone: phoneID)),
                        idKey: computer ? nil : idKey,
                        rename: shellAllowed ? true : nil)
    }

    /// For both listeners: the Mac's own H.264 stream when it may capture and post input, else nil (the phone then uses Screen Sharing).
    private static let screenVideoSource: @Sendable (String, String) -> (any ScreenVideoSource)? = { phoneID, label in
        // A screen pass's or a computer's view may not hide this Mac's displays or end the phones' views.
        let restricted = ScreenPass.isViewerID(phoneID) || Computers.isComputerID(phoneID)
        return ScreenVideoPermissions.isReady ? ScreenVideoStreamer(phoneID: phoneID, name: label, restricted: restricted) : nil
    }

    /// For both listeners: in order on the main queue (a stop must not
    /// overtake its start), counted per phone.
    private func screenViewerHandler() -> @Sendable (String, String, Bool) -> Void {
        { [weak self] phoneID, label, viewing in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.screenViewer(phoneID, label: label, viewing: viewing) }
            }
        }
    }

    private func screenViewer(_ phoneID: String, label: String, viewing: Bool) {
        var viewers = screenViewers
        if let index = viewers.firstIndex(where: { $0.phoneID == phoneID }) {
            viewers[index].connections += viewing ? 1 : -1
            if viewers[index].connections <= 0 { viewers.remove(at: index) }
        } else if viewing {
            viewers.append(ScreenViewer(phoneID: phoneID, label: label, connections: 1))
        }
        screenViewers = viewers
        clipSync.viewer(phoneID, viewing: viewers.contains { $0.phoneID == phoneID })
    }

    // MARK: History

    /// The session is still running, so its transcript is still being written.
    func isRecording(_ id: String) -> Bool {
        sessions.contains { $0.id == id && $0.running }
    }

    /// Deleting stops a transcript being written, so a running session's stays.
    func deleteHistory(_ id: String) {
        guard let transcripts, !runningIDs().contains(id) else { return }
        transcripts.delete(id: id)
        refreshHistory()
    }

    /// Every finished session's history; running sessions keep recording.
    /// The files are deleted off the main actor, then the list is read again.
    func clearHistory() {
        guard let transcripts else { return }
        Task.detached(priority: .utility) {
            // The store spares every transcript with a live writer, including a session just opening.
            transcripts.deleteFinished()
            ptLog(.info, "shell: cleared the session history")
            await MainActor.run { [weak self] in self?.refreshHistory() }
        }
    }

    /// From the manager itself, not `sessions`, which may lag a session just opened.
    private func runningIDs() -> Set<String> {
        Set((manager?.sessions ?? []).filter(\.running).map(\.id))
    }

    /// The end of the session's recorded output (at most
    /// `TranscriptStore.readLimit`), as the shell wrote it, with the terminal's
    /// sizes (`TranscriptStore.replay`), read off the main actor.
    func transcript(_ id: String) async -> [ShellReplayChunk]? {
        guard let transcripts else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? transcripts.replay(of: id, maxBytes: TranscriptStore.readLimit)
        }.value
    }

    /// Deletes finished sessions past `historyRetention`, then the oldest
    /// over `TranscriptStore.maxTotalBytes`, off the main actor; running
    /// sessions are never touched. Then reads the history again.
    func pruneHistory() {
        guard let transcripts else { return }
        let cutoff = historyRetention.cutoff()
        Task.detached(priority: .utility) {
            let deleted = transcripts.prune(endedBefore: cutoff)
            if deleted > 0 { ptLog(.info, "shell: deleted \(deleted) old session recording(s)") }
            await MainActor.run { [weak self] in self?.refreshHistory() }
        }
    }

    private static func loadRetention() -> HistoryRetention {
        (UserDefaults.standard.object(forKey: historyRetentionKey) as? Int).flatMap(HistoryRetention.init) ?? .standard
    }

    /// For session changes: refreshes at most once a second, catching up
    /// once the second is over.
    private func scheduleHistoryRefresh() {
        guard !historyRefreshScheduled else { return }
        let wait = Self.historyRefreshInterval - Date().timeIntervalSince(lastHistoryRefresh)
        guard wait > 0 else { return refreshHistory() }
        historyRefreshScheduled = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self else { return }
            self.historyRefreshScheduled = false
            self.refreshHistory()
        }
    }

    /// Reads the folder off the main thread (only entries whose files changed
    /// are decoded again: `TranscriptStore.entries`).
    func refreshHistory() {
        guard let transcripts else { return }
        lastHistoryRefresh = Date()
        historyReads += 1
        let read = historyReads
        Task.detached(priority: .utility) {
            let entries = transcripts.entries()
            let bytes = transcripts.totalBytes()
            await MainActor.run { [weak self] in
                // An older read finishing late must not undo a newer one.
                guard let self, self.historyReads == read else { return }
                self.history = entries
                self.historyBytes = bytes
            }
        }
    }

    /// This Mac's addresses a phone can dial: private networks and Tailscale.
    nonisolated static func localAddresses() -> [String] {
        LocalAddresses.advertisable()
    }

    /// Puts the controller into a synthetic state for snapshots.
    func debugApply(phones: [ShellPhone], sessions: [ShellSessionInfo], history: [ShellHistoryEntry], iroh: IrohStatus,
                    screenViewers: [ScreenViewer] = [], screenSharingOn: Bool? = nil,
                    screenPasses: [ReceivedScreenPass] = [], reachableComputers: [ReachableComputer] = []) {
        self.screenPasses = screenPasses
        self.reachableComputers = reachableComputers
        self.phones = phones
        self.sessions = sessions
        self.history = history
        historyBytes = history.reduce(0) { $0 + $1.bytes }
        irohStatus = iroh
        self.screenViewers = screenViewers
        self.screenSharingOn = screenSharingOn
    }
}

enum IrohSetupError: LocalizedError {
    case unreadableKey, cannotStoreKey, bindTimedOut
    var errorDescription: String? {
        switch self {
        case .unreadableKey: "the built-in identity in the Keychain is unreadable; reset it"
        case .cannotStoreKey: "could not store the built-in identity in the Keychain"
        case .bindTimedOut: "the endpoint took too long to start"
        }
    }
}

/// One iroh endpoint and its listener, from start to teardown. The endpoint
/// is bound on the lifecycle queue; a stop that comes first wins.
final class IrohRun: @unchecked Sendable {
    private let lock = NSLock()
    private var _host: IrohEndpointHost?
    private var _listener: IrohShellListener?
    private var stopped = false

    var host: IrohEndpointHost? { lock.withLock { _host } }
    var listener: IrohShellListener? { lock.withLock { _listener } }

    func markStopped() { lock.withLock { stopped = true } }

    /// True once a stop has come (before or after the endpoint was bound).
    var isStopped: Bool { lock.withLock { stopped } }

    /// False if stopped meanwhile: the caller shuts `host` down.
    func attach(host: IrohEndpointHost, listener: IrohShellListener) -> Bool {
        lock.withLock {
            guard !stopped else { return false }
            _host = host
            _listener = listener
            return true
        }
    }

    /// On the lifecycle queue: listener stopped, then the endpoint shut down
    /// (which ends the accept still waiting on it).
    func teardown() {
        let (host, listener) = lock.withLock {
            stopped = true
            defer { _host = nil; _listener = nil }
            return (_host, _listener)
        }
        if let listener {
            let done = DispatchSemaphore(value: 0)
            listener.stop { done.signal() }
            if done.wait(timeout: .now() + 5) == .timedOut {
                ptLog(.warning, "iroh: the shell listener took too long to stop")
            }
        }
        if let host {
            Self.shutdown(host)
            ptLog(.info, "iroh: endpoint stopped")
        }
    }

    /// Shuts `host` down, waiting a few seconds at most.
    static func shutdown(_ host: IrohEndpointHost) {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await host.shutdown(); done.signal() }
        if done.wait(timeout: .now() + 5) == .timedOut {
            ptLog(.warning, "iroh: the endpoint took too long to shut down")
        }
    }

    /// Binds an endpoint, waiting up to 15 s; one that binds later is shut down.
    static func bind(secretKey: Data, relay: IrohRelayConfig) throws -> IrohEndpointHost {
        final class Outcome: @unchecked Sendable {
            let lock = NSLock()
            var result: Result<IrohEndpointHost, Error>?
            var abandoned = false
        }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let result: Result<IrohEndpointHost, Error>
            do { result = .success(try await IrohEndpointHost(secretKey: secretKey, relay: relay)) } catch { result = .failure(error) }
            let abandoned = outcome.lock.withLock { () -> Bool in
                outcome.result = result
                return outcome.abandoned
            }
            if abandoned, case .success(let host) = result { await host.shutdown() }
            done.signal()
        }
        if done.wait(timeout: .now() + 15) == .timedOut {
            let finished = outcome.lock.withLock { () -> Result<IrohEndpointHost, Error>? in
                outcome.abandoned = true
                return outcome.result
            }
            // Finished just now, before seeing `abandoned`: ours to use.
            if let finished { return try finished.get() }
            throw IrohSetupError.bindTimedOut
        }
        return try outcome.lock.withLock { outcome.result! }.get()
    }
}

extension Notification.Name {
    /// A screen pass this Mac holds changed or went (`userInfo["macID"]`).
    static let passthroughScreenPassChanged = Notification.Name("\(PassthroughProtocol.identifier).screenPassChanged")
}
