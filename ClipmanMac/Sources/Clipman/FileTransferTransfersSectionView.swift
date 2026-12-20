import AppKit
import ClipmanCore
import Foundation

/// First-level Transfers page: Inbox (received announced clips), active transfers and the recent
/// transfer history in one place, mirroring the Windows client.
@MainActor
final class FileTransferTransfersSectionView: NSView {
    private let serviceProvider: () -> FileTransferService?
    private let titleLabel = redesignLabel(Localization.t("Transfers"), size: 22, weight: .bold, color: RedesignTheme.ink)
    private let subtitleLabel = redesignLabel(
        Localization.t("Files other devices sent you live here. Small files arrive on their own; large files download when you ask."),
        size: 13,
        color: RedesignTheme.inkSecondary,
        wrapping: true
    )
    private let tabs = NSSegmentedControl(
        labels: [Localization.t("Inbox"), Localization.t("In progress"), Localization.t("History")],
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let clearHistoryButton = redesignButton(Localization.t("Clear history"), style: .secondary, target: nil, action: nil)
    private let contentScroll = RedesignScrollStack(top: 6, left: 28, bottom: 14, right: 28, spacing: 10)
    private let noticeLabel = redesignLabel("", size: 12, weight: .medium, color: RedesignTheme.accentStrong)
    private var selectedTab = 0
    private var busy = false
    private var lastSignature = "\u{0}"

    init(serviceProvider: @escaping () -> FileTransferService?) {
        self.serviceProvider = serviceProvider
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

    private func buildUI() {
        for view in [titleLabel, subtitleLabel, tabs, clearHistoryButton, contentScroll, noticeLabel] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        tabs.target = self
        tabs.action = #selector(tabChanged)
        tabs.selectedSegment = 0
        tabs.setAccessibilityLabel(Localization.t("Transfers section"))
        clearHistoryButton.target = self
        clearHistoryButton.action = #selector(clearHistoryClicked)
        clearHistoryButton.isHidden = true
        clearHistoryButton.setContextHelp(Localization.t("Clear all transfer history? Files already in the inbox are not affected."))
        subtitleLabel.setAccessibilityLabel(Localization.t("Files other devices sent you live here. Small files arrive on their own; large files download when you ask."))
        noticeLabel.setAccessibilityLabel(Localization.t("Transfer status"))

        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            tabs.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            clearHistoryButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            clearHistoryButton.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentScroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 4),
            contentScroll.bottomAnchor.constraint(equalTo: noticeLabel.topAnchor, constant: -2),
            noticeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            noticeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -28),
            noticeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }

    func serviceDidChange() {
        refresh()
    }

    func refresh() {
        guard let service = serviceProvider() else {
            let signature = "unavailable|\(selectedTab)"
            if signature == lastSignature { return }
            lastSignature = signature
            rebuildEmpty(Localization.t("File transfer is unavailable in this session."))
            return
        }
        let records = service.clipRecords()
        let activities = service.activities()
        let history = service.recentTransfers(limit: 120)
        let signature = Self.signature(
            records: records,
            activities: activities,
            history: history,
            selectedTab: selectedTab,
            busy: busy
        )
        tabs.setLabel(records.isEmpty ? Localization.t("Inbox") : Localization.format("Inbox ({0})", records.count), forSegment: 0)
        if signature == lastSignature { return }
        lastSignature = signature
        contentScroll.removeAll()
        switch selectedTab {
        case 0:
            rebuildInbox(records)
        case 1:
            rebuildActive(activities)
        default:
            rebuildHistory(history)
        }
    }

    private static func signature(
        records: [FileTransferClipRecord],
        activities: [FileTransferActivitySnapshot],
        history: [FileTransferHistoryEntry],
        selectedTab: Int,
        busy: Bool
    ) -> String {
        var parts: [String] = ["tab=\(selectedTab)", "busy=\(busy ? 1 : 0)"]
        parts.append(records.map { "\($0.clipID):\($0.state):\($0.errorMessage):\($0.cachedPaths.count):\($0.totalBytes)" }.joined(separator: "|"))
        parts.append(activities.map { "\($0.transferID):\($0.state):\($0.bytesTransferred):\($0.entriesCompleted):\($0.errorMessage)" }.joined(separator: "|"))
        parts.append(history.map { "\($0.id):\($0.state):\($0.startedUnixMs):\($0.totalBytes)" }.joined(separator: "|"))
        return parts.joined(separator: "#")
    }

    private func rebuildEmpty(_ message: String) {
        contentScroll.removeAll()
        let topSpace = NSView()
        topSpace.translatesAutoresizingMaskIntoConstraints = false
        topSpace.heightAnchor.constraint(equalToConstant: 36).isActive = true
        contentScroll.addFullWidth(topSpace)
        let label = redesignLabel(message, size: 13, color: RedesignTheme.inkMuted, wrapping: true)
        label.alignment = .center
        contentScroll.addFullWidth(label)
    }

    private func rebuildInbox(_ records: [FileTransferClipRecord]) {
        if records.isEmpty {
            rebuildEmpty(Localization.t("Your inbox is empty\n\nCopy files on a paired device, or send them from the Devices page, and they will show up here."))
            return
        }
        for record in records {
            contentScroll.addFullWidth(buildInboxRow(record))
        }
    }

    private func buildInboxRow(_ record: FileTransferClipRecord) -> NSView {
        let state = FileTransferClipStates.displayState(for: record)
        let displayName = record.meta()?.files.first?.relativeName ?? record.clipID
        let card = RedesignCardStackView(insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16), spacing: 8)

        let icon = fileBadge(displayName)
        let title = redesignLabel(displayName, size: 14, weight: .bold, color: RedesignTheme.ink)
        let fileCount = record.totalFiles == 1
            ? Localization.t("1 file")
            : Localization.format("{0} files", record.totalFiles)
        var metaText = "\(record.sourceDeviceName)  ·  \(fileCount)  ·  \(FileTransferClipStates.formatSize(record.totalBytes, localize: Localization.t))"
        if record.createdUnixMs > 0 {
            metaText += "  ·  \(Self.formatWhen(record.createdUnixMs))"
        }
        let meta = redesignLabel(metaText, size: 12, color: RedesignTheme.inkSecondary)
        let note = redesignLabel(Self.noteFor(state: state, record: record), size: 12, color: RedesignTheme.inkMuted, wrapping: true)
        let info = NSStackView(views: [title, meta, note])
        info.orientation = .vertical
        info.spacing = 3
        info.alignment = .leading
        info.translatesAutoresizingMaskIntoConstraints = false

        var chipText = "Waiting for download"
        var chipBack = RedesignTheme.warningSoft
        var chipFore = RedesignTheme.warning
        if state == FileTransferClipStates.cached {
            chipText = FileTransferClipStates.isOnClipboard(record) ? "On the clipboard" : "Cached · ready to paste"
            chipBack = RedesignTheme.accentSoft
            chipFore = RedesignTheme.accentStrong
        } else if state == FileTransferClipStates.transferring {
            chipText = "Downloading"
            chipBack = RedesignTheme.accentSoft
            chipFore = RedesignTheme.accentStrong
        } else if state == FileTransferClipStates.failed {
            chipText = "Failed"
            chipBack = RedesignTheme.dangerSoft
            chipFore = RedesignTheme.danger
        } else if state == FileTransferClipStates.expired || state == FileTransferClipStates.cleaned {
            chipText = state == FileTransferClipStates.expired ? "Expired" : "Cleared from cache"
            chipBack = RedesignTheme.mutedChip
            chipFore = RedesignTheme.inkMuted
        } else if state == FileTransferClipStates.waitingTransfer || state == FileTransferClipStates.waitingDownload {
            chipText = state == FileTransferClipStates.waitingTransfer
                ? FileTransferClipStates.label(state, localize: Localization.t)
                : "Waiting for download"
        }
        let chip = RedesignChipView(
            text: Localization.t(chipText),
            foreground: chipFore,
            background: chipBack
        )
        info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        info.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let topRow = NSStackView(views: [icon, info, chip])
        topRow.orientation = .horizontal
        topRow.spacing = 12
        topRow.alignment = .top
        topRow.translatesAutoresizingMaskIntoConstraints = false
        card.addFullWidth(topRow)

        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 6
        actions.alignment = .centerY
        actions.translatesAutoresizingMaskIntoConstraints = false
        if busy && (state == FileTransferClipStates.waitingDownload || state == FileTransferClipStates.transferring) {
            actions.addArrangedSubview(redesignLabel(Localization.t("Working..."), size: 12, color: RedesignTheme.inkMuted))
        } else if FileTransferClipStates.canCopy(state) {
            let copy = redesignButton(Localization.t("Copy to clipboard"), style: .primary, target: self, action: #selector(copyClipClicked(_:)))
            copy.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            copy.setContextHelp(Localization.t("Put the cached files on the clipboard so you can paste them in Finder."))
            actions.addArrangedSubview(copy)
            let reveal = redesignButton(Localization.t("Show in Finder"), style: .secondary, target: self, action: #selector(revealClipClicked(_:)))
            reveal.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            reveal.setContextHelp(Localization.t("Open the cache folder with this file selected."))
            actions.addArrangedSubview(reveal)
            let save = redesignButton(Localization.t("Save a copy..."), style: .secondary, target: self, action: #selector(saveCopyClicked(_:)))
            save.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            save.setContextHelp(Localization.t("Save a copy outside the Paxclip cache."))
            actions.addArrangedSubview(save)
            let remove = redesignButton(Localization.t("Remove"), style: .ghostDanger, target: self, action: #selector(removeClipClicked(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            remove.setContextHelp(Localization.t("Delete the cached files. Open or copy them first if you still need them."))
            actions.addArrangedSubview(remove)
        } else if FileTransferClipStates.canDownload(state) || FileTransferClipStates.canRetry(state) {
            let download = redesignButton(
                FileTransferClipStates.canRetry(state) ? Localization.t("Retry") : Localization.t("Download"),
                style: .primary,
                target: self,
                action: #selector(downloadClipClicked(_:))
            )
            download.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            download.setContextHelp(Localization.t("Download the announced files into the Paxclip cache. Nothing is pasted until you ask for it."))
            actions.addArrangedSubview(download)
            let remove = redesignButton(Localization.t("Remove"), style: .ghostDanger, target: self, action: #selector(removeClipClicked(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            remove.isEnabled = FileTransferClipStates.canRemove(state)
            actions.addArrangedSubview(remove)
        } else if FileTransferClipStates.canRemove(state) {
            let remove = redesignButton(Localization.t("Remove record"), style: .ghostDanger, target: self, action: #selector(removeClipClicked(_:)))
            remove.identifier = NSUserInterfaceItemIdentifier(record.clipID)
            actions.addArrangedSubview(remove)
        }
        if !actions.arrangedSubviews.isEmpty {
            card.addFullWidth(actions)
        }
        return card
    }

    private func fileBadge(_ fileName: String) -> NSView {
        let ext = (fileName as NSString).pathExtension
        let upper = ext.isEmpty ? "FILE" : String(ext.uppercased().prefix(4))
        var back = RedesignTheme.accentSoft
        var fore = RedesignTheme.accentStrong
        if ["PNG", "JPG", "JPE", "GIF", "WEBP", "BMP"].contains(upper) {
            back = RedesignTheme.imageChip
            fore = RedesignTheme.imageChipText
        } else if ["MP4", "MOV", "MKV", "AVI"].contains(upper) {
            back = RedesignTheme.videoChip
            fore = RedesignTheme.videoChipText
        } else if ["ZIP", "RAR", "7Z"].contains(upper) {
            back = RedesignTheme.warningSoft
            fore = RedesignTheme.warning
        }
        let icon = RedesignCardView(frame: .zero)
        icon.cornerRadius = 10
        icon.fillColor = back
        icon.outlineColor = back
        icon.translatesAutoresizingMaskIntoConstraints = false
        let label = redesignLabel(upper, size: 10, weight: .bold, color: fore)
        icon.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 42),
            icon.heightAnchor.constraint(equalToConstant: 42),
            label.centerXAnchor.constraint(equalTo: icon.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: icon.centerYAnchor)
        ])
        return icon
    }

    private static func noteFor(state: String, record: FileTransferClipRecord) -> String {
        if !record.errorMessage.isEmpty { return Localization.t(record.errorMessage) }
        switch state {
        case FileTransferClipStates.cached:
            return Localization.t("Checked and kept in the Paxclip cache. Paste it after copying to the clipboard.")
        case FileTransferClipStates.waitingDownload:
            return Localization.t("Only the file details were synced. Choose Download to fetch the bytes.")
        case FileTransferClipStates.transferring:
            return Localization.t("Pulling and checking the files from the other device...")
        case FileTransferClipStates.failed:
            return Localization.t("The download did not finish. You can retry now.")
        case FileTransferClipStates.expired:
            return Localization.t("The other device is no longer offering this file. Copy it there again to resend.")
        case FileTransferClipStates.cleaned:
            return Localization.t("The cached files were cleared; only the record remains.")
        default:
            return FileTransferClipStates.describe(
                state,
                fileCount: record.totalFiles,
                totalBytes: record.totalBytes,
                localize: Localization.t
            )
        }
    }

    private func rebuildActive(_ activities: [FileTransferActivitySnapshot]) {
        let running = activities.filter { activity in
            guard !activity.isFinished else { return false }
            return activity.state.uppercased() != FileTransferTaskState.waitingDownload.wireValue
        }
        if running.isEmpty {
            rebuildEmpty(Localization.t("Nothing is transferring right now\n\nActive sends and downloads appear here with their progress."))
            return
        }
        for activity in running {
            contentScroll.addFullWidth(buildActiveRow(activity))
        }
    }

    private func buildActiveRow(_ activity: FileTransferActivitySnapshot) -> NSView {
        let card = RedesignCardStackView(insets: NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16), spacing: 8)
        let isSend = activity.direction == FileTransferTaskRecord.directionSend
        let titleText: String
        if !activity.summary.isEmpty && activity.summary.count <= 80 {
            titleText = activity.summary
        } else if !activity.currentEntry.isEmpty {
            titleText = activity.currentEntry
        } else {
            titleText = Localization.t("Transfer")
        }
        let title = redesignLabel(titleText, size: 14, weight: .bold, color: RedesignTheme.ink)
        let stateText = Self.stateLabel(activity.state)
        let chip = RedesignChipView(
            text: stateText.isEmpty ? Localization.t("Transferring") : stateText,
            foreground: RedesignTheme.accentStrong,
            background: RedesignTheme.accentSoft
        )
        let titleRow = NSStackView(views: [title, redesignSpacer(), chip])
        titleRow.orientation = .horizontal
        titleRow.spacing = 8
        titleRow.alignment = .centerY
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        card.addFullWidth(titleRow)

        let peer = activity.peerName.isEmpty ? Localization.t("the other device") : activity.peerName
        var metaText = isSend
            ? Localization.format("Sending to {0}", peer)
            : Localization.format("Receiving from {0}", peer)
        if activity.totalEntries > 1 {
            metaText += "  ·  " + Localization.format("{0} of {1} files", activity.entriesCompleted + 1, activity.totalEntries)
        }
        card.addFullWidth(redesignLabel(metaText, size: 12, color: RedesignTheme.inkSecondary))

        let fraction: Double
        if activity.totalBytes > 0 {
            fraction = Double(activity.bytesTransferred) / Double(activity.totalBytes)
        } else if activity.totalEntries > 0 {
            fraction = Double(activity.entriesCompleted) / Double(activity.totalEntries)
        } else {
            fraction = 0
        }
        let clamped = min(max(fraction, 0), 1)
        let progress = NSProgressIndicator()
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.doubleValue = clamped
        progress.controlSize = .small
        progress.translatesAutoresizingMaskIntoConstraints = false
        progress.setAccessibilityLabel(Localization.t("Transfer progress"))
        card.addFullWidth(progress)

        let percent = Int((clamped * 100).rounded())
        var progressText = Localization.format("{0}%", percent)
        if activity.totalBytes > 0 {
            progressText += "  ·  " + FileTransferClipStates.formatSize(activity.bytesTransferred, localize: Localization.t)
                + " / " + FileTransferClipStates.formatSize(activity.totalBytes, localize: Localization.t)
        }
        card.addFullWidth(redesignLabel(progressText, size: 12, color: RedesignTheme.inkMuted))
        return card
    }

    private func rebuildHistory(_ history: [FileTransferHistoryEntry]) {
        if history.isEmpty {
            rebuildEmpty(Localization.t("No transfer history yet\n\nCompleted, declined and expired transfers will be listed here."))
            return
        }
        for entry in history {
            contentScroll.addFullWidth(buildHistoryRow(entry))
        }
    }

    private func buildHistoryRow(_ entry: FileTransferHistoryEntry) -> NSView {
        let card = RedesignCardStackView(insets: NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16), spacing: 4)
        let isSend = entry.direction == FileTransferTaskRecord.directionSend
        let direction = isSend ? Localization.t("Sent") : Localization.t("Received")
        let peer = entry.peerName.isEmpty ? Localization.t("the other device") : entry.peerName
        let summary = entry.summary.isEmpty ? Localization.t("Transfer") : entry.summary
        let top = redesignLabel("\(direction)  ·  \(summary)", size: 13, weight: .bold, color: RedesignTheme.ink)
        let stateText = Self.stateLabel(entry.state)
        let succeeded = entry.succeeded
        let chipText = stateText.isEmpty ? Localization.t(succeeded ? "Completed" : "Finished") : stateText
        let chip = RedesignChipView(
            text: chipText,
            foreground: succeeded ? RedesignTheme.accentStrong : RedesignTheme.inkMuted,
            background: succeeded ? RedesignTheme.accentSoft : RedesignTheme.mutedChip
        )
        let topRow = NSStackView(views: [top, redesignSpacer(), chip])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false
        card.addFullWidth(topRow)

        var details = "\(peer)  ·  \(FileTransferClipStates.formatSize(entry.totalBytes, localize: Localization.t))"
        if entry.startedUnixMs > 0 {
            details += "  ·  \(Self.formatWhen(entry.startedUnixMs))"
        }
        card.addFullWidth(redesignLabel(details, size: 12, color: RedesignTheme.inkSecondary))
        return card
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

    private static func formatWhen(_ unixMs: Int64) -> String {
        guard unixMs > 0 else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(unixMs) / 1000)
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    @objc private func tabChanged() {
        selectedTab = max(0, min(tabs.selectedSegment, 2))
        clearHistoryButton.isHidden = selectedTab != 2
        lastSignature = "\u{0}"
        refresh()
    }

    private func record(_ sender: NSView) -> FileTransferClipRecord? {
        guard let id = sender.identifier?.rawValue, let service = serviceProvider() else { return nil }
        return service.clipRecords().first { $0.clipID == id }
    }

    private func setNotice(_ text: String) {
        noticeLabel.stringValue = text
        noticeLabel.toolTip = text
    }

    @objc private func downloadClipClicked(_ sender: NSButton) {
        guard !busy, let record = record(sender), let service = serviceProvider() else { return }
        let clipID = record.clipID
        let name = record.meta()?.files.first?.relativeName ?? clipID
        busy = true
        setNotice(Localization.format("Downloading {0}...", name))
        lastSignature = "\u{0}"
        refresh()
        Task { @MainActor [weak self] in
            let result = await service.pullClip(clipID: clipID, publish: false)
            guard let self else { return }
            self.busy = false
            if result.succeeded {
                self.setNotice(Localization.t("The files are downloaded and ready to copy or open."))
            } else {
                let reason = result.message.isEmpty ? result.reason : result.message
                if !reason.isEmpty { self.setNotice(Localization.t(reason)) }
            }
            self.lastSignature = "\u{0}"
            self.refresh()
        }
    }

    @objc private func copyClipClicked(_ sender: NSButton) {
        guard let record = record(sender), let service = serviceProvider() else { return }
        let clipID = record.clipID
        Task { @MainActor [weak self] in
            let copied = await service.publishCachedClip(clipID: clipID)
            guard let self else { return }
            self.setNotice(copied
                ? Localization.t("The files are on the clipboard. Paste them in Finder.")
                : Localization.t("Paxclip could not put these files on the clipboard. Try again in a moment."))
            self.lastSignature = "\u{0}"
            self.refresh()
        }
    }

    @objc private func revealClipClicked(_ sender: NSButton) {
        guard let record = record(sender) else { return }
        let existing = record.cachedPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard let first = existing.first else {
            setNotice(Localization.t("The cached file is no longer on disk."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(existing.map { URL(fileURLWithPath: $0) })
        if existing.count == 1 { _ = first }
    }

    @objc private func saveCopyClicked(_ sender: NSButton) {
        guard let record = record(sender) else { return }
        let existing = record.cachedPaths.filter { FileManager.default.fileExists(atPath: $0) }
        guard let first = existing.first else {
            setNotice(Localization.t("The cached file is no longer on disk."))
            return
        }
        var isDirectory: ObjCBool = false
        FileManager.default.fileExists(atPath: first, isDirectory: &isDirectory)
        if existing.count == 1 && !isDirectory.boolValue {
            let panel = NSSavePanel()
            panel.title = Localization.t("Save a copy of the received file")
            panel.nameFieldStringValue = (first as NSString).lastPathComponent
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: URL(fileURLWithPath: first), to: destination)
                setNotice(Localization.format("Saved a copy to {0}.", destination.path))
            } catch {
                setNotice(Localization.format("Paxclip could not save the copy: {0}", error.localizedDescription))
            }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Localization.t("Choose")
        panel.message = Localization.t("Choose where to save a copy of these files")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var saved = 0
        for source in existing {
            let destination = folder.appendingPathComponent((source as NSString).lastPathComponent)
            do {
                if FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.removeItem(at: destination)
                }
                try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: destination)
                saved += 1
            } catch {
                continue
            }
        }
        setNotice(Localization.format("Saved {0} file(s) to {1}.", saved, folder.path))
    }

    @objc private func removeClipClicked(_ sender: NSButton) {
        guard let record = record(sender), let service = serviceProvider() else { return }
        let alert = NSAlert()
        alert.messageText = Localization.t("Delete the cached files for this clip? The other device is not affected.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Remove"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = service.removeCachedClip(clipID: record.clipID)
        setNotice(Localization.t("Removed from the inbox."))
        lastSignature = "\u{0}"
        refresh()
    }

    @objc private func clearHistoryClicked() {
        guard let service = serviceProvider() else { return }
        let alert = NSAlert()
        alert.messageText = Localization.t("Clear all transfer history? Files already in the inbox are not affected.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Clear history"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = service.clearHistory()
        setNotice(Localization.t("Transfer history cleared."))
        lastSignature = "\u{0}"
        refresh()
    }
}
