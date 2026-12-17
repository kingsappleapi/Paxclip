import AppKit

/// One-shot, non-modal guidance shown after the first launch that has the cross-device file
/// clipboard enabled (ADR-012.1). It only explains that unpaired offers need an explicit switch;
/// it never toggles `FileTransferAllowUnpairedOffers` itself.
@MainActor
final class FileTransferUnpairedHintPanel: NSPanel, NSWindowDelegate {
    private let onOpenSettings: () -> Void
    private let onAcknowledge: () -> Void
    private var acknowledged = false

    init(
        onOpenSettings: @escaping () -> Void,
        onAcknowledge: @escaping () -> Void
    ) {
        self.onOpenSettings = onOpenSettings
        self.onAcknowledge = onAcknowledge
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 200),
            styleMask: [.titled, .closable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = Localization.t("Receiving Files From Other Devices")
        isFloatingPanel = true
        level = .floating
        isMovableByWindowBackground = true
        delegate = self
        contentView = Self.makeContentView(target: self)
    }

    /// Shows the panel without blocking the main thread and returns it so the app controller can
    /// keep it alive for the session.
    @discardableResult
    static func present(
        onOpenSettings: @escaping () -> Void,
        onAcknowledge: @escaping () -> Void
    ) -> FileTransferUnpairedHintPanel {
        let panel = FileTransferUnpairedHintPanel(onOpenSettings: onOpenSettings, onAcknowledge: onAcknowledge)
        panel.center()
        panel.orderFrontRegardless()
        return panel
    }

    private static func makeContentView(target: FileTransferUnpairedHintPanel) -> NSView {
        let message = NSTextField(wrappingLabelWithString: Localization.t("Paxclip can receive files from nearby devices that are not paired."))
        message.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        message.maximumNumberOfLines = 2

        let body = NSTextField(wrappingLabelWithString:
            Localization.t("Direct sends always wait for you to choose Save and pick a folder. The sender name comes from the other device; only its certificate pin is checked. Unpaired offers stay off until you turn them on in File transfer settings."))
        body.textColor = .secondaryLabelColor
        body.maximumNumberOfLines = 5

        let openSettings = NSButton(title: Localization.t("Open Settings"), target: target, action: #selector(openSettings))
        openSettings.bezelStyle = .rounded
        let gotIt = NSButton(title: Localization.t("Got it"), target: target, action: #selector(gotIt))
        gotIt.bezelStyle = .rounded
        gotIt.keyEquivalent = "\r"
        // Keep the safe acknowledgement on the return key; opening settings is an explicit choice.
        openSettings.keyEquivalent = ""

        let buttons = NSStackView(views: [openSettings, gotIt])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.alignment = .centerY

        let stack = NSStackView(views: [message, body, buttons])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    @objc private func openSettings() {
        acknowledge()
        onOpenSettings()
    }

    @objc private func gotIt() {
        close()
    }

    // Any way out of the panel counts as having seen it, so the hint is never repeated.
    func windowWillClose(_ notification: Notification) {
        acknowledge()
    }

    private func acknowledge() {
        guard !acknowledged else { return }
        acknowledged = true
        onAcknowledge()
    }
}
