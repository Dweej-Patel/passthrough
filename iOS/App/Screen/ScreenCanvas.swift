import AVFoundation
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import PassthroughCore
import PassthroughUI
import ScreenClient

/// How touches drive the Mac's pointer.
enum ScreenTouchMode: String, CaseIterable {
    /// Like a laptop's trackpad: drag moves the pointer, tap clicks where it is, tap and
    /// then drag drags. A zoomed-in screen moves only when held, then dragged.
    case trackpad
    /// Tap where you want to click; drag pans a zoomed-in screen.
    case direct
}

/// The Mac's screen on the phone: pinch to zoom, and touches turned into
/// pointer events in screen pixels. Tap clicks, two-finger tap right-clicks,
/// two-finger drag scrolls, and three-finger swipes move between desktops
/// (left and right) or open Mission Control (up) and the app's windows (down),
/// as on a Mac's trackpad. Dragging on the Mac is press-and-hold then drag in
/// direct mode, and tap then drag in trackpad mode, where press-and-hold then
/// drag moves a zoomed-in view instead. It is also the keyboard's text input
/// while the keyboard is up.
final class ScreenCanvasView: UIView, UIScrollViewDelegate, UITextInput, UIGestureRecognizerDelegate, UIPointerInteractionDelegate,
                              UIPencilInteractionDelegate {
    var onPointer: ((CGPoint, ScreenButtons) -> Void)?
    var onClick: ((CGPoint, ScreenButtons) -> Void)?
    /// Two fingers moved by a delta (screen pixels) with the pointer at a point; then the
    /// screen pixels a wheel notch is worth, for Screen Sharing.
    var onScroll: ((CGPoint, CGPoint, CGFloat) -> Void)?
    var onScrollEnded: (() -> Void)?
    /// The video display needs a keyframe to carry on (it was in the background).
    var onNeedsKeyframe: (() -> Void)?
    var onKey: ((UInt32, [UInt32]) -> Void)?
    var onText: ((String, [UInt32]) -> Void)?
    /// The key row's fn key went down, or came up.
    var onFunction: ((Bool) -> Void)?
    var onPaste: ((String) -> Void)?
    var onCopy: (() -> Void)?
    var onSpace: ((ScreenModel.SpaceAction) -> Void)?
    /// A pinch or rotation for the Mac (`pinchToMac`): magnification or degrees counterclockwise since the last.
    var onGesture: ((ScreenVideoWire.Gesture, ScreenVideoWire.GesturePhase, Double) -> Void)?
    /// Pinch and rotate go to the app under the fingers on the Mac, and a three-finger
    /// double-tap zooms this view instead; otherwise pinching zooms this view.
    var pinchToMac = false {
        didSet { if pinchToMac != oldValue { applyMode() } }
    }

    /// This view in pixels, as the device is held now (it turned, the window changed, the bars
    /// moved): a display made for the device takes its shape, clear of the Dynamic Island and the
    /// controls. Not while the keyboard is up, which would reshape the Mac's display with every word typed.
    var onViewPixels: ((CGSize) -> Void)?

    var mode = ScreenTouchMode.trackpad {
        didSet { applyMode() }
    }

    private let scroll = UIScrollView()
    private let content = UIView()
    private let cursor = UIView()
    /// The Mac's own stream, decoded in hardware; Screen Sharing's frames are `content`'s image instead.
    private let video = AVSampleBufferDisplayLayer()
    /// The Mac's pointer, drawn here (the stream leaves it out) where this phone's
    /// touches put it, at once; on the screen, so it zooms with it. Hidden until
    /// the Mac says what it looks like: Screen Sharing's frames have their own.
    private let pointer = CALayer()
    private var pointerShape: (size: CGSize, hotSpot: CGPoint)?
    private var pointerOnScreen = true
    private var screenSize = CGSize.zero
    /// Where the Mac's pointer is, in screen pixels.
    private var cursorPoint = CGPoint.zero
    private var lastDragLocation = CGPoint.zero
    private lazy var keyRow = ScreenKeyRow(canvas: self, windows: windowsKeys)
    /// A PC: the key row has ctrl, alt and the Windows key in place of the Mac's, and a hardware keyboard's F keys go through.
    var windowsKeys = false {
        didSet {
            guard windowsKeys != oldValue else { return }
            heldModifiers = []
            keyRow.rebuild(windows: windowsKeys)
        }
    }
    /// Modifiers the key row holds for the next key.
    var heldModifiers: [UInt32] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        scroll.delegate = self
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 1
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        // No blur where the Mac's screen runs under the device's bars: it's a picture, not a list.
        if #available(iOS 26.0, *) {
            scroll.topEdgeEffect.isHidden = true
            scroll.bottomEdgeEffect.isHidden = true
            scroll.leftEdgeEffect.isHidden = true
            scroll.rightEdgeEffect.isHidden = true
        }
        scroll.panGestureRecognizer.maximumNumberOfTouches = 1
        addSubview(scroll)
        scroll.addSubview(content)
        content.layer.magnificationFilter = .trilinear
        content.layer.minificationFilter = .trilinear
        video.videoGravity = .resize
        content.layer.addSublayer(video)
        pointer.isHidden = true
        pointer.contentsGravity = .resize
        pointer.magnificationFilter = .linear
        content.layer.addSublayer(pointer)
        foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.video.sampleBufferRenderer.flush(removingDisplayedImage: false, completionHandler: nil)
                self?.onNeedsKeyframe?()
            }
        }

        cursor.isUserInteractionEnabled = false
        cursor.bounds = CGRect(x: 0, y: 0, width: 22, height: 22)
        cursor.layer.cornerRadius = 11
        cursor.layer.borderWidth = 2
        cursor.layer.borderColor = UIColor(PTTheme.accentStart).cgColor
        cursor.backgroundColor = UIColor(PTTheme.accentStart).withAlphaComponent(0.15)
        addSubview(cursor)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(twoFingerTapped(_:)))
        twoFingerTap.numberOfTouchesRequired = 2
        let move = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        move.maximumNumberOfTouches = 1
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheeled(_:)))
        wheel.minimumNumberOfTouches = 2
        wheel.maximumNumberOfTouches = 2
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = Self.pressHold
        move.require(toFail: hold)
        // Fingers only: a trackpad or mouse (an iPad's) is a real pointer, below.
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        scroll.panGestureRecognizer.allowedTouchTypes = fingers
        for recognizer in [tap, twoFingerTap, move, wheel, hold] {
            recognizer.allowedTouchTypes = fingers
            recognizer.delegate = self   // palm rejection while the Pencil is in use (`shouldReceive`)
            addGestureRecognizer(recognizer)
            fingerRecognizers.append(recognizer)
        }
        // Three fingers moving, not the system's swipe recognizer: that one wants a fast,
        // straight flick, and took a try or two.
        let spaces = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
        spaces.minimumNumberOfTouches = 3
        spaces.maximumNumberOfTouches = 3
        spaces.allowedTouchTypes = fingers
        spaces.delegate = self
        addGestureRecognizer(spaces)
        fingerRecognizers.append(spaces)
        self.spaces = spaces
        // Pinch and rotate for the Mac, together, as a trackpad does them; and the view's zoom, then.
        let macPinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let macRotate = UIRotationGestureRecognizer(target: self, action: #selector(rotated(_:)))
        let zoomTap = UITapGestureRecognizer(target: self, action: #selector(zoomTapped(_:)))
        zoomTap.numberOfTouchesRequired = 3
        zoomTap.numberOfTapsRequired = 2
        for recognizer in [macPinch, macRotate, zoomTap] as [UIGestureRecognizer] {
            recognizer.allowedTouchTypes = fingers
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
            fingerRecognizers.append(recognizer)
        }
        self.macPinch = macPinch
        self.macRotate = macRotate
        self.zoomTap = zoomTap
        // Every finger down and up, whatever the others make of it: a tap's press waits on them.
        // (Not one of `fingerRecognizers`: it has nothing under way to cancel.)
        let fingersWatch = FingerWatcher(target: nil, action: nil)
        fingersWatch.allowedTouchTypes = fingers
        fingersWatch.cancelsTouchesInView = false
        fingersWatch.delaysTouchesEnded = false
        fingersWatch.delegate = self
        fingersWatch.onDown = { [weak self] count in self?.fingerCameDown(of: count) }
        fingersWatch.onAllUp = { [weak self] in self?.fingersLifted() }
        addGestureRecognizer(fingersWatch)
        addPointerRecognizers()
        watchKeyboard()
        self.move = move
        self.wheel = wheel
        self.hold = hold
        applyMode()
    }

    // MARK: Trackpad and mouse

    /// A connected trackpad or mouse drives the Mac's pointer directly, whatever
    /// the touch mode: moving it moves the Mac's, clicks click there, the
    /// secondary button right-clicks, and two-finger scrolling scrolls. The
    /// iPad's own pointer hides over the screen, so there's one pointer.
    private func addPointerRecognizers() {
        let pointer = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
        let click = UITapGestureRecognizer(target: self, action: #selector(pointerClicked(_:)))
        click.allowedTouchTypes = pointer
        click.buttonMaskRequired = .primary
        let rightClick = UITapGestureRecognizer(target: self, action: #selector(pointerRightClicked(_:)))
        rightClick.allowedTouchTypes = pointer
        rightClick.buttonMaskRequired = .secondary
        let drag = UIPanGestureRecognizer(target: self, action: #selector(pointerDragged(_:)))
        drag.allowedTouchTypes = pointer
        drag.allowedScrollTypesMask = []
        let scrolling = UIPanGestureRecognizer(target: self, action: #selector(pointerScrolled(_:)))
        scrolling.allowedTouchTypes = []
        scrolling.allowedScrollTypesMask = .all
        for recognizer in [hover, click, rightClick, drag, scrolling] { addGestureRecognizer(recognizer) }
        addInteraction(UIPointerInteraction(delegate: self))
        addPencil()
    }

    // MARK: Apple Pencil

    /// Apple Pencil is a pen on the Mac's screen, whatever the touch mode: the
    /// tip presses the button where it touches, moving drags, lifting lets go
    /// (a tap is a click; a stroke selects, drags a window or draws). Hovering
    /// moves the pointer (the hover recognizer above, on iPads that sense it).
    /// Double-tap on the Pencil, or squeeze, right-clicks where it last touched.
    /// While the Pencil is in use the hand holding it is ignored (palm
    /// rejection); fingers pan and zoom again once it's lifted.
    private func addPencil() {
        let pen = UILongPressGestureRecognizer(target: self, action: #selector(penned(_:)))
        pen.minimumPressDuration = 0
        pen.allowableMovement = .greatestFiniteMagnitude
        pen.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pen.delegate = self
        addGestureRecognizer(pen)
        self.pen = pen
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
    }

    private weak var pen: UILongPressGestureRecognizer?
    private var fingerRecognizers: [UIGestureRecognizer] = []
    /// The Pencil is touching, hovering, or was a moment ago: fingers then are
    /// the hand holding it, not gestures. Times are the monotonic uptime.
    private var penDown = false
    private var penLastSeen: TimeInterval = 0
    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var penInUse: Bool { penDown || Self.uptime - penLastSeen < 0.5 }
    /// A finger's press-and-hold has the Mac's button down (`held`).
    private var fingerPressing = false
    /// Where the tip came down (in this view, for the slop; in the Mac's pixels,
    /// for the release), and whether it has moved far enough to be a drag: a
    /// tip always wobbles a little, and every wobble with the button down would
    /// be a drag on the Mac (a selection, not a click).
    private var penStart = CGPoint.zero
    private var penStartOnScreen = CGPoint.zero
    private var penDragging = false
    private static let penSlop: CGFloat = 4
    /// Where the Pencil last touched, in the Mac's pixels: the right-click goes there.
    private var penLastOnScreen: CGPoint?

    @objc private func penned(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            guard screenSize.width > 0 else { return }
            penDown = true
            // A hand already resting on the screen: end its gestures, and let go
            // of a button its hold pressed, or the Pencil would drag from there.
            // The view's own pan and pinch wait until the Pencil is done.
            stopFingerGestures()
            holdScrolling(true)
            if fingerPressing {
                fingerPressing = false
                onPointer?(cursorPoint, [])
            }
            endTapPress()
            // Move to the tip first, then press: the press starts where the tip
            // is, not where the Mac's pointer was.
            penStart = recognizer.location(in: self)
            penDragging = false
            pointTo(penStart)
            penStartOnScreen = cursorPoint
            penLastOnScreen = cursorPoint
            onPointer?(cursorPoint, [])
            onPointer?(cursorPoint, .left)
        case .changed:
            guard penDown else { return }
            let location = recognizer.location(in: self)
            if !penDragging {
                // Still a tap: the button stays down where the tip came down.
                guard hypot(location.x - penStart.x, location.y - penStart.y) >= Self.penSlop else { return }
                penDragging = true
            }
            pointTo(location)
            penLastOnScreen = cursorPoint
            onPointer?(cursorPoint, .left)
        case .ended, .cancelled, .failed:
            guard penDown else { return }
            // A tap lets go where it pressed (the Mac's pixel, even if the view
            // moved meanwhile); a drag where the tip lifted.
            if penDragging, screenSize.width > 0 { pointTo(recognizer.location(in: self)) } else { cursorPoint = penStartOnScreen; updateCursor() }
            penLastOnScreen = cursorPoint
            onPointer?(cursorPoint, [])
            penDragging = false
            penDown = false
            penLastSeen = Self.uptime
            // Panning and zooming come back once the hand has had a moment to lift.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.penInUse else { return }
                self.holdScrolling(false)
            }
        default: break
        }
    }

    /// Cancels finger gestures under way, including ones still deciding on a
    /// resting palm (toggling a recognizer off cancels it). Only those that
    /// are on: the touch mode keeps some off on purpose.
    private func stopFingerGestures() {
        for recognizer in fingerRecognizers where recognizer.isEnabled
            && (recognizer.state == .began || recognizer.state == .changed || recognizer.state == .possible) {
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    /// The view's own pan and pinch (the scroll view's, out of `shouldReceive`'s
    /// reach) are off while the Pencil is in use, then back as the mode wants them.
    private func holdScrolling(_ hold: Bool) {
        scroll.panGestureRecognizer.isEnabled = !hold && mode == .direct
        scroll.pinchGestureRecognizer?.isEnabled = !hold && !pinchToMac
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        guard UIPencilInteraction.preferredTapAction != .ignore else { return }
        pencilRightClick()
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended, UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        pencilRightClick()
    }

    /// Not while the tip is down: a right-click would let go of the stroke.
    private func pencilRightClick() {
        guard screenSize.width > 0, !penDown else { return }
        let point = penLastOnScreen ?? cursorPoint
        cursorPoint = point
        updateCursor()
        onClick?(point, .right)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        screenSize == .zero ? nil : .hidden()
    }

    private func pointTo(_ location: CGPoint) {
        guard screenSize.width > 0 else { return }
        cursorPoint = screenPoint(location)
        updateCursor()
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        // A Pencil hovering (it has a height; a pointer doesn't): the hand is
        // about to rest, so fingers count as the palm from now.
        if recognizer.zOffset > 0 { penLastSeen = Self.uptime }
        guard !penDown else { return }
        pointTo(recognizer.location(in: self))
        onPointer?(cursorPoint, [])
    }

    @objc private func pointerClicked(_ recognizer: UITapGestureRecognizer) {
        pointTo(recognizer.location(in: self))
        onClick?(cursorPoint, .left)
    }

    @objc private func pointerRightClicked(_ recognizer: UITapGestureRecognizer) {
        pointTo(recognizer.location(in: self))
        onClick?(cursorPoint, .right)
    }

    /// The button held while moving: a drag on the Mac.
    @objc private func pointerDragged(_ recognizer: UIPanGestureRecognizer) {
        pointTo(recognizer.location(in: self))
        switch recognizer.state {
        case .began, .changed: onPointer?(cursorPoint, .left)
        case .ended, .cancelled, .failed: onPointer?(cursorPoint, [])
        default: break
        }
    }

    @objc private func pointerScrolled(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .changed:
            guard content.frame.width > 0 else { return }
            let translation = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            let pixelsPerPoint = screenSize.width / content.frame.width
            onScroll?(cursorPoint, CGPoint(x: translation.x * pixelsPerPoint, y: translation.y * pixelsPerPoint), 16 * pixelsPerPoint)
        case .ended, .cancelled, .failed:
            onScrollEnded?()
        default:
            break
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        momentumLink?.invalidate()
        keyboardObservers.forEach(NotificationCenter.default.removeObserver)
    }

    private weak var move: UIPanGestureRecognizer?
    private weak var wheel: UIPanGestureRecognizer?
    private weak var hold: UILongPressGestureRecognizer?
    /// How long a finger rests before it's a press-and-hold: the Mac's button in direct mode, and in
    /// trackpad mode a hold of the zoomed view. That one is shorter (half a second felt slow), and the
    /// finger has to rest more nearly still for it (`applyMode`), so a slow start at moving the pointer isn't one.
    private static let pressHold: TimeInterval = 0.35
    private static let viewHold: TimeInterval = 0.25
    /// Where the fingers now down first touched, to tell a pinch from a two-finger scroll.
    private var touchStarts: [(touch: UITouch, start: CGPoint)] = []
    private var foregroundObserver: NSObjectProtocol?

    private func applyMode() {
        // Trackpad: one finger moves the pointer, and a zoomed view follows it.
        // (Not while the Pencil holds scrolling off.)
        scroll.panGestureRecognizer.isEnabled = mode == .direct && !penInUse
        scroll.pinchGestureRecognizer?.isEnabled = !pinchToMac && !penInUse
        macPinch?.isEnabled = pinchToMac
        macRotate?.isEnabled = pinchToMac
        zoomTap?.isEnabled = pinchToMac
        move?.isEnabled = mode == .trackpad
        hold?.minimumPressDuration = mode == .trackpad ? Self.viewHold : Self.pressHold
        // A slow start at moving the pointer isn't a hold: there the finger has to rest.
        hold?.allowableMovement = mode == .trackpad ? 6 : 10
        if mode != .trackpad { endTapPress() }
        cursor.isHidden = mode == .direct || screenSize == .zero
        updateCursor()
    }

    // MARK: Image and layout

    func show(_ image: CGImage?, size: CGSize) {
        if size != screenSize {
            let place = zoomedPlace()
            // The pointer keeps its place on a screen whose size in pixels changed (Screen Sharing to the stream).
            if screenSize.width > 0, size.width > 0 {
                cursorPoint = CGPoint(x: cursorPoint.x / screenSize.width * size.width, y: cursorPoint.y / screenSize.height * size.height)
            }
            screenSize = size
            if cursorPoint == .zero { cursorPoint = CGPoint(x: size.width / 2, y: size.height / 2) }
            layoutContent(keeping: place)
            applyMode()
        }
        content.layer.contents = image
    }

    /// One frame of the Mac's stream; false if the display couldn't take it (it needs a keyframe).
    func enqueue(_ sample: CMSampleBuffer) -> Bool {
        let renderer = video.sampleBufferRenderer
        if renderer.status == .failed {
            renderer.flush()
            return false
        }
        renderer.enqueue(sample)
        return true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let window, !keyboardUp, bounds.width > 0, bounds.height > 0 {
            onViewPixels?(CGSize(width: bounds.width * window.screen.scale, height: bounds.height * window.screen.scale))
        }
        if scroll.frame != bounds {
            let place = zoomedPlace()
            scroll.frame = bounds
            layoutContent(keeping: place)
        }
    }

    /// While zoomed in: how wide the whole screen is drawn (points) and which part
    /// of it is at the view's centre (0…1 across it), to come back to after the
    /// view changes shape. Nil at zoom 1.
    private func zoomedPlace() -> (width: CGFloat, centre: CGPoint)? {
        guard scroll.zoomScale > 1.01, screenSize.width > 0, content.bounds.width > 0, content.bounds.height > 0 else { return nil }
        let centre = content.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll)
        return (content.frame.width,
                CGPoint(x: centre.x / content.bounds.width, y: centre.y / content.bounds.height))
    }

    /// Fits the screen to the view at zoom 1; zooming goes up to one Mac pixel per phone pixel (at least 3×).
    /// `place` (`zoomedPlace()`, from before the change): the zoom and the part in view are kept, so the
    /// keyboard coming up or the phone turning doesn't zoom back out.
    private func layoutContent(keeping place: (width: CGFloat, centre: CGPoint)? = nil) {
        guard screenSize.width > 0, bounds.width > 0 else { return }
        scroll.zoomScale = 1
        let fit = min(bounds.width / screenSize.width, bounds.height / screenSize.height)
        content.frame = CGRect(origin: .zero, size: CGSize(width: screenSize.width * fit, height: screenSize.height * fit))
        scroll.contentSize = content.frame.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        video.frame = content.bounds
        CATransaction.commit()
        let onePixel = 1 / (fit * max(window?.screen.scale ?? 3, 1))
        scroll.maximumZoomScale = max(3, onePixel)
        if let place {
            scroll.zoomScale = min(max(place.width / content.frame.width, 1), scroll.maximumZoomScale)
        }
        centerContent()
        if let place, scroll.zoomScale > 1 {
            let (low, high) = offsetLimits
            scroll.contentOffset = CGPoint(x: (place.centre.x * scroll.contentSize.width - scroll.bounds.width / 2).clamped(low.x, high.x),
                                           y: (place.centre.y * scroll.contentSize.height - scroll.bounds.height / 2).clamped(low.y, high.y))
            // Trackpad: the pointer matters more than the centre (the keyboard just took half the view).
            if mode == .trackpad { follow() }
        }
        updateCursor()
    }

    /// How far the view can be scrolled each way: the screen's edges, centred where it's smaller than the view.
    private var offsetLimits: (low: CGPoint, high: CGPoint) {
        let inset = scroll.contentInset
        let low = CGPoint(x: -inset.left, y: -inset.top)
        return (low, CGPoint(x: max(low.x, scroll.contentSize.width - scroll.bounds.width + inset.right),
                             y: max(low.y, scroll.contentSize.height - scroll.bounds.height + inset.bottom)))
    }

    private func centerContent() {
        let x = max(0, (scroll.bounds.width - content.frame.width) / 2)
        let y = max(0, (scroll.bounds.height - content.frame.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent(); updateCursor() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateCursor() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { bringPointerIntoView() }

    /// The part of the Mac's screen in view, in screen pixels.
    private var visibleScreen: CGRect {
        guard content.bounds.width > 0, content.bounds.height > 0 else { return .zero }
        let visible = content.convert(scroll.bounds, from: scroll).intersection(content.bounds)
        guard !visible.isNull else { return .zero }
        let x = screenSize.width / content.bounds.width, y = screenSize.height / content.bounds.height
        return CGRect(x: visible.minX * x, y: visible.minY * y, width: visible.width * x, height: visible.height * y)
    }

    /// Trackpad: a pinch, or moving the zoomed view, can leave the pointer outside what's
    /// in view, where a tap would click unseen. The pointer comes to the middle of what is
    /// in view instead.
    private func bringPointerIntoView() {
        guard mode == .trackpad, screenSize.width > 0 else { return }
        let visible = visibleScreen
        guard visible.width > 1, visible.height > 1, !visible.contains(cursorPoint) else { return }
        cursorPoint = CGPoint(x: visible.midX.rounded(), y: visible.midY.rounded())
        onPointer?(cursorPoint, tapPressing ? .left : [])
        updateCursor()
    }

    /// Screen pixels for a point in this view.
    private func screenPoint(_ location: CGPoint) -> CGPoint {
        let local = content.convert(location, from: self)
        guard content.bounds.width > 0 else { return .zero }
        return CGPoint(x: (local.x / content.bounds.width * screenSize.width).clamped(0, screenSize.width - 1),
                       y: (local.y / content.bounds.height * screenSize.height).clamped(0, screenSize.height - 1))
    }

    /// This view's point for screen pixels.
    private func viewPoint(_ point: CGPoint) -> CGPoint {
        guard screenSize.width > 0 else { return .zero }
        let local = CGPoint(x: point.x / screenSize.width * content.bounds.width, y: point.y / screenSize.height * content.bounds.height)
        return convert(local, from: content)
    }

    private func updateCursor() {
        cursor.center = viewPoint(cursorPoint)
        updatePointer()
    }

    // MARK: The Mac's pointer

    /// The Mac's pointer moved by itself (its own trackpad, an app moving it): drawn there,
    /// and this phone's moves go on from there. `point` nil: only whether it's on this display.
    func macPointer(at point: CGPoint?, onScreen: Bool) {
        guard screenSize.width > 0 else { return }
        pointerOnScreen = onScreen
        let touching = fingerPressing || tapPressing || penDown || Self.uptime - touchedAt < 1.5
        if onScreen, let point, !touching {
            cursorPoint = CGPoint(x: point.x.clamped(0, screenSize.width - 1), y: point.y.clamped(0, screenSize.height - 1))
        }
        updateCursor()
    }

    /// What the Mac's pointer looks like: `size` and its tip `hotSpot` in screen pixels.
    func setPointerShape(_ image: CGImage, size: CGSize, hotSpot: CGPoint) {
        pointer.contents = image
        pointerShape = (size, hotSpot)
        updatePointer()
    }

    private func updatePointer() {
        guard let shape = pointerShape, screenSize.width > 0, content.bounds.width > 0 else { return }
        let scale = content.bounds.width / screenSize.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pointer.isHidden = !pointerOnScreen
        pointer.frame = CGRect(x: (cursorPoint.x - shape.hotSpot.x) * scale, y: (cursorPoint.y - shape.hotSpot.y) * scale,
                               width: shape.size.width * scale, height: shape.size.height * scale)
        CATransaction.commit()
    }

    /// Brings the pointer into view while zoomed in: when the view changes shape (the keyboard, a turn), and in a drag.
    private func follow() {
        let point = content.convert(viewPoint(cursorPoint), from: self)
        let margin: CGFloat = 40 / scroll.zoomScale
        scroll.scrollRectToVisible(content.convert(CGRect(x: point.x - margin, y: point.y - margin, width: 2 * margin, height: 2 * margin),
                                                   to: scroll), animated: false)
    }

    // MARK: Touches

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        // Trackpad: the press may go on into a drag (`tapPress`).
        guard mode == .direct else { return tapPress() }
        cursorPoint = screenPoint(recognizer.location(in: self))
        updateCursor()
        onClick?(cursorPoint, .left)
    }

    @objc private func twoFingerTapped(_ recognizer: UITapGestureRecognizer) {
        if mode == .direct { cursorPoint = screenPoint(recognizer.location(in: self)); updateCursor() }
        onClick?(cursorPoint, .right)
    }

    /// Trackpad: the finger's travel moves the pointer, a little faster than 1:1; with the
    /// button down when it came back down just after a tap.
    @objc private func moved(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began { bringPointerIntoView() }
        guard recognizer.state == .changed else { return }
        let translation = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)
        movePointer(by: translation, buttons: tapPressing ? .left : [])
    }

    /// The pointer stays within what's in view: a zoomed-in view doesn't move under it by
    /// itself (it used to follow the pointer at its edges, which moved the screen when the
    /// pointer was what was meant). Holding, then dragging, moves the view (`held`). With the
    /// button down the view does follow, or nothing could be dragged or selected past its edge.
    private func movePointer(by translation: CGPoint, buttons: ScreenButtons) {
        guard content.frame.width > 0 else { return }
        let pixelsPerPoint = screenSize.width / content.frame.width
        let speed: CGFloat = 1.6
        var limit = CGRect(origin: .zero, size: screenSize)
        let visible = visibleScreen
        if buttons.isEmpty, scroll.zoomScale > 1.01, visible.width > 1, visible.height > 1, visible.contains(cursorPoint) { limit = visible }
        cursorPoint = CGPoint(x: (cursorPoint.x + translation.x * pixelsPerPoint * speed).clamped(limit.minX, limit.maxX - 1),
                              y: (cursorPoint.y + translation.y * pixelsPerPoint * speed).clamped(limit.minY, limit.maxY - 1))
        onPointer?(cursorPoint, buttons)
        if !buttons.isEmpty { follow() }
        updateCursor()
    }

    /// What a press-and-hold has turned into, until the finger lifts.
    private enum Hold {
        /// Direct: the left button is down where the finger is.
        case press
        /// Trackpad, zoomed in: the view moves with the finger.
        case view
        /// Trackpad otherwise: the pointer moves, as if the finger hadn't paused first (a drag, after a tap).
        case pointer
    }
    private var holding: Hold?
    /// Trackpad: where a hold began, while it may still be a slow tap (one finger, not moved
    /// further than `holdSlop`): lifted then, it clicks. Nil once it's something else.
    private var slowTapStart: CGPoint?
    private static let holdSlop: CGFloat = 6

    /// Press-and-hold, then drag. Direct: the left button stays down until the finger lifts.
    /// Trackpad: a zoomed-in view moves with the finger.
    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        let location = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            lastDragLocation = location
            if mode == .direct {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                holding = .press
                cursorPoint = screenPoint(location)
                fingerPressing = true
                onPointer?(cursorPoint, .left)
                updateCursor()
            } else if !tapPressing, scroll.zoomScale > 1.01 {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                holding = .view
                slowTapStart = location
            } else {
                holding = .pointer
                // Just after a tap the button is down already, and lifting lets go of it.
                slowTapStart = tapPressing ? nil : location
                bringPointerIntoView()
            }
        case .changed:
            if let start = slowTapStart {
                // A finger wobbles as it lifts: neither the view nor the pointer moves for that.
                guard hypot(location.x - start.x, location.y - start.y) > Self.holdSlop else { return }
                slowTapStart = nil
                lastDragLocation = location
                return
            }
            let travel = CGPoint(x: location.x - lastDragLocation.x, y: location.y - lastDragLocation.y)
            lastDragLocation = location
            switch holding {
            case .press:
                cursorPoint = screenPoint(location)
                onPointer?(cursorPoint, .left)
                updateCursor()
            case .view:
                let (low, high) = offsetLimits
                scroll.contentOffset = CGPoint(x: (scroll.contentOffset.x - travel.x).clamped(low.x, high.x),
                                               y: (scroll.contentOffset.y - travel.y).clamped(low.y, high.y))
            case .pointer:
                movePointer(by: travel, buttons: tapPressing ? .left : [])
            case nil:
                break
            }
        case .ended, .cancelled, .failed:
            // The Pencil may have let go of this press already.
            if holding == .press, fingerPressing { onPointer?(cursorPoint, []) }
            if holding == .press { fingerPressing = false }
            // The pointer comes along if the view left it behind.
            if holding == .view { bringPointerIntoView() }
            holding = nil
            if slowTapStart != nil, recognizer.state == .ended { tapPress() }
            slowTapStart = nil
        default:
            break
        }
    }

    // MARK: Tap, then drag

    /// Trackpad: a tap presses the Mac's button at once and lets go this much later, unless a
    /// finger comes back down first. Then the button stays down for as long as that finger does:
    /// moving it drags (a window, a selection), as tap-and-drag does on a laptop's trackpad, and
    /// lifting it without moving makes the second click of a double-click.
    private static let tapDragWindow: TimeInterval = 0.2
    /// A tap has the Mac's button down.
    private var tapPressing = false
    /// The button comes up by itself when the window runs out; not once a finger is back down.
    private var tapReleaseDue = false
    private var tapPressCount = 0

    private func tapPress() {
        endTapPress()
        tapPressing = true
        tapReleaseDue = true
        tapPressCount += 1
        onPointer?(cursorPoint, .left)
        let press = tapPressCount
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tapDragWindow) { [weak self] in
            guard let self, self.tapPressCount == press, self.tapReleaseDue else { return }
            self.endTapPress()
        }
    }

    private func endTapPress() {
        tapReleaseDue = false
        guard tapPressing else { return }
        tapPressing = false
        onPointer?(cursorPoint, [])
    }

    /// A finger came down, `count` now on the glass. One, soon after a tap: the button waits
    /// for it. A second finger is a scroll, a pinch or a right-click, none of them a drag.
    private func fingerCameDown(of count: Int) {
        if count > 1 { slowTapStart = nil }
        guard tapPressing else { return }
        if count == 1 { tapReleaseDue = false } else { endTapPress() }
    }

    /// The last finger lifted: a button that waited for it comes up.
    private func fingersLifted() {
        if tapPressing, !tapReleaseDue { endTapPress() }
    }

    // MARK: Pinch or scroll

    /// Remembers where each finger came down, for `gestureRecognizerShouldBegin`.
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A touch on the glass stops a scroll still carrying on (nothing to stop otherwise).
        stopMomentum()
        // Palm rejection: while the Pencil is in use, a finger is the hand holding
        // it. (Only then: judging a touch by its size rejected ordinary fingers.)
        if recognizer !== pen, touch.type == .direct, penInUse { return false }
        if recognizer === wheel {
            touchStarts.removeAll { $0.touch === touch || $0.touch.phase == .ended || $0.touch.phase == .cancelled }
            touchStarts.append((touch, touch.location(in: self)))
        }
        return true
    }

    /// The Pencil works beside fingers (a resting palm or a pan doesn't stop it).
    func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // A pinch and a rotation go together, as on a trackpad.
        if (recognizer === macPinch && other === macRotate) || (recognizer === macRotate && other === macPinch) { return true }
        // The three-finger swipe may begin though two of its fingers already started something
        // (it then ends that, `stopTwoFingerGestures`): otherwise whichever began first shut it out.
        if recognizer === spaces || other === spaces { return true }
        return recognizer === pen || other === pen
    }

    /// Two fingers scroll the Mac or pinch to zoom, and whichever is recognized first
    /// ends the other. A pinch with one finger still moves the middle of the two, which
    /// used to start the scroll and lose the zoom: when the fingers have come apart or
    /// together by more than their middle has travelled, it is a pinch, and the scroll stands down.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // With a third finger down it's a three-finger swipe: the two-finger gestures don't start.
        if recognizer === wheel || recognizer === macPinch || recognizer === macRotate, recognizer.numberOfTouches >= 3 { return false }
        if recognizer === wheel || recognizer === macPinch || recognizer === macRotate, (spaces?.numberOfTouches ?? 0) >= 3 { return false }
        guard recognizer === wheel else { return super.gestureRecognizerShouldBegin(recognizer) }
        let down = touchStarts.filter { $0.touch.phase != .ended && $0.touch.phase != .cancelled }
        guard down.count == 2 else { return true }
        let a = down[0].touch.location(in: self), b = down[1].touch.location(in: self)
        let spread = abs(hypot(a.x - b.x, a.y - b.y) - hypot(down[0].start.x - down[1].start.x, down[0].start.y - down[1].start.y))
        let travel = hypot((a.x + b.x - down[0].start.x - down[1].start.x) / 2, (a.y + b.y - down[0].start.y - down[1].start.y) / 2)
        return spread <= travel
    }

    /// Two fingers: the Mac's scroll, content following the fingers.
    @objc private func wheeled(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            stopMomentum()
        case .changed:
            guard content.frame.width > 0 else { return }
            let translation = recognizer.translation(in: self)
            recognizer.setTranslation(.zero, in: self)
            let pixelsPerPoint = screenSize.width / content.frame.width
            let at = mode == .direct ? screenPoint(recognizer.location(in: self)) : cursorPoint
            // A notch per 16 of the phone's points, as before.
            onScroll?(at, CGPoint(x: translation.x * pixelsPerPoint, y: translation.y * pixelsPerPoint), 16 * pixelsPerPoint)
            momentumAt = at
        case .ended:
            // Let go while moving: it carries on and slows, as on a Mac's trackpad.
            let velocity = recognizer.velocity(in: self)
            guard content.frame.width > 0, hypot(velocity.x, velocity.y) >= Self.momentumStartSpeed, let at = momentumAt else {
                return onScrollEnded?() ?? ()
            }
            let pixelsPerPoint = screenSize.width / content.frame.width
            startMomentum(CGPoint(x: velocity.x * pixelsPerPoint, y: velocity.y * pixelsPerPoint), at: at, pixelsPerPoint: pixelsPerPoint)
        case .cancelled, .failed:
            onScrollEnded?()
        default:
            break
        }
    }

    // MARK: Momentum

    /// Where the last two-finger scroll went, for its momentum.
    private var momentumAt: CGPoint?
    /// A scroll still carrying on: its speed (screen pixels a second), where, and its notch.
    private var momentum: (velocity: CGPoint, at: CGPoint, pixelsPerPoint: CGFloat)?
    private var momentumLink: CADisplayLink?
    private var momentumTime: CFTimeInterval = 0
    /// Fingers let go faster than this (points a second) carry on; it stops under `momentumStopSpeed`.
    private static let momentumStartSpeed: CGFloat = 250
    private static let momentumStopSpeed: CGFloat = 40
    /// UIScrollView's normal deceleration: the share of the speed left after each millisecond.
    private static let momentumDecay = 0.998

    private func startMomentum(_ velocity: CGPoint, at: CGPoint, pixelsPerPoint: CGFloat) {
        stopMomentum(ended: false)
        momentum = (velocity, at, pixelsPerPoint)
        momentumTime = CACurrentMediaTime()
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    fileprivate func momentumTick(_ link: CADisplayLink) {
        guard var current = momentum else { return stopMomentum() }
        let now = link.timestamp
        let elapsed = min(max(now - momentumTime, 0), 0.05)
        momentumTime = now
        let left = CGFloat(pow(Self.momentumDecay, elapsed * 1000))
        current.velocity = CGPoint(x: current.velocity.x * left, y: current.velocity.y * left)
        momentum = current
        guard hypot(current.velocity.x, current.velocity.y) / current.pixelsPerPoint >= Self.momentumStopSpeed else { return stopMomentum() }
        onScroll?(current.at, CGPoint(x: current.velocity.x * elapsed, y: current.velocity.y * elapsed), 16 * current.pixelsPerPoint)
    }

    /// Any touch stops it, as touching a scrolling page does. `ended`: the scroll is over (not a new one starting).
    private func stopMomentum(ended: Bool = true) {
        momentumLink?.invalidate()
        momentumLink = nil
        guard momentum != nil else { return }
        momentum = nil
        if ended { onScrollEnded?() }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        stopMomentum()
        noteTouches(event)
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        noteTouches(event)
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        noteTouches(event)
        super.touchesCancelled(touches, with: event)
    }

    /// When a finger was last on the glass: the Mac's word on where its pointer is
    /// doesn't move this one under a tap or a drag.
    private var touchedAt: TimeInterval = 0
    private func noteTouches(_ event: UIEvent?) { touchedAt = Self.uptime }

    /// The on-screen keyboard is up (not just the key row a hardware keyboard shows).
    private var keyboardUp = false
    private var keyboardObservers: [NSObjectProtocol] = []
    private func watchKeyboard() {
        let nc = NotificationCenter.default
        keyboardObservers = [
            nc.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] note in
                let height = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect)?.height ?? 0
                MainActor.assumeIsolated { self?.keyboardUp = height > 150 }
            },
            nc.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.keyboardUp = false; self?.setNeedsLayout() }
            },
        ]
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopMomentum(); endTapPress() }
    }

    /// A scroll view turns its own pan back on when it joins a window. In trackpad mode it has to
    /// stay off: left on, it took one-finger drags on a zoomed-in screen, and the view moved in
    /// place of the pointer. (A view made once the screen's size was known was never told again.)
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { applyMode() }
    }

    // MARK: Pinch and rotate for the Mac

    private weak var macPinch: UIPinchGestureRecognizer?
    private weak var macRotate: UIRotationGestureRecognizer?
    private weak var zoomTap: UITapGestureRecognizer?
    private var lastPinchScale: CGFloat = 1
    private var lastRotation: CGFloat = 0

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        switch recognizer.state {
        case .began:
            gestureBegins(at: recognizer.location(in: self))
            lastPinchScale = 1
            onGesture?(.magnify, .began, 0)
            fallthrough
        case .changed:
            guard lastPinchScale > 0 else { return }
            // A trackpad's magnification is the step's change: the new size over the last, less one.
            onGesture?(.magnify, .changed, Double(recognizer.scale / lastPinchScale - 1))
            lastPinchScale = recognizer.scale
        case .ended: onGesture?(.magnify, .ended, 0)
        case .cancelled, .failed: onGesture?(.magnify, .cancelled, 0)
        default: break
        }
    }

    @objc private func rotated(_ recognizer: UIRotationGestureRecognizer) {
        switch recognizer.state {
        case .began:
            gestureBegins(at: recognizer.location(in: self))
            lastRotation = 0
            onGesture?(.rotate, .began, 0)
            fallthrough
        case .changed:
            // UIKit turns clockwise in radians; the Mac counterclockwise in degrees.
            onGesture?(.rotate, .changed, Double(-(recognizer.rotation - lastRotation) * 180 / .pi))
            lastRotation = recognizer.rotation
        case .ended: onGesture?(.rotate, .ended, 0)
        case .cancelled, .failed: onGesture?(.rotate, .cancelled, 0)
        default: break
        }
    }

    /// The Mac sends a gesture to what's under its pointer: in touch mode that's under
    /// the fingers, so the pointer goes there first; in trackpad mode it stays where it is.
    private func gestureBegins(at location: CGPoint) {
        stopMomentum()
        guard mode == .direct, screenSize.width > 0 else { return }
        pointTo(location)
        onPointer?(cursorPoint, [])
    }

    /// Three fingers, twice: this view zooms in there (2½×), or back out.
    @objc private func zoomTapped(_ recognizer: UITapGestureRecognizer) {
        guard screenSize.width > 0 else { return }
        if scroll.zoomScale > 1.01 { return scroll.setZoomScale(1, animated: true) }
        let scale = min(2.5, scroll.maximumZoomScale)
        let point = recognizer.location(in: content)
        let size = CGSize(width: scroll.bounds.width / scale, height: scroll.bounds.height / scale)
        scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    private weak var spaces: UIPanGestureRecognizer?
    /// This three-finger swipe has done its thing: one action a swipe, however far it goes on.
    private var spaceSwiped = false
    /// How far three fingers travel (points) before it's a swipe.
    private static let spaceSwipeDistance: CGFloat = 36

    /// Three fingers, as on the Mac: swiping left brings in the desktop on the right, up
    /// Mission Control, down the app's windows. It acts once the fingers have gone far
    /// enough one way, whatever their speed.
    @objc private func swiped(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            spaceSwiped = false
            // Two of the three fingers may have started a scroll, a pinch or a rotation: those end here.
            stopTwoFingerGestures()
            fallthrough
        case .changed:
            guard !spaceSwiped else { return }
            let moved = recognizer.translation(in: self)
            guard max(abs(moved.x), abs(moved.y)) >= Self.spaceSwipeDistance else { return }
            spaceSwiped = true
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if abs(moved.x) > abs(moved.y) {
                onSpace?(moved.x < 0 ? .nextDesktop : .previousDesktop)
            } else {
                onSpace?(moved.y < 0 ? .missionControl : .appWindows)
            }
        default:
            break
        }
    }

    /// Cancels a two-finger gesture under way (toggling a recognizer off cancels it): the
    /// Mac's scroll, pinch and rotation, and this view's own pinch to zoom.
    private func stopTwoFingerGestures() {
        stopMomentum()
        for recognizer in [wheel, macPinch, macRotate, scroll.pinchGestureRecognizer] as [UIGestureRecognizer?] {
            guard let recognizer, recognizer.isEnabled else { continue }
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }
    /// No three-finger undo, redo or copy while typing: those swipes are the Mac's.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var inputAccessoryView: UIView? { keyRow }

    var hasText: Bool { true }
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark

    // Typing itself (`insertText`, `deleteBackward`) is in ScreenTextInput.swift, with the rest of `UITextInput`.
    /// What the keyboard takes for the text it's editing.
    var document = KeyboardDocument()
    weak var inputDelegate: UITextInputDelegate?
    lazy var tokenizer: UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)
    var tidyWork: DispatchWorkItem?

    /// The held modifiers apply to one key, then let go (as the terminal's ctrl).
    func takeModifiers() -> [UInt32] {
        defer { heldModifiers = []; keyRow.update() }
        return heldModifiers
    }

    /// A hardware keyboard: shortcuts and keys the text path can't carry.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            var modifiers: [UInt32] = []
            if key.modifierFlags.contains(.command) { modifiers.append(RFBKeys.command) }
            if key.modifierFlags.contains(.control) { modifiers.append(RFBKeys.control) }
            if key.modifierFlags.contains(.alternate) { modifiers.append(RFBKeys.option) }
            if key.modifierFlags.contains(.shift) { modifiers.append(RFBKeys.shift) }
            let special: [UIKeyboardHIDUsage: UInt32] = [
                .keyboardEscape: RFBKeys.escape, .keyboardLeftArrow: RFBKeys.left, .keyboardRightArrow: RFBKeys.right,
                .keyboardUpArrow: RFBKeys.up, .keyboardDownArrow: RFBKeys.down, .keyboardTab: RFBKeys.tab,
                .keyboardDeleteForward: RFBKeys.delete, .keyboardPageUp: RFBKeys.pageUp, .keyboardPageDown: RFBKeys.pageDown,
                .keyboardHome: RFBKeys.home, .keyboardEnd: RFBKeys.end,
            ]
            if let keysym = special[key.keyCode] ?? (windowsKeys ? Self.windowsSpecial[key.keyCode] : nil) {
                forgetTyped()
                onKey?(keysym, modifiers)
                handled = true
            } else if modifiers.contains(where: { $0 != RFBKeys.shift }),
                      let character = key.charactersIgnoringModifiers.first, let keysym = RFBKeys.keysym(for: character) {
                forgetTyped()
                onKey?(keysym, modifiers)
                handled = true
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }
}

extension ScreenCanvasView {
    /// A hardware keyboard's keys a PC takes beyond the ones every computer does: F1 to F12, and F13 as Print Screen.
    static let windowsSpecial: [UIKeyboardHIDUsage: UInt32] = [
        .keyboardF1: RFBKeys.function(1), .keyboardF2: RFBKeys.function(2), .keyboardF3: RFBKeys.function(3),
        .keyboardF4: RFBKeys.function(4), .keyboardF5: RFBKeys.function(5), .keyboardF6: RFBKeys.function(6),
        .keyboardF7: RFBKeys.function(7), .keyboardF8: RFBKeys.function(8), .keyboardF9: RFBKeys.function(9),
        .keyboardF10: RFBKeys.function(10), .keyboardF11: RFBKeys.function(11), .keyboardF12: RFBKeys.function(12),
        .keyboardF13: RFBKeys.printScreen, .keyboardInsert: RFBKeys.insert,
    ]
}

private extension CGFloat {
    func clamped(_ low: CGFloat, _ high: CGFloat) -> CGFloat { Swift.min(Swift.max(self, low), Swift.max(low, high)) }
}

/// The keys above the keyboard: esc, tab, the modifiers (held for the next
/// key), arrows, copy and paste.
final class ScreenKeyRow: UIInputView {
    private weak var canvas: ScreenCanvasView?
    private var modifierButtons: [(UInt32, UIButton)] = []

    private let stack = UIStackView()
    /// When the Windows key was armed: a second tap soon after sends it alone (Start).
    private var windowsArmedAt: TimeInterval = 0
    /// How soon a second tap on the Windows key must come to open Start.
    private static let doubleTap: TimeInterval = 0.35

    init(canvas: ScreenCanvasView, windows: Bool = false) {
        self.canvas = canvas
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 46), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleWidth
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -4),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        build(Self.keys(windows: windows), windows: windows)
    }

    /// The row for a Mac, or for a PC.
    func rebuild(windows: Bool) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        modifierButtons = []
        build(Self.keys(windows: windows), windows: windows)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 46) }

    private enum Key {
        case keysym(String, UInt32, accessibility: String)
        case symbol(String, UInt32, accessibility: String)
        case modifier(String, UInt32, accessibility: String)
        /// The Mac's Fn (globe) key: down while it's touched, as a real key.
        case function
        /// A PC's Windows key: a tap holds it for the next key; a second tap right after opens Start.
        case windowsKey
        case copy
        case paste
    }

    private static func keys(windows: Bool) -> [Key] {
        let arrows: [Key] = [
            .symbol("arrow.left", RFBKeys.left, accessibility: "Left arrow"),
            .symbol("arrow.up", RFBKeys.up, accessibility: "Up arrow"),
            .symbol("arrow.down", RFBKeys.down, accessibility: "Down arrow"),
            .symbol("arrow.right", RFBKeys.right, accessibility: "Right arrow"),
        ]
        let first: [Key] = [.keysym("esc", RFBKeys.escape, accessibility: "Escape"), .keysym("tab", RFBKeys.tab, accessibility: "Tab")]
        let modifiers: [Key] = windows
            ? [.modifier("ctrl", RFBKeys.control, accessibility: "Control"), .modifier("alt", RFBKeys.alt, accessibility: "Alt"), .windowsKey]
            : [.modifier("⌃", RFBKeys.control, accessibility: "Control"), .modifier("⌥", RFBKeys.option, accessibility: "Option"),
               .modifier("⌘", RFBKeys.command, accessibility: "Command"), .function]
        return first + modifiers + arrows + [.copy, .paste]
    }

    private func build(_ keys: [Key], windows: Bool) {
        let host = windows ? "the PC" : "the Mac"
        for key in keys {
            if case .paste = key {
                PasteKey(background: PasteKey.keyColor, label: "Paste on \(host)") { [weak self] providers in
                    Task { @MainActor in
                        guard let text = await PasteKey.text(from: providers) else { return }
                        self?.canvas?.forgetTyped()
                        self?.canvas?.onPaste?(text)
                    }
                }.add(to: stack)
                continue
            }
            let button = UIButton(configuration: Self.configuration(key, selected: false))
            switch key {
            case let .keysym(_, keysym, accessibility), let .symbol(_, keysym, accessibility):
                button.accessibilityLabel = accessibility
                button.addAction(UIAction { [weak self] _ in
                    UIDevice.current.playInputClick()
                    guard let canvas = self?.canvas else { return }
                    canvas.forgetTyped()
                    canvas.onKey?(keysym, canvas.takeModifiers())
                }, for: .touchUpInside)
            case let .modifier(_, keysym, accessibility):
                button.accessibilityLabel = accessibility
                modifierButtons.append((keysym, button))
                button.addAction(UIAction { [weak self] _ in
                    guard let canvas = self?.canvas else { return }
                    if let index = canvas.heldModifiers.firstIndex(of: keysym) {
                        canvas.heldModifiers.remove(at: index)
                    } else {
                        canvas.heldModifiers.append(keysym)
                    }
                    self?.update()
                }, for: .touchUpInside)
            case .function:
                button.accessibilityLabel = "Function"
                button.accessibilityHint = "Held on the Mac while you hold it here"
                button.addAction(UIAction { [weak self] _ in
                    UIDevice.current.playInputClick()
                    self?.canvas?.onFunction?(true)
                }, for: .touchDown)
                button.addAction(UIAction { [weak self] _ in self?.canvas?.onFunction?(false) },
                                 for: [.touchUpInside, .touchUpOutside, .touchCancel])
            case .windowsKey:
                button.accessibilityLabel = "Windows key"
                button.accessibilityHint = "Held for the next key. Double-tap for Start."
                modifierButtons.append((RFBKeys.windows, button))
                button.addAction(UIAction { [weak self] _ in
                    guard let self, let canvas = self.canvas else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if let index = canvas.heldModifiers.firstIndex(of: RFBKeys.windows) {
                        canvas.heldModifiers.remove(at: index)
                        // Right after arming it: the key alone, which opens Start. Later: only let go.
                        if now - self.windowsArmedAt <= Self.doubleTap {
                            UIDevice.current.playInputClick()
                            canvas.forgetTyped()
                            canvas.onKey?(RFBKeys.windows, [])
                        }
                    } else {
                        canvas.heldModifiers.append(RFBKeys.windows)
                        self.windowsArmedAt = now
                    }
                    self.update()
                }, for: .touchUpInside)
            case .copy:
                button.accessibilityLabel = "Copy from \(host) to this \(ThisDevice.name)"
                button.addAction(UIAction { [weak self] _ in self?.canvas?.onCopy?() }, for: .touchUpInside)
            case .paste: break   // `PasteKey`, above
            }
            stack.addArrangedSubview(button)
        }
    }

    /// Shows which modifiers are held.
    func update() {
        let held = canvas?.heldModifiers ?? []
        for (keysym, button) in modifierButtons {
            if keysym == RFBKeys.windows {
                button.configuration = Self.configuration(.windowsKey, selected: held.contains(keysym))
                continue
            }
            guard let title = button.configuration?.title else { continue }
            button.configuration = Self.configuration(.modifier(title, keysym, accessibility: ""), selected: held.contains(keysym))
        }
    }

    private static func configuration(_ key: Key, selected: Bool) -> UIButton.Configuration {
        let tint = UIColor(PTTheme.accentEnd)
        var config = selected ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = selected ? tint : tint.withAlphaComponent(0.14)
        config.baseForegroundColor = selected ? .white : tint
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        config.titleLineBreakMode = .byClipping
        func title(_ text: String) {
            config.title = text
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
                return attributes
            }
        }
        func symbol(_ name: String) {
            config.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        }
        switch key {
        case let .keysym(text, _, _), let .modifier(text, _, _): title(text)
        case let .symbol(name, _, _): symbol(name)
        case .function: title("fn")
        case .windowsKey: title("⊞")
        case .copy: symbol("doc.on.doc")
        case .paste: symbol("doc.on.clipboard")
        }
        return config
    }
}

/// A display link's target that doesn't keep the canvas alive.
private final class WeakTarget: NSObject {
    weak var canvas: ScreenCanvasView?
    init(_ canvas: ScreenCanvasView) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { return link.invalidate() }
        canvas.momentumTick(link)
    }
}

extension ScreenKeyRow: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// SwiftUI wrapper: feeds frames in, routes input to the model, and shows or
/// hides the keyboard.
struct ScreenCanvas: UIViewRepresentable {
    @ObservedObject var model: ScreenModel
    var mode: ScreenTouchMode
    @Binding var keyboard: Bool

    func makeUIView(context: Context) -> ScreenCanvasView {
        let view = ScreenCanvasView(frame: .zero)
        view.onPointer = { [weak model, weak view] point, buttons in
            if !buttons.isEmpty { view?.forgetTyped() }
            model?.pointer(at: point, buttons: buttons)
        }
        view.onClick = { [weak model, weak view] point, button in
            view?.forgetTyped()
            model?.click(at: point, button: button)
        }
        view.onScroll = { [weak model] point, delta, notch in model?.scroll(at: point, by: delta, notch: notch) }
        view.onScrollEnded = { [weak model] in model?.scrollEnded() }
        view.onNeedsKeyframe = { [weak model] in model?.videoNeedsKeyframe() }
        model.onVideoFrame = { [weak view] sample in view?.enqueue(sample) ?? false }
        // A new display (first, or remade) can't use the frames in between: start it from a keyframe.
        model.videoNeedsKeyframe()
        view.onKey = { [weak model] keysym, modifiers in model?.key(keysym, modifiers: modifiers) }
        view.onText = { [weak model] text, modifiers in model?.type(text, modifiers: modifiers) }
        view.onFunction = { [weak model] down in model?.function(down) }
        // The menus' paste and desktop moves go by the model, not this view.
        model.onCaretMayMove = { [weak view] in view?.forgetTyped() }
        view.onPaste = { [weak model] text in model?.paste(text) }
        view.onCopy = { [weak model] in model?.copyFromMac() }
        view.onSpace = { [weak model] action in model?.perform(action) }
        view.onViewPixels = { [weak model] size in model?.viewPixelsChanged(size) }
        view.onGesture = { [weak model] gesture, phase, value in model?.gesture(gesture, phase: phase, value: value) }
        model.onMacPointer = { [weak view] point, onScreen in view?.macPointer(at: point, onScreen: onScreen) }
        model.onPointerShape = { [weak view] image, size, hotSpot in view?.setPointerShape(image, size: size, hotSpot: hotSpot) }
        // What the Mac said before this canvas was made: the pointer's look comes once, as the view starts.
        view.show(model.image, size: model.screenSize)
        view.windowsKeys = model.windowsView
        if let shape = model.pointerShape { view.setPointerShape(shape.image, size: shape.size, hotSpot: shape.hotSpot) }
        if let pointer = model.macPointer { view.macPointer(at: pointer.point, onScreen: pointer.onScreen) }
        model.onFrame = { [weak view] image in view?.show(image, size: CGSize(width: image.width, height: image.height)) }
        return view
    }

    func updateUIView(_ view: ScreenCanvasView, context: Context) {
        view.show(model.image, size: model.screenSize)
        if view.mode != mode { view.mode = mode }
        view.pinchToMac = model.pinchesMac
        if view.windowsKeys != model.windowsView { view.windowsKeys = model.windowsView }
        guard keyboard != view.isFirstResponder else { return }
        // After this update, not inside it: changing the first responder makes SwiftUI read
        // its graph again (focus), and doing that mid-update hung the app in landscape.
        DispatchQueue.main.async { [keyboard] in
            if keyboard, !view.isFirstResponder {
                _ = view.becomeFirstResponder()
            } else if !keyboard, view.isFirstResponder {
                _ = view.resignFirstResponder()
            }
        }
    }

    static func dismantleUIView(_ view: ScreenCanvasView, coordinator: ()) {
        _ = view.resignFirstResponder()
    }
}

/// Sees every finger come down and lift. It recognizes nothing and stands in no other
/// recognizer's way, so it is told about touches the others have already claimed.
private final class FingerWatcher: UIGestureRecognizer {
    /// A finger came down; how many are down now.
    var onDown: ((Int) -> Void)?
    /// The last of them lifted, or the touches were taken away.
    var onAllUp: (() -> Void)?
    private var down = Set<UITouch>()

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches where down.insert(touch).inserted { onDown?(down.count) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches) }

    private func lifted(_ touches: Set<UITouch>) {
        guard !down.isEmpty else { return }
        down.subtract(touches)
        guard down.isEmpty else { return }
        onAllUp?()
        state = .failed
    }

    /// Turned off, or its view gone, with fingers still down.
    override func reset() {
        super.reset()
        guard !down.isEmpty else { return }
        down.removeAll()
        onAllUp?()
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
