import AppKit
import ClipmanCore
import Foundation

/// One selectable target in the direct-send picker (ADR-008): a paired device, or a nearby peer
/// that advertises the `file-transfer/2` offer capability without being paired yet.
struct FileTransferSendTarget: Equatable {
    let deviceID: String
    let name: String
    let address: String
    let port: Int
    let isPaired: Bool
    let preferred: Bool
    let lastSeenUnixMs: Int64

    /// The service refuses offers to a target without an address, so the picker does too.
    var hasAddress: Bool { !address.isEmpty && port > 0 }
}

/// The explicit "send files to a chosen device" flow. The user picks the target first, then the
/// files (implementation prompt L6). An unpaired target while the unpaired switch is off is
/// stopped here with a readable message instead of failing after the user already chose files;
/// there is never a silent fallback to the v1 clipboard path.
final class FileTransferSendWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let service: FileTransferService
    private let allowsUnpairedOffers: () -> Bool
    private let onSend: ([URL], FileTransferSendTarget) -> Void
    private var targets: [FileTransferSendTarget] = []
    private let tableView = NSTableView()
    private let refreshButton = NSButton(title: Localization.t("Refresh"), target: nil, action: nil)
    private let sendButton = NSButton(title: Localization.t("Choose Files..."), target: nil, action: nil)
    private let closeButton = NSButton(title: Localization.t("Close"), target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    init(
        service: FileTransferService,
        allowsUnpairedOffers: @escaping () -> Bool,
        onSend: @escaping ([URL], FileTransferSendTarget) -> Void
    ) {
        self.service = service
        self.allowsUnpairedOffers = allowsUnpairedOffers
        self.onSend = onSend
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 260, width: 760, height: 400),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Send Files to a Device")
        super.init(window: window)
        buildUI()
        refreshTargets()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Target list

    /// Merges paired devices with discovered peers that advertise direct send. A paired entry wins
    /// over the discovery record for the same device id, and peers without an id or the `offer`
    /// capability cannot be addressed so they are left out.
    static func makeTargets(
        paired: [FileTransferPairedDevice],
        peers: [FileTransferDiscoveredPeer]
    ) -> [FileTransferSendTarget] {
        var merged: [FileTransferSendTarget] = paired.map { device in
            FileTransferSendTarget(
                deviceID: device.deviceID,
                name: device.name,
                address: device.address,
                port: device.port,
                isPaired: true,
                preferred: device.preferred,
                lastSeenUnixMs: device.lastSeenUnixMs
            )
        }
        for peer in peers where peer.supportsDirectSend && !peer.deviceID.isEmpty {
            let known = merged.contains {
                $0.deviceID.caseInsensitiveCompare(peer.deviceID) == .orderedSame
            }
            guard !known else { continue }
            merged.append(
                FileTransferSendTarget(
                    deviceID: peer.deviceID,
                    name: peer.name.isEmpty ? "Paxclip device" : peer.name,
                    address: peer.address,
                    port: peer.port,
                    isPaired: false,
                    preferred: false,
                    lastSeenUnixMs: peer.lastSeenUnixMs
                )
            )
        }
        return merged.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @objc func refreshTargets() {
        targets = Self.makeTargets(paired: service.pairedDevices, peers: service.discoveredPeers())
        tableView.reloadData()
        updateButtonState()
        if targets.isEmpty {
            statusLabel.stringValue = Localization.t("No Paxclip devices found. Pair one with “Pair a Device…” in the File Transfer menu, and make sure both devices are on the same network.")
        } else if targets.contains(where: { !$0.isPaired }) {
            statusLabel.stringValue = allowsUnpairedOffers()
                ? "Select a device and choose what to send. Devices marked “Not paired” still ask this Mac before accepting anything."
                : "Select a device and choose what to send. Devices marked “Not paired” need pairing or the unpaired switch in File transfer preferences."
        } else {
            statusLabel.stringValue = Localization.t("Select a device and choose what to send. The recipient must accept before anything is transferred.")
        }
    }

    // MARK: - UI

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
            ("name", "Device", 180),
            ("address", "Address", 150),
            ("port", "Port", 70),
            ("status", "Status", 110),
            ("lastSeen", "Last Seen", 130),
            ("preferred", "Preferred", 80)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = CGFloat(width)
            tableView.addTableColumn(column)
        }
        scroll.documentView = tableView
        root.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        let buttons = NSStackView(views: [refreshButton, sendButton, closeButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        root.addArrangedSubview(buttons)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.setAccessibilityLabel(Localization.t("Direct send target status"))
        root.addArrangedSubview(statusLabel)

        refreshButton.target = self
        refreshButton.action = #selector(refreshTargets)
        refreshButton.bezelStyle = .rounded
        sendButton.target = self
        sendButton.action = #selector(chooseFiles)
        sendButton.bezelStyle = .rounded
        closeButton.target = self
        closeButton.action = #selector(closeWindow)
        closeButton.bezelStyle = .rounded
        updateButtonState()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refreshTargets()
    }

    @objc private func closeWindow() {
        window?.close()
    }

    private func selectedTarget() -> FileTransferSendTarget? {
        let row = tableView.selectedRow
        guard row >= 0, row < targets.count else { return nil }
        return targets[row]
    }

    private func updateButtonState() {
        let target = selectedTarget()
        sendButton.isEnabled = target?.hasAddress ?? false
    }

    @objc private func chooseFiles() {
        guard let target = selectedTarget() else { return }
        guard target.hasAddress else {
            presentWarning(
                title: Localization.t("No Reachable Address"),
                message: "\(target.name) has no reachable address right now. Make sure it is online and press Refresh."
            )
            return
        }
        if !target.isPaired && !allowsUnpairedOffers() {
            presentWarning(
                title: Localization.t("Device Not Paired"),
                message: "\(target.name) is not paired with this Mac, and sending to unpaired devices is turned off. Pair it in File transfer settings, or turn on “Ask before receiving files from devices that are not paired”."
            )
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = Localization.t("Send")
        panel.message = "Choose files or folders to send to \(target.name)."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        statusLabel.stringValue = Localization.format("Waiting for {0} to accept…", target.name)
        onSend(panel.urls, target)
    }

    private func presentWarning(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("OK"))
        alert.runModal()
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        targets.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < targets.count else { return nil }
        let target = targets[row]
        switch tableColumn?.identifier.rawValue {
        case "name": return target.name
        case "address": return target.address
        case "port": return target.port > 0 ? "\(target.port)" : ""
        case "status": return target.isPaired ? "Paired" : "Not paired"
        case "lastSeen": return Self.formatUnixMs(target.lastSeenUnixMs)
        case "preferred": return target.preferred ? "Yes" : ""
        default: return nil
        }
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
