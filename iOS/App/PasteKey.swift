import PassthroughUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A paste button that pastes at once. iOS asks "Allow Paste?" each time an app reads the clipboard
/// itself; a tap on the system's own paste control is the permission, and hands over what's there.
/// It dims by itself while the clipboard has nothing it takes.
final class PasteKey: UIView {
    private let onPaste: ([NSItemProvider]) -> Void

    /// - Parameter images: takes images too, not only text.
    init(images: Bool = false, background: UIColor, label: String, onPaste: @escaping ([NSItemProvider]) -> Void) {
        self.onPaste = onPaste
        super.init(frame: .zero)
        let accepted = UIPasteConfiguration(forAccepting: NSString.self)
        accepted.addTypeIdentifiers(forAccepting: NSURL.self)
        if images { accepted.addTypeIdentifiers(forAccepting: UIImage.self); accepted.addAcceptableTypeIdentifiers([UTType.webP.identifier]) }
        pasteConfiguration = accepted

        let look = UIPasteControl.Configuration()
        look.displayMode = .iconOnly
        look.cornerStyle = .capsule
        look.baseBackgroundColor = background
        look.baseForegroundColor = UIColor(PTTheme.accentEnd)
        let control = UIPasteControl(configuration: look)
        control.target = self
        control.accessibilityLabel = label
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor), control.trailingAnchor.constraint(equalTo: trailingAnchor),
            control.topAnchor.constraint(equalTo: topAnchor), control.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Narrower than this the system leaves it blank, and a tap does nothing.
    static let minimumWidth: CGFloat = 38

    /// The key rows' key colour: theirs is the accent at 14% over the keyboard's black. Opaque and
    /// not dynamic, as the control draws a see-through colour over one of its own, and resolves a
    /// dynamic one by the device's light or dark mode (both rows are always dark).
    static let keyColor: UIColor = {
        let tint = UIColor(PTTheme.accentEnd).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        tint.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r * 0.14, green: g * 0.14, blue: b * 0.14, alpha: 1)
    }()

    /// Puts it in a key row whose other keys share the width equally.
    func add(to stack: UIStackView) {
        stack.distribution = .fill
        let keys = stack.arrangedSubviews
        for key in keys.dropFirst() { key.widthAnchor.constraint(equalTo: keys[0].widthAnchor).isActive = true }
        stack.addArrangedSubview(self)
        let same = keys.first.map { widthAnchor.constraint(equalTo: $0.widthAnchor) }
        same?.priority = .defaultHigh
        same?.isActive = true
        widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumWidth).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func paste(itemProviders: [NSItemProvider]) { onPaste(itemProviders) }

    /// The text among what was pasted; a link that came without any is its address.
    @MainActor static func text(from providers: [NSItemProvider]) async -> String? {
        if let text = await plainText(from: providers) { return text }
        return await address(from: providers)
    }

    /// Text that was copied as text. Asked by type: NSString loads from a link too, which a copied web image comes with.
    @MainActor static func plainText(from providers: [NSItemProvider]) async -> String? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await load(NSString.self, from: provider) as String?, !text.isEmpty { return text }
        }
        return nil
    }

    @MainActor static func address(from providers: [NSItemProvider]) async -> String? {
        for provider in providers where provider.canLoadObject(ofClass: NSURL.self) {
            if let url = await load(NSURL.self, from: provider) { return url.absoluteString }
        }
        return nil
    }

    static func load<T: NSItemProviderReading>(_ type: T.Type, from provider: NSItemProvider) async -> T? {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { object, _ in done.resume(returning: object as? T) }
        }
    }

    static func data(_ type: UTType, from provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { return nil }
        return await withCheckedContinuation { done in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in done.resume(returning: data) }
        }
    }
}

/// `PasteKey` for text, in a SwiftUI bar.
struct PasteTextButton: UIViewRepresentable {
    let label: String
    /// The bar's own colour: a clear one is drawn black.
    let background: UIColor
    let onPaste: (String) -> Void

    final class Coordinator { var onPaste: (String) -> Void = { _ in } }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PasteKey {
        let coordinator = context.coordinator
        return PasteKey(background: background, label: label) { providers in
            Task { @MainActor in if let text = await PasteKey.text(from: providers) { coordinator.onPaste(text) } }
        }
    }

    func updateUIView(_ view: PasteKey, context: Context) { context.coordinator.onPaste = onPaste }

    /// As big as it's given, not the control's own size.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PasteKey, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 44, height: 44))
    }
}
