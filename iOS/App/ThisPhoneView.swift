import SwiftUI
import PassthroughCore
import PassthroughUI

/// This phone's own side, one tap in from the Mac tab: its sharing, its
/// traffic and data use, and the Macs it's paired with.
struct ThisPhoneView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.horizontalSizeClass) private var widthClass
    @Binding var showPairing: Bool
    @Binding var showSettings: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                #if PT_REMOTE
                RemoteStatusCard(showPairing: $showPairing)
                MacsCard(showPairing: $showPairing)
                Text("A computer pairs over the USB cable, once. After that its shells, screen and switches reach this \(ThisDevice.name) over the internet, end-to-end encrypted. \(AppEdition.appName) never shares this \(ThisDevice.name)'s internet.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).padding(.horizontal, 12)
                #else
                if let hotspot = model.hotspot {
                    // iPad: its internet, the iPhone it comes from, and its Macs.
                    PTSurface(padding: 6) { HotspotPairingRow(hotspot: hotspot) }
                    UpstreamPhoneCard(hotspot: hotspot)
                    MacsCard(showPairing: $showPairing)
                } else {
                    HeroCard(showPairing: $showPairing)
                    if model.state == .running, !model.stats.macs.isEmpty { SharingCard() }
                    MacsCard(showPairing: $showPairing)
                    FlowCard()
                    ThroughputCard()
                    UsageCard()
                    footer
                }
                #endif
            }
            .padding(.horizontal, widthClass == .regular ? 32 : 16)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .background(PTColor.background)
        .navigationTitle("This \(ThisDevice.name)")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
    }

    #if !PT_REMOTE
    private var footer: some View {
        Text("A Mac reaches this \(ThisDevice.name) over the USB cable (or its wireless link), an iPad over its Personal Hotspot. Their connections are opened by this phone's own network stack, not shared through the hotspot.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
    }
    #endif
}

#if PT_REMOTE
// MARK: - Remote

/// Passthrough Remote's side: whether a computer can reach this device over
/// the cable to pair (while the app is open), and which ones are here now.
struct RemoteStatusCard: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showPairing: Bool

    var body: some View {
        PTSurface(padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "cable.connector")
                        .font(.title2).foregroundStyle(PTColor.tintText)
                        .frame(width: 32).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.headline)
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if case .failed(let message) = model.state {
                    Text(message).font(.caption).foregroundStyle(PTColor.problem)
                }
                if model.pairedClients.isEmpty, model.state == .running {
                    Button { showPairing = true } label: { Label("Pair a Mac or PC", systemImage: "laptopcomputer.and.iphone") }
                        .buttonStyle(PTProminentButtonStyle())
                }
            }
        }
    }

    private var title: String {
        switch model.state {
        case .running:
            let here = model.stats.connectedMacs
            if here.count == 1, let one = here.first { return "\(one.name) is plugged in" }
            return here.isEmpty ? "Ready for the cable" : "\(here.count) computers plugged in"
        case .starting: return "Getting ready\u{2026}"
        case .stopping, .stopped: return "Not listening on the cable"
        case .failed: return "Couldn't listen on the cable"
        }
    }

    private var detail: String {
        model.pairedClients.isEmpty
            ? "Plug this \(ThisDevice.name) into your Mac or PC, open Passthrough there, and pair with a code."
            : "The cable is only for pairing. Shells, the screen and switches work over the internet, with this app open."
    }
}
#else
// MARK: - Flow map

/// Live picture of how a Mac's traffic moves through this phone.
struct FlowCard: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    private var flowState: FlowMapState {
        let macs = model.stats.connectedMacs
        let macName = macs.count > 1 ? "\(macs.count) Macs" : (macs.first?.name ?? "Mac")
        return FlowMapState(perspective: .iphone, macName: macName, phoneName: model.deviceName,
                            linkUp: model.state == .running && !macs.isEmpty,
                            busy: model.state == .starting || (model.state == .running && macs.isEmpty),
                            radio: model.radio, downRate: model.meter.downRate, upRate: model.meter.upRate,
                            activeConnections: model.stats.active, wireless: model.servingWirelessly, wirelessCarrier: model.stats.wirelessCarrier)
    }

    var body: some View {
        PTSurface(padding: 10) {
            VStack(alignment: .leading, spacing: 4) {
                PTSectionTitle("How it flows", icon: "point.3.connected.trianglepath.dotted").padding(.leading, 6)
                FlowMap(state: flowState, height: 90, active: scenePhase == .active)
            }
        }
    }
}

// MARK: - Hero

struct HeroCard: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showPairing: Bool

    private var ringMode: StatusRing.Mode {
        switch model.state {
        case .running: return .live
        case .starting, .stopping: return .busy
        case .failed: return .error
        case .stopped: return .idle
        }
    }

    var body: some View {
        PTSurface(padding: 22) {
            VStack(spacing: 18) {
                ZStack {
                    StatusRing(mode: ringMode, size: 196, lineWidth: 11)
                    PowerButton(isOn: model.state.isActive, busy: model.state == .starting || model.state == .stopping) {
                        model.toggle()
                    }
                }
                .padding(.top, 4)

                VStack(spacing: 8) {
                    Text(statusLine)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                    if case .failed(let message) = model.state {
                        Text(message).font(.caption).foregroundStyle(PTColor.problem).multilineTextAlignment(.center)
                    }
                    if model.sharingWiFiInsteadOfCellular {
                        Label("This \(ThisDevice.name) is on Wi-Fi, so your Mac uses its Wi-Fi, not cellular. Turn off Wi-Fi to share cellular.", systemImage: "wifi")
                            .font(.caption).foregroundStyle(PTColor.attentionText).multilineTextAlignment(.center)
                    }
                    HStack(spacing: 8) {
                        if let radio = model.radio { PTPill(radio, icon: "antenna.radiowaves.left.and.right", tint: PTTheme.down) }
                        PTPill(model.servingWirelessly ? (model.stats.wirelessCarrier ?? "Wireless") : "USB",
                               icon: model.servingWirelessly ? Self.carrierIcon(model.stats.wirelessCarrier) : "cable.connector", tint: .secondary)
                        PTPill(model.hosting == .background ? "Background" : "Foreground", icon: model.hosting == .background ? "moon.zzz.fill" : "sun.max.fill", tint: .secondary)
                        if model.state == .running {
                            PTPill("\(model.stats.active) open", icon: "arrow.left.arrow.right", tint: PTTheme.up)
                        }
                    }
                }

                if model.pairedClients.isEmpty && model.state == .running {
                    Button { showPairing = true } label: {
                        Label("Pair your Mac", systemImage: "laptopcomputer.and.iphone")
                    }
                    .buttonStyle(PTProminentButtonStyle())
                }
            }
        }
    }

    private var statusLine: String {
        switch model.state {
        case .stopped: return "Off. Tap to share this \(ThisDevice.name)'s internet with your Mac"
        case .starting: return "Turning on…"
        case .stopping: return "Turning off…"
        case .failed: return "Couldn't turn on"
        case .running:
            if let mac = model.stats.connectedMacs.first { return "\(mac.name) is online through this \(ThisDevice.name)" }
            return "Sharing. Plug in your Mac and connect from its menu bar."
        }
    }

    static func carrierIcon(_ carrier: String?) -> String {
        switch carrier {
        case "Hotspot": return "personalhotspot"
        case "USB": return "cable.connector"
        default: return "wifi"
        }
    }
}

struct PowerButton: View {
    let isOn: Bool
    let busy: Bool
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isOn ? PTColor.tint : Color.primary.opacity(0.08))
                    .frame(width: 128, height: 128)
                    .shadow(color: isOn ? PTColor.tint.opacity(0.35) : .clear, radius: 20, y: 6)
                Image(systemName: "power")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(isOn ? PTColor.onTint : Color.primary.opacity(0.6))
                    .opacity(busy ? 0.4 : 1)
            }
            .scaleEffect(pressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.15), value: pressed)
            .animation(.easeInOut(duration: 0.4), value: isOn)
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in pressed = true }.onEnded { _ in pressed = false })
        .accessibilityLabel(isOn ? "Stop sharing this \(ThisDevice.name)'s internet" : "Share this \(ThisDevice.name)'s internet")
        .sensoryFeedback(.impact(weight: .medium), trigger: isOn)
    }
}

// MARK: - Throughput

struct ThroughputCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        PTSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PTSectionTitle("Live throughput", icon: "waveform.path.ecg")
                    Spacer()
                    if let d = model.sessionDuration {
                        Text(ByteFormat.duration(d)).font(PTTheme.mono(12)).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    RateReadout(model.meter.downRate, direction: .down, size: 30)
                    Spacer()
                    RateReadout(model.meter.upRate, direction: .up, size: 30)
                }
                ThroughputChart(samples: model.meter.history, height: 110)
                HStack {
                    StatCell("Session down", value: ByteFormat.bytes(model.stats.rx), tint: PTTheme.down)
                    StatCell("Session up", value: ByteFormat.bytes(model.stats.tx), tint: PTTheme.up)
                    StatCell("Connections", value: "\(model.stats.totalConnections)")
                }
            }
        }
    }
}

// MARK: - Usage

struct UsageCard: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirmReset = false

    var body: some View {
        PTSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PTSectionTitle("Data used", icon: "chart.bar.fill")
                    Spacer()
                    Button("Reset month") { confirmReset = true }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .padding(.vertical, -15)
                }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ByteFormat.bytes(model.usage.monthTotal))
                            .font(PTTheme.mono(28, weight: .bold))
                            .contentTransition(.numericText())
                        Text("since \(model.usage.monthStart, format: .dateTime.month(.wide).day())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(ByteFormat.bytes(model.usage.allTotal)).font(PTTheme.mono(17, weight: .semibold))
                        Text("all time").font(.caption).foregroundStyle(.secondary)
                    }
                }
                UsageBar(down: Double(model.usage.monthRx), up: Double(model.usage.monthTx))
            }
        }
        .confirmationDialog("Reset this month's counter?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { model.usage.resetMonth() }
        }
    }
}

struct UsageBar: View {
    let down: Double
    let up: Double
    var body: some View {
        let total = max(down + up, 1)
        GeometryReader { geo in
            HStack(spacing: 2) {
                Capsule().fill(PTTheme.down).frame(width: max(4, geo.size.width * down / total))
                Capsule().fill(PTTheme.up).frame(width: max(4, geo.size.width * up / total))
            }
        }
        .frame(height: 6)
        .accessibilityLabel("Download \(ByteFormat.bytes(Int64(down))), upload \(ByteFormat.bytes(Int64(up)))")
    }
}

// MARK: - Sharing with

/// Who is using this phone's internet right now: Macs over the cable or the
/// wireless link, iPads over the hotspot.
struct SharingCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        PTSurface {
            VStack(alignment: .leading, spacing: 10) {
                PTSectionTitle("Sharing with", icon: "dot.radiowaves.left.and.right")
                ForEach(model.stats.macs) { client in
                    HStack(spacing: 12) {
                        Image(systemName: client.kind == .ipad ? "ipad" : "laptopcomputer")
                            .frame(width: 24).foregroundStyle(PTColor.tintText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(client.name).font(.subheadline.weight(.semibold))
                            Text(how(client)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        PTStatusDot(color: PTColor.tint, live: true)
                    }
                    .frame(minHeight: 44)
                }
                if !model.stats.connectedIPads.isEmpty {
                    Text("An iPad's traffic leaves from this iPhone itself. Personal Hotspot stays on so the iPad can find this iPhone, but its traffic doesn't go through the hotspot.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func how(_ client: ConnectedMac) -> String {
        let since = "since \(client.since.formatted(date: .omitted, time: .shortened))"
        if client.kind == .ipad { return "Over the hotspot \u{00B7} \(since)" }
        return "\(client.wireless == true ? "Wireless link" : "USB") \u{00B7} \(since)"
    }
}

#endif

// MARK: - Macs

/// The Macs and iPads paired with this phone. An iPad is added by scanning
/// the code it shows (iPhone only: an iPad isn't another iPad's internet).
struct MacsCard: View {
    @EnvironmentObject private var model: AppModel
    @Binding var showPairing: Bool
    @State private var scanIPad = false

    var body: some View {
        PTSurface {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PTSectionTitle(AppEdition.isRemote ? "Paired computers" : ThisDevice.isPad ? "Paired Macs" : "Paired devices", icon: "laptopcomputer")
                    Spacer()
                    Menu {
                        Button { showPairing = true } label: { Label("Pair a Mac or PC", systemImage: "laptopcomputer") }
                        #if !PT_REMOTE
                        if !ThisDevice.isPad {
                            Button { scanIPad = true } label: { Label("Scan an iPad's code", systemImage: "qrcode.viewfinder") }
                        }
                        #endif
                    } label: {
                        Label("Pair", systemImage: "plus").font(.caption.weight(.bold))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(PTColor.tintText)
                    .controlSize(.small)
                    .accessibilityLabel("Pair a Mac, PC or iPad")
                }
                if model.pairedClients.isEmpty && model.pairedIPads.isEmpty {
                    Text(AppModel.servesWhileOpen
                         ? "No Mac paired yet. Tap Pair and enter the code in Passthrough on your Mac, with the cable plugged in."
                         : "Nothing paired yet. Tap Pair: a Mac or PC enters a code with the cable plugged in, and an iPad shows a code to scan.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(model.pairedClients + model.pairedIPads) { client in
                        // connectedMacIDs counts Macs only; an iPad is live when it's in the stats' iPads.
                        let live = client.isIPad ? model.stats.connectedIPads.contains { $0.id == client.id }
                                                 : model.connectedMacIDs.contains(client.id)
                        // A computer's own nouns and glyph: a PC is never called a Mac.
                        let words = HostWords(kind: model.shell.kind(of: client.id), name: client.name, device: ThisDevice.name)
                        HStack(spacing: 12) {
                            PTStatusDot(color: live ? PTColor.tint : .secondary.opacity(0.5), live: live)
                            Image(systemName: client.isIPad ? "ipad" : words.symbol)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(client.name).font(.subheadline.weight(.semibold))
                                Text(live ? Self.liveNote(client) : lastSeen(client))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Button(role: .destructive) { model.revoke(client) } label: {
                                    Label(client.isIPad ? "Forget this iPad" : "Forget \(words.this)", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("More for \(client.name)")
                        }
                        .frame(minHeight: 44)
                        if !live, model.pairingTrouble.contains(client.id) { PairingTroubleNote(client: client) }
                    }
                }
            }
        }
        #if !PT_REMOTE
        .sheet(isPresented: $scanIPad) { IPadScannerSheet() }
        #endif
    }

    private static func liveNote(_ client: PairedClient) -> String {
        #if !PT_REMOTE
        if client.isIPad { return "Using this iPhone's internet over its hotspot" }
        #endif
        return "Connected now"
    }

    private func lastSeen(_ client: PairedClient) -> String {
        guard let seen = client.lastSeen else { return "Paired \(client.pairedAt.formatted(.relative(presentation: .named)))" }
        return "Last seen \(seen.formatted(.relative(presentation: .named)))"
    }
}

/// A paired computer no longer takes this app's pairing (`PairingTrouble`):
/// why, and how to pair again. Forgetting it here is the app's half.
struct PairingTroubleNote: View {
    @EnvironmentObject private var model: AppModel
    let client: PairedClient
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(PairingTrouble.note(computer: client.name, device: ThisDevice.name)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(.footnote)
            .foregroundStyle(PTColor.attentionText)
            Text(PairingTrouble.fix(computer: client.name, device: ThisDevice.name))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(role: .destructive) { asking = true } label: { Label("Forget \(client.name) here", systemImage: "trash") }
                .font(.footnote.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .frame(minHeight: 44)
                // The computer's word isn't proven (`PairingTrouble`): forgetting asks first.
                .confirmationDialog("Forget \(client.name)?", isPresented: $asking, titleVisibility: .visible) {
                    Button("Forget \(client.name)", role: .destructive) { model.revoke(client) }
                } message: {
                    Text("This app's pairing with it is removed, and its shells and screen stop until you pair again over the cable.")
                }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
