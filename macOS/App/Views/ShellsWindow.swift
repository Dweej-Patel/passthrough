import SwiftUI
import AppKit
import SwiftTerm
import PassthroughCore
import PassthroughUI
import ShellHost

/// Every shell running on this Mac, in one window: the list down the side,
/// under the project each is in (a checkout and its worktrees together, the
/// branch beside each shell), and the one selected live beside it, typed into
/// right here, with no Terminal window. Several can be selected (⌘A for all)
/// and ended together with ⌫; Clean Up in the toolbar ends the ones nobody has
/// touched in a while, or all of them. While it is open the app is in the
/// Dock and the app switcher, with a Shell menu (`ShellsCommands`).
struct ShellsWindow: View {
    static let id = "shells"

    @EnvironmentObject private var shell: RemoteShellController
    @State private var selection: Set<String> = []
    /// When each session last printed anything, read fresh (`freshTerminals`).
    @State private var lastOutput: [String: Double] = [:]
    /// The folder, checkout and branch each session's shell is in.
    @State private var places: [String: ShellPlace] = [:]
    @State private var placeLookup = PlaceLookup()
    @State private var query = ""
    @State private var renaming: ShellSessionDetail?
    @State private var newName = ""

    /// What Clean Up, or End, is asking about.
    enum Cleanup {
        case idle(Idle)
        case all
        case these([String])
    }

    /// How long without output counts as left alone.
    enum Idle: Int, CaseIterable {
        case day = 1, threeDays = 3, week = 7

        var interval: TimeInterval { TimeInterval(rawValue) * 86_400 }

        var phrase: String {
            switch self {
            case .day: "a day"
            case .threeDays: "3 days"
            case .week: "a week"
            }
        }
    }

    /// Sessions idle this long are listed apart, under the active ones.
    private static let idleSection: TimeInterval = 86_400

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 420)
        } detail: {
            detail
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Find a shell, project or branch")
        .toolbar { toolbar }
        .alert("Rename Shell", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { terminal in
            TextField("Name", text: $newName)
            Button("Rename") { shell.rename(terminal.id, to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Your phones and computers show this name too. Leave it empty to go back to what the shell is running.")
        }
        .focusedSceneValue(\.shells, actions)
        .tint(PTColor.tint)
        .frame(minWidth: 860, minHeight: 500)
        .onAppear {
            DockPresence.opened()
            NSApp.activate()
            refresh()
            takeFocus()
        }
        .onDisappear {
            // The count of shells waiting is this window's: nothing keeps it true once it has closed.
            NSApp.dockTile.badgeLabel = nil
            DockPresence.closed()
        }
        // A shell the search hides is no longer selected: End and ⌘⌫ act on what the list shows.
        .onChange(of: query) { _, _ in
            let shown = Set(listed.map(\.id))
            if !selection.isSubset(of: shown) { selection.formIntersection(shown) }
        }
        .onChange(of: shell.shellsWindowFocus) { _, _ in takeFocus() }
        .onChange(of: shell.terminals) { _, terminals in
            refresh()
            let gone = selection.subtracting(terminals.map(\.id))
            if !gone.isEmpty { selection.subtract(gone) }
        }
        // "5 min ago", and the branch each is on, stay true while the window is open.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                refresh()
            }
        }
    }

    // MARK: List

    /// One project's shells, most recently active first.
    private struct Project: Identifiable {
        var id: String
        var name: String
        var shells: [ShellSessionDetail]
    }

    private func matches(_ terminal: ShellSessionDetail) -> Bool {
        guard !query.isEmpty else { return true }
        let place = places[terminal.id]
        return [terminal.info.title, shell.opener(of: terminal)?.name, place?.project, place?.branch, place?.worktree]
            .contains { $0?.localizedCaseInsensitiveContains(query) == true }
    }

    private var sorted: [ShellSessionDetail] {
        shell.terminals.filter(matches).sorted { last($0) > last($1) }
    }

    private func last(_ terminal: ShellSessionDetail) -> Double {
        lastOutput[terminal.id] ?? terminal.info.lastOutputAt
    }

    private func isIdle(_ terminal: ShellSessionDetail) -> Bool {
        Date().timeIntervalSince1970 - last(terminal) >= Self.idleSection
    }

    /// The active shells by project, the project used last first.
    private var projects: [Project] {
        var found: [Project] = []
        for terminal in sorted where !isIdle(terminal) {
            let place = places[terminal.id]
            let id = place?.group ?? ""
            if let index = found.firstIndex(where: { $0.id == id }) {
                found[index].shells.append(terminal)
            } else {
                found.append(Project(id: id, name: place?.project ?? "Other", shells: [terminal]))
            }
        }
        return found
    }

    private var idle: [ShellSessionDetail] { sorted.filter(isIdle) }

    /// Every shell listed, top to bottom: what ⌘1–9 and Next Shell count through.
    private var listed: [ShellSessionDetail] { projects.flatMap(\.shells) + idle }

    private var sidebar: some View {
        let projects = projects
        let idle = idle
        return List(selection: $selection) {
            ForEach(projects) { project in
                Section {
                    rows(project.shells, inProject: true)
                } header: {
                    HStack(spacing: 5) {
                        Image(systemName: project.id.isEmpty ? "questionmark.folder" : "folder")
                        Text(project.name)
                        if project.shells.count > 1 {
                            Text("\(project.shells.count)").foregroundStyle(.tertiary).monospacedDigit()
                        }
                    }
                    .contextMenu {
                        if !project.id.isEmpty {
                            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.id)) }
                            Divider()
                        }
                        Button(project.shells.count == 1 ? "End Its Shell…" : "End Its \(project.shells.count) Shells…", role: .destructive) {
                            ask(.these(project.shells.map(\.id)))
                        }
                    }
                }
            }
            if !idle.isEmpty {
                Section(idle.count == 1 ? "Idle for over a day · 1 shell" : "Idle for over a day · \(idle.count) shells") {
                    rows(idle, inProject: false)
                }
            }
        }
        .overlay {
            if shell.terminals.isEmpty {
                ContentUnavailableView("No Shells Running", systemImage: "apple.terminal",
                                       description: Text("Shells your phones and computers open on this Mac show up here, and so do this Mac's own terminals once they're shared."))
            } else if projects.isEmpty && idle.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .background(QuietListSelection())
        .onDeleteCommand { endSelected() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !shell.terminals.isEmpty { shortcuts }
        }
    }

    /// What the keyboard does. In a shell, plain keys go to the shell.
    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider().padding(.bottom, 3)
            Text("**⌘1**–**9** jump to a shell  ·  **⇧⌘[ ]** previous, next")
            Text("**⌘⌫** end  ·  **⌘A** all  ·  **⇧**/**⌘**-click several")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .background(.bar)
        .accessibilityElement(children: .combine)
    }

    /// The selected sessions that are still listed, in the list's order.
    private var selectedIDs: [String] {
        listed.map(\.id).filter(selection.contains)
    }

    private func endSelected() {
        let ids = selectedIDs
        if !ids.isEmpty { ask(.these(ids)) }
    }

    private func rows(_ terminals: [ShellSessionDetail], inProject: Bool) -> some View {
        ForEach(terminals) { terminal in
            ShellListRow(terminal: terminal, opener: shell.opener(of: terminal), lastOutput: last(terminal),
                         place: places[terminal.id], inProject: inProject, selected: selection.contains(terminal.id)) { ask(.these([terminal.id])) }
                .tag(terminal.id)
                .contextMenu {
                    Button("Rename…") { rename(terminal) }
                    Button("Open in Terminal App") { shell.openInTerminal(terminal.id) }
                    if let place = places[terminal.id] {
                        Divider()
                        Button("Copy Folder Path") { copy(place.directory) }
                        Button("Show Folder in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: place.directory)) }
                    }
                    Divider()
                    if selection.contains(terminal.id), selection.count > 1 {
                        Button("End \(selectedIDs.count) Selected Shells…", role: .destructive) { endSelected() }
                    } else {
                        Button("End Shell…", role: .destructive) { ask(.these([terminal.id])) }
                    }
                }
        }
    }

    private func rename(_ terminal: ShellSessionDetail) {
        newName = terminal.info.title
        renaming = terminal
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: The Shell menu

    private var actions: ShellsActions {
        let listed = listed
        let place = selected.flatMap { places[$0.id] }
        return ShellsActions(
            count: listed.count,
            selected: selectedIDs.count,
            step: { offset in
                guard !listed.isEmpty else { return }
                let current = listed.firstIndex { selection.contains($0.id) }
                let next = current.map { ($0 + offset + listed.count) % listed.count } ?? (offset > 0 ? 0 : listed.count - 1)
                selection = [listed[next].id]
            },
            jump: { index in
                if listed.indices.contains(index) { selection = [listed[index].id] }
            },
            rename: { if let selected { rename(selected) } },
            copyPath: { if let place { copy(place.directory) } },
            showInFinder: { if let place { NSWorkspace.shared.open(URL(fileURLWithPath: place.directory)) } },
            openInTerminal: { if let selected { shell.openInTerminal(selected.id) } },
            end: {
                // ⌘⌫ in the search field is still the text key it is everywhere: the menu's key comes first.
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.deleteToBeginningOfLine(nil)
                } else {
                    endSelected()
                }
            },
            hasFolder: place != nil)
    }

    // MARK: Detail

    private var selected: ShellSessionDetail? {
        guard selection.count == 1, let id = selection.first else { return nil }
        return shell.terminals.first { $0.id == id }
    }

    @ViewBuilder private var detail: some View {
        if let terminal = selected {
            LiveShellView(sessionID: terminal.id, theme: terminal.info.theme)
                .id(terminal.id)   // a fresh terminal per session
                .navigationTitle(terminal.info.title)
                .navigationSubtitle(ShellListRow.place(terminal, opener: shell.opener(of: terminal), place: places[terminal.id]))
        } else if selection.count > 1 {
            ContentUnavailableView {
                Label("\(selectedIDs.count) Shells Selected", systemImage: "checklist")
            } description: {
                Text("Press ⌫ to end them, or select one to see it.")
            } actions: {
                Button("End \(selectedIDs.count) Shells…", role: .destructive) { endSelected() }
            }
            .navigationTitle("Shells")
        } else {
            ContentUnavailableView(shell.terminals.isEmpty ? "Nothing to Show" : "Select a Shell", systemImage: "sidebar.left",
                                   description: Text(shell.terminals.isEmpty
                                                     ? "Open a shell from your phone, or turn on Show new terminals in Remote Shell settings."
                                                     : "It opens here, live: type into it as you would in Terminal."))
                .navigationTitle("Shells")
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { if let selected { shell.openInTerminal(selected.id) } } label: {
                Label("Open in Terminal App", systemImage: "arrow.up.forward.app")
            }
            .disabled(selected == nil)
            .help("Also show this shell in a window of your terminal app (⌘O)")

            Button { endSelected() } label: {
                Label(selectedIDs.count > 1 ? "End \(selectedIDs.count) Shells" : "End Shell", systemImage: "xmark.circle")
            }
            .disabled(selectedIDs.isEmpty)
            .help(selectedIDs.count > 1 ? "End the selected shells (⌘⌫)" : "End this shell (⌘⌫)")

            Menu {
                Section("End shells nobody has touched for") {
                    ForEach(Idle.allCases, id: \.self) { idle in
                        let count = shell.idleTerminals(for: idle.interval).count
                        Button("\(idle.phrase.capitalizedFirst) or more (\(count))") { ask(.idle(idle)) }
                            .disabled(count == 0)
                    }
                }
                Divider()
                Button("End All Shells (\(shell.terminals.count))…", role: .destructive) { ask(.all) }
                    .disabled(shell.terminals.isEmpty)
            } label: {
                Label("Clean Up", systemImage: "wand.and.stars")
            }
            .help("End shells that have sat untouched, or all of them")
        }
    }

    // MARK: Ending

    private func targets(_ cleanup: Cleanup) -> [String] {
        switch cleanup {
        case .idle(let idle): shell.idleTerminals(for: idle.interval).map(\.id)
        case .all: shell.freshTerminals().map(\.id)
        case .these(let ids): ids
        }
    }

    /// Asks, in a sheet Return answers, then ends them.
    private func ask(_ cleanup: Cleanup) {
        let ids = targets(cleanup)
        guard !ids.isEmpty else { return }
        EndShellsAlert.ask(title: title(cleanup, count: ids.count), message: message(cleanup), confirm: confirmTitle(cleanup, count: ids.count)) {
            selection.subtract(ids)
            shell.close(ids)
        }
    }

    private func title(_ cleanup: Cleanup, count: Int) -> String {
        switch cleanup {
        case .these(let ids):
            guard ids.count == 1, let id = ids.first else { return "End the \(count) selected shells?" }
            return "End \(shell.terminals.first { $0.id == id }?.info.title ?? "this shell")?"
        case .all: return count == 1 ? "End the 1 shell running?" : "End all \(count) shells?"
        case .idle(let idle): return count == 1 ? "End 1 shell untouched for \(idle.phrase)?" : "End \(count) shells untouched for \(idle.phrase)?"
        }
    }

    private func confirmTitle(_ cleanup: Cleanup, count: Int) -> String {
        if case .these(let ids) = cleanup, ids.count == 1 { return "End Shell" }
        return count == 1 ? "End 1 Shell" : "End \(count) Shells"
    }

    private func message(_ cleanup: Cleanup) -> String {
        let kept = "Anything running in them stops, as when you close a Terminal window. Their recordings stay in Shell History."
        switch cleanup {
        case .these(let ids):
            return ids.count == 1
                ? "Anything running in it stops, as when you close a Terminal window. Its recording stays in Shell History."
                : kept
        case .all: return "Every shell on this Mac ends: ones your phones and computers opened and this Mac's shared terminals. " + kept
        case .idle(let idle): return "Ends the shells with no output for \(idle.phrase) or more. " + kept
        }
    }

    // MARK: State

    private func refresh() {
        var times: [String: Double] = [:]
        var processes: [String: Int32] = [:]
        var needsYou = 0
        for terminal in shell.freshTerminals() {
            times[terminal.id] = terminal.info.lastOutputAt
            if let processID = terminal.processID { processes[terminal.id] = processID }
            if terminal.info.waiting != nil || terminal.info.status?.isBlocked == true { needsYou += 1 }
        }
        if times != lastOutput { lastOutput = times }
        findPlaces(of: processes)
        // The Dock icon counts the shells waiting on someone.
        NSApp.dockTile.badgeLabel = needsYou > 0 ? "\(needsYou)" : nil
    }

    /// Reads where each shell is, off the main thread: a shell can be in a
    /// folder on a disk that is asleep or a network share that has gone, and
    /// reading there waits. One lookup at a time; a newer ask waits its turn
    /// and replaces any still waiting.
    private func findPlaces(of processes: [String: Int32]) {
        let lookup = placeLookup
        guard !lookup.busy else { lookup.next = processes; return }
        lookup.busy = true
        PlaceLookup.queue.async {
            let found = processes.compactMapValues { ShellPlace.of(processID: $0) }
            DispatchQueue.main.async {
                lookup.busy = false
                if found != places { places = found }
                if let next = lookup.next {
                    lookup.next = nil
                    findPlaces(of: next)
                }
            }
        }
    }

    /// The lookup under way (`findPlaces`). Used on the main thread only.
    private final class PlaceLookup {
        static let queue = DispatchQueue(label: "passthrough.shells.places", qos: .utility)
        var busy = false
        var next: [String: Int32]?
    }

    /// The session the panel asked to open, once it's listed.
    private func takeFocus() {
        guard let id = shell.shellsWindowFocus else { return }
        shell.shellsWindowFocus = nil
        if shell.terminals.contains(where: { $0.id == id }) { selection = [id] }
    }
}

/// One shell: what it's running, the branch it's on, who opened it and when
/// it last did anything. Pointing at it shows a button that ends it.
private struct ShellListRow: View {
    let terminal: ShellSessionDetail
    let opener: RemoteShellController.SessionOpener?
    let lastOutput: Double
    let place: ShellPlace?
    /// Listed under its project, so the row doesn't repeat it.
    let inProject: Bool
    /// Drawn here, in grey: the list's own highlight is the app's accent colour (`QuietListSelection`).
    let selected: Bool
    let end: () -> Void
    @State private var hovering = false

    var body: some View {
        let program = ShellProgram.of(title: terminal.info.title)
        HStack(spacing: 9) {
            Image(systemName: program.symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(program.color.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(terminal.info.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 3) {
                    if let branch = place?.branch {
                        Image(systemName: "arrow.triangle.branch").imageScale(.small)
                        Text(branch).truncationMode(.middle).layoutPriority(-1)
                        Text("·")
                    }
                    Text(details).layoutPriority(1)
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hovering {
                Button(action: end) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("End this shell")
                .accessibilityLabel("End \(terminal.info.title)")
            } else if let label = stateLabel {
                Text(label.text)
                    .font(.system(size: 9, weight: .bold)).tracking(0.3)
                    .foregroundStyle(label.color)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(label.color.opacity(0.15), in: Capsule())
            } else {
                Image(systemName: originSymbol).font(.caption).foregroundStyle(.tertiary)
                    .help(Self.from(terminal, opener: opener))
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .background(Color.primary.opacity(selected ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, -7)
        .onHover { hovering = $0 }
        .help(place.map { "\($0.shortDirectory)\n\(Self.from(terminal, opener: opener))" } ?? Self.from(terminal, opener: opener))
    }

    /// "5 min ago", after the project when the row isn't under it.
    private var details: String {
        var parts: [String] = []
        if !inProject, let place { parts.append(place.project) }
        parts.append(Self.ago(lastOutput))
        return parts.joined(separator: " · ")
    }

    private var originSymbol: String {
        guard terminal.origin == .phone else { return "macwindow" }
        switch opener?.isComputer {
        case true?: return "desktopcomputer"
        case false?: return "iphone"
        case nil: return "apple.terminal"
        }
    }

    /// Needs you (amber), working (mint), or finished and not looked at yet, as the program in it says.
    private var stateLabel: (text: String, color: SwiftUI.Color)? {
        if terminal.info.waiting != nil || terminal.info.status?.isBlocked == true { return ("NEEDS YOU", PTColor.attentionText) }
        if terminal.info.status?.isWorking == true { return ("WORKING", PTColor.tintText) }
        if terminal.info.status?.isUnseenResult == true { return ("DONE", .secondary) }
        return nil
    }

    /// "From Dweej's iPhone", "Terminal on this Mac".
    static func from(_ terminal: ShellSessionDetail, opener: RemoteShellController.SessionOpener?) -> String {
        guard terminal.origin == .phone else { return "Terminal on this Mac" }
        return opener.map { "From \($0.name)" } ?? "From a phone"
    }

    /// The window's subtitle: where it is, who opened it, and who else has it open.
    static func place(_ terminal: ShellSessionDetail, opener: RemoteShellController.SessionOpener?, place: ShellPlace?) -> String {
        var parts: [String] = []
        if let place {
            parts.append(place.shortDirectory)
            if let branch = place.branch { parts.append(branch) }
        }
        parts.append(from(terminal, opener: opener))
        if terminal.phoneAttached { parts.append("open on a phone too") }
        return parts.joined(separator: " · ")
    }

    /// "active now", "active 5 min ago", "idle 3 days".
    static func ago(_ time: Double) -> String {
        let seconds = max(0, Date().timeIntervalSince1970 - time)
        if seconds < 60 { return "active now" }
        if seconds < 3_600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3_600)) h ago" }
        let days = Int(seconds / 86_400)
        return days == 1 ? "idle 1 day" : "idle \(days) days"
    }
}

// MARK: - A live shell, inside the app

/// A running session drawn and typed into in this window: joined beside
/// whoever else has it (a phone, a terminal window), as a terminal window on
/// this Mac joins it, so nobody is taken off it.
private struct LiveShellView: NSViewRepresentable {
    @EnvironmentObject private var shell: RemoteShellController
    let sessionID: String
    let theme: ShellTheme?

    func makeNSView(context: Context) -> LiveShellTerminal {
        LiveShellTerminal(sessionID: sessionID, shell: shell, theme: theme)
    }

    func updateNSView(_ view: LiveShellTerminal, context: Context) {
        view.apply(theme)
    }

    static func dismantleNSView(_ view: LiveShellTerminal, coordinator: ()) {
        view.leave()
    }
}

@MainActor
final class LiveShellTerminal: NSView, TerminalViewDelegate {
    let terminal: TerminalView
    let sessionID: String
    private weak var shell: RemoteShellController?
    private let client: LiveShellClient
    private var utf8 = UTF8Repair()
    private var joined = false
    /// What is arriving is the session's past, replayed on joining: the
    /// terminal's answers to questions in it were given long ago, and what it
    /// copied then isn't for the clipboard now.
    fileprivate var replaying = false
    /// Inside `received`: what the terminal sends now is its answer to what it is fed, not typing.
    private var feeding = false
    private var appliedTheme: ShellTheme??
    private static let fontSize: CGFloat = 12.5
    /// The columns and rows that fit this view at the full font size: what the session takes when typed into here.
    private var natural: (cols: Int, rows: Int)?
    /// The session's own size, which is someone else's (a wider terminal
    /// window, a phone) until this view is typed into.
    private var sessionSize: (cols: Int, rows: Int)?
    /// The view and session sizes `fit` last ran for.
    private var fitted = ""
    private let endedLabel = NSTextField(labelWithString: "")

    init(sessionID: String, shell: RemoteShellController, theme: ShellTheme?) {
        var options = TerminalOptions.default
        options.scrollback = 10_000
        terminal = TerminalView(frame: .zero, font: NSFont.monospacedSystemFont(ofSize: Self.fontSize, weight: .regular), options: options)
        self.sessionID = sessionID
        self.shell = shell
        client = LiveShellClient(sessionID: sessionID, shell: shell)
        super.init(frame: .zero)
        client.owner = self
        wantsLayer = true
        terminal.terminalDelegate = self
        addSubview(terminal)
        endedLabel.isHidden = true
        endedLabel.textColor = .secondaryLabelColor
        endedLabel.font = .systemFont(ofSize: 12, weight: .medium)
        addSubview(endedLabel)
        apply(theme)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        endedLabel.sizeToFit()
        endedLabel.frame.origin = CGPoint(x: bounds.midX - endedLabel.frame.width / 2, y: 12)
        fit()
        // Joins once the grid has its real size, so the shell draws for it.
        guard !joined, let natural else { return }
        joined = true
        if shell?.attachHere(sessionID, client: client, cols: natural.cols, rows: natural.rows) != true {
            ended(nil)
        }
    }

    /// Draws the session at the session's own size. Joined beside a terminal
    /// window that is wider than this view, the program still wraps its lines
    /// for that window: shown in fewer columns they break mid-word and its
    /// redraws land on the wrong rows. So the text shrinks until the session's
    /// columns and rows fit, and is back at full size once this view is typed
    /// into and the session takes its size.
    private func fit() {
        let inset = bounds.insetBy(dx: 8, dy: 6)
        guard inset.width > 40, inset.height > 40 else { return }
        // Only when the view or the session changed size: every pass reflows what's on screen.
        let state = "\(inset.size) \(sessionSize.map { "\($0.cols)x\($0.rows)" } ?? "")"
        guard state != fitted else { return }
        fitted = state
        let grid = terminal.getTerminal()
        // What fits at full size.
        setFontSize(Self.fontSize)
        terminal.frame = inset
        let fits = (cols: grid.cols, rows: grid.rows)
        if natural == nil || natural! != fits {
            natural = fits
            if joined { shell?.resizeHere(sessionID, cols: fits.cols, rows: fits.rows, from: client) }
        }
        guard let wanted = sessionSize, wanted != fits, wanted.cols > 1, wanted.rows > 1 else { return }
        // Smaller text when the session is bigger than the view, down to half size.
        let scale = min(1, CGFloat(fits.cols) / CGFloat(wanted.cols), CGFloat(fits.rows) / CGFloat(wanted.rows))
        setFontSize(Self.fontSize * max(0.5, scale))
        // Then a frame of exactly its columns and rows, at the top left.
        for _ in 0..<4 {
            guard grid.cols > 0, grid.rows > 0, grid.cols != wanted.cols || grid.rows != wanted.rows else { break }
            let optimal = terminal.getOptimalFrameSize().size
            let cellWidth = ("W" as NSString).size(withAttributes: [.font: terminal.font]).width
            let cellHeight = optimal.height / CGFloat(grid.rows)
            let width = min(inset.width, optimal.width + CGFloat(wanted.cols - grid.cols) * cellWidth + 0.5)
            let height = min(inset.height, cellHeight * CGFloat(wanted.rows) + 0.5)
            let frame = CGRect(x: inset.minX, y: inset.maxY - height, width: width, height: height)
            guard frame != terminal.frame else { break }
            terminal.frame = frame
        }
    }

    private func setFontSize(_ size: CGFloat) {
        guard abs(terminal.font.pointSize - size) > 0.01 else { return }
        terminal.font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The session's terminal changed size, or this view just joined it.
    fileprivate func sized(cols: Int, rows: Int) {
        guard sessionSize == nil || sessionSize! != (cols, rows) else { return }
        sessionSize = (cols, rows)
        fit()   // now, not at the next layout: what arrives next is drawn for this size
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window.makeFirstResponder(self.terminal)
        }
    }

    /// The view is going away: stop sending to it.
    func leave() {
        client.owner = nil
        shell?.detachHere(client)
    }

    /// Draws with the session's terminal colours (one started in a Mac
    /// terminal window), or the system's dark terminal look without them.
    func apply(_ theme: ShellTheme?) {
        guard appliedTheme != .some(theme) else { return }
        appliedTheme = .some(theme)
        let background = Self.color(theme?.background) ?? NSColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1)
        terminal.nativeBackgroundColor = background
        terminal.nativeForegroundColor = Self.color(theme?.foreground) ?? NSColor(white: 0.9, alpha: 1)
        let palette = theme?.palette?.compactMap { hex -> SwiftTerm.Color? in
            ShellTheme.rgb(hex).map { SwiftTerm.Color(red8: UInt16($0.red), green8: UInt16($0.green), blue8: UInt16($0.blue)) }
        }
        terminal.installColors(palette?.count == 16 ? palette! : SwiftTerm.Color.terminalAppColors)
        terminal.caretColor = NSColor(PTColor.tint)
        layer?.backgroundColor = background.cgColor
    }

    private static func color(_ hex: String?) -> NSColor? {
        guard let hex, let rgb = ShellTheme.rgb(hex) else { return nil }
        return NSColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }

    // MARK: From the session (on the main queue, in order)

    fileprivate func received(_ data: Data) {
        feeding = true
        terminal.feed(byteArray: ArraySlice(utf8.repair(data)))
        feeding = false
    }

    fileprivate func ended(_ status: Int32?) {
        endedLabel.stringValue = status.map { "This shell ended (exit \($0))." } ?? "This shell has ended."
        endedLabel.isHidden = false
        needsLayout = true
    }

    // MARK: TerminalViewDelegate

    /// The grid follows the session (`fit`), which tells the session what fits here.
    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            guard joined, !(feeding && replaying) else { return }
            shell?.typeHere(sessionID, Data(data), from: client)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        MainActor.assumeIsolated {
            guard !replaying else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// The view's side of the session: output arrives on the manager's queue and
/// is drawn on the main one, in order. Past a few MB not yet drawn, the shell
/// waits (as on a slow terminal) instead of the window falling behind.
private final class LiveShellClient: ShellAttachment, @unchecked Sendable {
    private static let pauseAbove = 4 << 20
    private static let resumeBelow = 1 << 20

    let sessionID: String
    private weak var shell: RemoteShellController?
    /// Set and read on the main queue.
    weak var owner: LiveShellTerminal?
    private let lock = NSLock()
    private var waiting = 0
    private var paused = false

    init(sessionID: String, shell: RemoteShellController) {
        self.sessionID = sessionID
        self.shell = shell
    }

    var isLooking: Bool { MacPresence.userIsActive }

    func shellOutput(_ data: Data, session: String) {
        lock.lock()
        waiting += data.count
        let pause = !paused && waiting > Self.pauseAbove
        if pause { paused = true }
        lock.unlock()
        if pause { setPaused(true) }
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { owner?.received(data) }
            drew(data.count)
        }
    }

    func shellEnded(session: String, exitStatus: Int32) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { owner?.ended(exitStatus) }
        }
    }

    func shellDetached(session: String, generation: UInt64) {}

    // On the main queue behind the output before them, so they bracket the replay as it is drawn.
    func shellReplaying(session: String) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { owner?.replaying = true }
        }
    }

    func shellReplayed(session: String) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { owner?.replaying = false }
        }
    }

    func shellResized(session: String, cols: Int, rows: Int) {
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated { owner?.sized(cols: cols, rows: rows) }
        }
    }

    private func drew(_ count: Int) {
        lock.lock()
        waiting -= count
        let resume = paused && waiting < Self.resumeBelow
        if resume { paused = false }
        lock.unlock()
        if resume { setPaused(false) }
    }

    private func setPaused(_ paused: Bool) {
        shell?.pauseHere(sessionID, paused, by: self)
    }
}

private extension String {
    /// "A day", for the start of a menu item.
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
