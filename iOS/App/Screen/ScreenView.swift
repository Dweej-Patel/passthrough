import GameController
import SwiftUI
import PassthroughCore
import PassthroughUI
import RemoteDesktop
import ScreenClient

/// The full-screen view of the selected Mac's screen: the Mac's login when
/// it's needed, then the screen with touch and keyboard controls. It's the
/// one view that turns to landscape, where its controls move to the side.
struct ScreenView: View, Equatable {
    /// The same Mac's shell: nothing else comes from outside. Without this the view was
    /// rebuilt whenever the app's model changed (about every second), open menus included.
    nonisolated static func == (a: ScreenView, b: ScreenView) -> Bool { a.shell === b.shell }

    /// Not observed: the shell model changes all the time (every session's status), and each
    /// change redrew this whole view, open menus included, which made them flicker.
    /// The one thing shown from it, whether the Mac can be locked, is followed below.
    let shell: ShellModel
    /// How to close it when it isn't in a SwiftUI presentation (it's presented through UIKit).
    var onClose: (() -> Void)?
    @State private var canLock = false
    @EnvironmentObject private var lock: AppLock
    @StateObject private var model = ScreenModel()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.displayScale) private var displayScale
    @AppStorage("screenTouchMode") private var modeSetting = ScreenTouchMode.trackpad.rawValue
    @State private var keyboard = false
    /// A hardware keyboard is connected: a PC's menu then offers what its ⌘ key is.
    @State private var hardwareKeyboard = GCKeyboard.coalesced != nil
    /// iPad: the floating bar is put away at the side (it covers the Mac's menu bar), remembered.
    /// View state, saved by hand: a change to a stored setting doesn't animate.
    @State private var barAside = UserDefaults.standard.bool(forKey: "screenBarAside")
    /// The bar's own width, for how far it slides.
    @State private var barWidth: CGFloat = 0
    /// The panel with everything the bar has no room for (`ScreenControls`).
    @State private var controls = false
    /// The on-screen keyboard made way for it, and comes back after.
    @State private var keyboardAfter = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var mode: ScreenTouchMode { ScreenTouchMode(rawValue: modeSetting) ?? .trackpad }
    private var landscape: Bool { verticalSize == .compact }
    /// iPad: the screen fills the display under a floating bar, in every orientation.
    private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if pad {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(.container, edges: .all)
                    .overlay(alignment: .top) { padControls }
            } else {
                phoneLayout
            }
            if controls, model.phase == .live { controlsPanel }
        }
        // Safe here because the view has its own controller (`ScreenCoverPresenter`): under
        // SwiftUI's cover this preference and the app root's took turns several times a second.
        .preferredColorScheme(.dark)
        // Said to the views too: that preference doesn't reach them in this controller, and on a phone in light
        // mode the Mac's name was black on black.
        .environment(\.colorScheme, .dark)
        .hiddenWhileCaptured { covered in
            if covered { keyboard = false; controls = false; keyboardAfter = false }
        }
        .onChange(of: model.phase == .live) { _, live in if !live { controls = false; keyboardAfter = false } }
        .persistentSystemOverlays(landscape || pad ? .hidden : .automatic)
        // iPad: the Mac's screen fills the display, its menu bar where the iPad's status bar
        // is, which iPadOS draws over it on a blur. The Mac's own clock and battery are there.
        .statusBarHidden(pad)
        .task { model.begin(shell: shell, context: lock.context) }
        .onReceive(shell.$macState.map { $0?.locked == false && $0?.control == true }.removeDuplicates()) { canLock = $0 }
        // A connected keyboard types into the Mac from the start, without the on-screen one.
        .onChange(of: model.phase == .live) { _, live in if live, GCKeyboard.coalesced != nil { keyboard = true } }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hardwareKeyboard = true
            if model.phase == .live { keyboard = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hardwareKeyboard = GCKeyboard.coalesced != nil
            keyboard = false
        }
        .onAppear { AppOrientation.allowed = AppOrientation.standard == .all ? .all : .allButUpsideDown }
        #if DEBUG
        .task {
            // `-PTDemoLandscape 1`: turn the demo screen on its side (for screenshots).
            // `-PTDemoControls 1`: with the controls open.
            if ScreenModel.demoState != nil, UserDefaults.standard.bool(forKey: "PTDemoControls") {
                try? await Task.sleep(for: .seconds(1))
                showControls(true)
            }
            guard ScreenModel.demoState != nil, UserDefaults.standard.bool(forKey: "PTDemoLandscape") else { return }
            try? await Task.sleep(for: .seconds(1))
            for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            }
        }
        #endif
        .onDisappear {
            model.stop()
            AppOrientation.allowed = AppOrientation.standard
        }
    }

    /// iPhone: one layout that changes shape, so turning the phone keeps the same canvas
    /// (its zoom, and its video display, which a new one would have to wait a keyframe for).
    @ViewBuilder private var phoneLayout: some View {
        let layout = landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            if !landscape { topBar }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea(.container, edges: landscape ? .vertical : [])
            if landscape { sideBar }
        }
    }

    /// A little past its mark and back, as a thing slid to the edge of the screen settles.
    private static let barSpring = Animation.spring(response: 0.5, dampingFraction: 0.72)
    /// How much of the bar stays on screen once it's aside: its first button, now an arrow.
    private static let barStub: CGFloat = 54

    /// The bar is aside only once the screen is live: before that it has the way out.
    private var aside: Bool { barAside && model.phase == .live }

    private func setAside(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "screenBarAside")
        withAnimation(Self.barSpring) { barAside = on }
    }

    /// iPad: the bar where it belongs, top centre, or slid off the right edge (and down, clear
    /// of the Mac's menu bar) until only its first button shows, as an arrow that slides it back.
    /// It's one bar all along, so going aside and coming back are the same motion; a swipe along
    /// it does the same as its arrows.
    private var padControls: some View {
        GeometryReader { proxy in
            padBar
                .frame(maxWidth: .infinity)
                .offset(x: aside ? (proxy.size.width + barWidth) / 2 - Self.barStub : 0, y: aside ? 52 : 8)
                .animation(Self.barSpring, value: aside)
                .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
                    guard model.phase == .live, abs(drag.translation.width) > abs(drag.translation.height) * 1.5 else { return }
                    if drag.translation.width > 50, !barAside { setAside(true) }
                    if drag.translation.width < -30, barAside { setAside(false) }
                })
        }
    }

    /// iPad: one floating glass bar over the screen, its controls labelled
    /// since there's room. A connected keyboard and trackpad go straight to
    /// the Mac (`ScreenCanvas`), so the on-screen keyboard is only a fallback.
    private var padBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                // Aside, this end is all that shows: the way back, in Done's place.
                ZStack {
                    Button { model.stop(); close() } label: {
                        Image(systemName: "xmark").font(.body.weight(.bold)).frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .accessibilityLabel("Done")
                    .opacity(aside ? 0 : 1)
                    .scaleEffect(aside ? 0.5 : 1)
                    .allowsHitTesting(!aside)
                    .accessibilityHidden(aside)
                    Button { setAside(false) } label: {
                        Image(systemName: model.microphone == .on ? "mic.fill" : "chevron.left")
                            .font(.body.weight(.bold))
                            .foregroundStyle(model.microphone == .on ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Show the controls")
                    .opacity(aside ? 1 : 0)
                    .scaleEffect(aside ? 1 : 0.5)
                    .allowsHitTesting(aside)
                    .accessibilityHidden(!aside)
                }
                if model.phase == .live {
                    Divider().frame(height: 24)
                    Picker("Touch", selection: $modeSetting) {
                        Label("Trackpad", systemImage: "rectangle.and.hand.point.up.left").tag(ScreenTouchMode.trackpad.rawValue)
                        Label("Direct", systemImage: "hand.point.up.left").tag(ScreenTouchMode.direct.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Divider().frame(height: 24)
                    copyButton.frame(width: 44, height: 44)
                    pasteButton.frame(width: 44, height: 44)
                    if model.canUseMicrophone { microphoneButton.frame(width: 44, height: 44) }
                    keyboardButton.frame(width: 44, height: 44)
                    Button { showControls(!controls) } label: {
                        Label("Controls", systemImage: "slider.horizontal.3").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 10).frame(height: 44).contentShape(Rectangle())
                    }
                    Divider().frame(height: 24)
                    Button { setAside(true) } label: {
                        Image(systemName: "chevron.right").font(.body.weight(.bold)).frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .accessibilityLabel("Move the controls aside")
                } else {
                    Text(model.macName).font(.subheadline.weight(.semibold)).padding(.trailing, 12)
                }
            }
            .padding(.horizontal, 6)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14)))
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
            .background(GeometryReader { bar in Color.clear.preference(key: BarWidthKey.self, value: bar.size.width) })
            .onPreferenceChange(BarWidthKey.self) { barWidth = $0 }
            if model.phase == .live, !controls, let status = model.slowReason ?? hiddenNote {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(model.slowReason == nil ? Color.secondary : PTTheme.warning)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .lineLimit(1)
                    .opacity(aside ? 0 : 1)
            }
        }
        .tint(PTTheme.accentEnd)
    }

    private var hiddenNote: String? { model.macHidden ? "Hidden on \(model.macName)'s own display" : nil }

    /// Under the Mac's name: what is wrong, or else what is true now (which display, of several).
    private var status: String? {
        if let note = hiddenNote { return note }
        guard model.macDisplays.count > 1, !model.fitsDevice else { return nil }
        return model.macDisplays.first { $0.id == model.shownDisplay }?.name
    }

    private func showControls(_ on: Bool) {
        // The keyboard, or its key row, leaves the panel too little room.
        if on, !controls { keyboardAfter = keyboard }
        if on, keyboardAfter { keyboard = false }
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.2)) { controls = on }
        if !on, keyboardAfter { keyboardAfter = false; keyboard = true }
    }

    /// The panel by the button it came from; a tap beside it closes it (and isn't a click on the Mac).
    private var controlsPanel: some View {
        ZStack(alignment: pad ? .top : .topTrailing) {
            Color.black.opacity(0.25).ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { showControls(false) }
                .accessibilityHidden(true)
            ScreenControls(model: model, shell: shell, canLock: canLock, hardwareKeyboard: hardwareKeyboard, wide: landscape,
                           mode: mode, onClose: { showControls(false) })
                .frame(maxWidth: landscape ? 680 : pad ? 420 : .infinity)
                .padding(.top, landscape ? 10 : pad ? 64 : 58)
                .padding(.trailing, landscape ? 62 : pad ? 0 : 10)
                .padding(.leading, pad ? 0 : 10)
                .padding(.bottom, 10)
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: pad ? .top : .topTrailing)))
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Button("Done") { model.stop(); close() }
                .font(.body.weight(.semibold))
            Spacer(minLength: 0)
            VStack(spacing: 1) {
                Text(model.macName).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                if model.phase == .live {
                    if let slow = model.slowReason {
                        Text(slow).font(.caption2).foregroundStyle(PTTheme.warning).lineLimit(2).multilineTextAlignment(.center)
                    } else if let status {
                        Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
            if model.phase == .live {
                // Six share the bar with the Mac's name: a little narrower than tall.
                HStack(spacing: 0) {
                    Group {
                        copyButton
                        pasteButton
                        modeButton
                        if model.canUseMicrophone { microphoneButton }
                        keyboardButton
                        controlsButton
                    }
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
                }
            }
        }
        .tint(PTTheme.accentEnd)
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
    }

    /// Landscape: the same controls in a column beside the screen. With the keyboard up there's
    /// room for about three, so they pair up (the screen is letterboxed then, so the width is
    /// free). The shape follows `keyboard`, never a measurement: one that depends on the space the
    /// keyboard leaves can flip back and forth as it comes up.
    private var sideBar: some View {
        VStack(spacing: keyboard ? 6 : 2) {
            doneButton
            Spacer(minLength: 0)
            if model.phase == .live {
                if keyboard {
                    HStack(spacing: 4) { copyButton; pasteButton.sideTarget(true) }
                    HStack(spacing: 4) { modeButton; if model.canUseMicrophone { microphoneButton } }
                    HStack(spacing: 4) { keyboardButton; controlsButton }
                } else {
                    copyButton
                    pasteButton.sideTarget(true)
                    modeButton
                    if model.canUseMicrophone { microphoneButton }
                    keyboardButton
                    controlsButton
                }
            }
        }
        .font(.title3)
        .tint(PTTheme.accentEnd)
        .padding(.vertical, keyboard ? 8 : 14)
        .padding(.horizontal, 6)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var doneButton: some View {
        Button { model.stop(); close() } label: { Image(systemName: "xmark").sideTarget(landscape) }
            .font(.body.weight(.semibold))
            .accessibilityLabel("Done")
    }

    private var controlsButton: some View {
        Button { showControls(!controls) } label: {
            Image(systemName: "slider.horizontal.3").sideTarget(landscape)
        }
        .accessibilityLabel(controls ? "Close controls" : "Controls")
        .accessibilityHint("Displays, desktops, touch, picture and sound")
    }

    private var copyButton: some View {
        Button { model.copyFromMac() } label: { Image(systemName: "doc.on.doc").sideTarget(landscape) }
            .disabled(model.copying)
            .accessibilityLabel("Copy from \(model.macName)")
    }

    private var pasteButton: some View {
        PasteTextButton(label: "Paste on \(model.macName)", background: pad ? UIColor(white: 0.12, alpha: 1) : .black) { model.paste($0) }
    }

    /// Swaps Trackpad and Direct; the picture is the one in use.
    private var modeButton: some View {
        Button {
            modeSetting = (mode == .trackpad ? ScreenTouchMode.direct : .trackpad).rawValue
        } label: {
            Image(systemName: mode == .trackpad ? "rectangle.and.hand.point.up.left" : "hand.point.up.left")
                .sideTarget(landscape)
        }
        .accessibilityLabel(mode == .trackpad ? "Trackpad mode. Switch to tapping where you click." : "Direct mode. Switch to trackpad.")
    }

    /// This device as the Mac's microphone: filled while the Mac hears it.
    private var microphoneButton: some View {
        Button { model.toggleMicrophone() } label: {
            Image(systemName: model.microphone == .off ? "mic" : "mic.fill")
                .symbolEffect(.pulse, isActive: model.microphone == .starting)
                .foregroundStyle(model.microphone == .on ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
                .sideTarget(landscape)
        }
        .accessibilityLabel(model.microphone == .off ? "Use this \(ThisDevice.name) as \(model.macName)'s microphone" : "Turn the microphone off")
    }

    private var keyboardButton: some View {
        Button { keyboard.toggle() } label: {
            Image(systemName: keyboard ? "keyboard.chevron.compact.down" : "keyboard")
                .sideTarget(landscape)
        }
        .accessibilityLabel(keyboard ? "Hide keyboard" : "Show keyboard")
    }

    static func describe(_ path: ShellPath) -> (text: String, symbol: String)? {
        switch path {
        case .local: ("Connected over your network or Tailscale", "wifi")
        case .direct: ("Connected directly", "arrow.left.and.right")
        case .relay: ("Through a relay (slower)", "arrow.triangle.branch")
        case .unknown: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .live:
            ScreenCanvas(model: model, mode: mode, keyboard: $keyboard)
                .ignoresSafeArea(.container, edges: .bottom)
                .overlay(alignment: .bottom) {
                    if let notice = model.notice {
                        Text(notice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.bottom, 14)
                            .padding(.horizontal, 16)
                            .allowsHitTesting(false)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: model.notice)
                .overlay(alignment: .top) {
                    // Also open elsewhere: one tap makes this the one.
                    if let other = model.otherViewers.first {
                        UseHereBanner(others: model.otherViewers.count > 1 ? "\(other) and \(model.otherViewers.count - 1) more" : other) {
                            model.useHere()
                        }
                        .padding(.top, pad ? 64 : 10)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: model.otherViewers)
        case .connecting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Connecting to \(model.macName)…").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The area the screen will fill (as the canvas does: into the bottom edge), so a
            // display made for this device has that size from the first ask, not a second one.
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { model.viewPixelsChanged(CGSize(width: geometry.size.width * displayScale, height: geometry.size.height * displayScale)) }
                        .onChange(of: geometry.size) { _, size in
                            model.viewPixelsChanged(CGSize(width: size.width * displayScale, height: size.height * displayScale))
                        }
                }
                .ignoresSafeArea(.container, edges: .bottom)
            }
        case let .login(error):
            ScreenLoginForm(macName: model.macName, error: error, style: model.loginStyle) { login, remember in
                model.connect(login, remember: remember)
            }
        case .confirmScreenSharing:
            ScreenSharingPrompt(macName: model.macName, reason: model.slowReason,
                                onUse: { model.useScreenSharing(always: $0) },
                                onCancel: { model.stop(); close() })
        case let .movedAway(name):
            VStack(spacing: 16) {
                Image(systemName: "arrow.left.arrow.right.square")
                    .font(.system(size: 40)).foregroundStyle(PTTheme.accentEnd)
                Text("\(model.macName)'s screen is open on \(name) now.")
                    .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button { model.takeBack(shell: shell, context: lock.context) } label: {
                    Label("Use Here", systemImage: pad ? "ipad" : "iphone").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(PTTheme.accentEnd)
            }
            .padding(32)
        case let .failed(message):
            VStack(spacing: 16) {
                Image(systemName: "display.trianglebadge.exclamationmark")
                    .font(.system(size: 40)).foregroundStyle(PTTheme.warning)
                Text(message).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button { model.begin(shell: shell, context: lock.context) } label: {
                    Label("Try again", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(PTTheme.accentEnd)
            }
            .padding(32)
        }
    }
}

private extension View {
    /// A full 44 pt tap target in the landscape side bar, where the controls sit close
    /// together; the portrait top bar keeps its tighter row.
    func sideTarget(_ on: Bool) -> some View {
        frame(width: on ? 44 : nil, height: on ? 44 : nil).contentShape(Rectangle())
    }
}

private struct BarWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// "Also open on iPad · Use Here": the Mac's screen is being viewed on another
/// device too; using it here ends the view there.
struct UseHereBanner: View {
    let others: String
    let onUse: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("Also open on \(others)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Button("Use Here", action: onUse)
                .font(.caption.weight(.bold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
                .tint(PTTheme.accentEnd)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Use Here", onUse)
    }
}

/// Asked when the Mac's own stream didn't work, before the Mac's login is
/// sent to Screen Sharing: once, always for this Mac, or not.
struct ScreenSharingPrompt: View {
    let macName: String
    let reason: String?
    let onUse: (_ always: Bool) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 40)).foregroundStyle(PTTheme.warning)
            Text("Use Screen Sharing with your Mac login?").font(.title3.weight(.semibold)).multilineTextAlignment(.center)
            Text("\(macName) can't stream its screen itself right now. Screen Sharing is slower and needs the name and password of your account on \(macName): the one saved on this \(ThisDevice.name), if there is one.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let reason {
                Text(reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            VStack(spacing: 10) {
                Button { onUse(false) } label: {
                    Text("Use Screen Sharing").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                Button { onUse(true) } label: {
                    Text("Always for This Mac").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                Button("Cancel", action: onCancel).font(.subheadline)
            }
            .buttonBorderShape(.capsule)
            .tint(PTTheme.accentEnd)
        }
        .padding(32)
        .frame(maxWidth: 420)
    }
}

/// The account name and password the far computer checks: a Mac's for Screen
/// Sharing, or a PC's Windows account for Remote Desktop.
struct ScreenLoginForm: View {
    enum Style: Equatable {
        case mac
        /// `account`: the one to sign in as (the last used, or the one the PC named); nil asks for it.
        case windows(account: String?)
    }

    let macName: String
    let error: String?
    var style: Style = .mac
    let onConnect: (ScreenLogin, Bool) -> Void
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    /// Windows: the account field is shown (none was known, or "Use a different account").
    @State private var editsAccount = false
    @FocusState private var focus: Field?

    private enum Field { case account, password }

    private var windows: Bool { style != .mac }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(windows ? "Sign in to \(macName)" : "Log in to \(macName)").font(.title3.weight(.semibold))
                Text(windows
                     ? "Windows asks for your account's password, not your PIN. Passthrough passes it to Windows and keeps it on this \(ThisDevice.name) behind Face ID."
                     : "Use the name and password of your account on \(macName). Screen Sharing on the Mac checks them.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline).foregroundStyle(PTTheme.warning)
                }
                VStack(spacing: 0) {
                    if !windows || editsAccount {
                        TextField(windows ? "Account name or email" : "Account name", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focus, equals: .account)
                            .padding(12)
                        Divider()
                    }
                    SecureField(windows && !username.isEmpty ? "Password for \(username)" : "Password", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .padding(12)
                        .onSubmit(connect)
                }
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Toggle("Remember on this \(ThisDevice.name)", isOn: $remember)
                    .font(.subheadline)
                    .tint(PTTheme.accentEnd)
                Text("Kept in this \(ThisDevice.name)'s Keychain behind Face ID, like your shell keys.")
                    .font(.caption).foregroundStyle(.secondary)
                if windows, !editsAccount {
                    Button("Use a different account") {
                        editsAccount = true
                        focus = .account
                    }
                    .font(.subheadline)
                }
                Button(action: connect) {
                    Text(windows ? "Sign in" : "Connect").font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(PTTheme.accentEnd)
                .disabled(username.isEmpty || password.isEmpty)
            }
            .padding(24)
        }
        .onAppear {
            if case let .windows(account) = style, let account, !account.isEmpty {
                username = account
                focus = .password
            } else {
                editsAccount = true
                focus = .account
            }
        }
    }

    private func connect() {
        let name = username.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !password.isEmpty else { return }
        onConnect(ScreenLogin(username: name, password: password), remember)
    }
}
