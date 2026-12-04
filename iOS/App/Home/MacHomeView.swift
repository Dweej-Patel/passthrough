import SwiftUI
import PassthroughCore
import PassthroughUI

/// The Mac tab: the Mac itself, its switches (each says why when it can't
/// change), this iPhone one tap in, and its shells.
struct MacHomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var router: ShellRouter
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var widthClass
    @ObservedObject var shell: ShellModel
    @Binding var tab: RootTab
    @Binding var showPairing: Bool
    @Binding var showSettings: Bool
    @State private var showSwitcher = false
    /// Add a Mac or Settings, chosen in the switcher; presented once it has gone.
    @State private var afterSwitcher: SwitcherNext?
    @State private var confirmSleep = false
    @State private var confirmVPNOff = false
    /// The switch last changed here, so a refusal without a switch named lands under it.
    @State private var lastTouched: MacSwitch?
    /// iPad: pairing with the iPhone whose internet it uses.
    @State private var showPhonePairing = false
    /// Letting another Mac see this one's screen.
    @State private var showShareScreen = false
    /// Letting another computer use this one (`ShareComputerSheet`).
    @State private var showShareComputer = false
    /// A recent shell being renamed, while the prompt is up.
    @State private var renaming: ShellSessionInfo?
    @ObservedObject private var links = PendingLinks.shared

    /// The Mac on screen: the shell's selection, else the first paired Mac.
    private var macID: String? { shell.selectedMacID ?? model.pairedClients.first?.id }
    private var macName: String { shell.selectedMacName }
    private var onlineThroughPhone: Bool { macID.map(model.connectedMacIDs.contains) ?? false }
    private var paired: Bool { !model.pairedClients.isEmpty }
    /// A Mac's page has Keep awake, the VPN, the cable's internet and screen passes; a PC's has none of them.
    private var isMac: Bool { shell.selectedKind == .mac }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in
                ScrollView {
                    Group {
                        if wide { wideLayout } else { narrowLayout }
                    }
                    .padding(.horizontal, wide ? 32 : 16)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                    .animation(.easeOut(duration: 0.3), value: shell.reach)
                }
                #if DEBUG
                .onAppear {
                    // Screenshots of the lower half.
                    guard ProcessInfo.processInfo.environment["PASSTHROUGH_SCROLL"] == "end" else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { scroller.scrollTo("end", anchor: .bottom) }
                }
                #endif
            }
            .background(PTColor.background)
            .navigationTitle(macName)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if paired {
                        Button { showSwitcher = true } label: {
                            MacAvatar(macID: macID ?? "", name: macName, badge: shell.otherMacNeedsYou)
                        }
                        .accessibilityLabel("Your computers")
                        .accessibilityValue(shell.otherMacNeedsYou ? "\(macName), another computer needs you" : macName)
                    } else {
                        Button { showSettings = true } label: { Image(systemName: "gearshape") }
                            .accessibilityLabel("Settings")
                    }
                }
            }
        }
        .confirmationDialog("Let \(macName) sleep?", isPresented: $confirmSleep, titleVisibility: .visible) {
            Button("Let it sleep") { shell.control(.awake(false)) }
        } message: {
            Text(runningShells == 1 ? "1 running shell pauses until it wakes." : "\(runningShells) running shells pause until it wakes.")
        }
        .shellRenamePrompt($renaming, shell: shell)
        .sheet(isPresented: $showSwitcher, onDismiss: runAfterSwitcher) {
            MacSwitcherSheet(shell: shell, then: $afterSwitcher)
        }
        .sheet(isPresented: $showShareScreen) {
            if let mac = shell.selectedMac { ShareScreenSheet(shell: shell, shared: mac) }
        }
        .sheet(isPresented: $showShareComputer) {
            if let mac = shell.selectedMac { ShareComputerSheet(shell: shell, shared: mac) }
        }
        #if !PT_REMOTE
        .sheet(isPresented: $showPhonePairing) {
            if let hotspot = model.hotspot { PairWithPhoneSheet(hotspot: hotspot) }
        }
        #endif
        .sheet(isPresented: $confirmVPNOff) {
            VPNOffSheet(macName: macName, killSwitch: state?.killSwitch == true) { shell.control(.vpn(false)) }
        }
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.environment["PASSTHROUGH_SHOW_SWITCHER"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { showSwitcher = true }
            }
            if ProcessInfo.processInfo.environment["PASSTHROUGH_SHOW_VPN_OFF"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { confirmVPNOff = true }
            }
        }
        #endif
    }

    // MARK: Layouts

    /// A full-width iPad (not a narrow Split View or Slide Over): two columns.
    private var wide: Bool { widthClass == .regular }

    private var hero: some View {
        MacHeroCard(shell: shell, paired: paired, online: onlineThroughPhone,
                    lastSeen: model.pairedClients.first { $0.id == macID }?.lastSeen, showPairing: $showPairing)
    }

    /// iPhone, and iPad in a narrow window: one column.
    private var narrowLayout: some View {
        VStack(spacing: 14) {
            hero
            if let troubled { PTSurface { PairingTroubleNote(client: troubled) } }
            if shell.reach == .ready { needsYou }
            // Passthrough Remote has no Internet row: before pairing there's nothing to switch.
            if paired || !AppEdition.isRemote || links.note != nil { switches }
            if shell.reach == .noAccess, !model.pairedClients.isEmpty, !shell.accessRefused { setupCard }
            if shell.reach == .ready { shells }
            Color.clear.frame(height: 0).id("end")
        }
    }

    /// iPad: rows of two cards that share a height, so both columns line up.
    /// This device's own card sits beside the Mac, and the screen gets a card of its own.
    private var wideLayout: some View {
        Grid(horizontalSpacing: 20, verticalSpacing: 16) {
            #if PT_REMOTE
            GridRow { hero.gridCellColumns(2) }
            #else
            if let hotspot = model.hotspot {
                GridRow {
                    hero.environment(\.surfaceFill, .center)
                    PTSurface(padding: 6) { HotspotRow(hotspot: hotspot) { showPhonePairing = true } }
                        .environment(\.surfaceFill, .center)
                }
            } else {
                GridRow { hero.gridCellColumns(2) }
            }
            #endif
            if let troubled { GridRow { PTSurface { PairingTroubleNote(client: troubled) }.gridCellColumns(2) } }
            if shell.reach == .ready, shell.visibleSessions.contains(where: \.isAsking) {
                GridRow { VStack(spacing: 10) { needsYou }.gridCellColumns(2) }
            }
            if paired {
                GridRow {
                    switchesCard(wide: true).environment(\.surfaceFill, .top)
                    ScreenCard(macName: macName, enabled: shell.canOpenScreen, detail: screenCardDetail,
                               symbol: isMac ? ScreenCard.macSymbol : shell.words.symbol) {
                        router.openScreen(shell)
                    }
                        .environment(\.surfaceFill, .center)
                }
            } else if let note = links.note {
                // No Mac switches to sit under: the note from an opened link gets a row of its own.
                GridRow {
                    PTSurface(padding: 6) {
                        SwitchNote(problem: .init(note, warning: true, fix: ("OK", { links.note = nil })))
                            .padding(.horizontal, 10).padding(.vertical, 10)
                    }
                    .gridCellColumns(2)
                }
            }
            #if !PT_REMOTE
            if let hotspot = model.hotspot {
                GridRow {
                    DevicesStrip(hotspot: hotspot, macName: paired ? macName : nil, macOnline: state?.internet == true)
                        .gridCellColumns(2)
                }
            }
            #endif
            if shell.reach == .noAccess, paired, !shell.accessRefused { GridRow { setupCard.gridCellColumns(2) } }
            if shell.reach == .ready { GridRow { shells.gridCellColumns(2) } }
            GridRow { Color.clear.frame(height: 0).id("end").gridCellColumns(2) }
        }
    }

    /// The iPad Screen card's line: a Mac's as always; a PC's from its page, never the Mac's sentence.
    private var screenCardDetail: String {
        guard !isMac else { return ScreenCard.macDetail }
        return PCScreen.copy(shell.page.screen, shell.words) ?? PCScreen.copy(.notInThisVersion, shell.words) ?? ""
    }

    private func runAfterSwitcher() {
        defer { afterSwitcher = nil }
        switch afterSwitcher {
        case .addMac: showPairing = true
        case .settings: showSettings = true
        case let .answer(macID, session):
            // Only if that Mac is still the one selected (nothing switched meanwhile).
            if shell.selectedMacID == macID { router.terminal = .attach(session) }
        case nil: break
        }
    }

    // MARK: Needs you

    /// Shells that went quiet on a question; the answer is typed in the terminal, as always.
    @ViewBuilder private var needsYou: some View {
        let waiting = shell.visibleSessions.filter(\.isAsking)
        ForEach(waiting, id: \.id) { session in
            Button { router.terminal = .attach(session.id) } label: {
                HStack(spacing: 12) {
                    NeedsYouDot()
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(shell.title(of: session)) is asking").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(session.waiting ?? "")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Text("Answer").font(.subheadline.weight(.semibold)).foregroundStyle(PTColor.attentionText)
                }
                .padding(14)
                .frame(minHeight: 60)
                .background(PTColor.attention.opacity(0.1), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(PTColor.attention.opacity(0.35)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the terminal at that session")
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        .sensoryFeedback(.warning, trigger: waiting.count) { old, new in new > old }
    }

    // MARK: Switches

    /// Keep awake and the VPN show as the Mac last said; they only change while it's reachable.
    private var state: MacState? { shell.macState }
    private var runningShells: Int { shell.visibleSessions.filter(\.running).count }

    private var switches: some View { switchesCard(wide: false) }

    /// Internet first (this phone's own, always there), then what's on the
    /// Mac. A reason shared by several switches shows once, right under them.
    /// `wide` (iPad): only the Mac's switches; this device's Internet and the
    /// screen have cards of their own beside it.
    private func switchesCard(wide: Bool) -> some View {
        PTSurface(padding: 6) {
            VStack(alignment: .leading, spacing: 0) {
                #if !PT_REMOTE
                if !wide {
                    if let hotspot = model.hotspot {
                        HotspotRow(hotspot: hotspot) { showPhonePairing = true }
                    } else if !paired || isMac {
                        // A PC doesn't use this phone's internet: its page has no Internet row.
                        internetRow
                    }
                }
                #endif
                if paired, !isMac {
                    // A PC: its screen lock (when it lets this device lock it) and its Screen row.
                    if shell.hostFacts?.lock == true {
                        if !wide, hasHotspot { Divider().padding(.leading, 58) }
                        lockRow
                    }
                    if !wide, shell.page.screen != .noRow {
                        if shell.hostFacts?.lock == true || hasHotspot { Divider().padding(.leading, 58) }
                        screenRow
                    }
                    if canShare {
                        Divider().padding(.leading, 58)
                        shareRow
                    }
                    if let reason = reachBlock { SwitchNote(problem: reason).padding(.horizontal, 10).padding(.vertical, 10) }
                } else if paired {
                    // Under the Internet row (none in Passthrough Remote).
                    if !wide, !AppEdition.isRemote { Divider().padding(.leading, 58) }
                    awakeRow
                    Divider().padding(.leading, 58)
                    vpnRow
                    if state?.locked != nil {
                        Divider().padding(.leading, 58)
                        lockRow
                    }
                    if let reason = controlBlock { SwitchNote(problem: reason).padding(.horizontal, 10).padding(.bottom, 10) }
                    if !wide {
                        Divider().padding(.leading, 58)
                        screenRow
                    }
                    if canShare {
                        Divider().padding(.leading, 58)
                        shareRow
                    }
                    if let reason = reachBlock { SwitchNote(problem: reason).padding(.horizontal, 10).padding(.bottom, 10) }
                }
                if let note = links.note {
                    SwitchNote(problem: .init(note, warning: true, fix: ("OK", { links.note = nil })))
                        .padding(.horizontal, 10).padding(.bottom, 10)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: model.state.isActive)
        .sensoryFeedback(.selection, trigger: state?.awake)
        .sensoryFeedback(.selection, trigger: state?.vpn)
        .sensoryFeedback(.selection, trigger: state?.locked)
        .animation(.easeOut(duration: 0.25), value: shell.controlMisses)
    }

    /// The computer shown no longer takes this app's pairing, and isn't on the cable now.
    private var troubled: PairedClient? {
        guard let macID, model.pairingTrouble.contains(macID), !model.connectedMacIDs.contains(macID) else { return nil }
        return model.pairedClients.first { $0.id == macID }
    }

    /// An iPad's "Internet through iPhone" row heads the card.
    private var hasHotspot: Bool {
        #if PT_REMOTE
        false
        #else
        model.hotspot != nil
        #endif
    }

    #if !PT_REMOTE
    // MARK: Internet

    /// The Mac is online through this phone: this phone sees it, or the Mac says so.
    private var macOnline: Bool {
        onlineThroughPhone || (model.state == .running && shell.reach == .ready && state?.internet == true)
    }

    private var internetRow: some View {
        SwitchRow(title: "Internet through this \(ThisDevice.name)", symbol: "wifi",
                  status: internetStatus, isOn: model.state.isActive,
                  pending: model.state == .starting || model.state == .stopping,
                  problem: internetProblem) { on in on ? model.start() : model.stop() }
            .accessibilityHint(model.state.isActive ? "Stops sharing this \(ThisDevice.name)'s internet with the Mac" : "Shares this \(ThisDevice.name)'s internet with the Mac")
    }

    /// iPads using this iPhone's internet right now (over its hotspot).
    private var connectedIPads: Int { model.stats.connectedIPads.count }

    private var internetStatus: String {
        switch model.state {
        case .running:
            switch (macOnline, connectedIPads) {
            case (_, 0): macOnline ? "Mac online through this \(ThisDevice.name)" : "Sharing \u{2014} waiting for the Mac"
            case (true, let n): "Sharing with the Mac and \(n == 1 ? "an iPad" : "\(n) iPads")"
            case (false, let n): "Sharing with \(n == 1 ? "an iPad" : "\(n) iPads")"
            }
        case .starting: "Turning on\u{2026}"
        case .stopping: "Turning off\u{2026}"
        case .failed: "Off \u{2014} couldn't turn on"
        case .stopped: "Off"
        }
    }

    private var internetProblem: SwitchProblem? {
        switch model.state {
        case .failed(let message):
            return .init(message, warning: true, fix: ("Try again", { model.start() }))
        case .stopped where !paired:
            return .init("Turn this on, then pair your Mac. Its traffic goes through this \(ThisDevice.name) over the cable.")
        case .running:
            if model.pairedClients.isEmpty {
                return .init("Now pair your Mac: plug in the cable and enter a code in Passthrough on the Mac.", fix: ("Pair", { showPairing = true }))
            }
            if model.sharingWiFiInsteadOfCellular {
                return .init("This \(ThisDevice.name) is on Wi-Fi, so the Mac gets Wi-Fi, not cellular. Turn off Wi-Fi to share cellular.")
            }
            if !macOnline {
                return .init("Plug the Mac into this \(ThisDevice.name), then connect from Passthrough in the Mac's menu bar.")
            }
            return nil
        default:
            return nil
        }
    }
    #endif

    // MARK: Keep awake

    private var awakeRow: some View {
        let pending = shell.pendingControls[.awake]
        let block = awakeBlock
        return SwitchRow(title: "Keep Mac awake", symbol: "cup.and.saucer.fill",
                         status: awakeStatus, isOn: pending?.on ?? (state?.awake == true),
                         pending: pending != nil, enabled: !sharedBlock && block == nil,
                         problem: sharedBlock ? nil : block ?? awakeProblem) { on in
            lastTouched = .awake
            if on {
                shell.control(.awake(true))
                MacActivityController.shared.keepAwakeAsked(.init(macID: shell.selectedMacID, macName: macName, reachable: true,
                                                                  lastHeard: nil, state: state, sessions: shell.visibleSessions))
            } else if runningShells > 0 {
                confirmSleep = true
            } else {
                shell.control(.awake(false))
            }
        }
    }

    private var awakeStatus: String {
        guard let state else { return "Not known yet" }
        guard state.awake == true else { return "Off \u{2014} sleeps as usual" }
        if state.charging == true { return state.hasLid ? "On \u{2014} plugged in, fine with the lid closed" : "On \u{2014} plugged in" }
        if let minutes = state.minutesLeft {
            let until = state.batteryFloor.map { " until \(MacFormat.percent($0)) battery" } ?? " of battery"
            return "On \u{2014} about \(MacFormat.duration(minutes: minutes))" + until
        }
        return state.hasLid ? "On \u{2014} fine with the lid closed" : "On"
    }

    /// Why Keep awake can't turn on now, on the Mac's own terms: the switch is off and stays disabled.
    private var awakeBlock: SwitchProblem? {
        guard let state, state.awake != true else { return nil }
        if let floor = state.batteryFloor, let battery = state.battery, state.charging != true, battery <= floor + 0.001 {
            return .init("The Mac's battery is at its \(MacFormat.percent(floor)) limit, so it won't stay awake. Plug it in to turn this on.")
        }
        if state.awakeStopped == MacState.stoppedHeat, state.hot == true {
            return .init("The Mac is running hot, so it won't stay awake. This turns on again once it cools down.")
        }
        return nil
    }

    /// What happened to the last change, or why the Mac last turned it off itself.
    private var awakeProblem: SwitchProblem? {
        if let miss = shell.controlMisses[.awake] {
            let retry: (String, () -> Void) = ("Try again", { shell.control(.awake(miss.on)) })
            guard miss.answered else {
                return .init("\(macName) didn't answer, so Keep awake may not have changed.", warning: true, fix: retry)
            }
            guard miss.on else { return .init("\(macName) kept itself awake.", warning: true, fix: retry) }
            switch state?.awakeStopped {
            case MacState.stoppedBattery: return .init("\(macName) said no: its battery is at the limit. Plug it in, then try again.", warning: true, fix: retry)
            case MacState.stoppedHeat: return .init("\(macName) said no: it's running hot. Try again once it cools down.", warning: true, fix: retry)
            default: return .init("\(macName) didn't turn Keep awake on.", warning: true, fix: retry)
            }
        }
        if lastTouched == .awake, let message = shell.controlMessage { return .init(message, warning: true) }
        guard let state, state.awake != true else { return nil }
        switch state.awakeStopped {
        case MacState.stoppedBattery:
            return .init("It turned itself off at the \(MacFormat.percent(state.batteryFloor ?? 0.2)) battery limit.")
        case MacState.stoppedHeat:
            return .init("It turned itself off because the Mac got hot.")
        default:
            return nil
        }
    }

    // MARK: VPN

    private var vpnRow: some View {
        let pending = shell.pendingControls[.vpn]
        let failed = state?.vpn == MacState.vpnFailed
        let block = vpnBlock
        // A failed VPN still holds its block: on, so turning it off is the way out.
        return SwitchRow(title: "VPN", symbol: "lock.shield.fill",
                         status: vpnStatus, warning: failed, isOn: pending?.on ?? (state?.vpnUp == true),
                         pending: pending != nil, enabled: !sharedBlock && block == nil,
                         problem: sharedBlock ? nil : block ?? vpnProblem) { on in
            lastTouched = .vpn
            // Turning protection on never asks; turning it off asks for Face ID, in the app only.
            if on { shell.control(.vpn(true)) } else { confirmVPNOff = true }
        }
    }

    private var vpnStatus: String {
        guard let state else { return "Not known yet" }
        switch state.vpn {
        case MacState.vpnOn: return "On" + (state.vpnName.map { " \u{2014} \($0)" } ?? "")
        case MacState.vpnConnecting: return "Connecting\u{2026}"
        case MacState.vpnFailed: return state.killSwitch == true ? "Not connected \u{2014} the kill switch is blocking traffic" : "On, but not connected"
        case MacState.vpnOff: return "Off" + (state.vpnName.map { " \u{2014} \($0)" } ?? "")
        default: return "Not set up"
        }
    }

    private var vpnBlock: SwitchProblem? {
        guard let state, state.vpn == nil else { return nil }
        return .init("No VPN is set up on \(macName). Add one in Passthrough's VPN settings on the Mac.")
    }

    private var vpnProblem: SwitchProblem? {
        if let miss = shell.controlMisses[.vpn] {
            let retry: (String, () -> Void) = ("Try again", { miss.on ? shell.control(.vpn(true)) : (confirmVPNOff = true) })
            guard miss.answered else {
                return .init("\(macName) didn't answer, so the VPN may not have changed.", warning: true, fix: retry)
            }
            return .init(miss.on ? "\(macName) didn't turn the VPN on." : "\(macName) kept the VPN on.", warning: true, fix: retry)
        }
        if lastTouched == .vpn, let message = shell.controlMessage { return .init(message, warning: true) }
        if state?.vpn == MacState.vpnFailed {
            return .init("It keeps trying to reconnect. Turn it off if you need the Mac online without it.", warning: true)
        }
        return nil
    }

    // MARK: Screen

    private var screenRow: some View {
        Button { router.openScreen(shell) } label: {
            HStack(spacing: 12) {
                SwitchIcon(symbol: "display", on: false, warning: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen").font(.body.weight(.semibold))
                    Text(PCScreen.copy(shell.page.screen, shell.words) ?? "")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(10)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!shell.canOpenScreen)
        .opacity(shell.canOpenScreen ? 1 : 0.55)
        .accessibilityHint(shell.canOpenScreen ? "Opens \(shell.words.the)'s screen" : "")
    }

    // MARK: Share

    /// What the one Share row opens, by what the computer on screen lets this phone share.
    private enum ShareRoute {
        /// It said this phone may share it (`host.access.share`): `ShareComputerSheet`.
        case computers
        /// A Mac that didn't, with another Mac here: its screen as a pass (`ShareScreenSheet`), as before computers could be shared.
        case screenPass
        /// Nothing can be shared from here: the row stays, disabled, with where to turn sharing on.
        case off
    }

    /// The row shows with another computer to share this one with, once this phone has its credential.
    private var canShare: Bool { shell.selectedMac != nil && shell.macs.count >= 2 }

    private var shareRoute: ShareRoute {
        if shell.hostFacts?.access?.share == true { return .computers }
        // A pass needs this phone's own screen access there: a Mac that said no would refuse it.
        if isMac, shell.hostFacts?.access?.screen != false,
           shell.macs.filter({ shell.kind(of: $0.macID) == .mac }).count >= 2 { return .screenPass }
        return .off
    }

    private var shareRow: some View {
        let route = shareRoute
        return Button {
            switch route {
            case .computers: showShareComputer = true
            case .screenPass: showShareScreen = true
            case .off: break
            }
        } label: {
            HStack(spacing: 12) {
                SwitchIcon(symbol: "person.2.badge.key", on: false, warning: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share with another computer\u{2026}").font(.body.weight(.semibold))
                    Text(shareCaption(route)).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if route != .off {
                    Image(systemName: "chevron.right").font(.subheadline.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .padding(10)
            .frame(minHeight: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(route == .off)
        .opacity(route == .off ? 0.55 : 1)
        .accessibilityHint(shareHint(route))
    }

    private func shareCaption(_ route: ShareRoute) -> String {
        switch route {
        case .computers: sharedWithCaption ?? "Let another of your computers use this one"
        case .screenPass: HostCopy.shareScreenOnly(shell.words)
        case .off: HostCopy.shareOff(shell.words)
        }
    }

    private func shareHint(_ route: ShareRoute) -> String {
        switch route {
        case .computers: "Gives another of your computers its own access to this one"
        case .screenPass: "Gives another of your Macs a pass to this Mac's screen"
        case .off: ""
        }
    }

    /// Who this phone last knew has access, from its own memory (`SharedComputers`, brought in line with
    /// the host's list whenever the sheet opens): drawing the page never needs a connection of its own.
    private var sharedWithCaption: String? {
        guard let mac = shell.selectedMacID else { return nil }
        let known = SharedComputers.entries(shared: mac).compactMap { id, entry in
            shell.macs.first { $0.macID == id }.map { (id: id, name: $0.macName, entry: entry) }
        }.sorted { $0.entry.at > $1.entry.at }
        guard let first = known.first else { return nil }
        if known.count > 1 { return "\(first.name) and \(known.count - 1 == 1 ? "1 other" : "\(known.count - 1) others") have access" }
        let screen = ShareOffer.showsScreen(of: shell.selectedKind, on: shell.kind(of: first.id))
        return "\(first.name) has " + (first.entry.shell ? (screen ? "shell and screen" : "the shell") : "the screen")
    }

    // MARK: Screen lock

    /// Whether the Mac's screen is locked, with a button that locks it. Only
    /// the lock: the Mac stays awake and its shells keep running. Unlocking
    /// takes the Mac's password, at the Mac or through the screen view.
    private var lockRow: some View {
        let locked = state?.locked == true
        let pending = shell.pendingControls[.lock] != nil
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    SwitchIcon(symbol: locked ? "lock.fill" : "lock.open.fill", on: locked, warning: false)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Screen lock").font(.body.weight(.semibold))
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if pending { ProgressView().controlSize(.mini) }
                        Text(pending ? "Locking\u{2026}" : locked ? (isMac ? "Locked \u{2014} everything keeps running" : "Locked \u{2014} its shells keep running") : "Unlocked")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .contentTransition(.opacity)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !locked {
                    Button("Lock") {
                        lastTouched = .lock
                        shell.control(.lock)
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(PTColor.tint)
                    .frame(minHeight: 44)
                    .disabled(sharedBlock || pending)
                    .accessibilityLabel("Lock \(macName)'s screen")
                    .accessibilityHint(isMac ? "The Mac stays awake and its shells keep running" : "Its shells keep running")
                }
            }
            .padding(10)
            .frame(minHeight: 60)
            if !sharedBlock, let problem = lockProblem {
                SwitchNote(problem: problem)
                    .padding(.leading, typeSize.isAccessibilitySize ? 10 : 58)
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
            }
        }
        .animation(.easeOut(duration: 0.25), value: locked)
    }

    private var lockProblem: SwitchProblem? {
        if let miss = shell.controlMisses[.lock] {
            let retry: (String, () -> Void) = ("Try again", { shell.control(.lock) })
            return .init(miss.answered ? "\(macName) didn't lock its screen." : "\(macName) didn't answer, so its screen may not be locked.",
                         warning: true, fix: retry)
        }
        if lastTouched == .lock, let message = shell.controlMessage { return .init(message, warning: true) }
        return nil
    }

    // MARK: Shared reasons

    /// Keep awake and the VPN can't change for a reason shown once under them; their own reasons wait.
    private var sharedBlock: Bool { reachBlock != nil || controlBlock != nil }

    /// Why nothing on the Mac can change from here (Keep awake, VPN, Screen): it isn't reachable.
    private var reachBlock: SwitchProblem? {
        switch shell.reach {
        case .ready: return nil
        case .connecting: return .init("Connecting to \(macName)\u{2026} These switches work once it's reachable.")
        case .unreachable:
            // The hero above already says it can't be reached, and when it was last heard.
            return .init("These can't change until \(macName) is reachable again; they show its last known state.", warning: true)
        case .noAccess:
            // Revoked: the hero says so, and there are no steps below.
            if shell.accessRefused, !isMac { return nil }
            return .init(HostCopy.reachBlockNoAccess(shell.words))
        case .locked, .needsPasscode, .keyUnavailable:
            return .init(shell.reachMessage ?? "Unlock \(AppEdition.appName) to change these.", warning: true)
        }
    }

    /// Why Keep awake and the VPN can't change from here though the Mac is reachable.
    private var controlBlock: SwitchProblem? {
        // A PC's page has no Keep awake or VPN, and its Lock doesn't depend on `control`.
        guard isMac, shell.reach == .ready else { return nil }
        guard let state else {
            return .init("Update Passthrough on \(macName) to change Keep awake and the VPN from here.")
        }
        guard state.control == true else {
            return .init("This \(ThisDevice.name) isn't allowed to change Keep awake and the VPN, or lock the screen. To allow it, on the Mac open Passthrough's Settings, go to Remote Shell and turn on Awake & VPN for this \(ThisDevice.name).")
        }
        return nil
    }

    // MARK: Shells

    private var shells: some View {
        PTSurface(padding: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Shells").font(.headline)
                    Spacer()
                    if !shell.visibleSessions.isEmpty {
                        Button("See all") { tab = .shells }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PTColor.tintText)
                            .frame(minHeight: 44)
                    }
                }
                if let why = HostCopy.shell(shell.page.shell, shell.words) {
                    // No shell can start there: why, in place of the list and New shell.
                    Label {
                        Text(why).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(PTColor.attention)
                    }
                    .font(.subheadline)
                    .padding(.bottom, 6)
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: why) }
                } else if shell.visibleSessions.isEmpty {
                    Text("Nothing running. Start a shell to run commands on \(macName).")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                    newShell(.prominent)
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(spacing: 0) {
                            ForEach(Self.recent(shell.visibleSessions), id: \.id) { session in
                                sessionRow(session, now: context.date)
                            }
                        }
                    }
                    newShell(.inline)
                }
            }
        }
    }

    private func newShell(_ style: NewShellControl.Style) -> some View {
        NewShellControl(shells: shell.shells(for: shell.selectedMacID), preferred: shell.preferredShell(for: shell.selectedMacID),
                        hostName: macName, style: style) { router.terminal = .new(shell: $0) }
    }

    /// Running sessions first, most recent output first; at most three.
    static func recent(_ sessions: [ShellSessionInfo]) -> [ShellSessionInfo] {
        Array(sessions.sorted { ($0.running ? 1 : 0, $0.lastOutputAt) > ($1.running ? 1 : 0, $1.lastOutputAt) }.prefix(3))
    }

    private func sessionRow(_ session: ShellSessionInfo, now: Date) -> some View {
        Button { router.terminal = .attach(session.id) } label: {
            HStack(spacing: 12) {
                Circle().fill(session.running ? PTColor.tint : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(shell.title(of: session)).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(RemoteShellCard.status(session, now: now, kind: shell.selectedKind)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .shellPeek(session, shell: shell, open: { router.terminal = .attach(session.id) }, rename: { renaming = session })
        .accessibilityHint("Opens the terminal. Touch and hold to peek at its output.")
    }

    // MARK: Setup

    private var setupCard: some View {
        PTSurface {
            VStack(alignment: .leading, spacing: 14) {
                Text("Reach it from anywhere").font(.headline)
                Text("Open its shell and see its screen from this \(ThisDevice.name), even away from home.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ShellSetupSteps(paired: true, words: shell.words)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Switch rows

/// Why a switch can't change, or what went wrong, with a fix where this phone has one.
struct SwitchProblem {
    let text: String
    /// Something went wrong (amber), rather than how things are (grey).
    var warning = false
    var fix: (title: String, action: () -> Void)?

    init(_ text: String, warning: Bool = false, fix: (String, () -> Void)? = nil) {
        self.text = text
        self.warning = warning
        self.fix = fix.map { (title: $0.0, action: $0.1) }
    }
}

/// A plain on/off switch for the Mac: the system switch on the right, what
/// it's doing under the title, and why it can't change right under that.
struct SwitchRow: View {
    let title: String
    let symbol: String
    let status: String
    /// On, but not working (a failed VPN).
    var warning = false
    let isOn: Bool
    /// Sent and not yet answered: the switch shows where it's going.
    var pending = false
    var enabled = true
    var problem: SwitchProblem?
    let set: (Bool) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: Binding(get: { isOn }, set: set)) {
                HStack(spacing: 12) {
                    // At accessibility sizes the words need the room.
                    if !typeSize.isAccessibilitySize {
                        SwitchIcon(symbol: symbol, on: isOn, warning: warning).opacity(enabled ? 1 : 0.5)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.body.weight(.semibold))
                            .foregroundStyle(enabled ? .primary : .secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if pending { ProgressView().controlSize(.mini) }
                            Text(status)
                                .font(.subheadline)
                                .foregroundStyle(warning ? PTColor.attentionText : .secondary)
                                .contentTransition(.opacity)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .toggleStyle(.switch)
            .tint(PTColor.tint)
            .disabled(!enabled)
            .padding(10)
            .frame(minHeight: 60)
            .accessibilityValue(pending ? "Waiting for Mac" : isOn ? "On" : "Off")
            if let problem {
                SwitchNote(problem: problem)
                    .padding(.leading, typeSize.isAccessibilitySize ? 10 : 58)
                    .padding(.trailing, 10)
                    .padding(.bottom, 10)
            }
        }
        .animation(.easeOut(duration: 0.25), value: isOn)
        .animation(.easeOut(duration: 0.25), value: problem?.text)
    }
}

/// A reason under a switch (or a group of them), with its fix.
struct SwitchNote: View {
    let problem: SwitchProblem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(problem.text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: problem.warning ? "exclamationmark.triangle.fill" : "info.circle")
            }
            .font(.footnote)
            .foregroundStyle(problem.warning ? PTColor.attentionText : .secondary)
            if let fix = problem.fix {
                Button(fix.title, action: fix.action)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(problem.warning ? PTColor.attentionText : PTColor.tintText)
                    .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(problem.warning ? 10 : 0)
        .background(problem.warning ? PTColor.attention.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct SwitchIcon: View {
    let symbol: String
    let on: Bool
    let warning: Bool

    var body: some View {
        Image(systemName: warning ? "exclamationmark.triangle.fill" : symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(warning ? PTColor.onAttention : on ? PTColor.onTint : Color.primary)
            .frame(width: 36, height: 36)
            .background(warning ? PTColor.attention : on ? PTColor.tint : Color.primary.opacity(0.08), in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Screen card (iPad)

/// The Mac's screen as a card of its own on iPad, where there's room to make
/// it as easy to find as the switches.
struct ScreenCard: View {
    let macName: String
    let enabled: Bool
    /// Under the title: what it does, or why it can't.
    var detail: String = ScreenCard.macDetail
    /// What's drawn on the card: a MacBook for a Mac, the host's own glyph for a PC.
    var symbol: String = ScreenCard.macSymbol
    let open: () -> Void

    static let macDetail = "See and control the Mac. Touch, a trackpad and a keyboard all work."
    static let macSymbol = "macbook"

    var body: some View {
        PTSurface(padding: 14) {
            HStack(spacing: 18) {
                Button(action: open) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red: 0.07, green: 0.23, blue: 0.2), Color(red: 0.05, green: 0.11, blue: 0.16)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: symbol)
                            .font(.system(size: 54, weight: .light))
                            .foregroundStyle(PTColor.tint.opacity(0.8))
                    }
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(PTColor.hairline))
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .frame(maxWidth: 260)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Control \(macName)'s screen")
                VStack(alignment: .leading, spacing: 8) {
                    Text("Screen").font(.body.weight(.semibold))
                    Text(detail)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: open) { Label("Control", systemImage: "cursorarrow") }
                        .buttonStyle(PTProminentButtonStyle())
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }
}
