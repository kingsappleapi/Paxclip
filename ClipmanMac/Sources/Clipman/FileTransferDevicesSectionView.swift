import AppKit
import ClipmanCore
import Foundation

/// First-level Devices page. Paired devices appear as cards directly in the main window: send
/// files, choose the preferred device, remove trust, or drop files onto a card to send.
@MainActor
final class FileTransferDevicesSectionView: NSView {
    private let serviceProvider: () -> FileTransferService?
    private let onAddDevice: () -> Void
    private let onSendFiles: (FileTransferPairedDevice, [URL]) -> Void

    private let titleLabel = redesignLabel(Localization.t("Devices"), size: 22, weight: .bold, color: RedesignTheme.ink)
    private let subtitleLabel = redesignLabel(
        Localization.t("Paired devices on the same Wi‑Fi. Copy files to sync them, or send a file straight to a device."),
        size: 13,
        color: RedesignTheme.inkSecondary,
        wrapping: true
    )
    private let addButton = redesignButton(Localization.t("+  Add device"), style: .primary, target: nil, action: nil)
    private let countLabel = redesignLabel(Localization.t("Paired devices"), size: 12, weight: .semibold, color: RedesignTheme.inkSecondary)
    private let cardsScroll = RedesignScrollStack(top: 4, left: 28, bottom: 12, right: 28, spacing: 14)
    private let emptyCard = RedesignCardStackView(insets: NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24), spacing: 10)
    private let hintLabel = redesignLabel(
        Localization.t("Drag files onto a device card to send them directly; the other device must press Save first."),
        size: 11,
        color: RedesignTheme.inkMuted,
        wrapping: false
    )
    private let statusLabel = redesignLabel("", size: 11, weight: .medium, color: RedesignTheme.accentStrong, wrapping: false)
    private var lastSignature = "\u{0}"

    init(
        serviceProvider: @escaping () -> FileTransferService?,
        onAddDevice: @escaping () -> Void,
        onSendFiles: @escaping (FileTransferPairedDevice, [URL]) -> Void
    ) {
        self.serviceProvider = serviceProvider
        self.onAddDevice = onAddDevice
        self.onSendFiles = onSendFiles
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = RedesignTheme.background.cgColor
        buildUI()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override var isFlipped: Bool { true }

    private func buildUI() {
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(addButton)
        addSubview(countLabel)
        addSubview(cardsScroll)
        addSubview(emptyCard)
        addSubview(statusLabel)
        addSubview(hintLabel)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        addButton.translatesAutoresizingMaskIntoConstraints = false
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        cardsScroll.translatesAutoresizingMaskIntoConstraints = false
        emptyCard.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        addButton.target = self
        addButton.action = #selector(addDeviceClicked)
        addButton.setContextHelp(Localization.t("Open Paxclip on the other device while both are on the same Wi‑Fi, then choose Add device."))
        subtitleLabel.setAccessibilityLabel(Localization.t("Paired devices on the same Wi‑Fi. Copy files to sync them, or send a file straight to a device."))
        hintLabel.setAccessibilityLabel(Localization.t("Drag files onto a device card to send them directly; the other device must press Save first."))

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            addButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            addButton.topAnchor.constraint(equalTo: topAnchor, constant: 16),

            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: addButton.leadingAnchor, constant: -12),

            countLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            countLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),

            cardsScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardsScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardsScroll.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 2),
            cardsScroll.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -4),

            emptyCard.centerXAnchor.constraint(equalTo: centerXAnchor),
            emptyCard.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 18),
            emptyCard.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 40),
            emptyCard.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            emptyCard.bottomAnchor.constraint(lessThanOrEqualTo: hintLabel.topAnchor, constant: -18),

            hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            hintLabel.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -2),
            statusLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            statusLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])

        buildEmptyState()
    }

    private func buildEmptyState() {
        emptyCard.stack.alignment = .centerX
        let emptyTitle = redesignLabel(Localization.t("No devices are paired yet"), size: 17, weight: .bold, color: RedesignTheme.ink)
        let emptyText = redesignLabel(
            Localization.t("Open Paxclip on the other device while both are on the same Wi‑Fi, then choose Add device."),
            size: 13,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        emptyText.alignment = .center
        emptyText.widthAnchor.constraint(lessThanOrEqualToConstant: 460).isActive = true
        let emptyAdd = redesignButton(Localization.t("+  Add device"), style: .primary, target: self, action: #selector(addDeviceClicked))
        emptyCard.stack.addArrangedSubview(emptyTitle)
        emptyCard.stack.addArrangedSubview(emptyText)
        emptyCard.stack.addArrangedSubview(emptyAdd)
        emptyCard.isHidden = true
    }

    private func service() -> FileTransferService? {
        serviceProvider()
    }

    private func isDiscovered(_ deviceID: String, service: FileTransferService) -> Bool {
        service.discoveredPeers().contains {
            $0.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame
        }
    }

    private func isOnline(_ device: FileTransferPairedDevice, discovered: Bool) -> Bool {
        if discovered { return true }
        guard device.lastSeenUnixMs > 0 else { return false }
        let now = Date().timeIntervalSince1970 * 1000
        return now - Double(device.lastSeenUnixMs) < 2 * 60 * 1000
    }

    func serviceDidChange() {
        refresh()
    }

    func refresh() {
        guard let service = service() else {
            lastSignature = "unavailable"
            countLabel.stringValue = Localization.t("File transfer is unavailable in this session.")
            cardsScroll.isHidden = true
            emptyCard.isHidden = true
            addButton.isEnabled = false
            return
        }
        addButton.isEnabled = true
        let devices = service.pairedDevices.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        let peers = service.discoveredPeers()
        let signature = devices.map { device -> String in
            let discovered = peers.contains { $0.deviceID.caseInsensitiveCompare(device.deviceID) == .orderedSame }
            return "\(device.deviceID)|\(device.name)|\(device.preferred ? 1 : 0)|\(isOnline(device, discovered: discovered) ? 1 : 0)"
        }.joined(separator: ";")
        countLabel.stringValue = devices.isEmpty
            ? Localization.t("Paired devices")
            : Localization.format("Paired devices · {0}", devices.count)
        if signature == lastSignature {
            return
        }
        lastSignature = signature
        cardsScroll.removeAll()
        for rowStart in stride(from: 0, to: devices.count, by: 2) {
            let first = devices[rowStart]
            let firstCard = buildCard(first, service: service, peers: peers)
            let secondView: NSView
            if rowStart + 1 < devices.count {
                secondView = buildCard(devices[rowStart + 1], service: service, peers: peers)
            } else {
                let placeholder = NSView()
                placeholder.translatesAutoresizingMaskIntoConstraints = false
                secondView = placeholder
            }
            let row = NSStackView(views: [firstCard, secondView])
            row.orientation = .horizontal
            row.spacing = 14
            row.alignment = .top
            row.distribution = .fillEqually
            row.translatesAutoresizingMaskIntoConstraints = false
            cardsScroll.addFullWidth(row)
        }
        cardsScroll.isHidden = devices.isEmpty
        emptyCard.isHidden = !devices.isEmpty
        if devices.isEmpty {
            statusLabel.stringValue = ""
        }
    }

    private func buildCard(
        _ device: FileTransferPairedDevice,
        service: FileTransferService,
        peers: [FileTransferDiscoveredPeer]
    ) -> DeviceCardView {
        let discovered = peers.contains { $0.deviceID.caseInsensitiveCompare(device.deviceID) == .orderedSame }
        let online = isOnline(device, discovered: discovered)
        let card = DeviceCardView()
        card.onDropFiles = { [weak self] urls in
            self?.onSendFiles(device, urls)
        }

        let avatar = RedesignCardView(frame: .zero)
        avatar.cornerRadius = 11
        avatar.fillColor = RedesignTheme.surfaceMuted
        avatar.outlineColor = RedesignTheme.line
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let initialText: String = {
            let trimmed = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "?" : String(trimmed.prefix(1)).uppercased()
        }()
        let initial = redesignLabel(initialText, size: 16, weight: .bold, color: RedesignTheme.accentStrong)
        avatar.addSubview(initial)
        initial.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: 42),
            avatar.heightAnchor.constraint(equalToConstant: 42),
            initial.centerXAnchor.constraint(equalTo: avatar.centerXAnchor),
            initial.centerYAnchor.constraint(equalTo: avatar.centerYAnchor)
        ])

        let nameText = device.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Localization.t("Paired device")
            : device.name
        let nameLabel = redesignLabel(nameText, size: 15, weight: .bold, color: RedesignTheme.ink)
        nameLabel.lineBreakMode = .byTruncatingTail
        let dot = redesignLabel("●", size: 11, weight: .regular, color: online ? RedesignTheme.online : RedesignTheme.offline)
        let statusText: String
        if online {
            statusText = Localization.t("Online")
        } else if device.lastSeenUnixMs <= 0 {
            statusText = Localization.t("Not seen on this network yet")
        } else {
            statusText = Localization.format("Offline · last seen {0}", Self.formatWhen(device.lastSeenUnixMs))
        }
        let statusLabel = redesignLabel(statusText, size: 12, color: RedesignTheme.inkSecondary)
        statusLabel.lineBreakMode = .byTruncatingTail

        let statusRow = NSStackView(views: [dot, statusLabel])
        statusRow.orientation = .horizontal
        statusRow.spacing = 5
        statusRow.alignment = .centerY
        statusRow.translatesAutoresizingMaskIntoConstraints = false

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.spacing = 12
        topRow.alignment = .top
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.addArrangedSubview(avatar)
        let infoStack = NSStackView(views: [nameLabel, statusRow])
        infoStack.orientation = .vertical
        infoStack.spacing = 4
        infoStack.alignment = .leading
        infoStack.translatesAutoresizingMaskIntoConstraints = false
        topRow.addArrangedSubview(infoStack)
        if device.preferred {
            let badge = RedesignChipView(
                text: Localization.t("Preferred"),
                foreground: RedesignTheme.accentStrong,
                background: RedesignTheme.accentSoft
            )
            topRow.addArrangedSubview(redesignSpacer())
            topRow.addArrangedSubview(badge)
        } else {
            topRow.addArrangedSubview(redesignSpacer())
        }
        card.addFullWidth(topRow)

        let sendButton = redesignButton(Localization.t("Send files..."), style: .primary, target: self, action: #selector(sendFilesClicked(_:)))
        sendButton.identifier = NSUserInterfaceItemIdentifier(device.deviceID)
        sendButton.setContextHelp(Localization.t("Choose files to send directly to this device. The other device must press Save first."))
        var actionViews: [NSView] = [sendButton]
        if device.preferred {
            let current = redesignButton(Localization.t("Current preferred"), style: .secondary, target: nil, action: nil)
            current.isEnabled = false
            actionViews.append(current)
        } else {
            let prefer = redesignButton(Localization.t("Set as preferred"), style: .secondary, target: self, action: #selector(setPreferredClicked(_:)))
            prefer.identifier = NSUserInterfaceItemIdentifier(device.deviceID)
            prefer.setContextHelp(Localization.t("Copies will go to this device from now on."))
            actionViews.append(prefer)
        }
        let remove = redesignButton(Localization.t("Remove"), style: .ghostDanger, target: self, action: #selector(removeDeviceClicked(_:)))
        remove.identifier = NSUserInterfaceItemIdentifier(device.deviceID)
        remove.setContextHelp(Localization.format("Remove trust from \"{0}\"?\r\n\r\nThat device will not be able to send files here until it is paired again.", device.name))
        actionViews.append(redesignSpacer())
        actionViews.append(remove)
        let actionsRow = NSStackView(views: actionViews)
        actionsRow.orientation = .horizontal
        actionsRow.spacing = 6
        actionsRow.alignment = .centerY
        actionsRow.translatesAutoresizingMaskIntoConstraints = false
        card.addFullWidth(actionsRow)
        return card
    }

    private func device(for sender: NSView) -> FileTransferPairedDevice? {
        guard let id = sender.identifier?.rawValue, let service = service() else { return nil }
        return service.pairedDevices.first { $0.deviceID == id }
    }

    @objc private func addDeviceClicked() {
        onAddDevice()
    }

    @objc private func sendFilesClicked(_ sender: NSButton) {
        guard let device = device(for: sender) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = Localization.t("Send")
        panel.message = Localization.format("Choose files or folders to send to {0}.", device.name)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        onSendFiles(device, panel.urls)
    }

    @objc private func setPreferredClicked(_ sender: NSButton) {
        guard let device = device(for: sender), let service = service() else { return }
        do {
            try service.setPreferredDevice(deviceID: device.deviceID)
            statusLabel.stringValue = Localization.format("Copies will go to {0} from now on.", device.name)
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func removeDeviceClicked(_ sender: NSButton) {
        guard let device = device(for: sender), let service = service() else { return }
        let alert = NSAlert()
        alert.messageText = Localization.format("Remove trust from \"{0}\"?", device.name)
        alert.informativeText = Localization.t("That device will not be able to send files here until it is paired again.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Remove"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try service.forgetDevice(deviceID: device.deviceID)
            statusLabel.stringValue = Localization.format("{0} is no longer paired.", device.name)
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    private static func formatWhen(_ unixMs: Int64) -> String {
        guard unixMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000)
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// A device card that accepts dropped files and sends them straight to the paired device.
@MainActor
private final class DeviceCardView: RedesignCardStackView {
    var onDropFiles: (([URL]) -> Void)?

    init() {
        super.init(insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16), spacing: 12)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setDropHighlight(_ highlighted: Bool) {
        card.fillColor = highlighted ? RedesignTheme.accentSoft : RedesignTheme.surface
        card.outlineColor = highlighted ? RedesignTheme.accent : RedesignTheme.line
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !droppedURLs(from: sender).isEmpty else { return [] }
        setDropHighlight(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !droppedURLs(from: sender).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = droppedURLs(from: sender)
        setDropHighlight(false)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        setDropHighlight(false)
    }

    private func droppedURLs(from sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
    }
}
