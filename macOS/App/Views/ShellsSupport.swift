import SwiftUI
import AppKit
import Darwin

// MARK: - Where a shell is

/// The folder a shell is in, and the checkout and branch around it, read from
/// the shell's process and the checkout's own files: nothing is run.
struct ShellPlace: Equatable {
    /// The shell's working directory.
    var directory: String
    /// What its shells are listed under: the main checkout's path (the same
    /// for every worktree of it), or the folder itself outside a checkout.
    var group: String
    /// The checkout's folder name ("passthrough"), or the folder's.
    var project: String
    /// The branch checked out, or the start of the commit when detached.
    var branch: String?
    /// The worktree's folder name, in a linked worktree.
    var worktree: String?

    /// "~/coding/passthrough".
    var shortDirectory: String { (directory as NSString).abbreviatingWithTildeInPath }

    static func of(processID: Int32) -> ShellPlace? {
        workingDirectory(of: processID).map(at)
    }

    static func at(_ directory: String) -> ShellPlace {
        let home = NSHomeDirectory()
        let name = directory == home ? "Home" : (directory as NSString).lastPathComponent
        var place = ShellPlace(directory: directory, group: directory, project: name.isEmpty ? "/" : name)
        var folder = URL(fileURLWithPath: directory).standardizedFileURL
        // A checkout of the home folder itself (dotfiles) isn't a project every shell belongs to.
        while folder.path != "/", folder.path != home {
            if let found = checkout(at: folder) {
                place.group = found.main.path
                place.project = found.main.lastPathComponent
                place.branch = found.branch
                place.worktree = found.linked ? folder.lastPathComponent : nil
                break
            }
            folder.deleteLastPathComponent()
        }
        return place
    }

    /// The checkout whose top is `folder`: `.git` is a folder in the main one
    /// and, in a linked worktree, a file pointing into the main one's.
    private static func checkout(at folder: URL) -> (main: URL, branch: String?, linked: Bool)? {
        let dotGit = folder.appendingPathComponent(".git")
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isFolder) else { return nil }
        if isFolder.boolValue { return (folder, branch(in: dotGit), false) }
        guard let text = try? String(contentsOf: dotGit, encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let pointer = text.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        let gitFolder = URL(fileURLWithPath: pointer, relativeTo: folder).standardizedFileURL
        // …/main/.git/worktrees/name is a worktree of main; anything else (a submodule) stands alone.
        let parts = gitFolder.pathComponents
        if parts.count >= 4, parts[parts.count - 2] == "worktrees", parts[parts.count - 3] == ".git" {
            let main = URL(fileURLWithPath: NSString.path(withComponents: Array(parts.dropLast(3))))
            return (main, branch(in: gitFolder), true)
        }
        return (folder, branch(in: gitFolder), false)
    }

    private static func branch(in gitFolder: URL) -> String? {
        guard let head = try? String(contentsOf: gitFolder.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
        let line = head.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
        return line.isEmpty ? nil : String(line.prefix(7))
    }

    private static func workingDirectory(of processID: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(processID, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }
}

// MARK: - What a shell runs

/// The picture beside a shell: what it was started to run, by its first word.
struct ShellProgram: Equatable {
    var symbol: String
    var color: Color

    static func of(title: String) -> ShellProgram {
        let word = title.split(separator: " ").first.map { ($0 as NSString).lastPathComponent.lowercased() } ?? ""
        switch word {
        case "claude", "codex", "gemini", "aider", "opencode", "amp":
            return ShellProgram(symbol: "sparkle", color: Color(red: 0.85, green: 0.47, blue: 0.34))
        case "vim", "nvim", "vi", "nano", "emacs", "hx":
            return ShellProgram(symbol: "pencil.line", color: .green)
        case "git", "lazygit", "gh", "tig":
            return ShellProgram(symbol: "arrow.triangle.branch", color: .orange)
        case "node", "npm", "npx", "yarn", "pnpm", "bun", "deno", "vite":
            return ShellProgram(symbol: "shippingbox.fill", color: Color(red: 0.36, green: 0.62, blue: 0.31))
        case "docker", "kubectl", "k9s", "podman":
            return ShellProgram(symbol: "cube.fill", color: .blue)
        case "ssh", "mosh", "et":
            return ShellProgram(symbol: "network", color: .indigo)
        case "python", "python3", "ipython", "uv", "ruby", "irb", "swift", "cargo", "go", "make", "xcodebuild":
            return ShellProgram(symbol: "chevron.left.forwardslash.chevron.right", color: .teal)
        case "top", "htop", "btop":
            return ShellProgram(symbol: "chart.bar.fill", color: .pink)
        case "tmux", "zellij", "screen":
            return ShellProgram(symbol: "rectangle.split.2x1.fill", color: .purple)
        default:
            return ShellProgram(symbol: "terminal.fill", color: Color(nsColor: .systemGray))
        }
    }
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
            case 36, 76:   // Return, Enter: the button Tab moved to, else the default
                guard let focused else { return event }
                buttons[focused].performClick(nil)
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
