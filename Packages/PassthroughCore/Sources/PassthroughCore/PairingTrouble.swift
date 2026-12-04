import Foundation

/// Computers that told this phone they hold a different pairing for this
/// device than the one it proved (`ControlEnvelope.pairingReplaced`). A
/// computer keeps one pairing per device, so pairing Passthrough and
/// Passthrough Remote on one device with one computer replaces the other's.
/// Only that message counts: a connection that drops or fails is never
/// noted. The computer can't prove the message (it holds another key), so
/// this is only a note for the app to show: nothing about pairing reads it,
/// and forgetting a computer from it asks first. Kept in the app group's defaults, since the service may run in the
/// tunnel extension. Cleared when that computer proves its pairing or pairs again.
public struct PairingTrouble: Sendable {
    static let key = "PTPairingNotTaken"
    private nonisolated(unsafe) let defaults: UserDefaults

    public init(defaults: UserDefaults) { self.defaults = defaults }

    /// The app group's, shared by the app and its extension.
    public static var group: PairingTrouble {
        PairingTrouble(defaults: UserDefaults(suiteName: PassthroughProtocol.appGroup) ?? .standard)
    }

    /// IDs of the computers that said so.
    public var clientIDs: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    public func note(_ clientID: String) {
        var ids = clientIDs
        if ids.insert(clientID).inserted { defaults.set(ids.sorted(), forKey: Self.key) }
    }

    public func clear(_ clientID: String) {
        var ids = clientIDs
        if ids.remove(clientID) != nil { defaults.set(ids.sorted(), forKey: Self.key) }
    }

    public func clearAll() { defaults.removeObject(forKey: Self.key) }

    /// What the app says under such a computer.
    public static func note(computer: String, device: String) -> String {
        "\(computer) says it no longer accepts this app's pairing: another Passthrough app on this \(device) paired with it since, and a computer keeps one pairing for each \(device)."
    }

    /// How to get the pairing back.
    public static func fix(computer: String, device: String) -> String {
        "To pair again: on \(computer), forget this \(device) in Passthrough's settings. Here, forget \(computer). Then plug in the cable with this app open and pair."
    }
}
