import Foundation
import Network

/// What a phone keeps for each Mac that granted it the remote shell (over the
/// cable, in `shellGrant`).
public struct ShellCredential: Codable, Equatable, Sendable {
    public var macID: String
    public var macName: String
    /// SHA-256 of the Mac's certificate: the only one this phone accepts.
    public var certSHA256: String
    public var shellKey: Data
    public var phoneID: String
    public var port: UInt16
    /// Where to dial the Mac, in order (`ShellAddressPolicy.advertisable`).
    public var addresses: [String]
    /// The Mac's iroh endpoint id and home relay, for dialing it from anywhere.
    public var irohID: String?
    public var irohRelay: String?
    /// The relay's token, when the Mac's relay needs one. Never logged.
    public var relayToken: String?
    /// What kind of computer granted it (`HostInfo.kindMac`, `kindWindows`); nil: a Mac that never said.
    public var hostKind: String?

    public init(macID: String, macName: String, certSHA256: String, shellKey: Data, phoneID: String, port: UInt16, addresses: [String],
                irohID: String? = nil, irohRelay: String? = nil, relayToken: String? = nil, hostKind: String? = nil) {
        self.macID = macID; self.macName = macName; self.certSHA256 = certSHA256; self.shellKey = shellKey
        self.phoneID = phoneID; self.port = port; self.addresses = addresses
        self.irohID = irohID; self.irohRelay = irohRelay; self.relayToken = relayToken; self.hostKind = hostKind
    }
}

extension ShellCredential {
    /// What proves it is this computer and no other: its certificate and its iroh id. A login saved for a computer
    /// is kept with this and used only while the credential still says the same, so a host that later claims the
    /// same id with its own keys is never sent it.
    public var loginPin: String { certSHA256.lowercased() + "/" + (irohID ?? "") }
}

/// Printing a credential never shows its secrets: the shell key is left out
/// and the relay token only said to be there.
extension ShellCredential: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "ShellCredential(macID: \(macID), macName: \(macName), phoneID: \(phoneID), port: \(port), addresses: \(addresses), "
            + "irohID: \(irohID ?? "none"), irohRelay: \(irohRelay ?? "none"), relayToken: \(relayToken == nil ? "none" : "<redacted>"), "
            + "hostKind: \(hostKind ?? "none"))"
    }

    public var debugDescription: String { description }
}

extension ShellCredential: CustomReflectable {
    /// `dump` and debuggers see the same redacted fields.
    public var customMirror: Mirror {
        Mirror(self, children: ["macID": macID, "macName": macName, "phoneID": phoneID, "port": port, "addresses": addresses,
                                "irohID": irohID as Any, "irohRelay": irohRelay as Any,
                                "relayToken": relayToken == nil ? "none" : "<redacted>", "hostKind": hostKind as Any], displayStyle: .struct)
    }
}

/// Which ways a phone may dial its Mac's shell (a per-device setting).
public enum ShellConnectMode: String, CaseIterable, Sendable {
    /// Local network and Tailscale addresses, then iroh (from anywhere).
    case automatic
    /// Local network and Tailscale addresses only.
    case localOnly
}

/// How the connection that reached `ready` is carried.
public enum ShellPath: String, Sendable {
    /// TLS over TCP: the local network, Tailscale or a typed address.
    case local
    /// iroh, straight to the Mac (LAN or a hole-punched path).
    case direct
    /// iroh, through a relay.
    case relay
    /// iroh, path not known yet.
    case unknown
}

/// Dials the Mac over iroh for `ShellClient`, keeping PassthroughCore free of
/// iroh itself (the app injects IrohTransport's `IrohShellDialer`).
public protocol ShellIrohDialing: AnyObject, Sendable {
    /// Connects to the Mac's endpoint `irohID` (through `relayURL`, a custom
    /// relay that may need `relayToken`, or the default relays when nil;
    /// `addresses` are known direct "ip:port" sockets) and opens the shell's
    /// stream. Nothing is written yet.
    func connect(irohID: String, relayURL: String?, relayToken: String?, addresses: [String]) async throws -> any ByteStream
    /// How a stream `connect` returned is carried right now.
    func path(of stream: any ByteStream) -> ShellPath
    /// For the log: every path the stream's connection has (the selected one
    /// marked), this side's own direct addresses and its hole-punch counters.
    func pathReport(of stream: any ByteStream) -> String?
    /// Ends every dial in progress and closes the endpoint and its streams.
    /// A later `connect` starts afresh.
    func shutdown()
}

public extension ShellIrohDialing {
    func pathReport(of stream: any ByteStream) -> String? { nil }
}

/// The phone's side of the remote shell (protocol/README.md, "Remote shell"):
/// dials the Mac over TLS pinned to its certificate and, from anywhere, over
/// iroh to its endpoint id; proves the shell key, then talks to one attached
/// session at a time.
public final class ShellClient: @unchecked Sendable {
    /// One way to dial the Mac.
    public enum Candidate: Equatable, Sendable {
        /// TLS to a Bonjour result or address.
        case tcp(NWEndpoint)
        /// iroh to the Mac's endpoint id.
        case iroh
    }

    public enum Event: Sendable {
        /// Authorized; commands are accepted. `path`: how, as known now.
        case ready(path: ShellPath)
        /// The Mac's current iroh details and addresses (sent after `ready`),
        /// for the phone to keep with its grant.
        case macInfo(ShellEnvelope)
        /// How the Mac is doing (after `ready`, and whenever it changes).
        case macState(MacState)
        /// What the host says it is (after `macInfo`, and whenever it changes), cleaned (`HostInfo.cleaned`).
        case host(HostInfo)
        /// The host is about to go away; `reason` is a `GoingAwayReason` raw value, or one this side doesn't know.
        case goingAway(reason: String)
        /// Whether the Mac will send this phone notices (the answer to `setPush`).
        case pushState(Bool)
        /// The answer to `requestEvents`: what happened since then, oldest first, and the battery meanwhile.
        case events(since: Double, [MacEvent], battery: [BatterySample])
        case sessions([ShellSessionInfo])
        /// A session this client opened; it is attached to it.
        case opened(String)
        /// A session this client opened after all, though an `attach` made
        /// before the Mac answered took its place: it runs detached.
        case openedDetached(String)
        /// The Mac refused an `open` this client made: no `opened` comes for it.
        case openFailed(ShellError)
        case output(session: String, Data)
        /// The replay after an `attach` begins: output since the request and
        /// before this is not part of it (the replay holds it already).
        case replaying(session: String)
        /// The replay after an `attach` is complete; later output is live.
        case attached(session: String)
        case ended(session: String, exitStatus: Int32)
        /// Another connection took the session over.
        case detached(session: String)
        case history([ShellHistoryEntry])
        /// `ref`: the one the request carried (`requestTranscript`), so a
        /// phone can tell two requests for the same session apart; nil from a
        /// host that doesn't echo it.
        case transcript(session: String, Data, done: Bool, ref: Int?)
        /// The recorded terminal took this size here: the `transcript` data that
        /// follows was drawn for it. Comes first, then wherever the size changed.
        case transcriptResize(session: String, cols: Int, rows: Int, ref: Int?)
        /// The Mac refused something; after `.notAuthorized` the connection closes.
        /// `session` is the one the refused request named, if it named one.
        case failed(ShellError, session: String?)
        /// The connection is gone (nil: `disconnect()` was called). Sent once per `connect`.
        case disconnected(Error?)
        /// The Mac answered `requestScreen`: the stream is now Screen
        /// Sharing's (or with `video`, `ScreenVideoWire`'s), starting with
        /// `initialBytes`. The client lets go of it
        /// and sends nothing more (not even `disconnected`); over iroh the
        /// stream lasts until the dialer passed to `init` is shut down.
        case screen(any ByteStream, initialBytes: Data)
        /// The answer to `grantScreen`: the viewer's id and key on this Mac.
        case screenGranted(viewerID: String, key: Data)
        /// The answer to `giveScreenPass`: this Mac kept the pass.
        case screenPassSaved
        /// The answer to `revokeScreen`: the pass is gone.
        case screenRevoked
        /// The host answered `requestRDP` with `rdpReady`: the stream now carries Remote
        /// Desktop's bytes, starting with `initialBytes`, from a server whose leaf certificate
        /// must hash to `certSHA256` (64 lowercase hex). Handed over as `.screen` is.
        case rdp(any ByteStream, initialBytes: Data, certSHA256: String)
        /// The host answered `requestClipSync` with `clipSyncReady`: the stream now carries
        /// `ClipSyncWire`'s messages, starting with `initialBytes`. Handed over as `.screen` is.
        case clipSync(any ByteStream, initialBytes: Data)
        /// The host refused `requestClipSync`. The connection stays a shell connection.
        case clipSyncRefused(ShellError)
        /// The host refused `requestRDP`: `detail` says why for `rdpUnavailable`, `retryAfter`
        /// (seconds) when to try again for `tryLater`. The connection stays a shell connection.
        case rdpRefused(ShellError, detail: String?, retryAfter: Int?)
        /// A view of this host's screen on another of this device's connections ended on
        /// purpose (`ShellEnvelope.screenEnded`'s `reason`: `switched_off`, `stopped`, `taken`).
        case screenEnded(reason: String)
        /// The answer to `grantComputer`: the computer's id and key on this host, the scopes it got,
        /// and those waiting for the owner there.
        case computerGranted(id: String, key: Data, scopes: [String], pending: [String])
        /// The answer to `giveComputerPass`: this computer kept the access.
        case computerPassSaved
        /// The answer to `revokeComputer`: the computer's access is gone.
        case computerRevoked
        /// `computerList`: the computers this device gave access to the host, cleaned (`ComputerAccess.cleaned`).
        case computerList([ComputerAccess])
        /// The answer to `upload`: where the host saved the file, or why it didn't
        /// (a `ShellUpload` reason; `failed` when the connection ended, or the
        /// host went `ShellUpload.stall` without taking more of it).
        case uploaded(id: String, path: String?, reason: String?)
    }

    public enum ConnectError: Error, Sendable {
        case noAddress
        case timedOut
        case protocolViolation
        /// A ready connection went silent: nothing from the Mac within `Liveness`'s limits.
        case stoppedAnswering
    }

    /// How a ready connection that died without closing (the cable pulled
    /// while the shell used its network, Wi-Fi gone, the Mac asleep) is
    /// told from a quiet one. The phone pings the Mac whenever it has heard
    /// nothing for `interval`, and gives the connection up once it has heard
    /// nothing for `silence`. When the system says the connection's path
    /// failed (its interface went away), anything from the Mac must arrive
    /// within `probe` of a ping instead.
    public struct Liveness: Sendable {
        public var interval: TimeInterval
        public var silence: TimeInterval
        public var probe: TimeInterval

        public init(interval: TimeInterval = 5, silence: TimeInterval = 15, probe: TimeInterval = 2) {
            self.interval = interval; self.silence = silence; self.probe = probe
        }
    }

    /// How long one address gets to answer and authorize before it is given up.
    static let attemptTimeout: TimeInterval = 4
    /// The same for iroh, which may first have to reach a relay and punch a hole.
    static let irohAttemptTimeout: TimeInterval = 10
    /// How long the relay the Mac last named has to itself before the other
    /// public relays are tried too (`IrohInfo.relayCandidates`).
    static let irohOtherRelaysDelay: TimeInterval = 1.5
    /// Each further address is dialled this long after the previous one (or
    /// at once if that one failed), so an address that never answers does
    /// not hold up one that does: the first to authorize wins.
    static let stagger: TimeInterval = 0.25
    /// iroh starts this long after the first address, so a local or Tailscale
    /// path that answers quickly is preferred; at once when there are none.
    static let irohDelay: TimeInterval = 0.75

    /// One candidate being dialled, or the connection that won.
    private final class Attempt {
        let isIroh: Bool
        /// Nil while an iroh dial is still connecting.
        var stream: (any ByteStream)?
        var dial: Task<Void, Never>?
        var lines = LineBuffer(limit: RemoteShell.lineLimit)
        var challenged = false
        init(isIroh: Bool, stream: (any ByteStream)?) { self.isIroh = isIroh; self.stream = stream }
    }

    private let credential: ShellCredential
    private let iroh: (any ShellIrohDialing)?
    /// Signs the proof when `credential.phoneID` is a computer's (`ComputerProof`).
    private let identity: (any ComputerIdentitySigning)?
    private let mode: ShellConnectMode
    private let liveness: Liveness
    private let callbackQueue: DispatchQueue
    private let onEvent: (Event) -> Void
    /// All state below lives on this queue.
    private let work = DispatchQueue(label: "\(PassthroughProtocol.identifier).shell-client")
    /// Attempts still dialling, and once `ready` only the one that won.
    private var attempts: [Int: Attempt] = [:]
    private var winner: Int?
    /// Candidates not dialled yet, with their place in the schedule.
    private var candidates: [(candidate: Candidate, delay: TimeInterval)] = []
    /// Bumped by every dial, retiring the timer that would have started the next one.
    private var dialToken = 0
    private var nextAttempt = 0
    /// Bumped by every `connect` and `teardown`, retiring scheduled dials.
    private var generation = 0
    /// Why the last failed attempt failed: reported if none succeeds.
    private var lastError: Error = ConnectError.noAddress
    private var ready = false
    private var active = false
    /// Commands made before `ready`, sent once it arrives.
    private var queued: [ShellEnvelope] = []
    /// The session `input` goes to.
    private var current: String?
    #if DEBUG
    /// For tests: called on `work` with each line's `t` once it's handled.
    let lineHandled = Locked<(@Sendable (String) -> Void)?>(nil)
    #endif
    /// Sessions that ended or were taken over while an `open` was unanswered:
    /// if one is that open's, its `opened` leaves nothing `current` (the Mac
    /// attached it, then lost it).
    private var goneSessions: Set<String> = []
    /// Numbers `open`s (the Mac echoes the number in the answer). An `attach`
    /// overtakes every open numbered up to `overtakenThrough`: the Mac
    /// attaches it after the sessions they make. `answeredThrough` is the
    /// last whose answer the app has been given. Set by the app's own calls
    /// and as answers are delivered, so under `opensLock`, not on `work`.
    private let opensLock = NSLock()
    private var lastOpenRef = 0
    /// `transcript` refs count down from -1, so they never meet an `open`'s
    /// (which count up from 1): an `error` with a negative ref refuses a transcript.
    private var lastTranscriptRef = 0
    private var overtakenThrough = 0
    private var answeredThrough = 0
    /// `requestScreen` was called: lines are read only up to `screenReady`.
    private var screenRequested = false
    /// `requestRDP` was called and not yet answered: an `error` now is its refusal.
    private var rdpRequested = false
    /// `requestClipSync` was called and not yet answered: an `error` now is its refusal.
    private var clipRequested = false
    /// An upload not yet answered `uploaded`: its bytes, how many have gone,
    /// and when the host last said it took some (`uploadReady`).
    private struct OutgoingUpload {
        let data: Data
        var sent = 0
        var started = false
        var heard = DispatchTime.now()
    }

    /// Uploads asked for (`upload`) and not yet answered. On `work`.
    private var uploadsWaiting: [String: OutgoingUpload] = [:]
    /// When the winner last delivered anything.
    private var lastHeard = DispatchTime.now()
    /// A ping is out because the winner's path failed; cleared by anything heard.
    private var probing = false
    /// Bumped per probe, so an answered probe's timer can't end a later one early.
    private var probeToken = 0

    /// `iroh` dials the Mac from anywhere (nil: TLS only); `mode` is the
    /// phone's "Connect using" setting. `identity` is this computer's, for a
    /// credential a phone handed it (a `computer.` id): every proof is also
    /// signed with it, and without it nothing is sent.
    public init(credential: ShellCredential, queue: DispatchQueue = .main, iroh: (any ShellIrohDialing)? = nil,
                mode: ShellConnectMode = .automatic, liveness: Liveness = Liveness(),
                identity: (any ComputerIdentitySigning)? = nil, onEvent: @escaping (Event) -> Void) {
        self.credential = credential
        self.iroh = iroh
        self.identity = identity
        self.mode = mode
        self.liveness = liveness
        self.callbackQueue = queue
        self.onEvent = onEvent
    }

    /// Where to dial: the Bonjour result first, then each granted address.
    public static func candidates(for credential: ShellCredential, discovered: NWEndpoint?) -> [NWEndpoint] {
        let addresses: [NWEndpoint] = NWEndpoint.Port(rawValue: credential.port).map { port in
            credential.addresses.map { .hostPort(host: NWEndpoint.Host($0), port: port) }
        } ?? []
        return (discovered.map { [$0] } ?? []) + addresses
    }

    /// When to dial each candidate, in seconds after the first: the TLS
    /// candidates `stagger` apart, and iroh (in `.automatic` mode, for a Mac
    /// that gave its endpoint id) `irohDelay` after the first of them, or at
    /// once when there are none. Sorted; TLS first on a tie.
    public static func schedule(for credential: ShellCredential, discovered: NWEndpoint?,
                                mode: ShellConnectMode) -> [(candidate: Candidate, delay: TimeInterval)] {
        var plan = candidates(for: credential, discovered: discovered).enumerated().map { i, endpoint in
            (candidate: Candidate.tcp(endpoint), delay: Double(i) * stagger)
        }
        guard mode == .automatic, let id = credential.irohID, IrohInfo.isValidID(id) else { return plan }
        let delay = plan.isEmpty ? 0 : irohDelay
        let at = plan.firstIndex { $0.delay > delay } ?? plan.endIndex
        plan.insert((.iroh, delay), at: at)
        return plan
    }

    /// Dials the candidates on their schedule until one authorizes; the
    /// others are then dropped. A new call replaces any connection in progress.
    public func connect(discovered: NWEndpoint? = nil) {
        work.async { [self] in
            teardown()
            active = true
            candidates = Self.schedule(for: credential, discovered: discovered, mode: mode)
                .filter { $0.candidate != .iroh || iroh != nil }
            lastError = ConnectError.noAddress
            dialNext(generation)
        }
    }

    public func disconnect() {
        work.async { [self] in
            guard active else { return }
            teardown()
            emit(.disconnected(nil))
        }
    }

    public func list() { command(ShellEnvelope(t: ShellEnvelope.list)) }

    /// Opens a session. `shell`: one of the host's `HostInfo.shells` ids, as listed on this
    /// connection; nil lets the host choose (the line then has no `shell`, as before hosts named shells).
    public func open(cols: Int, rows: Int, shell: String? = nil) {
        var m = ShellEnvelope(t: ShellEnvelope.open)
        m.cols = cols; m.rows = rows
        m.shell = shell.flatMap { HostShell.isValidID($0) ? $0 : nil }
        opensLock.lock()
        lastOpenRef += 1
        let ref = lastOpenRef
        opensLock.unlock()
        m.ref = ref
        work.async { [self] in
            // Never sent, so never answered.
            guard active else { return answered(ref) }
            enqueue(m)
        }
    }

    /// An `open` is unanswered, and no `attach` has overtaken it: the session
    /// it makes will be the attached one. As of the events delivered so far.
    public var openPending: Bool {
        opensLock.lock(); defer { opensLock.unlock() }
        return lastOpenRef > max(answeredThrough, overtakenThrough)
    }

    public func attach(_ session: String, cols: Int, rows: Int) {
        var m = ShellEnvelope(t: ShellEnvelope.attach)
        m.session = session; m.cols = cols; m.rows = rows
        opensLock.lock()
        overtakenThrough = lastOpenRef
        opensLock.unlock()
        work.async { [self] in
            current = session
            enqueue(m)
        }
    }

    /// Keystrokes for the attached session, split into protocol-sized pieces.
    /// Dropped while an `open` is pending: the Mac reads them after attaching
    /// the new session, and would refuse them for the old one.
    public func input(_ data: Data) {
        guard !openPending else { return }
        work.async { [self] in
            guard let session = current else { return }
            var offset = 0
            while offset < data.count {
                let end = min(offset + RemoteShell.outputChunk, data.count)
                var m = ShellEnvelope(t: ShellEnvelope.input)
                m.session = session
                m.data = data.subdata(in: (data.startIndex + offset)..<(data.startIndex + end)).base64EncodedString()
                enqueue(m)
                offset = end
            }
        }
    }

    /// The terminal's size, for whatever session the Mac has attached when
    /// it reads this, so also one an unanswered `open` is about to attach.
    /// It names `current` only for Macs before that, which required it.
    /// Not sent before `ready`: nothing is attached then, and `attach` carries the size.
    public func resize(cols: Int, rows: Int) {
        work.async { [self] in
            guard ready else { return }
            var m = ShellEnvelope(t: ShellEnvelope.resize)
            m.session = current; m.cols = cols; m.rows = rows
            enqueue(m)
        }
    }

    public func close(_ session: String) {
        var m = ShellEnvelope(t: ShellEnvelope.close)
        m.session = session
        command(m)
    }

    /// Names a running session on the Mac, for everyone who lists it; an empty
    /// name goes back to its title. Only for a host that says it takes it
    /// (`HostInfo.rename`): any other answers `.failed(.badRequest)`.
    public func rename(_ session: String, to name: String) {
        var m = ShellEnvelope(t: ShellEnvelope.rename)
        m.session = session; m.name = name
        command(m)
    }

    public func requestHistory() { command(ShellEnvelope(t: ShellEnvelope.history)) }

    /// Asks the Mac to turn Keep awake on or off. The new state comes back as
    /// `.macState`, or `.failed` says why not.
    /// Asks the Mac for notices sent to `registration`, or (nil) to stop; `.pushState` answers.
    public func setPush(_ registration: PushRegistration?) {
        var m = ShellEnvelope(t: ShellEnvelope.pushRegister)
        m.on = registration != nil
        m.push = registration
        command(m)
    }

    /// Whether this phone's terminal is on screen for the attached session (`ShellEnvelope.viewing`).
    public func setViewing(_ on: Bool) {
        var m = ShellEnvelope(t: ShellEnvelope.viewing)
        m.on = on
        command(m)
    }

    public func setAwake(_ on: Bool) {
        var m = ShellEnvelope(t: ShellEnvelope.setAwake)
        m.on = on
        command(m)
    }

    /// Asks what happened on the Mac since `since`: `.events` follows, or `.failed(.badRequest)` from an older Mac.
    public func requestEvents(since: Date) {
        var m = ShellEnvelope(t: ShellEnvelope.events)
        m.since = since.timeIntervalSince1970.rounded(.down)
        command(m)
    }

    /// Asks the Mac to lock its screen. `.macState` follows with `locked`, or
    /// `.failed` says why not (`.badRequest` from an older Mac).
    public func lockMac() { command(ShellEnvelope(t: ShellEnvelope.lock)) }

    /// As `setAwake`, for the Mac's VPN.
    public func setVPN(_ on: Bool) {
        var m = ShellEnvelope(t: ShellEnvelope.setVPN)
        m.on = on
        command(m)
    }

    /// Asks to see the screen (protocol/README.md, "Screen"): `.screen` when
    /// the Mac hands the connection over, or `.failed` with the reason it
    /// won't. `video` asks for the Mac's own stream instead of Screen
    /// Sharing; a Mac that can't (or is too old to know it) fails the request
    /// and the connection stays usable, so the other can be asked for next.
    /// Use a client of its own for the screen, never one with a session.
    public func requestScreen(video: Bool = false) {
        work.async { [self] in
            guard active else { return }
            screenRequested = true
            enqueue(ShellEnvelope(t: video ? ShellEnvelope.screenVideo : ShellEnvelope.screen))
        }
    }

    /// Asks a PC for its screen through its Remote Desktop (protocol/README.md, "rdp"):
    /// `.rdp` when it hands the connection over, or `.rdpRefused` with why it won't.
    /// Use a client of its own for the screen, never one with a session.
    public func requestRDP() {
        work.async { [self] in
            guard active else { return }
            screenRequested = true
            rdpRequested = true
            enqueue(ShellEnvelope(t: ShellEnvelope.rdp))
        }
    }

    /// Asks a host whose screen this device is viewing to sync clipboards (protocol/README.md,
    /// "Clipboard sync"): `.clipSync` when it hands the connection over, or `.clipSyncRefused`.
    /// Use a client of its own for it, never one with a session.
    public func requestClipSync() {
        work.async { [self] in
            guard active else { return }
            screenRequested = true
            clipRequested = true
            enqueue(ShellEnvelope(t: ShellEnvelope.clipSync))
        }
    }

    /// Asks the Mac for a screen-only pass for another device, which it will
    /// list as `name`; `viewer` is that device's id as this phone knows it
    /// (granting it again replaces its pass). `.screenGranted` answers, or
    /// `.failed` (`.screenNotAllowed` when this phone may not see the screen
    /// itself, `.badRequest` from an older Mac).
    public func grantScreen(name: String, viewer: String) {
        var m = ShellEnvelope(t: ShellEnvelope.screenGrant)
        m.name = name
        m.viewer = viewer
        command(m)
    }

    /// Takes back a pass `grantScreen` got (`viewerID`) that couldn't be
    /// handed over; `.screenRevoked` answers, or `.failed`.
    public func revokeScreen(_ viewerID: String) {
        var m = ShellEnvelope(t: ShellEnvelope.screenRevoke)
        m.phoneID = viewerID
        command(m)
    }

    /// Hands the Mac a pass to view another Mac's screen; `.screenPassSaved`
    /// answers, or `.failed` (`.badRequest` from an older Mac).
    public func giveScreenPass(_ pass: ShellCredential) {
        var m = ShellEnvelope(t: ShellEnvelope.screenPass)
        m.pass = pass
        command(m)
    }

    /// Asks this host to give another computer access (`computerGrant`): `name` is what the host lists it
    /// as, `viewer` its own host id as this phone knows it (granting it again replaces it), `idKey` its
    /// identity public key (from its `host`), `scopes` what it may do. `.computerGranted` answers, or
    /// `.failed` (`.notAllowed` when this phone may not share, `.badRequest` from an older host).
    public func grantComputer(name: String, viewer: String, scopes: [String], idKey: Data, kind: String?) {
        var m = ShellEnvelope(t: ShellEnvelope.computerGrant)
        m.name = name
        m.viewer = viewer
        m.scopes = scopes
        m.idKey = idKey.base64EncodedString()
        m.kind = kind
        command(m)
    }

    /// Hands this computer access to another host (`computerPass`); `.computerPassSaved` answers, or
    /// `.failed` (`.passConflict`, `.passNotSaved`, `.badRequest` from an older one).
    public func giveComputerPass(_ pass: ShellCredential, scopes: [String], pending: [String]?) {
        var m = ShellEnvelope(t: ShellEnvelope.computerPass)
        m.pass = pass
        m.scopes = scopes
        m.pending = pending.flatMap { $0.isEmpty ? nil : $0 }
        command(m)
    }

    /// Takes back access `grantComputer` got (`computerID`), whether or not it was handed over;
    /// `.computerRevoked` answers, or `.failed`.
    public func revokeComputer(_ computerID: String) {
        var m = ShellEnvelope(t: ShellEnvelope.computerRevoke)
        m.phoneID = computerID
        command(m)
    }

    /// Asks for the computers this device gave access to the host: `.computerList` answers, and again
    /// whenever the list changes while this connection lasts. An older host answers `.failed(.badRequest)`.
    public func listComputers() {
        command(ShellEnvelope(t: ShellEnvelope.listComputers))
    }

    /// Sends a file to paste (`upload`): asked first, its bytes once the host is
    /// ready for them. Answered `.uploaded` with the returned id.
    @discardableResult
    public func upload(_ data: Data, name: String) -> String {
        let id = UUID().uuidString.lowercased()
        var m = ShellEnvelope(t: ShellEnvelope.upload)
        m.upload = id
        m.name = name
        m.size = data.count
        work.async { [self] in
            guard active else { return emit(.uploaded(id: id, path: nil, reason: ShellUpload.failed)) }
            uploadsWaiting[id] = OutgoingUpload(data: data)
            enqueue(m)
            watchUpload(id, after: ShellUpload.stall)
        }
        return id
    }

    /// The host took the start of an upload, or one more piece (`uploadReady`):
    /// the bytes go in `uploadData` lines, `done` on the last, at most
    /// `ShellUpload.window` pieces ahead of what the host has taken. So a
    /// large file never sits in front of a `ping` for long, and every piece
    /// taken is heard from the host.
    private func sendUpload(_ id: String) {
        guard var upload = uploadsWaiting[id] else { return }
        upload.heard = .now()
        var pieces = upload.started ? 1 : ShellUpload.window
        upload.started = true
        while pieces > 0, upload.sent < upload.data.count {
            let end = min(upload.sent + RemoteShell.uploadChunk, upload.data.count)
            var m = ShellEnvelope(t: ShellEnvelope.uploadData)
            m.upload = id
            m.data = upload.data.subdata(in: (upload.data.startIndex + upload.sent)..<(upload.data.startIndex + end)).base64EncodedString()
            if end == upload.data.count { m.done = true }
            enqueue(m)
            upload.sent = end
            pieces -= 1
        }
        uploadsWaiting[id] = upload
    }

    /// Gives up on an upload the host hasn't taken more of for `ShellUpload.stall`.
    private func watchUpload(_ id: String, after delay: TimeInterval) {
        work.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, let upload = self.uploadsWaiting[id] else { return }
            let quiet = Double(DispatchTime.now().uptimeNanoseconds - upload.heard.uptimeNanoseconds) / 1e9
            guard quiet >= ShellUpload.stall else { return self.watchUpload(id, after: ShellUpload.stall - quiet) }
            self.uploadsWaiting[id] = nil
            self.emit(.uploaded(id: id, path: nil, reason: ShellUpload.failed))
        }
    }

    /// Asks for a session's recorded output; `tail` (bytes) asks for its end only.
    /// Returns the request's `ref` (negative), which comes back on every piece and
    /// on a refusal, to tell this request from an earlier one for the same session
    /// still arriving. A host that doesn't echo it (a PC's, so far) sends none.
    @discardableResult
    public func requestTranscript(_ session: String, tail: Int? = nil) -> Int {
        opensLock.lock()
        lastTranscriptRef -= 1
        let ref = lastTranscriptRef
        opensLock.unlock()
        var m = ShellEnvelope(t: ShellEnvelope.transcript)
        m.session = session
        m.tail = tail
        m.ref = ref
        command(m)
        return ref
    }

    // MARK: Connection (on `work`)

    private func command(_ message: ShellEnvelope) {
        work.async { [self] in enqueue(message) }
    }

    private func enqueue(_ message: ShellEnvelope) {
        guard active else { return }
        if ready { send(message) } else { queued.append(message) }
    }

    /// Starts the next candidate, and schedules the one after it.
    private func dialNext(_ gen: Int) {
        guard active, gen == generation, !ready else { return }
        guard !candidates.isEmpty else {
            if attempts.isEmpty { finish(lastError) }
            return
        }
        let (candidate, delay) = candidates.removeFirst()
        dialToken += 1
        nextAttempt += 1
        let id = nextAttempt
        switch candidate {
        case .tcp(let endpoint): dialTCP(id, endpoint)
        case .iroh: dialIroh(id)
        }
        if let next = candidates.first {
            let token = dialToken
            work.asyncAfter(deadline: .now() + max(0, next.delay - delay)) { [weak self] in
                guard let self, self.dialToken == token else { return }
                self.dialNext(gen)
            }
        }
    }

    private func dialTCP(_ id: Int, _ endpoint: NWEndpoint) {
        let connection = NWConnection(to: endpoint, using: WirelessLink.pinnedClientParameters(pin: credential.certSHA256, peerToPeer: false))
        // TCP alone notices a vanished interface only after minutes of retries.
        // Both run on `work`, where the stream starts the connection.
        connection.viabilityUpdateHandler = { [weak self] viable in if !viable { self?.pathFailed(id) } }
        connection.pathUpdateHandler = { [weak self] path in if path.status == .unsatisfied { self?.pathFailed(id) } }
        let stream = ConnectionStream(connection, queue: work)
        attempts[id] = Attempt(isIroh: false, stream: stream)
        watch(id, stream)
        startTimeout(id, Self.attemptTimeout)
        receive(id, stream)
    }

    /// Dials iroh; once the stream is open, says `hello` (the Mac waits for the
    /// phone's first line on iroh) and then answers the challenge as on TLS.
    private func dialIroh(_ id: Int) {
        guard let iroh, let irohID = credential.irohID else { return }
        let attempt = Attempt(isIroh: true, stream: nil)
        attempts[id] = attempt
        startTimeout(id, Self.irohAttemptTimeout)
        let relayToken = credential.relayToken, mac = credential.macName
        let relays = IrohInfo.relayCandidates(credential.irohRelay, custom: relayToken != nil)
        // The granted addresses are the TLS listener's hosts, without iroh's
        // port: iroh finds direct paths through the relay instead.
        attempt.dial = Task { [weak self] in
            // The relay the Mac last named gets a head start; the others are
            // tried beside it, and the first to open a stream carries on at
            // once. The rest are cancelled, not waited for: an iroh dial to a
            // relay the Mac isn't on runs to iroh's 30 s limit, well past this
            // attempt's timeout (`Race`).
            let dials: [@Sendable () async throws -> any ByteStream] = relays.enumerated().map { index, relay in
                { @Sendable in
                    if index > 0 { try await Task.sleep(nanoseconds: UInt64(Self.irohOtherRelaysDelay * 1e9)) }
                    return try await iroh.connect(irohID: irohID, relayURL: relay, relayToken: relayToken, addresses: [])
                }
            }
            // A second relay that also got through is closed: one stream per attempt.
            let found = await Race.firstSuccess(dials, preferredFailure: 0) { $0.cancel() }   // the named relay's error says most
            let relay = relays[found.index]
            switch found.result {
            case .success(let stream):
                if found.index != 0 {
                    ptLog(.info, "shell: found \(ptPrivate(mac)) on another relay than it last named (\(ptPrivate(relay ?? "none")), not \(ptPrivate(relays[0] ?? "none")))")
                }
                guard let self else { return stream.cancel() }
                self.work.async { self.irohOpened(id, stream) }
            case .failure(let error):
                if !Task.isCancelled {
                    ptLog(.info, "shell: \(ptPrivate(mac)) not reached from anywhere, tried \(relays.count) relay(s) from \(ptPrivate(relays[0] ?? "none")): \(ptPrivate(error.localizedDescription))")
                }
                self?.work.async { self?.attemptEnded(id, error) }
            }
        }
    }

    private func irohOpened(_ id: Int, _ stream: any ByteStream) {
        guard active, let attempt = attempts[id] else { return stream.cancel() }
        attempt.stream = stream
        watch(id, stream)
        send(ShellEnvelope(t: ShellEnvelope.hello), on: stream)
        receive(id, stream)
    }

    private func watch(_ id: Int, _ stream: any ByteStream) {
        stream.onTerminated = { [weak self] error in
            self?.work.async { self?.attemptEnded(id, error ?? MuxError.linkClosed) }
        }
    }

    private func startTimeout(_ id: Int, _ timeout: TimeInterval) {
        work.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, self.attempts[id] != nil, self.winner != id else { return }
            self.attemptEnded(id, ConnectError.timedOut)
        }
    }

    private func receive(_ id: Int, _ stream: any ByteStream) {
        stream.receive(maximumLength: 65536) { [weak self] data, complete, error in
            guard let self else { return }
            self.work.async {
                guard self.active, let attempt = self.attempts[id] else { return }
                if let data, !data.isEmpty {
                    if id == self.winner { self.heard() }
                    do {
                        // Past `screenReady` the bytes are Screen Sharing's, not lines.
                        let lines = self.screenRequested
                            ? try attempt.lines.append(data) { Self.isScreenReady($0) }
                            : try attempt.lines.append(data)
                        for line in lines {
                            self.handle(line, from: id)
                            guard self.active, self.attempts[id] != nil else { return }
                        }
                    } catch {
                        return self.attemptEnded(id, ConnectError.protocolViolation)
                    }
                }
                if complete || error != nil { return self.attemptEnded(id, error ?? MuxError.linkClosed) }
                self.receive(id, stream)
            }
        }
    }

    /// An attempt failed: before `ready` the others carry on (and the next
    /// address is dialled at once); once none is left, nor the one that won,
    /// the connection is over.
    private func attemptEnded(_ id: Int, _ error: Error) {
        guard active, let attempt = attempts.removeValue(forKey: id) else { return }
        drop(attempt)
        if id == winner { return finish(error) }
        lastError = error
        if candidates.isEmpty {
            if attempts.isEmpty { finish(error) }
        } else {
            dialNext(generation)
        }
    }

    /// The attempt authorized: it carries the connection, the rest are dropped.
    private func won(_ id: Int) {
        ready = true
        winner = id
        candidates = []
        for (other, attempt) in attempts where other != id {
            drop(attempt)
            attempts[other] = nil
        }
        heard()
        heartbeat(generation)
    }

    // MARK: Liveness (on `work`)

    private func heard() {
        lastHeard = .now()
        probing = false
    }

    private var secondsSinceHeard: TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds - lastHeard.uptimeNanoseconds) / 1e9
    }

    /// While ready: pings a quiet Mac and gives up on a silent one. The
    /// Mac answers every `ping` with `pong`, and anything it sends counts.
    private func heartbeat(_ gen: Int) {
        let wait = min(liveness.interval, max(0.05, liveness.silence - secondsSinceHeard))
        work.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.active, self.ready, gen == self.generation else { return }
            let quiet = self.secondsSinceHeard
            if quiet >= self.liveness.silence { return self.finish(ConnectError.stoppedAnswering) }
            // Not while `clipSync` waits for its answer: a ping still on its way when the host hands the
            // connection over would reach clipboard sync as bytes it can't read.
            if quiet >= self.liveness.interval, !self.clipRequested { self.send(ShellEnvelope(t: ShellEnvelope.ping)) }
            self.heartbeat(gen)
        }
    }

    /// The system says the winner's path failed: its interface went away
    /// (the cable unplugged, Wi-Fi lost). It may come back, so rather than
    /// drop the connection at once, ping: one the Mac answers within
    /// `liveness.probe` carries on, one it doesn't is given up, and the
    /// caller dials again over whatever path is left.
    private func pathFailed(_ id: Int) {
        guard active, ready, id == winner, !probing else { return }
        probing = true
        probeToken += 1
        let gen = generation, token = probeToken
        send(ShellEnvelope(t: ShellEnvelope.ping))
        work.asyncAfter(deadline: .now() + liveness.probe) { [weak self] in
            guard let self, self.active, gen == self.generation, self.probing, token == self.probeToken else { return }
            self.finish(ConnectError.stoppedAnswering)
        }
    }

    /// Closes an attempt that lost or failed; for iroh also its endpoint.
    private func drop(_ attempt: Attempt) {
        attempt.stream?.onTerminated = nil
        attempt.stream?.cancel()
        attempt.dial?.cancel()
        if attempt.isIroh { iroh?.shutdown() }
    }

    private func handle(_ line: Data, from id: Int) {
        guard let message = try? ShellEnvelope.decode(line), let attempt = attempts[id] else { return }
        if !ready {
            switch message.t {
            case ShellEnvelope.challenge where !attempt.challenged:
                guard let nonce = message.nonce.flatMap({ Data(base64Encoded: $0) }), nonce.count == 32 else {
                    return attemptEnded(id, ConnectError.protocolViolation)
                }
                attempt.challenged = true
                var proof = ShellEnvelope(t: ShellEnvelope.proof)
                proof.phoneID = credential.phoneID
                proof.mac = RemoteShell.proof(shellKey: credential.shellKey, nonce: nonce).base64EncodedString()
                if Computers.isComputerID(credential.phoneID) {
                    // A computer also signs, bound to this host; it can't without its identity key.
                    guard let sig = computerSignature(nonce: nonce, iroh: attempt.isIroh) else {
                        return attemptEnded(id, ConnectError.protocolViolation)
                    }
                    proof.sig = sig.base64EncodedString()
                }
                guard let stream = attempt.stream else { return }
                send(proof, on: stream)
            case ShellEnvelope.ready where attempt.challenged:
                won(id)
                let path = attempt.isIroh ? (attempt.stream.flatMap { iroh?.path(of: $0) } ?? .unknown) : .local
                emit(.ready(path: path))
                let pending = queued
                queued = []
                pending.forEach(send)
            case ShellEnvelope.error:
                // Refused by the Mac itself (inside the pinned tunnel, or iroh
                // authenticated by endpoint id): every other path would get
                // the same answer.
                let reason = ShellError(rawValue: message.reason ?? "") ?? .notAuthorized
                emit(.failed(reason, session: message.session))
                finish(reason)
            default:
                attemptEnded(id, ConnectError.protocolViolation)
            }
            return
        }
        guard id == winner else { return }
        #if DEBUG
        defer { lineHandled.get()?(message.t) }
        #endif
        switch message.t {
        case ShellEnvelope.macInfo:
            emit(.macInfo(message))
        case ShellEnvelope.macState:
            guard let state = message.state else { return }
            emit(.macState(state))
        case ShellEnvelope.host:
            guard let info = message.host?.cleaned() else { return }
            emit(.host(info))
        case ShellEnvelope.goingAway:
            emit(.goingAway(reason: message.reason ?? ""))
        case ShellEnvelope.pushState:
            emit(.pushState(message.on ?? false))
        case ShellEnvelope.eventList:
            emit(.events(since: message.since ?? 0, message.events ?? [], battery: message.battery ?? []))
        case ShellEnvelope.sessions:
            emit(.sessions(message.sessions ?? []))
        case ShellEnvelope.opened:
            guard let id = message.session else { return }
            // Judged as it's delivered, in order with the app's own `attach`
            // calls: one made before then overtook the open, though `work`
            // may not have seen it yet.
            let ref = message.ref, onEvent = self.onEvent
            callbackQueue.async { [self] in
                if takesOver(ref) {
                    work.async { [self] in current = goneSessions.remove(id) == nil ? id : nil }
                    onEvent(.opened(id))
                } else {
                    work.async { [self] in goneSessions.remove(id) }
                    onEvent(.openedDetached(id))
                }
            }
        case ShellEnvelope.output:
            guard let id = message.session, let data = message.data.flatMap({ Data(base64Encoded: $0) }) else { return }
            emit(.output(session: id, data))
        case ShellEnvelope.replaying:
            guard let id = message.session else { return }
            emit(.replaying(session: id))
        case ShellEnvelope.attached:
            guard let id = message.session else { return }
            emit(.attached(session: id))
        case ShellEnvelope.ended:
            guard let id = message.session else { return }
            if current == id { current = nil }
            if openUnanswered { goneSessions.insert(id) }
            emit(.ended(session: id, exitStatus: message.exitStatus ?? -1))
        case ShellEnvelope.detached:
            guard let id = message.session else { return }
            if current == id { current = nil }
            if openUnanswered { goneSessions.insert(id) }
            emit(.detached(session: id))
        case ShellEnvelope.historyList:
            emit(.history(message.history ?? []))
        case ShellEnvelope.transcriptData:
            guard let id = message.session, let data = message.data.flatMap({ Data(base64Encoded: $0) }) else { return }
            if let cols = message.cols, let rows = message.rows, ShellReplay.isValid(cols: cols, rows: rows) {
                emit(.transcriptResize(session: id, cols: cols, rows: rows, ref: message.ref))
            }
            emit(.transcript(session: id, data, done: message.done ?? false, ref: message.ref))
        case ShellEnvelope.uploadReady:
            if let id = message.upload { sendUpload(id) }
        case ShellEnvelope.uploaded:
            guard let id = message.upload else { return }
            uploadsWaiting[id] = nil
            emit(.uploaded(id: id, path: message.path, reason: message.path == nil ? (message.reason ?? ShellUpload.failed) : nil))
        case ShellEnvelope.error where clipRequested && message.ref == nil && message.session == nil:
            clipRequested = false
            screenRequested = false
            emit(.clipSyncRefused(ShellError(rawValue: message.reason ?? "") ?? .badRequest))
        case ShellEnvelope.error where rdpRequested && message.ref == nil && message.session == nil:
            // The answer to `rdp`: nothing was handed over, and lines are lines again.
            rdpRequested = false
            screenRequested = false
            let reason = ShellError(rawValue: message.reason ?? "") ?? .badRequest
            emit(.rdpRefused(reason, detail: message.detail, retryAfter: message.retryAfter))
        case ShellEnvelope.error:
            let reason = ShellError(rawValue: message.reason ?? "") ?? .badRequest
            // The Mac did not attach the session `attach` named: stop sending it input it would refuse.
            if reason == .noSuchSession, let id = message.session, current == id { current = nil }
            if let ref = message.ref, ref < 0 {
                // A refused `transcript` (`requestTranscript`): its own answer, not an `open`'s.
                emit(.failed(reason, session: message.session))
            } else if let ref = message.ref {
                let onEvent = self.onEvent
                callbackQueue.async { [self] in
                    answered(ref)
                    onEvent(.openFailed(reason))
                }
            } else {
                emit(.failed(reason, session: message.session))
            }
        case ShellEnvelope.screenGranted:
            guard let viewerID = message.phoneID, ScreenPass.isViewerID(viewerID),
                  let key = message.key.flatMap({ Data(base64Encoded: $0) }), key.count == 32 else {
                // A pass that can't be handed over: the Mac takes back the one it made, if it named it.
                if let viewerID = message.phoneID, ScreenPass.isViewerID(viewerID) { revokeScreen(viewerID) }
                return emit(.failed(.badRequest, session: nil))
            }
            emit(.screenGranted(viewerID: viewerID, key: key))
        case ShellEnvelope.computerGranted:
            let scopes = message.scopes ?? [], pending = message.pending ?? []
            guard let computerID = message.phoneID, Computers.isComputerID(computerID),
                  let key = message.key.flatMap({ Data(base64Encoded: $0) }), key.count == 32,
                  !(scopes + pending).isEmpty, (scopes + pending).allSatisfy(Computers.allScopes.contains) else {
                // Access that can't be handed over: the host takes back what it made, if it named it.
                if let computerID = message.phoneID, Computers.isComputerID(computerID) { revokeComputer(computerID) }
                return emit(.failed(.badRequest, session: nil))
            }
            emit(.computerGranted(id: computerID, key: key, scopes: scopes, pending: pending))
        case ShellEnvelope.computerPassSaved:
            emit(.computerPassSaved)
        case ShellEnvelope.computerRevoked:
            emit(.computerRevoked)
        case ShellEnvelope.computerList:
            emit(.computerList(ComputerAccess.cleaned(message.computers ?? [])))
        case ShellEnvelope.screenPassSaved:
            emit(.screenPassSaved)
        case ShellEnvelope.screenRevoked:
            emit(.screenRevoked)
        case ShellEnvelope.ping:
            send(ShellEnvelope(t: ShellEnvelope.pong))
        case ShellEnvelope.clipSyncReady where clipRequested:
            clipRequested = false
            handOver(id, clip: true)
        case ShellEnvelope.screenReady where rdpRequested || clipRequested, ShellEnvelope.screenVideoReady where rdpRequested || clipRequested,
             ShellEnvelope.clipSyncReady where screenRequested:
            // Asked for Remote Desktop, answered with something else: nothing is handed over.
            return attemptEnded(id, ConnectError.protocolViolation)
        case ShellEnvelope.screenReady where screenRequested, ShellEnvelope.screenVideoReady where screenRequested:
            handOver(id)
        case ShellEnvelope.rdpReady where rdpRequested:
            // The pin is what makes the bytes that follow safe to sign in to: without a valid one, nothing is handed over.
            guard let pin = message.certSHA256, Self.isCertificateHash(pin) else {
                return attemptEnded(id, ConnectError.protocolViolation)
            }
            rdpRequested = false
            handOver(id, certSHA256: pin)
        case ShellEnvelope.screenEnded:
            emit(.screenEnded(reason: message.reason ?? ""))
        default:
            break
        }
    }

    /// As a computer: the identity key's signature over the challenge, bound to the host this attempt
    /// dials (its certificate's hash on TLS, its endpoint id on iroh). Nil without a key or a binding.
    private func computerSignature(nonce: Data, iroh: Bool) -> Data? {
        guard let identity,
              let binding = ComputerProof.binding(hex: iroh ? (credential.irohID ?? "") : credential.certSHA256) else { return nil }
        let message = ComputerProof.message(nonce: nonce, path: iroh ? .iroh : .tls, hostBinding: binding, computerID: credential.phoneID)
        guard let sig = try? identity.sign(message), sig.count == 64 else { return nil }
        return sig
    }

    private static func isScreenReady(_ line: Data) -> Bool {
        let type = (try? ShellEnvelope.decode(line))?.t
        return type == ShellEnvelope.screenReady || type == ShellEnvelope.screenVideoReady || type == ShellEnvelope.rdpReady
            || type == ShellEnvelope.clipSyncReady
    }

    /// `rdpReady.certSHA256`: 64 lowercase hex digits.
    static func isCertificateHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Gives the winning stream to the screen viewer and steps aside: no
    /// more reads, sends or events, and no `disconnected`.
    private func handOver(_ id: Int, certSHA256: String? = nil, clip: Bool = false) {
        guard let attempt = attempts.removeValue(forKey: id), let stream = attempt.stream else { return }
        stream.onTerminated = nil
        let rest = attempt.lines.takePending()
        active = false
        generation += 1
        winner = nil
        ready = false
        queued = []
        if clip {
            emit(.clipSync(stream, initialBytes: rest))
        } else if let certSHA256 {
            emit(.rdp(stream, initialBytes: rest, certSHA256: certSHA256))
        } else {
            emit(.screen(stream, initialBytes: rest))
        }
    }

    private func send(_ message: ShellEnvelope) {
        guard let winner, let stream = attempts[winner]?.stream else { return }
        send(message, on: stream)
    }

    private func send(_ message: ShellEnvelope, on stream: any ByteStream) {
        guard let line = try? message.encodedLine() else { return }
        stream.send(line, isComplete: false) { _ in }
    }

    /// Ends this `connect` for good and says so once.
    private func finish(_ error: Error?) {
        guard active else { return }
        teardown()
        emit(.disconnected(error))
    }

    /// Whether the session `open` `ref` made is the one the Mac has attached
    /// (no `attach` since overtook it).
    private func takesOver(_ ref: Int?) -> Bool {
        opensLock.lock(); defer { opensLock.unlock() }
        // A Mac that doesn't echo `ref` answers in order: count it as the
        // latest (none made yet: no attach can have overtaken it).
        let ref = ref ?? lastOpenRef
        answeredThrough = max(answeredThrough, ref)
        return ref == 0 || ref > overtakenThrough
    }

    /// Some `open` has no answer delivered yet, overtaken or not.
    private var openUnanswered: Bool {
        opensLock.lock(); defer { opensLock.unlock() }
        return lastOpenRef > answeredThrough
    }

    private func answered(_ ref: Int) {
        opensLock.lock(); defer { opensLock.unlock() }
        answeredThrough = max(answeredThrough, ref)
    }

    private func teardown() {
        active = false
        generation += 1
        for attempt in attempts.values { drop(attempt) }
        attempts = [:]
        winner = nil
        candidates = []
        queued = []
        ready = false
        current = nil
        goneSessions = []
        probing = false
        for id in uploadsWaiting.keys { emit(.uploaded(id: id, path: nil, reason: ShellUpload.failed)) }
        uploadsWaiting = [:]
    }

    private func emit(_ event: Event) {
        let onEvent = self.onEvent
        callbackQueue.async { onEvent(event) }
    }
}
