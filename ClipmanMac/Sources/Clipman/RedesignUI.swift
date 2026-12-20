import AppKit

/// Quiet, low-saturation palette shared by the redesigned first-level main-window views
/// (Devices, Transfers, Settings). Mirrors the Windows redesign palette.
enum RedesignTheme {
    static let background = NSColor(srgbRed: 242 / 255, green: 244 / 255, blue: 241 / 255, alpha: 1)
    static let surface = NSColor.white
    static let surfaceMuted = NSColor(srgbRed: 247 / 255, green: 249 / 255, blue: 246 / 255, alpha: 1)
    static let ink = NSColor(srgbRed: 29 / 255, green: 39 / 255, blue: 35 / 255, alpha: 1)
    static let inkSecondary = NSColor(srgbRed: 85 / 255, green: 97 / 255, blue: 91 / 255, alpha: 1)
    static let inkMuted = NSColor(srgbRed: 138 / 255, green: 148 / 255, blue: 142 / 255, alpha: 1)
    static let line = NSColor(srgbRed: 227 / 255, green: 232 / 255, blue: 227 / 255, alpha: 1)
    static let accent = NSColor(srgbRed: 63 / 255, green: 111 / 255, blue: 95 / 255, alpha: 1)
    static let accentStrong = NSColor(srgbRed: 51 / 255, green: 92 / 255, blue: 78 / 255, alpha: 1)
    static let accentSoft = NSColor(srgbRed: 230 / 255, green: 240 / 255, blue: 236 / 255, alpha: 1)
    static let warning = NSColor(srgbRed: 154 / 255, green: 100 / 255, blue: 24 / 255, alpha: 1)
    static let warningSoft = NSColor(srgbRed: 250 / 255, green: 241 / 255, blue: 225 / 255, alpha: 1)
    static let warningLine = NSColor(srgbRed: 226 / 255, green: 201 / 255, blue: 162 / 255, alpha: 1)
    static let danger = NSColor(srgbRed: 164 / 255, green: 73 / 255, blue: 61 / 255, alpha: 1)
    static let dangerSoft = NSColor(srgbRed: 248 / 255, green: 234 / 255, blue: 231 / 255, alpha: 1)
    static let online = NSColor(srgbRed: 63 / 255, green: 154 / 255, blue: 106 / 255, alpha: 1)
    static let offline = NSColor(srgbRed: 185 / 255, green: 193 / 255, blue: 188 / 255, alpha: 1)
    static let mutedChip = NSColor(srgbRed: 237 / 255, green: 240 / 255, blue: 237 / 255, alpha: 1)
    static let imageChip = NSColor(srgbRed: 234 / 255, green: 242 / 255, blue: 251 / 255, alpha: 1)
    static let imageChipText = NSColor(srgbRed: 60 / 255, green: 101 / 255, blue: 150 / 255, alpha: 1)
    static let videoChip = NSColor(srgbRed: 245 / 255, green: 238 / 255, blue: 244 / 255, alpha: 1)
    static let videoChipText = NSColor(srgbRed: 138 / 255, green: 86 / 255, blue: 128 / 255, alpha: 1)
    static let progressTrack = NSColor(srgbRed: 230 / 255, green: 234 / 255, blue: 231 / 255, alpha: 1)
}

enum RedesignButtonStyle {
    case primary
    case secondary
    case ghostDanger
}

@MainActor
func redesignLabel(
    _ text: String,
    size: CGFloat = 13,
    weight: NSFont.Weight = .regular,
    color: NSColor = RedesignTheme.inkSecondary,
    wrapping: Bool = false
) -> NSTextField {
    let label = wrapping ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.isSelectable = false
    label.isEditable = false
    label.lineBreakMode = wrapping ? .byWordWrapping : .byTruncatingTail
    if wrapping {
        label.maximumNumberOfLines = 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
    } else {
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    }
    return label
}

@MainActor
func redesignButton(
    _ title: String,
    style: RedesignButtonStyle = .secondary,
    target: AnyObject?,
    action: Selector?
) -> NSButton {
    let button = NSButton(title: title, target: target, action: action)
    button.bezelStyle = .rounded
    button.controlSize = .regular
    switch style {
    case .primary:
        button.bezelColor = RedesignTheme.accent
        button.contentTintColor = .white
        button.setAccessibilityLabel(title)
    case .secondary:
        button.controlSize = .regular
        button.setAccessibilityLabel(title)
    case .ghostDanger:
        button.isBordered = false
        button.contentTintColor = RedesignTheme.danger
        button.setAccessibilityLabel(title)
    }
    button.setContentCompressionResistancePriority(.required, for: .horizontal)
    return button
}

@MainActor
final class RedesignFlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class RedesignCardView: NSView {
    var fillColor: NSColor = RedesignTheme.surface {
        didSet { needsDisplay = true }
    }
    var outlineColor: NSColor = RedesignTheme.line {
        didSet { needsDisplay = true }
    }
    var cornerRadius: CGFloat = 14 {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fillColor.cgColor
        layer?.borderColor = outlineColor.cgColor
        layer?.borderWidth = 1
        layer?.cornerRadius = cornerRadius
    }
}

/// Card with a vertical stack inset from its edges, so rows size themselves from their content.
@MainActor
class RedesignCardStackView: NSView {
    let card = RedesignCardView()
    let stack = NSStackView()

    init(
        insets: NSEdgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16),
        spacing: CGFloat = 8,
        fillColor: NSColor = RedesignTheme.surface,
        outlineColor: NSColor = RedesignTheme.line,
        cornerRadius: CGFloat = 14
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        card.fillColor = fillColor
        card.outlineColor = outlineColor
        card.cornerRadius = cornerRadius
        addSubview(card)
        card.pin(to: self)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: insets.left),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -insets.right),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: insets.top),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -insets.bottom)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addFullWidth(_ view: NSView, spacingAfter: CGFloat? = nil) {
        stack.addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let spacingAfter {
            stack.setCustomSpacing(spacingAfter, after: view)
        }
    }
}

@MainActor
final class RedesignChipView: NSView {
    private let label: NSTextField

    init(text: String, foreground: NSColor, background: NSColor) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        layer?.cornerRadius = 9
        layer?.masksToBounds = true
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = foreground
        label.isSelectable = false
        label.isEditable = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2)
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setText(_ text: String) {
        label.stringValue = text
        setAccessibilityLabel(text)
    }
}

/// Scroll view whose document is a flipped view holding a vertical stack pinned to the visible
/// width. Adding a view with ``addFullWidth`` makes it stretch with the window.
@MainActor
final class RedesignScrollStack: NSView {
    let scrollView = NSScrollView()
    let stack = NSStackView()

    init(
        top: CGFloat = 20,
        left: CGFloat = 28,
        bottom: CGFloat = 18,
        right: CGFloat = 28,
        spacing: CGFloat = 12
    ) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        addSubview(scrollView)
        scrollView.pin(to: self)

        let document = RedesignFlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = document

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            document.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            document.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: left),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -right),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: top),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -bottom)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @discardableResult
    func addFullWidth(_ view: NSView, spacingAfter: CGFloat? = nil) -> NSView {
        stack.addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        if let spacingAfter {
            stack.setCustomSpacing(spacingAfter, after: view)
        }
        return view
    }

    @discardableResult
    func addIntrinsic(_ view: NSView, spacingAfter: CGFloat? = nil) -> NSView {
        stack.addArrangedSubview(view)
        if let spacingAfter {
            stack.setCustomSpacing(spacingAfter, after: view)
        }
        return view
    }

    func removeAll() {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }
}

extension NSView {
    func pin(to other: NSView, insets: NSEdgeInsets = NSEdgeInsets()) {
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: other.leadingAnchor, constant: insets.left),
            trailingAnchor.constraint(equalTo: other.trailingAnchor, constant: -insets.right),
            topAnchor.constraint(equalTo: other.topAnchor, constant: insets.top),
            bottomAnchor.constraint(equalTo: other.bottomAnchor, constant: -insets.bottom)
        ])
    }
}

extension NSStackView {
    func addFullWidthArrangedSubview(_ view: NSView) {
        addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }

    static func horizontal(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .centerY) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = spacing
        stack.alignment = alignment
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    static func vertical(_ views: [NSView], spacing: CGFloat = 8, alignment: NSLayoutConstraint.Attribute = .leading) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = spacing
        stack.alignment = alignment
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }
}

@MainActor
func redesignSpacer() -> NSView {
    let spacer = NSView()
    spacer.translatesAutoresizingMaskIntoConstraints = false
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return spacer
}

@MainActor
func redesignSwitch(isOn: Bool, target: AnyObject?, action: Selector?, accessibilityLabel: String, contextHelp: String) -> NSSwitch {
    let toggle = NSSwitch()
    toggle.state = isOn ? .on : .off
    toggle.target = target
    toggle.action = action
    toggle.translatesAutoresizingMaskIntoConstraints = false
    toggle.setAccessibilityLabel(accessibilityLabel)
    toggle.setContextHelp(contextHelp)
    return toggle
}

@MainActor
func redesignLineLabel(_ text: String, wrappingWidth: CGFloat? = nil) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: 12)
    label.textColor = RedesignTheme.inkSecondary
    label.maximumNumberOfLines = 0
    label.isSelectable = false
    label.isEditable = false
    if let wrappingWidth {
        label.preferredMaxLayoutWidth = wrappingWidth
    }
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}
