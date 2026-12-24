import Foundation
import ActivityKit
import PassthroughCore

/// The Mac as the app last saw it, for the widget: written by the app (it
/// alone can reach the Mac), read by the widget extension. Nothing secret:
/// no session output, no keys. It lives in an app group of its own, so the
/// widget isn't in the group whose Keychain holds the pairing secrets.
struct MacSnapshot: Codable, Equatable {
    /// Which Mac it is, so another Mac's last state is never shown as this one's.
    var macID: String?
    var macName: String
    var reachable: Bool
    var awake: Bool
    /// When Keep awake's battery limit will be reached, at the rate then.
    var awakeUntil: Date?
    var battery: Double?
    var charging: Bool
    var vpnOn: Bool
    var runningShells: Int
    /// Sessions waiting on a question.
    var waiting: Int
    /// When the Mac last answered with this.
    var updatedAt: Date
    /// Its running shells for the medium and large widget, those needing you first, at most
    /// `maxShells`. Names and places only: never output, nor the question a shell is waiting on.
    /// Nil in a snapshot from before the widget listed shells.
    var shells: [Shell]? = nil

    /// A running shell as the widget lists it.
    struct Shell: Codable, Equatable, Identifiable {
        var id: String
        /// As this phone shows it: the name given here, else the Mac's title.
        var name: String
        /// Quiet on a question ("needs you").
        var asking: Bool
        /// Its project and branch ("passthrough · main"), when the Mac said.
        var place: String?
    }

    static let maxShells = 6

    /// The running sessions as the widget lists them: those needing you first, then the newest.
    /// Ordered by start, not by output, so a busy shell doesn't reload the widget at every line.
    static func shells(_ sessions: [ShellSessionInfo], name: (ShellSessionInfo) -> String) -> [Shell] {
        sessions.filter(\.running)
            .sorted { ($0.isAsking ? 1 : 0, $0.startedAt) > ($1.isAsking ? 1 : 0, $1.startedAt) }
            .prefix(maxShells)
            .map { session in
                let place = session.place.map { [$0.project, $0.branch].compactMap { $0 }.joined(separator: " · ") }
                return Shell(id: session.id, name: name(session), asking: session.isAsking, place: place)
            }
    }

    /// The widget's own app group: the app is in it and the main one, the widget in this one only.
    static let appGroup = PassthroughProtocol.appGroup + ".widget"
    /// The Home Screen widget's kind, for reloading it.
    static let widgetKind = "MacWidget"
    /// Past this without word from the Mac, the widget and Live Activity say when they last heard.
    static let staleAfter: TimeInterval = 3600

    private static let key = "macSnapshot"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroup) }

    static func load() -> MacSnapshot? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(MacSnapshot.self, from: $0) }
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { Self.defaults?.set(data, forKey: Self.key) }
    }

    /// Every paired Mac's, by Mac ID, for a widget set to show one Mac: the app writes each
    /// Mac it hears from (the selected one and those it watches).
    private static let byMacKey = "macSnapshotsByMac"
    /// The paired Macs, for choosing one in the widget's settings.
    private static let pairedKey = "widgetPairedMacs"

    static func load(macID: String) -> MacSnapshot? { loadByMac()[macID] }

    static func loadByMac() -> [String: MacSnapshot] {
        defaults?.data(forKey: byMacKey).flatMap { try? JSONDecoder().decode([String: MacSnapshot].self, from: $0) } ?? [:]
    }

    static func saveByMac(_ snapshots: [String: MacSnapshot]) {
        if let data = try? JSONEncoder().encode(snapshots) { defaults?.set(data, forKey: byMacKey) }
    }

    /// A paired Mac as the widget's settings list it.
    struct PairedMac: Codable, Equatable {
        var id: String
        var name: String
    }

    static func pairedMacs() -> [PairedMac] {
        defaults?.data(forKey: pairedKey).flatMap { try? JSONDecoder().decode([PairedMac].self, from: $0) } ?? []
    }

    static func setPairedMacs(_ macs: [PairedMac]) {
        if let data = try? JSONEncoder().encode(macs) { defaults?.set(data, forKey: pairedKey) }
    }

    static func clear() {
        for key in [key, byMacKey, pairedKey] { defaults?.removeObject(forKey: key) }
    }

    /// The copy written to the main group before the widget had its own; the app drops it.
    static func removeLegacy() { UserDefaults(suiteName: PassthroughProtocol.appGroup)?.removeObject(forKey: key) }
}

/// The Live Activity turning Keep awake on from this phone starts: the Mac's awake time counts down on
/// its own; shells and "needs you" are as of the app's last look. No session
/// title or output: it shows on the Lock Screen.
struct MacActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var awakeUntil: Date?
        var charging: Bool
        var vpnOn: Bool
        var runningShells: Int
        /// A session waiting on a question, for Open.
        var waitingSession: String?
        /// When the Mac last answered with this.
        var updatedAt: Date
        /// The app can't reach the Mac now: this is as it last said.
        var reachable = true
    }

    var macName: String
    var startedAt: Date
    /// The Mac Keep awake was turned on for; the activity stays with it however the app's selection changes.
    /// Nil only for an activity an older version started.
    var macID: String?
}
