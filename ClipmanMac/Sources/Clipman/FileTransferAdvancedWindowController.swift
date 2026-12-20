import AppKit
import ClipmanCore
import Foundation

/// The 15 detailed file-transfer options kept behind "Open advanced settings". Defaults mirror
/// the previous Preferences page: small files up to 20 MB auto-cache, 5 GB cache, 1-day
/// retention on macOS defaults, two concurrent transfers.
@MainActor
final class FileTransferAdvancedWindowController: NSWindowController, NSWindowDelegate {
    private let original: ClipmanSettings
    private let service: FileTransferService?
    private let onDone: (ClipmanSettings) -> Void
    private let onApplyDraft: (ClipmanSettings) -> Void
    private let onAllowUnpairedEnabled: () -> Void

    private let autoCacheModePopup = NSPopUpButton()
    private let autoCacheMegabytesField = NSTextField()
    private let concurrencyPopup = NSPopUpButton()
    private let cacheGigabytesField = NSTextField()
    private let retentionDaysField = NSTextField()
    private let cacheDirectoryField = NSTextField()
    private let skipHiddenSwitch = NSSwitch()
    private let skipSystemSwitch = NSSwitch()
    private let blockedExtensionsView = NSTextView()
    private let excludedDirectoriesView = NSTextView()
    private let allowUnpairedSwitch = NSSwitch()
    private let discoverySwitch = NSSwitch()
    private let portLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private var modes = [FileTransferModes.small, FileTransferModes.types, FileTransferModes.off]
    private var modalFinished = false

    init(
        settings: ClipmanSettings,
        service: FileTransferService?,
        onDone: @escaping (ClipmanSettings) -> Void,
        onApplyDraft: @escaping (ClipmanSettings) -> Void,
        onAllowUnpairedEnabled: @escaping () -> Void
    ) {
        self.original = settings
        self.service = service
        self.onDone = onDone
        self.onApplyDraft = onApplyDraft
        self.onAllowUnpairedEnabled = onAllowUnpairedEnabled
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paxclip Advanced Settings")
        window.minSize = NSSize(width: 700, height: 520)
        super.init(window: window)
        window.delegate = self
        buildUI()
        loadFields()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func runModal() {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.center()
        NSApp.runModal(for: window)
        window.orderOut(nil)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = RedesignTheme.background.cgColor

        let scroll = RedesignScrollStack(top: 16, left: 20, bottom: 12, right: 20, spacing: 12)
        let footer = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(scroll)
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 50)
        ])

        let cancel = redesignButton(Localization.t("Cancel"), style: .secondary, target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        let done = redesignButton(Localization.t("Done"), style: .primary, target: self, action: #selector(doneClicked))
        done.keyEquivalent = "\r"
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = RedesignTheme.accentStrong
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        cancel.translatesAutoresizingMaskIntoConstraints = false
        done.translatesAutoresizingMaskIntoConstraints = false
        footer.addSubview(statusLabel)
        footer.addSubview(cancel)
        footer.addSubview(done)
        NSLayoutConstraint.activate([
            cancel.trailingAnchor.constraint(equalTo: done.leadingAnchor, constant: -8),
            cancel.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            done.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -20),
            done.centerYAnchor.constraint(equalTo: footer.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: cancel.leadingAnchor, constant: -12),
            statusLabel.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
        ])

        let intro = redesignLabel(
            Localization.t("These options keep their defaults for almost everyone. Changing them affects how cross-device transfers behave in detail."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        scroll.addFullWidth(intro)

        // Transfer policy
        autoCacheModePopup.addItems(withTitles: [
            Localization.t("Small files only (default)"),
            Localization.t("Small files of the chosen types"),
            Localization.t("Nothing; every file waits for a download")
        ])
        autoCacheModePopup.setAccessibilityLabel(Localization.t("Send copied files right away"))
        autoCacheModePopup.setContextHelp(Localization.t("Decide whether small copied files transfer right away, only for chosen file types, or only when the receiver downloads them."))
        autoCacheMegabytesField.setAccessibilityLabel(Localization.t("Largest file copied right away, in megabytes"))
        autoCacheMegabytesField.setContextHelp(Localization.t("Largest single file, in megabytes, that transfers right away instead of waiting in the receiver's Inbox."))
        concurrencyPopup.addItems(withTitles: ["1", "2", "3", "4"])
        concurrencyPopup.setAccessibilityLabel(Localization.t("Concurrent transfers"))
        concurrencyPopup.setContextHelp(Localization.t("How many outgoing transfers may run at once."))
        cacheGigabytesField.setAccessibilityLabel(Localization.t("Maximum cache size in gigabytes"))
        cacheGigabytesField.setContextHelp(Localization.t("Largest amount of disk space received files may use."))
        retentionDaysField.setAccessibilityLabel(Localization.t("Keep received files for days"))
        retentionDaysField.setContextHelp(Localization.t("How long received files stay in the cache before they can be cleaned up."))
        cacheDirectoryField.setAccessibilityLabel(Localization.t("Cache folder"))
        cacheDirectoryField.setContextHelp(Localization.t("Leave the cache folder empty to use the default Paxclip folder."))
        let changeFolder = redesignButton(Localization.t("Change..."), style: .secondary, target: self, action: #selector(changeCacheFolder))
        changeFolder.setContextHelp(Localization.t("Choose the folder where received files are kept."))
        let directoryRow = NSStackView(views: [cacheDirectoryField, changeFolder])
        directoryRow.orientation = .horizontal
        directoryRow.spacing = 6
        directoryRow.alignment = .centerY
        directoryRow.translatesAutoresizingMaskIntoConstraints = false
        cacheDirectoryField.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true

        let cleanCache = redesignButton(Localization.t("Clean up..."), style: .secondary, target: self, action: #selector(cleanCacheClicked))
        cleanCache.setContextHelp(Localization.t("Delete received files that are no longer referenced by the clipboard."))
        let cleanParts = redesignButton(Localization.t("Clear unfinished parts"), style: .secondary, target: self, action: #selector(clearPendingPartsClicked))
        cleanParts.setContextHelp(Localization.t("Delete unfinished transfer part files left in folders you chose."))
        let maintenanceRow = NSStackView(views: [cleanCache, cleanParts])
        maintenanceRow.orientation = .horizontal
        maintenanceRow.spacing = 6
        maintenanceRow.alignment = .centerY
        maintenanceRow.translatesAutoresizingMaskIntoConstraints = false

        addGroup("Transfer policy", to: scroll, rows: [
            labeledRow("Copied files that transfer right away", control: autoCacheModePopup),
            labeledRow("Largest file that transfers right away", control: withUnit(autoCacheMegabytesField, "MB")),
            labeledRow("Transfers at the same time", control: concurrencyPopup),
            labeledRow("Cache limit", control: withUnit(cacheGigabytesField, "GB")),
            labeledRow("Keep received files for", control: withUnit(retentionDaysField, "days")),
            labeledRow("Cache folder", control: directoryRow),
            noteRow(Localization.t("Leave the cache folder empty to use the default Paxclip folder. Files you can still paste from the clipboard are never cleaned.")),
            labeledRow("Clean up", control: maintenanceRow)
        ])

        // Safety and privacy
        configureSwitch(skipHiddenSwitch, isOn: original.fileTransferSkipHiddenFiles, label: "Do not send hidden files", help: "When on, hidden files stay on this Mac and are never sent.")
        configureSwitch(skipSystemSwitch, isOn: original.fileTransferSkipSystemFiles, label: "Do not send system files", help: "When on, system files stay on this Mac and are never sent.")
        configureSwitch(allowUnpairedSwitch, isOn: original.fileTransferAllowUnpairedOffers, label: "Allow unpaired devices to offer files", help: "When on, nearby unpaired devices can ask to send files. Every offer still waits for Save and the device is never remembered.")
        allowUnpairedSwitch.target = self
        allowUnpairedSwitch.action = #selector(allowUnpairedChanged)
        configureSwitch(discoverySwitch, isOn: original.fileTransferDiscoveryEnabled, label: "Find other Paxclip devices on this network", help: "When on, this Mac advertises itself and lists nearby Paxclip devices. Pairing by address still works when off.")
        discoverySwitch.target = self
        discoverySwitch.action = #selector(discoveryChanged)

        blockedExtensionsView.setAccessibilityLabel(Localization.t("Extensions that are never sent"))
        blockedExtensionsView.setContextHelp(Localization.t("One extension per line, for example .key or .pem. Matching files stay on this device."))
        excludedDirectoriesView.setAccessibilityLabel(Localization.t("Folders that are never sent"))
        excludedDirectoriesView.setContextHelp(Localization.t("One folder per line. Leave empty for no limit."))

        addGroup("Safety and privacy", to: scroll, rows: [
            labeledRow("Hidden files", control: skipHiddenSwitch),
            labeledRow("System files", control: skipSystemSwitch),
            labeledRow("Extensions never sent", control: multilineField(blockedExtensionsView)),
            labeledRow("Folders never sent", control: multilineField(excludedDirectoriesView)),
            labeledRow("Unpaired devices", control: allowUnpairedSwitch),
            noteRow(Localization.t("Unpaired offers still need you to press Save every time, and the device is never remembered. Passwords and key-like text are always excluded from text sync."))
        ])

        // Network and discovery
        portLabel.font = .systemFont(ofSize: 13)
        portLabel.textColor = RedesignTheme.inkSecondary
        portLabel.setAccessibilityLabel(Localization.t("Listening port"))
        addGroup("Network and discovery", to: scroll, rows: [
            labeledRow("Local network discovery", control: discoverySwitch),
            labeledRow("Listening port", control: portLabel)
        ])
    }

    private func configureSwitch(_ toggle: NSSwitch, isOn: Bool, label: String, help: String) {
        toggle.state = isOn ? .on : .off
        toggle.setAccessibilityLabel(Localization.t(label))
        toggle.setContextHelp(Localization.t(help))
    }

    private func addGroup(_ title: String, to scroll: RedesignScrollStack, rows: [NSView]) {
        let label = redesignLabel(Localization.t(title), size: 12, weight: .semibold, color: RedesignTheme.inkSecondary)
        scroll.addIntrinsic(label)
        let card = RedesignCardStackView(insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14), spacing: 8)
        for row in rows {
            card.addFullWidth(row)
        }
        scroll.addFullWidth(card, spacingAfter: 8)
    }

    private func labeledRow(_ title: String, control: NSView) -> NSView {
        let label = redesignLabel(Localization.t(title), size: 13, color: RedesignTheme.ink)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.widthAnchor.constraint(equalToConstant: 250).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func noteRow(_ text: String) -> NSView {
        let label = redesignLabel(text, size: 11, color: RedesignTheme.inkMuted, wrapping: true)
        return label
    }

    private func withUnit(_ control: NSView, _ unit: String) -> NSView {
        let unitLabel = redesignLabel(Localization.t(unit), size: 12, color: RedesignTheme.inkSecondary)
        let row = NSStackView(views: [control, unitLabel])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func multilineField(_ textView: NSTextView) -> NSView {
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = .systemFont(ofSize: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.frame = NSRect(x: 0, y: 0, width: 360, height: 62)
        textView.minSize = NSSize(width: 0, height: 62)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 3, height: 4)
        scroll.documentView = textView
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            scroll.heightAnchor.constraint(equalToConstant: 62)
        ])
        return scroll
    }

    private func loadFields() {
        for field in [autoCacheMegabytesField, cacheGigabytesField, retentionDaysField] {
            field.alignment = .right
            field.font = .systemFont(ofSize: 13)
            field.widthAnchor.constraint(equalToConstant: 80).isActive = true
        }
        let mode = FileTransferModes.normalize(original.fileTransferAutoCacheMode)
        autoCacheModePopup.selectItem(at: modes.firstIndex(of: mode) ?? 0)
        let megabytes = Int((Double(original.fileTransferAutoCacheMaxBytes) / 1_048_576.0).rounded())
        autoCacheMegabytesField.integerValue = min(max(megabytes, 1), 4096)
        concurrencyPopup.selectItem(withTitle: "\(original.fileTransferMaxConcurrentTransfers)")
        let gigabytes = Int((Double(original.fileTransferCacheMaxBytes) / 1_073_741_824.0).rounded())
        cacheGigabytesField.integerValue = min(max(gigabytes, 1), 1024)
        let days = Int((Double(original.fileTransferRetentionHours) / 24.0).rounded())
        retentionDaysField.integerValue = min(max(days, 1), 365)
        cacheDirectoryField.stringValue = original.fileTransferCacheDirectory
        skipHiddenSwitch.state = original.fileTransferSkipHiddenFiles ? .on : .off
        skipSystemSwitch.state = original.fileTransferSkipSystemFiles ? .on : .off
        blockedExtensionsView.string = original.fileTransferBlockedExtensions.joined(separator: "\n")
        excludedDirectoriesView.string = original.fileTransferExcludedDirectories.joined(separator: "\n")
        allowUnpairedSwitch.state = original.fileTransferAllowUnpairedOffers ? .on : .off
        discoverySwitch.state = original.fileTransferDiscoveryEnabled ? .on : .off
        updatePortLabel()
    }

    private func updatePortLabel() {
        if let service, let port = service.currentPort, port > 0 {
            portLabel.stringValue = Localization.format("Automatic · running on port {0}", Int(port))
        } else {
            portLabel.stringValue = Localization.t("Automatic · not listening right now")
        }
    }

    private static func parseLines(_ text: String) -> [String] {
        var result: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if !result.contains(where: { $0.caseInsensitiveCompare(line) == .orderedSame }) {
                result.append(line)
            }
        }
        return result
    }

    private func currentDraft() -> ClipmanSettings {
        var updated = original
        let modeIndex = autoCacheModePopup.indexOfSelectedItem
        updated.fileTransferAutoCacheMode = modes.indices.contains(modeIndex) ? modes[modeIndex] : FileTransferModes.small
        let megabytes = min(max(autoCacheMegabytesField.integerValue, 1), 4096)
        updated.fileTransferAutoCacheMaxBytes = Int64(megabytes) * 1_048_576
        updated.fileTransferMaxConcurrentTransfers = Int(concurrencyPopup.titleOfSelectedItem ?? "2") ?? 2
        let gigabytes = min(max(cacheGigabytesField.integerValue, 1), 1024)
        updated.fileTransferCacheMaxBytes = Int64(gigabytes) * 1_073_741_824
        let days = min(max(retentionDaysField.integerValue, 1), 365)
        updated.fileTransferRetentionHours = days * 24
        updated.fileTransferCacheDirectory = cacheDirectoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.fileTransferSkipHiddenFiles = skipHiddenSwitch.state == .on
        updated.fileTransferSkipSystemFiles = skipSystemSwitch.state == .on
        updated.fileTransferBlockedExtensions = Self.parseLines(blockedExtensionsView.string)
        updated.fileTransferExcludedDirectories = Self.parseLines(excludedDirectoriesView.string)
        updated.fileTransferAllowUnpairedOffers = allowUnpairedSwitch.state == .on
        updated.fileTransferDiscoveryEnabled = discoverySwitch.state == .on
        return updated
    }

    @objc private func allowUnpairedChanged() {
        guard allowUnpairedSwitch.state == .on, !original.fileTransferAllowUnpairedOffers else { return }
        onAllowUnpairedEnabled()
    }

    @objc private func discoveryChanged() {
        var draft = original
        draft.fileTransferDiscoveryEnabled = discoverySwitch.state == .on
        onApplyDraft(draft)
    }

    @objc private func changeCacheFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Localization.t("Choose")
        panel.message = Localization.t("Choose the folder for received files")
        let current = cacheDirectoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        cacheDirectoryField.stringValue = url.path
    }

    @objc private func cleanCacheClicked() {
        guard let service else {
            statusLabel.stringValue = Localization.t("File transfer is unavailable in this session.")
            return
        }
        let removed = service.clearCache()
        statusLabel.stringValue = removed > 0
            ? Localization.format("Cleared {0} finished transfer(s).", removed)
            : Localization.t("There were no finished transfers to clear.")
    }

    @objc private func clearPendingPartsClicked() {
        guard let service else {
            statusLabel.stringValue = Localization.t("File transfer is unavailable in this session.")
            return
        }
        let removed = service.removePendingParts()
        statusLabel.stringValue = Localization.format("Removed {0} unfinished transfer part(s).", removed)
    }

    @objc private func doneClicked() {
        let updated = currentDraft()
        onDone(updated)
        finishModal()
    }

    @objc private func cancelClicked() {
        finishModal()
    }

    private func finishModal() {
        guard !modalFinished else { return }
        modalFinished = true
        NSApp.stopModal(withCode: .cancel)
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard !modalFinished else { return }
        modalFinished = true
        NSApp.stopModal(withCode: .cancel)
    }
}
