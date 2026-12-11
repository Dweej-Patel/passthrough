import AppKit
import Foundation

/// While another Mac's screen window has the keyboard, this Mac's own system shortcuts (⌃← and ⌃→ for desktops,
/// ⌃↑ for Mission Control, ⌘Space, ⌘Tab) are turned off, so those keys reach the window and go to the other Mac,
/// as Windows App and virtual machines do. Everything else is left as it is: the window still lets go of the
/// keyboard when it's clicked away from. A PC's screen window doesn't ask for this: its ⌘Tab stays on this Mac.
///
/// It's the window server's global hot key mode (private, as those apps use it). The mode belongs to this app's
/// connection: if the app quits or crashes with it off, the window server turns the shortcuts back on.
///
/// The switch (the screen window's toolbar, Settings ▸ Macros) takes effect at once, even while a window has them.
@MainActor
enum SystemShortcutCapture {
    static let defaultsKey = "screenCapturesSystemShortcuts"

    /// On unless turned off (the screen window's toolbar, Settings ▸ Macros).
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The view that has the keyboard and wants them off; they're off while it's set and the switch is on.
    private static weak var owner: AnyObject?

    /// `view` wants them off (true) or no longer needs them off (false).
    static func set(_ capture: Bool, for view: AnyObject) {
        watchSwitch()
        if capture {
            owner = view
        } else if owner === view {
            owner = nil
        }
        apply(off: owner != nil && enabled)
    }

    /// The switch flipped while a window may have them: on or off now, not at the next click.
    private static var switchObserver: NSObjectProtocol?
    private static func watchSwitch() {
        guard switchObserver == nil else { return }
        switchObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { apply(off: owner != nil && enabled) }
        }
    }

    private static var isOff = false

    private static func apply(off: Bool) {
        guard off != isOff, let connection = mainConnection, let setMode else { return }
        // 2: kCGSGlobalHotKeyDisableExceptUniversalAccess (accessibility's own shortcuts stay on); 0: enabled.
        if setMode(connection(), off ? 2 : 0) == 0 { isOff = off }
    }

    private typealias ConnectionFunction = @convention(c) () -> Int32
    private typealias SetModeFunction = @convention(c) (Int32, Int32) -> Int32

    /// RTLD_DEFAULT: every image loaded (SkyLight, through AppKit).
    private static let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
    private static let mainConnection: ConnectionFunction? = dlsym(everywhere, "CGSMainConnectionID")
        .map { unsafeBitCast($0, to: ConnectionFunction.self) }
    private static let setMode: SetModeFunction? = dlsym(everywhere, "CGSSetGlobalHotKeyOperatingMode")
        .map { unsafeBitCast($0, to: SetModeFunction.self) }
}
