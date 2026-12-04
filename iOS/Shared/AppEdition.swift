import Foundation

/// Which app this is: Passthrough, or Passthrough Remote (the App Store app,
/// built with `PT_REMOTE`). Remote is a remote for your Mac or PC only: it
/// never shares this device's internet, and the code for that (the packet
/// tunnel, the proxy, the iPad's "Internet through iPhone") isn't in it.
enum AppEdition {
    #if PT_REMOTE
    static let isRemote = true
    static let appName = "Passthrough Remote"
    /// Ends the app lock's footnote.
    static let lockNote = ""
    #else
    static let lockNote = " Locking the app never stops sharing: your Mac stays online."

    static let isRemote = false
    static let appName = "Passthrough"
    #endif
}
