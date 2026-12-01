#if os(macOS)
import AppKit
import CoreGraphics
import PassthroughCore

/// The Mac's own displays a phone can ask to see: `MacDisplays`, or a test's.
protocol DisplayListing: AnyObject, Sendable {
    @MainActor func list() -> [ScreenVideoWire.Display]
}

/// The displays connected to this Mac, the main one first: not the one made for
/// a phone (`DeviceDisplay`), nor one that mirrors another of the Mac's own
/// (it shows the same picture, and can't be captured by itself). Displays
/// mirroring the phone's are listed: asked for, the phone's display goes and
/// they are themselves again.
final class MacDisplays: DisplayListing {
    @MainActor func list() -> [ScreenVideoWire.Display] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        let own = ids.prefix(Int(count)).filter { id in
            guard id != 0, CGDisplayVendorNumber(id) != DeviceDisplay.vendor else { return false }
            let mirrored = CGDisplayMirrorsDisplay(id)
            return mirrored == kCGNullDirectDisplay || CGDisplayVendorNumber(mirrored) == DeviceDisplay.vendor
        }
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
}
#endif
