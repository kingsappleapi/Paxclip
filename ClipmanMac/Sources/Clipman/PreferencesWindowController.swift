import AppKit
import UniformTypeIdentifiers
import Carbon
import ClipmanCore

@MainActor
protocol PreferencesWindowControllerDelegate: AnyObject {
    func preferencesWindow(_ controller: PreferencesWindowController, didUpdate settings: ClipmanSettings, passwordToSave: String?) -> Bool
    /// Opens the sync rules editor (sync-rules-spec.md sections 3 and 4). The
    /// app controller owns the clip store the editor reads and writes.
    func preferencesWindowShowSyncRules(_ controller: PreferencesWindowController)
    /// Live file-transfer status for the preferences page (listener port, paired devices).
    func preferencesWindowFileTransferStatus(_ controller: PreferencesWindowController) -> String
    /// Opens the pairing dialog from the preferences page.
    func preferencesWindowShowFileTransferPairing(_ controller: PreferencesWindowController)
    /// Opens the paired-device manager from the preferences page.
    func preferencesWindowShowFileTransferDevices(_ controller: PreferencesWindowController)
    /// Clears finished, unreferenced received files and reports how many task folders went away.
    @discardableResult
    func preferencesWindowClearFileTransferCache(_ controller: PreferencesWindowController) -> Int
}

extension PreferencesWindowControllerDelegate {
    func preferencesWindowFileTransferStatus(_ controller: PreferencesWindowController) -> String {
        "File transfer is unavailable in this session."
    }

    func preferencesWindowShowFileTransferPairing(_ controller: PreferencesWindowController) {}

    func preferencesWindowShowFileTransferDevices(_ controller: PreferencesWindowController) {}

    @discardableResult
    func preferencesWindowClearFileTransferCache(_ controller: PreferencesWindowController) -> Int { 0 }
}

final class PreferencesWindow: SaveShortcutWindow {
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            close()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        if modifiers.contains(.command),
           !modifiers.contains(.option),
           !modifiers.contains(.control),
           let command = event.charactersIgnoringModifiers?.lowercased() {
            switch command {
            case "x":
                return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "c":
                return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v":
                return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "a":
                return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class PreferencesTabTextView: NSTextView {
    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(sender)
    }
}

/// The standing guidance of sync-rules-spec.md section 7, shown wherever sync
/// rules can be turned on.
let syncRulesGuidanceText = Localization.t("Enable sync rules only after every device runs a Paxclip version that supports them. Older devices will continue to sync the main history only.")

private let imageMetadataPrivacyText = Localization.t("Retained image metadata may contain camera or location information and follows your history encryption and sync choices.")
private let includeImagesEnabledAccessibilityHelp = Localization.format("When checked, standalone PNG and JPEG clipboard images can be optimized and stored in Rich Text history. {0} Each image is limited to 512 KiB and all embedded images together are limited to 8 MiB. This is off by default.", imageMetadataPrivacyText)

final class PreferencesWindowController: NSWindowController, HotkeyCaptureFieldDelegate {
    weak var preferencesDelegate: PreferencesWindowControllerDelegate?
    private var settings: ClipmanSettings
    private var historyIsEncrypted: Bool
    private var rememberedPasswordExists: Bool
    private var databasePasswordAvailable: Bool
    private let databasePathField = NSTextField()
    private let machineNameField = NSTextField()
    private let storageModePopup = NSPopUpButton()
    private let serverUrlField = NSTextField()
    private let serverTokenField = NSSecureTextField()
    private let serverAuthorityStatus = NSTextField(wrappingLabelWithString: "")
    private let serverAuthorityFingerprint = NSTextField()
    private let monitoringCheckbox = NSButton(checkboxWithTitle: Localization.t("Monitoring enabled"), target: nil, action: nil)
    private let captureUniversalClipboardCheckbox = NSButton(checkboxWithTitle: Localization.t("Save Universal Clipboard items to history"), target: nil, action: nil)
    private let soundsCheckbox = NSButton(checkboxWithTitle: Localization.t("Play sounds"), target: nil, action: nil)
    private let clipMergeCheckbox = NSButton(checkboxWithTitle: Localization.t("Enable ClipMerge"), target: nil, action: nil)
    private let clipMergeWindowField = NSTextField()
    private let clipMergeSeparatorPopup = NSPopUpButton()
    private let clipMergeCustomSeparatorField = NSTextField()
    private let multipleEntrySeparatorPopup = NSPopUpButton()
    private let multipleEntryCustomSeparatorField = NSTextField()
    private let runAtStartupCheckbox = NSButton(checkboxWithTitle: Localization.t("Run Paxclip at login"), target: nil, action: nil)
    private let captureClipboardOnStartupCheckbox = NSButton(checkboxWithTitle: Localization.t("Add current clipboard item to Paxclip on start"), target: nil, action: nil)
    private let rememberPasswordCheckbox = NSButton(checkboxWithTitle: Localization.t("Remember history password in Keychain"), target: nil, action: nil)
    private let autoCopyRemoteCheckbox = NSButton(checkboxWithTitle: Localization.t("Copy latest remote text to this Mac clipboard"), target: nil, action: nil)
    private let pasteAfterEnterCheckbox = NSButton(checkboxWithTitle: Localization.t("After Enter, paste into the previous application"), target: nil, action: nil)
    private let dynamicHistoryModeCheckbox = NSButton(checkboxWithTitle: Localization.t("Open history to the most recent clipboard type"), target: nil, action: nil)
    private let linksHistoryCheckbox = NSButton(checkboxWithTitle: Localization.t("Show Links history tab"), target: nil, action: nil)
    private let richTextHistoryCheckbox = NSButton(checkboxWithTitle: Localization.t("Preserve copied formatting and show Rich Text history"), target: nil, action: nil)
    private let includeImagesCheckbox = NSButton(checkboxWithTitle: Localization.t("Include images in Rich Text history"), target: nil, action: nil)
    private let alsoAddCopiedImageFilesCheckbox = NSButton(checkboxWithTitle: Localization.t("Also add copied PNG and JPEG files to Rich Text history"), target: nil, action: nil)
    private let includeImagesPrivacyLabel = NSTextField(wrappingLabelWithString: imageMetadataPrivacyText)
    private let confirmDeletionsCheckbox = NSButton(checkboxWithTitle: Localization.t("Confirm before deleting entries"), target: nil, action: nil)
    private let confirmSingleModifierHotkeysCheckbox = NSButton(checkboxWithTitle: Localization.t("Warn before saving single-modifier global hotkeys"), target: nil, action: nil)
    private let confirmWebsiteTitleRequestsCheckbox = NSButton(checkboxWithTitle: Localization.t("Ask before contacting a website for its title"), target: nil, action: nil)
    private let autoNameCopiedWebsiteLinksCheckbox = NSButton(checkboxWithTitle: Localization.t("Automatically name copied website links from page headings"), target: nil, action: nil)
    private let installUpdatesSilentlyCheckbox = NSButton(checkboxWithTitle: Localization.t("Install updates silently"), target: nil, action: nil)
    private let updateFrequencyPopup = NSPopUpButton()
    private let sensitiveDataModePopup = NSPopUpButton()
    private var sensitiveDataPresetCheckboxes: [String: NSButton] = [:]
    private let showHotkeyField = HotkeyCaptureField()
    private let toggleHotkeyField = HotkeyCaptureField()
    private let saveCurrentClipboardHotkeyField = HotkeyCaptureField()
    private let quickClipHotkeyField = HotkeyCaptureField()
    private let passwordField = NSSecureTextField()
    private let ignoredApplicationsView = PreferencesTabTextView()
    private let fileTransferEnabledCheckbox = NSButton(checkboxWithTitle: Localization.t("Enable cross-device file clipboard"), target: nil, action: nil)
    private let fileTransferAutoReceiveCheckbox = NSButton(checkboxWithTitle: Localization.t("Automatically receive files from paired devices"), target: nil, action: nil)
    private let fileTransferDiscoveryCheckbox = NSButton(checkboxWithTitle: Localization.t("Discover nearby Paxclip devices automatically"), target: nil, action: nil)
    private let fileTransferSyncTextCheckbox = NSButton(checkboxWithTitle: Localization.t("Also send copied text to the paired device"), target: nil, action: nil)
    private let fileTransferBroadcastCheckbox = NSButton(checkboxWithTitle: Localization.t("Send copies to every paired device"), target: nil, action: nil)
    private let fileTransferAllowUnpairedCheckbox = NSButton(checkboxWithTitle: Localization.t("Ask before receiving files from devices that are not paired"), target: nil, action: nil)
    private let fileTransferCacheDirectoryField = NSTextField()
    private let fileTransferBrowseButton = NSButton(title: Localization.t("Browse..."), target: nil, action: nil)
    private let fileTransferCacheSizeField = NSTextField()
    private let fileTransferRetentionField = NSTextField()
    private let fileTransferConcurrencyPopup = NSPopUpButton()
    private let fileTransferPairButton = NSButton(title: Localization.t("Pair a Device..."), target: nil, action: nil)
    private let fileTransferDevicesButton = NSButton(title: Localization.t("Manage Devices..."), target: nil, action: nil)
    private let fileTransferClearCacheButton = NSButton(title: Localization.t("Clear Cache"), target: nil, action: nil)
    private let fileTransferStatusLabel = NSTextField(wrappingLabelWithString: "")
    private var fileTransferRefreshTimer: Timer?
    private let statusLabel = NSTextField(labelWithString: "")

    init(settings: ClipmanSettings, historyIsEncrypted: Bool, rememberedPasswordExists: Bool, databasePasswordAvailable: Bool) {
        self.settings = settings
        self.historyIsEncrypted = historyIsEncrypted
        self.rememberedPasswordExists = rememberedPasswordExists
        self.databasePasswordAvailable = databasePasswordAvailable
        let window = PreferencesWindow(
            contentRect: NSRect(x: 140, y: 120, width: 760, height: 760),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paxclip Preferences")
        super.init(window: window)
        window.saveShortcutHandler = { [weak self] in
            self?.saveClicked()
        }
        buildUI()
        loadFields()
        fileTransferRefreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.window?.isVisible == true else { return }
                self.refreshFileTransferStatus()
            }
        }
        refreshFileTransferStatus()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(settings: ClipmanSettings, historyIsEncrypted: Bool, rememberedPasswordExists: Bool, databasePasswordAvailable: Bool) {
        self.settings = settings
        self.historyIsEncrypted = historyIsEncrypted
        self.rememberedPasswordExists = rememberedPasswordExists
        self.databasePasswordAvailable = databasePasswordAvailable
        loadFields()
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        let grid = NSGridView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        content.addSubview(grid)

        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            grid.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 16)
        ])

        machineNameField.setContextHelp(Localization.t("Name recorded on new clipboard entries created by this Mac. Existing entries keep their original device name."))
        addRow(Localization.t("Device name"), machineNameField)
        addRow(Localization.t("Settings folder"), databasePathField, button(title: Localization.t("Choose..."), action: #selector(chooseSettingsFolder)))
        databasePathField.setContextHelp(Localization.t("Choose the Paxclip data/settings folder. Paxclip will use clipvault-history.clipdb inside that folder."))
        storageModePopup.addItems(withTitles: ["Local or shared folder", "Paxclip Server"].map { NSLocalizedString($0, comment: "") })
        storageModePopup.setAccessibilityLabel(Localization.t("History storage type"))
        addRow(Localization.t("History storage type"), storageModePopup)
        serverUrlField.setAccessibilityLabel(Localization.t("Paxclip Server host"))
        addRow(Localization.t("Server host"), serverUrlField)
        serverTokenField.setAccessibilityLabel(Localization.t("Paxclip Server token"))
        serverTokenField.setContextHelp(Localization.t("Server authentication token. The token is hidden on screen and saved in this Mac user's Keychain."))
        let importServerButton = button(title: Localization.t("Import Server File..."), action: #selector(importServerConnection))
        importServerButton.setContextHelp(Localization.t("Import a Paxclip Server connection file, review its address, then save preferences."))
        let exportServerButton = button(title: Localization.t("Export Server File..."), action: #selector(exportServerConnection))
        exportServerButton.setContextHelp(Localization.t("Export the current Paxclip Server address and private token to a connection file."))
        let importAuthorityButton = button(title: Localization.t("Import Authority..."), action: #selector(importServerAuthority))
        importAuthorityButton.setContextHelp(Localization.t("Import a public private-authority certificate for the current HTTPS server host."))
        let removeAuthorityButton = button(title: Localization.t("Remove Authority"), action: #selector(removeServerAuthority))
        removeAuthorityButton.setContextHelp(Localization.t("Remove the app-specific private certificate authority without changing the server address or token."))
        let serverFileButtons = NSStackView(views: [importServerButton, exportServerButton, importAuthorityButton, removeAuthorityButton])
        serverFileButtons.orientation = .horizontal
        serverFileButtons.spacing = 8
        addRow(Localization.t("Server token"), serverTokenField, serverFileButtons)
        serverAuthorityStatus.setAccessibilityLabel(Localization.t("Private certificate authority status"))
        grid.addRow(with: [NSGridCell.emptyContentView, serverAuthorityStatus])
        serverAuthorityFingerprint.isEditable = false
        serverAuthorityFingerprint.isSelectable = true
        serverAuthorityFingerprint.isBezeled = true
        serverAuthorityFingerprint.drawsBackground = true
        serverAuthorityFingerprint.setAccessibilityLabel(Localization.t("Private certificate authority SHA-256 fingerprint"))
        addRow(Localization.t("Authority fingerprint"), serverAuthorityFingerprint)

        let syncRulesLabel = NSTextField(labelWithString: Localization.t("Sync rules"))
        syncRulesLabel.alignment = .right
        let syncRulesButton = button(title: Localization.t("Sync Rules..."), action: #selector(showSyncRules))
        syncRulesButton.setAccessibilityLabel(Localization.t("Sync rules"))
        syncRulesButton.setContextHelp(Localization.t("Open the sync rules editor, where clipboard entries are routed into named sync channels and each device chooses which channels it downloads."))
        grid.addRow(with: [syncRulesLabel, syncRulesButton])
        let syncRulesNote = NSTextField(wrappingLabelWithString: syncRulesGuidanceText)
        syncRulesNote.textColor = .secondaryLabelColor
        syncRulesNote.maximumNumberOfLines = 3
        syncRulesNote.setAccessibilityLabel(Localization.t("Sync rules guidance"))
        grid.addRow(with: [NSGridCell.emptyContentView, syncRulesNote])

        addRow(Localization.t("Show history hotkey"), showHotkeyField)
        addRow(Localization.t("Toggle monitoring hotkey"), toggleHotkeyField)
        addRow(Localization.t("Save current clipboard hotkey, optional"), saveCurrentClipboardHotkeyField)
        addRow(Localization.t("Quick Clip hotkey, optional"), quickClipHotkeyField)
        quickClipHotkeyField.setContextHelp(Localization.t("Show or hide one unfinished Quick Clip. Hiding keeps the draft until it is saved, cancelled, or Paxclip quits. ") + (quickClipHotkeyField.contextHelpText ?? ""))
        confirmSingleModifierHotkeysCheckbox.setAccessibilityLabel(Localization.t("Warn before saving single-modifier global hotkeys"))
        confirmSingleModifierHotkeysCheckbox.setContextHelp(Localization.t("When checked, Paxclip warns before saving an allowed global hotkey that uses only one modifier. You can also turn this warning off from its confirmation dialog."))
        grid.addRow(with: [NSGridCell.emptyContentView, confirmSingleModifierHotkeysCheckbox])
        addRow(Localization.t("History password"), passwordField)
        rememberPasswordCheckbox.setAccessibilityLabel(Localization.t("Remember history password in Keychain"))
        rememberPasswordCheckbox.setContextHelp(Localization.t("When checked, Paxclip stores the history password in this Mac user's Keychain. When unchecked, Paxclip asks for the password each app session and keeps it only in memory."))
        grid.addRow(with: [NSGridCell.emptyContentView, rememberPasswordCheckbox])
        addIgnoredApplicationsRow(to: grid)
        showHotkeyField.hotkeyDelegate = self
        toggleHotkeyField.hotkeyDelegate = self
        saveCurrentClipboardHotkeyField.hotkeyDelegate = self
        quickClipHotkeyField.hotkeyDelegate = self

        monitoringCheckbox.target = nil
        monitoringCheckbox.action = nil
        monitoringCheckbox.setAccessibilityLabel(Localization.t("Monitoring enabled"))
        grid.addRow(with: [NSGridCell.emptyContentView, monitoringCheckbox])
        captureUniversalClipboardCheckbox.setAccessibilityLabel(Localization.t("Save Universal Clipboard items to history"))
        captureUniversalClipboardCheckbox.setAccessibilityRole(.checkBox)
        captureUniversalClipboardCheckbox.setContextHelp(Localization.t("On by default. Turn this off to skip automatic history capture of items macOS identifies as coming from another Apple device. You can still paste or deliberately save those items."))
        grid.addRow(with: [NSGridCell.emptyContentView, captureUniversalClipboardCheckbox])

        soundsCheckbox.target = nil
        soundsCheckbox.action = nil
        soundsCheckbox.setAccessibilityLabel(Localization.t("Play sounds"))
        soundsCheckbox.setContextHelp(Localization.t("When checked, Paxclip plays sounds for copy, remote sync, monitoring on, monitoring off, and skipped clipboard events."))
        grid.addRow(with: [NSGridCell.emptyContentView, soundsCheckbox])

        clipMergeCheckbox.target = self
        clipMergeCheckbox.action = #selector(clipMergeSettingChanged)
        clipMergeCheckbox.setAccessibilityLabel(Localization.t("Enable ClipMerge"))
        clipMergeCheckbox.setContextHelp(Localization.t("When checked, copying the same text or file selection twice within the merge window appends it to the clipboard. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, clipMergeCheckbox])
        clipMergeWindowField.setAccessibilityLabel(Localization.t("ClipMerge window in milliseconds"))
        addRow(Localization.t("ClipMerge window, milliseconds"), clipMergeWindowField)
        clipMergeSeparatorPopup.addItems(withTitles: ["New line", "Blank line", "Space", "Comma and space", "Custom"].map { NSLocalizedString($0, comment: "") })
        clipMergeSeparatorPopup.target = self
        clipMergeSeparatorPopup.action = #selector(clipMergeSettingChanged)
        clipMergeSeparatorPopup.setAccessibilityLabel(Localization.t("ClipMerge text separator"))
        addRow(Localization.t("ClipMerge text separator"), clipMergeSeparatorPopup)
        clipMergeCustomSeparatorField.setAccessibilityLabel(Localization.t("Custom ClipMerge text separator"))
        clipMergeCustomSeparatorField.setContextHelp(Localization.t("Backslash n, backslash r backslash n, and backslash t are supported. Merged formatted text becomes plain text."))
        addRow(Localization.t("Custom separator"), clipMergeCustomSeparatorField)
        multipleEntrySeparatorPopup.addItems(withTitles: ["No separator", "New line", "Blank line", "Space", "Comma and space", "Custom"].map { NSLocalizedString($0, comment: "") })
        multipleEntrySeparatorPopup.target = self
        multipleEntrySeparatorPopup.action = #selector(multipleEntrySeparatorChanged)
        multipleEntrySeparatorPopup.setAccessibilityLabel(Localization.t("Multiple selected entries separator"))
        addRow(Localization.t("Multiple-entry separator"), multipleEntrySeparatorPopup)
        multipleEntryCustomSeparatorField.setAccessibilityLabel(Localization.t("Custom multiple-entry separator"))
        multipleEntryCustomSeparatorField.setContextHelp(Localization.t("Backslash n, backslash r backslash n, and backslash t are supported."))
        addRow(Localization.t("Custom multiple-entry separator"), multipleEntryCustomSeparatorField)

        runAtStartupCheckbox.target = nil
        runAtStartupCheckbox.action = nil
        runAtStartupCheckbox.setAccessibilityLabel(Localization.t("Run Paxclip at login"))
        grid.addRow(with: [NSGridCell.emptyContentView, runAtStartupCheckbox])

        captureClipboardOnStartupCheckbox.target = nil
        captureClipboardOnStartupCheckbox.action = nil
        captureClipboardOnStartupCheckbox.setAccessibilityLabel(Localization.t("Add current clipboard item to Paxclip on start"))
        captureClipboardOnStartupCheckbox.setContextHelp(Localization.t("When checked, Paxclip tries to add the current Mac clipboard item to history once when Paxclip starts. This is off by default and still follows monitoring, ignored application, concealed pasteboard, and sensitive data settings."))
        grid.addRow(with: [NSGridCell.emptyContentView, captureClipboardOnStartupCheckbox])

        autoCopyRemoteCheckbox.target = nil
        autoCopyRemoteCheckbox.action = nil
        autoCopyRemoteCheckbox.setAccessibilityLabel(Localization.t("Copy latest remote text to this Mac clipboard"))
        autoCopyRemoteCheckbox.setContextHelp(Localization.t("When enabled, new text copied on another device sharing this database is placed on this Mac clipboard. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, autoCopyRemoteCheckbox])

        pasteAfterEnterCheckbox.target = nil
        pasteAfterEnterCheckbox.action = nil
        pasteAfterEnterCheckbox.setAccessibilityLabel(Localization.t("After Enter, paste into the previous application"))
        pasteAfterEnterCheckbox.setContextHelp(Localization.t("When checked, pressing Enter on a Text or Links history entry copies it, closes Paxclip, returns to the previously active application, and pastes it. macOS will ask for permission to let Paxclip send the paste command. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, pasteAfterEnterCheckbox])

        dynamicHistoryModeCheckbox.target = nil
        dynamicHistoryModeCheckbox.action = nil
        dynamicHistoryModeCheckbox.setAccessibilityLabel(Localization.t("Open history to the most recent clipboard type"))
        dynamicHistoryModeCheckbox.setContextHelp(Localization.t("When checked, opening history selects Text, Links, or Files according to the most recent clipboard data Paxclip accepted during this run. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, dynamicHistoryModeCheckbox])

        linksHistoryCheckbox.target = nil
        linksHistoryCheckbox.action = nil
        linksHistoryCheckbox.setAccessibilityLabel(Localization.t("Show Links history tab"))
        linksHistoryCheckbox.setContextHelp(Localization.t("When checked, copied HTTP and HTTPS links that are the whole clipboard entry also appear in a separate Links history tab. When unchecked, links remain in Text history."))
        grid.addRow(with: [NSGridCell.emptyContentView, linksHistoryCheckbox])

        richTextHistoryCheckbox.target = self
        richTextHistoryCheckbox.action = #selector(richTextHistoryChanged)
        richTextHistoryCheckbox.setAccessibilityLabel(Localization.t("Preserve copied formatting and show Rich Text history"))
        richTextHistoryCheckbox.setContextHelp(Localization.t("When checked, Paxclip preserves available HTML and RTF formatting alongside plain text and shows the Rich Text history tab. Enable this before copying formatted content. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, richTextHistoryCheckbox])

        includeImagesCheckbox.target = self
        includeImagesCheckbox.action = #selector(imageHistorySettingChanged)
        includeImagesCheckbox.setAccessibilityLabel(Localization.t("Include images in Rich Text history"))
        includeImagesCheckbox.setContextHelp(includeImagesEnabledAccessibilityHelp)
        grid.addRow(with: [NSGridCell.emptyContentView, includeImagesCheckbox])

        alsoAddCopiedImageFilesCheckbox.target = nil
        alsoAddCopiedImageFilesCheckbox.action = nil
        alsoAddCopiedImageFilesCheckbox.setAccessibilityLabel(Localization.t("Also add copied PNG and JPEG files to Rich Text history"))
        alsoAddCopiedImageFilesCheckbox.setContextHelp(Localization.t("When checked, copying exactly one local PNG or JPEG file keeps the normal File History event and also adds the image to Rich Text history. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, alsoAddCopiedImageFilesCheckbox])
        includeImagesPrivacyLabel.textColor = .secondaryLabelColor
        includeImagesPrivacyLabel.setAccessibilityLabel(Localization.t("Image metadata privacy"))
        grid.addRow(with: [NSGridCell.emptyContentView, includeImagesPrivacyLabel])

        confirmDeletionsCheckbox.target = nil
        confirmDeletionsCheckbox.action = nil
        confirmDeletionsCheckbox.setAccessibilityLabel(Localization.t("Confirm before deleting entries"))
        grid.addRow(with: [NSGridCell.emptyContentView, confirmDeletionsCheckbox])

        confirmWebsiteTitleRequestsCheckbox.target = nil
        confirmWebsiteTitleRequestsCheckbox.action = nil
        confirmWebsiteTitleRequestsCheckbox.setAccessibilityLabel(Localization.t("Ask before contacting a website for its title"))
        confirmWebsiteTitleRequestsCheckbox.setContextHelp(Localization.t("When checked, the Use Website Title as Name command asks before contacting the selected public website. You can also turn this prompt off from its confirmation dialog."))
        grid.addRow(with: [NSGridCell.emptyContentView, confirmWebsiteTitleRequestsCheckbox])

        autoNameCopiedWebsiteLinksCheckbox.target = nil
        autoNameCopiedWebsiteLinksCheckbox.action = nil
        autoNameCopiedWebsiteLinksCheckbox.setAccessibilityLabel(Localization.t("Automatically name copied website links from page headings"))
        autoNameCopiedWebsiteLinksCheckbox.setContextHelp(Localization.t("When checked, newly copied unnamed public website links can be contacted once in the background to read their page title. Existing, imported, synchronized, private-looking and unsafe links are never scanned. This is off by default."))
        grid.addRow(with: [NSGridCell.emptyContentView, autoNameCopiedWebsiteLinksCheckbox])

        updateFrequencyPopup.addItems(withTitles: ["Never", "At startup", "Hourly", "Daily"].map { NSLocalizedString($0, comment: "") })
        updateFrequencyPopup.setAccessibilityLabel(Localization.t("Check for updates"))
        addRow(Localization.t("Check for updates"), updateFrequencyPopup)

        installUpdatesSilentlyCheckbox.target = nil
        installUpdatesSilentlyCheckbox.action = nil
        installUpdatesSilentlyCheckbox.setAccessibilityLabel(Localization.t("Install updates silently"))
        installUpdatesSilentlyCheckbox.setContextHelp(Localization.t("When checked, Paxclip installs available Mac updates in the background and relaunches itself."))
        grid.addRow(with: [NSGridCell.emptyContentView, installUpdatesSilentlyCheckbox])

        sensitiveDataModePopup.addItems(withTitles: ["Off", "Exclude from history"].map { NSLocalizedString($0, comment: "") })
        sensitiveDataModePopup.setAccessibilityLabel(Localization.t("Sensitive data mode"))
        addRow(Localization.t("Sensitive data mode"), sensitiveDataModePopup)
        addSensitiveDataPresetsRow(to: grid)

        fileTransferEnabledCheckbox.target = self
        fileTransferEnabledCheckbox.action = #selector(fileTransferEnabledChanged)
        fileTransferEnabledCheckbox.setAccessibilityLabel(Localization.t("Enable cross-device file clipboard"))
        fileTransferEnabledCheckbox.setContextHelp(Localization.t("When enabled, copying files or folders can send them to your paired Paxclip devices on this local network. Pairing works even while this is off."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferEnabledCheckbox])

        fileTransferDiscoveryCheckbox.setAccessibilityLabel(Localization.t("Discover nearby Paxclip devices automatically"))
        fileTransferDiscoveryCheckbox.setContextHelp(Localization.t("When enabled, this Mac advertises itself and lists other Paxclip devices on the local network in the Pair a Device window. Pairing by address still works when it is off."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferDiscoveryCheckbox])

        fileTransferAutoReceiveCheckbox.setAccessibilityLabel(Localization.t("Automatically receive files from paired devices"))
        fileTransferAutoReceiveCheckbox.setContextHelp(Localization.t("When enabled, files sent by a paired device are downloaded, checked and placed on this clipboard automatically."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferAutoReceiveCheckbox])

        fileTransferSyncTextCheckbox.setAccessibilityLabel(Localization.t("Also send copied text to the paired device"))
        fileTransferSyncTextCheckbox.setContextHelp(Localization.t("When enabled, copied text is sent to the paired device and can be pasted there without saving a file. Text excluded by your sensitive-data settings is never sent."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferSyncTextCheckbox])

        fileTransferBroadcastCheckbox.setAccessibilityLabel(Localization.t("Send copies to every paired device"))
        fileTransferBroadcastCheckbox.setContextHelp(Localization.t("When enabled, a copied selection goes to every paired device. Otherwise it goes only to the preferred device."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferBroadcastCheckbox])

        fileTransferAllowUnpairedCheckbox.setAccessibilityLabel(Localization.t("Ask before receiving files from devices that are not paired"))
        fileTransferAllowUnpairedCheckbox.setContextHelp(Localization.t("When enabled, a nearby Paxclip device that is not paired can ask you to accept its files. Every offer still needs your approval, and accepting one never adds the sender to the paired list."))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferAllowUnpairedCheckbox])

        let fileTransferUnpairedNote = NSTextField(wrappingLabelWithString: Localization.t("A direct send always waits for you to choose Save and pick a folder. The sender name comes from the other device; only its certificate pin is verified."))
        fileTransferUnpairedNote.textColor = .secondaryLabelColor
        fileTransferUnpairedNote.maximumNumberOfLines = 3
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferUnpairedNote])

        fileTransferCacheDirectoryField.setAccessibilityLabel(Localization.t("File transfer cache folder"))
        fileTransferCacheDirectoryField.setContextHelp(Localization.t("Folder where received files wait until you paste them or the retention period passes. Empty means the default FileTransferCache folder inside the Paxclip data folder."))
        fileTransferBrowseButton.target = self
        fileTransferBrowseButton.action = #selector(chooseFileTransferCacheFolder)
        fileTransferBrowseButton.bezelStyle = .rounded
        fileTransferBrowseButton.setAccessibilityLabel(Localization.t("Choose the file transfer cache folder"))
        fileTransferBrowseButton.setContextHelp(Localization.t("Choose the folder where received files are kept. Existing cached transfers stay where they are until the cache is cleared."))
        addRow(Localization.t("File transfer cache folder"), fileTransferCacheDirectoryField, fileTransferBrowseButton)

        fileTransferCacheSizeField.setAccessibilityLabel(Localization.t("Maximum cache size in gigabytes"))
        fileTransferCacheSizeField.setContextHelp(Localization.t("Largest amount of disk space received files may use. When the limit is reached, the oldest finished transfers are removed first, but never files the clipboard still references."))
        addRow(Localization.t("Maximum cache size"), fileTransferCacheSizeField, NSTextField(labelWithString: Localization.t("GB")))
        fileTransferRetentionField.setAccessibilityLabel(Localization.t("Keep received files for hours"))
        fileTransferRetentionField.setContextHelp(Localization.t("How long received files stay in the cache before they can be cleaned up. Files still referenced by the clipboard are kept regardless of this value."))
        addRow(Localization.t("Keep received files for"), fileTransferRetentionField, NSTextField(labelWithString: Localization.t("hours")))
        fileTransferConcurrencyPopup.addItems(withTitles: ["1", "2", "3", "4"])
        fileTransferConcurrencyPopup.setAccessibilityLabel(Localization.t("Simultaneous file transfers"))
        fileTransferConcurrencyPopup.setContextHelp(Localization.t("How many outgoing transfers may run at once. Lower values keep disk and network use predictable on slow machines."))
        addRow(Localization.t("Simultaneous transfers"), fileTransferConcurrencyPopup)

        fileTransferPairButton.target = self
        fileTransferPairButton.action = #selector(showFileTransferPairing)
        fileTransferPairButton.setContextHelp(Localization.t("Pair another Paxclip device on this local network. One Mac shows a six-digit code; the other enters that code together with the address and port shown here."))
        fileTransferDevicesButton.target = self
        fileTransferDevicesButton.action = #selector(showFileTransferDevices)
        fileTransferDevicesButton.setContextHelp(Localization.t("Review paired devices, choose which one receives copies by default, or remove trust from a device."))
        fileTransferClearCacheButton.target = self
        fileTransferClearCacheButton.action = #selector(clearFileTransferCache)
        fileTransferClearCacheButton.setContextHelp(Localization.t("Delete received files that are no longer referenced by the clipboard. Running transfers and files you can still paste are kept."))
        let fileTransferButtons = NSStackView(views: [fileTransferPairButton, fileTransferDevicesButton, fileTransferClearCacheButton])
        fileTransferButtons.orientation = .horizontal
        fileTransferButtons.spacing = 8
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferButtons])

        fileTransferStatusLabel.textColor = .secondaryLabelColor
        fileTransferStatusLabel.lineBreakMode = .byWordWrapping
        fileTransferStatusLabel.maximumNumberOfLines = 4
        fileTransferStatusLabel.setAccessibilityLabel(Localization.t("File transfer status"))
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferStatusLabel])

        let fileTransferNote = NSTextField(wrappingLabelWithString: Localization.t("Files travel directly between paired devices on this network. They are checked with SHA-256 before they reach the clipboard, and nothing is uploaded to Paxclip Server. Cut stays on the computer where you pressed it."))
        fileTransferNote.textColor = .secondaryLabelColor
        fileTransferNote.maximumNumberOfLines = 3
        grid.addRow(with: [NSGridCell.emptyContentView, fileTransferNote])

        let saveButton = button(title: Localization.t("Save and Close"), action: #selector(saveClicked))
        let buttonStack = NSStackView(views: [saveButton])
        buttonStack.orientation = .horizontal
        buttonStack.alignment = .trailing
        grid.addRow(with: [NSGridCell.emptyContentView, buttonStack])

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 3
        grid.addRow(with: [NSGridCell.emptyContentView, statusLabel])
    }

    private func addRow(_ label: String, _ field: NSControl, _ trailing: NSView? = nil) {
        guard let grid = window?.contentView?.subviews.first(where: { $0 is NSGridView }) as? NSGridView else { return }
        let labelView = NSTextField(labelWithString: label)
        labelView.alignment = .right
        field.setAccessibilityLabel(label)
        if let trailing {
            let stack = NSStackView(views: [field, trailing])
            stack.orientation = .horizontal
            stack.spacing = 8
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 340).isActive = true
            grid.addRow(with: [labelView, stack])
        } else {
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 430).isActive = true
            grid.addRow(with: [labelView, field])
        }
    }

    private func button(title: String, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        return button
    }

    private func loadFields() {
        machineNameField.stringValue = settings.deviceName
        databasePathField.stringValue = settingsFolderPath(fromDatabasePath: settings.databasePath)
        storageModePopup.selectItem(withTitle: displayStorageMode(settings.storageMode))
        serverUrlField.stringValue = settings.serverUrl
        serverTokenField.stringValue = settings.serverToken
        updateServerAuthorityStatus()
        monitoringCheckbox.state = settings.monitoringEnabled ? .on : .off
        captureUniversalClipboardCheckbox.state = settings.captureUniversalClipboard ? .on : .off
        soundsCheckbox.state = settings.soundsEnabled ? .on : .off
        clipMergeCheckbox.state = settings.clipMergeEnabled ? .on : .off
        clipMergeWindowField.integerValue = settings.clipMergeWindowMilliseconds
        clipMergeSeparatorPopup.selectItem(withTitle: displayClipMergeSeparator(settings.clipMergeSeparatorMode))
        clipMergeCustomSeparatorField.stringValue = settings.clipMergeCustomSeparator
        updateClipMergeAvailability()
        multipleEntrySeparatorPopup.selectItem(withTitle: displayMultipleEntrySeparator(settings.multipleEntrySeparatorMode))
        multipleEntryCustomSeparatorField.stringValue = settings.multipleEntryCustomSeparator
        updateMultipleEntrySeparatorAvailability()
        runAtStartupCheckbox.state = settings.runAtStartup ? .on : .off
        captureClipboardOnStartupCheckbox.state = settings.captureClipboardOnStartup ? .on : .off
        rememberPasswordCheckbox.state = settings.rememberDatabasePassword ? .on : .off
        autoCopyRemoteCheckbox.state = settings.autoCopyLatestRemoteText ? .on : .off
        pasteAfterEnterCheckbox.state = settings.pasteAfterEnter ? .on : .off
        dynamicHistoryModeCheckbox.state = settings.dynamicHistoryMode ? .on : .off
        linksHistoryCheckbox.state = settings.linksHistoryEnabled ? .on : .off
        richTextHistoryCheckbox.state = settings.richTextHistoryEnabled ? .on : .off
        includeImagesCheckbox.state = settings.includeImagesInRichTextHistory ? .on : .off
        alsoAddCopiedImageFilesCheckbox.state = settings.alsoAddCopiedImageFilesToRichTextHistory ? .on : .off
        updateImageHistoryAvailability()
        confirmDeletionsCheckbox.state = settings.confirmDeletions ? .on : .off
        confirmSingleModifierHotkeysCheckbox.state = settings.confirmSingleModifierHotkeys ? .on : .off
        confirmWebsiteTitleRequestsCheckbox.state = settings.confirmWebsiteTitleRequests ? .on : .off
        autoNameCopiedWebsiteLinksCheckbox.state = settings.autoNameCopiedWebsiteLinks ? .on : .off
        installUpdatesSilentlyCheckbox.state = settings.installUpdatesSilently ? .on : .off
        updateFrequencyPopup.selectItem(withTitle: displayUpdateFrequency(settings.updateCheckFrequency))
        sensitiveDataModePopup.selectItem(withTitle: displaySensitiveDataMode(settings.sensitiveDataMode))
        let sensitiveIds = Set(settings.sensitiveDataPresetIds)
        for (id, checkbox) in sensitiveDataPresetCheckboxes {
            checkbox.state = sensitiveIds.contains(id) ? .on : .off
        }
        showHotkeyField.descriptor = settings.showHistoryHotkey
        toggleHotkeyField.descriptor = settings.toggleMonitoringHotkey
        saveCurrentClipboardHotkeyField.descriptor = settings.saveCurrentClipboardHotkey
        quickClipHotkeyField.descriptor = settings.quickClipHotkey
        passwordField.stringValue = ""
        ignoredApplicationsView.string = settings.ignoredApplications.joined(separator: "\n")
        fileTransferEnabledCheckbox.state = settings.fileTransferEnabled ? .on : .off
        fileTransferDiscoveryCheckbox.state = settings.fileTransferDiscoveryEnabled ? .on : .off
        fileTransferAutoReceiveCheckbox.state = settings.fileTransferAutoReceive ? .on : .off
        fileTransferSyncTextCheckbox.state = settings.fileTransferSyncText ? .on : .off
        fileTransferBroadcastCheckbox.state = settings.fileTransferBroadcastToAll ? .on : .off
        fileTransferAllowUnpairedCheckbox.state = settings.fileTransferAllowUnpairedOffers ? .on : .off
        fileTransferCacheDirectoryField.stringValue = settings.fileTransferCacheDirectory
        let cacheGigabytes = Int((Double(settings.fileTransferCacheMaxBytes) / 1_073_741_824).rounded())
        fileTransferCacheSizeField.integerValue = min(max(cacheGigabytes, 1), 1024)
        fileTransferRetentionField.integerValue = settings.fileTransferRetentionHours
        fileTransferConcurrencyPopup.selectItem(withTitle: "\(settings.fileTransferMaxConcurrentTransfers)")
        updateFileTransferAvailability()
        refreshFileTransferStatus()
        statusLabel.stringValue = passwordStatusText()
    }

    private func updateFileTransferAvailability() {
        let on = fileTransferEnabledCheckbox.state == .on
        let controls: [NSControl] = [
            fileTransferDiscoveryCheckbox,
            fileTransferAutoReceiveCheckbox,
            fileTransferSyncTextCheckbox,
            fileTransferBroadcastCheckbox,
            fileTransferAllowUnpairedCheckbox,
            fileTransferCacheDirectoryField,
            fileTransferBrowseButton,
            fileTransferCacheSizeField,
            fileTransferRetentionField,
            fileTransferConcurrencyPopup,
            fileTransferClearCacheButton
        ]
        for control in controls {
            control.isEnabled = on
        }
    }

    private func refreshFileTransferStatus() {
        fileTransferStatusLabel.stringValue = preferencesDelegate?.preferencesWindowFileTransferStatus(self)
            ?? "File transfer is unavailable in this session."
    }

    @objc private func fileTransferEnabledChanged() {
        updateFileTransferAvailability()
    }

    @objc private func chooseFileTransferCacheFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Localization.t("Choose")
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        if panel.runModal() == .OK, let url = panel.url {
            fileTransferCacheDirectoryField.stringValue = url.path
        }
    }

    @objc private func showFileTransferPairing() {
        preferencesDelegate?.preferencesWindowShowFileTransferPairing(self)
    }

    @objc private func showFileTransferDevices() {
        preferencesDelegate?.preferencesWindowShowFileTransferDevices(self)
    }

    @objc private func clearFileTransferCache() {
        let alert = NSAlert()
        alert.messageText = Localization.t("Clear received files?")
        alert.informativeText = Localization.t("Received files that are no longer on the clipboard will be deleted. Files you can still paste and transfers that are still running are kept.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Clear Cache"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.buttons.first?.keyEquivalent = ""
        alert.buttons.last?.keyEquivalent = "\r"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let removed = preferencesDelegate?.preferencesWindowClearFileTransferCache(self) ?? 0
        fileTransferStatusLabel.stringValue = removed > 0
            ? "Cleared \(removed) finished transfer(s)."
            : "There were no finished transfers to clear."
    }

    @objc private func showSyncRules() {
        preferencesDelegate?.preferencesWindowShowSyncRules(self)
    }

    @objc private func chooseSettingsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = Localization.t("Choose")
        if panel.runModal() == .OK, let url = panel.url {
            databasePathField.stringValue = url.path
        }
    }

    @objc private func importServerConnection() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "clpconf") ?? .json]
        panel.prompt = Localization.t("Import")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard fileSize <= 65_536 else { throw ConnectionConfigError.fileTooLarge }
            let details = try ServerSettingsSanitizer.parseConnectionConfig(Data(contentsOf: url))
            let alert = NSAlert()
            alert.messageText = Localization.t("Import Paxclip Server connection?")
            alert.informativeText = Localization.format("Server: {0}{1}\n\nThe token will remain hidden in preferences. Paxclip Server requires a unique history password. Choose Save and Close to apply this connection.", details.address, authoritySummary(details.authority))
            alert.addButton(withTitle: Localization.t("Import"))
            alert.addButton(withTitle: Localization.t("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            storageModePopup.selectItem(withTitle: Localization.t("Paxclip Server"))
            serverUrlField.stringValue = details.address
            serverTokenField.stringValue = details.token
            if let authority = details.authority {
                settings.serverCaCertPem = authority.pem
                settings.serverCaHost = authority.host
            } else if (try? ServerSettingsSanitizer.parseCertificateAuthority(settings.serverCaCertPem, address: details.address)) == nil {
                settings.serverCaCertPem = ""
                settings.serverCaHost = ""
            }
            updateServerAuthorityStatus()
            statusLabel.stringValue = Localization.t("Server connection imported. Enter a history password if needed, then choose Save and Close to apply it.")
            serverUrlField.window?.makeFirstResponder(databasePasswordAvailable ? serverUrlField : passwordField)
        } catch {
            let alert = NSAlert()
            alert.messageText = Localization.t("Could not import server connection")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func exportServerConnection() {
        do {
            let data = try ServerSettingsSanitizer.connectionConfigData(
                address: serverUrlField.stringValue,
                token: serverTokenField.stringValue,
                caCertPEM: settings.serverCaCertPem,
                caHost: settings.serverCaHost
            )
            let alert = NSAlert()
            alert.messageText = Localization.t("Export Paxclip Server connection?")
            alert.informativeText = Localization.t("This file contains the private Paxclip Server token. Anyone with the file can connect to that server. Save it only somewhere you trust, then delete it or move it to a password manager after configuring your devices.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: Localization.t("Export"))
            alert.addButton(withTitle: Localization.t("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType(filenameExtension: "clpconf") ?? .json]
            panel.nameFieldStringValue = "clipvault-server-connection.clpconf"
            panel.canCreateDirectories = true
            panel.prompt = Localization.t("Export")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            statusLabel.stringValue = Localization.t("The Paxclip Server connection file was exported.")
        } catch {
            let alert = NSAlert()
            alert.messageText = Localization.t("Could not export server connection")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func importServerAuthority() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.data]
        panel.prompt = Localization.t("Import")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let fileSize = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard fileSize <= 32 * 1024 else { throw ConnectionConfigError.authorityTooLarge }
            let pem = try String(contentsOf: url, encoding: .utf8)
            guard let authority = try ServerSettingsSanitizer.parseCertificateAuthority(pem, address: serverUrlField.stringValue) else {
                throw ConnectionConfigError.invalidAuthority
            }
            let alert = NSAlert()
            alert.messageText = Localization.t("Import private authority for this server?")
            alert.informativeText = Localization.format("Host: {0}\nSubject: {1}\nExpires: {2}\nSHA-256 fingerprint: {3}\n\nPaxclip will trust this authority only for the displayed server host.", authority.host, authority.subject, authority.expires.formatted(date: .long, time: .omitted), authority.fingerprint)
            alert.alertStyle = .warning
            alert.addButton(withTitle: Localization.t("Import"))
            alert.addButton(withTitle: Localization.t("Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            settings.serverCaCertPem = authority.pem
            settings.serverCaHost = authority.host
            updateServerAuthorityStatus()
        } catch {
            let alert = NSAlert()
            alert.messageText = Localization.t("Could not import private authority")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    @objc private func removeServerAuthority() {
        guard !settings.serverCaCertPem.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = Localization.t("Remove private certificate authority?")
        alert.informativeText = Localization.t("A private-CA server will stop synchronizing unless its authority is trusted by macOS or a new CA-bearing connection file is imported.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Remove"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        settings.serverCaCertPem = ""
        settings.serverCaHost = ""
        updateServerAuthorityStatus()
    }

    private func updateServerAuthorityStatus() {
        guard !settings.serverCaCertPem.isEmpty else {
            serverAuthorityStatus.stringValue = Localization.t("Private certificate authority: Not configured")
            serverAuthorityFingerprint.stringValue = ""
            return
        }
        do {
            guard let authority = try ServerSettingsSanitizer.parseCertificateAuthority(settings.serverCaCertPem, address: serverUrlField.stringValue) else {
                throw ConnectionConfigError.invalidAuthority
            }
            let state = authority.expires <= Date().addingTimeInterval(30 * 24 * 60 * 60)
                ? Localization.t("Expires soon")
                : Localization.format("Configured for {0}", authority.host)
            serverAuthorityStatus.stringValue = Localization.format("Private certificate authority: {0}; subject: {1}; expires: {2}", state, authority.subject, authority.expires.formatted(date: .long, time: .omitted))
            serverAuthorityFingerprint.stringValue = authority.fingerprint
        } catch {
            serverAuthorityStatus.stringValue = Localization.format("Private certificate authority: {0}", error.localizedDescription)
            serverAuthorityFingerprint.stringValue = ""
        }
    }

    private func authoritySummary(_ authority: ServerCertificateAuthority?) -> String {
        guard let authority else { return "" }
        return Localization.format("\n\nThis file configures a private certificate authority only for {0}.\nSubject: {1}\nAuthority expires: {2}\nSHA-256 fingerprint: {3}", authority.host, authority.subject, authority.expires.formatted(date: .long, time: .omitted), authority.fingerprint)
    }

    @objc private func richTextHistoryChanged() {
        updateImageHistoryAvailability()
    }

    @objc private func imageHistorySettingChanged() {
        updateImageHistoryAvailability()
    }

    @objc private func clipMergeSettingChanged() {
        updateClipMergeAvailability()
    }

    @objc private func multipleEntrySeparatorChanged() {
        updateMultipleEntrySeparatorAvailability()
    }

    private func updateClipMergeAvailability() {
        let enabled = clipMergeCheckbox.state == .on
        clipMergeWindowField.isEnabled = enabled
        clipMergeSeparatorPopup.isEnabled = enabled
        clipMergeCustomSeparatorField.isEnabled = enabled && clipMergeSeparatorPopup.titleOfSelectedItem == Localization.t("Custom")
    }

    private func updateMultipleEntrySeparatorAvailability() {
        multipleEntryCustomSeparatorField.isEnabled = multipleEntrySeparatorPopup.titleOfSelectedItem == Localization.t("Custom")
    }

    private func updateImageHistoryAvailability() {
        let enabled = richTextHistoryCheckbox.state == .on
        if !enabled {
            includeImagesCheckbox.state = .off
        }
        includeImagesCheckbox.isEnabled = enabled
        includeImagesCheckbox.setContextHelp(enabled
            ? includeImagesEnabledAccessibilityHelp
            : "Enable Preserve copied formatting and show Rich Text history before including images.")
        let automaticFileCaptureEnabled = enabled && includeImagesCheckbox.state == .on
        if !automaticFileCaptureEnabled {
            alsoAddCopiedImageFilesCheckbox.state = .off
        }
        alsoAddCopiedImageFilesCheckbox.isEnabled = automaticFileCaptureEnabled
        alsoAddCopiedImageFilesCheckbox.setContextHelp(automaticFileCaptureEnabled
            ? "When checked, copying exactly one local PNG or JPEG file keeps the normal File History event and also adds the image to Rich Text history. This is off by default."
            : "Enable Rich Text history and Include images in Rich Text history before also adding copied image files.")
    }

    @objc private func saveClicked() {
        guard let show = showHotkeyField.descriptor ?? HotkeyDescriptor.parse(showHotkeyField.stringValue), show.isValid else {
            statusLabel.stringValue = Localization.t("Show history hotkey must use two modifiers, or one modifier with F1-F12, Grave, Backslash, or ISO section. Escape, Tab, Backspace, Return, Space, and Command+Grave are not available.")
            return
        }
        guard let toggle = toggleHotkeyField.descriptor ?? HotkeyDescriptor.parse(toggleHotkeyField.stringValue), toggle.isValid else {
            statusLabel.stringValue = Localization.t("Toggle monitoring hotkey must use two modifiers, or one modifier with F1-F12, Grave, Backslash, or ISO section. Escape, Tab, Backspace, Return, Space, and Command+Grave are not available.")
            return
        }
        guard show != toggle else {
            statusLabel.stringValue = Localization.t("Show history and toggle monitoring cannot use the same hotkey.")
            return
        }
        let saveHotkeyText = saveCurrentClipboardHotkeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let saveCurrentClipboardHotkey: HotkeyDescriptor?
        if saveHotkeyText.isEmpty {
            saveCurrentClipboardHotkey = nil
        } else if let captured = saveCurrentClipboardHotkeyField.descriptor ?? HotkeyDescriptor.parse(saveHotkeyText), captured.isValid {
            saveCurrentClipboardHotkey = captured
        } else {
            statusLabel.stringValue = Localization.t("Save current clipboard hotkey must be blank or use a valid global hotkey.")
            return
        }
        guard saveCurrentClipboardHotkey != show, saveCurrentClipboardHotkey != toggle else {
            statusLabel.stringValue = Localization.t("Save current clipboard must use a different hotkey from Show History and Toggle Monitoring.")
            return
        }
        guard saveCurrentClipboardHotkey == nil || !settings.quickCopyHotkeys.values.contains(saveCurrentClipboardHotkey!) else {
            statusLabel.stringValue = Localization.t("Save current clipboard cannot use a hotkey already assigned to Quick Paste.")
            return
        }
        let quickClipHotkeyText = quickClipHotkeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let quickClipHotkey: HotkeyDescriptor?
        if quickClipHotkeyText.isEmpty {
            quickClipHotkey = nil
        } else if let captured = quickClipHotkeyField.descriptor ?? HotkeyDescriptor.parse(quickClipHotkeyText), captured.isValid {
            quickClipHotkey = captured
        } else {
            statusLabel.stringValue = Localization.t("Quick Clip hotkey must be blank or use a valid global hotkey.")
            return
        }
        let reservedHotkeys = [show, toggle, saveCurrentClipboardHotkey].compactMap { $0 }
        guard quickClipHotkey == nil || !reservedHotkeys.contains(quickClipHotkey!) else {
            statusLabel.stringValue = Localization.t("Quick Clip must use a different hotkey from Show History, Toggle Monitoring, and Save Current Clipboard.")
            return
        }
        guard quickClipHotkey == nil || !settings.quickCopyHotkeys.values.contains(quickClipHotkey!) else {
            statusLabel.stringValue = Localization.t("Quick Clip cannot use a hotkey already assigned to Quick Paste.")
            return
        }
        guard confirmSingleModifierHotkeys(show: show, toggle: toggle, saveCurrentClipboard: saveCurrentClipboardHotkey, quickClip: quickClipHotkey) else {
            return
        }
        let selectedStorageMode = storedStorageMode(storageModePopup.titleOfSelectedItem ?? "")
        let enteredPassword = passwordField.stringValue
        guard selectedStorageMode != "Server" || !enteredPassword.isEmpty || databasePasswordAvailable else {
            statusLabel.stringValue = Localization.t("Paxclip Server requires a unique history password before the connection can be saved.")
            passwordField.window?.makeFirstResponder(passwordField)
            return
        }
        let normalizedServerURL = ServerSettingsSanitizer.cleanURL(serverUrlField.stringValue)
        if !settings.serverCaCertPem.isEmpty {
            do {
                guard let authority = try ServerSettingsSanitizer.parseCertificateAuthority(settings.serverCaCertPem, address: normalizedServerURL),
                      settings.serverCaHost.isEmpty || authority.host.caseInsensitiveCompare(settings.serverCaHost) == .orderedSame
                else { throw ConnectionConfigError.authorityHostMismatch }
                settings.serverCaCertPem = authority.pem
                settings.serverCaHost = authority.host
            } catch {
                let alert = NSAlert()
                alert.messageText = Localization.t("Remove private authority and save changed server?")
                alert.informativeText = Localization.t("The server host or connection scheme no longer matches the configured private authority. Remove that authority and save the new server address?")
                alert.alertStyle = .warning
                alert.addButton(withTitle: Localization.t("Remove and Save"))
                alert.addButton(withTitle: Localization.t("Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                settings.serverCaCertPem = ""
                settings.serverCaHost = ""
            }
        }
        settings.databasePath = normalizedDatabasePath(databasePathField.stringValue)
        let requestedMachineName = machineNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedMachineName.isEmpty else {
            statusLabel.stringValue = Localization.t("Device name cannot be blank.")
            machineNameField.window?.makeFirstResponder(machineNameField)
            return
        }
        settings.deviceName = requestedMachineName
        settings.storageMode = selectedStorageMode
        settings.serverUrl = normalizedServerURL
        settings.serverToken = ServerSettingsSanitizer.cleanToken(serverTokenField.stringValue)
        serverUrlField.stringValue = settings.serverUrl
        serverTokenField.stringValue = settings.serverToken
        settings.monitoringEnabled = monitoringCheckbox.state == .on
        settings.captureUniversalClipboard = captureUniversalClipboardCheckbox.state == .on
        settings.soundsEnabled = soundsCheckbox.state == .on
        settings.clipMergeEnabled = clipMergeCheckbox.state == .on
        settings.clipMergeWindowMilliseconds = ClipMergeDetector.normalizeWindow(clipMergeWindowField.integerValue)
        settings.clipMergeSeparatorMode = storedClipMergeSeparator(clipMergeSeparatorPopup.titleOfSelectedItem ?? "New line")
        settings.clipMergeCustomSeparator = clipMergeCustomSeparatorField.stringValue
        settings.multipleEntrySeparatorMode = storedMultipleEntrySeparator(multipleEntrySeparatorPopup.titleOfSelectedItem ?? "Blank line")
        settings.multipleEntryCustomSeparator = multipleEntryCustomSeparatorField.stringValue
        settings.runAtStartup = runAtStartupCheckbox.state == .on
        settings.captureClipboardOnStartup = captureClipboardOnStartupCheckbox.state == .on
        settings.rememberDatabasePassword = rememberPasswordCheckbox.state == .on
        settings.autoCopyLatestRemoteText = autoCopyRemoteCheckbox.state == .on
        settings.pasteAfterEnter = pasteAfterEnterCheckbox.state == .on
        settings.dynamicHistoryMode = dynamicHistoryModeCheckbox.state == .on
        settings.linksHistoryEnabled = linksHistoryCheckbox.state == .on
        settings.richTextHistoryEnabled = richTextHistoryCheckbox.state == .on
        settings.includeImagesInRichTextHistory = settings.richTextHistoryEnabled && includeImagesCheckbox.state == .on
        settings.alsoAddCopiedImageFilesToRichTextHistory = EmbeddedImageFileImport.automaticCaptureEnabled(
            richTextHistoryEnabled: settings.richTextHistoryEnabled,
            includeImagesEnabled: settings.includeImagesInRichTextHistory,
            alsoAddCopiedImageFilesEnabled: alsoAddCopiedImageFilesCheckbox.state == .on
        )
        settings.confirmDeletions = confirmDeletionsCheckbox.state == .on
        settings.confirmSingleModifierHotkeys = confirmSingleModifierHotkeysCheckbox.state == .on
        settings.confirmWebsiteTitleRequests = confirmWebsiteTitleRequestsCheckbox.state == .on
        settings.autoNameCopiedWebsiteLinks = autoNameCopiedWebsiteLinksCheckbox.state == .on
        settings.lastSelectedHistoryTab = HistoryTabID.normalize(settings.lastSelectedHistoryTab, linksEnabled: settings.linksHistoryEnabled, richTextEnabled: settings.richTextHistoryEnabled)
        settings.installUpdatesSilently = installUpdatesSilentlyCheckbox.state == .on
        settings.updateCheckFrequency = storedUpdateFrequency(updateFrequencyPopup.titleOfSelectedItem ?? "Never")
        settings.sensitiveDataMode = storedSensitiveDataMode(sensitiveDataModePopup.titleOfSelectedItem ?? "Off")
        settings.sensitiveDataPresetIds = sensitiveDataPresetCheckboxes
            .filter { $0.value.state == .on }
            .map(\.key)
            .sorted()
        settings.showHistoryHotkey = show
        settings.toggleMonitoringHotkey = toggle
        settings.saveCurrentClipboardHotkey = saveCurrentClipboardHotkey
        settings.quickClipHotkey = quickClipHotkey
        settings.ignoredApplications = normalizedIgnoredApplications(ignoredApplicationsView.string)
        settings.fileTransferEnabled = fileTransferEnabledCheckbox.state == .on
        settings.fileTransferDiscoveryEnabled = fileTransferDiscoveryCheckbox.state == .on
        settings.fileTransferAutoReceive = fileTransferAutoReceiveCheckbox.state == .on
        settings.fileTransferSyncText = fileTransferSyncTextCheckbox.state == .on
        settings.fileTransferBroadcastToAll = fileTransferBroadcastCheckbox.state == .on
        settings.fileTransferAllowUnpairedOffers = fileTransferAllowUnpairedCheckbox.state == .on
        settings.fileTransferCacheDirectory = ClipmanSettings.normalizeFileTransferCacheDirectory(fileTransferCacheDirectoryField.stringValue)
        let cacheGigabytes = min(max(fileTransferCacheSizeField.integerValue, 1), 1024)
        settings.fileTransferCacheMaxBytes = Int64(cacheGigabytes) * 1_073_741_824
        settings.fileTransferRetentionHours = ClipmanSettings.normalizeFileTransferRetentionHours(fileTransferRetentionField.integerValue)
        settings.fileTransferMaxConcurrentTransfers = ClipmanSettings.normalizeFileTransferMaxConcurrentTransfers(
            Int(fileTransferConcurrencyPopup.titleOfSelectedItem ?? "2") ?? 2
        )
        let password = enteredPassword.isEmpty ? nil : enteredPassword
        guard preferencesDelegate?.preferencesWindow(self, didUpdate: settings, passwordToSave: password) != false else {
            return
        }
        statusLabel.stringValue = Localization.t("Preferences saved.")
        window?.close()
    }

    private func confirmSingleModifierHotkeys(show: HotkeyDescriptor, toggle: HotkeyDescriptor, saveCurrentClipboard: HotkeyDescriptor?, quickClip: HotkeyDescriptor?) -> Bool {
        guard confirmSingleModifierHotkeysCheckbox.state == .on else {
            return true
        }
        guard show.usesSingleModifier || toggle.usesSingleModifier || saveCurrentClipboard?.usesSingleModifier == true || quickClip?.usesSingleModifier == true else {
            return true
        }

        let alert = NSAlert()
        alert.messageText = Localization.t("Keep single-modifier hotkey?")
        alert.informativeText = Localization.t("One of your global hotkeys uses only one modifier. Paxclip allows this for compatibility, but it is more likely to conflict with other apps or keyboard layouts.")
        alert.addButton(withTitle: Localization.t("Keep"))
        alert.addButton(withTitle: Localization.t("Go Back"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = Localization.t("Do not show this warning again")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if alert.suppressionButton?.state == .on {
                confirmSingleModifierHotkeysCheckbox.state = .off
                settings.confirmSingleModifierHotkeys = false
            }
            return true
        }
        statusLabel.stringValue = Localization.t("Single-modifier hotkey not saved.")
        return false
    }

    func hotkeyCaptureFieldDidChange(_ field: HotkeyCaptureField) {
        statusLabel.stringValue = Localization.format("Captured {0}.", field.stringValue)
    }

    private func passwordStatusText() -> String {
        if historyIsEncrypted {
            if settings.rememberDatabasePassword && rememberedPasswordExists {
                return Localization.t("Database encryption is on. The password is saved in Keychain, so the password field is blank for security. Leave it blank to keep the saved password.")
            }
            if settings.rememberDatabasePassword {
                return Localization.t("Database encryption is on. Remember in Keychain is enabled, but no saved password was found yet. Enter the password to save it.")
            }
            return Localization.t("Database encryption is on. The password is not saved; Paxclip will ask for it each app session. Leave the field blank to keep the current session password.")
        }
        if settings.rememberDatabasePassword && rememberedPasswordExists {
            return Localization.t("Database encryption will be used when Paxclip next writes history. The password is saved in Keychain and the field is blank for security.")
        }
        return Localization.t("Database encryption is off. Type and save a history password to encrypt future history writes, or leave it blank for no password.")
    }

    private func normalizedDatabasePath(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(fileURLWithPath: trimmed)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return url.appendingPathComponent("clipvault-history.clipdb").path
        }
        if url.lastPathComponent.lowercased() == "settings" || url.pathExtension.isEmpty {
            return url.appendingPathComponent("clipvault-history.clipdb").path
        }
        return trimmed
    }

    private func settingsFolderPath(fromDatabasePath value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let url = URL(fileURLWithPath: trimmed)
        if url.lastPathComponent.lowercased() == "clipvault-history.clipdb" {
            return url.deletingLastPathComponent().path
        }
        if url.pathExtension.lowercased() == "clipdb" {
            return url.deletingLastPathComponent().path
        }
        return trimmed
    }

    /// Compares a possibly translated popup title with an English option, accepting
    /// either the English original or the current translation. This keeps selections
    /// working after the language changes, mirroring the Windows/Linux matching.
    private func matchesChoice(_ value: String, _ english: String) -> Bool {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(Localization.t(english)) == .orderedSame
    }

    private func displayStorageMode(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Server") == .orderedSame
            ? Localization.t("Paxclip Server")
            : Localization.t("Local or shared folder")
    }

    private func storedStorageMode(_ value: String) -> String {
        matchesChoice(value, "Paxclip Server") || matchesChoice(value, "Server") ? "Server" : "File"
    }

    private func displayUpdateFrequency(_ value: String) -> String {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "startup", "atstartup", "at startup": return Localization.t("At startup")
        case "hourly": return Localization.t("Hourly")
        case "daily": return Localization.t("Daily")
        default: return Localization.t("Never")
        }
    }

    private func storedUpdateFrequency(_ value: String) -> String {
        if matchesChoice(value, "At startup") || matchesChoice(value, "AtStartup") { return "AtStartup" }
        if matchesChoice(value, "Hourly") { return "Hourly" }
        if matchesChoice(value, "Daily") { return "Daily" }
        return "Never"
    }

    private func displayClipMergeSeparator(_ value: String) -> String {
        switch ClipmanSettings.normalizeClipMergeSeparatorMode(value) {
        case "BlankLine": return Localization.t("Blank line")
        case "Space": return Localization.t("Space")
        case "CommaSpace": return Localization.t("Comma and space")
        case "Custom": return Localization.t("Custom")
        default: return Localization.t("New line")
        }
    }

    private func storedClipMergeSeparator(_ value: String) -> String {
        if matchesChoice(value, "Blank line") { return "BlankLine" }
        if matchesChoice(value, "Space") { return "Space" }
        if matchesChoice(value, "Comma and space") { return "CommaSpace" }
        if matchesChoice(value, "Custom") { return "Custom" }
        return "NewLine"
    }

    private func displayMultipleEntrySeparator(_ value: String) -> String {
        switch ClipmanSettings.normalizeMultipleEntrySeparatorMode(value) {
        case "None": return Localization.t("No separator")
        case "NewLine": return Localization.t("New line")
        case "Space": return Localization.t("Space")
        case "CommaSpace": return Localization.t("Comma and space")
        case "Custom": return Localization.t("Custom")
        default: return Localization.t("Blank line")
        }
    }

    private func storedMultipleEntrySeparator(_ value: String) -> String {
        if matchesChoice(value, "No separator") { return "None" }
        if matchesChoice(value, "New line") { return "NewLine" }
        if matchesChoice(value, "Space") { return "Space" }
        if matchesChoice(value, "Comma and space") { return "CommaSpace" }
        if matchesChoice(value, "Custom") { return "Custom" }
        return "BlankLine"
    }

    private func displaySensitiveDataMode(_ value: String) -> String {
        SensitiveDataExclusion.normalizeMode(value) == SensitiveDataExclusion.modeExclude
            ? Localization.t("Exclude from history")
            : Localization.t("Off")
    }

    private func storedSensitiveDataMode(_ value: String) -> String {
        matchesChoice(value, "Exclude from history")
            ? SensitiveDataExclusion.modeExclude
            : SensitiveDataExclusion.modeOff
    }

    private func addIgnoredApplicationsRow(to grid: NSGridView) {
        let labelView = NSTextField(labelWithString: Localization.t("Ignored applications"))
        labelView.alignment = .right
        ignoredApplicationsView.isRichText = false
        ignoredApplicationsView.isAutomaticQuoteSubstitutionEnabled = false
        ignoredApplicationsView.isAutomaticDashSubstitutionEnabled = false
        ignoredApplicationsView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        ignoredApplicationsView.setAccessibilityLabel(Localization.t("Ignored applications"))
        ignoredApplicationsView.setContextHelp(Localization.t("One Mac app name, bundle identifier, or executable name per line, such as Safari, com.apple.TextEdit, or KeePassXC."))

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = ignoredApplicationsView
        scroll.heightAnchor.constraint(equalToConstant: 96).isActive = true
        scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 430).isActive = true
        grid.addRow(with: [labelView, scroll])

        let note = NSTextField(labelWithString: Localization.t("One Mac app name, bundle identifier, or executable name per line. Examples: Safari, com.apple.TextEdit, KeePassXC."))
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 2
        grid.addRow(with: [NSGridCell.emptyContentView, note])
    }

    private func addSensitiveDataPresetsRow(to grid: NSGridView) {
        let labelView = NSTextField(labelWithString: Localization.t("Exclusion presets"))
        labelView.alignment = .right
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        sensitiveDataPresetCheckboxes.removeAll()
        for preset in SensitiveDataExclusion.builtInPresets {
            let checkbox = NSButton(checkboxWithTitle: preset.name, target: nil, action: nil)
            checkbox.setAccessibilityLabel(preset.name)
            checkbox.setContextHelp(Localization.t("When checked, this preset is excluded from automatic clipboard history if sensitive data mode is set to Exclude from history."))
            sensitiveDataPresetCheckboxes[preset.id] = checkbox
            stack.addArrangedSubview(checkbox)
        }
        grid.addRow(with: [labelView, stack])

        let note = NSTextField(labelWithString: Localization.t("Sensitive data exclusions apply only to automatic clipboard capture. They do not alter the Mac clipboard, existing history, explicit imports, or entries copied from Paxclip. Presets are off by default."))
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byWordWrapping
        note.maximumNumberOfLines = 3
        grid.addRow(with: [NSGridCell.emptyContentView, note])
    }

    private func normalizedIgnoredApplications(_ value: String) -> [String] {
        var seen = Set<String>()
        return value
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .filter { item in
                let key = item.lowercased()
                guard !seen.contains(key) else { return false }
                seen.insert(key)
                return true
            }
    }
}
