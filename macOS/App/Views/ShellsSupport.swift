import SwiftUI
import AppKit
import PassthroughCore

extension ShellPlace {
    /// "~/coding/passthrough".
    var shortDirectory: String { (directory as NSString).abbreviatingWithTildeInPath }
}

// MARK: - The app, in the Dock

/// The app has no Dock icon or menu bar of its own. While a window that is
/// worked in (Shells, a PC's screen) is open it takes both, so it is in the
/// app switcher and its menus are there; when the last one closes it goes back.
@MainActor
enum DockPresence {
    private static var count = 0

    static func opened() {
        count += 1
        if count == 1 { NSApp.setActivationPolicy(.regular) }
    }

    static func closed() {
        count = max(0, count - 1)
        if count == 0 {
            NSApp.dockTile.badgeLabel = nil
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

// MARK: - Asking before ending

/// "End coding?" as a sheet the keyboard answers: Return ends, Esc cancels,
/// and Tab moves between the two (then Return or Space presses the one it's on),
/// whether or not the Mac's Keyboard Navigation setting is on.
@MainActor
enum EndShellsAlert {
    static func ask(title: String, message: String, confirm: String, then end: @escaping @MainActor () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let confirmButton = alert.addButton(withTitle: confirm)
        confirmButton.hasDestructiveAction = true
        confirmButton.keyEquivalent = "\r"
        alert.addButton(withTitle: "Cancel")

        let buttons = alert.buttons
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window else { return event }
            let focused = buttons.firstIndex { $0 === alert.window.firstResponder }
            switch event.keyCode {
            case 48:   // Tab, and Shift-Tab back
                let step = event.modifierFlags.contains(.shift) ? buttons.count - 1 : 1
                alert.window.makeFirstResponder(buttons[((focused ?? buttons.count - 1) + step) % buttons.count])
                return nil
            case 36, 76:   // Return, Enter: the button Tab moved to, else the one that ends them.
                           // Not left to its key equivalent: macOS takes that away from a destructive button.
                guard !event.isARepeat else { return nil }
                buttons[focused ?? 0].performClick(nil)
                return nil
            default:
                return event
            }
        }
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if let monitor { NSEvent.removeMonitor(monitor) }
            if response == .alertFirstButtonReturn { end() }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }
}

// MARK: - The Shell menu

/// What the Shell menu does to the Shells window in front.
struct ShellsActions {
    var count: Int
    var selected: Int
    var step: (Int) -> Void
    var jump: (Int) -> Void
    var rename: () -> Void
    var copyPath: () -> Void
    var showInFinder: () -> Void
    var openInTerminal: () -> Void
    var end: () -> Void
    var hasFolder: Bool
}

struct ShellsActionsKey: FocusedValueKey {
    typealias Value = ShellsActions
}

extension FocusedValues {
    var shells: ShellsActions? {
        get { self[ShellsActionsKey.self] }
        set { self[ShellsActionsKey.self] = newValue }
    }
}

/// The menu bar's Shell menu, there while the app is in the Dock.
struct ShellsCommands: Commands {
    @FocusedValue(\.shells) private var actions

    var body: some Commands {
        CommandMenu("Shell") {
            Button("Next Shell") { actions?.step(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled((actions?.count ?? 0) < 2)
            Button("Previous Shell") { actions?.step(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled((actions?.count ?? 0) < 2)
            Divider()
            ForEach(1...9, id: \.self) { number in
                Button("Shell \(number)") { actions?.jump(number - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                    .disabled((actions?.count ?? 0) < number)
            }
            Divider()
            Group {
                Button("Rename…") { actions?.rename() }
                Button("Copy Folder Path") { actions?.copyPath() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                    .disabled(actions?.hasFolder != true)
                Button("Show Folder in Finder") { actions?.showInFinder() }
                    .disabled(actions?.hasFolder != true)
                Button("Open in Terminal App") { actions?.openInTerminal() }
                    .keyboardShortcut("o", modifiers: .command)
            }
            .disabled(actions?.selected != 1)
            Divider()
            Button((actions?.selected ?? 0) > 1 ? "End \(actions?.selected ?? 0) Shells…" : "End Shell…") { actions?.end() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled((actions?.selected ?? 0) == 0)
        }
    }
}

// MARK: - The list's highlight

/// Turns off the list's own selection highlight, which is the app's accent
/// colour at full strength; the rows draw a quiet grey one instead. Put behind
/// the list: it finds the table the list is made of.
struct QuietListSelection: NSViewRepresentable {
    func makeNSView(context: Context) -> Finder { Finder() }
    func updateNSView(_ view: Finder, context: Context) { view.apply() }

    final class Finder: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func apply() {
            // The nearest thing above this view that holds a table holds the list's.
            var above = superview
            while let view = above {
                if let table = Self.table(in: view) {
                    if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                    return
                }
                above = view.superview
            }
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = table(in: child) { return table }
            }
            return nil
        }
    }
}
