import Foundation

/// Constants shared by the iPhone server and the Mac client.
public enum PassthroughProtocol {
    /// Reverse-DNS base of every bundle ID, App Group, keychain service and
    /// log subsystem. Set once as PASSTHROUGH_ID (Config/Identity.xcconfig) and
    /// read from the `PassthroughID` Info.plist key; SwiftPM builds (devserver,
    /// tests) have no such key and get a placeholder.
    public static let identifier: String = {
        if let id = Bundle.main.object(forInfoDictionaryKey: "PassthroughID") as? String { return id }
        // An app or extension missing the key would quietly use another App
        // Group, keychain service and defaults, losing its settings and token.
        // Judged by the bundle's extension, not bundleIdentifier: xctest has one.
        let ext = Bundle.main.bundleURL.pathExtension
        guard ext != "app", ext != "appex" else {
            fatalError("PassthroughID missing from \(Bundle.main.bundlePath) Info.plist; set PASSTHROUGH_ID in Config/Identity.xcconfig")
        }
        return "passthrough.local"
    }()
    /// Bump when the wire protocol changes. 2: the pairing is proved with
    /// HMACs (`ControlAuth`), never by sending the token.
    public static let version = 2
    /// The oldest peer version this side still talks to. A peer at or above it
    /// is accepted even when newer: the newer side keeps talking the older one's
    /// way, or refuses it by its own minimum. Raise it only when this side
    /// drops support for an older peer (an App Store app updates on Apple's
    /// schedule, and people keep older Mac downloads).
    public static let oldestVersion = 2
    /// What a phone offers the computers it pairs with, listed in its `welcome`.
    public enum Offer {
        /// The computer may route its internet through the phone (SOCKS5).
        public static let internet = "internet"
        /// Shells, the screen, and the computer's switches, from the phone.
        public static let remote = "remote"
        /// The full Passthrough app. A phone that sends no list counts as this.
        public static let full = [internet, remote]
    }
    /// SOCKS5 port the iPhone listens on (loopback only, reached over usbmuxd).
    public static let defaultSOCKSPort: UInt16 = 7890
    /// Control channel port (pairing, heartbeat, device status).
    public static let defaultControlPort: UInt16 = 7891
    /// Loopback port the Mac exposes to its own tunnel helper.
    public static let defaultLocalSOCKSPort: UInt16 = 17890
    /// App Group shared between the iOS app and its tunnel extension.
    public static let appGroup = "group.\(PassthroughProtocol.identifier)"
    public static let pairingCodeLifetime: TimeInterval = 300
    /// Wrong codes one control connection may send: the last of them is
    /// answered `locked` and the connection is closed (a new one may try again).
    public static let pairingMaxWrongCodesPerConnection = 3
    /// Wrong codes one pairing code takes, over every connection, before the
    /// phone withdraws it (`code_withdrawn`) and a new one must be shown: a
    /// guesser wins with odds of at most 10 in a million per code shown, and
    /// nothing can hold the right code off (see `PairingRegistry.pair`).
    public static let pairingMaxWrongCodesPerCode = 10
    /// The phone closes a control connection that has not proved a pairing
    /// within this long, unless a pairing code is showing (then it waits for
    /// as long as the code is valid).
    public static let unauthenticatedTimeout: TimeInterval = 10
    /// The phone drops an authenticated Mac silent this long over the cable
    /// (the Mac pings every 5 s and itself gives up after 20 s).
    public static let cableSilenceLimit: TimeInterval = 30
}

/// Newline-delimited JSON envelope used on the control channel.
/// Every message carries a type tag `t`; remaining fields are optional.
public struct ControlEnvelope: Codable, Equatable, Sendable {
    public var t: String
    public var protocolVersion: Int?
    public var clientID: String?
    public var name: String?
    public var code: String?
    /// paired: the new pairing token. Never sent anywhere else.
    public var token: String?
    /// hello, welcome: 32 random bytes, base64, fresh for every connection.
    public var nonce: String?
    /// welcome (the phone's) and auth (the Mac's): the HMAC proving the pairing, base64 (see `ControlAuth`).
    public var proof: String?
    public var reason: String?
    public var paired: Bool?
    public var socksPort: Int?
    public var deviceName: String?
    public var radio: String?
    public var carrier: String?
    public var battery: Double?
    public var hosting: String?
    /// Whether the phone's current network routes IPv6. Absent from older phones.
    public var ipv6: Bool?
    /// status, from an iPad: the iPhone it gets its internet from. Absent otherwise.
    public var internetFrom: String?
    public var activeConnections: Int?
    public var rxBytes: Int64?
    public var txBytes: Int64?
    public var timestamp: Double?
    // Linking the wireless link (see protocol/README.md).
    public var linkKey: String?
    public var certSHA256: String?
    public var phoneID: String?
    public var network: String?
    public var passphrase: String?
    /// hello: how the Mac reaches the phone on this connection, "usb" or
    /// "wireless". A phone can have a wireless link up while the Mac uses the
    /// cable, so only the Mac knows which carries its traffic.
    public var via: String?
    // Granting remote shell access (see protocol/README.md, "Remote shell").
    public var shellKey: String?
    public var shellPort: Int?
    /// shellGrant: addresses a phone can dial the Mac's shell listener on.
    public var addresses: [String]?
    public var macName: String?
    /// shellGrant: the Mac's iroh endpoint id, home relay URL and the relay's token.
    public var irohID: String?
    public var irohRelay: String?
    public var relayToken: String?
    /// shellGrant: names this grant (at most 64 UTF-8 bytes); the phone echoes
    /// it in `shellGranted` so the Mac knows which grant was stored.
    public var grantID: String?
    /// hello, shellGrant: what the host is (`mac`, `windows`); absent from older Macs.
    /// A phone keeps it only from a connection whose pairing is proved.
    public var hostKind: String?
    /// welcome: what the phone offers (`PassthroughProtocol.Offer`). Absent
    /// from older phones and Android, which offer everything.
    public var offers: [String]?

    /// error, from a computer: the phone proved a pairing in its welcome that
    /// isn't the one the computer holds for that device (another app on the
    /// device paired with the computer since). Said just before it hangs up,
    /// so the phone can tell its user; older computers just hang up.
    public static let pairingReplaced = "pairing_replaced"

    /// Whether a phone's `offers` include `offer`; a phone that sends no list offers everything.
    public func phoneOffers(_ offer: String) -> Bool { offers.map { $0.contains(offer) } ?? true }
    /// The longest `grantID` (UTF-8 bytes) a phone echoes.
    public static let maxGrantIDLength = 64

    public init(t: String) { self.t = t }

    public static let hello = "hello"
    public static let welcome = "welcome"
    public static let auth = "auth"
    public static let pair = "pair"
    public static let paired = "paired"
    public static let error = "error"
    public static let ping = "ping"
    public static let pong = "pong"
    public static let status = "status"
    public static let link = "link"
    public static let linked = "linked"
    public static let shellGrant = "shellGrant"
    public static let shellGranted = "shellGranted"
    /// The phone's user turned Passthrough off: it stops right after.
    /// A link that only dropped sends nothing (and resumes if it can).
    public static let goodbye = "goodbye"

    public func encodedLine() throws -> Data {
        var data = try JSONEncoder().encode(self)
        data.append(0x0A)
        return data
    }

    public static func decode(_ line: Data) throws -> ControlEnvelope {
        try JSONDecoder().decode(ControlEnvelope.self, from: line)
    }
}

/// Reasons a pairing attempt can fail, sent back over the control channel.
public enum PairingFailure: String, Sendable, Error {
    case badCode = "bad_code"
    case expired = "expired"
    case notAuthenticated = "not_authenticated"
    case unsupportedVersion = "unsupported_version"
    /// Too many wrong codes on this connection: the phone closes it. The
    /// code still stands for a new connection, unless it was withdrawn.
    case locked = "locked"
    /// Too many wrong codes against this code in all: the phone withdrew it,
    /// and pairing needs a new one shown.
    case codeWithdrawn = "code_withdrawn"
}

/// Snapshot the tunnel extension hands the iOS app on request.
public struct ProviderStats: Codable, Sendable, Equatable {
    public var rx: Int64
    public var tx: Int64
    public var active: Int
    public var totalConnections: Int
    public var macs: [ConnectedMac]
    public var startedAt: Date?
    /// `WirelessLink.macTag` of the Macs whose link is up over the air.
    public var wirelessMacTags: [String]?
    /// What carries the wireless link: "Hotspot", "Peer-to-peer", "USB" or "Wi-Fi network".
    public var wirelessCarrier: String?
    public init(rx: Int64, tx: Int64, active: Int, totalConnections: Int, macs: [ConnectedMac], startedAt: Date?,
                wirelessMacTags: [String]? = nil, wirelessCarrier: String? = nil) {
        self.rx = rx; self.tx = tx; self.active = active; self.totalConnections = totalConnections; self.macs = macs; self.startedAt = startedAt
        self.wirelessMacTags = wirelessMacTags; self.wirelessCarrier = wirelessCarrier
    }

    /// Whether `mac` is connected over the wireless link rather than the cable:
    /// as the Mac said, or for a Mac too old to say, whether a link to it is up.
    public func isWireless(_ mac: ConnectedMac) -> Bool {
        mac.wireless ?? wirelessMacTags?.contains(WirelessLink.macTag(clientID: mac.id)) ?? false
    }

    /// The Macs among the connected clients (`macs` also lists iPads and PCs):
    /// the ones online through this phone.
    public var connectedMacs: [ConnectedMac] { macs.filter { $0.kind != .ipad && $0.hostKind != HostInfo.kindWindows } }
    /// The PCs on the cable: paired, but they don't use this phone's internet.
    public var connectedPCs: [ConnectedMac] { macs.filter { $0.kind != .ipad && $0.hostKind == HostInfo.kindWindows } }
    /// Every computer connected, Mac or PC.
    public var connectedComputers: [ConnectedMac] { macs.filter { $0.kind != .ipad } }
    /// The iPads using this phone's internet over its hotspot.
    public var connectedIPads: [ConnectedMac] { macs.filter { $0.kind == .ipad } }
}

/// Keys the iOS app and extension share through the App Group defaults.
extension PassthroughProtocol {
    /// Shared log file in the App Group container, appended by the app and the extension.
    public static var sharedLogURL: URL? {
        // Under Library/ so `devicectl device copy from` can pull it for diagnostics.
        guard let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?.appendingPathComponent("Library", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("passthrough.log")
    }
}

public enum SharedKeys {
    public static let deviceName = "device.name"
    /// iPad: the name of the iPhone it gets its internet from, for its Macs.
    public static let internetFrom = "device.internetFrom"
    public static let radio = "device.radio"
    public static let carrier = "device.carrier"
    public static let battery = "device.battery"
    public static let cellularOnly = "settings.cellularOnly"
    public static let allowUDP = "settings.allowUDP"
    public static let socksPort = "settings.socksPort"
    public static let controlPort = "settings.controlPort"
    /// `Egress` raw value: which network "cellular only" is using right now.
    public static let egress = "state.egress"
    /// Dial linked Macs over the wireless link too.
    public static let wireless = "settings.wireless"
    /// Let the wireless link use Apple peer-to-peer Wi-Fi as well.
    public static let peerToPeer = "settings.peerToPeer"
    public static let usageMonthRx = "usage.month.rx"
    public static let usageMonthTx = "usage.month.tx"
    public static let usageMonthStart = "usage.month.start"
    public static let usageAllTimeRx = "usage.all.rx"
    public static let usageAllTimeTx = "usage.all.tx"
}
