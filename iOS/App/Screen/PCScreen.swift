import Foundation
import PassthroughCore
import RemoteDesktop

/// A PC's screen through its Remote Desktop: shown whenever the Remote Desktop
/// engine is built in (`bash scripts/build-freerdp.sh`). A build without the
/// engine says so, and the PC's shell works as before.
enum PCScreen {
    static var isOn: Bool {
        RemoteDesktop.isAvailable && RemoteDesktop.isEnabled
    }

    /// What a screen row or a refused view says. In a build without the
    /// engine, "not in this build" (the Mac's words), not "not in this version":
    /// the version has it, this build left it out.
    static func copy(_ state: HostScreenState, _ words: HostWords) -> String? {
        if state == .notInThisVersion, words.kind == .windows, !isOn {
            return "\(words.name)'s screen isn't in this build of Passthrough. Its shell works."
        }
        return HostCopy.screen(state, words)
    }
}
