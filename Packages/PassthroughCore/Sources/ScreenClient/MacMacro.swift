import Foundation
import PassthroughCore

/// A named list of things to do on another Mac whose screen a Mac window shows: keys this Mac keeps for
/// itself (⌃→ moves this Mac's Spaces, not the other's), text, the 🌐 key that starts dictation. Run from the
/// window's Macros menu or its toolbar; made in Settings ▸ Macros.
public struct MacMacro: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var steps: [MacMacroStep]
    /// Also a button of its own at the top of the window, not only in the Macros menu.
    public var inToolbar: Bool

    public init(id: UUID = UUID(), name: String, steps: [MacMacroStep], inToolbar: Bool = false) {
        self.id = id
        self.name = name
        self.steps = steps
        self.inToolbar = inToolbar
    }

    /// What it does, short: "⌃→", "🌐 🌐", "Type “hello”, ↩".
    public var summary: String {
        steps.isEmpty ? "Does nothing yet" : steps.map(\.summary).joined(separator: ", ")
    }

    /// What a new Mac starts with: the Mac's own shortcuts for Spaces and Mission Control (which this Mac
    /// would otherwise take for itself), Spotlight, and dictation.
    public static let starters: [MacMacro] = [
        MacMacro(name: "Previous Desktop", steps: [.shortcut(key: RFBKeys.left, modifiers: .control)], inToolbar: true),
        MacMacro(name: "Next Desktop", steps: [.shortcut(key: RFBKeys.right, modifiers: .control)], inToolbar: true),
        MacMacro(name: "Mission Control", steps: [.shortcut(key: RFBKeys.up, modifiers: .control)]),
        MacMacro(name: "App Windows", steps: [.shortcut(key: RFBKeys.down, modifiers: .control)]),
        MacMacro(name: "Spotlight", steps: [.shortcut(key: MacMacroKey.space, modifiers: .command)]),
        // The Mac's Dictation shortcut "Press 🌐 Twice" (System Settings ▸ Keyboard ▸ Dictation).
        MacMacro(name: "Dictation", steps: [.globe, .globe]),
    ]
}

public enum MacMacroStep: Codable, Equatable, Sendable {
    /// One key pressed and let go with modifiers held around it (`key` is an X keysym, as `ScreenVideoWire.key`).
    case shortcut(key: UInt32, modifiers: ScreenVideoWire.Modifiers)
    /// Typed as is; a newline presses Return.
    case text(String)
    /// The 🌐 (Fn) key pressed and let go.
    case globe
    /// A pause before the next step, for something on the other Mac to open.
    case wait(milliseconds: Int)

    public static let longestWait = 10_000

    public var summary: String {
        switch self {
        case let .shortcut(key, modifiers): MacMacroKey.label(key, modifiers: modifiers)
        case let .text(text):
            "Type “\(text.count > 24 ? text.prefix(24) + "…" : text)”"
                .replacingOccurrences(of: "\n", with: " ↩ ")
        case .globe: "🌐"
        case let .wait(milliseconds): String(format: "wait %.1f s", Double(milliseconds) / 1000)
        }
    }
}

/// Keys a macro can press: the ones the other Mac posts (`InputInjector.keyCode`), with their names.
public enum MacMacroKey {
    public static let space: UInt32 = 0x20

    /// Named keys first, then letters, digits and punctuation, as the step editor lists them.
    public static let named: [(key: UInt32, name: String)] = {
        var keys: [(UInt32, String)] = [
            (RFBKeys.left, "←"), (RFBKeys.right, "→"), (RFBKeys.up, "↑"), (RFBKeys.down, "↓"),
            (space, "Space"), (RFBKeys.returnKey, "Return ↩"), (RFBKeys.tab, "Tab ⇥"), (RFBKeys.escape, "Escape ⎋"),
            (RFBKeys.backspace, "Delete ⌫"), (RFBKeys.delete, "Forward Delete ⌦"),
            (RFBKeys.home, "Home ↖"), (RFBKeys.end, "End ↘"), (RFBKeys.pageUp, "Page Up ⇞"), (RFBKeys.pageDown, "Page Down ⇟"),
        ]
        keys += (1...12).map { (RFBKeys.function($0), "F\($0)") }
        return keys
    }()

    public static let characters: [UInt32] = Array("abcdefghijklmnopqrstuvwxyz0123456789`-=[]\\;',./").map { $0.unicodeScalars.first!.value }

    /// "⌃⌥⇧⌘" order, as the Mac's menus write them.
    public static func label(_ key: UInt32, modifiers: ScreenVideoWire.Modifiers) -> String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + name(key)
    }

    public static func name(_ key: UInt32) -> String {
        if let named = named.first(where: { $0.key == key }) {
            // The symbol when it has one: "Return ↩" is "↩".
            return String(named.name.split(separator: " ").last ?? Substring(named.name))
        }
        guard let scalar = Unicode.Scalar(key) else { return "?" }
        return String(Character(scalar)).uppercased()
    }
}

/// What runs a macro: the screen stream's keys, text and 🌐 key.
@MainActor
public protocol MacMacroTarget: AnyObject {
    func key(_ keysym: UInt32, modifiers: ScreenVideoWire.Modifiers)
    func text(_ text: String)
    func function(_ down: Bool)
}

public enum MacMacroRunner {
    /// Between steps. The other Mac types keys and text in order, but the 🌐 key goes straight through
    /// (`ScreenVideoStreamer`), so a step after typing waits for the typing to be done.
    public static let stepGap = 0.06
    /// How long 🌐 is held for a press: long enough to count as one, short enough for two to be a double press.
    public static let globeHold = 0.04
    /// The other Mac types this many bytes of text a second (`TypingPacer.rate`).
    static let typingRate = 8192.0

    /// Runs `macro` on `target`, step by step; stops when the task is cancelled (the window closed).
    @MainActor
    public static func run(_ macro: MacMacro, on target: MacMacroTarget,
                           sleep: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) async {
        for (index, step) in macro.steps.enumerated() {
            if Task.isCancelled { return }
            var after = stepGap
            switch step {
            case let .shortcut(key, modifiers):
                target.key(key, modifiers: modifiers)
            case let .text(text):
                target.text(text)
                after = max(stepGap, Double(text.utf8.count) / typingRate)
            case .globe:
                target.function(true)
                do { try await sleep(globeHold) } catch { target.function(false); return }
                target.function(false)
            case let .wait(milliseconds):
                after = Double(min(max(milliseconds, 0), MacMacroStep.longestWait)) / 1000
            }
            guard index < macro.steps.count - 1 else { return }
            do { try await sleep(after) } catch { return }
        }
    }
}
