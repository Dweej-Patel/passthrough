import AppKit
import SwiftUI
import PassthroughCore
import ScreenClient

// MARK: - The list

/// The macros every Mac screen window offers, kept in this Mac's defaults; `MacMacro.starters` until changed.
@MainActor
final class MacMacroStore: ObservableObject {
    static let shared = MacMacroStore()
    static let key = "screenMacros"

    @Published var macros: [MacMacro] {
        didSet {
            guard macros != oldValue, let data = try? JSONEncoder().encode(macros) else { return }
            defaults.set(data, forKey: Self.key)
        }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key), let saved = try? JSONDecoder().decode([MacMacro].self, from: data) {
            macros = saved
        } else {
            macros = MacMacro.starters
        }
    }

    func restoreStarters() { macros = MacMacro.starters }

    /// The macro with `id`, found again on every read and write rather than held by index: an editor still committing
    /// as its macro is removed then writes nowhere instead of past the end of the list (a crash of the whole app).
    func binding(for id: MacMacro.ID, shown: MacMacro) -> Binding<MacMacro> {
        Binding(
            get: { self.macros.first(where: { $0.id == id }) ?? shown },
            set: { changed in
                guard let index = self.macros.firstIndex(where: { $0.id == id }) else { return }
                self.macros[index] = changed
            })
    }
}

// MARK: - In the screen window

/// At the top of a Mac screen window: the pinned macros as buttons, a menu of all of them with Hold 🌐, and Type,
/// which sends what was dictated or written on this Mac.
struct ScreenMacroToolbar: ToolbarContent {
    @ObservedObject var model: RemoteScreenModel
    @ObservedObject var store: MacMacroStore
    @Binding var typing: Bool
    let openMacroSettings: () -> Void
    /// The same switch as Settings ▸ Macros: off keeps ⌃→, ⌘Tab and the rest on this Mac.
    @AppStorage(SystemShortcutCapture.defaultsKey) private var capturesSystemShortcuts = true

    private var live: Bool { model.phase == .live }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            ForEach(store.macros.filter(\.inToolbar)) { macro in
                Button(macro.name) { model.run(macro) }
                    .help("\(macro.name) on \(model.macName): \(macro.summary)")
                    .disabled(!live)
            }
            Menu {
                ForEach(store.macros) { macro in
                    Button { model.run(macro) } label: { Text("\(macro.name)   \(macro.summary)") }
                }
                .disabled(!live)
                if !store.macros.isEmpty { Divider() }
                Button("Edit Macros…", action: openMacroSettings)
            } label: {
                Label("Macros", systemImage: "command.square")
            }
            .help("Keys, text and dictation for \(model.macName), including shortcuts this Mac would keep for itself")
            Toggle(isOn: $capturesSystemShortcuts) {
                Label("System Shortcuts", systemImage: "command")
            }
            .help(capturesSystemShortcuts
                  ? "⌃← and ⌃→, ⌃↑, ⌘Space and ⌘Tab go to \(model.macName) while its picture has the keyboard. Click to keep them on this Mac."
                  : "⌃← and ⌃→, ⌃↑, ⌘Space and ⌘Tab stay on this Mac (a macro can still send them). Click to send them to \(model.macName).")
            .accessibilityLabel("Send system shortcuts to \(model.macName)")
            .accessibilityValue(capturesSystemShortcuts ? "On" : "Off")
            Toggle(isOn: Binding(get: { model.microphone != .off }, set: { _ in model.toggleMicrophone() })) {
                Label("Microphone", systemImage: model.microphone == .on ? "mic.fill" : "mic")
            }
            .help(model.microphone == .on
                  ? "\(model.macName) hears this Mac's microphone (its Passthrough Microphone input). Click to stop."
                  : "Be \(model.macName)'s microphone: dictation there hears you here (choose Passthrough Microphone as its input)")
            .accessibilityValue(model.microphone == .on ? "On" : model.microphone == .starting ? "Starting" : "Off")
            .disabled(!live)
            Toggle(isOn: Binding(get: { model.globeHeld }, set: { model.holdGlobe($0) })) {
                Label("Hold 🌐", systemImage: "globe")
            }
            .help(model.globeHeld
                  ? "🌐 is held down on \(model.macName). Click to let it go."
                  : "Hold 🌐 down on \(model.macName) until you click again: push-to-talk dictation there")
            .accessibilityLabel("Hold Globe key")
            .disabled(!live)
            Button { typing.toggle() } label: { Label("Type", systemImage: "keyboard") }
                .help("Write or dictate here, on this Mac (Wispr Flow, Dictation), and type it on \(model.macName)")
                .disabled(!live)
                .popover(isPresented: $typing, arrowEdge: .bottom) {
                    TypeOnMacView(macName: model.macName) { text, pressReturn in
                        model.type(text, pressReturn: pressReturn)
                    }
                }
        }
    }
}

/// A text box on this Mac, so this Mac's dictation (Wispr Flow, or the Mac's own) and input methods work: what is in
/// it is typed on the other Mac when sent. The picture can't take dictation itself: a dictation app that pastes with ⌘V
/// has the picture send ⌘V to the other Mac, which pastes its own clipboard.
struct TypeOnMacView: View {
    let macName: String
    let send: (String, Bool) -> Void
    @AppStorage("screenTypeReturn") private var pressReturn = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Type on \(macName)").font(.headline)
            TextEditor(text: $text)
                .font(.body)
                .frame(width: 360, height: 110)
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                .focused($focused)
            Text("Dictate or type here, then Send: it's typed where \(macName)'s cursor is.")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Toggle("Press Return after", isOn: $pressReturn)
                Spacer()
                Button("Clear") { text = "" }
                    .disabled(text.isEmpty)
                Button("Send") {
                    send(text, pressReturn)
                    text = ""
                }
                .keyboardShortcut(.return, modifiers: .command)
                .help("⌘↩")
                .disabled(text.isEmpty && !pressReturn)
            }
        }
        .padding(14)
        .onAppear { focused = true }
    }
}

// MARK: - Settings

struct MacrosSettings: View {
    @ObservedObject private var store = MacMacroStore.shared
    @State private var selection: MacMacro.ID?
    @State private var confirmRestore = false
    @AppStorage(SystemShortcutCapture.defaultsKey) private var capturesSystemShortcuts = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle("Send system shortcuts to the other Mac", isOn: $capturesSystemShortcuts)
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 4)
            // Under the switch, wrapped to the pane's width.
            Text("While another Mac's screen window is in front, ⌃← and ⌃→ (desktops), ⌃↑ (Mission Control), ⌘Space and ⌘Tab go to that Mac instead of this one. To use them here, click outside the window, or turn off System Shortcuts in the window's toolbar (in full screen, move the pointer to the top of the screen to show it). Turn this off to keep them on this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 40)
                .padding(.trailing, 20)
                .padding(.bottom, 16)
            Text("Macros run on another Mac from its screen window (Macros at the top of the window): keys, text, and the 🌐 key for dictation, in any order, including shortcuts this Mac keeps for itself while the switch above is off.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(selection: $selection) {
                        ForEach(store.macros) { macro in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(macro.name.isEmpty ? "Untitled" : macro.name)
                                    if macro.inToolbar { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                                }
                                Text(macro.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .tag(macro.id)
                        }
                        .onMove { store.macros.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: false))
                    HStack(spacing: 0) {
                        Button {
                            let macro = MacMacro(name: "New Macro", steps: [.shortcut(key: RFBKeys.right, modifiers: .control)])
                            store.macros.append(macro)
                            selection = macro.id
                        } label: { Image(systemName: "plus").frame(width: 24, height: 20) }
                        .accessibilityLabel("Add a macro")
                        Button {
                            guard let index = store.macros.firstIndex(where: { $0.id == selection }) else { return }
                            store.macros.remove(at: index)
                            selection = store.macros.indices.contains(index) ? store.macros[index].id : store.macros.last?.id
                        } label: { Image(systemName: "minus").frame(width: 24, height: 20) }
                        .disabled(selection == nil)
                        .accessibilityLabel("Remove the macro")
                        Spacer()
                        Menu {
                            Button("Restore the Starter Macros…") { confirmRestore = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    .buttonStyle(.borderless)
                    .padding(4)
                }
                .frame(width: 180)
                Divider()
                if let id = selection, let shown = store.macros.first(where: { $0.id == id }) {
                    MacroEditor(macro: store.binding(for: id, shown: shown))
                        .id(id)
                } else {
                    Text(store.macros.isEmpty ? "Add a macro with +." : "Choose a macro to change it.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
            .padding([.horizontal, .bottom], 20)
        }
        .onAppear { if selection == nil { selection = store.macros.first?.id } }
        .confirmationDialog("Replace your macros with the starter macros?", isPresented: $confirmRestore) {
            Button("Restore", role: .destructive) {
                store.restoreStarters()
                selection = store.macros.first?.id
            }
        } message: {
            Text("Macros you made or changed are removed.")
        }
    }
}

private struct MacroEditor: View {
    @Binding var macro: MacMacro

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $macro.name)
                Toggle("Show as a button at the top of the window", isOn: $macro.inToolbar)
            }
            Section("Steps, in order") {
                ForEach($macro.steps.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(index + 1).").monospacedDigit().foregroundStyle(.secondary)
                        // By index, checked on every read and write: a text field still committing as its step is
                        // removed (the last one) would otherwise write past the end and crash the app.
                        StepEditor(step: Binding(
                            get: { macro.steps.indices.contains(index) ? macro.steps[index] : .wait(milliseconds: 0) },
                            set: { if macro.steps.indices.contains(index) { macro.steps[index] = $0 } }))
                        Spacer(minLength: 4)
                        Menu {
                            Button("Move Up") { macro.steps.swapAt(index, index - 1) }.disabled(index == 0)
                            Button("Move Down") { macro.steps.swapAt(index, index + 1) }.disabled(index == macro.steps.count - 1)
                            Divider()
                            Button("Remove", role: .destructive) { macro.steps.remove(at: index) }
                        } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .accessibilityLabel("Step \(index + 1) options")
                    }
                }
                Menu("Add a Step") {
                    Button("Key Shortcut") { macro.steps.append(.shortcut(key: 0x61, modifiers: .command)) }
                    Button("Type Text") { macro.steps.append(.text("")) }
                    Button("Press 🌐") { macro.steps.append(.globe) }
                    Button("Wait") { macro.steps.append(.wait(milliseconds: 500)) }
                }
                .fixedSize()
            }
            Section {
                Text("For dictation on the other Mac, match its shortcut in System Settings ▸ Keyboard ▸ Dictation: 🌐 twice is two Press 🌐 steps. To be heard there from this Mac, turn on Microphone in the window and choose Passthrough Microphone as the input on that Mac (in its Dictation settings, or in Wispr Flow). Or dictate on this Mac into Type.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct StepEditor: View {
    @Binding var step: MacMacroStep

    var body: some View {
        switch step {
        case let .shortcut(key, modifiers):
            HStack(spacing: 6) {
                ForEach(Self.modifierChoices, id: \.symbol) { choice in
                    Toggle(choice.symbol, isOn: Binding(
                        get: { modifiers.contains(choice.modifier) },
                        set: { on in
                            var changed = modifiers
                            if on { changed.insert(choice.modifier) } else { changed.remove(choice.modifier) }
                            step = .shortcut(key: key, modifiers: changed)
                        }))
                    .toggleStyle(.button)
                    // At their own size: squeezed by the row, the symbols shrank to unreadable slivers.
                    .fixedSize()
                    .help(choice.name)
                    .accessibilityLabel(choice.name)
                }
                Picker("Key", selection: Binding(get: { key }, set: { step = .shortcut(key: $0, modifiers: modifiers) })) {
                    ForEach(MacMacroKey.named, id: \.key) { Text($0.name).tag($0.key) }
                    Divider()
                    ForEach(MacMacroKey.characters, id: \.self) { Text(MacMacroKey.name($0)).tag($0) }
                }
                .labelsHidden()
                .frame(width: 130)
            }
        case let .text(text):
            TextField("Text to type", text: Binding(get: { text }, set: { step = .text($0) }), axis: .vertical)
                .lineLimit(1...4)
        case .globe:
            Text("Press 🌐")
        case let .wait(milliseconds):
            Stepper(value: Binding(get: { milliseconds }, set: { step = .wait(milliseconds: $0) }),
                    in: 100...MacMacroStep.longestWait, step: 100) {
                Text(String(format: "Wait %.1f s", Double(milliseconds) / 1000)).monospacedDigit()
            }
        }
    }

    private static let modifierChoices: [(symbol: String, name: String, modifier: ScreenVideoWire.Modifiers)] = [
        ("⌃", "Control", .control), ("⌥", "Option", .option), ("⇧", "Shift", .shift), ("⌘", "Command", .command),
    ]
}
