import AppKit
import ClipmanCore
import Foundation

/// Recent and running file transfers: device, size, speed, state and failure reason. Mirrors the
/// desktop client's history window, including running activities above the persisted log.
final class FileTransferHistoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row {
        let transferID: String
        let when: Date
        let direction: String
        let peerName: String
        let summary: String
        let totalBytes: Int64
        let peakBytesPerSecond: Int64
        let state: String
        let errorMessage: String
        let isActivity: Bool
    }

    private let service: FileTransferService
    private var rows: [Row] = []
    private let tableView = NSTableView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let clearButton = NSButton(title: Localization.t("Clear History"), target: nil, action: nil)
    private var refreshTimer: Timer?

    init(service: FileTransferService) {
        self.service = service
        let window = NSWindow(
            contentRect: NSRect(x: 240, y: 260, width: 980, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paxclip File Transfer History")
        super.init(window: window)
        buildUI()
        window.delegate = self
        refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // The window lives as long as the app controller holds this object; windowWillClose stops
    // the timer, so there is nothing to tear down in deinit (a Timer is not Sendable).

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
            ("when", "When", 140),
            ("direction", "Direction", 90),
            ("device", "Device", 130),
            ("selection", "Selection", 240),
            ("size", "Size", 80),
            ("speed", "Speed", 80),
            ("state", "State", 110),
            ("reason", "Reason", 180)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = title
            column.width = CGFloat(width)
            tableView.addTableColumn(column)
        }
        scroll.documentView = tableView
        root.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        clearButton.target = self
        clearButton.action = #selector(clearHistory)
        clearButton.bezelStyle = .rounded
        clearButton.setAccessibilityLabel(Localization.t("Clear the transfer history"))
        clearButton.setContextHelp(Localization.t("Remove the transfer log. Received files stay in the cache and on the clipboard until they expire or are cleared there."))
        let buttons = NSStackView(views: [clearButton])
        buttons.orientation = .horizontal
        buttons.alignment = .trailing
        root.addArrangedSubview(buttons)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 2
        statusLabel.setAccessibilityLabel(Localization.t("File transfer history detail"))
        root.addArrangedSubview(statusLabel)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refresh()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    @objc private func refresh() {
        let selectedTransfer = rows.indices.contains(tableView.selectedRow) ? rows[tableView.selectedRow].transferID : nil
        rows = Self.makeRows(activities: service.activities(), history: service.recentTransfers(limit: 80))
        tableView.reloadData()
        if let selectedTransfer, let index = rows.firstIndex(where: { $0.transferID == selectedTransfer }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        if rows.isEmpty {
            statusLabel.stringValue = Localization.t("No file transfers yet. Copy files on a paired device to start one.")
        } else if tableView.selectedRow >= 0, tableView.selectedRow < rows.count {
            let row = rows[tableView.selectedRow]
            statusLabel.stringValue = "\(FileTransferManifest.formatBytes(row.totalBytes)) — \(Self.stateLabel(row.state))"
                + (row.errorMessage.isEmpty ? "" : " — \(row.errorMessage)")
        } else {
            statusLabel.stringValue = ""
        }
    }

    private static func makeRows(
        activities: [FileTransferActivitySnapshot],
        history: [FileTransferHistoryEntry]
    ) -> [Row] {
        var rows: [Row] = []
        for activity in activities where !activity.isFinished {
            rows.append(Row(
                transferID: activity.transferID,
                when: Date(timeIntervalSince1970: TimeInterval(activity.startedUnixMs) / 1000),
                direction: activity.direction,
                peerName: activity.peerName,
                summary: activity.currentEntry.isEmpty ? activity.summary : activity.currentEntry,
                totalBytes: activity.totalBytes,
                peakBytesPerSecond: 0,
                state: activity.state,
                errorMessage: activity.errorMessage,
                isActivity: true
            ))
        }
        for entry in history {
            rows.append(Row(
                transferID: entry.id,
                when: Date(timeIntervalSince1970: TimeInterval(entry.finishedUnixMs > 0 ? entry.finishedUnixMs : entry.startedUnixMs) / 1000),
                direction: entry.direction,
                peerName: entry.peerName,
                summary: entry.summary,
                totalBytes: entry.totalBytes,
                peakBytesPerSecond: entry.peakBytesPerSecond,
                state: entry.state,
                errorMessage: entry.errorMessage,
                isActivity: false
            ))
        }
        return rows
    }

    private static func stateLabel(_ wire: String) -> String {
        switch FileTransferTaskState.parse(wire) {
        case .created: return Localization.t("Waiting")
        case .offered: return Localization.t("Waiting for answer")
        case .declined: return Localization.t("Declined")
        case .manifestSent: return Localization.t("Contacting device")
        case .accepted: return Localization.t("Accepted")
        case .transferring: return Localization.t("Transferring")
        case .verifying: return Localization.t("Checking files")
        case .completed: return Localization.t("Completed")
        case .clipboardReady: return Localization.t("On the clipboard")
        case .failed: return Localization.t("Failed")
        case .cancelled: return Localization.t("Cancelled")
        case .paused: return Localization.t("Interrupted")
        case .expired: return Localization.t("Expired")
        case .waitingDownload: return Localization.t("Waiting for download")
        case .cleaned: return Localization.t("Cleared from cache")
        case nil: return wire
        }
    }

    @objc private func clearHistory() {
        let alert = NSAlert()
        alert.messageText = Localization.t("Clear the transfer history?")
        alert.informativeText = Localization.t("Received files are not deleted. Only this list is removed.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Clear History"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let removed = service.clearHistory()
        refresh()
        statusLabel.stringValue = removed > 0
            ? "Cleared \(removed) history entry(ies)."
            : "The history was already empty."
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < rows.count else { return nil }
        let item = rows[row]
        switch tableColumn?.identifier.rawValue {
        case "when": return Self.formatDate(item.when)
        case "direction": return item.direction == FileTransferTaskRecord.directionSend ? "Sending" : "Receiving"
        case "device": return item.peerName
        case "selection": return Self.trim(item.summary, 60)
        case "size": return FileTransferManifest.formatBytes(item.totalBytes)
        case "speed": return item.peakBytesPerSecond > 0
            ? FileTransferManifest.formatBytes(item.peakBytesPerSecond) + "/s"
            : ""
        case "state": return Self.stateLabel(item.state)
        case "reason": return item.errorMessage
        default: return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshDetail()
    }

    private func refreshDetail() {
        guard tableView.selectedRow >= 0, tableView.selectedRow < rows.count else {
            statusLabel.stringValue = ""
            return
        }
        let row = rows[tableView.selectedRow]
        statusLabel.stringValue = "\(FileTransferManifest.formatBytes(row.totalBytes)) — \(Self.stateLabel(row.state))"
            + (row.errorMessage.isEmpty ? "" : " — \(row.errorMessage)")
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func trim(_ text: String, _ maximum: Int) -> String {
        guard text.count > maximum else { return text }
        return String(text.prefix(maximum - 1)) + "…"
    }
}

extension FileTransferHistoryWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
