#if os(macOS)
import AVFoundation
import CoreAudio
import PassthroughCore
import XCTest
@testable import ScreenHost

/// With the real "Passthrough Microphone": it makes it this Mac's input for a few seconds, so only when asked
/// (`PT_TEST_MICROPHONE=1 swift test --filter PhoneVoicePlayerTests`), with no phone being the microphone.
final class PhoneVoicePlayerTests: XCTestCase {
    /// Taking the Mac's input must not end the voice, as it did while an AVAudioEngine played it.
    func testTheVoiceKeepsPlayingOnceTheDeviceIsTheMacsInput() throws {
        guard ProcessInfo.processInfo.environment["PT_TEST_MICROPHONE"] == "1" else { throw XCTSkip("changes this Mac's input for a moment") }
        let device = try XCTUnwrap(VirtualMicrophone.deviceID, "the Passthrough Microphone isn't installed")
        let before = defaultInput()
        let player = PhoneVoicePlayer()
        XCTAssertEqual(player.start(), .on)
        defer { player.stop() }

        // What the device records, by a client of its own (as an app's would be).
        final class Heard: @unchecked Sendable { let lock = NSLock(); var peak: Float = 0 }
        let heard = Heard()
        var proc: AudioDeviceIOProcID?
        XCTAssertEqual(AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, _, _ in
            for buffer in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
                guard let data = buffer.mData else { continue }
                let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / 4)
                let peak = samples.reduce(0) { max($0, abs($1)) }
                heard.lock.withLock { heard.peak = max(heard.peak, peak) }
            }
        }, noErr)
        AudioDeviceStart(device, proc)
        defer { AudioDeviceStop(device, proc); if let proc { AudioDeviceDestroyIOProcID(device, proc) } }

        let rate = ScreenVideoWire.voiceSampleRate
        var phase = 0
        func speak(seconds: Double) {
            for _ in 0..<Int(seconds * 100) {
                var piece = Data()
                for _ in 0..<(rate / 100) {
                    withUnsafeBytes(of: Int16(8000 * sin(2 * .pi * 440 * Double(phase) / Double(rate))).littleEndian) { piece.append(contentsOf: $0) }
                    phase += 1
                }
                player.play(piece)
                usleep(10_000)
            }
        }
        speak(seconds: 1.5)
        XCTAssertEqual(defaultInput(), device)
        // Well past the third of a second it used to last.
        let taken = player.shared.taken
        heard.lock.withLock { heard.peak = 0 }
        speak(seconds: 1.5)
        XCTAssertGreaterThan(player.shared.taken - taken, rate, "the device stopped taking the voice")
        let peak = heard.lock.withLock { heard.peak }
        print("peak heard: \(peak)")
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { XCTAssertGreaterThan(peak, 0.1, "the microphone records silence") }

        player.stop()
        XCTAssertEqual(defaultInput(), before, "the Mac's own input is back")
    }

    private func defaultInput() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return device
    }
}
#endif
