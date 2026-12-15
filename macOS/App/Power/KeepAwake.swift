import Foundation
import IOKit
import SwiftUI
import PassthroughCore

/// Keeps the Mac from sleeping so long sessions survive: an idle-sleep
/// assertion in the app, plus lid-close sleep held by the root helper. Turns
/// itself off at a battery threshold when running on battery, and when the Mac
/// runs hot, so a closed laptop can sleep instead. Off by default.
@MainActor
final class KeepAwakeController: ObservableObject {
    /// Off in snapshot runs, which only draw: they mustn't read or hold the real Mac's.
    @Published private(set) var isOn: Bool = !SessionCoordinator.isSnapshotRun && UserDefaults.standard.bool(forKey: "keepAwake") {
        didSet {
            guard !SessionCoordinator.isSnapshotRun else { return }
            UserDefaults.standard.set(isOn, forKey: "keepAwake")
            power.apply(isOn)
            applyLidClose(isOn)
        }
    }
    /// True once the root helper has confirmed lid-close sleep is disabled.
    @Published private(set) var lidCloseHeld = false
    /// Auto-disable when the battery falls to the threshold (on battery power).
    @AppStorage("batteryAutoOff") var batteryAutoOff = true
    @AppStorage("batteryAutoOffThreshold") var batteryAutoOffThreshold = 20
    @Published private(set) var battery = BatteryMonitor.read()
    /// A laptop: a desktop Mac has no battery and no lid to close.
    var hasLid: Bool { battery.hasBattery }
    /// Auto-disable when macOS reports the Mac running hot.
    @AppStorage("thermalAutoOff") var thermalAutoOff = true
    @Published private(set) var thermal = ProcessInfo.processInfo.thermalState
    /// Set when keep-awake can't be turned on (or was auto-disabled) due to low battery or heat.
    @Published private(set) var blockedReason: String?
    private enum Cause { case battery, heat }
    /// What `blockedReason` is about, so each check clears only its own.
    @Published private var blockedBy: Cause?
    /// Keep awake turned itself off, or refused to turn on, for low battery (else for heat).
    var blockedByBattery: Bool { blockedBy == .battery }
    /// Why keep-awake last turned itself off or refused to turn on: `MacState.stoppedBattery` or `stoppedHeat`.
    var stoppedBy: String? {
        switch blockedBy {
        case .battery: MacState.stoppedBattery
        case .heat: MacState.stoppedHeat
        case nil: nil
        }
    }
    private var thermalObserver: NSObjectProtocol?

    private let helper: HelperClient
    private let power = PowerManager()

    init(helper: HelperClient) {
        self.helper = helper
        power.apply(isOn)
        // Snapshot runs start no helper: draw a charging laptop, with lid-close sleep held once Keep awake is on.
        if SessionCoordinator.isSnapshotRun {
            battery = BatteryReading(percent: 82, isOnAC: true, hasBattery: true)
            lidCloseHeld = isOn
        }
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification,
                                                                 object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.checkThermal() }
        }
    }

    /// Puts Keep awake into a synthetic state for snapshots: on, or refused for low battery (`battery`) or heat.
    func debugApply(on: Bool, battery percent: Int? = nil, hot: Bool = false) {
        isOn = on
        lidCloseHeld = on
        if let percent {
            battery = BatteryReading(percent: percent, isOnAC: false, hasBattery: true)
            blockedBy = .battery; blockedReason = "battery"
        }
        if hot { thermal = .serious; blockedBy = .heat; blockedReason = "heat" }
    }

    /// Re-asserts lid-close sleep once the helper is known to be current.
    func resume() { applyLidClose(isOn) }

    /// Turn keep-awake on/off with low-battery and heat prechecks. If either
    /// limit is already reached it refuses to turn on and records a reason to
    /// show under the toggle.
    func set(_ on: Bool) {
        if on, batteryAutoOff {
            let r = BatteryMonitor.read()
            battery = r
            if r.hasBattery, !r.isOnAC, r.percent >= 0, r.percent <= batteryAutoOffThreshold {
                block(.battery, "Battery is \(r.percent)% — at or below your \(batteryAutoOffThreshold)% limit. Plug in, or lower the limit in Settings, to keep the Mac awake.")
                return
            }
        }
        if on, thermalAutoOff {
            thermal = ProcessInfo.processInfo.thermalState
            if Self.isHot(thermal) {
                block(.heat, "The Mac is running \(Self.describe(thermal)). Let it cool down, or turn off the heat limit in Settings, to keep it awake.")
                return
            }
        }
        blockedReason = nil
        blockedBy = nil
        isOn = on
    }

    /// Keep-awake off (or refused) for `cause`, with the reason shown under the toggle.
    private func block(_ cause: Cause, _ reason: String) {
        blockedBy = cause
        blockedReason = reason
        if isOn { isOn = false }
    }

    private func clearBlock(_ cause: Cause) {
        guard blockedBy == cause else { return }
        blockedBy = nil
        blockedReason = nil
    }

    /// Serious is where macOS starts slowing the Mac down to cool it.
    static func isHot(_ state: ProcessInfo.ThermalState) -> Bool { state == .serious || state == .critical }

    static func describe(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "cool"
        case .fair: return "warm"
        case .serious: return "hot"
        case .critical: return "very hot"
        @unknown default: return "hot"
        }
    }

    /// Called periodically. If keep-awake is on and the battery hits the
    /// user's threshold while on battery power, turn keep-awake off so the Mac
    /// can sleep and stop draining, even with the lid closed.
    func checkBattery() {
        let reading = BatteryMonitor.read()
        battery = reading
        if reading.isOnAC || reading.percent > batteryAutoOffThreshold { clearBlock(.battery) }
        guard isOn, batteryAutoOff, reading.hasBattery, !reading.isOnAC, reading.percent >= 0 else { return }
        if reading.percent <= batteryAutoOffThreshold {
            ptLog(.warning, "Battery \(reading.percent)% ≤ \(batteryAutoOffThreshold)% on battery: turning keep-awake off")
            block(.battery, "Turned off at \(reading.percent)% (your \(batteryAutoOffThreshold)% limit). Plug in to keep the Mac awake.")
        }
    }

    /// On macOS's thermal-state change and periodically. If keep-awake is on
    /// and the Mac runs hot, turn keep-awake off so it can sleep and cool down,
    /// even with the lid closed.
    func checkThermal() {
        thermal = ProcessInfo.processInfo.thermalState
        if !Self.isHot(thermal) { clearBlock(.heat) }
        guard isOn, thermalAutoOff, Self.isHot(thermal) else { return }
        ptLog(.warning, "The Mac is running \(Self.describe(thermal)): turning keep-awake off so it can sleep and cool down")
        block(.heat, "Turned off because the Mac was running \(Self.describe(thermal)). It can sleep and cool down now.")
    }

    /// Hands lid-close sleep back before the app quits.
    func shutdown() async {
        if isOn { _ = await helper.setDisableSleep(false) }
    }

    /// Keep awake is on but lid-close sleep isn't held: the helper was waiting
    /// for approval, restarted, or lost this app's connection (it turns
    /// lid-close sleep back on when its last client goes). Asks it again, once
    /// it can answer. Also notices macOS saying lid-close sleep is on while
    /// we think it's held, and asks again then too. Called every 10 s and when
    /// the helper is approved or restarts.
    func heal() {
        guard isOn, !SessionCoordinator.isSnapshotRun, lidTask == nil, helper.availability == .ready else { return }
        if lidCloseHeld, Self.systemSleepDisabled() != false { return }
        if lidCloseHeld { ptLog(.warning, "Keep awake: macOS has lid-close sleep on again; asking the helper to hold it") }
        applyLidClose(true)
    }

    /// What macOS itself says (`pmset -g`'s SleepDisabled), nil if it can't be read.
    static func systemSleepDisabled() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    /// The helper restarted: a new helper holds nothing for this app, even if
    /// macOS still says lid-close sleep is off, so ask it again.
    func helperRestarted() {
        guard isOn else { return }
        lidCloseHeld = false
        heal()
    }

    /// The last helper call asked for; calls run one after another, in order.
    private var lidTask: Task<Void, Never>?
    private var lidCalls = 0
    private var warnedLid = false

    /// Ask the root helper to disable/enable full (lid-close) sleep. The helper
    /// auto-reverts if this app disconnects, so the Mac can never get stuck awake.
    /// A call that Keep awake changed under is skipped, so the last one wins.
    private func applyLidClose(_ on: Bool) {
        if on, helper.availability != .ready { _ = helper.register() }
        let previous = lidTask
        lidCalls += 1
        let call = lidCalls
        lidTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { if self.lidCalls == call { self.lidTask = nil } }
            guard self.isOn == on else { return }
            let ok = await self.helper.setDisableSleep(on)
            guard self.isOn == on else { return }
            self.lidCloseHeld = on && ok
            // Said once until it works: `heal` asks again every 10 s.
            if on && !ok, !self.warnedLid {
                ptLog(.warning, "Keep awake: idle sleep is held, but lid-close needs the helper approved.")
            }
            self.warnedLid = on && !ok
        }
    }
}
