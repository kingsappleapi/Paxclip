import AppKit
import ClipmanCore
import Foundation

/// Lists paired devices, lets the user choose the preferred target or remove trust.
final class FileTransferDevicesWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let service: FileTransferService
    private var devices: [FileTransferPairedDevice] = []
    private let tableView = NSTableView()
    private let refreshButton = NSButton(title: Localization.t("Refresh"), target: nil, action: nil)
    private let preferredButton = NSButton(title: Localization.t("Make Preferred"), target: nil, action: nil)
    private let removeButton = NSButton(title: Localization.t("Remove Device"), target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    init(service: FileTransferService) {
        self.service = service
        let window = NSWindow(
            contentRect: NSRect(x: 220, y: 240, width: 720, height: 380),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paired Paxclip Devices")
        super.init(window: window)
        buildUI()
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let root = NSStackView()
        root.orientation = .vertical
        root.spacing = 10
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            root.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16)
        ])

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        tableView.headerView = NSTableHeaderView()
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        for (identifier, title, width) in [
            ("name", "Device", 170),
            ("address", "Address", 150),
            ("port", "Port", 70),
            ("paired", "Paired", 120),
            ("lastSeen", "Last Seen", 130),
            ("preferred", "Preferred", 80)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = CGFloat(width)
            column.sortDescriptorPrototype = NSSortDescriptor(key: identifier, ascending: true)
            tableView.addTableColumn(column)
        }
        scroll.documentView = tableView
        root.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        let buttons = NSStackView(views: [refreshButton, preferredButton, removeButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        root.addArrangedSubview(buttons)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.setAccessibilityLabel(Localization.t("Paired device status"))
        root.addArrangedSubview(statusLabel)

        refreshButton.target = self
        refreshButton.action = #selector(refresh)
        refreshButton.bezelStyle = .rounded
        preferredButton.target = self
        preferredButton.action = #selector(makePreferred)
        preferredButton.bezelStyle = .rounded
        removeButton.target = self
        removeButton.action = #selector(removeDevice)
        removeButton.bezelStyle = .rounded
        updateButtonState()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refresh()
    }

    @objc private func refresh() {
        devices = service.pairedDevices.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        tableView.reloadData()
        updateButtonState()
        if devices.isEmpty {
            statusLabel.stringValue = Localization.t("No paired devices yet. Use Pair a Device… to add one.")
        } else {
            statusLabel.stringValue = Localization.format("{0} paired device(s). Copies go to the preferred device unless “Send copies to every paired device” is on.", devices.count)
        }
    }

    private func selectedDevice() -> FileTransferPairedDevice? {
        let row = tableView.selectedRow
        guard row >= 0, row < devices.count else { return nil }
        return devices[row]
    }

    private func updateButtonState() {
        let hasSelection = tableView.selectedRow >= 0 && tableView.selectedRow < devices.count
        preferredButton.isEnabled = hasSelection
        removeButton.isEnabled = hasSelection
    }

    @objc private func makePreferred() {
        guard let device = selectedDevice() else { return }
        do {
            try service.setPreferredDevice(deviceID: device.deviceID)
            statusLabel.stringValue = Localization.format("{0} is now the preferred device.", device.name)
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    @objc private func removeDevice() {
        guard let device = selectedDevice() else { return }
        let alert = NSAlert()
        alert.messageText = Localization.format("Remove {0}?", device.name)
        alert.informativeText = Localization.t("The other device must pair again before it can send files to this Mac.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Remove"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try service.forgetDevice(deviceID: device.deviceID)
            statusLabel.stringValue = Localization.format("Removed {0}.", device.name)
            refresh()
        } catch {
            statusLabel.stringValue = error.localizedDescription
        }
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        devices.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < devices.count else { return nil }
        let device = devices[row]
        switch tableColumn?.identifier.rawValue {
        case "name": return device.name
        case "address": return device.address
        case "port": return device.port > 0 ? "\(device.port)" : ""
        case "paired": return Self.formatUnixMs(device.pairedUnixMs)
        case "lastSeen": return Self.formatUnixMs(device.lastSeenUnixMs)
        case "preferred": return device.preferred ? "Yes" : ""
        default: return nil
        }
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let descriptor = tableView.sortDescriptors.first else { return }
        devices.sort { lhs, rhs in
            let result: ComparisonResult
            switch descriptor.key ?? "" {
            case "address": result = lhs.address.compare(rhs.address)
            case "port": result = lhs.port < rhs.port ? .orderedAscending : lhs.port > rhs.port ? .orderedDescending : .orderedSame
            case "paired": result = lhs.pairedUnixMs < rhs.pairedUnixMs ? .orderedAscending : lhs.pairedUnixMs > rhs.pairedUnixMs ? .orderedDescending : .orderedSame
            case "lastSeen": result = lhs.lastSeenUnixMs < rhs.lastSeenUnixMs ? .orderedAscending : lhs.lastSeenUnixMs > rhs.lastSeenUnixMs ? .orderedDescending : .orderedSame
            case "preferred": result = (lhs.preferred ? 1 : 0) < (rhs.preferred ? 1 : 0) ? .orderedAscending : (lhs.preferred ? 1 : 0) > (rhs.preferred ? 1 : 0) ? .orderedDescending : .orderedSame
            default: result = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            }
            return descriptor.ascending ? result == .orderedAscending : result == .orderedDescending
        }
        tableView.reloadData()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateButtonState()
    }

    private static func formatUnixMs(_ unixMs: Int64) -> String {
        guard unixMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
