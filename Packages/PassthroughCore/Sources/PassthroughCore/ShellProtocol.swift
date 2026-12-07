import Foundation
import Network
import CryptoKit

/// Shared pieces of the remote shell (protocol/README.md, "Remote shell").
public enum RemoteShell {
    public static let defaultPort: UInt16 = 7893
    public static let serviceType = "_passthrough-sh._tcp"
    public static let proofLabel = "passthrough-shell-v1"
    /// Most sessions a Mac keeps open at once.
    public static let maxSessions = 8
    /// Most sessions started in terminals on the Mac itself, counted apart
    /// from `maxSessions`: the Mac's own windows never use up the phones'.
    public static let maxMacSessions = 32
    /// Set to the session's id in every session's environment, so a shell
    /// started inside one knows it is already shared.
    public static let sessionVariable = "PASSTHROUGH_SESSION"
    /// Most views of its screen a Mac shows at once, to one phone and in all.
    public static let maxScreenViewsPerPhone = 2
    public static let maxScreenViews = 4
    /// Output a session remembers for a phone that attaches later.
    public static let scrollbackBytes = 1_048_576
    /// Largest piece of raw output (before base64) in one `output` line.
    public static let outputChunk = 16_384
    /// Longest line either side accepts.
    public static let lineLimit = 262_144
    /// Largest file a phone sends to paste (`upload`), in bytes.
    public static let maxUpload = 32 << 20
    /// Largest piece of a file (before base64) in one `uploadData` line.
    public static let uploadChunk = 131_072
    /// Where macOS Screen Sharing listens; a `screen` request is relayed to it on loopback.
    public static let screenSharingPort: UInt16 = 5900

    /// HMAC-SHA256(shellKey, label ‖ nonce): the phone's answer to the Mac's challenge.
    public static func proof(shellKey: Data, nonce: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(proofLabel.utf8) + nonce, using: SymmetricKey(data: shellKey)))
    }

    public static func proofIsValid(_ mac: Data, shellKey: Data, nonce: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data(proofLabel.utf8) + nonce, using: SymmetricKey(data: shellKey))
    }
}

/// A file a phone pastes into a session (`upload`): the rules both sides keep.
public enum ShellUpload {
    /// What may be pasted, by extension: images programs in a terminal read (Claude Code: PNG, JPEG, GIF, WebP).
    public static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic"]
    /// Most uploads one connection has unfinished at once.
    public static let maxInFlight = 2
    /// Most `uploadData` pieces a phone sends ahead of the host's `uploadReady` for them.
    public static let window = 4
    /// Seconds a phone waits for the host to take more of an upload before giving up on it.
    public static let stall: TimeInterval = 30
    /// `uploaded` reasons: over `RemoteShell.maxUpload`, too many at once, couldn't save, or not well formed.
    public static let tooLarge = "too_large"
    public static let busy = "busy"
    public static let failed = "failed"
    public static let badRequest = "bad_request"

    /// 1 to 64 ASCII letters, digits and dashes.
    public static func isValidID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { $0 == 0x2D || (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }
    }

    /// The name's extension, lowercased, when it's one that may be pasted.
    public static func fileExtension(_ name: String) -> String? {
        guard let dot = name.lastIndex(of: ".") else { return nil }
        let ext = name[name.index(after: dot)...].lowercased()
        return extensions.contains(ext) ? ext : nil
    }
}

/// Newline-delimited JSON envelope on the shell connection. Binary fields
/// (`data`, `nonce`, `mac`) are base64.
public struct ShellEnvelope: Codable, Equatable, Sendable {
    public var t: String
    public var nonce: String?
    public var phoneID: String?
    public var mac: String?
    public var session: String?
    public var data: String?
    public var cols: Int?
    public var rows: Int?
    public var sessions: [ShellSessionInfo]?
    public var history: [ShellHistoryEntry]?
    public var exitStatus: Int32?
    public var reason: String?
    /// open: the phone's number for it, echoed in the `opened` or `error` answering it.
    public var ref: Int?
    public var done: Bool?
    /// macInfo: the Mac's iroh endpoint id, its home relay and the relay's
    /// token (if any), and the addresses a phone can dial it on.
    public var irohID: String?
    public var irohRelay: String?
    public var relayToken: String?
    public var addresses: [String]?
    /// macState: how the Mac is doing, as this phone may see it.
    public var state: MacState?
    /// setAwake / setVPN: what the phone asks for.
    public var on: Bool?
    /// `push`: where and how to send this phone notices.
    public var push: PushRegistration?
    /// events: from when (Unix seconds). eventList: what happened since, oldest first, and the battery meanwhile.
    public var since: Double?
    public var events: [MacEvent]?
    public var battery: [BatterySample]?
    /// screenGrant: the name the new viewer goes by on the Mac (another Mac, as the phone calls it).
    public var name: String?
    /// screenGrant: the viewer's own id as the phone knows it, so granting it again replaces its pass.
    public var viewer: String?
    /// screenGranted: the new viewer's key (base64); its id is in `phoneID`.
    public var key: String?
    /// screenPass: what a Mac keeps to view another Mac's screen.
    public var pass: ShellCredential?
    /// host: what the host says about itself (`HostInfo`).
    public var host: HostInfo?
    /// open: which of the host's shells to start (`HostShell.id`).
    public var shell: String?
    /// error: more about the reason (`rdp_unavailable`'s cause, in `HostInfo.rdp`'s words).
    public var detail: String?
    /// error: a sentence the host wrote, shown when the client has none of its own.
    public var message: String?
    /// error `try_later`: seconds until a retry can work.
    public var retryAfter: Int?
    /// rdpReady: SHA-256 of the certificate Remote Desktop presents, lowercase hex; the viewer accepts only it.
    public var certSHA256: String?
    /// computerGrant, computerGranted, computerPass: what the computer may do (`Computers.scopeShell`, `scopeScreen`).
    public var scopes: [String]?
    /// computerGranted, computerPass: scopes waiting for the owner at the host (`screen` on a PC).
    public var pending: [String]?
    /// computerGrant: the computer's identity public key (65-byte point, base64).
    public var idKey: String?
    /// computerGrant: what kind of computer it is (`HostInfo.kindMac`, `kindWindows`).
    public var kind: String?
    /// proof from a `computer.` id: the identity key's signature (`ComputerProof`, raw r ‖ s, base64).
    public var sig: String?
    /// computerList: the computers this phone gave access to the host (`ComputerAccess`).
    public var computers: [ComputerAccess]?
    /// transcript: send at most this many bytes of its last output (a glance at a
    /// session), not `TranscriptStore.readLimit`; hosts that predate it send it all.
    public var tail: Int?
    /// upload, uploadReady, uploadData, uploaded: the phone's id for the file it sends (1 to 64 characters).
    public var upload: String?
    /// upload: the file's size in bytes.
    public var size: Int?
    /// uploaded: where the host saved the file (an absolute path); absent when it refused (`reason`).
    public var path: String?

    public init(t: String) { self.t = t }

    public static let hello = "hello"
    public static let macInfo = "macInfo"
    public static let challenge = "challenge"
    public static let proof = "proof"
    public static let ready = "ready"
    public static let list = "list"
    public static let sessions = "sessions"
    public static let open = "open"
    public static let opened = "opened"
    public static let attach = "attach"
    public static let attached = "attached"
    public static let replaying = "replaying"
    public static let input = "input"
    public static let resize = "resize"
    public static let output = "output"
    public static let close = "close"
    /// Names a running session for everyone (`session`, `name`; an empty name goes back to its title).
    public static let rename = "rename"
    public static let ended = "ended"
    public static let detached = "detached"
    public static let history = "history"
    public static let historyList = "historyList"
    public static let transcript = "transcript"
    public static let transcriptData = "transcriptData"
    /// A file a phone pastes into a session (an image): `upload` (`upload`, `name`, `size`),
    /// answered `uploadReady`, then its bytes in `uploadData` lines (`done` on the last),
    /// answered `uploaded` with the `path` it was saved at, or a `reason` it wasn't.
    public static let upload = "upload"
    public static let uploadReady = "uploadReady"
    public static let uploadData = "uploadData"
    public static let uploaded = "uploaded"
    public static let screen = "screen"
    public static let screenReady = "screenReady"
    /// The Mac's own H.264 stream of its screen (`ScreenVideoWire`), rather than Screen Sharing.
    public static let screenVideo = "screenVideo"
    public static let screenVideoReady = "screenVideoReady"
    /// Clipboard sync between computers (`ClipSyncWire`), on a connection of its own while the asker views the screen.
    public static let clipSync = "clipSync"
    public static let clipSyncReady = "clipSyncReady"
    /// The Mac's state (`MacState`), after `ready` and whenever it changes.
    public static let macState = "macState"
    /// A phone turning Keep awake or the VPN on or off (`on`).
    public static let setAwake = "setAwake"
    public static let setVPN = "setVPN"
    /// A phone asking the Mac to lock its screen (no fields). The Mac stays
    /// awake and everything keeps running; `macState` follows with `locked`.
    public static let lock = "lock"
    /// A phone saying whether its terminal is on screen for the session it
    /// has attached (`on`): attached is not the same as looking (a phone
    /// stays attached to the last session it showed), and a result that
    /// arrives while it looks is seen.
    public static let viewing = "viewing"
    /// A phone asking for notices through Apple's push service (`push`), or
    /// to stop (`on` false, no `push`); answered `pushState`.
    public static let pushRegister = "push"
    /// Whether this Mac will send this phone notices (`on`): false while it
    /// has no push key set up, or after the phone stopped them.
    public static let pushState = "pushState"
    /// A phone asking what happened on the Mac since a time (`since`); answered `eventList`.
    public static let events = "events"
    public static let eventList = "eventList"
    /// A phone asking this Mac for a screen-only pass for another device
    /// (`name`, `viewer`); answered `screenGranted` (`phoneID`, `key`) or `error`.
    public static let screenGrant = "screenGrant"
    public static let screenGranted = "screenGranted"
    /// A phone taking back a pass it got (`phoneID`, the viewer's) that it
    /// couldn't hand over after all; answered `screenRevoked` or `error`.
    public static let screenRevoke = "screenRevoke"
    public static let screenRevoked = "screenRevoked"
    /// A phone handing this Mac a pass to view another Mac's screen (`pass`);
    /// answered `screenPassSaved` or `error`.
    public static let screenPass = "screenPass"
    public static let screenPassSaved = "screenPassSaved"
    public static let ping = "ping"
    public static let pong = "pong"
    public static let error = "error"
    /// What the host is (`HostInfo`), after `macInfo` and whenever it changes.
    public static let host = "host"
    /// The host is about to go away (`GoingAwayReason` in `reason`).
    public static let goingAway = "goingAway"
    /// The screen through the host's Remote Desktop: answered `rdpReady` (`certSHA256`), then raw bytes.
    public static let rdp = "rdp"
    public static let rdpReady = "rdpReady"
    /// A view of the screen on this device's other connection ended (`reason`: `switched_off`, `stopped`, `taken`).
    public static let screenEnded = "screenEnded"
    /// Computers (`Computers`): a phone gives another of its computers access (`computerGrant`, answered
    /// `computerGranted`), hands it over (`computerPass`, answered `computerPassSaved`), or takes back one
    /// it gave, at any time (`computerRevoke`, answered `computerRevoked`).
    public static let computerGrant = "computerGrant"
    public static let computerGranted = "computerGranted"
    public static let computerPass = "computerPass"
    public static let computerPassSaved = "computerPassSaved"
    public static let computerRevoke = "computerRevoke"
    public static let computerRevoked = "computerRevoked"
    /// The computers this phone gave access to the host: asked once with `listComputers`, then the host
    /// sends `computerList` again on that connection whenever it changes.
    public static let listComputers = "listComputers"
    public static let computerList = "computerList"

    public func encodedLine() throws -> Data {
        var data = try JSONEncoder().encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(_ line: Data) throws -> ShellEnvelope {
        try JSONDecoder().decode(ShellEnvelope.self, from: line)
    }
}

/// What a phone accepts as the Mac's iroh details (grant and `macInfo`).
public enum IrohInfo {
    public static let maxRelayLength = 256
    public static let maxTokenLength = 512
    public static let maxAddresses = 16

    /// An iroh EndpointId: 64 lowercase hex characters.
    public static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// An https URL with a host, at most 256 characters.
    public static func isValidRelay(_ relay: String) -> Bool {
        guard relay.utf8.count <= maxRelayLength, let url = URLComponents(string: relay) else { return false }
        return url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty
    }

    public static func isValidToken(_ token: String) -> Bool { token.utf8.count <= maxTokenLength }

    /// n0's public relays, by region. An endpoint listens on one of them, its
    /// home relay, picked by latency: a Mac that goes online another way
    /// (through the phone, then by itself again) can move to another.
    static let publicRelayRegions = ["use1", "usw1", "euc1", "aps1"]

    /// The relays to look for a Mac on, the one it last named first. A phone
    /// that is away hears of a move only by finding the Mac, so for a public
    /// relay the other regions follow. A custom relay is the only place its
    /// Mac can be.
    public static func relayCandidates(_ relay: String?, custom: Bool) -> [String?] {
        guard let relay, !custom, var url = URLComponents(string: relay), let host = url.host else { return [relay] }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let first = labels.first, ["relay.n0.iroh.link", "relay.n0.iroh.link."].contains(labels.dropFirst().joined(separator: ".")),
              let dash = first.firstIndex(of: "-"), publicRelayRegions.contains(String(first[..<dash])) else { return [relay] }
        let others: [String] = publicRelayRegions.compactMap { region in
            guard region != first[..<dash] else { return nil }
            url.host = ([region + first[dash...]] + labels.dropFirst()).joined(separator: ".")
            return url.string
        }
        return [relay] + others
    }

    /// Whether the iroh details form a usable group: a valid id, and a relay and
    /// token that are valid when present. A relay or token without an id is not usable.
    public static func areValid(id: String?, relay: String?, token: String?) -> Bool {
        guard let id, isValidID(id) else { return false }
        return (relay.map(isValidRelay) ?? true) && (token.map(isValidToken) ?? true)
    }
}

/// A live shell session as the Mac lists it. Times are Unix seconds.
public struct ShellSessionInfo: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var startedAt: Double
    public var lastOutputAt: Double
    public var running: Bool
    public var exitStatus: Int32?
    /// The question a running session went quiet on, as the Mac reads its
    /// screen ("Do you want to make this edit?"); absent when it isn't waiting.
    public var waiting: String?
    /// `mac` for a session started in a terminal window on the Mac, which
    /// shows it too; absent for one a phone opened (and from older Macs).
    public var origin: String?
    /// The colours of the terminal window on the Mac that shows the session,
    /// when it said; a phone draws the session with them.
    public var theme: ShellTheme?
    /// What the program in it says it is doing (Claude Code: working, needs
    /// you, done), when it says; absent for a plain shell. `waiting` carries
    /// a blocked one's question too, so everything that shows "needs you" sees it.
    public var status: ShellStatus?
    /// The host's shell it runs (`HostShell.id`), when the host offers more than one.
    public var shell: String?
    /// The latest line typed into it that its shell echoed back (so never a
    /// password), for naming it after what it is doing now; `title` is the
    /// first such line. Absent until one is typed, and from older hosts.
    public var lastLine: String?
    /// The folder its shell is in and the checkout around it, for listing
    /// sessions by project. Absent when the host can't tell, and from older hosts.
    public var place: ShellPlace?

    public static let originMac = "mac"

    public init(id: String, title: String, startedAt: Double, lastOutputAt: Double, running: Bool, exitStatus: Int32? = nil,
                waiting: String? = nil, origin: String? = nil, theme: ShellTheme? = nil, status: ShellStatus? = nil,
                shell: String? = nil, lastLine: String? = nil, place: ShellPlace? = nil) {
        self.id = id; self.title = title; self.startedAt = startedAt; self.lastOutputAt = lastOutputAt
        self.running = running; self.exitStatus = exitStatus; self.waiting = waiting; self.origin = origin; self.theme = theme
        self.status = status; self.shell = shell; self.lastLine = lastLine; self.place = place
    }

    /// Started in a terminal window on the Mac.
    public var isOnMac: Bool { origin == Self.originMac }
}

/// Where a session's shell is: its folder, and the checkout and branch around
/// it when it is in one. The host reads it; everything that lists sessions
/// groups them by `group`.
public struct ShellPlace: Codable, Equatable, Sendable {
    /// The shell's working directory.
    public var directory: String
    /// What its sessions are listed under: the main checkout's path (the same
    /// for every worktree of it), or the folder itself outside a checkout.
    public var group: String
    /// The checkout's folder name ("passthrough"), or the folder's.
    public var project: String
    /// The branch checked out, or the start of the commit when detached.
    public var branch: String?
    /// The worktree's folder name, in a linked worktree.
    public var worktree: String?

    public init(directory: String, group: String, project: String, branch: String? = nil, worktree: String? = nil) {
        self.directory = directory; self.group = group; self.project = project; self.branch = branch; self.worktree = worktree
    }
}

/// What a program in a session reports about itself (OSC 7501, the Program
/// Status Protocol, which Claude Code speaks), as the Mac sums it up.
public struct ShellStatus: Codable, Equatable, Sendable {
    /// `working`, `blocked` (needs someone), `done`, `error` or `idle`.
    public var state: String
    /// Why it is blocked: `permission`, `question` or `auth`.
    public var kind: String?
    /// What it says: the question while blocked ("answer: Pick a colour (Red ·
    /// Blue)"), what it is doing while working. One line, cut to `maxMessage`.
    public var message: String?
    /// Its agents still working or blocked (Claude Code's subagents).
    public var agents: Int
    /// When it went into this state, Unix seconds.
    public var since: Double
    /// Done or error, and someone has had the session in front of them since:
    /// nothing to tell anyone about.
    public var seen: Bool

    public static let working = "working", blocked = "blocked", done = "done", error = "error", idle = "idle"
    public static let maxMessage = 300

    public init(state: String, kind: String? = nil, message: String? = nil, agents: Int = 0, since: Double, seen: Bool = false) {
        self.state = state; self.kind = kind; self.message = message; self.agents = agents; self.since = since; self.seen = seen
    }

    public var isWorking: Bool { state == Self.working }
    public var isBlocked: Bool { state == Self.blocked }
    /// Finished (done or failed) and not seen yet.
    public var isUnseenResult: Bool { (state == Self.done || state == Self.error) && !seen }
}

/// A past session in the Mac's history. Times are Unix seconds.
public struct ShellHistoryEntry: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var phoneLabel: String
    public var startedAt: Double
    public var endedAt: Double?
    public var exitStatus: Int32?
    public var bytes: Int64
    /// The terminal's size when the session started (absent from older Macs).
    /// A transcript carries its own sizes; this is for a viewer that has none.
    public var cols: Int?
    public var rows: Int?

    public init(id: String, title: String, phoneLabel: String, startedAt: Double, endedAt: Double? = nil,
                exitStatus: Int32? = nil, bytes: Int64, cols: Int? = nil, rows: Int? = nil) {
        self.id = id; self.title = title; self.phoneLabel = phoneLabel; self.startedAt = startedAt
        self.endedAt = endedAt; self.exitStatus = exitStatus; self.bytes = bytes
        self.cols = cols; self.rows = rows
    }
}

/// Reasons the Mac gives in an `error` line.
public enum ShellError: String, Error, Sendable, CaseIterable {
    case notAuthorized = "not_authorized"
    case tooManySessions = "too_many_sessions"
    case noSuchSession = "no_such_session"
    case badRequest = "bad_request"
    /// The phone has shell access but not screen access.
    case screenNotAllowed = "screen_not_allowed"
    /// Screen Sharing is off (nothing answers on its port).
    case screenUnavailable = "screen_unavailable"
    /// The Mac can't stream its screen itself (it lacks Screen Recording or
    /// Accessibility); Screen Sharing may still work.
    case screenVideoUnavailable = "screen_video_unavailable"
    /// The Mac already shows its screen to as many views as it allows
    /// (`RemoteShell.maxScreenViewsPerPhone`, `maxScreenViews`).
    case tooManyScreens = "too_many_screens"
    /// The owner hasn't let this phone change Keep awake and the VPN.
    case notAllowed = "not_allowed"
    /// The VPN can't turn on: the Mac has no VPN set up.
    case vpnNotSetUp = "vpn_not_set_up"
    /// A screen-only pass asked for something other than the screen.
    case screenOnly = "screen_only"
    /// `clipSync` from a device that isn't viewing the screen right now.
    case noScreenView = "no_screen_view"
    /// The host's owner turned clipboard sync off.
    case clipSyncOff = "clip_sync_off"
    /// The host can't sync its clipboard now (no access to it, or not the account being viewed).
    case clipSyncUnavailable = "clip_sync_unavailable"
    /// The Mac couldn't save a pass (granted or handed to it).
    case passNotSaved = "pass_not_saved"
    /// No shell can start: the account that granted this device isn't signed in to
    /// the host, or Passthrough isn't open there (`HostInfo` says which).
    case signedOut = "signed_out"
    /// The Remote Desktop relay can't be used now (`detail` says why).
    case rdpUnavailable = "rdp_unavailable"
    /// Too many tries in a short time (`retryAfter`).
    case tryLater = "try_later"
    /// The host already lets in as many computers as it allows (8 a phone, 16 in all).
    case tooManyComputers = "too_many_computers"
    /// A hand-over would replace access to a host with different details (its certificate or iroh id).
    case passConflict = "pass_conflict"
}

/// A screen-only pass one device (a phone) gets a Mac to issue for another
/// (another Mac): the viewer proves `key` as `phoneID`, like a phone, and may
/// only ask for the screen.
public enum ScreenPass {
    /// Longest viewer name and id a Mac takes.
    public static let maxName = 64
    /// Most passes one phone may have granted on a Mac at once.
    public static let maxPerGranter = 8
    /// The prefix of every viewer's id, so it can never be a phone's.
    public static let idPrefix = "viewer."

    /// Whether an id is one a Mac minted for a pass.
    public static func isViewerID(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// A device's name as a pass may carry it: one line with no control or format characters (tabs, bidi and
    /// zero-width marks), at most `maxName` characters.
    public static func cleanName(_ name: String) -> String {
        let line = name.split(whereSeparator: \.isNewline).joined(separator: " ")
        let visible = String(String.UnicodeScalarView(line.unicodeScalars.map {
            switch $0.properties.generalCategory {
            case .control, .format: " "
            default: $0
            }
        }))
        return String(visible.trimmingCharacters(in: .whitespaces).prefix(maxName))
    }

    public static func isValidName(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && name.count <= maxName && !name.contains(where: \.isNewline)
    }

    /// The pass a phone builds for a viewer from its own credential for the Mac
    /// (where and how to reach it) and what the Mac granted (id and key).
    public static func credential(from mac: ShellCredential, viewerID: String, key: Data) -> ShellCredential {
        var pass = mac
        pass.macName = cleanName(mac.macName)
        // A typed address goes first, so with the Mac's own the list can run one over.
        pass.addresses = Array(mac.addresses.prefix(IrohInfo.maxAddresses))
        pass.phoneID = viewerID
        pass.shellKey = key
        return pass
    }

    /// Whether a pass handed to a Mac is one it can use: a 32-byte key, a
    /// viewer id, a pinned certificate, and iroh details that are valid when present.
    public static func isUsable(_ pass: ShellCredential) -> Bool {
        pass.shellKey.count == 32 && isViewerID(pass.phoneID) && pass.phoneID.count <= 128
            && pass.certSHA256.count == 64 && pass.certSHA256.allSatisfy(\.isHexDigit)
            && !pass.macID.isEmpty && pass.macID.count <= 128 && isValidName(pass.macName)
            && pass.addresses.count <= IrohInfo.maxAddresses
            && (pass.irohID == nil || IrohInfo.areValid(id: pass.irohID, relay: pass.irohRelay, token: pass.relayToken))
    }
}

/// Computers given access to a host (another Mac or a PC): a phone that may
/// share gets the host to mint one (`computerGrant`) and hands it to the
/// computer (`computerPass`). The computer proves the key like a phone and
/// also signs the challenge with its identity key (`ComputerProof`), and may
/// do only what its scopes say.
public enum Computers {
    /// The prefix of every computer's id, so it can never be a phone's or a pass's.
    public static let idPrefix = "computer."
    /// Most computers one phone may have given access to a host, and a host lets in at all.
    /// Past either a grant is refused (`too_many_computers`), never the oldest dropped.
    public static let maxPerGranter = 8
    public static let maxTotal = 16
    public static let scopeShell = "shell"
    public static let scopeScreen = "screen"
    /// Every scope there is, in the order they are sent.
    public static let allScopes = [scopeShell, scopeScreen]

    /// Any id with the prefix is a computer, whatever a store says (fails closed).
    public static func isComputerID(_ id: String) -> Bool { id.hasPrefix(idPrefix) }

    /// A new computer id: the prefix and a lowercase UUID. Only a host mints them.
    public static func newID() -> String { idPrefix + UUID().uuidString.lowercased() }

    /// Scopes as sent: the known ones among `scopes`, in `allScopes`' order; nil when there are none
    /// or any is unknown.
    public static func validScopes(_ scopes: [String]?) -> [String]? {
        guard let scopes, !scopes.isEmpty, scopes.allSatisfy(allScopes.contains) else { return nil }
        return allScopes.filter(scopes.contains)
    }

    /// Whether access handed to a computer is one it can use: as `ScreenPass.isUsable`, with a computer's id.
    public static func isUsable(_ pass: ShellCredential) -> Bool {
        pass.shellKey.count == 32 && isComputerID(pass.phoneID) && pass.phoneID.count <= 128
            && pass.certSHA256.count == 64 && pass.certSHA256.allSatisfy(\.isHexDigit)
            && !pass.macID.isEmpty && pass.macID.count <= 128 && ScreenPass.isValidName(pass.macName)
            && pass.addresses.count <= IrohInfo.maxAddresses
            && (pass.irohID == nil || IrohInfo.areValid(id: pass.irohID, relay: pass.irohRelay, token: pass.relayToken))
    }
}

/// One computer a phone gave access to a host, as the host lists it (`computerList`): only the
/// asking phone's own grants, oldest first.
public struct ComputerAccess: Codable, Equatable, Sendable {
    /// The computer's id on that host (`computer.` …): what `computerRevoke` names.
    public var phoneID: String
    /// The id the phone named it by in `computerGrant` (its own id for that computer); nil if the host kept none.
    public var viewer: String?
    public var name: String
    /// `HostInfo.kindMac`, `kindWindows`; nil when the host doesn't know.
    public var kind: String?
    /// What it may do now.
    public var scopes: [String]
    /// What waits for the host's owner (`screen` on a PC); nil when nothing does.
    public var pending: [String]?
    /// It has a connection open to the host right now.
    public var connected: Bool
    /// When it was given access (Unix seconds, a whole number on the wire).
    public var grantedAt: Int64

    public init(phoneID: String, viewer: String? = nil, name: String, kind: String? = nil, scopes: [String], pending: [String]? = nil,
                connected: Bool, grantedAt: Int64) {
        self.phoneID = phoneID; self.viewer = viewer; self.name = name; self.kind = kind; self.scopes = scopes
        self.pending = pending; self.connected = connected; self.grantedAt = grantedAt
    }

    /// A host's list as this device keeps it: computer ids only, known scopes only, names cleaned as a
    /// pass's, at most `Computers.maxTotal`, oldest first.
    public static func cleaned(_ list: [ComputerAccess]) -> [ComputerAccess] {
        let kept: [ComputerAccess] = list.compactMap { entry in
            guard Computers.isComputerID(entry.phoneID), entry.phoneID.count <= 128 else { return nil }
            var entry = entry
            if let viewer = entry.viewer, viewer.isEmpty || viewer.count > 128 { entry.viewer = nil }
            entry.name = ScreenPass.cleanName(entry.name)
            guard !entry.name.isEmpty else { return nil }
            entry.scopes = Computers.allScopes.filter(entry.scopes.contains)
            let pending = Computers.allScopes.filter { (entry.pending ?? []).contains($0) && !entry.scopes.contains($0) }
            entry.pending = pending.isEmpty ? nil : pending
            if let kind = entry.kind, kind != HostInfo.kindMac, kind != HostInfo.kindWindows { entry.kind = nil }
            return entry
        }
        return Array(kept.sorted { $0.grantedAt < $1.grantedAt }.prefix(Computers.maxTotal))
    }
}

/// A computer's identity key: one per computer, used only to sign its shell
/// proofs as a viewer. Never the TLS key or the iroh key.
public protocol ComputerIdentitySigning: Sendable {
    /// The 65-byte uncompressed P-256 point (`04 ‖ X ‖ Y`), what hosts record.
    var publicKey: Data { get }
    /// ECDSA P-256 SHA-256 over `message`, raw `r ‖ s` (64 bytes).
    func sign(_ message: Data) throws -> Data
}

/// The second half of a computer's proof: ECDSA P-256 over
/// `"passthrough-computer-v1" ‖ 0x00 ‖ path ‖ nonce ‖ hostBinding ‖ UTF-8(id)`,
/// sent as `sig` (raw `r ‖ s`, base64) beside the HMAC. The binding (the
/// SHA-256 of the host's certificate on TLS, its endpoint id on iroh, 32 raw
/// bytes either way) makes a signature good for one host only, so a copied
/// credential opens nothing without the computer's own key.
public enum ComputerProof {
    public static let label = "passthrough-computer-v1"

    /// Which listener a proof came through.
    public enum Path: UInt8, Sendable {
        case tls = 1
        case iroh = 2
    }

    /// A valid point (P-256's generator) to verify against when there is no real key: the same work either way.
    public static let decoyKey: Data = bytes(hex: "046b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c2"
                                                + "964fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5")!
    /// A well-formed signature (r and s in range) for the decoy verification, so it does a real one's work.
    public static let decoySignature = Data(repeating: 0x01, count: 64)

    public static func message(nonce: Data, path: Path, hostBinding: Data, computerID: String) -> Data {
        var message = Data(label.utf8)
        message.append(0x00)
        message.append(path.rawValue)
        message.append(nonce)
        message.append(hostBinding)
        message.append(Data(computerID.utf8))
        return message
    }

    /// A 65-byte uncompressed point.
    public static func isPoint(_ key: Data) -> Bool { key.count == 65 && key.first == 0x04 }

    public static func isValid(_ signature: Data, publicKey: Data, message: Data) -> Bool {
        guard signature.count == 64, isPoint(publicKey),
              let key = try? P256.Signing.PublicKey(x963Representation: publicKey),
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return key.isValidSignature(parsed, for: message)
    }

    /// The 32 raw bytes a binding's hex names (a `certSHA256` pin or an iroh endpoint id); nil for anything else.
    public static func binding(hex: String) -> Data? {
        guard hex.utf8.count == 64 else { return nil }
        return bytes(hex: hex)
    }

    /// An identity public key as `host.idKey` carries it (lowercase hex of the 65-byte point); nil for anything else.
    public static func publicKey(hex: String) -> Data? {
        guard hex.utf8.count == 130, let key = bytes(hex: hex), isPoint(key) else { return nil }
        return key
    }

    /// Hex (either case) as bytes; nil for an odd length or a non-hex character.
    static func bytes(hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        func value(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x41 + 10
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        var out = Data(capacity: digits.count / 2)
        var index = 0
        while index < digits.count {
            guard let high = value(digits[index]), let low = value(digits[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }
}

/// How the Mac is doing, sent to a phone in `macState`. Every field is
/// optional: a Mac leaves out what it doesn't know or doesn't have.
public struct MacState: Codable, Equatable, Sendable {
    /// Keep awake is on.
    public var awake: Bool?
    /// Why Keep awake turned itself off or refused to turn on: `battery` or `heat`.
    public var awakeStopped: String?
    /// 0 to 1; absent on a Mac without a battery.
    public var battery: Double?
    /// On power, not the battery.
    public var charging: Bool?
    /// Minutes until Keep awake's battery limit, on battery, when macOS has an estimate.
    public var minutesLeft: Int?
    /// The battery level (0 to 1) where Keep awake turns itself off; absent when that limit is off.
    public var batteryFloor: Double?
    /// macOS says the Mac is running hot.
    public var hot: Bool?
    /// `off`, `connecting`, `on` or `failed`; absent when the Mac has no VPN set up.
    public var vpn: String?
    /// The VPN profile in use, as the Mac names it.
    public var vpnName: String?
    public var killSwitch: Bool?
    /// This phone may change Keep awake and the VPN (`setAwake`, `setVPN`).
    public var control: Bool?
    /// The Mac is online through a phone, or on its way there. Absent from older Macs.
    public var internet: Bool?
    /// The Mac's screen is locked. Absent from older Macs, and when the Mac can't tell.
    public var locked: Bool?

    public init(awake: Bool? = nil, awakeStopped: String? = nil, battery: Double? = nil, charging: Bool? = nil,
                minutesLeft: Int? = nil, batteryFloor: Double? = nil, hot: Bool? = nil, vpn: String? = nil,
                vpnName: String? = nil, killSwitch: Bool? = nil, control: Bool? = nil, internet: Bool? = nil,
                locked: Bool? = nil) {
        self.awake = awake; self.awakeStopped = awakeStopped; self.battery = battery; self.charging = charging
        self.minutesLeft = minutesLeft; self.batteryFloor = batteryFloor; self.hot = hot; self.vpn = vpn
        self.vpnName = vpnName; self.killSwitch = killSwitch; self.control = control
        self.internet = internet; self.locked = locked
    }

    public static let vpnOff = "off"
    public static let vpnConnecting = "connecting"
    public static let vpnOn = "on"
    public static let vpnFailed = "failed"

    /// `awakeStopped`: the battery limit, or the Mac running hot.
    public static let stoppedBattery = "battery"
    public static let stoppedHeat = "heat"
}

/// Something that happened on the Mac, for the phone's timeline. `title` and
/// `detail` are written by the Mac, ready to show; `kind` picks the icon.
public struct MacEvent: Codable, Equatable, Sendable {
    /// Unix seconds.
    public var t: Double
    /// `awake`, `vpn`, `link`, `power`, `sleep`, `shell`, `asked` or `answered`; a phone shows others plainly.
    public var kind: String
    public var title: String
    public var detail: String?
    /// The shell session it's about, if any.
    public var session: String?
    /// Something went wrong or less safe (a VPN drop, a limit stopping Keep awake).
    public var warning: Bool?

    public init(t: Double, kind: String, title: String, detail: String? = nil, session: String? = nil, warning: Bool? = nil) {
        self.t = t; self.kind = kind; self.title = title; self.detail = detail; self.session = session; self.warning = warning
    }

    /// How far back a Mac keeps events, and the most one `eventList` carries (the newest).
    public static let kept: TimeInterval = 7 * 86_400
    public static let maxPerList = 500

    public static let kindAwake = "awake"
    public static let kindVPN = "vpn"
    public static let kindLink = "link"
    public static let kindPower = "power"
    public static let kindSleep = "sleep"
    public static let kindShell = "shell"
    public static let kindAsked = "asked"
    public static let kindAnswered = "answered"
}

/// The Mac's battery at a moment, for the timeline's battery line.
public struct BatterySample: Codable, Equatable, Sendable {
    /// Unix seconds.
    public var t: Double
    /// 0 to 1.
    public var level: Double
    public var charging: Bool?

    public init(t: Double, level: Double, charging: Bool? = nil) { self.t = t; self.level = level; self.charging = charging }

    /// One sample every 5 minutes at most; a list carries at most a day's worth past `since`.
    public static let interval: TimeInterval = 300
    public static let maxPerList = 600
}

/// A change a phone asked the Mac for.
public enum MacControl: Equatable, Sendable {
    case awake(Bool)
    case vpn(Bool)
    /// Lock the Mac's screen. There is no unlocking from a phone.
    case lock
}

/// Which peers may reach the shell, and which of the Mac's addresses a phone
/// is told about: private networks, loopback, link-local and Tailscale only
/// (plus, for peers, global IPv6 addresses on the Mac's own links).
public enum ShellAddressPolicy {
    private enum Kind { case none, loopback, linkLocal, tailscale, other }

    public static func isAllowed(_ host: String) -> Bool { classify(host) != .none }

    /// `isAllowed`, or a global IPv6 peer inside `onLinkPrefixes`: the /64s
    /// the Mac has a global address in itself (`onLinkPrefixes(of:)`), so a
    /// neighbour on an IPv6-only LAN gets in and the rest of the internet does not.
    public static func isAllowed(_ host: String, onLinkPrefixes: Set<Data>) -> Bool {
        if isAllowed(host) { return true }
        guard !onLinkPrefixes.isEmpty, let prefix = globalPrefix(host) else { return false }
        return onLinkPrefixes.contains(prefix)
    }

    /// In an overlay network's range: 100.64.0.0/10 (Tailscale, NetBird and
    /// Headscale number their peers there) or Tailscale's fd7a:115c:a1e0::/48.
    public static func isOverlay(_ host: String) -> Bool { classify(host) == .tailscale }

    /// One of the Mac's own addresses, with the interface it is on.
    public struct LocalAddress: Equatable, Sendable {
        public var address: String
        /// The BSD name ("en0", "utun4").
        public var interface: String
        /// The interface is point-to-point (IFF_POINTOPOINT): a tunnel, not a link with neighbours.
        public var isPointToPoint: Bool

        public init(address: String, interface: String, isPointToPoint: Bool) {
            self.address = address; self.interface = interface; self.isPointToPoint = isPointToPoint
        }

        /// An overlay-range address on a tunnel (a point-to-point `utun`), as
        /// Tailscale's, NetBird's and Headscale's clients set up. The same
        /// range on a physical interface is carrier-grade NAT handed out by
        /// the network, shared with the carrier's other customers.
        public var isOverlayTunnel: Bool {
            isPointToPoint && interface.hasPrefix("utun") && ShellAddressPolicy.isOverlay(address)
        }
    }

    /// `isAllowed(host, onLinkPrefixes:)` for a peer reaching this Mac, whose
    /// own addresses are `localAddresses`, except that an overlay-range peer
    /// is let in only while the Mac has an overlay address of that family on
    /// a tunnel (`LocalAddress.isOverlayTunnel`). 100.64.0.0/10 is also
    /// carrier-grade NAT space: without an overlay tunnel on the Mac, a peer
    /// from it is the carrier's network, not the owner's, even when the Mac
    /// holds a carrier-grade NAT address of its own on Wi-Fi or Ethernet.
    public static func isAllowedPeer(_ host: String, localAddresses: @autoclosure () -> [LocalAddress],
                                     onLinkPrefixes: @autoclosure () -> Set<Data>) -> Bool {
        if isOverlay(host) {
            let v4 = IPv4Address(bare(host)) != nil
            return localAddresses().contains { $0.isOverlayTunnel && (IPv4Address(bare($0.address)) != nil) == v4 }
        }
        return isAllowed(host) || isAllowed(host, onLinkPrefixes: onLinkPrefixes())
    }

    /// Whether a connection from `peer` that arrived on the Mac's address
    /// `local` may go on: an overlay peer must have come in on one of the
    /// Mac's overlay tunnel addresses among `localAddresses`, not on a LAN
    /// (or carrier-grade NAT) address where anyone on that network could
    /// claim a 100.64.0.0/10 source. An overlay peer whose `local` is unknown
    /// is refused; any other peer is up to `isAllowedPeer` alone.
    public static func arrivedOnItsNetwork(peer: String, local: String?,
                                           localAddresses: @autoclosure () -> [LocalAddress]) -> Bool {
        guard isOverlay(peer) else { return true }
        guard let local else { return false }
        let arrival = bare(local)
        return localAddresses().contains { $0.isOverlayTunnel && bare($0.address) == arrival }
    }

    /// The /64 prefixes of the global unicast IPv6 addresses (2000::/3) among `addresses`.
    public static func onLinkPrefixes(of addresses: [String]) -> Set<Data> {
        Set(addresses.compactMap(globalPrefix))
    }

    /// The first 8 bytes of a global unicast IPv6 address; nil for anything else.
    private static func globalPrefix(_ host: String) -> Data? {
        guard let v6 = IPv6Address(bare(host)) else { return nil }
        let raw = v6.rawValue
        guard raw.count == 16, raw[raw.startIndex] & 0xE0 == 0x20 else { return nil }
        return Data(raw.prefix(8))
    }

    private static func bare(_ host: String) -> String {
        host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
    }

    /// Allowed addresses worth dialing, deduplicated, with Tailscale last.
    public static func advertisable(_ addresses: [String]) -> [String] {
        var seen = Set<String>()
        let kept = addresses.filter { host in
            switch classify(host) {
            case .other, .tailscale: return seen.insert(host).inserted
            default: return false
            }
        }
        return kept.filter { classify($0) == .other } + kept.filter { classify($0) == .tailscale }
    }

    private static func classify(_ host: String) -> Kind {
        let bare = bare(host)
        if let v4 = IPv4Address(bare) {
            let b = [UInt8](v4.rawValue)
            switch (b[0], b[1]) {
            case (127, _): return .loopback
            case (169, 254): return .linkLocal
            case (100, 64...127): return .tailscale
            case (10, _), (192, 168): return .other
            case (172, 16...31): return .other
            default: return .none
            }
        }
        if let v6 = IPv6Address(bare) {
            let b = [UInt8](v6.rawValue)
            if b == [UInt8](repeating: 0, count: 15) + [1] { return .loopback }
            if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return .linkLocal }
            if b.starts(with: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0]) { return .tailscale }
            if b[0] & 0xFE == 0xFC { return .other }
        }
        return .none
    }
}
