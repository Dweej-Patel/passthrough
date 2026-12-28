import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SwiftTerm
import PassthroughCore
import PassthroughUI

/// The terminal's colors and type, matched to the rest of the app.
enum TerminalStyle {
    /// `PTBackground`'s dark base.
    static let background = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1)
    static let foreground = UIColor(white: 0.9, alpha: 1)
    static let font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    static func color(_ hex: String?) -> UIColor? {
        guard let hex, let rgb = ShellTheme.rgb(hex) else { return nil }
        return UIColor(red: CGFloat(rgb.red) / 255, green: CGFloat(rgb.green) / 255, blue: CGFloat(rgb.blue) / 255, alpha: 1)
    }
}

/// Text from the Mac (its shell's copies, what Screen copies on it) on
/// this iPhone's clipboard: kept off Universal Clipboard, so other devices
/// never see it, and gone after two minutes, so it doesn't linger for every
/// app to read.
enum MacClipboard {
    static let lifetime: TimeInterval = 120

    static func put(_ text: String) {
        UIPasteboard.general.setItems([[UTType.plainText.identifier: text]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(lifetime)])
    }
}

/// An image on this iPhone's clipboard, as a file to paste into a shell:
/// PNG, JPEG, GIF or WebP as they are, anything else (a HEIC photo) as JPEG,
/// which every program reads, made smaller if it's over `RemoteShell.maxUpload`.
enum ClipboardImage {
    /// The clipboard holds an image and no text (text pastes as it always did).
    static var isWaiting: Bool { UIPasteboard.general.hasImages && !UIPasteboard.general.hasStrings }

    /// The same from the paste key, whose tap hands the clipboard's items over (`PasteKey`).
    /// nil: no image among them.
    @MainActor static func read(from providers: [NSItemProvider]) async -> Pasted? {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: UIImage.self) || $0.hasItemConformingToTypeIdentifier(UTType.webP.identifier) }) else { return nil }
        for (type, ext) in formats {
            if let data = await PasteKey.data(type, from: provider), !data.isEmpty, data.count <= RemoteShell.maxUpload {
                return .image(data, name: "image.\(ext)")
            }
        }
        guard let image = await PasteKey.load(UIImage.self, from: provider) else { return .unreadable }
        return shrunk(image).map { .image($0.data, name: $0.name) } ?? .tooLarge
    }

    enum Pasted {
        case image(Data, name: String)
        case tooLarge, unreadable
    }

    private static let formats: [(UTType, String)] = [(.png, "png"), (.jpeg, "jpg"), (.gif, "gif"), (.webP, "webp")]

    static func read() -> Pasted {
        let board = UIPasteboard.general
        for (type, ext) in formats {
            if let data = board.data(forPasteboardType: type.identifier), !data.isEmpty, data.count <= RemoteShell.maxUpload {
                return .image(data, name: "image.\(ext)")
            }
        }
        guard let image = board.image else { return .unreadable }
        return shrunk(image).map { .image($0.data, name: $0.name) } ?? .tooLarge
    }

    private static func shrunk(_ image: UIImage) -> (data: Data, name: String)? {
        if let data = image.jpegData(compressionQuality: 0.9), data.count <= RemoteShell.maxUpload { return (data, "image.jpg") }
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, 4096 / longest)
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let smaller = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = smaller.jpegData(compressionQuality: 0.8), data.count <= RemoteShell.maxUpload else { return nil }
        return (data, "image.jpg")
    }
}

/// Owns one SwiftTerm `TerminalView` and relays its input and size changes.
/// Nothing here logs what passes through it.
@MainActor
final class TerminalDriver: NSObject, ObservableObject, TerminalViewDelegate {
    let view: ShellTerminalView
    /// Bytes the user typed (keyboard or key row).
    var onInput: ((Data) -> Void)?
    /// The terminal's grid changed after its first layout.
    var onResize: ((Int, Int) -> Void)?
    /// A program on the Mac put text on this iPhone's clipboard.
    var onClipboardCopy: (() -> Void)?
    /// A paste would run as it arrives (`ShellTerminalView.confirmPaste`):
    /// call `paste` if the user says yes. Unset, it's pasted.
    var onConfirmPaste: ((_ lineBreaks: Int, _ paste: @escaping () -> Void) -> Void)?
    /// Paste found an image on the clipboard and no text (`ClipboardImage`).
    var onPasteImage: ((ClipboardImage.Pasted) -> Void)?
    /// Output being fed is a replay: the terminal's answers to queries in it
    /// (device attributes, cursor position, colors…) and clipboard writes are dropped.
    var replaying = false
    private var feeding = false
    /// Stray bytes become replacement marks, so the terminal counts the columns the shell does.
    private var utf8 = UTF8Repair()
    private var laidOut = false
    private var whenLaidOut: [(Int, Int) -> Void] = []

    init(readOnly: Bool, scrollback: Int) {
        var options = TerminalOptions.default
        options.scrollback = scrollback
        view = ShellTerminalView(frame: .zero, font: TerminalStyle.font, options: options)
        super.init()
        view.readOnly = readOnly
        view.terminalDelegate = self
        view.confirmPaste = { [weak self] lineBreaks, paste in
            guard let onConfirmPaste = self?.onConfirmPaste else { return paste() }
            onConfirmPaste(lineBreaks, paste)
        }
        view.pasteImage = { [weak self] image in self?.onPasteImage?(image) }
        view.backgroundColor = TerminalStyle.background
        view.layer.backgroundColor = TerminalStyle.background.cgColor
        view.nativeBackgroundColor = TerminalStyle.background
        view.nativeForegroundColor = TerminalStyle.foreground
        view.caretColor = UIColor(PTTheme.accentStart)
        view.selectedTextBackgroundColor = UIColor(PTTheme.accentEnd).withAlphaComponent(0.4)
        view.keyboardAppearance = .dark
        view.contentInsetAdjustmentBehavior = .never
        if readOnly {
            view.inputAccessoryView = nil
        } else {
            view.inputAccessoryView = TerminalKeyRow(terminal: view)
        }
        view.onFirstLayout = { [weak self] cols, rows in
            guard let self else { return }
            self.laidOut = true
            let pending = self.whenLaidOut
            self.whenLaidOut = []
            pending.forEach { $0(cols, rows) }
        }
    }

    /// The background the terminal draws on now, for what surrounds it.
    @Published private(set) var background = TerminalStyle.background

    /// Draws with a Mac terminal window's colours (a session started in one),
    /// or the app's own for nil and for whatever the theme leaves out.
    func apply(_ theme: ShellTheme?) {
        let background = TerminalStyle.color(theme?.background) ?? TerminalStyle.background
        view.backgroundColor = background
        view.layer.backgroundColor = background.cgColor
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = TerminalStyle.color(theme?.foreground) ?? TerminalStyle.foreground
        let palette = theme?.palette?.compactMap { hex -> SwiftTerm.Color? in
            ShellTheme.rgb(hex).map { SwiftTerm.Color(red8: UInt16($0.red), green8: UInt16($0.green), blue8: UInt16($0.blue)) }
        }
        view.installColors(palette?.count == 16 ? palette! : SwiftTerm.Color.terminalAppColors)
        if background != self.background { self.background = background }
    }

    /// Whether the terminal takes input; switchable, e.g. once its session ends.
    var readOnly: Bool { view.readOnly }

    /// Turns input on or off. Read-only drops the keyboard (it can't come back),
    /// the key row and the cursor, and ignores input; the output stays
    /// scrollable. Editable brings them back and takes the keyboard.
    func setReadOnly(_ readOnly: Bool) {
        guard readOnly != view.readOnly else { return }
        if readOnly {
            view.readOnly = true
            _ = view.resignFirstResponder()
            view.inputAccessoryView = nil
            view.controlModifier = false
            // SwiftTerm doesn't expose its caret view; a clear caret draws nothing.
            view.caretColor = .clear
        } else {
            view.readOnly = false
            view.inputAccessoryView = TerminalKeyRow(terminal: view)
            view.caretColor = UIColor(PTTheme.accentStart)
            _ = view.becomeFirstResponder()
        }
    }

    var cols: Int { view.getTerminal().cols }
    var rows: Int { view.getTerminal().rows }

    /// Runs `body` with the grid size once the view has its real size (now, if it has).
    func afterLayout(_ body: @escaping (Int, Int) -> Void) {
        if laidOut { body(cols, rows) } else { whenLaidOut.append(body) }
    }

    func feed(_ data: Data) {
        // Replies to queries are sent synchronously from inside `feed`; keystrokes never are.
        feeding = true
        view.feed(byteArray: ArraySlice(utf8.repair(data)))
        feeding = false
    }

    /// Clears the screen and scrollback, so a replay doesn't stack on old output.
    func reset() {
        // RIS, then show the cursor (RIS keeps a hidden one hidden).
        utf8.reset()
        view.feed(text: "\u{1b}c\u{1b}[?25h")
        view.clearScrollback()
        view.clearSearch()
    }

    // MARK: TerminalViewDelegate

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            guard !view.readOnly, !(feeding && replaying) else { return }
            onInput?(Data(data))
        }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated {
            guard laidOut else { return }
            onResize?(newCols, newRows)
        }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    nonisolated func bell(source: TerminalView) {}
    /// A program on the Mac copied to the clipboard (OSC 52: Claude Code, tmux,
    /// vim…). Never during a replay or in a read-only terminal; reads are never answered.
    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        MainActor.assumeIsolated {
            guard !view.readOnly, !replaying, let text = String(data: content, encoding: .utf8) else { return }
            MacClipboard.put(text)
            onClipboardCopy?()
        }
    }
    nonisolated func clipboardRead(source: TerminalView) -> Data? { nil }
    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// A `TerminalView` that reports its first real grid size, and can be made
/// read-only (it never takes the keyboard).
///
/// A vertical drag always scrolls, as a trackpad does in Terminal.app: plain
/// output scrolls the view's own scrollback; a program that asked for the
/// mouse (Claude Code, vim, htop…) gets scroll-wheel events, and one on the
/// alternate screen without the mouse (less, man) gets up/down arrows.
/// SwiftTerm would send such a program the drag as a mouse drag.
///
/// Selecting is press-and-hold, then drag, as in the Mac's screen viewer: a
/// program that asked for the mouse gets that drag as a real mouse drag, so
/// it selects (and copies) its own way; plain output gets a selection here,
/// with Copy when the finger lifts. Holding without dragging shows the menu.
final class ShellTerminalView: TerminalView {
    var readOnly = false
    var onFirstLayout: ((Int, Int) -> Void)?
    /// Asked before a paste with line breaks goes to a program that hasn't
    /// turned on bracketed paste, which would run each line as it arrives.
    var confirmPaste: ((_ lineBreaks: Int, _ paste: @escaping () -> Void) -> Void)?
    /// Paste with only an image on the clipboard: it's sent to the computer and its path pasted.
    var pasteImage: ((ClipboardImage.Pasted) -> Void)?
    private var reported = false
    private lazy var programScroll = UIPanGestureRecognizer(target: self, action: #selector(programScrolled(_:)))
    /// The session shown (all of them share this view), and what to say when a paste was meant for another.
    var pasteTarget: (() -> String?)?
    var onPasteMissed: (() -> Void)?
    /// Drag not yet sent, short of a whole line.
    private var scrollRemainder: CGFloat = 0
    private lazy var hold: UILongPressGestureRecognizer = {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.3
        return hold
    }()
    /// Where the hold began; once the finger moves from it, whether the drag goes to the program.
    private var holdStart = CGPoint.zero
    private var holdDragToProgram: Bool?
    /// The cell the program last heard the pointer at.
    private var mouseCell: (col: Int, row: Int)?

    override var canBecomeFirstResponder: Bool { !readOnly && super.canBecomeFirstResponder }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !reported, bounds.width > 0, bounds.height > 0 else { return }
        reported = true
        let terminal = getTerminal()
        onFirstLayout?(terminal.cols, terminal.rows)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if programScroll.view == nil { addGestureRecognizer(programScroll) }
        if hold.view == nil {
            // SwiftTerm's own hold (0.7 s, menu only) gives way to this one.
            for case let press as UILongPressGestureRecognizer in gestureRecognizers ?? [] { press.isEnabled = false }
            addGestureRecognizer(hold)
        }
    }

    /// The phone's clipboard, made safe to send (`TerminalPaste`): bracketed
    /// when the program asked for that, asked about first when its lines would run.
    override func paste(_ sender: Any?) {
        guard !readOnly else { return }
        if ClipboardImage.isWaiting, let pasteImage { return pasteImage(ClipboardImage.read()) }
        guard let raw = UIPasteboard.general.string else { return }
        pasteText(raw)
    }

    /// The same from the key row's paste key, with what its tap handed over: text, or an image when there is
    /// none, or a link's address (a web image comes with its own, which isn't what was copied). It can take a moment
    /// to arrive (copied on another device): only into the session it was tapped in.
    func paste(from providers: [NSItemProvider]) async {
        guard !readOnly else { return }
        let target = pasteTarget?()
        func stillThere() -> Bool {
            if pasteTarget?() == target { return true }
            onPasteMissed?()
            return false
        }
        if let text = await PasteKey.plainText(from: providers) {
            if stillThere() { pasteText(text) }
        } else if pasteImage != nil, let image = await ClipboardImage.read(from: providers) {
            if stillThere() { pasteImage?(image) }
        } else if let address = await PasteKey.address(from: providers), stillThere() {
            pasteText(address)
        }
    }

    /// Text pasted as the clipboard's is (`paste`).
    func pasteText(_ raw: String) {
        guard !readOnly else { return }
        let paste = TerminalPaste(raw)
        guard !paste.text.isEmpty else { return }
        let deliver = { [weak self] in
            guard let self, !self.readOnly else { return }
            self.send(paste.bytes(bracketed: self.getTerminal().bracketedPasteMode))
        }
        if paste.lineBreaks > 0, !getTerminal().bracketedPasteMode, let confirmPaste {
            confirmPaste(paste.lineBreaks, deliver)
        } else {
            deliver()
        }
    }

    /// The selection goes where the Mac's own copies do (`MacClipboard`):
    /// this iPhone only, for two minutes.
    override func copy(_ sender: Any?) {
        guard let text = getSelection(), !text.isEmpty else { return }
        MacClipboard.put(text)
        clearSelection()
    }

    /// Leaves out SwiftTerm's drag-as-mouse-drag; taps still reach the program as clicks.
    override func mouseModeChanged(source: Terminal) {}

    /// Whether a drag goes to the program rather than the scrollback.
    private var programTakesScroll: Bool {
        let terminal = getTerminal()
        return !readOnly && (terminal.mouseMode != .off || terminal.isCurrentBufferAlternate)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        // A held finger is selecting, not scrolling.
        if recognizer is UIPanGestureRecognizer, hold.state == .began || hold.state == .changed { return false }
        if recognizer === programScroll {
            // A drag with a selection showing moves its ends instead.
            guard programTakesScroll, !hasActiveSelection else { return false }
            let velocity = programScroll.velocity(in: self)
            return abs(velocity.y) > abs(velocity.x)
        }
        if recognizer === panGestureRecognizer && programTakesScroll { return false }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    @objc private func programScrolled(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            scrollRemainder = 0
        case .changed:
            let cell = cellSize
            scrollRemainder += recognizer.translation(in: self).y
            recognizer.setTranslation(.zero, in: self)
            let lines = Int(scrollRemainder / cell.height)
            guard lines != 0 else { return }
            scrollRemainder -= CGFloat(lines) * cell.height
            sendScroll(lines: lines, at: recognizer.location(in: self), cell: cell)
        default:
            break
        }
    }

    /// `lines` > 0: the finger moved down, bringing earlier output into view.
    private func sendScroll(lines: Int, at point: CGPoint, cell: CGSize) {
        let terminal = getTerminal()
        let up = lines > 0
        if terminal.mouseMode != .off {
            let x = point.x, y = point.y - contentOffset.y
            let col = min(max(Int(x / cell.width), 0), terminal.cols - 1)
            let row = min(max(Int(y / cell.height), 0), terminal.rows - 1)
            let flags = terminal.encodeButton(button: up ? 4 : 5, release: false, shift: false, meta: false, control: false)
            for _ in 0..<abs(lines) {
                terminal.sendEvent(buttonFlags: flags, x: col, y: row, pixelX: Int(x), pixelY: Int(y))
            }
        } else {
            let app = terminal.applicationCursor
            let key = up ? (app ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal)
                         : (app ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal)
            for _ in 0..<abs(lines) { send(key) }
        }
    }

    // MARK: Hold to select

    @objc private func held(_ recognizer: UILongPressGestureRecognizer) {
        let point = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            holdStart = point
            holdDragToProgram = nil
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            if holdDragToProgram == nil {
                guard hypot(point.x - holdStart.x, point.y - holdStart.y) > 8 else { return }
                let toProgram = !readOnly && getTerminal().mouseMode != .off
                holdDragToProgram = toProgram
                if toProgram {
                    mouseCell = nil
                    sendMouse(at: holdStart, motion: false, release: false)
                } else {
                    clearSelection()
                }
            }
            if holdDragToProgram == true {
                sendMouse(at: point, motion: true, release: false)
            } else {
                select(from: holdStart, to: point)
            }
        case .ended, .cancelled, .failed:
            if holdDragToProgram == true {
                sendMouse(at: point, motion: false, release: true)
            } else if recognizer.state == .ended {
                showStandardContextMenu(at: point)   // Copy for a selection, Paste and Select otherwise
            }
            holdDragToProgram = nil
        default:
            break
        }
    }

    /// The left button, as the program's mouse mode reports it: press, drag (only a new cell), release.
    private func sendMouse(at point: CGPoint, motion: Bool, release: Bool) {
        let terminal = getTerminal()
        let mode = terminal.mouseMode
        let cell = cellSize
        let x = point.x, y = point.y - contentOffset.y
        let col = min(max(Int(x / cell.width), 0), terminal.cols - 1)
        let row = min(max(Int(y / cell.height), 0), terminal.rows - 1)
        if motion {
            guard mode == .buttonEventTracking || mode == .anyEvent, mouseCell.map({ $0 != (col, row) }) ?? true else { return }
            let flags = terminal.encodeButton(button: 0, release: false, shift: false, meta: false, control: false)
            terminal.sendMotion(buttonFlags: flags, x: col, y: row, pixelX: Int(x), pixelY: Int(y))
        } else {
            guard mode != .off else { return }
            let flags = terminal.encodeButton(button: 0, release: release, shift: false, meta: false, control: false)
            terminal.sendEvent(buttonFlags: flags, x: col, y: row, pixelX: Int(x), pixelY: Int(y))
        }
        mouseCell = (col, row)
    }

    /// Plain output: the cells from where the hold began to the finger, in reading order.
    private func select(from start: CGPoint, to end: CGPoint) {
        let cols = getTerminal().cols
        let cell = cellSize
        func position(_ point: CGPoint) -> Position {
            Position(col: min(max(Int(point.x / cell.width), 0), cols - 1), row: max(Int(point.y / cell.height), 0))
        }
        var a = position(start), b = position(end)
        if (b.row, b.col) < (a.row, a.col) { swap(&a, &b) }
        setSelectionRange(start: a, end: b)
    }

    /// One cell, sized as SwiftTerm sizes it (its own figure isn't public).
    private var cellSize: CGSize {
        let cols = max(getTerminal().cols, 1)
        return CGSize(width: max(contentSize.width / CGFloat(cols), 1),
                      height: max(ceil(font.ascender - font.descender + font.leading), 1))
    }
}

/// SwiftUI wrapper for a driver's terminal view.
struct TerminalHost: UIViewRepresentable {
    let driver: TerminalDriver

    func makeUIView(context: Context) -> ShellTerminalView { driver.view }
    func updateUIView(_ view: ShellTerminalView, context: Context) {}

    static func dismantleUIView(_ view: ShellTerminalView, coordinator: ()) {
        _ = view.resignFirstResponder()
    }
}

// MARK: - Key row

/// The keys above the keyboard: esc, ctrl (applies to the next key typed),
/// tab, arrows (repeat while held), `|`, `~` and paste. Styled like the app's
/// bordered capsule buttons.
final class TerminalKeyRow: UIInputView {
    private weak var terminal: TerminalView?
    private var ctrlButton: UIButton?
    private var repeatTimer: Timer?
    private var repeatDelay: Timer?
    private var resetObserver: NSObjectProtocol?

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 46), inputViewStyle: .keyboard)
        allowsSelfSizing = true
        autoresizingMask = .flexibleWidth
        build()
        // SwiftTerm clears `controlModifier` once a key uses it; follow it.
        resetObserver = NotificationCenter.default.addObserver(forName: .terminalViewControlModifierReset, object: terminal, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCtrl() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let resetObserver { NotificationCenter.default.removeObserver(resetObserver) }
    }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 46) }

    private enum Key {
        case esc, ctrl, tab, left, up, down, right, pipe, tilde, paste

        var title: String? {
            switch self {
            case .esc: "esc"
            case .ctrl: "ctrl"
            case .tab: "tab"
            case .pipe: "|"
            case .tilde: "~"
            default: nil
            }
        }

        var symbol: String? {
            switch self {
            case .left: "arrow.left"
            case .up: "arrow.up"
            case .down: "arrow.down"
            case .right: "arrow.right"
            case .paste: "doc.on.clipboard"
            default: nil
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .esc: "Escape"
            case .ctrl: "Control"
            case .tab: "Tab"
            case .left: "Left arrow"
            case .up: "Up arrow"
            case .down: "Down arrow"
            case .right: "Right arrow"
            case .pipe: "Pipe"
            case .tilde: "Tilde"
            case .paste: "Paste"
            }
        }

        var repeats: Bool { self == .left || self == .up || self == .down || self == .right }
    }

    private func build() {
        let stack = UIStackView()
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
        for key in [Key.esc, .ctrl, .tab, .left, .up, .down, .right, .pipe, .tilde, .paste] {
            if key == .paste {
                PasteKey(images: true, background: PasteKey.keyColor, label: "Paste") { [weak self] providers in
                    Task { @MainActor in await (self?.terminal as? ShellTerminalView)?.paste(from: providers) }
                }.add(to: stack)
                continue
            }
            let button = makeButton(key)
            if key == .ctrl { ctrlButton = button }
            stack.addArrangedSubview(button)
        }
        updateCtrl()
    }

    private func makeButton(_ key: Key) -> UIButton {
        let button = UIButton(configuration: Self.configuration(key, selected: false))
        button.accessibilityLabel = key.accessibilityLabel
        if key.repeats {
            button.addAction(UIAction { [weak self] _ in self?.startRepeat(key) }, for: .touchDown)
            for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit] {
                button.addAction(UIAction { [weak self] _ in self?.stopRepeat() }, for: event)
            }
        } else {
            button.addAction(UIAction { [weak self] _ in self?.press(key) }, for: .touchUpInside)
        }
        return button
    }

    private static func configuration(_ key: Key, selected: Bool) -> UIButton.Configuration {
        let tint = UIColor(PTTheme.accentEnd)
        var config = selected ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = selected ? tint : tint.withAlphaComponent(0.14)
        config.baseForegroundColor = selected ? .white : tint
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        // Ten keys share the width: keep each title on one line (it never wraps to "ctr/l").
        config.titleLineBreakMode = .byClipping
        if let title = key.title {
            var text = AttributedString(title)
            text.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            config.attributedTitle = text
        }
        if let symbol = key.symbol {
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .bold))
        }
        return config
    }

    private func press(_ key: Key) {
        guard let terminal else { return }
        UIDevice.current.playInputClick()
        switch key {
        case .esc: terminal.send([0x1b])
        case .tab: terminal.send([0x09])
        case .pipe: terminal.send(txt: "|")
        case .tilde: terminal.send(txt: "~")
        case .paste: break   // `PasteKey`, in `build`
        case .ctrl:
            terminal.controlModifier.toggle()
            updateCtrl()
        case .left, .up, .down, .right:
            let app = terminal.getTerminal().applicationCursor
            let bytes: [UInt8] = switch key {
            case .left: app ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal
            case .up: app ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal
            case .down: app ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal
            default: app ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal
            }
            terminal.send(bytes)
        }
    }

    private func startRepeat(_ key: Key) {
        stopRepeat()
        press(key)
        repeatDelay = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.press(key) }
                }
            }
        }
    }

    private func stopRepeat() {
        repeatDelay?.invalidate()
        repeatTimer?.invalidate()
        repeatDelay = nil
        repeatTimer = nil
    }

    private func updateCtrl() {
        ctrlButton?.configuration = Self.configuration(.ctrl, selected: terminal?.controlModifier ?? false)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopRepeat() }
    }
}

extension TerminalKeyRow: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}
