import Foundation
import notify

/// Bundles the SOCKS5 server and the control channel behind one switch.
/// Hosted either inside the packet tunnel extension or the foreground app.
/// Passthrough Remote runs it control-only (`sharesInternet` off): pairing,
/// the shell grant and status, with no proxy and no wireless link.
public final class PassthroughService: @unchecked Sendable {
    public struct Options: Sendable {
        public var socksPort: UInt16 = PassthroughProtocol.defaultSOCKSPort
        public var controlPort: UInt16 = PassthroughProtocol.defaultControlPort
        public var cellularOnly = false
        public var allowUDP = true
        public var disableAuth = false
        /// Dev servers on a Mac legitimately talk to loopback/LAN targets.
        public var refuseLocalDestinations = true
        /// Also dial linked Macs over the wireless link.
        public var wireless = false
        /// Let that link use Apple peer-to-peer Wi-Fi, not only a shared network.
        public var peerToPeer = false
        /// Off in Passthrough Remote: no SOCKS5 server and no wireless link
        /// (both only carry a computer's internet), and the welcome's `offers`
        /// leave out `internet`.
        public var sharesInternet = true
        /// What the phone tells computers it offers (`PassthroughProtocol.Offer`).
        public var offers: [String] { sharesInternet ? PassthroughProtocol.Offer.full : [PassthroughProtocol.Offer.remote] }
        public init() {}
    }

    public let registry: PairingRegistry
    public let options: Options
    /// Fires when "cellular only" moves new connections to another network, or back.
    public var onEgressChange: (@Sendable (Egress) -> Void)?
    public private(set) var socks: SOCKS5Server?
    public private(set) var control: ControlServer?
    private var dialer: WirelessDialer?
    private var pairingsToken: Int32?
    private var memoryTimer: DispatchSourceTimer?
    public var counter: ByteCounter { socks?.counter ?? fallbackCounter }
    private let fallbackCounter = ByteCounter()
    private let statusProvider: @Sendable () -> DeviceStatus
    public var onClientsChanged: (@Sendable ([ConnectedMac]) -> Void)?
    public private(set) var startedAt: Date?

    public init(registry: PairingRegistry, options: Options = Options(), statusProvider: @escaping @Sendable () -> DeviceStatus) {
        self.registry = registry
        self.options = options
        self.statusProvider = statusProvider
    }

    public var isRunning: Bool { options.sharesInternet ? (socks?.isRunning ?? false) : (control?.isRunning ?? false) }

    public func start() throws {
        guard !isRunning else { return }
        guard options.sharesInternet else { return try startControlOnly() }
        Self.raiseFileDescriptorLimit()
        var config = SOCKS5Server.Configuration()
        config.port = options.socksPort
        config.cellularOnly = options.cellularOnly
        config.allowUDP = options.allowUDP
        config.refuseLocalDestinations = options.refuseLocalDestinations
        let registry = self.registry
        var authenticator: SOCKS5Server.Authenticator? = nil
        if !options.disableAuth {
            authenticator = { user, password in registry.verifySOCKS(clientID: user, password: password) }
        }
        let socks = SOCKS5Server(configuration: config, authenticator: authenticator)
        socks.onEgressChange = { [weak self] egress in self?.onEgressChange?(egress) }
        let provider = statusProvider
        let control = ControlServer(port: options.controlPort, socksPort: options.socksPort, offers: options.offers, trouble: .group, registry: registry,
                                    counter: socks.counter) { [weak socks] in
            var status = provider()
            status.ipv6 = socks?.egressSupportsIPv6
            return status
        }
        control.onClientsChanged = { [weak self] macs in self?.onClientsChanged?(macs) }
        try socks.start()
        do { try control.start() } catch { socks.stop(); throw error }
        dialerLock.withLock {
            self.socks = socks
            self.control = control
            running = true
        }
        // A Mac linked over the cable, an iPad added, or either forgotten in the
        // app (another process): dial it now, or end its link now.
        var token: Int32 = 0
        if notify_register_dispatch(PairingRegistry.changedNotification, &token, .global(qos: .utility), { [weak self] _ in
            self?.startDialerIfNeeded()
            self?.dialerRefresh()
        }) == NOTIFY_STATUS_OK {
            pairingsToken = token
        }
        startDialerIfNeeded()
        startedAt = Date()
        watchMemory()
    }

    /// Passthrough Remote: the control channel alone, on the fallback counter
    /// (it never moves a byte for a computer).
    private func startControlOnly() throws {
        let control = ControlServer(port: options.controlPort, socksPort: options.socksPort, offers: options.offers, trouble: .group,
                                    registry: registry, counter: fallbackCounter, statusProvider: statusProvider)
        control.onClientsChanged = { [weak self] macs in self?.onClientsChanged?(macs) }
        try control.start()
        dialerLock.withLock {
            self.control = control
            running = true
        }
        startedAt = Date()
    }

    /// Guards `dialer` and `running`: the pairings notification starts the
    /// dialer on another queue, and must never start one after `stop`.
    private let dialerLock = NSLock()
    private var running = false

    /// Dials linked Macs when the wireless link is on, and iPads always: an
    /// iPad's only way to this iPhone is over its hotspot, and pairing one is
    /// the user asking for that. With the wireless link off, only iPads are dialed.
    private func startDialerIfNeeded() {
        dialerLock.lock(); defer { dialerLock.unlock() }
        guard running, dialer == nil, options.wireless || registry.hasIPads else { return }
        let registry = self.registry
        let wireless = options.wireless
        // The proxy takes the streams as they are: one more loopback
        // connection for each would all share an endpoint, which costs more
        // the more of them are open (`SOCKS5Server.accept`). The control
        // channel is a stream or two and stays on its port.
        let proxied: WirelessDialer.DirectServer = { [weak socks] stream in
            if let socks { socks.accept(stream) } else { stream.cancel() }
        }
        let dialer = WirelessDialer(allowedPorts: [options.socksPort, options.controlPort], peerToPeer: options.peerToPeer,
                                    direct: [options.socksPort: proxied]) {
            registry.linkCredentials().filter { wireless || $0.hotspotOnly == true }
        }
        dialer.start()
        self.dialer = dialer
    }

    private func dialerRefresh() {
        dialerLock.lock(); let dialer = self.dialer; dialerLock.unlock()
        dialer?.refresh()
    }

    /// The iOS extension is killed at 50 MB. Log the footprint while it is
    /// high, so growth shows up in the log before iOS steps in.
    private func watchMemory() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        var lastLogged = 0
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler {
            guard let mb = Self.footprintMB(), mb >= 25, abs(mb - lastLogged) >= 3 else { return }
            lastLogged = mb
            ptLog(mb >= 40 ? .warning : .info, "Memory in use: \(mb) MB")
        }
        timer.resume()
        memoryTimer = timer
    }

    static func footprintMB() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : nil
    }

    public func stop() {
        memoryTimer?.cancel()
        memoryTimer = nil
        if let pairingsToken { notify_cancel(pairingsToken) }
        pairingsToken = nil
        let (dialer, control, socks) = dialerLock.withLock {
            running = false
            defer { self.dialer = nil; self.control = nil; self.socks = nil }
            return (self.dialer, self.control, self.socks)
        }
        dialer?.stop()
        control?.stop()
        socks?.stop()
        startedAt = nil
    }

    public var connectedMacs: [ConnectedMac] { control?.connectedMacs ?? [] }

    /// Turned off by the user: tell the clients first (`ControlEnvelope.goodbye`).
    public func sayGoodbye() { control?.sayGoodbye() }
    /// `ControlServer.setListening`.
    public func setControlListening(_ on: Bool) { control?.setListening(on) }
    /// Macs linked over the air right now.
    public var wirelessMacTags: [String] { dialer?.connectedMacTags ?? [] }
    /// What carries the wireless link(s): "Hotspot", "Peer-to-peer", "USB" or "Wi-Fi network".
    public var wirelessCarrier: String? { dialer?.carriers.values.sorted().first }

    /// Every proxied connection costs two descriptors (the stream from the Mac
    /// and the one to the internet). iOS starts processes at 256, which a
    /// speed test or a busy browser exhausts; new connections then fail.
    static func raiseFileDescriptorLimit() {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else { return }
        let before = limit.rlim_cur
        limit.rlim_cur = min(rlim_t(OPEN_MAX), limit.rlim_max)
        if setrlimit(RLIMIT_NOFILE, &limit) != 0 {
            limit.rlim_cur = min(4096, limit.rlim_max)
            _ = setrlimit(RLIMIT_NOFILE, &limit)
        }
        _ = getrlimit(RLIMIT_NOFILE, &limit)
        ptLog(.info, "File descriptor limit: \(before) → \(limit.rlim_cur)")
    }
}
