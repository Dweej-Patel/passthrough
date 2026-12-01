#if os(macOS)
import AppKit
import CoreGraphics
import PassthroughCore

/// The Mac's own displays a phone can ask to see: `MacDisplays`, or a test's.
protocol DisplayListing: AnyObject, Sendable {
    @MainActor func list() -> [ScreenVideoWire.Display]
}

/// The displays connected to this Mac, the main one first: not one made for
/// a phone (`DeviceDisplay`), nor one that mirrors another (it shows the same
/// picture, and can't be captured by itself). Displays mirroring this view's
/// own phone display are listed: asked for, that display goes and they are
/// themselves again. Ones mirroring another view's phone display are not:
/// this view can't end that.
final class MacDisplays: DisplayListing {
    /// This view's display made for the phone (`ScreenVideoStreamer`'s).
    private let device: DeviceDisplay?

    init(device: DeviceDisplay?) { self.device = device }

    @MainActor func list() -> [ScreenVideoWire.Display] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        // Also the one this view just closed: the streamer lists them right after closing it, while
        // the Mac's own may still mirror it.
        let own = Self.choosable(Array(ids.prefix(Int(count))), phoneDisplay: device?.recentID,
                                 vendor: { CGDisplayVendorNumber($0) }, mirrors: { CGDisplayMirrorsDisplay($0) })
        let main = CGMainDisplayID()
        var names: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID { names[id] = screen.localizedName }
        }
        var used: [String: Int] = [:]
        return own.sorted { ($0 == main ? 0 : 1, $0) < ($1 == main ? 0 : 1, $1) }.enumerated().map { index, id in
            var name = names[id] ?? (CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display \(index + 1)")
            // Two of the same monitor: told apart by number.
            used[name, default: 0] += 1
            if let nth = used[name], nth > 1 { name += " (\(nth))" }
            return ScreenVideoWire.Display(id: id, name: name, main: id == main)
        }
    }

    /// Of `ids`, the ones a phone may choose: not a phone's display (`vendor` is
    /// `DeviceDisplay.vendor`), and mirroring nothing, or only `phoneDisplay`: this
    /// view's own (or the one it just closed), which it closes before showing one of them. One mirroring another
    /// view's phone display would show that phone's desktop, which this view can't end.
    static func choosable(_ ids: [CGDirectDisplayID], phoneDisplay: CGDirectDisplayID?,
                          vendor: (CGDirectDisplayID) -> UInt32,
                          mirrors: (CGDirectDisplayID) -> CGDirectDisplayID) -> [CGDirectDisplayID] {
        ids.filter { id in
            guard id != 0, vendor(id) != DeviceDisplay.vendor else { return false }
            let mirrored = mirrors(id)
            return mirrored == kCGNullDirectDisplay || (phoneDisplay != nil && mirrored == phoneDisplay)
        }
    }
}
#endif
