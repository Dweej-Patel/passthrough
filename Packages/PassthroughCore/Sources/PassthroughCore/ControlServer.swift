import Foundation
import Network
import CryptoKit

/// Facts about the phone the Mac likes to display.
public struct DeviceStatus: Sendable, Equatable {
    public var deviceName: String
    public var radio: String?
    public var carrier: String?
    public var battery: Double?
    public var hosting: String
    /// Whether the network the phone sends Mac traffic out on routes IPv6; nil when unknown.
    public var ipv6: Bool?
    /// An iPad: the iPhone it gets its internet from (Internet through iPhone), if paired.
    public var internetFrom: String?
    public init(deviceName: String, radio: String? = nil, carrier: String? = nil, battery: Double? = nil, hosting: String, ipv6: Bool? = nil,
                internetFrom: String? = nil) {
        self.deviceName = deviceName; self.radio = radio; self.carrier = carrier; self.battery = battery; self.hosting = hosting; self.ipv6 = ipv6
        self.internetFrom = internetFrom
    }
}

/// A connected Mac as seen by the phone.
public struct ConnectedMac: Identifiable, Sendable, Equatable, Codable {
    public let id: String
    public let name: String
    public let since: Date
    /// Over the wireless link rather than the cable; nil when the Mac didn't say.
    public let wireless: Bool?
    /// A Mac or an iPad; nil for a Mac.
    public let kind: ClientKind?
    /// What kind of computer it said it is (`PairedClient.hostKind`); nil for a Mac that never said.
    public let hostKind: String?
    public init(id: String, name: String, since: Date, wireless: Bool? = nil, kind: ClientKind? = nil, hostKind: String? = nil) {
        self.id = id; self.name = name; self.since = since; self.wireless = wireless; self.kind = kind; self.hostKind = hostKind
    }
}

/// Newline-delimited JSON control channel: pairing, heartbeat, live status.
/// Anything on the phone can connect to its loopback port (and over adb, so
/// can anything on the Mac), so a connection is a stranger until the Mac
/// proves its pairing (`auth`) or pairs with the code shown. Only then is it
/// sent the phone's name and status, or allowed to change anything.
public final class ControlServer: @unchecked Sendable {
    public let port: UInt16
    private let registry: PairingRegistry

    /// A Mac or an iPad, as paired.
    func clientKind(_ id: String) -> ClientKind? { registry.clients.first { $0.id == id }?.kind }
    /// What kind of computer it said it is, as recorded.
    func hostKind(_ id: String) -> String? { registry.clients.first { $0.id == id }?.hostKind }
    private let counter: ByteCounter
    private let statusProvider: @Sendable () -> DeviceStatus
    private let socksPort: UInt16
    /// Listed in every `welcome` (`PassthroughProtocol.Offer`).
    private let offers: [String]
    /// Where a computer that says it holds a different pairing is noted for the app to show (`PairingTrouble`).
    private let trouble: PairingTrouble?
    fileprivate let queue = DispatchQueue(label: "\(PassthroughProtocol.identifier).control")
    private var listeners: [NWListener] = []
    /// A listener lost the port (or never got it): said once, and again when it's back.
    private var portLost = false
    /// Not listening for now (`setListening`): the port is left to another app.
    private var paused = false
    /// Counts starts, stops and pauses, so a retry scheduled before one is dropped.
    private var listening = 0
    /// How long before a listener that lost the port is tried again. Shorter in tests.
    private let listenerRetry: TimeInterval
    private var peers: [ObjectIdentifier: Peer] = [:]
    public private(set) var isRunning = false
    public var onClientsChanged: (@Sendable ([ConnectedMac]) -> Void)?
    /// How long a connection may go without proving a pairing, and an
    /// authenticated Mac on the cable without a word. Shorter in tests.
    private let unauthenticatedTimeout: TimeInterval
    private let cableSilenceLimit: TimeInterval

    public init(port: UInt16 = PassthroughProtocol.defaultControlPort,
                socksPort: UInt16,
                offers: [String] = PassthroughProtocol.Offer.full,
                trouble: PairingTrouble? = nil,
                registry: PairingRegistry,
                counter: ByteCounter,
                unauthenticatedTimeout: TimeInterval = PassthroughProtocol.unauthenticatedTimeout,
                listenerRetry: TimeInterval = 2,
                cableSilenceLimit: TimeInterval = PassthroughProtocol.cableSilenceLimit,
                statusProvider: @escaping @Sendable () -> DeviceStatus) {
        self.port = port
        self.socksPort = socksPort
        self.offers = offers
        self.trouble = trouble
        self.registry = registry
        self.counter = counter
        self.unauthenticatedTimeout = unauthenticatedTimeout
        self.listenerRetry = listenerRetry
        self.cableSilenceLimit = cableSilenceLimit
        self.statusProvider = statusProvider
    }

    private static let hosts = [NWEndpoint.Host.ipv4(.loopback), .ipv6(.loopback)]

    public func start() throws {
        try queue.sync {
            guard !isRunning else { return }
            var lastError: Error?
            for host in Self.hosts {
                do { listeners.append(try makeListener(host: host)) } catch { lastError = error }
            }
            if listeners.isEmpty, let lastError { throw lastError }
            isRunning = true
            ptLog(.info, "Control channel listening on port \(port)")
        }
    }

    public func stop() {
        queue.sync {
            guard isRunning else { return }
            isRunning = false
            listeners.forEach { $0.cancel() }
            listeners = []
            portLost = false
            paused = false
            listening += 1
            peers.values.forEach { $0.cancel() }
            peers.removeAll()
            onClientsChanged?([])
        }
    }

    /// Whether new connections are taken. Off while an app that serves only
    /// when open is in the background: iOS keeps a suspended app's port, and
    /// Passthrough and Passthrough Remote use the same one, so the app in front
    /// could not take it. Computers already connected stay connected.
    public func setListening(_ on: Bool) {
        queue.sync {
            guard isRunning, paused == on else { return }
            paused = !on
            listening += 1
            if on {
                for host in Self.hosts {
                    do { listeners.append(try makeListener(host: host)) } catch { relisten(host: host) }
                }
            } else {
                let old = listeners
                listeners = []
                old.forEach { $0.cancel() }
                portLost = false
            }
        }
    }

    /// Tells every authenticated client this phone is being turned off on
    /// purpose, before it stops (so an iPad can say so at once rather than
    /// wait out the link's hold for a resume).
    public func sayGoodbye() {
        queue.sync {
            for peer in peers.values where peer.mac != nil { peer.send(ControlEnvelope(t: ControlEnvelope.goodbye)) }
        }
    }

    public var connectedMacs: [ConnectedMac] {
        queue.sync { authenticatedMacs() }
    }

    private func authenticatedMacs() -> [ConnectedMac] {
        peers.values.compactMap { $0.mac }.sorted { $0.since < $1.since }
    }

    private func makeListener(host: NWEndpoint.Host) throws -> NWListener {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.acceptLocalOnly = true
        params.requiredLocalEndpoint = .hostPort(host: host, port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            guard self.peers.count < 8 else { connection.cancel(); return }   // a handful of Macs, not a flood
            let peer = Peer(server: self, connection: connection)
            self.peers[ObjectIdentifier(peer)] = peer
            peer.start(on: self.queue)
        }
        // The port can be lost without a word: another app on the device has it
        // (Passthrough and Passthrough Remote use the same one, and on an iPad
        // both serve from the app), or iOS took the socket while this app was
        // suspended. Such a listener is replaced until the port is this app's.
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener, self.isRunning, self.listeners.contains(where: { $0 === listener }) else { return }
            switch state {
            case .failed(let error): self.lost(listener, host: host, error: error)
            case .ready:
                if self.portLost {
                    self.portLost = false
                    ptLog(.info, "Control channel has port \(self.port) again")
                }
            default: break
            }
        }
        listener.start(queue: queue)
        return listener
    }

    /// On `queue`. Drops a listener that failed and tries the same address again shortly.
    private func lost(_ listener: NWListener, host: NWEndpoint.Host, error: NWError) {
        listeners.removeAll { $0 === listener }
        listener.cancel()
        if !portLost {
            portLost = true
            ptLog(.warning, "Control channel can't listen on port \(port) (\(error)): if another Passthrough app is open on this device, close it. Trying again until it's free")
        }
        relisten(host: host)
    }

    private func relisten(host: NWEndpoint.Host) {
        let round = listening
        queue.asyncAfter(deadline: .now() + listenerRetry) { [weak self] in
            guard let self, self.isRunning, !self.paused, self.listening == round else { return }
            do { self.listeners.append(try self.makeListener(host: host)) } catch { self.relisten(host: host) }
        }
    }

    fileprivate func remove(_ peer: Peer) {
        peers[ObjectIdentifier(peer)] = nil
        onClientsChanged?(authenticatedMacs())
    }

    fileprivate func pairingTaken(_ clientID: String) { trouble?.clear(clientID) }

    fileprivate func clientsChanged() {
        onClientsChanged?(authenticatedMacs())
    }

    // MARK: Message handling

    fileprivate func handle(_ message: ControlEnvelope, from peer: Peer) -> [ControlEnvelope] {
        switch message.t {
        case ControlEnvelope.hello:
            guard peer.hello == nil else { return [] }
            let version = message.protocolVersion ?? 0
            // A newer computer is let in: it talks this phone's version, or
            // refuses it by its own minimum and says which side to update.
            guard version >= PassthroughProtocol.oldestVersion else {
                ptLog(.warning, "A computer with an older Passthrough tried to connect: update Passthrough on it")
                // Our version tells the Mac which side to update.
                var e = Self.error(.unsupportedVersion)
                e.protocolVersion = PassthroughProtocol.version
                peer.reject()
                return [e]
            }
            guard let id = message.clientID, !id.isEmpty, id.utf8.count <= 64,
                  let macNonce = ControlAuth.decodeNonce(message.nonce) else {
                peer.reject()
                return [Self.error(.notAuthenticated)]
            }
            peer.via = message.via
            let phoneNonce = ControlAuth.nonce()
            // The kind is held until the connection proves its pairing, and only then recorded.
            peer.hello = Hello(clientID: id, name: String((message.name ?? "Computer").prefix(64)), macNonce: macNonce, phoneNonce: phoneNonce,
                               hostKind: Hosts.isRecordable(message.hostKind) ? message.hostKind : nil)
            var reply = welcome()
            reply.nonce = phoneNonce.base64EncodedString()
            // Proving first gives nothing away: the proof is bound to the
            // Mac's fresh nonce and only says something to whoever holds K.
            if let key = registry.pairingKey(clientID: id) {
                reply.paired = true
                peer.provedPairing = true
                reply.proof = ControlAuth.phoneProof(key: key, clientID: id, macNonce: macNonce, phoneNonce: phoneNonce).base64EncodedString()
            } else {
                reply.paired = false
            }
            return [reply]
        case ControlEnvelope.auth:
            guard peer.mac == nil else { return [] }
            guard let hello = peer.hello, let key = registry.pairingKey(clientID: hello.clientID),
                  ControlAuth.isValidMacProof(message.proof, key: key, clientID: hello.clientID, macNonce: hello.macNonce, phoneNonce: hello.phoneNonce) else {
                ptLog(.warning, "A computer could not prove its pairing; closing its control connection")
                peer.reject()
                return [Self.error(.notAuthenticated)]
            }
            registry.touch(clientID: hello.clientID)
            registry.noteHostKind(clientID: hello.clientID, kind: hello.hostKind)
            peer.authenticate(id: hello.clientID, name: hello.name)
            // The phone's status goes only to a proven Mac: the first now, not at the next tick.
            return [statusMessage()]
        case ControlEnvelope.pair:
            // After hello, which checked the version and named the Mac being paired.
            guard let hello = peer.hello else { return [Self.error(.notAuthenticated)] }
            guard let code = message.code, message.clientID.map({ $0 == hello.clientID }) ?? true else { return [Self.error(.badCode)] }
            switch registry.pair(code: code, clientID: hello.clientID, name: hello.name) {
            case .success(let token):
                registry.noteHostKind(clientID: hello.clientID, kind: hello.hostKind)
                peer.authenticate(id: hello.clientID, name: hello.name)
                var reply = ControlEnvelope(t: ControlEnvelope.paired)
                reply.token = token
                reply.deviceName = statusProvider().deviceName
                reply.socksPort = Int(socksPort)
                return [reply, statusMessage()]
            case .failure(.badCode):
                // A few wrong codes per connection, then it is closed: a guesser
                // must keep reconnecting, and every guess still counts against
                // the code itself (`PairingRegistry.pair`), so opening many
                // connections buys nothing.
                peer.wrongCodes += 1
                guard peer.wrongCodes >= PassthroughProtocol.pairingMaxWrongCodesPerConnection else { return [Self.error(.badCode)] }
                ptLog(.warning, "Closing a control connection after \(peer.wrongCodes) wrong pairing codes")
                peer.reject()
                return [Self.error(.locked)]
            case .failure(let failure):
                return [Self.error(failure)]
            }
        case ControlEnvelope.link:
            // Only a Mac that already proved its pairing may link, and only a
            // phone that shares its internet has a link to give (Passthrough
            // Remote keeps no link key; an older Mac that asks gets no answer).
            guard offers.contains(PassthroughProtocol.Offer.internet) else { return [] }
            guard let mac = peer.mac, let cert = message.certSHA256, cert.count == 64,
                  let key = message.linkKey.flatMap({ Data(base64Encoded: $0) }), key.count == 32 else { return [] }
            // No reply if the key could not be stored: the Mac stays unlinked
            // and offers the link again next time.
            guard registry.link(clientID: mac.id, certificateSHA256: cert, linkKey: key) else {
                ptLog(.error, "Could not link \(mac.name) for the wireless link")
                return []
            }
            var reply = ControlEnvelope(t: ControlEnvelope.linked)
            reply.phoneID = registry.phoneID
            ptLog(.info, "Linked \(mac.name) for the wireless link")
            return [reply]
        case ControlEnvelope.shellGrant:
            // Only a Mac that already proved its pairing may be granted a shell.
            guard let mac = peer.mac, let cert = message.certSHA256, cert.utf8.count == 64,
                  cert.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x41...0x46).contains($0) || (0x61...0x66).contains($0) }),
                  let key = message.shellKey.flatMap({ Data(base64Encoded: $0) }), key.count == 32,
                  let port = message.shellPort.flatMap({ UInt16(exactly: $0) }), port > 0 else { return [] }
            // The iroh details are all or nothing; bad ones never cost the LAN grant.
            var iroh = (id: message.irohID, relay: message.irohRelay, token: message.relayToken)
            if !IrohInfo.areValid(id: iroh.id, relay: iroh.relay, token: iroh.token) {
                if iroh.id != nil || iroh.relay != nil || iroh.token != nil { ptLog(.info, "shell: ignoring invalid iroh info in grant") }
                iroh = (nil, nil, nil)
            }
            let grant = ShellGrant(certSHA256: cert.lowercased(), port: port, addresses: Array((message.addresses ?? []).prefix(IrohInfo.maxAddresses)),
                                   macName: String((message.macName ?? mac.name).prefix(64)),
                                   irohID: iroh.id, irohRelay: iroh.relay,
                                   hostKind: Hosts.isRecordable(message.hostKind) ? message.hostKind : nil)
            // The key is only ever kept sealed to the app's key. Before the app has made
            // one, no answer: the Mac keeps the key unrecorded and grants again later
            // (with backoff, and on every new cable connection).
            guard registry.shellSealingKey != nil else {
                ptLog(.info, "shell: open Passthrough once to set up Remote shell with \(mac.name)")
                return []
            }
            guard registry.grantShell(clientID: mac.id, grant: grant, shellKey: key, relayToken: iroh.token) else {
                ptLog(.error, "Could not store the shell key from \(mac.name)")
                return []
            }
            var reply = ControlEnvelope(t: ControlEnvelope.shellGranted)
            reply.phoneID = registry.phoneID
            // Echo the grant's name so the Mac records the key this answer is for.
            reply.grantID = message.grantID.flatMap { $0.isEmpty || $0.utf8.count > ControlEnvelope.maxGrantIDLength ? nil : $0 }
            registry.noteHostKind(clientID: mac.id, kind: grant.hostKind)
            ptLog(.info, "Granted \(mac.name) a shell")
            return [reply]
        case ControlEnvelope.ping:
            return [ControlEnvelope(t: ControlEnvelope.pong)]
        case ControlEnvelope.error:
            // The computer says it holds a different pairing for this device than
            // the one this phone just proved (`pairingReplaced`): noted for the app
            // to show. A connection that just ended is never noted. The computer
            // can't prove it (it holds another key), so anything that knows a
            // paired computer's ID can say this: it is only ever a note, changes
            // nothing about the pairing, and is taken once, after which the
            // connection is done. An iPad says its own on its side.
            if message.reason == ControlEnvelope.pairingReplaced, peer.provedPairing, peer.mac == nil, let hello = peer.hello,
               let known = registry.clients.first(where: { $0.id == hello.clientID }) {
                peer.reject()
                guard !known.isIPad else { return [] }
                ptLog(.warning, "\(known.name) says it holds a different pairing for this device: forget it on both sides and pair again")
                trouble?.note(hello.clientID)
            }
            return []
        default:
            return []
        }
    }

    private static func error(_ failure: PairingFailure) -> ControlEnvelope {
        var e = ControlEnvelope(t: ControlEnvelope.error)
        e.reason = failure.rawValue
        return e
    }

    /// Why `peer` should be closed now, if it should: it was rejected, has
    /// not proved a pairing in time, or (authenticated) has gone silent.
    fileprivate func closeReason(for peer: Peer, now: Date = Date()) -> String? {
        if peer.isRejected { return "was refused" }
        if peer.mac == nil {
            var deadline = peer.openedAt.addingTimeInterval(unauthenticatedTimeout)
            // A Mac waiting for its user to type the code shown may wait as long as the code lasts.
            if peer.hello != nil, let code = registry.activeCode { deadline = max(deadline, code.expiry) }
            return now > deadline ? "did not prove a pairing in time" : nil
        }
        // Over the air the Mac's pings stop while the link waits to resume.
        let limit = peer.via == "wireless" ? Mux.suspendTimeout + 30 : cableSilenceLimit
        return now.timeIntervalSince(peer.lastHeard) > limit ? "stopped answering" : nil
    }

    /// Only what the handshake needs: whoever asks may be a stranger, so the
    /// phone's name and status wait until the Mac has proved its pairing (the
    /// `status` answering `auth`) or paired with the code (`paired`). The Mac
    /// already knows the kind of phone from the cable, which is all its
    /// pairing prompt needs. `offers` says what kind of app this is (whether
    /// it shares its internet), which the Mac needs before it routes.
    private func welcome() -> ControlEnvelope {
        var reply = ControlEnvelope(t: ControlEnvelope.welcome)
        reply.protocolVersion = PassthroughProtocol.version
        reply.offers = offers
        return reply
    }

    fileprivate func statusMessage() -> ControlEnvelope {
        let status = statusProvider()
        let snap = counter.snapshot()
        var m = ControlEnvelope(t: ControlEnvelope.status)
        m.deviceName = status.deviceName
        m.radio = status.radio
        m.carrier = status.carrier
        m.battery = status.battery
        m.hosting = status.hosting
        m.ipv6 = status.ipv6
        m.internetFrom = status.internetFrom
        m.activeConnections = snap.active
        m.rxBytes = snap.rx
        m.txBytes = snap.tx
        m.timestamp = Date().timeIntervalSince1970
        return m
    }
}

/// What a Mac's hello said, and the nonce this connection's proofs use.
private struct Hello {
    let clientID: String
    let name: String
    let macNonce: Data
    let phoneNonce: Data
    /// `hostKind`, if it named one this build knows; recorded only once the pairing is proved.
    let hostKind: String?
}

private final class Peer: @unchecked Sendable {
    private let server: ControlServer
    private let channel: ControlConnection
    private var timer: DispatchSourceTimer?
    private var cancelled = false
    /// Set once the Mac proved its pairing, or paired with the code.
    private(set) var mac: ConnectedMac?

    func send(_ message: ControlEnvelope) { channel.send(message) }
    var hello: Hello?
    let openedAt = Date()
    private(set) var lastHeard = Date()
    /// Answered with an error: nothing it sends counts any more, and the next tick closes it.
    private(set) var isRejected = false
    /// Wrong pairing codes sent on this connection.
    var wrongCodes = 0
    /// The welcome carried this phone's proof of the pairing.
    var provedPairing = false
    /// What the Mac's hello said carries this connection ("usb" or "wireless").
    var via: String?

    init(server: ControlServer, connection: NWConnection) {
        self.server = server
        self.channel = ControlConnection(connection, queue: server.queue)
    }

    func start(on queue: DispatchQueue) {
        channel.onMessage = { [weak self] message in
            guard let self, !self.isRejected else { return }
            self.lastHeard = Date()
            self.channel.send(self.server.handle(message, from: self))
        }
        channel.onClose = { [weak self] _ in self?.cancel() }
        channel.start(queue: queue)
        // Every second: close it if it should go, else status once authenticated.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if let reason = self.server.closeReason(for: self) {
                ptLog(.info, "Closing a control connection that \(reason)")
                self.cancel()
                return
            }
            guard self.mac != nil else { return }
            self.channel.send(self.server.statusMessage())
        }
        timer.resume()
        self.timer = timer
    }

    func authenticate(id: String, name: String) {
        if mac == nil {
            mac = ConnectedMac(id: id, name: name, since: Date(), wireless: via.map { $0 == "wireless" },
                               kind: server.clientKind(id), hostKind: server.hostKind(id))
            ptLog(.info, "\(name) connected")
            server.pairingTaken(id)
            server.clientsChanged()
        }
    }

    /// Closed at the next tick rather than now, so the error just sent gets out first.
    func reject() { isRejected = true }

    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        timer?.cancel()
        channel.cancel()
        if let mac { ptLog(.info, "\(mac.name) disconnected") }
        server.remove(self)
    }
}
