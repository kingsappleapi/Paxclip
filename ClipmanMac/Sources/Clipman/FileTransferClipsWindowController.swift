import AppKit
import ClipmanCore
import Foundation

/// The cross-device file list: announced clips, their seven states, and only the actions each
/// state allows (`FileTransferClipStates`). Mirrors the Windows cross-device file center.
final class FileTransferClipsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let service: FileTransferService
    private var records: [FileTransferClipRecord] = []
    private var busy = false
    private let tableView = NSTableView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let refreshButton = NSButton(title: Localization.t("Refresh"), target: nil, action: nil)
    private let downloadButton = NSButton(title: Localization.t("Download"), target: nil, action: nil)
    private let copyButton = NSButton(title: Localization.t("Copy to Clipboard"), target: nil, action: nil)
    private let openButton = NSButton(title: Localization.t("Open"), target: nil, action: nil)
    private let revealButton = NSButton(title: Localization.t("Show in Finder"), target: nil, action: nil)
    private let removeButton = NSButton(title: Localization.t("Remove from Cache"), target: nil, action: nil)
    private let closeButton = NSButton(title: Localization.t("Close"), target: nil, action: nil)
    private var refreshTimer: Timer?

    init(service: FileTransferService) {
        self.service = service
        let window = NSWindow(
            contentRect: NSRect(x: 220, y: 240, width: 920, height: 460),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paxclip Cross-device Files")
        super.init(window: window)
        buildUI()
        window.delegate = self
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
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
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
        tableView.target = self
        tableView.doubleAction = #selector(activateSelected)
        for (identifier, title, width) in [
            ("name", "Name", 260),
            ("device", "From", 130),
            ("files", "Files", 60),
            ("size", "Size", 90),
            ("state", "State", 140),
            ("when", "When", 140)
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
            column.title = Localization.t(title)
            column.width = CGFloat(width)
            tableView.addTableColumn(column)
        }
        scroll.documentView = tableView
        root.addArrangedSubview(scroll)
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

        for button in [refreshButton, downloadButton, copyButton, openButton, revealButton, removeButton, closeButton] {
            button.bezelStyle = .rounded
        }
        refreshButton.target = self
        refreshButton.action = #selector(refresh)
        downloadButton.target = self
        downloadButton.action = #selector(downloadSelected)
        downloadButton.setContextHelp(Localization.t("Download the announced files into the Paxclip cache. Nothing is pasted until you ask for it."))
        copyButton.target = self
        copyButton.action = #selector(copySelected)
        copyButton.setContextHelp(Localization.t("Put the cached files on the clipboard so you can paste them in Finder."))
        openButton.target = self
        openButton.action = #selector(openSelected)
        openButton.setContextHelp(Localization.t("Open the cached file in its usual application. Paxclip never runs received files on its own."))
        revealButton.target = self
        revealButton.action = #selector(revealSelected)
        revealButton.setContextHelp(Localization.t("Open the cache folder with this file selected."))
        removeButton.target = self
        removeButton.action = #selector(removeSelected)
        removeButton.setContextHelp(Localization.t("Delete the cached files. Open or copy them first if you still need them."))
        closeButton.target = self
        closeButton.action = #selector(closeWindow)

        let buttons = NSStackView(views: [
            refreshButton, downloadButton, copyButton, openButton, revealButton, removeButton, closeButton
        ])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        root.addArrangedSubview(buttons)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.setAccessibilityLabel(Localization.t("Cross-device files status"))
        root.addArrangedSubview(statusLabel)
        updateActions()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        refresh()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
    }

    private func selectedRecord() -> FileTransferClipRecord? {
        let row = tableView.selectedRow
        guard row >= 0, row < records.count else { return nil }
        return records[row]
    }

    private func displayState(_ record: FileTransferClipRecord) -> String {
        FileTransferClipStates.displayState(for: record)
    }

    @objc private func refresh() {
        guard !busy else { return }
        let selectedID = selectedRecord()?.clipID
        records = service.clipRecords()
        tableView.reloadData()
        if let selectedID, let index = records.firstIndex(where: { $0.clipID == selectedID }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        } else if !records.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateActions()
        refreshDetail()
    }

    private func updateActions() {
        let record = selectedRecord()
        let state = record.map { displayState($0) } ?? ""
        let hasSelection = record != nil && !busy
        downloadButton.isEnabled = hasSelection && (FileTransferClipStates.canDownload(state) || FileTransferClipStates.canRetry(state))
        downloadButton.title = state == FileTransferClipStates.failed
            ? Localization.t("Retry")
            : Localization.t("Download")
        copyButton.isEnabled = hasSelection && FileTransferClipStates.canCopy(state)
        openButton.isEnabled = hasSelection && FileTransferClipStates.canOpen(state)
        revealButton.isEnabled = hasSelection && FileTransferClipStates.canOpen(state)
        removeButton.isEnabled = hasSelection && FileTransferClipStates.canRemove(state)
        refreshButton.isEnabled = !busy
    }

    private func refreshDetail() {
        guard let record = selectedRecord() else {
            statusLabel.stringValue = Localization.t("No cross-device files yet. Copy a file on a paired device, or wait for one to arrive.")
            return
        }
        let state = displayState(record)
        let description = FileTransferClipStates.describe(
            state,
            fileCount: record.totalFiles,
            totalBytes: record.totalBytes,
            localize: { Localization.t($0) }
        )
        var text = description
        if record.state == FileTransferTaskState.clipboardReady.wireValue {
            text += " " + Localization.t("These files are on the clipboard.")
        }
        if !record.errorMessage.isEmpty {
            text += " " + record.errorMessage
        }
        statusLabel.stringValue = text
    }

    @objc private func activateSelected() {
        guard let record = selectedRecord() else { return }
        let state = displayState(record)
        if FileTransferClipStates.canDownload(state) || FileTransferClipStates.canRetry(state) {
            downloadSelected()
        } else if FileTransferClipStates.canOpen(state) {
            openSelected()
        }
    }

    @objc private func downloadSelected() {
        guard !busy, let record = selectedRecord() else { return }
        let clipID = record.clipID
        busy = true
        updateActions()
        statusLabel.stringValue = Localization.t("Downloading…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.service.pullClip(clipID: clipID, publish: false)
            self.busy = false
            self.refresh()
            if !result.succeeded {
                let message = result.message.isEmpty ? result.reason : result.message
                self.statusLabel.stringValue = Localization.format("Could not download this clip: {0}", message)
            }
        }
    }

    @objc private func copySelected() {
        guard !busy, let record = selectedRecord() else { return }
        let clipID = record.clipID
        busy = true
        updateActions()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let published = await self.service.publishCachedClip(clipID: clipID)
            self.busy = false
            self.refresh()
            if !published {
                self.statusLabel.stringValue = Localization.t("The files were kept in the cache, but another program was holding the clipboard.")
            }
        }
    }

    @objc private func openSelected() {
        guard let record = selectedRecord(),
              let path = record.cachedPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func revealSelected() {
        guard let record = selectedRecord() else { return }
        let urls = record.cachedPaths
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func removeSelected() {
        guard !busy, let record = selectedRecord() else { return }
        let state = displayState(record)
        guard FileTransferClipStates.canRemove(state) else { return }
        let alert = NSAlert()
        alert.messageText = Localization.t("Remove the cached files?")
        alert.informativeText = Localization.t("The files are deleted from the Paxclip cache. The list keeps a record showing they were cleared.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Remove from Cache"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = service.removeCachedClip(clipID: record.clipID)
        refresh()
    }

    @objc private func closeWindow() {
        window?.close()
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        records.count
    }

    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard row >= 0, row < records.count else { return nil }
        let record = records[row]
        let meta = record.meta()
        let firstName = meta?.files.first?.relativeName ?? record.clipID
        switch tableColumn?.identifier.rawValue {
        case "name":
            if let meta, meta.files.count > 1 {
                return Localization.format("{0} and {1} more", firstName, meta.files.count - 1)
            }
            return firstName
        case "device": return record.sourceDeviceName
        case "files": return String(record.totalFiles)
        case "size": return FileTransferClipStates.formatSize(record.totalBytes, localize: { Localization.t($0) })
        case "state": return FileTransferClipStates.label(displayState(record), localize: { Localization.t($0) })
        case "when":
            guard record.createdUnixMs > 0 else { return "" }
            return Self.formatDate(Date(timeIntervalSince1970: TimeInterval(record.createdUnixMs) / 1000))
        default: return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateActions()
        refreshDetail()
    }

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

extension FileTransferClipsWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}
