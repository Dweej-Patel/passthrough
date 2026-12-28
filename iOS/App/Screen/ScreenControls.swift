import SwiftUI
import PassthroughCore
import PassthroughUI
import RemoteDesktop
import ScreenClient

/// What the screen view's bar has no room for, in one panel over the screen: which display to see,
/// desktops, touch, picture and sound. What is used all the time (copy, paste, Trackpad or Direct,
/// the microphone, the keyboard) stays in the bar, one tap away.
///
/// What belongs together sits under one heading, each choice shows all its options at once (no
/// menus inside), and the one in use is filled. A choice leaves the panel open, so its result can
/// be seen beside it; an action that is followed by using the Mac closes it.
struct ScreenControls: View {
    @ObservedObject var model: ScreenModel
    let shell: ShellModel
    let canLock: Bool
    let hardwareKeyboard: Bool
    /// Side by side: a phone held sideways, where one column would be mostly out of sight.
    let wide: Bool
    let mode: ScreenTouchMode
    let onClose: () -> Void

    var body: some View {
        // As tall as what's in it, and scrolling only where that doesn't fit.
        ViewThatFits(in: .vertical) {
            sections
            ScrollView { sections }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.4), radius: 20, y: 8)
        .tint(PTTheme.accentEnd)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape, onClose)
    }

    private var sections: some View {
        Group {
            if wide {
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 14) { screen; desktops }.frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 14) { touch; picture; lock; path }.frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) { screen; desktops; touch; picture; lock; path }
            }
        }
        .padding(16)
    }

    /// An action, then back to the Mac.
    private func act(_ action: () -> Void) {
        action()
        onClose()
    }

    // MARK: Which screen

    /// The Mac's own displays, and one in this device's shape: one choice, as only one is ever shown.
    /// A PC's desktop takes the shape asked for.
    @ViewBuilder private var screen: some View {
        if model.windowsView {
            ControlSection("Screen shape") {
                HStack(spacing: 8) {
                    shapeTile("This \(ThisDevice.name)", deviceSymbol, .fit)
                    shapeTile("Standard", "display", .standard)
                    if model.windowsHostDisplay != nil { shapeTile("The PC's own", "pc", .own) }
                }
                if model.windowsShapeChoice != .own || model.windowsHostDisplay == nil {
                    textSize(Binding(get: { model.windowsSpace }, set: { model.setWindowsSpace($0) }))
                }
            }
        } else if model.canHideMac {
            ControlSection("Show") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: min(3, max(1, model.macDisplays.count) + 1)), spacing: 8) {
                    if model.macDisplays.isEmpty {
                        // A Mac from before its displays could be chosen: its main one.
                        ControlTile("The Mac's display", "display", selected: !model.fitsDevice) { model.setFitsDevice(false) }
                    }
                    ForEach(model.macDisplays, id: \.id) { display in
                        ControlTile(display.name, Self.isBuiltIn(display) ? "laptopcomputer" : "display",
                                    selected: !model.fitsDevice && model.shownDisplay == display.id) { model.showDisplay(display.id) }
                    }
                    ControlTile("Fit to \(ThisDevice.name)", deviceSymbol, selected: model.fitsDevice) { model.setFitsDevice(true) }
                }
                if model.fitsDevice {
                    textSize(Binding(get: { model.space }, set: { model.setSpace($0) }))
                } else if model.macDisplays.count == 1, let only = model.macDisplays.first, !Self.isBuiltIn(only), shell.macState?.hasLid == true {
                    ControlNote("Open the lid to see \(model.macName)'s built-in screen here too.")
                }
            }
        }
    }

    private var deviceSymbol: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    /// macOS's own name for a laptop's screen (in English; elsewhere it only gets the plain icon).
    private static func isBuiltIn(_ display: ScreenVideoWire.Display) -> Bool { display.name.hasPrefix("Built-in") }

    private func shapeTile(_ title: String, _ symbol: String, _ shape: WindowsDisplay.Shape) -> some View {
        ControlTile(title, symbol, selected: model.windowsShapeChoice == shape) { model.setWindowsShape(shape) }
    }

    private func textSize(_ space: Binding<Int>) -> some View {
        Picker("Text size", selection: space) {
            Text("Larger text").tag(80)
            Text("Default").tag(100)
            Text("More space").tag(125)
        }
        .pickerStyle(.segmented)
    }

    // MARK: Desktops

    @ViewBuilder private var desktops: some View {
        if model.windowsView {
            ControlSection("Desktops and keys") {
                HStack(spacing: 8) {
                    ControlTile("Previous", "arrow.left.square") { model.windows(.previousDesktop) }
                    ControlTile("Task View", "rectangle.3.group") { act { model.windows(.taskView) } }
                    ControlTile("Next", "arrow.right.square") { model.windows(.nextDesktop) }
                }
                HStack(spacing: 8) {
                    ControlTile("Start", "square.grid.2x2") { act { model.windows(.start) } }
                    ControlTile("Desktop", "menubar.dock.rectangle") { act { model.windows(.showDesktop) } }
                    ControlTile("Alt+Tab", "rectangle.on.rectangle") { act { model.windows(.altTab) } }
                }
                HStack(spacing: 8) {
                    ControlTile("Ctrl+Alt+Del", "keyboard") { act { model.windows(.ctrlAltDel) } }
                    ControlTile("Close window", "xmark.rectangle") { act { model.windows(.closeWindow) } }
                    ControlTile("Delete", "delete.forward") { model.windows(.delete) }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(1...12, id: \.self) { number in
                            Button { act { model.windows(.function(number)) } } label: {
                                Text("F\(number)").font(.footnote.weight(.semibold)).frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(ControlButtonStyle(selected: false, color: PTTheme.accentEnd))
                        }
                    }
                }
                if hardwareKeyboard {
                    Picker("⌘ acts as", selection: Binding(get: { model.commandIsWindows }, set: { model.setCommandIsWindows($0) })) {
                        Text("⌘ is Ctrl").tag(false)
                        Text("⌘ is Windows key").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
            }
        } else {
            ControlSection("Desktops") {
                HStack(spacing: 8) {
                    // These two stay, to go along several desktops.
                    ControlTile("Previous", "arrow.left.square") { model.perform(.previousDesktop) }
                    ControlTile("All windows", "rectangle.3.group") { act { model.perform(.missionControl) } }
                        .accessibilityLabel("Mission Control")
                    ControlTile("Next", "arrow.right.square") { model.perform(.nextDesktop) }
                }
                HStack(spacing: 8) {
                    ControlTile("App windows", "macwindow.on.rectangle") { act { model.perform(.appWindows) } }
                    ControlTile("Show desktop", "menubar.dock.rectangle") { act { model.perform(.showDesktop) } }
                }
            }
        }
    }

    // MARK: Touch

    private var touch: some View {
        ControlSection(mode == .trackpad ? "Touch: Trackpad" : "Touch: Direct") {
            ControlNote((mode == .trackpad ? "Drag to move, tap to click. Tap, then drag to drag."
                         : "Tap where you want to click. Hold to drag.") + " Swipe with three fingers to switch desktops.")
            if model.canHideMac {
                if model.fitsDevice {
                    ControlNote("Pinch goes to the Mac. Double-tap with three fingers to zoom here.")
                } else {
                    Toggle("Pinch zooms on the Mac", isOn: Binding(get: { model.pinchesMacOnItsDisplay }, set: { model.setPinchesMacOnItsDisplay($0) }))
                        .font(.subheadline)
                }
            }
        }
    }

    // MARK: Picture and sound

    /// Only the Mac's own stream has these; Screen Sharing shows the screen as it is.
    @ViewBuilder private var picture: some View {
        if model.canHideMac {
            ControlSection("Picture and sound") {
                Picker("Picture", selection: Binding(get: { model.quality }, set: { model.setQuality($0) })) {
                    Text("Sharp").tag(ScreenVideoWire.Quality.sharp)
                    Text("Smooth").tag(ScreenVideoWire.Quality.smooth)
                    Text("Fast").tag(ScreenVideoWire.Quality.fast)
                }
                .pickerStyle(.segmented)
                ControlNote(qualityNote)
                Toggle("Play the Mac's sound here", isOn: Binding(get: { model.playsSound }, set: { model.setPlaysSound($0) })).font(.subheadline)
                Toggle("Turn the Mac's own display black", isOn: Binding(get: { model.macHidden }, set: { model.setMacHidden($0) })).font(.subheadline)
            }
        }
    }

    private var qualityNote: String {
        switch model.quality {
        case .sharp: "Crisp text, 60 fps."
        case .smooth: "Crisp text, \(ScreenModel.topFPS) fps."
        case .fast: "Softer text, \(ScreenModel.topFPS) fps. Best on a slow connection."
        }
    }

    // MARK: Lock, and how it's connected

    /// Only the lock: the computer stays awake, and this view stays open on its lock screen.
    @ViewBuilder private var lock: some View {
        if canLock {
            Button { act { shell.control(.lock) } } label: {
                Label("Lock \(model.macName)", systemImage: "lock").font(.subheadline.weight(.semibold)).lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(ControlButtonStyle(selected: false, color: PTTheme.accentEnd))
        }
    }

    /// How far the picture travels: a relay is the likeliest reason it lags.
    @ViewBuilder private var path: some View {
        if let path = model.connectionPath, let reach = ScreenView.describe(path) {
            Label(reach.text, systemImage: reach.symbol).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Pieces

/// A heading and what belongs under it.
private struct ControlSection<Content: View>: View {
    let title: String
    let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ControlNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// An icon over its name, all of it the button; filled while it's the one in use.
private struct ControlTile: View {
    let title: String
    let symbol: String
    var selected = false
    var color = PTTheme.accentEnd
    let action: () -> Void

    init(_ title: String, _ symbol: String, selected: Bool = false, color: Color = PTTheme.accentEnd, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.selected = selected; self.color = color; self.action = action
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.title3).frame(height: 24)
                Text(title).font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(ControlButtonStyle(selected: selected, color: color))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Pressing it brightens it; it never moves under the finger.
private struct ControlButtonStyle: ButtonStyle {
    let selected: Bool
    let color: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        configuration.label
            .foregroundStyle(selected ? color : .primary)
            .background(selected ? color.opacity(0.2) : .white.opacity(0.08), in: shape)
            .overlay(shape.strokeBorder(selected ? color : .clear, lineWidth: 1.5))
            .overlay(shape.fill(.white.opacity(configuration.isPressed ? 0.12 : 0)))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.4)
    }
}
