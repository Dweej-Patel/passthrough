#if os(macOS)
import CoreMedia
import Foundation
import PassthroughCore
import ShellHost

/// The Mac's screen to one phone as H.264 (protocol/README.md, "Screen
/// video"). Latency comes from what waits, so nothing does: the phone acks
/// each frame it shows, and while the pacer's window of frames is unacked the
/// newest captured frame waits alone (older ones are dropped before they
/// are encoded, never after). The window fits the round trip, and the
/// bitrate falls when acks start lagging behind it (`StreamPacer`). When the
/// screen goes still, its last frame is sent again a couple of times so the
/// encoder can sharpen it. The pointer isn't in the frames: where it is and
/// what it looks like go separately (`CursorSource`), and the phone draws it.
///
/// The phone's `hello` says what to show, and comes again when that changes:
/// the Mac's own display, or one made in the phone's shape (`DeviceDisplaying`).
/// Each change is a new capture; the old one goes on until the new one is up.
/// It also says how fast (the phone's frame rate) and what matters most when
/// the link can't carry it all (`Quality`, the pacer's `Profile`). While only
/// a sliver of the screen changes (a spinner, streaming text) and the phone
/// sends no input, frames go at `idleFPS`, back to full speed at its first touch.
///
/// Each view joins `ScreenViewers`, so it hears which other devices view the
/// screen, and its phone can take over ("Use Here"): the others are told who
/// and end.
///
/// Acks are the phone's word, so they are not all that paces it: a frame is
/// also only encoded while the stream has taken what was sent before it
/// (`Limits`), and a phone that acks without reading is dropped once what
/// waits for it passes a hard cap for a few seconds. Its input is bounded
/// too: payload caps in `ScreenVideoWire.Reader(from: .phone)`, and text
/// posted at a steady rate (`TypingPacer`).
public final class ScreenVideoStreamer: ScreenVideoSource, @unchecked Sendable {
    /// How often the pointer's place is looked at, and (every `shapeEvery`th time) its shape.
    static let cursorInterval: TimeInterval = 1.0 / 60
    static let shapeEvery = 6
    /// Every this many looks at the pointer (2 s), the Mac's displays are listed again for the phone.
    static let displaysEvery = 120
    /// The sides a display made for the phone may have, in pixels.
    static let maxDeviceSide = 4096
    static let minDeviceSide = 320
    /// A frame where less than this share of the screen changed is a sliver (a spinner).
    static let smallChange = 0.03
    /// Slivers only, and nothing from the phone, for this long: `idleFPS`.
    static let idleAfter: TimeInterval = 1
    static let idleFPS = 15.0

    /// What the streamer lets wait in the stream (handed over, its send not
    /// yet complete): new frames are only encoded under `frames` and
    /// `softBytes`, and over `hardBytes` for `stallTimeout` the phone is
    /// dropped (the shell lines' own cap, `ShellConnection.sendBacklogLimit`).
    struct Limits {
        var frames = StreamPacer.maxWindow
        var softBytes = 4 << 20
        var hardBytes = 8 << 20
        var stallTimeout: TimeInterval = 5
        /// How long after its ⌘C a `copy` waits for the clipboard to change
        /// before answering `nothing`. Kept short: any change in that time is
        /// taken as the ⌘C's.
        var copyTimeout: TimeInterval = 1
        /// How long a phone may say nothing, with frames it hasn't acknowledged,
        /// before its curtain comes down: put away or gone without a word, no one
        /// is watching, and the Mac shouldn't stay black for whoever is at it.
        var curtainSilence: TimeInterval = 20
        /// How long the main display gets to come back after it went away before
        /// whatever is the main one then is shown. A monitor that was off drops
        /// its connection for 2 to 4 s as it wakes, and meanwhile a Mac with its
        /// lid closed has only a stand-in, which goes again when the monitor is back.
        var displayReturn: TimeInterval = 5
        /// How often to look for it.
        var displayPoll: TimeInterval = 0.25
        /// How many times in `lossesWithin` the display may go away before the view ends.
        var losses = 5
        var lossesWithin: TimeInterval = 60
        /// H.264 even for a phone that decodes HEVC (tests of the H.264 path).
        var h264Only = false
    }
    /// How long the screen must be still before the last frame is sharpened.
    static let refineDelay: TimeInterval = 0.25
    static let refinePasses = 2

    private let queue = DispatchQueue(label: "\(PassthroughProtocol.identifier).screen-video", qos: .userInteractive)
    /// Reads the copied text: an app that provides its data lazily is asked
    /// for it then, which mustn't hold up frames and input on `queue`.
    private let clipboardQueue = DispatchQueue(label: "\(PassthroughProtocol.identifier).screen-video.clipboard", qos: .userInitiated)
    private let makeCapture: () -> FrameCapturing
    private let makeInput: (CGRect) -> InputSink
    private let deviceDisplay: DeviceDisplaying?
    /// The Mac's own displays, for the phone to choose from (not a `restricted` view: it gets the main one,
    /// and no list). Nil: only the main one is shown, and one that goes away isn't waited for.
    private let displays: DisplayListing?
    private let cursorSource: CursorSource?
    private let makeVoice: (() -> VoiceSink)?
    private let makeSound: (() -> SoundSource)?
    /// Starts and stops the voice's player, which can take a moment: not on `queue`, where frames wait.
    private let voiceQueue = DispatchQueue(label: "\(PassthroughProtocol.identifier).screen-video.voice", qos: .userInitiated)
    private let limits: Limits
    /// This view in `ScreenViewers`: its phone and that phone's name. Nil in tests that don't need it.
    private let viewer: (phoneID: String, name: String)?
    private let viewerID = UUID()
    /// A screen pass's view (another Mac's): it sees and controls the screen,
    /// and may be its microphone, but never hides the Mac's displays from whoever
    /// is at it, hears the Mac, nor ends the other views (Use Here).
    private let restricted: Bool

    // On `queue`.
    private var stream: (any ByteStream)?
    private var ended: (@Sendable () -> Void)?
    private var reader = ScreenVideoWire.Reader(from: .phone)
    /// Bytes handed to the stream whose send has not completed, and the frames among them.
    private var unsentBytes = 0
    private var unsentFrames = 0
    /// Since when (system uptime) `unsentBytes` has been over `limits.hardBytes`.
    private var overHardLimitSince: TimeInterval?
    private var typing = TypingPacer(now: ProcessInfo.processInfo.systemUptime)
    private var typingScheduled = false
    /// A `copy`'s ⌘C is out, and its answer not yet sent.
    private var copying = false
    private var stopped = false
    /// The capture showing now, and what it shows.
    private var capture: FrameCapturing?
    /// The capture showing before, which ended by itself while a new one starts:
    /// kept, so the new one takes the curtain over from it, then it's stopped.
    private var retiring: FrameCapturing?
    /// The main display went away and is waited for (`awaitDisplay`); bumped to end a wait.
    private var awaitingDisplay = false
    private var displayWait = 0
    /// The displays any of which ends the wait.
    private var awaited: Set<UInt32> = []
    /// The main display that was waited for in vain: what shows since is a stand-in, or its replacement.
    private var missingDisplay: UInt32 = 0
    /// When it went away lately (system uptime).
    private var lostAt: [TimeInterval] = []
    /// A capture that ended by itself before it was up, and why.
    private var endedEarly: (generation: Int, error: Error?)?
    private var fit = ScreenVideoWire.Fit.mac
    /// Where the captured display is, in global coordinates (points).
    private var displayRect: CGRect?
    /// Bumped by every new capture: frames and endings of the ones before are ignored.
    private var captureGeneration = 0
    /// The generation of `capture`, which goes on showing while a newer one starts.
    private var shownGeneration = 0
    /// The newest frame of a capture still starting, encoded once it's up.
    private var startingFrame: CVPixelBuffer?
    /// What a capture is: a change in any of it is a new one.
    private struct CaptureKey: Equatable {
        var fit: ScreenVideoWire.Fit
        /// `mac`: the phone's longer side, both. `device`: the stream's size.
        var width: Int
        var height: Int
        var fps: Int
        var scale: Double
        var space: Int
        /// `mac`: which of the Mac's displays; 0 is the main one.
        var display: UInt32 = 0
    }
    /// What the phone last asked to see (`hello`), and what was last started for it.
    private var wanted: ScreenVideoWire.Hello?
    private var applied: CaptureKey?
    /// The share of the full size to capture at: less while the link is slow (`StreamPacer.scale`).
    private var captureScale = 1.0
    /// The full-size stream's pixels (the capture's, before `captureScale`), for the top bitrate.
    private var fullPixels: Double?
    /// What `applyWanted` would start now.
    private var target: CaptureKey? {
        guard let wanted else { return nil }
        guard wanted.fit == .device else {
            let side = wanted.width > 0 ? max(wanted.width, wanted.height) : 4096
            return CaptureKey(fit: .mac, width: side, height: side, fps: wanted.fps, scale: captureScale, space: 100, display: wanted.display)
        }
        return CaptureKey(fit: .device, width: wanted.width, height: wanted.height, fps: wanted.fps, scale: captureScale, space: wanted.space)
    }
    /// The idle slow-down: since when every frame has been a sliver, when the phone last
    /// sent input, when a frame was last encoded (system uptime).
    private var slivers: TimeInterval?
    private var inputAt: TimeInterval = 0
    private var encodedAt: TimeInterval = 0
    private var idlePumpScheduled = false
    /// The other devices viewing, as last sent.
    private var othersSent: [String]?
    /// A capture is starting (`applyWanted`); another change waits for it.
    private var starting = false
    /// Display changes and new captures, one after another.
    private var displayWork: Task<Void, Never>?
    private var cursorTimer: DispatchSourceTimer?
    private var cursorTicks = 0
    private var lastCursor: (x: UInt16, y: UInt16, visible: Bool)?
    private var lastShape: CursorImage?
    private var shapePending = false
    /// The Mac's displays and the one showing, as last sent; the one the capture showing now is of (0: none of them,
    /// or the main one not yet known); whether that capture is of one the phone chose (`CaptureSource.own`).
    private var displaysSent: (list: [ScreenVideoWire.Display], showing: UInt32, pick: UInt32)?
    private var shownDisplay: UInt32 = 0
    private var shownChosen = false
    private var displaysPending = false
    /// The number of the phone's last choice of display (its hello's `pick`), told back with the
    /// list so it can tell which of its requests the list answers.
    private var askedPick: UInt32 = 0
    /// The phone's choice (`Hello.pick`) the capture last started was for: a failure of it is told
    /// apart from a newer choice of the same display, which is tried again rather than given up.
    private var appliedPick: UInt32 = 0
    /// A `curtain` that came before capture was up.
    private var wantsCurtain: Bool?
    /// What the phone last asked of the curtain, whatever became of it (`curtainUp`).
    private var askedCurtain = false
    /// The Mac's displays are hidden for this phone (the Mac's last answer).
    private var curtainUp = false
    private var watchingSilence = false
    /// When the phone last sent anything (system uptime).
    private var heardAt = ProcessInfo.processInfo.systemUptime
    private var encoder: VideoEncoder?
    private var encoderSettings: (width: Int, height: Int, bitRate: Int, fps: Int)?
    /// What the phone decodes (its `hello`): HEVC when it can, H.264 otherwise.
    private var phoneCodecs: ScreenVideoWire.Codecs = .h264
    /// Encodes in a row that came back empty; the encoder is made again once, then the stream ends.
    private var failures = 0
    private var remadeEncoder = false
    private var keyframeRetryScheduled = false
    private var input: InputSink?
    /// Where the phone's voice goes while it is this Mac's microphone, and whether it's on (`start` said so).
    private var voice: VoiceSink?
    private var voiceOn = false
    /// Bumped by every `microphone`: a start that finishes after a later one is ignored.
    private var voiceAsked = 0
    /// The Mac's sound for the phone, while it wants it; `soundOn` once it started.
    private var sound: SoundSource?
    private var soundOn = false
    /// Bumped by every `sound`, as `voiceAsked`.
    private var soundAsked = 0
    /// Times in a row the sound ended by itself and was started again.
    private var soundRestarts = 0
    /// The sound ended with the display: started again once a display is captured again.
    private var soundAwaitsDisplay = false
    private var waiting: CVPixelBuffer?
    private var last: CVPixelBuffer?
    private var encoding = false
    private var sent: UInt32 = 0
    private var acked: UInt32 = 0
    private var pacer = StreamPacer(maxBitRate: 2_000_000)
    private var needsKeyframe = true
    private var refinesLeft = 0
    /// Bumped by every captured frame, so a pending sharpen of an older one is dropped.
    private var captureCount = 0
    private let clock = CMClockGetHostTimeClock()

    /// The main display or one made for the phone, with input injected as the Mac's own events.
    /// `phoneID` and `name` (the paired phone's): who this view is to the other views.
    /// `restricted` for a screen pass's view.
    public convenience init(phoneID: String, name: String, restricted: Bool = false) {
        _ = TypingKeys.shared   // the keyboard layout read while the stream starts, before the phone types
        let device = DeviceDisplay()
        self.init(capture: { ScreenCapturer() }, input: { InputInjector(display: $0) }, display: device,
                  displays: MacDisplays(device: device), cursor: SystemCursor(),
                  voice: { PhoneVoicePlayer() }, sound: { MacSoundCapture() }, viewer: (phoneID, name), restricted: restricted)
    }

    /// A new capture for each change of what's shown. `limits` are smaller in tests.
    init(capture: @escaping () -> FrameCapturing, input: @escaping (CGRect) -> InputSink, display: DeviceDisplaying? = nil,
         displays: DisplayListing? = nil, cursor: CursorSource? = nil, voice: (() -> VoiceSink)? = nil, sound: (() -> SoundSource)? = nil,
         viewer: (phoneID: String, name: String)? = nil,
         limits: Limits = Limits(), restricted: Bool = false) {
        self.restricted = restricted
        self.makeCapture = capture
        self.makeInput = input
        self.deviceDisplay = display
        self.displays = displays
        self.cursorSource = cursor
        self.makeVoice = voice
        self.makeSound = sound
        self.viewer = viewer
        self.limits = limits
    }

    private var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func start(stream: any ByteStream, initialBytes: Data, ended: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            guard !stopped else { return }
            self.stream = stream
            self.ended = ended
            if let viewer {
                ScreenViewers.shared.join(viewerID, .init(phoneID: viewer.phoneID, name: viewer.name, others: { [weak self] names in
                    self?.queue.async { self?.sendOthers(names) }
                }, movedAway: { [weak self] name in
                    self?.queue.async { self?.moveAway(to: name) }
                }))
            }
            received(initialBytes)
            receive()
            // A phone that never says hello still gets a picture.
            queue.asyncAfter(deadline: .now() + 1) { [self] in
                if !stopped, wanted == nil { show(ScreenVideoWire.Hello(width: 0, height: 0)) }
            }
        }
    }

    public func stop() {
        queue.async { [self] in shutDown() }
    }

    // MARK: Phone → Mac

    private func receive() {
        stream?.receive(maximumLength: 65536) { [weak self] data, complete, error in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                if let data, !data.isEmpty { self.received(data) }
                if complete || error != nil { return self.finish() }
                if !self.stopped { self.receive() }
            }
        }
    }

    private func received(_ data: Data) {
        guard !data.isEmpty else { return }
        heardAt = ProcessInfo.processInfo.systemUptime
        let messages: [ScreenVideoWire.Message]
        do {
            messages = try reader.append(data)
        } catch {
            ptLog(.warning, "screen: a phone sent a malformed screen message; disconnected")
            return finish()
        }
        for message in messages {
            guard !stopped else { return }
            handle(message)
        }
    }

    private func handle(_ message: ScreenVideoWire.Message) {
        switch message {
        case let .hello(hello):
            show(hello)
        case let .ack(number):
            guard number <= sent, number > acked else { return }
            acked = number
            if pacer.acked(number, at: uptime) { encoder?.setBitRate(pacer.bitRate) }
            if let scale = pacer.rescale(at: uptime) { rescale(to: scale) }
            pump()
        case .keyframeRequest:
            needsKeyframe = true
            if waiting == nil { waiting = last }
            pump()
        case let .pointer(x, y, buttons): heardInput(); input?.pointer(x: x, y: y, buttons: buttons)
        case let .scroll(dx, dy): heardInput(); scroll(dx: dx, dy: dy)
        case let .key(keysym, modifiers): heardInput(); type(.key(keysym: keysym, modifiers: modifiers))
        case let .text(text): heardInput(); type(.text(text))
        case let .clipboard(text): type(.clipboard(text))
        case .copy: heardInput(); copySelection()
        case .useHere: if !restricted { useHere() }
        case let .gesture(gesture, phase, value): heardInput(); input?.gesture(gesture, phase: phase, value: value)
        case let .curtain(hidden):
            // Refused, and said so: the displays stay as they are.
            if restricted { write(ScreenVideoWire.encode(.curtained(false)), frame: false) } else {
                askedCurtain = hidden
                setCurtain(hidden)
            }
        // A screen pass's view may be this Mac's microphone too (another Mac's, for dictation there): what it could
        // say into an app, it can already type into any app.
        case let .microphone(on): setMicrophone(on)
        case let .voice(samples): if voiceOn { voice?.play(samples) }
        case let .function(down): heardInput(); input?.function(down)
        // A screen pass's view sees the screen; it doesn't hear the Mac.
        case let .sound(on):
            if restricted { write(ScreenVideoWire.encode(.soundState(on ? .failed : .off)), frame: false) } else { setSound(on) }
        case .format, .frame, .copied, .curtained, .fitted, .cursor, .cursorShape, .viewers, .movedAway, .microphoneState,
             .soundState, .soundPacket, .displays:
            break
        }
    }

    /// The phone is this Mac's microphone from now (its voice played to the "Passthrough
    /// Microphone" device), or no longer; it's told which, and sends voice only once it's `on`.
    private func setMicrophone(_ on: Bool) {
        voiceAsked += 1
        let asked = voiceAsked
        guard on, let makeVoice else {
            stopVoice()
            return write(ScreenVideoWire.encode(.microphoneState(on ? .failed : .off)), frame: false)
        }
        let sink = voice ?? makeVoice()
        voice = sink
        voiceQueue.async { [weak self] in
            let state = sink.start()
            guard let self else { return sink.stop() }
            self.queue.async {
                // Stopped, or asked for something else, while it started.
                guard !self.stopped, asked == self.voiceAsked else { return }
                self.voiceOn = state == .on
                if state == .on {
                    ptLog(.info, "screen: \(self.viewer?.name ?? "a phone") is this Mac's microphone")
                } else {
                    self.stopVoice()
                }
                self.write(ScreenVideoWire.encode(.microphoneState(state)), frame: false)
            }
        }
    }

    /// The phone wants what the Mac plays from now, or no longer; it's told whether it gets it.
    private func setSound(_ on: Bool) {
        soundRestarts = 0
        soundAwaitsDisplay = false
        guard on, makeSound != nil else {
            soundAsked += 1
            stopSound()
            return write(ScreenVideoWire.encode(.soundState(on ? .failed : .off)), frame: false)
        }
        // Asked again while it's on, or still starting (its answer is on its way): nothing changes.
        guard sound == nil else {
            if soundOn { write(ScreenVideoWire.encode(.soundState(.on)), frame: false) }
            return
        }
        soundAsked += 1
        startSound()
    }

    /// `again`: after the capture ended by itself; the phone, which still thinks it's on, is told only if it can't be.
    private func startSound(again: Bool = false) {
        guard let source = makeSound?() else { return }
        let asked = soundAsked
        sound = source
        soundOn = false
        Task { [weak self] in
            let started = await source.start(packet: { [weak self] packet in
                self?.queue.async { self?.send(sound: packet, from: source) }
            }, stopped: { [weak self] in
                self?.queue.async { self?.soundStopped(source) }
            })
            guard let self else { return source.stop() }
            self.queue.async {
                // Stopped, or asked for something else, while it started.
                guard !self.stopped, asked == self.soundAsked, self.sound === source else {
                    if self.sound === source { self.sound = nil }
                    return source.stop()
                }
                if started {
                    self.soundOn = true
                    ptLog(.info, "screen: \(self.viewer?.name ?? "a phone") hears this Mac's sound")
                } else {
                    self.sound = nil
                    // No display to hang it on yet: tried again with the picture, and the phone hears nothing of it.
                    if again, self.capture == nil { self.soundAwaitsDisplay = true; return }
                }
                if !started || !again { self.write(ScreenVideoWire.encode(.soundState(started ? .on : .failed)), frame: false) }
            }
        }
    }

    /// Sound is for now or never: with the stream behind (frames waiting to go out), it's left out.
    private func send(sound packet: Data, from source: SoundSource) {
        guard !stopped, soundOn, sound === source, unsentBytes < limits.softBytes / 4 else { return }
        soundRestarts = 0
        write(ScreenVideoWire.encode(.soundPacket(packet)), frame: false)
    }

    /// The capture ended by itself (the display it hung on went away): started again, a few times.
    private func soundStopped(_ source: SoundSource) {
        guard !stopped, sound === source else { return }
        sound = nil
        soundOn = false
        soundRestarts += 1
        guard soundRestarts <= 3 else {
            ptLog(.warning, "screen: the Mac's sound stopped")
            return write(ScreenVideoWire.encode(.soundState(.failed)), frame: false)
        }
        let asked = soundAsked
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.stopped, asked == self.soundAsked, self.sound == nil else { return }
            guard self.capture != nil else { self.soundAwaitsDisplay = true; return }
            self.startSound(again: true)
        }
    }

    private func stopSound() {
        soundOn = false
        sound?.stop()
        sound = nil
    }

    private func stopVoice() {
        voiceOn = false
        guard let sink = voice else { return }
        voice = nil
        voiceQueue.async { sink.stop() }
    }

    /// Hides the Mac's displays from whoever is at the Mac (or shows them again), and
    /// tells the phone what they are now. Before capture is up there is nothing
    /// to leave the curtain out of: it waits for `captureReady`.
    private func setCurtain(_ hidden: Bool) {
        guard input != nil, let capture else { wantsCurtain = hidden; return }
        wantsCurtain = nil
        capture.setCurtain(hidden) { [weak self] nowHidden in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                if hidden != nowHidden { ptLog(.warning, "screen: couldn't hide the display for a phone") }
                self.curtainUp = nowHidden
                if nowHidden { self.watchSilence() }
                self.write(ScreenVideoWire.encode(.curtained(nowHidden)), frame: false)
            }
        }
    }

    /// While the curtain is up for this phone: down again once the phone has
    /// gone quiet with frames out (`limits.curtainSilence`). A still screen sends
    /// none, so it waits for the screen to change.
    private func watchSilence() {
        guard !watchingSilence else { return }
        watchingSilence = true
        queue.asyncAfter(deadline: .now() + min(5, limits.curtainSilence / 2)) { [weak self] in
            guard let self else { return }
            self.watchingSilence = false
            guard !self.stopped, self.curtainUp else { return }
            if self.sent != self.acked, ProcessInfo.processInfo.systemUptime - self.heardAt > self.limits.curtainSilence {
                ptLog(.info, "screen: the phone viewing the screen went quiet; its display shows again")
                self.curtainUp = false
                self.askedCurtain = false
                self.setCurtain(false)
            } else {
                self.watchSilence()
            }
        }
    }

    /// ⌘C, then what it copied. The ⌘C waits for text still being typed, the
    /// clipboard's change count is read just before it, and only a change in
    /// the `copyTimeout` after it counts; one from another device (Universal
    /// Clipboard) or a phone's paste doesn't. Every `copy` is answered once
    /// (one sent while another is unanswered gets `nothing` at once), so
    /// the phone's count of them stays right.
    private func copySelection() {
        guard !copying, input != nil else { return send(copied: .nothing) }
        copying = true
        postCopyWhenTyped()
    }

    private func postCopyWhenTyped() {
        guard !stopped, let input else { return }
        guard typing.isEmpty else {
            queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.postCopyWhenTyped() }
            return
        }
        let before = input.clipboardChangeCount
        input.key(keysym: 0x63, modifiers: ScreenVideoWire.Modifiers.command.rawValue)   // ⌘C
        awaitCopy(since: before, until: ProcessInfo.processInfo.systemUptime + limits.copyTimeout)
    }

    private func awaitCopy(since before: Int, until deadline: TimeInterval) {
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !self.stopped, let input = self.input else { return }
            guard input.clipboardChangeCount != before else {
                if ProcessInfo.processInfo.systemUptime < deadline { self.awaitCopy(since: before, until: deadline) } else { self.finishCopy(.nothing) }
                return
            }
            self.clipboardQueue.async {
                let result = Self.copyResult(input.clipboardContents())
                self.queue.async { self.finishCopy(result) }
            }
        }
    }

    private func finishCopy(_ result: ScreenVideoWire.CopyResult) {
        copying = false
        send(copied: result)
    }

    private func send(copied result: ScreenVideoWire.CopyResult) {
        guard !stopped else { return }
        write(ScreenVideoWire.encode(.copied(result)), frame: false)
    }

    /// What a changed clipboard answers a `copy` with.
    static func copyResult(_ contents: ClipboardContents) -> ScreenVideoWire.CopyResult {
        switch contents {
        case .elsewhere: return .nothing
        case .notText: return .notText
        case let .text(text):
            if text.isEmpty { return .nothing }
            return text.utf8.count <= ScreenVideoWire.maxClipboardPayload ? .text(text) : .tooLong
        }
    }

    /// Text, keys and clipboards go through the pacer, so each stays behind what came before it.
    private func type(_ item: TypingPacer.Item) {
        guard input != nil else { return }
        // The paste of a clipboard that was dropped would paste whatever the Mac's clipboard held before.
        if clipboardDropped, case let .key(keysym, modifiers) = item {
            clipboardDropped = false
            if keysym == 0x76, modifiers == ScreenVideoWire.Modifiers.command.rawValue { return }
        }
        if !typing.push(item) {
            ptLog(.warning, "screen: a phone sent text faster than it can be typed; dropped some")
            if case .clipboard = item { clipboardDropped = true }
        }
        typeWaiting()
    }
    /// The last clipboard a phone sent didn't fit the queue: the ⌘V that follows it is dropped too.
    private var clipboardDropped = false

    private func typeWaiting() {
        guard !stopped, let input else { return }
        for item in typing.take(now: ProcessInfo.processInfo.systemUptime) {
            switch item {
            case let .text(text): input.text(text)
            case let .key(keysym, modifiers): input.key(keysym: keysym, modifiers: modifiers)
            case let .clipboard(text): input.clipboard(text)
            }
        }
        guard !typingScheduled, let delay = typing.nextDelay else { return }
        typingScheduled = true
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.typingScheduled = false
            self.typeWaiting()
        }
    }

    // MARK: Capture and encoding

    /// The phone wants to see this (`hello`): started now, or once the capture starting now is up.
    private func show(_ hello: ScreenVideoWire.Hello) {
        var hello = hello
        // A display the encoder couldn't take, or too small to use: the Mac's own.
        if hello.fit == .device, max(hello.width, hello.height) > Self.maxDeviceSide || min(hello.width, hello.height) < Self.minDeviceSide {
            ptLog(.warning, "screen: a phone asked for a \(hello.width)×\(hello.height) display; showing the Mac's own")
            hello.fit = .mac
        }
        askedPick = hello.pick
        // Without a list to choose from (a screen pass's view): the main display.
        if displays == nil || restricted { hello.display = 0 }
        phoneCodecs = hello.codecs
        if wanted.map({ $0.quality != hello.quality || $0.fps != hello.fps }) ?? true {
            pacer.setProfile(.of(hello.quality), fps: hello.fps)
            captureScale = pacer.scale
        }
        wanted = hello
        updateMaxBitRate()
        // The main display is what's waited for: shown as asked once it's back.
        if awaitingDisplay, hello.fit == .mac, hello.display == 0 || awaited.contains(hello.display) { return }
        if !starting { applyWanted() }
    }

    /// Starts a capture of what the phone last asked for, unless that's showing
    /// already: on a display made in its shape (`device`; the Mac's own if that
    /// can't be made), or the main display fitted inside its size (`mac`).
    private func applyWanted() {
        guard !stopped, let key = target else { return }
        if let applied, applied == key { return }
        applied = key
        appliedPick = wanted?.pick ?? 0
        starting = true
        awaitingDisplay = false
        displayWait += 1
        captureGeneration += 1
        let generation = captureGeneration
        // The capture showing goes on being encoded until the new one is up.
        startingFrame = nil
        let device = deviceDisplay, displays = self.displays, queue = self.queue, capture = makeCapture()
        let before = displayWork
        displayWork = Task { [weak self] in
            await before?.value
            var fit = key.fit
            var source = CaptureSource.main(maxSide: max(key.width, key.height), scale: key.scale)
            // Which of the Mac's displays this shows: the main one, unless the phone chose another
            // that is there (`chosen`). 0 while the main one isn't known (`sendDisplays` looks again).
            var shown: UInt32 = 0
            var chosen = false
            if fit == .device, let device {
                do {
                    let display = Self.displaySize(key)
                    let id = try await device.show(width: display.width, height: display.height, fps: key.fps)
                    // The stream is the phone's size (smaller on a slow link), whatever the display's.
                    source = .display(id, width: Int(Double(key.width) * key.scale) & ~1, height: Int(Double(key.height) * key.scale) & ~1)
                } catch {
                    ptLog(.warning, "screen: couldn't make a display for the phone (\(error)); showing the Mac's own")
                    fit = .mac
                }
            } else {
                fit = .mac
                await device?.close()
            }
            if fit == .mac, let displays {
                // After the phone's display is closed, so the Mac's own are themselves again (those
                // still mirroring it while it goes are listed: `MacDisplays`).
                let list = await displays.list()
                if key.fit == .mac, key.display != 0, list.contains(where: { $0.id == key.display && !$0.main }) {
                    source = .own(key.display, maxSide: max(key.width, key.height), scale: key.scale)
                    shown = key.display
                    chosen = true
                } else {
                    if key.fit == .mac, key.display != 0, !list.contains(where: { $0.id == key.display }) {
                        ptLog(.warning, "screen: a phone asked for a display that isn't there; showing the main one")
                    }
                    shown = list.first(where: \.main)?.id ?? 0
                }
            }
            // A display the phone asked for that this doesn't show (not there, or the main one).
            let fellBackFrom = key.fit == .mac && !chosen ? key.display : 0
            do {
                let info = try await capture.start(source, fps: key.fps, queue: queue, frame: { [weak self] buffer, changed in
                    self?.captured(buffer, changed: changed, generation: generation)
                }, stopped: { [weak self] error in
                    queue.async { self?.captureStopped(generation: generation, error: error) }
                })
                queue.async { [weak self] in
                    // Gone meanwhile: nobody else will stop what just started.
                    guard let self else { return capture.stop() }
                    self.captureReady(capture, generation: generation, fit: fit, scale: key.scale, fps: key.fps,
                                      width: info.width, height: info.height, display: info.display, shown: shown, chosen: chosen,
                                      fellBackFrom: fellBackFrom)
                }
            } catch {
                queue.async { [weak self] in
                    guard let self else { return }
                    self.captureFailed(generation: generation, fit: fit, chosen: chosen, error: error)
                }
            }
        }
    }

    /// A capture ended by itself: the one showing, unless a newer one is about to take over.
    private func captureStopped(generation: Int, error: Error?) {
        // It ended before `captureReady` heard it was up: dealt with there.
        if !stopped, starting, generation == captureGeneration { endedEarly = (generation, error) }
        guard !stopped, generation == shownGeneration, capture != nil else { return }
        ptLog(.warning, "screen: capture stopped: \(error.map { String(describing: $0) } ?? "no reason")")
        // The display it showed went away for the one starting (the phone's made, or removed).
        if starting {
            retiring = capture
            capture = nil
            return
        }
        // A display the phone chose (not the main one) was unplugged, or turned off: the main one,
        // as if it had asked.
        if fit == .mac, shownChosen, wanted?.display == shownDisplay {
            ptLog(.info, "screen: the display a phone was viewing is gone; showing the main one")
            retiring = capture
            capture = nil
            wanted?.display = 0
            applied = nil
            return applyWanted()
        }
        // The main display went away: a monitor waking up does that and comes back. The view stays,
        // on its last frame, rather than the phone having to connect again. Any other end (someone
        // at the Mac stopped the sharing, say) ends the view.
        if fit == .mac, ScreenCapturer.displayWentAway(error) { return displayLost() }
        finish()
    }

    /// The main display went away: shown again once it's back.
    private func displayLost() {
        let now = uptime
        lostAt = lostAt.filter { now - $0 < limits.lossesWithin } + [now]
        guard lostAt.count <= limits.losses else {
            ptLog(.warning, "screen: the display keeps going away; ended")
            return finish()
        }
        ptLog(.info, "screen: the display went away; waiting for it")
        // Kept until the next capture is up: it holds the curtain, and the Mac awake.
        // (Already so when the next one failed to start.)
        if let capture { retiring = capture }
        capture = nil
        // The curtain may fall with the last display, or have fallen already: asked for again on the next one.
        if askedCurtain, wantsCurtain == nil { wantsCurtain = true }
        applied = nil
        awaitingDisplay = true
        displayWait += 1
        // What went may be only the stand-in for a display that stayed away longer: that one ends the wait too.
        awaited = Set([shownDisplay, missingDisplay]).subtracting([0])
        if missingDisplay == 0 { missingDisplay = shownDisplay }
        awaitDisplay(wait: displayWait, until: now + limits.displayReturn)
    }

    /// Starts the capture again once one of `awaited` is the main display again, or at `deadline` whatever is.
    private func awaitDisplay(wait: Int, until deadline: TimeInterval) {
        guard let displays, !awaited.isEmpty else { return applyWanted() }
        let awaited = self.awaited
        DispatchQueue.main.async { [weak self] in
            let back = MainActor.assumeIsolated { displays.list() }.contains { $0.main && awaited.contains($0.id) }
            self?.queue.async {
                // Meanwhile the phone asked for something else, which started a capture itself.
                guard let self, !self.stopped, self.awaitingDisplay, wait == self.displayWait else { return }
                if back || self.uptime >= deadline { return self.applyWanted() }
                self.queue.asyncAfter(deadline: .now() + self.limits.displayPoll) { [weak self] in
                    guard let self, !self.stopped, self.awaitingDisplay, wait == self.displayWait else { return }
                    self.awaitDisplay(wait: wait, until: deadline)
                }
            }
        }
    }

    private func captureFailed(generation: Int, fit: ScreenVideoWire.Fit, chosen: Bool, error: Error) {
        guard !stopped, generation == captureGeneration else { return }
        starting = false
        // The phone's display was made but can't be captured: the Mac's own, then.
        if fit == .device, wanted != nil {
            ptLog(.warning, "screen: can't capture the phone's display: \(error); showing the Mac's own")
            wanted?.fit = .mac
            applied = nil
            return applyWanted()
        }
        // The display the phone chose can't be captured (it went as this started): the main one.
        if fit == .mac, chosen, let display = applied?.display, wanted?.display == display {
            // The phone chose it again while this started: tried once more, for that choice.
            if wanted?.pick != appliedPick {
                applied = nil
                return applyWanted()
            }
            ptLog(.warning, "screen: can't capture the display a phone chose: \(error); showing the main one")
            wanted?.display = 0
            applied = nil
            return applyWanted()
        }
        // A capture already showing goes on (the phone asked for a change that didn't work).
        if capture != nil {
            ptLog(.warning, "screen: couldn't change the capture: \(error)")
            return applyWanted()
        }
        // The main display went away again as its capture started: waited for, as when it goes later.
        if fit == .mac, input != nil, ScreenCapturer.displayWentAway(error) { return displayLost() }
        ptLog(.error, "screen: can't capture the screen: \(error)")
        finish()
    }

    private func captureReady(_ new: FrameCapturing, generation: Int, fit: ScreenVideoWire.Fit, scale: Double, fps: Int,
                              width: Int, height: Int, display: CGRect, shown: UInt32 = 0, chosen: Bool = false,
                              fellBackFrom: UInt32 = 0) {
        guard !stopped, generation == captureGeneration else { return new.stop() }
        starting = false
        let old = capture ?? retiring
        retiring = nil
        capture = new
        shownGeneration = generation
        self.fit = fit
        shownDisplay = fit == .mac ? shown : 0
        shownChosen = fit == .mac && chosen
        if shownDisplay == missingDisplay || shownChosen { missingDisplay = 0 }
        // The display asked for isn't shown (it isn't there, or is the main one): the main one is
        // what's wanted now, so the phone asking for that next doesn't start this capture again.
        // Unless the phone chose it again while this started: that choice is tried next.
        if fellBackFrom != 0 {
            if wanted?.display == fellBackFrom, wanted?.pick == appliedPick { wanted?.display = 0 }
            applied?.display = 0
        }
        displayRect = display
        if let viewer { ScreenStreamDisplays.set(display, for: viewer.phoneID, by: self) }
        fullPixels = Double(width * height) / (scale * scale)
        updateMaxBitRate()
        let bitRate = pacer.bitRate
        if encoderSettings.map({ $0.width != width || $0.height != height || $0.fps != fps }) ?? true {
            let settings = (width: width, height: height, bitRate: bitRate, fps: fps)
            encoderSettings = settings
            encoder?.invalidate()
            encoder = makeEncoder(width: settings.width, height: settings.height, bitRate: settings.bitRate, fps: fps)
            guard encoder != nil else {
                ptLog(.error, "screen: no video encoder")
                old?.stop()
                return finish()
            }
            remadeEncoder = false
            failures = 0
        }
        needsKeyframe = true
        if let input = input as? InputInjector { input.display = display } else { input = makeInput(display) }
        ptLog(.info, "screen: streaming \(width)×\(height) at up to \(fps) fps, \(encoder?.codec == .hevc ? "HEVC" : "H.264")\(fit == .device ? ", on a display made for the phone" : "")")
        // The pointer again, in this stream's terms.
        lastCursor = nil
        lastShape = nil
        write(ScreenVideoWire.encode(.fitted(fit)), frame: false)
        listDisplays()
        // The curtain stays up across the change: this capture wants it before the old one leaves it.
        if let old {
            if curtainUp, wantsCurtain != false {
                new.setCurtain(true) { [weak self] nowHidden in
                    guard let self else { return old.stop() }
                    self.queue.async {
                        old.stop()
                        guard !self.stopped, !nowHidden, self.curtainUp else { return }
                        ptLog(.warning, "screen: couldn't keep the display hidden for a phone")
                        self.curtainUp = false
                        self.write(ScreenVideoWire.encode(.curtained(false)), frame: false)
                    }
                }
            } else {
                old.stop()
            }
        }
        // Asked for while there was no capture to leave it out of.
        if let hidden = wantsCurtain { setCurtain(hidden) }
        if soundAwaitsDisplay {
            soundAwaitsDisplay = false
            if sound == nil { startSound(again: true) }
        }
        // Frames of the capture before may be another size: none of them is encoded from now.
        waiting = startingFrame
        last = nil
        startingFrame = nil
        startCursor()
        pump()
        // The phone asked for something else meanwhile.
        if let target, let applied, target != applied { applyWanted() }
        if let early = endedEarly {
            endedEarly = nil
            if early.generation == generation { captureStopped(generation: generation, error: early.error) }
        }
    }

    /// On `queue` (capture delivers there).
    private func captured(_ buffer: CVPixelBuffer, changed: Double, generation: Int) {
        guard !stopped else { return }
        if generation == captureGeneration {
            // Before it's up the encoder is the old capture's, maybe another size: kept for then.
            if starting { startingFrame = buffer; return }
        } else if !(starting && generation == shownGeneration) {
            return
        }
        if changed < Self.smallChange { slivers = slivers ?? uptime } else { slivers = nil }
        captureCount += 1
        waiting = buffer
        refinesLeft = Self.refinePasses
        pump()
    }

    /// Encodes the waiting frame if the phone has room for it, and the stream has taken what was sent before.
    private func pump() {
        guard !stopped, !encoding, let encoder, let buffer = waiting, sent &- acked < UInt32(pacer.window),
              unsentFrames < limits.frames, unsentBytes < limits.softBytes else { return }
        // Only a spinner moving, and no one touching: slower, until the next input or a real change.
        let now = uptime
        if let slivers, now - slivers >= Self.idleAfter, now - inputAt >= Self.idleAfter, !needsKeyframe,
           now - encodedAt < 1 / Self.idleFPS {
            guard !idlePumpScheduled else { return }
            idlePumpScheduled = true
            queue.asyncAfter(deadline: .now() + (encodedAt + 1 / Self.idleFPS - now)) { [weak self] in
                self?.idlePumpScheduled = false
                self?.pump()
            }
            return
        }
        encodedAt = now
        waiting = nil
        last = buffer
        encoding = true
        let keyframe = needsKeyframe
        let count = captureCount
        encoder.encode(buffer, at: CMClockGetTime(clock), keyframe: keyframe) { [weak self] outcome in
            guard let self else { return }
            self.queue.async {
                self.encoding = false
                guard !self.stopped else { return }
                // The capture changed size meanwhile: this frame is the old encoder's.
                guard self.encoder === encoder else { return self.pump() }
                switch outcome {
                case let .encoded(encoded):
                    self.failures = 0
                    self.send(encoded)
                case .dropped:
                    self.encodeDropped()
                case .failed:
                    self.encodeFailed()
                }
                self.scheduleRefine(after: count)
                self.pump()
            }
        }
    }

    /// The encoder skipped the frame on purpose. A keyframe the phone waits for is
    /// tried again a moment later (not at once: it may skip that one too).
    private func encodeDropped() {
        guard needsKeyframe, !keyframeRetryScheduled else { return }
        keyframeRetryScheduled = true
        queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !self.stopped else { return }
            self.keyframeRetryScheduled = false
            if self.needsKeyframe, self.waiting == nil { self.waiting = self.last }
            self.pump()
        }
    }

    /// An encode failed with an error: the encoder may have died (it can after sleep). A keyframe the phone
    /// waits for is tried again; a few failures in a row get the encoder made again, once.
    private func encodeFailed() {
        failures += 1
        if needsKeyframe, waiting == nil { waiting = last }
        guard failures >= 3 else { return }
        guard !remadeEncoder, let settings = encoderSettings,
              let fresh = makeEncoder(width: settings.width, height: settings.height, bitRate: pacer.bitRate, fps: settings.fps) else {
            ptLog(.error, "screen: the video encoder stopped working")
            return finish()
        }
        ptLog(.warning, "screen: the video encoder stopped working; made a new one")
        remadeEncoder = true
        failures = 0
        encoder?.invalidate()
        encoder = fresh
        needsKeyframe = true
        if waiting == nil { waiting = last }
    }

    /// The link is too slow for this size, or fast enough for a bigger one: captured at `scale` of the full size.
    private func rescale(to scale: Double) {
        guard scale != captureScale else { return }
        ptLog(.info, "screen: \(scale < captureScale ? "smaller" : "bigger") picture for the link: \(Int(scale * 100))% (\(pacer.bitRate / 1000) kb/s)")
        captureScale = scale
        if !starting, !awaitingDisplay { applyWanted() }
    }

    /// HEVC if the phone decodes it and the Mac's hardware encodes it, else H.264; nil if neither.
    private func makeEncoder(width: Int, height: Int, bitRate: Int, fps: Int) -> VideoEncoder? {
        if phoneCodecs.contains(.hevc), !limits.h264Only,
           let hevc = try? VideoEncoder(codec: .hevc, width: width, height: height, bitRate: bitRate, fps: fps) {
            return hevc
        }
        return try? VideoEncoder(codec: .h264, width: width, height: height, bitRate: bitRate, fps: fps)
    }

    /// The display made for the phone: the stream's size times its `space`, within the encoder's limits.
    private static func displaySize(_ key: CaptureKey) -> (width: Int, height: Int) {
        var factor = Double(key.space) / 100
        factor = min(factor, Double(maxDeviceSide) / Double(max(key.width, key.height)))
        return (Int(Double(key.width) * factor) & ~1, Int(Double(key.height) * factor) & ~1)
    }

    /// The top bitrate for the full-size stream: about 4 bits per pixel each second
    /// (1728×1117 gets ~7.7 Mb/s), half again for more than 60 frames a second.
    private func updateMaxBitRate() {
        guard let fullPixels, let wanted else { return }
        let frames = wanted.fps > 60 && wanted.quality != .sharp ? 1.5 : 1
        let cap = wanted.quality == .sharp ? 20_000_000 : 30_000_000
        let before = pacer.bitRate
        pacer.setMaxBitRate(min(max(Int(fullPixels * 4 * frames), 2_000_000), cap))
        if pacer.bitRate != before { encoder?.setBitRate(pacer.bitRate) }
    }

    private func heardInput() { inputAt = uptime }

    /// The phone scrolls in the stream's pixels (what its fingers moved over); the Mac scrolls
    /// in points. They're the same only on the Mac's own display at full size: a display made
    /// for the phone has two pixels to the point (it scrolled twice as far as the fingers went),
    /// and a picture shrunk for a slow link has fewer. Fractions are carried over.
    private func scroll(dx: Int16, dy: Int16) {
        guard let input else { return }
        var factor = 1.0
        if let rect = displayRect, let width = encoderSettings?.width, width > 0, rect.width > 0 { factor = Double(rect.width) / Double(width) }
        scrollRest.x += Double(dx) * factor
        scrollRest.y += Double(dy) * factor
        let x = scrollRest.x.rounded(.towardZero), y = scrollRest.y.rounded(.towardZero)
        scrollRest.x -= x
        scrollRest.y -= y
        guard x != 0 || y != 0 else { return }
        input.scroll(dx: Int16(clamping: Int(x)), dy: Int16(clamping: Int(y)))
    }
    private var scrollRest = CGPoint.zero

    private func send(_ encoded: VideoEncoder.Encoded) {
        guard stream != nil, let encoder else { return }
        if encoded.keyframe {
            needsKeyframe = false
            if !encoded.parameterSets.isEmpty {
                write(ScreenVideoWire.encode(.format(codec: encoder.codec, width: encoder.width, height: encoder.height,
                                                     parameterSets: encoded.parameterSets)), frame: false)
                // The phone places the pointer only once it knows the size: where it is goes again after each format.
                lastCursor = nil
            }
        }
        sent &+= 1
        pacer.sent(sent, keyframe: encoded.keyframe, at: uptime)
        write(ScreenVideoWire.encode(.frame(number: sent, keyframe: encoded.keyframe, data: encoded.data)), frame: true)
    }

    /// Hands `data` to the stream, counted as waiting until its send completes (then `then`).
    private func write(_ data: Data, frame: Bool, then: (@Sendable () -> Void)? = nil) {
        guard let stream else { then?(); return }
        let count = data.count
        unsentBytes += count
        if frame { unsentFrames += 1 }
        checkBacklog()
        stream.send(data, isComplete: false) { [weak self] _ in
            then?()
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                self.unsentBytes -= count
                if frame { self.unsentFrames -= 1 }
                self.checkBacklog()
                self.pump()
            }
        }
    }

    /// Over the hard cap: the phone has `stallTimeout` to read before it is dropped.
    private func checkBacklog() {
        guard unsentBytes > limits.hardBytes else { overHardLimitSince = nil; return }
        guard overHardLimitSince == nil else { return }
        let since = ProcessInfo.processInfo.systemUptime
        overHardLimitSince = since
        queue.asyncAfter(deadline: .now() + limits.stallTimeout) { [weak self] in
            guard let self, !self.stopped, self.overHardLimitSince == since else { return }
            ptLog(.warning, "screen: a phone is not reading the screen stream; disconnected")
            self.finish()
        }
    }

    /// Sends the last frame again once the screen has been still a moment.
    private func scheduleRefine(after count: Int) {
        guard refinesLeft > 0 else { return }
        queue.asyncAfter(deadline: .now() + Self.refineDelay) { [weak self] in
            guard let self, !self.stopped, self.captureCount == count, self.waiting == nil, self.refinesLeft > 0, let last = self.last else { return }
            self.refinesLeft -= 1
            self.waiting = last
            self.pump()
        }
    }

    // MARK: Pointer

    /// Where the pointer is (when it moves) and what it looks like (when that
    /// changes), for the phone to draw: the frames leave it out.
    private func startCursor() {
        guard cursorTimer == nil, cursorSource != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: Self.cursorInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.cursorTick() }
        timer.resume()
        cursorTimer = timer
    }

    private func cursorTick() {
        guard !stopped, let cursorSource, let rect = displayRect, rect.width > 1, rect.height > 1 else { return }
        cursorTicks += 1
        if let point = cursorSource.location() {
            let visible = point.x >= rect.minX && point.x < rect.maxX && point.y >= rect.minY && point.y < rect.maxY
            let scale = { (v: CGFloat) in UInt16(clamping: Int((max(0, min(v, 1)) * 65535).rounded())) }
            let x = scale((point.x - rect.minX) / (rect.width - 1)), y = scale((point.y - rect.minY) / (rect.height - 1))
            if lastCursor.map({ $0.x != x || $0.y != y || $0.visible != visible }) ?? true {
                lastCursor = (x, y, visible)
                write(ScreenVideoWire.encode(.cursor(x: x, y: y, visible: visible)), frame: false)
            }
        }
        if cursorTicks % Self.displaysEvery == 0 { listDisplays() }
        guard cursorTicks % Self.shapeEvery == 1, !shapePending else { return }
        shapePending = true
        DispatchQueue.main.async { [weak self, cursorSource] in
            let shape = MainActor.assumeIsolated { cursorSource.shape() }
            self?.queue.async { self?.sendShape(shape) }
        }
    }

    // MARK: The Mac's displays

    /// Tells the phone which displays the Mac has and which one this shows, when either changed.
    private func listDisplays() {
        guard !stopped, let displays, !displaysPending else { return }
        displaysPending = true
        DispatchQueue.main.async { [weak self] in
            let list = MainActor.assumeIsolated { displays.list() }
            self?.queue.async { self?.sendDisplays(list) }
        }
    }

    private func sendDisplays(_ list: [ScreenVideoWire.Display]) {
        displaysPending = false
        // While a capture starts, what shows is about to change (the phone's display closing changes
        // the list too): it lists them once it's up, so the phone never hears of the one going.
        guard !stopped, capture != nil, !starting else { return }
        // The display the phone chose is no longer listed (gone, or mirroring another) while its
        // capture goes on: the main one, as if it had asked. The list goes with that capture.
        if fit == .mac, shownChosen, wanted?.display == shownDisplay, !list.contains(where: { $0.id == shownDisplay }) {
            ptLog(.info, "screen: the display a phone was viewing isn't listed any more; showing the main one")
            wanted?.display = 0
            applied = nil
            return applyWanted()
        }
        // The main display wasn't known as this capture started (the phone's display was still going): now it is.
        if fit == .mac, !shownChosen, shownDisplay == 0, let main = list.first(where: \.main) { shownDisplay = main.id }
        // A screen pass's view isn't told what displays the Mac has.
        guard !restricted else { return }
        if let displaysSent, displaysSent.list == list, displaysSent.showing == shownDisplay, displaysSent.pick == askedPick { return }
        displaysSent = (list, shownDisplay, askedPick)
        write(ScreenVideoWire.encode(.displays(list, showing: shownDisplay, pick: askedPick)), frame: false)
    }

    private func sendShape(_ shape: CursorImage?) {
        shapePending = false
        guard !stopped, let shape, shape != lastShape, let rect = displayRect, rect.width > 0, let encoder else { return }
        lastShape = shape
        // Points to this stream's pixels.
        let scale = CGFloat(encoder.width) / rect.width
        let px = { (v: CGFloat) in max(0, Int((v * scale).rounded())) }
        write(ScreenVideoWire.encode(.cursorShape(width: max(1, px(shape.size.width)), height: max(1, px(shape.size.height)),
                                                  hotX: px(shape.hotSpot.x), hotY: px(shape.hotSpot.y), png: shape.png)), frame: false)
    }

    // MARK: Other viewers

    private func sendOthers(_ names: [String]) {
        guard !stopped, names != othersSent else { return }
        othersSent = names
        write(ScreenVideoWire.encode(.viewers(names)), frame: false)
    }

    /// This phone takes over: the other devices' views end. A display made for
    /// the phone that one of them had is free once it's gone, so it's tried again.
    private func useHere() {
        guard viewer != nil else { return }
        ScreenViewers.shared.takeOver(by: viewerID)
        // The other view lets go of the display once its own display work is done, which can take a moment.
        for delay in [1.0, 2.5, 5] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.stopped, !self.starting, self.wanted?.fit == .device, self.fit == .mac else { return }
                self.applied = nil
                self.applyWanted()
            }
        }
    }

    /// Another device took over: it's said, and this view ends.
    private func moveAway(to name: String) {
        guard !stopped else { return }
        ptLog(.info, "screen: \(viewer?.name ?? "a phone")'s view moved to \(name)")
        // Closed once it's sent (or after a couple of seconds): closing at once could drop it behind queued frames.
        let finished = Locked(false)
        let end: @Sendable () -> Void = { [weak self] in
            guard !finished.exchange(true) else { return }
            self?.queue.async { self?.finish() }
        }
        write(ScreenVideoWire.encode(.movedAway(to: name)), frame: false, then: end)
        queue.asyncAfter(deadline: .now() + 2) { end() }
    }

    // MARK: Ending

    /// It can't go on: stop, and have the connection closed.
    private func finish() {
        guard !stopped else { return }
        let ended = self.ended
        shutDown()
        ended?()
    }

    private func shutDown() {
        guard !stopped else { return }
        stopped = true
        ended = nil
        ScreenViewers.shared.leave(viewerID)
        if let viewer { ScreenStreamDisplays.remove(for: viewer.phoneID, by: self) }
        if let rtt = pacer.minRTT {
            ptLog(.info, "screen: ended; shortest round trip \(Int(rtt * 1000)) ms, last bitrate \(pacer.bitRate / 1000) kb/s of \(pacer.maxBitRate / 1000)")
        }
        cursorTimer?.cancel()
        cursorTimer = nil
        capture?.stop()
        capture = nil
        retiring?.stop()
        retiring = nil
        startingFrame = nil
        // After any display change under way, so the phone's display can't outlive the stream.
        let device = deviceDisplay, before = displayWork
        displayWork = Task {
            await before?.value
            await device?.close()
        }
        encoder?.invalidate()
        encoder = nil
        // A button or gesture the phone still held (it went mid-drag) is let go, or the Mac
        // would think it's still held: a drag that never ends, and its own input ignored.
        input?.releaseAll()
        input = nil
        voiceAsked += 1
        stopVoice()
        soundAsked += 1
        stopSound()
        waiting = nil
        last = nil
        stream = nil
    }
}
#endif
