import AppKit
import Foundation

/// While a screen window's picture has the keyboard, the Mac's own system shortcuts (⌃← and ⌃→ for desktops,
/// ⌃↑ for Mission Control, ⌘Space, ⌘Tab) are turned off, so those keys reach the window and go to the other
/// computer, as Windows App and virtual machines do. Everything else is left as it is: the window still lets go
/// of the keyboard when it's clicked away from, and the picture's own shortcuts that stay here still do.
///
/// It's the window server's global hot key mode (private, as those apps use it). The mode belongs to this app's
/// connection: if the app quits or crashes with it off, the window server turns the shortcuts back on.
@MainActor
enum SystemShortcutCapture {
    static let defaultsKey = "screenCapturesSystemShortcuts"

    /// On unless turned off in Settings ▸ Macros.
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// The view that has them now; they're off while it's set.
    private static weak var owner: AnyObject?

    /// `view` wants them off (true) or no longer needs them off (false).
    static func set(_ capture: Bool, for view: AnyObject) {
        if capture, enabled {
            owner = view
            apply(off: true)
        } else if owner === view || owner == nil {
            owner = nil
            apply(off: false)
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

    private static let handle = dlopen(nil, RTLD_NOW)
    private static let mainConnection: ConnectionFunction? = dlsym(handle, "CGSMainConnectionID")
        .map { unsafeBitCast($0, to: ConnectionFunction.self) }
    private static let setMode: SetModeFunction? = dlsym(handle, "CGSSetGlobalHotKeyOperatingMode")
        .map { unsafeBitCast($0, to: SetModeFunction.self) }
}
