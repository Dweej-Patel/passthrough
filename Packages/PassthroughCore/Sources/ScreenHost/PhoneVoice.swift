#if os(macOS)
import AudioToolbox
import CoreAudio
import Foundation
import PassthroughCore

/// The "Passthrough Microphone" input device (macOS/Microphone, a Core Audio
/// plug-in the root helper installs): it records what is played to it.
public enum VirtualMicrophone {
    /// The driver's `kDeviceUID`.
    public static let deviceUID = "PassthroughMicrophone"

    /// The device, if the Mac has it now.
    public static var deviceID: AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid = deviceUID as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    public static var isInstalled: Bool { deviceID != nil }
}

/// Makes the "Passthrough Microphone" this Mac's input while a phone is its
/// microphone, so dictation and every app that listens to the Mac's input
/// hear the phone without being pointed at the device by hand; the input the
/// Mac had comes back when the phone's microphone goes off. An app set to one
/// particular microphone keeps listening to that one.
public enum MacInput {
    private static let lock = NSLock()
    /// The phones that are this Mac's microphone now.
    private static var holders = 0
    /// The input the Mac had before (its UID), kept across launches: a quit
    /// while a phone was the microphone must not leave the Mac on a silent input.
    private static let previousKey = "phoneMicrophone.previousInput"

    /// A phone's voice now plays to `device`: it becomes the input.
    static func take(_ device: AudioDeviceID) {
        lock.withLock {
            holders += 1
            // Already the input (chosen by hand): nothing to change, and nothing to put back later.
            let current = defaultInput
            guard holders == 1, current != device else { return }
            guard setDefaultInput(device) else {
                return ptLog(.warning, "screen: couldn't make the Passthrough Microphone this Mac's input")
            }
            UserDefaults.standard.set(current.flatMap(uid(of:)) ?? "", forKey: previousKey)
            ptLog(.info, "screen: the Passthrough Microphone is this Mac's input while a phone is its microphone")
        }
    }

    /// A phone's voice stopped: with the last one, the Mac's own input is back.
    static func release() {
        lock.withLock {
            holders = max(0, holders - 1)
            if holders == 0 { restore() }
        }
    }

    /// At launch: puts the Mac's own input back if an earlier run ended while a phone was its microphone.
    public static func recover() {
        lock.withLock { if holders == 0 { restore() } }
    }

    /// Quitting: puts the Mac's own input back now, without waiting for the phones' voices to stop
    /// (the app may be gone before they have).
    public static func restoreForQuit() {
        lock.withLock {
            holders = 0
            restore()
        }
    }

    /// Only an input this changed, and only while it is still the Passthrough
    /// Microphone: one chosen by hand, before or since, is left alone.
    private static func restore() {
        guard let previous = UserDefaults.standard.string(forKey: previousKey) else { return }
        UserDefaults.standard.removeObject(forKey: previousKey)
        guard let virtual = VirtualMicrophone.deviceID, defaultInput == virtual else { return }
        // The one it had, or (unplugged since, or never known) another the Mac has.
        guard let device = device(uid: previous).flatMap({ hasInput($0) ? $0 : nil }) ?? otherInput(than: virtual) else { return }
        if setDefaultInput(device) { ptLog(.info, "screen: this Mac's own input is back") }
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static var defaultInput: AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func setDefaultInput(_ device: AudioDeviceID) -> Bool {
        var address = address(kAudioHardwarePropertyDefaultInputDevice)
        var device = device
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil,
                                          UInt32(MemoryLayout<AudioDeviceID>.size), &device) == noErr
    }

    private static func uid(of device: AudioDeviceID) -> String? {
        var address = address(kAudioDevicePropertyDeviceUID)
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }

    private static func device(uid: String) -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var uid = uid as CFString
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    /// Whether `device` records anything.
    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr && size > 0
    }

    /// Another input the Mac has, its built-in microphone first.
    private static func otherInput(than excluded: AudioDeviceID) -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        let inputs = devices.filter { $0 != excluded && hasInput($0) }
        return inputs.first { device in
            var address = Self.address(kAudioDevicePropertyTransportType)
            var transport: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr && transport == kAudioDeviceTransportTypeBuiltIn
        } ?? inputs.first
    }
}

/// Where a phone's voice goes (`ScreenVideoStreamer`).
protocol VoiceSink: AnyObject {
    /// Starts taking voice; anything but `on` and nothing is played. May take a moment.
    func start() -> ScreenVideoWire.MicrophoneState
    /// The next samples (`ScreenVideoWire.voice`).
    func play(_ samples: Data)
    func stop()
}

/// Plays a phone's voice to the "Passthrough Microphone" device, which records
/// it for whatever listens to that microphone. Only that device: never the
/// Mac's speakers (without the device there is nothing to start).
///
/// An output unit of its own, set to the device, and not an AVAudioEngine: that
/// one follows the Mac's default devices, so making the device the Mac's input
/// (`MacInput`) moved it to the speakers and stopped it a third of a second
/// after it started, and every app heard silence.
final class PhoneVoicePlayer: VoiceSink, @unchecked Sendable {
    /// What the device's render thread and the stream's queue share.
    final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = VoiceBuffer()
        /// Samples the device has taken since the start.
        private var pulled = 0
        /// Samples that came from the phone, and the loudest.
        private var pushed = 0
        private var peak: Float = 0

        func push(_ samples: UnsafeBufferPointer<Float>) {
            let loudest = samples.reduce(0) { max($0, abs($1)) }
            lock.withLock { buffer.push(samples); pushed += samples.count; peak = max(peak, loudest) }
        }
        func pull(into out: UnsafeMutableBufferPointer<Float>) { lock.withLock { buffer.pull(into: out); pulled += out.count } }
        func clear() { lock.withLock { buffer.clear(); pulled = 0; pushed = 0; peak = 0 } }
        var taken: Int { lock.withLock { pulled } }
        /// How much came and went, in seconds, for the log: which half to look at when an app hears nothing.
        var summary: String {
            lock.withLock {
                let rate = Double(ScreenVideoWire.voiceSampleRate)
                return String(format: "%.1f s came from the phone (loudest %.3f), %.1f s went to the microphone", Double(pushed) / rate, peak, Double(pulled) / rate)
            }
        }
    }

    private let lock = NSLock()
    let shared = Shared()
    private var unit: AudioUnit?
    /// The Passthrough Microphone is the Mac's input on this player's account (`MacInput`).
    private var holdsInput = false

    deinit { stop() }

    func start() -> ScreenVideoWire.MicrophoneState {
        lock.withLock {
            if unit != nil { return .on }
            guard let device = VirtualMicrophone.deviceID else { return .notInstalled }
            shared.clear()
            guard let unit = Self.output(to: device, from: shared) else { return .failed }
            let status = AudioOutputUnitStart(unit)
            guard status == noErr else {
                ptLog(.warning, "screen: couldn't start the Passthrough Microphone: \(status)")
                Self.dispose(unit)
                return .failed
            }
            self.unit = unit
            // Heard without choosing the device in each app: it is the Mac's input while this plays.
            MacInput.take(device)
            holdsInput = true
            return .on
        }
    }

    /// An output unit that plays `shared` to `device` and to no other, ready to start. It converts
    /// from the wire's rate to the device's.
    private static func output(to device: AudioDeviceID, from shared: Shared) -> AudioUnit? {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        var made: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description), AudioComponentInstanceNew(component, &made) == noErr, let unit = made else {
            ptLog(.warning, "screen: couldn't make an output for the Passthrough Microphone")
            return nil
        }
        var device = device
        var format = AudioStreamBasicDescription(mSampleRate: Double(ScreenVideoWire.voiceSampleRate), mFormatID: kAudioFormatLinearPCM,
                                                 mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 4, mFramesPerPacket: 1,
                                                 mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        // `shared` outlives the unit: `stop` and `deinit` dispose of it, which ends its callbacks.
        var callback = AURenderCallbackStruct(inputProc: { context, _, _, _, frames, buffers in
            guard let buffers else { return noErr }
            let shared = Unmanaged<Shared>.fromOpaque(context).takeUnretainedValue()
            for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                guard let data = buffer.mData else { continue }
                shared.pull(into: UnsafeMutableBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                                             count: min(Int(frames), Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)))
            }
            return noErr
        }, inputProcRefCon: Unmanaged.passUnretained(shared).toOpaque())
        var status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device,
                                          UInt32(MemoryLayout<AudioDeviceID>.size))
        if status == noErr {
            status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
        }
        if status == noErr {
            status = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                                          UInt32(MemoryLayout<AURenderCallbackStruct>.size))
        }
        if status == noErr { status = AudioUnitInitialize(unit) }
        guard status == noErr else {
            ptLog(.warning, "screen: couldn't play to the Passthrough Microphone device: \(status)")
            dispose(unit)
            return nil
        }
        return unit
    }

    private static func dispose(_ unit: AudioUnit) {
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    func play(_ samples: Data) {
        let count = samples.count / 2
        guard count > 0 else { return }
        var floats = [Float](repeating: 0, count: count)
        samples.withUnsafeBytes { raw in
            for index in 0..<count {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                floats[index] = Float(sample) / 32768
            }
        }
        floats.withUnsafeBufferPointer { shared.push($0) }
    }

    func stop() {
        lock.withLock {
            if let unit {
                Self.dispose(unit)
                ptLog(.info, "screen: the phone's voice stopped: \(shared.summary)")
            }
            unit = nil
            if holdsInput {
                holdsInput = false
                MacInput.release()
            }
        }
        shared.clear()
    }
}
#endif
