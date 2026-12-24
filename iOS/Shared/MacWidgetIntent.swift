import AppIntents
import WidgetKit

/// The Mac widget's one setting: which Mac it shows. The app reads it too, to keep
/// watching the Macs widgets show while it's open. Titles and descriptions here are
/// constants: WidgetKit reads them when it lists the widget.
struct MacWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Mac"
    #if PT_REMOTE
    // The App Store refuses an intent description that contains "Mac" (docs/APP_STORE.md).
    static let description = IntentDescription("Choose which computer the widget shows.")
    #else
    static let description = IntentDescription("Choose which Mac the widget shows.")
    #endif
    /// A widget's setting, not something to run from Shortcuts.
    static let isDiscoverable = false

    @Parameter(title: "Mac")
    var mac: MacWidgetMac?

    init() {}

    /// The Mac chosen, or nil to follow the Mac selected in the app.
    var chosenMacID: String? {
        guard let mac, mac.id != MacWidgetMac.followID else { return nil }
        return mac.id
    }
}

/// A Mac to choose in the widget's settings, or "the one selected in the app".
struct MacWidgetMac: AppEntity {
    static let followID = "selected"
    static let follow = MacWidgetMac(id: followID, name: "Selected in the app")

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mac"
    static let defaultQuery = MacWidgetMacQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct MacWidgetMacQuery: EntityQuery {
    /// A Mac no longer paired isn't found: the widget then follows the app's selection.
    func entities(for identifiers: [String]) async throws -> [MacWidgetMac] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [MacWidgetMac] { all() }

    func defaultResult() async -> MacWidgetMac? { .follow }

    private func all() -> [MacWidgetMac] {
        [.follow] + MacSnapshot.pairedMacs().map { MacWidgetMac(id: $0.id, name: $0.name) }
    }
}
