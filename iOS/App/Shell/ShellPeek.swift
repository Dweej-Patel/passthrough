import SwiftUI
import PassthroughCore
import PassthroughUI

/// A glance at a session from a list: touch and hold its row to see its latest
/// output above what can be done to it, without opening the terminal. The
/// output is the end of the Mac's recording (`transcript` with `tail`), so a
/// peek never attaches: it takes nothing over from another phone and types nothing.
struct ShellPeekView: View {
    let shell: ShellModel
    let session: ShellSessionInfo
    @StateObject private var driver = TerminalDriver(readOnly: true, scrollback: 2_000)
    @State private var replay: [ShellReplayChunk]?
    @State private var failed = false
    /// The host can't send just the end of a session's output (a PC so far): no peek.
    @State private var unavailable = false

    /// How much of the end of a session's output a peek asks for and draws.
    static let tailBytes = 256 * 1024
    /// Small enough that a wide Mac window's session shows most of its width.
    static let minimumFontSize: CGFloat = 5

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.08))
            ZStack {
                if let replay {
                    if Self.hasOutput(replay) {
                        ReplayTerminalHost(driver: driver, replay: replay, minimumFontSize: Self.minimumFontSize, glance: true)
                            .padding(.horizontal, 6)
                            .clipped()
                    } else {
                        message("Nothing printed yet.", icon: "terminal")
                    }
                } else if unavailable {
                    message("Open it to see its latest output.", icon: "terminal")
                } else if failed {
                    message("Couldn't load its latest output. Open it to see the terminal.", icon: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 340, height: 460)
        .background(Color(driver.background))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .task { await load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            PTStatusDot(color: session.isAsking ? PTColor.attention : (session.running ? PTColor.tint : .secondary.opacity(0.5)),
                        live: session.running)
            VStack(alignment: .leading, spacing: 2) {
                Text(shell.title(of: session)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(RemoteShellCard.status(session, now: .now, kind: shell.selectedKind))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func message(_ text: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tertiary)
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private func load() async {
        driver.apply(session.theme)
        // A PC's host sends all 8 MiB, and its pieces don't say which request
        // they answer, so a peek's could end up in the next transcript opened.
        // A computer not yet known to be either isn't taken for a Mac.
        guard shell.saidMac(shell.selectedMacID) else {
            unavailable = true
            return
        }
        guard let chunks = await shell.transcript(session.id, tail: Self.tailBytes) else {
            failed = true
            return
        }
        // A host that predates `tail` sends up to 8 MiB: draw only the end.
        replay = ShellReplay.tail(chunks, maxBytes: Self.tailBytes)
    }

    private static func hasOutput(_ replay: [ShellReplayChunk]) -> Bool {
        replay.contains { if case let .output(data) = $0 { !data.isEmpty } else { false } }
    }
}

extension View {
    /// Touch and hold to peek at a session (`ShellPeekView`), with Open, Rename
    /// and End session (or Remove, once it has finished) beneath.
    func shellPeek(_ session: ShellSessionInfo, shell: ShellModel,
                   open: @escaping () -> Void, rename: @escaping () -> Void) -> some View {
        contextMenu {
            Button(action: open) { Label("Open", systemImage: "terminal") }
            Button(action: rename) { Label("Rename", systemImage: "pencil") }
            if session.running {
                Button(role: .destructive) { shell.close(session.id) } label: { Label("End session", systemImage: "xmark") }
            } else {
                Button(role: .destructive) { shell.remove(session.id) } label: { Label("Remove", systemImage: "trash") }
            }
        } preview: {
            ShellPeekView(shell: shell, session: session)
        }
    }

    /// Asks for a new name for `session` while it's set; the Mac takes it too (`ShellModel.rename`).
    func shellRenamePrompt(_ session: Binding<ShellSessionInfo?>, shell: ShellModel) -> some View {
        modifier(ShellRenamePrompt(shell: shell, session: session))
    }
}

private struct ShellRenamePrompt: ViewModifier {
    let shell: ShellModel
    @Binding var session: ShellSessionInfo?
    /// The session the alert is up for. Set together with `name`, so the
    /// field never opens on a name left from the session renamed before.
    @State private var editing: ShellSessionInfo?
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: session?.id) { _, _ in
                if let session { name = shell.title(of: session) }
                editing = session
            }
            // The name comes selected, so typing replaces it. An alert's field
            // takes no selection from SwiftUI: select when it starts editing.
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard editing != nil, let field = note.object as? UITextField else { return }
                DispatchQueue.main.async { field.selectAll(nil) }
            }
            .alert("Rename shell", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil; session = nil } }),
                   presenting: editing) { session in
                TextField(session.title, text: $name)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Save") { shell.rename(session.id, to: name, title: session.title) }
                if let last = Self.lastLine(of: session, shown: shell.title(of: session)) {
                    Button("Use \u{201C}\(Self.shortened(last))\u{201D}") { shell.rename(session.id, to: last, title: session.title) }
                }
            } message: { session in
                // Only a host that takes names shows it too (an older Mac, a PC and an ended session don't).
                Text(shell.hostKeepsName(of: session.id)
                     ? "Shows here and on \(shell.selectedMacName). Clear it to go back to the name it had."
                     : "Only this \(ThisDevice.name) shows this name. Clear it to go back to \u{201C}\(session.title)\u{201D}.")
            }
    }

    /// The last line typed into the session, when the Mac says and it would be a new name.
    static func lastLine(of session: ShellSessionInfo, shown: String) -> String? {
        guard let last = session.lastLine, !last.isEmpty, last != shown, last != session.title else { return nil }
        return last
    }

    /// Short enough for a button: the name itself is saved whole.
    static func shortened(_ line: String) -> String {
        line.count > 28 ? line.prefix(27) + "\u{2026}" : line
    }
}
