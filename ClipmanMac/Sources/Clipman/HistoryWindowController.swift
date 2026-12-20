import AppKit
import Carbon
import ClipmanCore

private enum HistoryMenuKey {
    static let f2 = String(UnicodeScalar(NSF2FunctionKey)!)
    static let f3 = String(UnicodeScalar(NSF3FunctionKey)!)
    static let f4 = String(UnicodeScalar(NSF4FunctionKey)!)
    static let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
    static let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
    static let left = String(UnicodeScalar(NSLeftArrowFunctionKey)!)
    static let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
    static let home = String(UnicodeScalar(NSHomeFunctionKey)!)
    static let end = String(UnicodeScalar(NSEndFunctionKey)!)
    static let pageUp = String(UnicodeScalar(NSPageUpFunctionKey)!)
    static let pageDown = String(UnicodeScalar(NSPageDownFunctionKey)!)
}

private final class MetadataTableDataSource: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private let rows: [(String, String)]

    init(rows: [(String, String)]) {
        self.rows = rows
        super.init()
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let value = tableColumn?.identifier.rawValue == "value" ? rows[row].1 : rows[row].0
        let identifier = NSUserInterfaceItemIdentifier(tableColumn?.identifier.rawValue ?? "detail")
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            cell.textField = field
            cell.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = value
        cell.textField?.setAccessibilityLabel(value)
        return cell
    }
}

@MainActor
private final class QuickPasteModeRadioGroup: NSObject {
    private let pasteRestoreButton: NSButton
    private let pasteKeepButton: NSButton
    private let copyOnlyButton: NSButton
    private(set) var selectedMode: QuickPasteMode

    init(pasteRestoreButton: NSButton, pasteKeepButton: NSButton, copyOnlyButton: NSButton, selectedMode: QuickPasteMode) {
        self.pasteRestoreButton = pasteRestoreButton
        self.pasteKeepButton = pasteKeepButton
        self.copyOnlyButton = copyOnlyButton
        self.selectedMode = selectedMode
        super.init()
        for button in [pasteRestoreButton, pasteKeepButton, copyOnlyButton] {
            button.target = self
            button.action = #selector(modeChanged(_:))
        }
        applySelection()
    }

    @objc private func modeChanged(_ sender: NSButton) {
        if sender === pasteKeepButton {
            selectedMode = .pasteKeep
        } else if sender === copyOnlyButton {
            selectedMode = .copyOnly
        } else {
            selectedMode = .pasteRestore
        }
        applySelection()
    }

    private func applySelection() {
        pasteRestoreButton.state = selectedMode == .pasteRestore ? .on : .off
        pasteKeepButton.state = selectedMode == .pasteKeep ? .on : .off
        copyOnlyButton.state = selectedMode == .copyOnly ? .on : .off
    }
}

private class BoundaryAwareTextView: NSTextView {
    override func keyDown(with event: NSEvent) {
        if handleBoundaryNavigation(event) {
            return
        }
        super.keyDown(with: event)
    }

    private func handleBoundaryNavigation(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.contains(.option),
              !modifiers.contains(.command),
              !modifiers.contains(.control),
              event.keyCode == UInt16(kVK_LeftArrow) || event.keyCode == UInt16(kVK_RightArrow)
        else {
            return false
        }

        let extendSelection = modifiers.contains(.shift)
        let direction = event.keyCode == UInt16(kVK_LeftArrow) ? -1 : 1
        moveByTextBoundary(direction: direction, extendSelection: extendSelection)
        return true
    }

    private func moveByTextBoundary(direction: Int, extendSelection: Bool) {
        let nsText = string as NSString
        let currentRange = selectedRange()
        let anchor = extendSelection ? selectionAnchor(for: currentRange, direction: direction) : NSNotFound
        let current = caretPosition(for: currentRange, direction: direction, extendSelection: extendSelection)
        let next = direction < 0
            ? previousBoundary(in: nsText, from: current)
            : nextBoundary(in: nsText, from: current)

        if extendSelection {
            let start = min(anchor, next)
            setSelectedRange(NSRange(location: start, length: abs(anchor - next)))
        } else {
            setSelectedRange(NSRange(location: next, length: 0))
        }
        scrollRangeToVisible(selectedRange())
    }

    private func selectionAnchor(for range: NSRange, direction: Int) -> Int {
        guard range.length > 0 else { return range.location }
        return direction < 0 ? range.location + range.length : range.location
    }

    private func caretPosition(for range: NSRange, direction: Int, extendSelection: Bool) -> Int {
        guard range.length > 0 else { return range.location }
        if extendSelection {
            return direction < 0 ? range.location : range.location + range.length
        }
        return direction < 0 ? range.location : range.location + range.length
    }

    private func nextBoundary(in text: NSString, from position: Int) -> Int {
        let length = text.length
        guard position < length else { return length }
        let category = characterCategory(text.character(at: position))
        var index = position + 1
        while index < length && characterCategory(text.character(at: index)) == category {
            index += 1
        }
        return index
    }

    private func previousBoundary(in text: NSString, from position: Int) -> Int {
        guard position > 0 else { return 0 }
        var index = position - 1
        let category = characterCategory(text.character(at: index))
        while index > 0 && characterCategory(text.character(at: index - 1)) == category {
            index -= 1
        }
        return index
    }

    private func characterCategory(_ value: unichar) -> Int {
        guard let scalar = UnicodeScalar(Int(value)) else { return 0 }
        if CharacterSet.whitespacesAndNewlines.contains(scalar) {
            return 2
        }
        if CharacterSet.alphanumerics.contains(scalar) {
            return 1
        }
        return 0
    }
}

private final class HistoryModeButton: NSButton {
    var onNavigate: ((Int) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers.isEmpty, event.keyCode == UInt16(kVK_LeftArrow) {
            onNavigate?(-1)
            return
        }
        if modifiers.isEmpty, event.keyCode == UInt16(kVK_RightArrow) {
            onNavigate?(1)
            return
        }
        super.keyDown(with: event)
    }
}

private final class ReadOnlyTextPanel: NSPanel {
    var onRequestClose: (() -> Void)?

    override func cancelOperation(_ sender: Any?) {
        onRequestClose?()
    }

    override func performClose(_ sender: Any?) {
        onRequestClose?()
    }
}

private final class ReadOnlyClipTextView: BoundaryAwareTextView {
    var copySelection: ((String) -> Bool)?

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard let copySelection,
              event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) else {
            super.keyDown(with: event)
            return
        }
        let selection = selectedRange()
        if modifiers.isEmpty {
            if selection.length > 0 && !copySelection((string as NSString).substring(with: selection)) {
                showShortcutError("Could not copy the selected text.")
            }
        } else if modifiers == .option {
            guard let url = LinkPresentation.webURL(in: string, at: selection) else {
                NSSound.beep()
                return
            }
            if !NSWorkspace.shared.open(url) {
                showShortcutError("Could not open the selected link.")
            }
        } else {
            super.keyDown(with: event)
        }
    }

    private func showShortcutError(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }
}

private final class PreviewLinksTable: NSTableView {
    var destinations: [URL] = []
    var copyAddress: ((String) -> Bool)?

    @objc func copy(_ sender: Any?) {
        guard destinations.indices.contains(selectedRow), copyAddress?(destinations[selectedRow].absoluteString) == true else {
            NSSound.beep()
            return
        }
    }

    @objc func openSelectedLink(_ sender: Any?) {
        guard destinations.indices.contains(selectedRow), NSWorkspace.shared.open(destinations[selectedRow]) else {
            NSSound.beep()
            return
        }
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command && event.charactersIgnoringModifiers?.lowercased() == "c" {
            copy(nil)
        } else if (modifiers.isEmpty || modifiers == .option) &&
                    (event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)) {
            openSelectedLink(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
private final class ReadOnlyTextPanelController: NSObject, NSWindowDelegate {
    private let panel: ReadOnlyTextPanel
    private let textView: BoundaryAwareTextView
    private let detailsTable: NSTableView?
    private let closeButton: NSButton
    private let detailsDataSource: MetadataTableDataSource?
    private let linksDataSource: MetadataTableDataSource?
    private var modalIsRunning = false

    init(title: String, accessibilityLabel: String, text: String, details: [(String, String)], richText: RichTextPayload?, copySelection: ((String) -> Bool)?) {
        let embeddedImage = EmbeddedImageHTML.imageInfo(from: richText)
        panel = ReadOnlyTextPanel(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: details.isEmpty ? 470 : 650),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.minSize = NSSize(width: 560, height: details.isEmpty ? 360 : 500)

        let clipTextView = ReadOnlyClipTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 300))
        clipTextView.copySelection = copySelection
        textView = clipTextView
        textView.string = text
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        if let richText = RichTextData.normalize(richText),
           let rtf = Data(base64Encoded: richText.RtfBase64),
           let attributed = try? NSAttributedString(
               data: rtf,
               options: [.documentType: NSAttributedString.DocumentType.rtf],
               documentAttributes: nil
           ) {
            textView.isRichText = true
            textView.textStorage?.setAttributedString(attributed)
        }
        textView.setAccessibilityLabel(accessibilityLabel)
        if copySelection != nil {
            textView.setContextHelp(Localization.t("Use Command+C to copy highlighted text. Tab moves to Links when the clip contains web links."))
        } else {
            textView.setContextHelp(Localization.t("Read the selected clip without editing it. Text can be selected and copied; Tab moves to its details or Close."))
        }

        let textScroll = NSScrollView()
        textScroll.borderType = .bezelBorder
        textScroll.hasVerticalScroller = true
        textScroll.documentView = textView

        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.spacing = 10
        rootStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        rootStack.translatesAutoresizingMaskIntoConstraints = false

        let heading = NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: 15)
        rootStack.addArrangedSubview(heading)
        if let embeddedImage,
           let image = NSImage(data: embeddedImage.data) {
            let imageView = NSImageView()
            imageView.image = image
            imageView.imageScaling = .scaleProportionallyUpOrDown
            imageView.imageAlignment = .alignCenter
            imageView.setAccessibilityElement(true)
            imageView.setAccessibilityRole(.image)
            imageView.setContextHelp(Localization.t("Read-only preview of this embedded image. Copy the history entry to retain its image data; editing the name does not alter the image."))
            imageView.setAccessibilityLabel(embeddedImage.altText.isEmpty
                ? Localization.format("Image {0}, {1} by {2} pixels", embeddedImage.filename, embeddedImage.width, embeddedImage.height)
                : Localization.format("{0}, {1} by {2} pixels", embeddedImage.altText, embeddedImage.width, embeddedImage.height))
            rootStack.addArrangedSubview(imageView)
            imageView.heightAnchor.constraint(equalToConstant: 220).isActive = true
        }
        rootStack.addArrangedSubview(textScroll)

        var linksTable: PreviewLinksTable?
        var destinations: [URL] = []
        if copySelection != nil {
            destinations = LinkPresentation.previewURLs(in: textView.string)
            if textView.string != text { destinations += LinkPresentation.previewURLs(in: text) }
            var seen = Set<String>()
            destinations = destinations.filter { seen.insert($0.absoluteString).inserted }
        }
        textScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: destinations.isEmpty ? 260 : 170).isActive = true
        if destinations.isEmpty {
            linksDataSource = nil
        } else {
            let linksLabel = NSTextField(labelWithString: Localization.t("Links"))
            linksLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            rootStack.addArrangedSubview(linksLabel)
            let table = PreviewLinksTable(frame: NSRect(x: 0, y: 0, width: 640, height: 105))
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("address"))
            column.width = 620
            table.addTableColumn(column)
            table.headerView = nil
            table.destinations = destinations
            table.copyAddress = copySelection
            table.allowsMultipleSelection = false
            table.setAccessibilityLabel(Localization.t("Links"))
            table.setContextHelp(Localization.t("Use the arrow keys to select a link, Command+C to copy its address, or Return to open it."))
            table.target = table
            table.doubleAction = #selector(PreviewLinksTable.openSelectedLink(_:))
            let dataSource = MetadataTableDataSource(rows: destinations.map { ($0.absoluteString, "") })
            table.dataSource = dataSource
            table.delegate = dataSource
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            linksDataSource = dataSource
            linksTable = table

            let linksScroll = NSScrollView()
            linksScroll.borderType = .bezelBorder
            linksScroll.hasVerticalScroller = true
            linksScroll.documentView = table
            rootStack.addArrangedSubview(linksScroll)
            linksScroll.heightAnchor.constraint(equalToConstant: 105).isActive = true
        }

        if details.isEmpty {
            detailsTable = nil
            detailsDataSource = nil
        } else {
            let detailsLabel = NSTextField(labelWithString: Localization.t("Clip details"))
            detailsLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            rootStack.addArrangedSubview(detailsLabel)

            let table = EntryDetailsTable(frame: NSRect(x: 0, y: 0, width: 640, height: max(160, CGFloat(details.count) * 24 + 28)))
            table.allowsColumnReordering = false
            table.allowsColumnResizing = true
            table.allowsMultipleSelection = false
            table.usesAlternatingRowBackgroundColors = true
            table.rowHeight = 24
            table.setAccessibilityLabel(Localization.t("Clip details"))
            table.setContextHelp(Localization.t("Use the arrow keys to select a detail. F1 explains the selected detail."))
            table.propertyNames = details.map { $0.0 }
            let nameColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
            nameColumn.title = Localization.t("Property")
            nameColumn.width = 180
            nameColumn.minWidth = 120
            let valueColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("value"))
            valueColumn.title = Localization.t("Value")
            valueColumn.width = 450
            valueColumn.minWidth = 200
            table.addTableColumn(nameColumn)
            table.addTableColumn(valueColumn)
            let dataSource = MetadataTableDataSource(rows: details)
            table.dataSource = dataSource
            table.delegate = dataSource
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            detailsTable = table
            detailsDataSource = dataSource

            let detailsScroll = NSScrollView()
            detailsScroll.borderType = .bezelBorder
            detailsScroll.hasVerticalScroller = true
            detailsScroll.documentView = table
            rootStack.addArrangedSubview(detailsScroll)
            detailsScroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        }

        closeButton = NSButton(title: Localization.t("Close"), target: nil, action: nil)
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.keyEquivalentModifierMask = []
        let buttonRow = NSStackView()
        buttonRow.orientation = .horizontal
        buttonRow.addArrangedSubview(NSView())
        buttonRow.addArrangedSubview(closeButton)
        rootStack.addArrangedSubview(buttonRow)

        super.init()
        closeButton.target = self
        closeButton.action = #selector(close)
        panel.onRequestClose = { [weak self] in self?.close() }
        panel.delegate = self

        guard let content = panel.contentView else { return }
        content.addSubview(rootStack)
        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            rootStack.topAnchor.constraint(equalTo: content.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        var keyViews: [NSView] = [textView]
        if let linksTable { keyViews.append(linksTable) }
        if let detailsTable { keyViews.append(detailsTable) }
        keyViews.append(closeButton)
        for (view, next) in zip(keyViews, keyViews.dropFirst() + [textView]) { view.nextKeyView = next }
        panel.initialFirstResponder = textView
    }

    func runModal(relativeTo parent: NSWindow?) {
        if let parent {
            panel.setFrameOrigin(NSPoint(
                x: parent.frame.midX - panel.frame.width / 2,
                y: parent.frame.midY - panel.frame.height / 2
            ))
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        modalIsRunning = true
        NSApp.runModal(for: panel)
        modalIsRunning = false
        panel.orderOut(nil)
    }

    @objc private func close() {
        if modalIsRunning {
            NSApp.stopModal()
        }
        panel.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if modalIsRunning {
            NSApp.stopModal()
        }
    }
}

private final class DialogTabTextView: BoundaryAwareTextView {
    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.contains(.command),
              !modifiers.contains(.option),
              !modifiers.contains(.control),
              let command = event.charactersIgnoringModifiers?.lowercased()
        else {
            return super.performKeyEquivalent(with: event)
        }

        switch command {
        case "a":
            selectAll(nil)
            return true
        case "x":
            cut(nil)
            return true
        case "c":
            copy(nil)
            return true
        case "v":
            paste(nil)
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}

private final class TemplatePreviewButton: NSButton {
    weak var templateTextView: NSTextView?
}

private final class TemplateInsertButton: NSButton {
    weak var templateTextView: NSTextView?
    weak var templateCheckbox: NSButton?
    var templateItems: [TemplateResolver.TemplateItem] = []
}

@MainActor
protocol HistoryWindowControllerDelegate: AnyObject {
    func historyWindow(_ controller: HistoryWindowController, didChoose entry: ClipEntry)
    func historyWindow(_ controller: HistoryWindowController, didChooseUsingEnter entry: ClipEntry)
    func historyWindow(_ controller: HistoryWindowController, didTogglePin entry: ClipEntry)
    func historyWindow(_ controller: HistoryWindowController, didDelete entry: ClipEntry)
    func historyWindow(_ controller: HistoryWindowController, didEdit entry: ClipEntry, name: String, text: String)
    func historyWindow(_ controller: HistoryWindowController, didUpdateProperties entry: ClipEntry, name: String, group: String, text: String, isTemplate: Bool, useQuickCopy: Bool, quickCopyHotkey: HotkeyDescriptor?, quickPasteMode: QuickPasteMode)
    func historyWindow(_ controller: HistoryWindowController, didCreateQuickClipWithName name: String, group: String, text: String, isPinned: Bool, isTemplate: Bool)
    func historyWindow(_ controller: HistoryWindowController, didCopy entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didCopyTextSelection text: String) -> Bool
    func historyWindow(_ controller: HistoryWindowController, didCopyNameAndContent entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didCut entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didPushToOtherMachines entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didMove entries: [ClipEntry], direction: Int)
    func historyWindowDidRequestPaste(_ controller: HistoryWindowController, after entry: ClipEntry?)
    func historyWindowDidRequestSaveCurrentClipboard(_ controller: HistoryWindowController)
    func historyWindowDidRequestImport(_ controller: HistoryWindowController)
    func historyWindowDidRequestExport(_ controller: HistoryWindowController)
    func historyWindow(_ controller: HistoryWindowController, didCleanURLTracking entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didCleanLinksForSharing entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didNormalizeLineEndings entries: [ClipEntry], style: LineEndingStyle)
    func historyWindow(_ controller: HistoryWindowController, didSetGroup group: String, for entries: [ClipEntry])
    func historyWindow(_ controller: HistoryWindowController, didChooseFileEvents events: [FileClipboardEvent])
    func historyWindow(_ controller: HistoryWindowController, didTogglePinFileEvent event: FileClipboardEvent)
    func historyWindow(_ controller: HistoryWindowController, didDeleteFileEvent event: FileClipboardEvent)
    func historyWindow(_ controller: HistoryWindowController, didCopyFilePaths events: [FileClipboardEvent])
    func historyWindow(_ controller: HistoryWindowController, didRequestGoToFileEvent event: FileClipboardEvent)
    func historyWindow(_ controller: HistoryWindowController, didMoveFileEvents events: [FileClipboardEvent], direction: Int)
    func historyWindowDidRequestClearNormalFileHistory(_ controller: HistoryWindowController)
    func historyWindowDidRequestRemoveUnavailableFileHistory(_ controller: HistoryWindowController)
    func historyWindow(_ controller: HistoryWindowController, didChangeHistoryTab tab: String)
    func historyWindow(_ controller: HistoryWindowController, didChangeHistoryTabOrder order: [String])
    func historyWindow(_ controller: HistoryWindowController, didChangeSortMode sortMode: String, fileHistory: Bool)
    func historyWindowDidToggleSortDirection(_ controller: HistoryWindowController, fileHistory: Bool)
    func historyWindow(_ controller: HistoryWindowController, didChangeGroupFilter groupFilter: String)
    func historyWindow(_ controller: HistoryWindowController, didChangeDeviceFilter deviceFilter: String)
    func historyWindowDidDisableDeletionConfirmation(_ controller: HistoryWindowController)
    func historyWindowDidRequestPreferences(_ controller: HistoryWindowController)
    func historyWindowDidRequestManual(_ controller: HistoryWindowController)
    func historyWindowDidRequestUpdateCheck(_ controller: HistoryWindowController)
    func historyWindowDidRequestProjectPage(_ controller: HistoryWindowController)
    func historyWindowDidRequestDiagnostics(_ controller: HistoryWindowController)
    func historyWindowDidRequestSecrets(_ controller: HistoryWindowController)
    func historyWindowDidHide(_ controller: HistoryWindowController)
}

final class HistoryWindow: NSWindow {
    var onEnter: (() -> Void)?
    var onShiftEnter: (() -> Void)?
    var onEscape: (() -> Void)?
    var onFind: (() -> Void)?
    var onFindNext: (() -> Void)?
    var onFindPrevious: (() -> Void)?
    var onBackspace: (() -> Void)?
    var onCommandBackspace: (() -> Void)?
    var onEdit: (() -> Void)?
    var onCopy: (() -> Void)?
    var onCut: (() -> Void)?
    var onPaste: (() -> Void)?
    var onPushToOtherMachines: (() -> Void)?
    var onImport: (() -> Void)?
    var onExport: (() -> Void)?
    var onCleanTracking: (() -> Void)?
    var onCleanForSharing: (() -> Void)?
    var onGroup: (() -> Void)?
    var onGroupFilter: (() -> Void)?
    var onGroupFilterPosition: ((Int) -> Void)?
    var onGoToFile: (() -> Void)?
    var onCopyNameAndContent: (() -> Void)?
    var onOpenLink: (() -> Void)?
    var onMoveUp: (() -> Void)?
    var onMoveDown: (() -> Void)?
    var onMoveHistoryTab: ((Int) -> Void)?
    var onSwitchMode: ((Int) -> Void)?
    var onPinnedShortcut: ((Int) -> Void)?
    var onView: (() -> Void)?
    var onManual: (() -> Void)?
    var onUpdateCheck: (() -> Void)?
    var onProjectPage: (() -> Void)?
    var onDiagnostics: (() -> Void)?
    var onSecrets: (() -> Void)?
    var onFirstRow: (() -> Void)?
    var onLastRow: (() -> Void)?
    var onPageUp: (() -> Void)?
    var onPageDown: (() -> Void)?
    var onHide: (() -> Void)?
    /// False while Devices, Transfers or Settings is showing, so list shortcuts cannot act on
    /// the hidden clipboard table.
    var clipboardShortcutsEnabled = true

    override func keyDown(with event: NSEvent) {
        if clipboardShortcutsEnabled {
            if handlePaxclipShortcut(event) { return }
            if handleWindowCommand(event) { return }
        } else if event.keyCode == UInt16(kVK_Escape),
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if clipboardShortcutsEnabled {
            if handlePaxclipShortcut(event) { return true }
            if handleListNavigationShortcut(event) { return true }
            if handleFunctionKeyShortcut(event) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handlePaxclipShortcut(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if let digitIndex = Self.digitIndex(for: event.keyCode) {
			if modifiers == [.control] {
				onPinnedShortcut?(digitIndex)
                return true
            }
			if modifiers == [.command], digitIndex >= 0 && digitIndex <= 3 {
				onSwitchMode?(digitIndex)
                return true
            }
            if modifiers == [.option] {
                onGroupFilterPosition?(digitIndex)
                return true
            }
        }
        if event.keyCode == UInt16(kVK_ANSI_G), modifiers == [.command] {
            onGroup?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_G), modifiers == [.option] {
            onGroupFilter?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_E), modifiers == [.command, .shift] {
            onSecrets?()
            return true
        }
        if event.keyCode == UInt16(kVK_LeftArrow), modifiers == [.option] {
            onMoveHistoryTab?(-1)
            return true
        }
        if event.keyCode == UInt16(kVK_RightArrow), modifiers == [.option] {
            onMoveHistoryTab?(1)
            return true
        }
		if event.keyCode == UInt16(kVK_UpArrow), modifiers == [.option] {
            onMoveUp?()
            return true
        }
		if event.keyCode == UInt16(kVK_DownArrow), modifiers == [.option] {
            onMoveDown?()
            return true
        }
        return false
    }

    private func handleListNavigationShortcut(_ event: NSEvent) -> Bool {
		guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
			return false
		}
        if event.keyCode == UInt16(kVK_Home) {
            onFirstRow?()
            return true
        }
        if event.keyCode == UInt16(kVK_End) {
            onLastRow?()
            return true
        }
        if event.keyCode == UInt16(kVK_PageUp) {
            onPageUp?()
            return true
        }
        if event.keyCode == UInt16(kVK_PageDown) {
            onPageDown?()
            return true
        }
        return false
    }

    private func handleFunctionKeyShortcut(_ event: NSEvent) -> Bool {
        if event.keyCode == UInt16(kVK_F1) {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers == [.command] || modifiers == [.control] {
                onProjectPage?()
            } else if modifiers == [.option] {
                onDiagnostics?()
            } else if modifiers == [.shift] {
                onUpdateCheck?()
            } else if modifiers.isEmpty {
                ContextHelp.shared.show()
            } else {
                return false
            }
            return true
        }
        if event.keyCode == UInt16(kVK_F3) {
            let commandModifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard commandModifiers.isEmpty else { return false }
            if event.modifierFlags.contains(.shift) {
                onFindPrevious?()
            } else {
                onFindNext?()
            }
            return true
        }
        if event.keyCode == UInt16(kVK_F4) {
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else {
                return false
            }
            onView?()
            return true
        }
        return false
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func performClose(_ sender: Any?) {
        hide()
    }

    private func handleWindowCommand(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == UInt16(kVK_Return) {
            if modifiers == [.option] {
                onOpenLink?()
                return true
            }
            if modifiers == [.shift] {
                onShiftEnter?()
                return true
            }
            if modifiers == [.command] {
                if onCopyNameAndContent != nil {
                    onCopyNameAndContent?()
                } else {
                    onGoToFile?()
                }
                return true
            }
            guard modifiers.isEmpty else {
                return false
            }
            onEnter?()
            return true
        }
        if event.keyCode == UInt16(kVK_Escape) {
            onEscape?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_F), modifiers == [.command] {
            onFind?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_I), modifiers == [.command] {
            onImport?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_E), modifiers == [.command] {
            onExport?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_R), modifiers == [.command, .shift] {
            onCleanTracking?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_S), modifiers == [.command, .shift] {
            onCleanForSharing?()
            return true
        }
        if handleFunctionKeyShortcut(event) { return true }
        if event.keyCode == UInt16(kVK_Delete) {
            if modifiers == [.command] || modifiers == [.control] || modifiers == [.option] {
                onCommandBackspace?()
            } else if modifiers.isEmpty {
                onBackspace?()
            } else {
                return false
            }
            return true
        }
        if event.keyCode == UInt16(kVK_ForwardDelete) {
            guard modifiers.isEmpty || modifiers == [.command] else { return false }
            onCommandBackspace?()
            return true
        }
        if event.keyCode == UInt16(kVK_F2),
           modifiers.isEmpty {
            onEdit?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_C), modifiers == [.command] {
            onCopy?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_X), modifiers == [.command] {
            onCut?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_V), modifiers == [.command] {
            onPaste?()
            return true
        }
        if event.keyCode == UInt16(kVK_ANSI_P), modifiers == [.command] {
            onPushToOtherMachines?()
            return true
        }
        if handleListNavigationShortcut(event) { return true }
        return false
    }

    private static func digitIndex(for keyCode: UInt16) -> Int? {
        switch Int(keyCode) {
        case kVK_ANSI_1: return 0
        case kVK_ANSI_2: return 1
        case kVK_ANSI_3: return 2
        case kVK_ANSI_4: return 3
        case kVK_ANSI_5: return 4
        case kVK_ANSI_6: return 5
        case kVK_ANSI_7: return 6
        case kVK_ANSI_8: return 7
        case kVK_ANSI_9: return 8
        case kVK_ANSI_0: return 9
        default: return nil
        }
    }

    func hide() {
        orderOut(nil)
        onHide?()
    }

    override func close() {
        super.close()
        onHide?()
    }
}

@MainActor
final class HistoryWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Mode {
        case text
        case links
        case richText
        case files

        var tabID: String {
            switch self {
            case .text: return HistoryTabID.text
            case .links: return HistoryTabID.links
            case .richText: return HistoryTabID.richText
            case .files: return HistoryTabID.files
            }
        }
    }

    private enum Row {
        case separator(String)
        case entry(ClipEntry)
        case fileEvent(FileClipboardEvent)
    }

    weak var historyDelegate: HistoryWindowControllerDelegate?
    private let navBar = NSView()
    private let sectionHost = NSView()
    private var navButtons: [String: NSButton] = [:]
    private(set) var activeSection = "clipboard"
    private var clipboardStack: NSStackView!
    private var devicesSectionView: FileTransferDevicesSectionView?
    private var transfersSectionView: FileTransferTransfersSectionView?
    private var settingsSectionView: FileTransferSettingsSectionView?
    private var fileTransferServiceProvider: (() -> FileTransferService?)?
    private var fileTransferSettingsProvider: (() -> ClipmanSettings)?
    private var fileTransferApplySettings: ((ClipmanSettings) -> Void)?
    private var fileTransferShowPreferences: (() -> Void)?
    private var fileTransferAddDevice: (() -> Void)?
    private var fileTransferSendFiles: ((FileTransferPairedDevice, [URL]) -> Void)?
    private var fileTransferShowUnpairedHint: (() -> Void)?
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let searchField = NSSearchField()
    private let modeTabStack = NSStackView()
    private var modeButtons: [String: HistoryModeButton] = [:]
    private let toolbarStack = NSStackView()
    private var entryEditor: NSAlert?
    private let statusLabel = NSTextField(labelWithString: Localization.t("Text History: no entries."))
    private var steadyStatusProvider: () -> String = { "Ready." }
    private var transientStatusResetWorkItem: DispatchWorkItem?
    private var transientStatusActive = false
    private let groupButton = NSButton(title: Localization.t("Set Group..."), target: nil, action: nil)
    private let setToFilterButton = NSButton(title: Localization.t("Set to Filter"), target: nil, action: nil)
    private let groupFilterButton = NSButton(title: Localization.t("Filter: All"), target: nil, action: nil)
    private let selectedGroupLabel = NSTextField(labelWithString: Localization.t("Selected group: None"))
    private let sortButton = NSButton(title: Localization.t("Sort: Last used"), target: nil, action: nil)
    private let directionButton = NSButton(title: Localization.t("Newest first"), target: nil, action: nil)
    private let preferencesButton = NSButton(title: Localization.t("Preferences..."), target: nil, action: nil)
    private var mode: Mode = .text
    private var linksHistoryEnabled = false
    private var richTextHistoryEnabled = false
    private var historyTabOrder = HistoryTabID.defaultOrder
    private var textSortMode = "LastUsed"
    private var textSortDescending = true
    private var fileSortMode = "Manual"
    private var fileSortDescending = false
    private var groupFilter = "All"
    private var historyFilterType = "Group"
    private var deviceFilter = "All"
    private var confirmDeletions = true
    private var allEntries: [ClipEntry] = []
    private var filteredEntries: [ClipEntry] = []
    private var allFileEvents: [FileClipboardEvent] = []
    private var filteredFileEvents: [FileClipboardEvent] = []
    private var rows: [Row] = []
    private var preferredRowAfterReload: Int?
    private var rememberedTextSelectionID: String?
    private var rememberedTextSelectionRow: Int?
    private var rememberedFileSelectionID: String?
    private var rememberedFileSelectionRow: Int?
    private var showHistoryHotkey: HotkeyDescriptor?
    private var toggleMonitoringHotkey: HotkeyDescriptor?
    private var saveCurrentClipboardHotkey: HotkeyDescriptor?
    private var quickClipHotkey: HotkeyDescriptor?
    private var quickCopyHotkeys: [String: HotkeyDescriptor] = [:]
    private var quickPasteModes: [String: String] = [:]
    private var keyMonitor: Any?

    var isShowingRichTextHistory: Bool { mode == .richText }
    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    init() {
        let window = HistoryWindow(
            contentRect: NSRect(x: 100, y: 100, width: 920, height: 620),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = Localization.t("Paxclip History")
        window.minSize = NSSize(width: 760, height: 480)
        super.init(window: window)
        window.onEnter = { [weak self] in self?.chooseSelectedEntry(triggeredByEnter: true) }
        window.onShiftEnter = { [weak self] in self?.toggleSelectedPin() }
        window.onEscape = { [weak self] in (self?.window as? HistoryWindow)?.hide() }
        window.onFind = { [weak self] in self?.focusSearch() }
        window.onFindNext = { [weak self] in self?.selectSearchResult(direction: 1) }
        window.onFindPrevious = { [weak self] in self?.selectSearchResult(direction: -1) }
        window.onBackspace = { [weak self] in self?.jumpToFirstNormalEntry() }
        window.onCommandBackspace = { [weak self] in self?.deleteSelectedEntry() }
        window.onEdit = { [weak self] in self?.editSelectedEntry() }
        window.onView = { [weak self] in self?.viewSelectedItem() }
        window.onCopy = { [weak self] in self?.copySelectedEntries() }
        window.onCut = { [weak self] in self?.cutSelectedEntries() }
        window.onPaste = { [weak self] in self?.pasteAfterSelectedEntry() }
        window.onPushToOtherMachines = { [weak self] in self?.pushSelectedToOtherMachines() }
        window.onImport = { [weak self] in self?.requestImport() }
        window.onExport = { [weak self] in self?.requestExport() }
        window.onCleanTracking = { [weak self] in self?.cleanSelectedEntriesForTracking() }
        window.onCleanForSharing = { [weak self] in self?.cleanSelectedEntriesForSharing() }
        window.onGroup = { [weak self] in self?.groupSelectedEntries() }
        window.onGroupFilter = { [weak self] in self?.showGroupFilterMenu() }
        window.onGroupFilterPosition = { [weak self] index in self?.applyGroupFilter(at: index) }
        window.onGoToFile = { [weak self] in self?.goToSelectedFileEvent() }
        window.onCopyNameAndContent = { [weak self] in self?.copySelectedNameAndContent() }
        window.onOpenLink = { [weak self] in self?.openSelectedLink() }
        window.onMoveUp = { [weak self] in self?.moveSelectedItems(direction: -1) }
        window.onMoveDown = { [weak self] in self?.moveSelectedItems(direction: 1) }
        window.onMoveHistoryTab = { [weak self] direction in self?.moveCurrentHistoryTab(direction: direction) }
        window.onSwitchMode = { [weak self] index in
            guard let self else { return }
            self.switchToVisibleMode(at: index)
        }
        window.onPinnedShortcut = { [weak self] index in self?.activatePinnedShortcut(index: index) }
        window.onManual = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidRequestManual(self)
        }
        window.onUpdateCheck = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidRequestUpdateCheck(self)
        }
        window.onProjectPage = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidRequestProjectPage(self)
        }
        window.onDiagnostics = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidRequestDiagnostics(self)
        }
        window.onSecrets = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidRequestSecrets(self)
        }
        window.onFirstRow = { [weak self] in self?.selectBoundaryRow(first: true) }
        window.onLastRow = { [weak self] in self?.selectBoundaryRow(first: false) }
        window.onPageUp = { [weak self] in self?.selectPage(direction: -1) }
        window.onPageDown = { [weak self] in self?.selectPage(direction: 1) }
        window.onHide = { [weak self] in
            guard let self else { return }
            self.historyDelegate?.historyWindowDidHide(self)
        }
        buildUI()
        installKeyMonitor()
    }

    func hide() {
        entryEditor?.window.orderOut(nil)
        (window as? HistoryWindow)?.hide()
    }

    var hasEntryEditor: Bool { entryEditor != nil }

    var isEntryEditorFocused: Bool {
        entryEditor?.window.isKeyWindow == true && entryEditor?.window.isVisible == true && NSApp.isActive
    }

    @discardableResult func restoreEntryEditor() -> Bool {
        guard let entryEditor else { return false }
        NSApp.unhide(nil)
        window?.orderFront(nil)
        if entryEditor.window.isMiniaturized { entryEditor.window.deminiaturize(nil) }
        entryEditor.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    var isHistoryVisible: Bool {
        window?.isVisible == true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(entries: [ClipEntry]) {
        rememberSelectionForCurrentMode()
        let selectedID = mode != .files ? selectedID() : rememberedTextSelectionID
        allEntries = entries
        applyFilter(preferredSelectedID: selectedID)
    }

    func update(fileEvents: [FileClipboardEvent]) {
        rememberSelectionForCurrentMode()
        let selectedID = mode == .files ? selectedID() : rememberedFileSelectionID
        allFileEvents = fileEvents
        applyFilter(preferredSelectedID: selectedID)
    }

    func showFileHistory() {
        showSection("clipboard")
        setMode(.files, notify: true)
    }

    func showHistoryTab(_ tabID: String) {
        showSection("clipboard")
        setMode(modeForTabID(tabID), notify: false)
    }

    func configureSort(textSortMode: String, textDescending: Bool, fileSortMode: String, fileDescending: Bool, selectedTab: Int, selectedHistoryTab: String, historyTabOrder: [String], linksHistoryEnabled: Bool, richTextHistoryEnabled: Bool, groupFilter: String, historyFilterType: String? = nil, deviceFilter: String? = nil, confirmDeletions: Bool? = nil) {
        self.textSortMode = textSortMode
        self.textSortDescending = textDescending
        self.fileSortMode = fileSortMode
        self.fileSortDescending = fileDescending
        self.groupFilter = groupFilter.isEmpty ? "All" : groupFilter
        if let historyFilterType {
            self.historyFilterType = historyFilterType.caseInsensitiveCompare("Device") == .orderedSame ? "Device" : "Group"
        }
        if let deviceFilter {
            self.deviceFilter = deviceFilter.isEmpty ? "All" : deviceFilter
        }
        if let confirmDeletions {
            self.confirmDeletions = confirmDeletions
        }
        self.linksHistoryEnabled = linksHistoryEnabled
        self.richTextHistoryEnabled = richTextHistoryEnabled
        self.historyTabOrder = HistoryTabID.normalizeOrder(historyTabOrder)
        mode = modeForTabID(HistoryTabID.normalize(selectedHistoryTab.isEmpty ? (selectedTab == 1 ? HistoryTabID.files : HistoryTabID.text) : selectedHistoryTab, linksEnabled: linksHistoryEnabled, richTextEnabled: richTextHistoryEnabled))
        configureModeControl()
        updateToolbarState()
        applyFilter(preferredSelectedID: rememberedSelectionID(for: mode))
    }

    func configureQuickCopy(showHistoryHotkey: HotkeyDescriptor, toggleMonitoringHotkey: HotkeyDescriptor, saveCurrentClipboardHotkey: HotkeyDescriptor?, quickClipHotkey: HotkeyDescriptor?, quickCopyHotkeys: [String: HotkeyDescriptor], quickPasteModes: [String: String]) {
        self.showHistoryHotkey = showHistoryHotkey
        self.toggleMonitoringHotkey = toggleMonitoringHotkey
        self.saveCurrentClipboardHotkey = saveCurrentClipboardHotkey
        self.quickClipHotkey = quickClipHotkey
        self.quickCopyHotkeys = quickCopyHotkeys
        self.quickPasteModes = quickPasteModes
    }

    override func showWindow(_ sender: Any?) {
		if window?.isMiniaturized == true {
			window?.deminiaturize(sender)
		}
        super.showWindow(sender)
        focusHistoryWindow(sender)
        if tableView.selectedRow < 0 && !filteredEntries.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    func focusHistoryWindow(_ sender: Any?) {
        guard let window else { return }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(sender)
        NSApp.activate(ignoringOtherApps: true)
        focusActiveSectionContent()
        beginDelayedFocusAttempts()
    }

    private func beginDelayedFocusAttempts() {
        for delay in [0.08, 0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      let window = self.window,
                      window.isVisible,
                      NSApp.modalWindow == nil,
                      window.attachedSheet == nil,
                      NSApp.keyWindow == nil || NSApp.keyWindow === window,
                      !(NSApp.isActive && window.isKeyWindow)
                else { return }
                // A retry must not refocus or announce History behind an editor.
                NSApp.activate(ignoringOtherApps: true)
                window.orderFrontRegardless()
                window.makeKeyAndOrderFront(nil)
                self.focusActiveSectionContent()
            }
        }
    }

    private func focusActiveSectionContent() {
        guard activeSection == "clipboard" else {
            if let window, let view = activeSectionView() {
                window.makeFirstResponder(view)
            }
            return
        }
        focusHistoryTable()
    }

    private func activeSectionView() -> NSView? {
        switch activeSection {
        case "devices": return devicesSectionView
        case "transfers": return transfersSectionView
        case "settings": return settingsSectionView
        default: return nil
        }
    }

    private func focusHistoryTable() {
        guard let window else { return }
        window.makeFirstResponder(tableView)
        if tableView.selectedRow < 0,
           let row = firstSelectableRow(startingAt: 0) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        NSAccessibility.post(element: tableView, notification: .focusedUIElementChanged)
    }

    private func buildUI() {
        guard let content = window?.contentView else { return }
        buildPrimaryNavigation(in: content)
        sectionHost.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sectionHost)
        NSLayoutConstraint.activate([
            sectionHost.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sectionHost.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sectionHost.topAnchor.constraint(equalTo: navBar.bottomAnchor),
            sectionHost.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        sectionHost.addSubview(stack)
        stack.pin(to: sectionHost)
        clipboardStack = stack

        searchField.placeholderString = Localization.t("Search")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.setAccessibilityLabel(Localization.t("Search history, Command+F"))
        stack.addArrangedSubview(searchField)

        configureModeControl()
        stack.addArrangedSubview(modeTabStack)

        configureToolbar()
        stack.addArrangedSubview(toolbarStack)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = Localization.t("Clipboard history")
        column.width = 720
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.delegate = self
        tableView.dataSource = self
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked)
        updateTableAccessibility()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        stack.addArrangedSubview(scrollView)
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 360).isActive = true

        let statusSeparator = NSBox()
        statusSeparator.boxType = .separator
        stack.addArrangedSubview(statusSeparator)

        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityLabel(Localization.t("History status"))
        stack.addArrangedSubview(statusLabel)
        updateToolbarState()
        updateStatusBar()
        configureMainKeyViewLoop()
    }

    private func buildPrimaryNavigation(in content: NSView) {
        navBar.translatesAutoresizingMaskIntoConstraints = false
        navBar.wantsLayer = true
        navBar.layer?.backgroundColor = RedesignTheme.surfaceMuted.cgColor
        content.addSubview(navBar)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        navBar.addSubview(separator)

        let buttonsStack = NSStackView()
        buttonsStack.orientation = .horizontal
        buttonsStack.spacing = 4
        buttonsStack.alignment = .centerY
        buttonsStack.translatesAutoresizingMaskIntoConstraints = false
        navBar.addSubview(buttonsStack)
        for (section, title, label, action) in [
            ("clipboard", "Clipboard", "Clipboard section", #selector(navClipboardClicked)),
            ("devices", "Devices", "Devices section", #selector(navDevicesClicked)),
            ("transfers", "Transfers", "Transfers section", #selector(navTransfersClicked)),
            ("settings", "Settings", "Settings section", #selector(navSettingsClicked))
        ] {
            let button = NSButton(title: Localization.t(title), target: self, action: action)
            button.bezelStyle = .rounded
            button.setButtonType(.toggle)
            button.setAccessibilityLabel(Localization.t(label))
            button.setContextHelp(Localization.format("Switch the main window to the {0} section.", Localization.t(title).lowercased()))
            button.translatesAutoresizingMaskIntoConstraints = false
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
            navButtons[section] = button
            buttonsStack.addArrangedSubview(button)
        }

        NSLayoutConstraint.activate([
            navBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            navBar.topAnchor.constraint(equalTo: content.topAnchor),
            navBar.heightAnchor.constraint(equalToConstant: 46),
            buttonsStack.leadingAnchor.constraint(equalTo: navBar.leadingAnchor, constant: 12),
            buttonsStack.centerYAnchor.constraint(equalTo: navBar.centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: navBar.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: navBar.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: navBar.bottomAnchor)
        ])
        updatePrimaryNavStyles()
    }

    private func updatePrimaryNavStyles() {
        for (section, button) in navButtons {
            let selected = section == activeSection
            button.state = selected ? .on : .off
            button.bezelColor = selected ? RedesignTheme.accentSoft : nil
            button.contentTintColor = selected ? RedesignTheme.accentStrong : RedesignTheme.inkSecondary
            button.font = .systemFont(ofSize: 13, weight: selected ? .semibold : .regular)
        }
    }

    /// Switches the main window between Clipboard, Devices, Transfers and Settings.
    func showSection(_ section: String) {
        let normalized = section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = ["clipboard", "devices", "transfers", "settings"].contains(normalized) ? normalized : "clipboard"
        let targetView: NSView?
        switch target {
        case "devices":
            targetView = ensureDevicesSectionView()
        case "transfers":
            targetView = ensureTransfersSectionView()
        case "settings":
            targetView = ensureSettingsSectionView()
        default:
            targetView = nil
        }
        clipboardStack?.isHidden = target != "clipboard"
        devicesSectionView?.isHidden = target != "devices"
        transfersSectionView?.isHidden = target != "transfers"
        settingsSectionView?.isHidden = target != "settings"
        activeSection = target
        updatePrimaryNavStyles()
        (window as? HistoryWindow)?.clipboardShortcutsEnabled = target == "clipboard"
        switch target {
        case "devices":
            devicesSectionView?.refresh()
        case "transfers":
            transfersSectionView?.refresh()
        case "settings":
            settingsSectionView?.reloadFromSettings()
        default:
            break
        }
        if window?.isVisible == true {
            if target == "clipboard" {
                focusHistoryTable()
            } else if let targetView {
                window?.makeFirstResponder(targetView)
            }
        }
    }

    func showDevicesSection() {
        showSection("devices")
    }

    func showTransfersSection() {
        showSection("transfers")
    }

    func showSettingsSection() {
        showSection("settings")
    }

    func configureFileTransferSections(
        serviceProvider: @escaping () -> FileTransferService?,
        settingsProvider: @escaping () -> ClipmanSettings,
        applySettings: @escaping (ClipmanSettings) -> Void,
        showPreferences: @escaping () -> Void,
        addDevice: @escaping () -> Void,
        sendFiles: @escaping (FileTransferPairedDevice, [URL]) -> Void,
        showUnpairedHintIfNeeded: @escaping () -> Void
    ) {
        self.fileTransferServiceProvider = serviceProvider
        self.fileTransferSettingsProvider = settingsProvider
        self.fileTransferApplySettings = applySettings
        self.fileTransferShowPreferences = showPreferences
        self.fileTransferAddDevice = addDevice
        self.fileTransferSendFiles = sendFiles
        self.fileTransferShowUnpairedHint = showUnpairedHintIfNeeded
        settingsSectionView?.reloadFromSettings()
        devicesSectionView?.refresh()
        transfersSectionView?.refresh()
    }

    func fileTransferDidChange() {
        devicesSectionView?.serviceDidChange()
        transfersSectionView?.serviceDidChange()
    }

    func fileTransferSettingsDidChange() {
        settingsSectionView?.reloadFromSettings()
    }

    private func resolvedSettingsForSections() -> ClipmanSettings {
        if let provider = fileTransferSettingsProvider {
            return provider()
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return ClipmanSettings.defaults(applicationSupport: support.appendingPathComponent("Paxclip", isDirectory: true))
    }

    private func ensureDevicesSectionView() -> FileTransferDevicesSectionView {
        if let devicesSectionView { return devicesSectionView }
        let view = FileTransferDevicesSectionView(
            serviceProvider: { [weak self] in self?.fileTransferServiceProvider?() },
            onAddDevice: { [weak self] in self?.fileTransferAddDevice?() },
            onSendFiles: { [weak self] device, urls in self?.fileTransferSendFiles?(device, urls) }
        )
        sectionHost.addSubview(view)
        view.pin(to: sectionHost)
        view.isHidden = activeSection != "devices"
        devicesSectionView = view
        return view
    }

    private func ensureTransfersSectionView() -> FileTransferTransfersSectionView {
        if let transfersSectionView { return transfersSectionView }
        let view = FileTransferTransfersSectionView(
            serviceProvider: { [weak self] in self?.fileTransferServiceProvider?() }
        )
        sectionHost.addSubview(view)
        view.pin(to: sectionHost)
        view.isHidden = activeSection != "transfers"
        transfersSectionView = view
        return view
    }

    private func ensureSettingsSectionView() -> FileTransferSettingsSectionView {
        if let settingsSectionView { return settingsSectionView }
        let view = FileTransferSettingsSectionView(
            settingsProvider: { [weak self] in self?.resolvedSettingsForSections() ?? ClipmanSettings.defaults(applicationSupport: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)) },
            serviceProvider: { [weak self] in self?.fileTransferServiceProvider?() },
            onApplySettings: { [weak self] updated in self?.fileTransferApplySettings?(updated) },
            onShowFullPreferences: { [weak self] in self?.fileTransferShowPreferences?() },
            onAllowUnpairedEnabled: { [weak self] in self?.fileTransferShowUnpairedHint?() }
        )
        sectionHost.addSubview(view)
        view.pin(to: sectionHost)
        view.isHidden = activeSection != "settings"
        settingsSectionView = view
        return view
    }

    @objc private func navClipboardClicked() { showSection("clipboard") }
    @objc private func navDevicesClicked() { showSection("devices") }
    @objc private func navTransfersClicked() { showSection("transfers") }
    @objc private func navSettingsClicked() { showSection("settings") }

    private func visibleModes() -> [Mode] {
        HistoryTabID.visibleOrder(historyTabOrder, linksEnabled: linksHistoryEnabled, richTextEnabled: richTextHistoryEnabled)
            .map { modeForTabID($0) }
    }

    private func switchToVisibleMode(at index: Int) {
        let modes = visibleModes()
        guard modes.indices.contains(index) else { return }
        setMode(modes[index], notify: true)
    }

    private func moveCurrentHistoryTab(direction: Int) {
        let selectedTabID = focusedModeTabID() ?? mode.tabID
        guard let moved = HistoryTabID.moving(
            historyTabOrder,
            selected: selectedTabID,
            direction: direction,
            linksEnabled: linksHistoryEnabled,
            richTextEnabled: richTextHistoryEnabled
        ) else {
            NSSound.beep()
            return
        }
        historyTabOrder = moved
        configureModeControl()
        historyDelegate?.historyWindow(self, didChangeHistoryTabOrder: moved)
        focusModeButton(tabID: selectedTabID)
    }

    private func modeForTabID(_ tabID: String) -> Mode {
        if tabID.caseInsensitiveCompare(HistoryTabID.files) == .orderedSame { return .files }
        if linksHistoryEnabled, tabID.caseInsensitiveCompare(HistoryTabID.links) == .orderedSame { return .links }
        if richTextHistoryEnabled, tabID.caseInsensitiveCompare(HistoryTabID.richText) == .orderedSame { return .richText }
        return .text
    }

    private func configureModeControl() {
        let modes = visibleModes()
        for view in modeTabStack.arrangedSubviews {
            modeTabStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        modeButtons.removeAll()
        modeTabStack.orientation = .horizontal
        modeTabStack.spacing = 6
        modeTabStack.distribution = .fillEqually
        modeTabStack.setAccessibilityLabel(Localization.t("History sections"))

        if !modes.contains(mode) {
            mode = .text
        }
        for (index, visibleMode) in modes.enumerated() {
            let title = modeTitle(for: visibleMode)
            let button = HistoryModeButton(title: title, target: self, action: #selector(modeButtonClicked(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(visibleMode.tabID)
            button.setButtonType(.toggle)
            button.bezelStyle = .rounded
            button.state = visibleMode == mode ? .on : .off
			button.toolTip = Localization.format("{0}, Command+{1}", title, index + 1)
			button.setAccessibilityLabel(title)
			button.setContextHelp(Localization.format("Command+{0}. Use Left or Right Arrow to switch sections. Use Option+Left or Option+Right to move this section.", index + 1))
            button.onNavigate = { [weak self] direction in
                self?.navigateModeTabs(from: visibleMode.tabID, direction: direction)
            }
            modeButtons[visibleMode.tabID] = button
            modeTabStack.addArrangedSubview(button)
        }
        configureMainKeyViewLoop()
    }

    private func configureMainKeyViewLoop() {
        guard let selectedModeButton = modeButtons[mode.tabID] else { return }
        let navViews = ["clipboard", "devices", "transfers", "settings"].compactMap { navButtons[$0] }
        let keyViews: [NSView] = navViews + [searchField, selectedModeButton, groupButton, setToFilterButton,
                                            groupFilterButton, sortButton, directionButton, preferencesButton, tableView]
        for (index, view) in keyViews.enumerated() {
            view.nextKeyView = keyViews[(index + 1) % keyViews.count]
        }
    }

    private func focusedModeTabID() -> String? {
        guard let button = window?.firstResponder as? HistoryModeButton else { return nil }
        return button.identifier?.rawValue
    }

    private func focusModeButton(tabID: String) {
        guard let button = modeButtons[tabID] else { return }
        window?.makeFirstResponder(button)
        NSAccessibility.post(element: button, notification: .focusedUIElementChanged)
    }

    private func navigateModeTabs(from tabID: String, direction: Int) {
        let modes = visibleModes()
        guard let current = modes.firstIndex(where: { $0.tabID == tabID }) else { return }
        let target = current + direction
        guard modes.indices.contains(target) else {
            NSSound.beep()
            return
        }
        let targetMode = modes[target]
        setMode(targetMode, notify: true, focusTable: false)
        focusModeButton(tabID: targetMode.tabID)
    }

    private func modeTitle(for mode: Mode) -> String {
        switch mode {
        case .text: return Localization.t("Text History")
        case .links: return Localization.t("Links History")
        case .richText: return Localization.t("Rich Text History")
        case .files: return Localization.t("File History")
        }
    }

    private func configureToolbar() {
        toolbarStack.orientation = .horizontal
        toolbarStack.alignment = .centerY
        toolbarStack.spacing = 8
        toolbarStack.setAccessibilityLabel(Localization.t("Paxclip toolbar"))

        configureToolbarButton(groupButton, title: Localization.t("Set Group..."), action: #selector(groupToolbarClicked), accessibilityLabel: Localization.t("Set selected entries group, Command+G"))
        configureToolbarButton(setToFilterButton, title: Localization.t("Set to Filter"), action: #selector(setToFilterToolbarClicked), accessibilityLabel: Localization.t("Set selected entries to current group filter"))
        configureToolbarButton(groupFilterButton, title: Localization.t("Filter: All"), action: #selector(groupFilterToolbarClicked), accessibilityLabel: Localization.t("Filter by group, Option+G"))
        configureToolbarButton(sortButton, title: Localization.t("Sort: Last used"), action: #selector(sortToolbarClicked), accessibilityLabel: Localization.t("Sort history"))
        configureToolbarButton(directionButton, title: Localization.t("Newest first"), action: #selector(directionToolbarClicked), accessibilityLabel: Localization.t("Toggle sort direction"))
        configureToolbarButton(preferencesButton, title: Localization.t("Preferences..."), action: #selector(preferencesToolbarClicked), accessibilityLabel: Localization.t("Preferences, Command+,"))

        toolbarStack.addArrangedSubview(groupButton)
        toolbarStack.addArrangedSubview(setToFilterButton)
        toolbarStack.addArrangedSubview(groupFilterButton)
        toolbarStack.addArrangedSubview(selectedGroupLabel)
        toolbarStack.addArrangedSubview(sortButton)
        toolbarStack.addArrangedSubview(directionButton)
        toolbarStack.addArrangedSubview(preferencesButton)
        selectedGroupLabel.setAccessibilityLabel(Localization.t("Selected entry group"))
    }

    private func configureToolbarButton(_ button: NSButton, title: String, action: Selector, accessibilityLabel: String) {
        button.title = title
        button.target = self
        button.action = action
        button.bezelStyle = .rounded
        button.refusesFirstResponder = false
        button.setAccessibilityLabel(accessibilityLabel)
    }

    private func updateToolbarState() {
        let textMode = mode != .files
        groupButton.isHidden = !textMode
        setToFilterButton.isHidden = !textMode || isDeviceFilterActive || isReservedGroupFilter(groupFilter)
        groupFilterButton.isHidden = !textMode
        selectedGroupLabel.isHidden = !textMode
        setToFilterButton.title = Localization.format("Set to {0}", groupFilter)
        setToFilterButton.setAccessibilityLabel(Localization.format("Set selected entries to {0}", groupFilter))
        setToFilterButton.setContextHelp(Localization.t("Assign the current group filter to the selected clips. Device filters cannot be assigned as groups."))
        let filterLabel = isDeviceFilterActive ? Localization.format("Device: {0}", deviceFilter) : groupFilter
        let filterValue = filterLabel.isEmpty ? Localization.t("All") : filterLabel
        groupFilterButton.title = Localization.format("Filter: {0}", filterValue)
        groupFilterButton.setAccessibilityLabel(Localization.format("Filter by group or device, Option+G, current filter {0}", filterValue))
        groupFilterButton.setContextHelp(Localization.t("Show entries from a group or device. All removes this filter; your search and selected history section still apply."))
        updateSelectedGroupStatus()

        let selectedSort = sortOptions().first {
            $0.value.caseInsensitiveCompare(currentSortMode()) == .orderedSame
        }?.title ?? currentSortMode()
        sortButton.title = Localization.format("Sort: {0}", selectedSort)
        sortButton.setAccessibilityLabel(Localization.format("Sort {0}, current sort {1}", modeTitle(for: mode).lowercased(), selectedSort))
        sortButton.setContextHelp(Localization.t("Choose the ordering for this history section. Manual order preserves positions you arrange yourself."))

        let direction = sortDirectionTitle(descending: currentSortDescending())
        directionButton.title = direction
        directionButton.setAccessibilityLabel(Localization.format("Sort direction, {0}", direction))
        directionButton.setContextHelp(Localization.t("Reverse the current sort direction. This does not change clip creation or last-used dates."))
        configureMainKeyViewLoop()
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  window.isVisible,
                  window.isKeyWindow
            else { return event }
            guard let historyWindow = window as? HistoryWindow else { return event }
            guard historyWindow.clipboardShortcutsEnabled else {
                let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
                if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
                    historyWindow.onEscape?()
                    return nil
                }
                return event
            }
            if historyWindow.performKeyEquivalent(with: event) {
                return nil
            }
            return event
        }
    }

    @objc private func searchChanged() {
        applyFilter(preferredSelectedID: nil)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === searchField else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            focusHistoryTable()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            searchField.stringValue = ""
            searchChanged()
            focusHistoryTable()
            return true
        }
        return false
    }

    @objc private func modeButtonClicked(_ sender: HistoryModeButton) {
        guard let tabID = sender.identifier?.rawValue else { return }
        let selectedMode = modeForTabID(tabID)
        setMode(selectedMode, notify: true, focusTable: false)
        focusModeButton(tabID: selectedMode.tabID)
    }

    @objc private func groupToolbarClicked() {
        groupSelectedEntries()
    }

    @objc private func setToFilterToolbarClicked() {
        groupSelectedEntriesToCurrentFilter()
    }

    @objc private func groupFilterToolbarClicked() {
        showGroupFilterMenu()
    }

    @objc private func sortToolbarClicked() {
        showSortMenu(from: sortButton)
    }

    @objc private func directionToolbarClicked() {
        menuToggleDirection()
    }

    @objc private func preferencesToolbarClicked() {
        historyDelegate?.historyWindowDidRequestPreferences(self)
    }

    @objc private func doubleClicked() {
        chooseSelectedEntry()
    }

    private func setMode(_ newMode: Mode, notify: Bool, focusTable: Bool = true) {
        guard newMode != mode else {
            if focusTable {
                tableView.window?.makeFirstResponder(tableView)
            } else {
                focusModeButton(tabID: newMode.tabID)
            }
            return
        }
        rememberSelectionForCurrentMode()
        mode = newMode
        configureModeControl()
        updateTableAccessibility()
        updateToolbarState()
        applyFilter(preferredSelectedID: rememberedSelectionID(for: newMode))
        if notify {
            historyDelegate?.historyWindow(self, didChangeHistoryTab: mode.tabID)
        }
        if focusTable {
            tableView.window?.makeFirstResponder(tableView)
        } else {
            focusModeButton(tabID: newMode.tabID)
        }
    }

    private func applyFilter(preferredSelectedID: String?) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch mode {
        case .text, .links, .richText:
            let tabEntries: [ClipEntry]
            if mode == .richText {
                tabEntries = allEntries.filter { $0.RichText != nil }
            } else {
                let withoutRich = richTextHistoryEnabled ? allEntries.filter { $0.RichText == nil } : allEntries
                let linkMode = mode == .links
                tabEntries = linksHistoryEnabled
                    ? withoutRich.filter { LinkClassifier.isLinkOnlyText($0.Text) == linkMode }
                    : withoutRich
            }
            let grouped = filterEntries(tabEntries)
            if query.isEmpty {
                filteredEntries = grouped
            } else {
                filteredEntries = grouped.filter {
                    $0.Text.lowercased().contains(query)
                        || $0.Name.lowercased().contains(query)
                        || $0.Group.lowercased().contains(query)
                        || (LinkClassifier.isLinkOnlyText($0.Text)
                            && LinkPresentation.searchableText(urlText: $0.Text, assignedName: $0.Name).lowercased().contains(query))
                }
            }
        case .files:
            if query.isEmpty {
                filteredFileEvents = allFileEvents
            } else {
                filteredFileEvents = allFileEvents.filter { event in
                    event.Files.contains { $0.lowercased().contains(query) } ||
                    event.Source.lowercased().contains(query) ||
                    event.Operation.lowercased().contains(query)
                }
            }
        }
        rebuildRows()
        tableView.reloadData()
        updateTableAccessibility()
        updateStatusBar()
        if let preferredSelectedID,
           let index = rows.firstIndex(where: { row in
               switch row {
               case .entry(let entry): return entry.Id == preferredSelectedID
               case .fileEvent(let event): return event.Id == preferredSelectedID
               case .separator: return false
               }
           }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
        } else if let preferredRowAfterReload {
            self.preferredRowAfterReload = nil
            let clamped = max(0, min(preferredRowAfterReload, rows.count - 1))
            if let selectable = firstSelectableRow(startingAt: clamped) {
                tableView.selectRowIndexes(IndexSet(integer: selectable), byExtendingSelection: false)
                tableView.scrollRowToVisible(selectable)
            }
        } else if let rememberedRow = rememberedSelectionRow(for: mode), !rows.isEmpty {
            let clamped = max(0, min(rememberedRow, rows.count - 1))
            let selectedRow = firstSelectableRow(startingAt: clamped) ?? firstSelectableRow(startingAt: 0) ?? 0
            tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
            tableView.scrollRowToVisible(selectedRow)
        } else if !rows.isEmpty {
            let selectedRow = firstSelectableRow(startingAt: min(max(tableView.selectedRow, 0), rows.count - 1)) ?? firstSelectableRow(startingAt: 0) ?? 0
            tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
        }
        rememberSelectionForCurrentMode()
    }

    func configureSteadyStatusProvider(_ provider: @escaping () -> String) {
        steadyStatusProvider = provider
        updateStatusBar(force: true)
    }

    func refreshSteadyStatus() {
        updateStatusBar(force: true)
    }

    private func updateStatusBar(force: Bool = false) {
        if transientStatusActive && !force { return }
        if force {
            transientStatusResetWorkItem?.cancel()
            transientStatusResetWorkItem = nil
            transientStatusActive = false
        }
        let visibleCount: Int
        let totalCount: Int

        switch mode {
        case .files:
            visibleCount = filteredFileEvents.count
            totalCount = allFileEvents.count
        case .richText:
            visibleCount = filteredEntries.count
            totalCount = allEntries.filter { $0.RichText != nil }.count
        case .text, .links:
            visibleCount = filteredEntries.count
            let withoutRich = richTextHistoryEnabled ? allEntries.filter { $0.RichText == nil } : allEntries
            if linksHistoryEnabled {
                let linkMode = mode == .links
                totalCount = withoutRich.filter { LinkClassifier.isLinkOnlyText($0.Text) == linkMode }.count
            } else {
                totalCount = withoutRich.count
            }
        }

        let itemDescription: String
        switch mode {
        case .files:
            itemDescription = totalCount == 1 ? Localization.t("file history event") : Localization.t("file history events")
        case .richText:
            itemDescription = totalCount == 1 ? Localization.t("rich text entry") : Localization.t("rich text entries")
        case .links:
            itemDescription = totalCount == 1 ? Localization.t("link entry") : Localization.t("link entries")
        case .text:
            itemDescription = totalCount == 1 ? Localization.t("clipboard entry") : Localization.t("clipboard entries")
        }
        let countText: String
        if visibleCount == totalCount {
            countText = Localization.format("{0} {1}.", visibleCount, itemDescription)
        } else {
            countText = Localization.format("Showing {0} of {1} {2}.", visibleCount, totalCount, itemDescription)
        }
        let state = steadyStatusProvider().trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedState = state.isEmpty || state.hasSuffix(".") ? state : state + "."
        let text = normalizedState.isEmpty ? countText : countText + " " + normalizedState
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusLabel.setAccessibilityValue(text)
    }

    func reportPasteStatus(_ text: String) {
        transientStatusResetWorkItem?.cancel()
        transientStatusActive = true
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusLabel.setAccessibilityValue(text)
        NSAccessibility.post(
            element: statusLabel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue
            ]
        )
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.transientStatusActive = false
            self.transientStatusResetWorkItem = nil
            self.updateStatusBar(force: true)
        }
        transientStatusResetWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: workItem)
    }

    private func filterEntries(_ entries: [ClipEntry]) -> [ClipEntry] {
        if isDeviceFilterActive {
            let filter = deviceFilter.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !filter.isEmpty && filter.caseInsensitiveCompare("All") != .orderedSame else { return entries }
            return entries.filter { $0.SourceMachine.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(filter) == .orderedSame }
        }
        let filter = groupFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty && filter.caseInsensitiveCompare("All") != .orderedSame else { return entries }
        if filter.caseInsensitiveCompare("Pinned") == .orderedSame {
            return entries.filter(\.Pinned)
        }
        if filter.caseInsensitiveCompare("Named") == .orderedSame {
            return entries.filter { !$0.Name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        if filter.caseInsensitiveCompare("Ungrouped") == .orderedSame {
            return entries.filter { $0.Group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        return entries.filter { $0.Group.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(filter) == .orderedSame }
    }

    private func rebuildRows() {
        rows.removeAll()
        switch mode {
        case .text, .links, .richText:
            let pinned = filteredEntries.filter(\.Pinned)
            let normal = filteredEntries.filter { !$0.Pinned }
            rows.append(contentsOf: pinned.map(Row.entry))
            if !pinned.isEmpty && !normal.isEmpty {
                rows.append(.separator("Normal entries"))
            }
            rows.append(contentsOf: normal.map(Row.entry))
        case .files:
            let pinned = filteredFileEvents.filter(\.Pinned)
            let normal = filteredFileEvents.filter { !$0.Pinned }
            rows.append(contentsOf: pinned.map(Row.fileEvent))
            if !pinned.isEmpty && !normal.isEmpty {
                rows.append(.separator("Normal file events"))
            }
            rows.append(contentsOf: normal.map(Row.fileEvent))
        }
    }

    private func selectedID() -> String? {
        switch rows.indices.contains(tableView.selectedRow) ? rows[tableView.selectedRow] : nil {
        case .entry(let entry): return entry.Id
        case .fileEvent(let event): return event.Id
        case .separator, nil: return nil
        }
    }

    private func rememberSelectionForCurrentMode() {
        let row = tableView.selectedRow
        let id = selectedID()
        switch mode {
        case .text, .links, .richText:
            rememberedTextSelectionID = id
            rememberedTextSelectionRow = row >= 0 ? row : nil
        case .files:
            rememberedFileSelectionID = id
            rememberedFileSelectionRow = row >= 0 ? row : nil
        }
    }

    private func rememberedSelectionID(for mode: Mode) -> String? {
        switch mode {
        case .text, .links, .richText: return rememberedTextSelectionID
        case .files: return rememberedFileSelectionID
        }
    }

    private func rememberedSelectionRow(for mode: Mode) -> Int? {
        switch mode {
        case .text, .links, .richText: return rememberedTextSelectionRow
        case .files: return rememberedFileSelectionRow
        }
    }

    private func sortDirectionTitle(descending: Bool) -> String {
        if mode == .files {
            switch fileSortMode.uppercased() {
            case "TIME": return descending ? "Newest first" : "Oldest first"
            case "FILES": return descending ? "Most files first" : "Fewest files first"
            case "NAME", "OPERATION", "SOURCE": return descending ? "Z first" : "A first"
            default: return descending ? "Bottom manual item first" : "Top manual item first"
            }
        }
        switch textSortMode.uppercased() {
        case "LASTUSED", "ADDED": return descending ? "Newest first" : "Oldest first"
        case "TEXT", "GROUP", "MACHINE": return descending ? "Z first" : "A first"
        default: return descending ? "Bottom manual item first" : "Top manual item first"
        }
    }

    private func updateTableAccessibility() {
        tableView.setAccessibilityLabel(modeTitle(for: mode))
        tableView.tableColumns.first?.title = modeTitle(for: mode)
    }

	func populateNativeMenu(_ menu: NSMenu, enabled: Bool) {
		let enabled = enabled && activeSection == "clipboard"
		let hasTextSelection = enabled && !selectedEntries().isEmpty && mode != .files
		let hasFileSelection = enabled && !selectedFileEvents().isEmpty && mode == .files
		let hasSelection = hasTextSelection || hasFileSelection
		switch menu.title {
		case "File":
			addNativeItem(Localization.t("Import..."), action: #selector(menuImport), to: menu, key: "i", enabled: enabled)
			addNativeItem(Localization.t("Export..."), action: #selector(menuExport), to: menu, key: "e", enabled: enabled)
		case "Edit":
			addNativeItem(Localization.t("Copy"), action: #selector(menuCopySelected), to: menu, key: "c", enabled: hasSelection)
			addNativeItem(Localization.t("Copy Name and Content"), action: #selector(menuCopyNameAndContent), to: menu, key: "\r", enabled: hasTextSelection)
			addNativeItem(Localization.t("Cut"), action: #selector(menuCutSelected), to: menu, key: "x", enabled: hasTextSelection)
			addNativeItem(Localization.t("Paste After Selected"), action: #selector(menuPasteAfterSelected), to: menu, key: "v", enabled: enabled && mode != .files)
			menu.addItem(.separator())
			addNativeItem(Localization.t("Entry Properties..."), action: #selector(menuEditSelected), to: menu, key: HistoryMenuKey.f2, modifiers: [], enabled: hasTextSelection)
			addNativeItem(mode == .files ? Localization.t("View File Event Details") : Localization.t("View Selected Text"), action: #selector(menuViewSelected), to: menu, key: HistoryMenuKey.f4, modifiers: [], enabled: hasSelection)
			menu.addItem(.separator())
			addNativeItem(Localization.t("Find..."), action: #selector(menuFind), to: menu, key: "f", enabled: enabled)
			addNativeItem(Localization.t("Find Next"), action: #selector(menuFindNext), to: menu, key: HistoryMenuKey.f3, modifiers: [], enabled: enabled)
			addNativeItem(Localization.t("Find Previous"), action: #selector(menuFindPrevious), to: menu, key: HistoryMenuKey.f3, modifiers: [.shift], enabled: enabled)
		case "Actions":
			addNativeItem(Localization.t("Choose Selected"), action: #selector(menuChooseSelected), to: menu, enabled: hasSelection)
			addNativeItem(Localization.t("Pin or Unpin Selected"), action: #selector(menuTogglePin), to: menu, key: "\r", modifiers: [.shift], enabled: hasSelection)
			addNativeItem(Localization.t("Delete Selected"), action: #selector(menuDeleteSelected), to: menu, key: "\u{7f}", enabled: hasSelection)
			addNativeItem(Localization.t("Move Up"), action: #selector(menuMoveUp), to: menu, key: HistoryMenuKey.up, modifiers: [.option], enabled: hasSelection)
			addNativeItem(Localization.t("Move Down"), action: #selector(menuMoveDown), to: menu, key: HistoryMenuKey.down, modifiers: [.option], enabled: hasSelection)
			let pinned = pinnedRows()
			if !pinned.isEmpty {
				let pinnedMenu = NSMenu(title: "Pinned Shortcuts")
				pinnedMenu.autoenablesItems = false
				for (index, row) in pinned.prefix(10).enumerated() {
					let key = index == 9 ? "0" : "\(index + 1)"
					let item = addNativeItem(rowTitle(row), action: #selector(menuPinnedChoose(_:)), to: pinnedMenu, key: key, modifiers: [.control], enabled: enabled)
					item.representedObject = index
				}
				let root = NSMenuItem(title: Localization.t("Pinned Shortcuts"), action: nil, keyEquivalent: "")
				root.submenu = pinnedMenu
				menu.addItem(root)
			}
			menu.addItem(.separator())
			if mode == .files {
				addNativeItem(Localization.t("Go to File"), action: #selector(menuGoToFile), to: menu, key: "\r", enabled: hasFileSelection)
				addNativeItem(Localization.t("Open File Location and Close"), action: #selector(menuOpenLink), to: menu, key: "\r", modifiers: [.option], enabled: hasFileSelection)
				menu.addItem(.separator())
				let hasNormalFileEvents = allFileEvents.contains { !$0.Pinned }
				addNativeItem(Localization.t("Clear Unpinned File History..."), action: #selector(menuClearNormalFileHistory), to: menu, key: "\u{7f}", modifiers: [.control], enabled: enabled && hasNormalFileEvents)
				addNativeItem(Localization.t("Remove Unavailable File Events"), action: #selector(menuRemoveUnavailableFileHistory), to: menu, key: "\u{7f}", modifiers: [.option], enabled: enabled && hasNormalFileEvents)
			} else {
				addNativeItem(Localization.t("Open Image or Link"), action: #selector(menuOpenLink), to: menu, key: "\r", modifiers: [.option], enabled: enabled && selectedEntry().map { LinkPresentation.webURL($0.Text) != nil || EmbeddedImageHTML.imageInfo(from: $0.RichText) != nil } == true)
				addNativeItem(Localization.t("Set as Quick Paste Target..."), action: #selector(menuSetQuickCopyTarget), to: menu, enabled: hasTextSelection)
				addNativeItem(Localization.t("Push to Other Devices"), action: #selector(menuPushToOtherMachines), to: menu, key: "p", enabled: hasTextSelection)
				menu.addItem(.separator())
				addNativeItem(Localization.t("Remove URL Tracking"), action: #selector(menuCleanTracking), to: menu, key: "r", modifiers: [.command, .shift], enabled: hasTextSelection)
				addNativeItem(Localization.t("Clean Link for Sharing"), action: #selector(menuCleanForSharing), to: menu, key: "s", modifiers: [.command, .shift], enabled: hasTextSelection)
				let lineMenu = NSMenu(title: "Line Endings")
				lineMenu.autoenablesItems = false
				addNativeItem(Localization.t("Convert to Windows CRLF"), action: #selector(menuNormalizeLineEndingsWindows), to: lineMenu, enabled: hasTextSelection)
				addNativeItem(Localization.t("Convert to Unix LF"), action: #selector(menuNormalizeLineEndingsUnix), to: lineMenu, enabled: hasTextSelection)
				addNativeItem(Localization.t("Convert to Old Mac CR"), action: #selector(menuNormalizeLineEndingsOldMac), to: lineMenu, enabled: hasTextSelection)
				let root = NSMenuItem(title: Localization.t("Line Endings"), action: nil, keyEquivalent: "")
				root.submenu = lineMenu
				menu.addItem(root)
			}
		case "Groups":
			addNativeItem(Localization.t("Group Selected..."), action: #selector(menuGroupSelected), to: menu, key: "g", enabled: hasTextSelection)
			addNativeItem(Localization.format("Set Selected to {0}", groupFilter), action: #selector(menuGroupSelectedToCurrentFilter), to: menu, enabled: hasTextSelection && !isDeviceFilterActive && !isReservedGroupFilter(groupFilter))
			menu.addItem(.separator())
			for (index, group) in groupFilterItems().enumerated() {
				if index == reservedGroupFilterItems().count { menu.addItem(.separator()) }
				let key = index < 10 ? (index == 9 ? "0" : "\(index + 1)") : ""
				let item = addNativeItem(group, action: #selector(menuGroupFilterChanged(_:)), to: menu, key: key, modifiers: [.option], enabled: enabled && mode != .files)
				item.representedObject = group
				item.state = !isDeviceFilterActive && group.caseInsensitiveCompare(groupFilter) == .orderedSame ? .on : .off
			}
			if !existingDevices().isEmpty {
				menu.addItem(.separator())
				let devicesMenu = NSMenu(title: "Devices")
				devicesMenu.autoenablesItems = false
				for device in existingDevices() {
					let item = addNativeItem(device, action: #selector(menuDeviceFilterChanged(_:)), to: devicesMenu, enabled: enabled && mode != .files)
					item.representedObject = device
					item.state = isDeviceFilterActive && device.caseInsensitiveCompare(deviceFilter) == .orderedSame ? .on : .off
				}
				let root = NSMenuItem(title: Localization.t("Devices"), action: nil, keyEquivalent: "")
				root.submenu = devicesMenu
				menu.addItem(root)
			}
		case "Quick Paste":
			let targets = quickPasteTargets()
			if targets.isEmpty {
				let item = NSMenuItem(title: Localization.t("No Quick Paste targets assigned"), action: nil, keyEquivalent: "")
				item.isEnabled = false
				menu.addItem(item)
			} else {
				for target in targets {
					let item = addNativeItem(quickPasteTargetMenuTitle(entry: target.entry, hotkey: target.hotkey, mode: target.mode), action: #selector(menuQuickPasteTargetSelected(_:)), to: menu, enabled: enabled)
					item.representedObject = target.entry.Id
				}
			}
		case "View":
			for (index, visibleMode) in visibleModes().enumerated() {
				let item = addNativeItem(modeTitle(for: visibleMode), action: menuSelector(for: visibleMode), to: menu, key: "\(index + 1)", modifiers: [.command], enabled: enabled)
				item.state = mode == visibleMode ? .on : .off
			}
			menu.addItem(.separator())
			addNativeItem(Localization.t("Move History Tab Left"), action: #selector(menuMoveHistoryTabLeft), to: menu, key: HistoryMenuKey.left, modifiers: [.option], enabled: enabled)
			addNativeItem(Localization.t("Move History Tab Right"), action: #selector(menuMoveHistoryTabRight), to: menu, key: HistoryMenuKey.right, modifiers: [.option], enabled: enabled)
			let sortMenu = NSMenu(title: "Sort By")
			sortMenu.autoenablesItems = false
			for option in sortOptions() {
				let item = addNativeItem(option.title, action: #selector(menuSortChanged(_:)), to: sortMenu, enabled: enabled)
				item.representedObject = option.value
				item.state = option.value.caseInsensitiveCompare(currentSortMode()) == .orderedSame ? .on : .off
			}
			let sortRoot = NSMenuItem(title: Localization.t("Sort By"), action: nil, keyEquivalent: "")
			sortRoot.submenu = sortMenu
			menu.addItem(.separator())
			menu.addItem(sortRoot)
			addNativeItem(sortDirectionTitle(descending: currentSortDescending()), action: #selector(menuToggleDirection), to: menu, enabled: enabled)
			menu.addItem(.separator())
			addNativeItem(Localization.t("First History Row"), action: #selector(menuFirstRow), to: menu, key: HistoryMenuKey.home, modifiers: [], enabled: enabled)
			addNativeItem(Localization.t("Last History Row"), action: #selector(menuLastRow), to: menu, key: HistoryMenuKey.end, modifiers: [], enabled: enabled)
			addNativeItem(Localization.t("Previous Page"), action: #selector(menuPageUp), to: menu, key: HistoryMenuKey.pageUp, modifiers: [], enabled: enabled)
			addNativeItem(Localization.t("Next Page"), action: #selector(menuPageDown), to: menu, key: HistoryMenuKey.pageDown, modifiers: [], enabled: enabled)
			// A bare Backspace menu equivalent would also intercept editing in Search.
			addNativeItem(Localization.t("Jump to Normal Entries (Backspace)"), action: #selector(menuJumpToNormal), to: menu, enabled: enabled)
		default:
			break
		}
	}

	@discardableResult
	private func addNativeItem(_ title: String, action: Selector, to menu: NSMenu, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], enabled: Bool) -> NSMenuItem {
		let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
		item.keyEquivalentModifierMask = modifiers
		item.target = self
		item.isEnabled = enabled
		menu.addItem(item)
		return item
	}

    private func showSortMenu(from anchor: NSView) {
        let menu = NSMenu(title: mode == .files ? Localization.t("Sort File History By") : Localization.t("Sort Text History By"))
        for option in sortOptions() {
            let item = addMenuItem(option.title, action: #selector(menuSortChanged(_:)), to: menu)
            item.representedObject = option.value
            item.state = option.value.caseInsensitiveCompare(currentSortMode()) == .orderedSame ? .on : .off
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 2), in: anchor)
    }

    private func showGroupFilterMenu() {
        guard mode != .files else {
            setMode(.text, notify: true)
            return
        }
        let menu = NSMenu(title: "History Filter")
        for (index, group) in groupFilterItems().enumerated() {
            if index == reservedGroupFilterItems().count {
                menu.addItem(.separator())
            }
            let shortcut = groupShortcutLabel(index: index)
            let item = addMenuItem(group, action: #selector(menuGroupFilterChanged(_:)), to: menu, shortcut: shortcut)
            item.representedObject = group
            item.state = !isDeviceFilterActive && group.caseInsensitiveCompare(groupFilter) == .orderedSame ? .on : .off
        }
        addDeviceFilterSection(to: menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: groupFilterButton.bounds.height + 2), in: groupFilterButton)
    }

    @discardableResult
    private func addMenuItem(_ title: String, action: Selector, to menu: NSMenu, shortcut: String? = nil) -> NSMenuItem {
        let displayTitle = shortcut.map { "\(title)\t\($0)" } ?? title
        let item = NSMenuItem(title: displayTitle, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func sortOptions() -> [(value: String, title: String)] {
        mode == .files
            ? [("Time", "Time captured"), ("Files", "File count"), ("Name", "Name"), ("Operation", "Operation"), ("Source", "Source application"), ("Manual", "Manual order")]
            : [("LastUsed", "Last used"), ("Added", "Added"), ("Text", "Text"), ("Group", "Group"), ("Machine", "Device"), ("Manual", "Manual order")]
    }

    private func currentSortMode() -> String {
        mode == .files ? fileSortMode : textSortMode
    }

    private func currentSortDescending() -> Bool {
        mode == .files ? fileSortDescending : textSortDescending
    }

    private func rowTitle(_ row: Row) -> String {
        switch row {
        case .entry(let entry):
            let text = entry.Name.isEmpty ? entry.Text : entry.Name
            return String(text.prefix(60))
        case .fileEvent(let event):
            return String(fileEventLabel(event).prefix(60))
        case .separator(let title):
            return title
        }
    }

    private func pinnedRows() -> [Row] {
        switch mode {
        case .text, .links, .richText: return filteredEntries.filter(\.Pinned).map(Row.entry)
        case .files: return filteredFileEvents.filter(\.Pinned).map(Row.fileEvent)
        }
    }

    private func activatePinnedShortcut(index: Int) {
        let pinned = pinnedRows()
        guard index >= 0 && index < pinned.count else {
            NSSound.beep()
            return
        }
        switch pinned[index] {
        case .entry(let entry):
            historyDelegate?.historyWindow(self, didChoose: entry)
        case .fileEvent(let event):
            historyDelegate?.historyWindow(self, didChooseFileEvents: [event])
        case .separator:
            break
        }
    }

    @objc private func menuChooseSelected() { chooseSelectedEntry() }
    @objc private func menuCopySelected() { copySelectedEntries() }
    @objc private func menuCopyNameAndContent() { copySelectedNameAndContent() }
    @objc private func menuCutSelected() { cutSelectedEntries() }
    @objc private func menuPasteAfterSelected() { pasteAfterSelectedEntry() }
    @objc private func menuImport() { requestImport() }
    @objc private func menuExport() { requestExport() }
    @objc private func menuCleanTracking() { cleanSelectedEntriesForTracking() }
    @objc private func menuCleanForSharing() { cleanSelectedEntriesForSharing() }
    @objc private func menuNormalizeLineEndingsWindows() { normalizeSelectedLineEndings(.windows) }
    @objc private func menuNormalizeLineEndingsUnix() { normalizeSelectedLineEndings(.unix) }
    @objc private func menuNormalizeLineEndingsOldMac() { normalizeSelectedLineEndings(.oldMac) }
    @objc private func menuGoToFile() { goToSelectedFileEvent() }
    @objc private func menuEditSelected() { editSelectedEntry() }
    @objc private func menuViewSelected() { viewSelectedItem() }
    @objc private func menuOpenLink() { openSelectedLink() }
    @objc private func menuSetQuickCopyTarget() { setQuickCopyTarget() }
    @objc private func menuPushToOtherMachines() { pushSelectedToOtherMachines() }
    @objc private func menuQuickPasteTargetSelected(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        focusEntry(id: id)
    }
    @objc private func menuGroupSelected() { groupSelectedEntries() }
    @objc private func menuGroupSelectedToCurrentFilter() { groupSelectedEntriesToCurrentFilter() }
    @objc private func menuTogglePin() { toggleSelectedPin() }
    @objc private func menuDeleteSelected() { deleteSelectedEntry() }
	@objc private func menuClearNormalFileHistory() { requestClearNormalFileHistory() }
	@objc private func menuRemoveUnavailableFileHistory() { historyDelegate?.historyWindowDidRequestRemoveUnavailableFileHistory(self) }
    @objc private func menuMoveUp() { moveSelectedItems(direction: -1) }
    @objc private func menuMoveDown() { moveSelectedItems(direction: 1) }
	@objc private func menuFirstRow() { selectBoundaryRow(first: true) }
	@objc private func menuLastRow() { selectBoundaryRow(first: false) }
	@objc private func menuPageUp() { selectPage(direction: -1) }
	@objc private func menuPageDown() { selectPage(direction: 1) }
    @objc private func menuTextHistory() { setMode(.text, notify: true) }
    @objc private func menuLinksHistory() { setMode(.links, notify: true) }
    @objc private func menuRichTextHistory() { setMode(.richText, notify: true) }
    @objc private func menuFileHistory() { setMode(.files, notify: true) }
    @objc private func menuMoveHistoryTabLeft() { moveCurrentHistoryTab(direction: -1) }
    @objc private func menuMoveHistoryTabRight() { moveCurrentHistoryTab(direction: 1) }

    private func menuSelector(for mode: Mode) -> Selector {
        switch mode {
        case .text: return #selector(menuTextHistory)
        case .links: return #selector(menuLinksHistory)
        case .richText: return #selector(menuRichTextHistory)
        case .files: return #selector(menuFileHistory)
        }
    }
    @objc private func menuJumpToNormal() { jumpToFirstNormalEntry() }
    @objc private func menuFind() { focusSearch() }
    @objc private func menuFindNext() { selectSearchResult(direction: 1) }
    @objc private func menuFindPrevious() { selectSearchResult(direction: -1) }

    private var openedImageFiles: [EmbeddedImagePasteboardFile] = []
    private static let maximumOpenedImageFiles = 16

    private func openSelectedLink() {
        guard (mode == .files ? selectedFileEvents().count : selectedEntries().count) == 1 else {
            reportPasteStatus("Select one image, link or file-history item first.")
            NSSound.beep()
            return
        }
        if mode == .files {
            guard let event = selectedFileEvent(), event.Files.count == 1,
                  FileManager.default.fileExists(atPath: event.Files[0]) else {
                reportPasteStatus("Select one available file or folder first.")
                NSSound.beep()
                return
            }
            goToSelectedFileEvent()
            hide()
            return
        }
        if let entry = selectedEntry(), let image = EmbeddedImageHTML.imageInfo(from: entry.RichText) {
            do {
                let file = try EmbeddedImagePasteboardFile(data: image.data,
                    filename: EmbeddedImageFileNaming.suggestedFilename(capturedUnixMs: entry.CreatedUnixMs,
                        device: entry.SourceMachine, mimeType: image.mimeType),
                    capturedUnixMs: entry.CreatedUnixMs)
                guard NSWorkspace.shared.open(file.fileURL) else {
                    reportPasteStatus("The selected image could not be opened.")
                    NSSound.beep()
                    return
                }
                openedImageFiles.append(file)
                if openedImageFiles.count > Self.maximumOpenedImageFiles { openedImageFiles.removeFirst() }
                reportPasteStatus("Opened image in the default application.")
                hide()
            } catch {
                reportPasteStatus("The selected image could not be opened: \(error.localizedDescription)")
                NSSound.beep()
            }
            return
        }
        guard let entry = selectedEntry(),
              let url = LinkPresentation.webURL(entry.Text)
        else {
            NSSound.beep()
            reportPasteStatus("Select one HTTP or HTTPS link first.")
            return
        }
        guard NSWorkspace.shared.open(url) else {
            NSSound.beep()
            reportPasteStatus("The selected link could not be opened.")
            return
        }
        reportPasteStatus("Opened link in the default browser.")
        hide()
    }
    @objc private func menuToggleDirection() {
        if mode == .files {
            fileSortDescending.toggle()
        } else {
            textSortDescending.toggle()
        }
        updateToolbarState()
        historyDelegate?.historyWindowDidToggleSortDirection(self, fileHistory: mode == .files)
    }

    @objc private func menuSortChanged(_ sender: NSMenuItem) {
        guard let sortMode = sender.representedObject as? String else { return }
        if mode == .files {
            fileSortMode = sortMode
        } else {
            textSortMode = sortMode
        }
        updateToolbarState()
        historyDelegate?.historyWindow(self, didChangeSortMode: sortMode, fileHistory: mode == .files)
    }

    @objc private func menuPinnedChoose(_ sender: NSMenuItem) {
        guard let index = sender.representedObject as? Int else { return }
        activatePinnedShortcut(index: index)
    }

    @objc private func menuGroupFilterChanged(_ sender: NSMenuItem) {
        guard let group = sender.representedObject as? String else { return }
        setGroupFilter(group)
    }

    @objc private func menuDeviceFilterChanged(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? String else { return }
        setDeviceFilter(device)
    }

    private func applyGroupFilter(at index: Int) {
        guard mode != .files else {
            setMode(.text, notify: true)
            return
        }
        let groups = groupFilterItems()
        guard index >= 0 && index < groups.count else {
            NSSound.beep()
            return
        }
        setGroupFilter(groups[index])
    }

    private func setGroupFilter(_ group: String) {
        historyFilterType = "Group"
        groupFilter = group
        updateToolbarState()
        historyDelegate?.historyWindow(self, didChangeGroupFilter: group)
        applyFilter(preferredSelectedID: nil)
    }

    private func setDeviceFilter(_ device: String) {
        historyFilterType = "Device"
        deviceFilter = device
        updateToolbarState()
        historyDelegate?.historyWindow(self, didChangeDeviceFilter: device)
        applyFilter(preferredSelectedID: nil)
    }

    private func selectedEntry() -> ClipEntry? {
        let row = tableView.selectedRow
        guard row >= 0 && row < rows.count else { return nil }
        if case .entry(let entry) = rows[row] {
            return entry
        }
        return nil
    }

    private func selectedEntries() -> [ClipEntry] {
        tableView.selectedRowIndexes.compactMap { row in
            guard row >= 0 && row < rows.count else { return nil }
            if case .entry(let entry) = rows[row] { return entry }
            return nil
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        rememberSelectionForCurrentMode()
        updateSelectedGroupStatus()
    }

    private func selectedFileEvent() -> FileClipboardEvent? {
        let row = tableView.selectedRow
        guard row >= 0 && row < rows.count else { return nil }
        if case .fileEvent(let event) = rows[row] {
            return event
        }
        return nil
    }

    private func selectedFileEvents() -> [FileClipboardEvent] {
        tableView.selectedRowIndexes.compactMap { row in
            guard row >= 0 && row < rows.count else { return nil }
            if case .fileEvent(let event) = rows[row] { return event }
            return nil
        }
    }

    private func chooseSelectedEntry(triggeredByEnter: Bool = false) {
        if let entry = selectedEntry() {
            if triggeredByEnter {
                historyDelegate?.historyWindow(self, didChooseUsingEnter: entry)
            } else {
                historyDelegate?.historyWindow(self, didChoose: entry)
            }
        } else {
            let events = selectedFileEvents()
            guard !events.isEmpty else { return }
            historyDelegate?.historyWindow(self, didChooseFileEvents: events)
        }
    }

    private func toggleSelectedPin() {
        if let entry = selectedEntry() {
            historyDelegate?.historyWindow(self, didTogglePin: entry)
        } else if let event = selectedFileEvent() {
            historyDelegate?.historyWindow(self, didTogglePinFileEvent: event)
        }
    }

    private func deleteSelectedEntry() {
        if mode == .files, NSEvent.modifierFlags.contains(.control) {
            requestClearNormalFileHistory()
            return
        }
        if mode == .files, NSEvent.modifierFlags.contains(.option) {
            historyDelegate?.historyWindowDidRequestRemoveUnavailableFileHistory(self)
            return
        }
        switch mode {
        case .text, .links, .richText:
            let entries = selectedEntries()
            guard !entries.isEmpty else { return }
            if entries.contains(where: \.Pinned) {
                NSSound.beep()
                return
            }
            guard confirmDeletion(count: entries.count, itemName: "clipboard entry") else { return }
            preferredRowAfterReload = tableView.selectedRowIndexes.min()
            for entry in entries {
                historyDelegate?.historyWindow(self, didDelete: entry)
            }
        case .files:
            let events = selectedFileEvents()
            guard !events.isEmpty else { return }
            if events.contains(where: \.Pinned) {
                NSSound.beep()
                return
            }
            guard confirmDeletion(count: events.count, itemName: "file-history event") else { return }
            preferredRowAfterReload = tableView.selectedRowIndexes.min()
            for event in events {
                historyDelegate?.historyWindow(self, didDeleteFileEvent: event)
            }
        }
    }

    private func requestClearNormalFileHistory() {
        guard mode == .files, allFileEvents.contains(where: { !$0.Pinned }) else { return }
        let alert = NSAlert()
        alert.messageText = Localization.t("Clear unpinned file history?")
        alert.informativeText = Localization.t("This removes the unpinned file-history events from Paxclip on this Mac. It does not delete files from disk.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.addButton(withTitle: Localization.t("Clear History"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        historyDelegate?.historyWindowDidRequestClearNormalFileHistory(self)
    }

    private func confirmDeletion(count: Int, itemName: String) -> Bool {
        guard confirmDeletions else { return true }
        let alert = NSAlert()
        alert.messageText = count == 1
            ? Localization.format("Delete selected {0}?", itemName)
            : Localization.format("Delete {0} selected {1}s?", count, itemName)
        alert.informativeText = Localization.t("This removes the selection from synchronized history.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: Localization.t("Cancel"))
        alert.addButton(withTitle: Localization.t("Delete"))
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = Localization.t("Do not ask again")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        if alert.suppressionButton?.state == .on {
            confirmDeletions = false
            historyDelegate?.historyWindowDidDisableDeletionConfirmation(self)
        }
        return true
    }

    private func editSelectedEntry() {
        guard let entry = selectedEntry() else { return }
        showEntryProperties(entry: entry, quickCopyOnly: false)
    }

    private func viewSelectedItem() {
        if let entry = selectedEntry() {
            showReadOnlyText(
                title: Localization.t("Clipboard Entry Text"),
                accessibilityLabel: Localization.t("Selected clipboard entry text"),
                text: entry.Text,
                details: clipboardEntryDetails(entry),
                richText: entry.RichText,
                copySelection: { [weak self] text in
                    guard let self else { return false }
                    return self.historyDelegate?.historyWindow(self, didCopyTextSelection: text) ?? false
                }
            )
            return
        }

        if let event = selectedFileEvent() {
            var lines: [String] = [
                Localization.format("Operation: {0}", event.Operation.isEmpty ? Localization.t("Copy") : event.Operation),
                Localization.format("File count: {0}", event.FileCount),
                Localization.format("Contains text: {0}", event.ContainsText ? Localization.t("Yes") : Localization.t("No"))
            ]
            if !event.Source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append(Localization.format("Source: {0}", event.Source))
            }
            if !event.SourceMachine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append(Localization.format("Device: {0}", event.SourceMachine))
            }
            if event.CapturedUnixMs > 0 {
                let date = Date(timeIntervalSince1970: TimeInterval(event.CapturedUnixMs) / 1000.0)
                lines.append(Localization.format("Captured: {0}", dateFormatter.string(from: date)))
            }
            if event.Pinned {
                lines.append(Localization.format("Pinned: {0}", Localization.t("Yes")))
            }
            if !event.Formats.isEmpty {
                lines.append("")
                lines.append(Localization.t("Formats:"))
                lines.append(contentsOf: event.Formats.map { Localization.format("- {0}", $0) })
            }
            if !event.Files.isEmpty {
                lines.append("")
                lines.append(Localization.t("Files:"))
                lines.append(contentsOf: event.Files.map { Localization.format("- {0}", $0) })
            }
            showReadOnlyText(title: Localization.t("File Event Details"), accessibilityLabel: Localization.t("Selected file history event details"), text: lines.joined(separator: "\n"))
            return
        }

        NSSound.beep()
    }

    private func clipboardEntryDetails(_ entry: ClipEntry) -> [(String, String)] {
        var details: [(String, String)] = []
        addDetail(&details, "Name", entry.Name)
        addDetail(&details, "Group", entry.Group)
        addDetail(&details, "Device", entry.SourceMachine)
        details.append(("Pinned", entry.Pinned ? "Yes" : "No"))
        details.append(("Template", entry.IsTemplate ? "Yes" : "No"))
        if entry.CreatedUnixMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.CreatedUnixMs) / 1000.0)
            details.append(("Added", dateFormatter.string(from: date)))
        }
        if entry.LastUsedUnixMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.LastUsedUnixMs) / 1000.0)
            details.append(("Last used", dateFormatter.string(from: date)))
        }
        if entry.ManualOrder > 0 {
            details.append(("Manual order", String(entry.ManualOrder)))
        }
        details.append(("Text length", String(entry.Text.count)))
        details.append(("Links", String(countLinks(in: entry.Text))))
        if let richText = RichTextData.normalize(entry.RichText) {
            var formats: [String] = []
            if !richText.HtmlFragment.isEmpty { formats.append("HTML") }
            if !richText.RtfBase64.isEmpty { formats.append("RTF") }
            details.append(("Formatting", formats.joined(separator: " and ")))
            if let image = EmbeddedImageHTML.imageInfo(from: richText) {
                details.append((Localization.t("Image filename"), image.filename))
                details.append((Localization.t("Image type"), image.mimeType == "image/png" ? "PNG" : "JPEG"))
                details.append((Localization.t("Image dimensions"), Localization.format("{0} by {1} pixels", image.width, image.height)))
                details.append((Localization.t("Image size"), ByteCountFormatter.string(fromByteCount: Int64(image.data.count), countStyle: .file)))
            }
        }
        addDetail(&details, "Entry ID", entry.Id)
        return details
    }

    private func addDetail(_ details: inout [(String, String)], _ name: String, _ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            details.append((name, trimmed))
        }
    }

    private func countLinks(in text: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"https?://[^\s<>'"]+"#, options: [.caseInsensitive]) else {
            return 0
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.numberOfMatches(in: text, options: [], range: range)
    }

    private func showReadOnlyText(title: String, accessibilityLabel: String, text: String, details: [(String, String)] = [], richText: RichTextPayload? = nil, copySelection: ((String) -> Bool)? = nil) {
        let controller = ReadOnlyTextPanelController(
            title: title,
            accessibilityLabel: accessibilityLabel,
            text: text,
            details: details,
            richText: richText,
            copySelection: copySelection
        )
        controller.runModal(relativeTo: window)
    }

    private func setQuickCopyTarget() {
        guard mode != .files, let entry = selectedEntry() else {
            NSSound.beep()
            return
        }
        showEntryProperties(entry: entry, quickCopyOnly: true)
    }

    func showQuickClip() {
        showEntryProperties(entry: ClipEntry(), quickCopyOnly: false, isNew: true)
    }

    private func runEntryEditor(_ alert: NSAlert) -> NSApplication.ModalResponse {
        entryEditor = alert
        defer { entryEditor = nil }
        return DialogSaveShortcut.runModal(alert, acceptsCommandReturn: true)
    }

    private func showEntryProperties(entry: ClipEntry, quickCopyOnly: Bool, isNew: Bool = false) {
        if restoreEntryEditor() { return }
        let hasEmbeddedImage = !isNew && EmbeddedImageHTML.imageInfo(from: entry.RichText) != nil
        let alert = NSAlert()
        alert.messageText = isNew ? Localization.t("Quick Clip") : (quickCopyOnly ? Localization.t("Set Quick Paste Target") : Localization.t("Clipboard Entry Properties"))
        alert.informativeText = isNew
            ? "Enter text to save directly to Paxclip history without changing the Mac clipboard."
            : quickCopyOnly
            ? "Choose whether this entry is pasted by the global Quick Paste hotkey, and set the hotkey if needed."
            : "Edit the entry and choose whether it is pasted by the global Quick Paste hotkey."
        alert.addButton(withTitle: Localization.t("Save"))
        alert.addButton(withTitle: Localization.t("Cancel"))

        let nameField = NSTextField(string: entry.Name)
        nameField.placeholderString = Localization.t("Name")
        nameField.setAccessibilityLabel(Localization.t("Entry name"))
        let groupField = NSTextField(string: entry.Group)
        groupField.placeholderString = Localization.t("Group")
        groupField.setAccessibilityLabel(Localization.t("Entry group"))
        let textView = DialogTabTextView(frame: NSRect(x: 0, y: 0, width: 520, height: 180))
        textView.string = entry.Text
        textView.isRichText = false
        textView.isEditable = !hasEmbeddedImage
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.setAccessibilityLabel(hasEmbeddedImage ? "Image content" : "Clipboard text")
        if hasEmbeddedImage {
            textView.setContextHelp(Localization.t("This image content cannot be edited. Use the Name field to rename how the image appears."))
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 180))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        let quickCopyCheckbox = NSButton(checkboxWithTitle: Localization.t("Use this entry for Quick Paste"), target: nil, action: nil)
        let pinnedCheckbox = NSButton(checkboxWithTitle: Localization.t("Pinned"), target: nil, action: nil)
        pinnedCheckbox.state = entry.Pinned ? .on : .off
        pinnedCheckbox.setAccessibilityLabel(Localization.t("Pinned"))
        let templateCheckbox = NSButton(checkboxWithTitle: Localization.t("Template entry"), target: nil, action: nil)
        templateCheckbox.state = entry.IsTemplate ? .on : .off
        templateCheckbox.setAccessibilityLabel(Localization.t("Template entry"))
        templateCheckbox.isEnabled = !hasEmbeddedImage
        if hasEmbeddedImage {
            templateCheckbox.setContextHelp(Localization.t("Image content cannot be used as a template."))
        }
        let existingHotkey = quickCopyHotkeys[entry.Id]
        let existingMode = QuickPasteMode.normalize(quickPasteModes[entry.Id])
        quickCopyCheckbox.state = quickCopyOnly || existingHotkey != nil ? .on : .off
        quickCopyCheckbox.setAccessibilityLabel(Localization.t("Use this entry for Quick Paste"))
        let hotkeyField = HotkeyCaptureField()
        hotkeyField.descriptor = existingHotkey
        hotkeyField.setAccessibilityLabel(Localization.t("Quick Paste hotkey"))
        let hotkeyLabel = NSTextField(labelWithString: Localization.t("Quick Paste hotkey"))
        let hotkeyRow = NSStackView(views: [hotkeyLabel, hotkeyField])
        hotkeyRow.orientation = .horizontal
        hotkeyRow.spacing = 8
        hotkeyField.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let modeLabel = NSTextField(labelWithString: Localization.t("Quick Paste mode"))
        let pasteRestoreButton = NSButton(radioButtonWithTitle: Localization.t("Paste and restore previous clipboard"), target: nil, action: nil)
        let pasteKeepButton = NSButton(radioButtonWithTitle: Localization.t("Paste and keep target on clipboard"), target: nil, action: nil)
        let copyOnlyButton = NSButton(radioButtonWithTitle: Localization.t("Copy to clipboard only"), target: nil, action: nil)
        let modeRadioGroup = QuickPasteModeRadioGroup(
            pasteRestoreButton: pasteRestoreButton,
            pasteKeepButton: pasteKeepButton,
            copyOnlyButton: copyOnlyButton,
            selectedMode: existingMode
        )
        let modeStack = NSStackView(views: [modeLabel, pasteRestoreButton, pasteKeepButton, copyOnlyButton])
        modeStack.orientation = .vertical
        modeStack.spacing = 4
        modeStack.setAccessibilityLabel(Localization.t("Quick Paste mode"))
        let previewTemplateButton = TemplatePreviewButton(title: "Preview template", target: nil, action: nil)
        previewTemplateButton.setAccessibilityLabel(Localization.t("Preview template"))
        previewTemplateButton.target = self
        previewTemplateButton.action = #selector(entryPropertiesPreviewTemplate(_:))
        previewTemplateButton.templateTextView = textView
        let insertPresetButton = TemplateInsertButton(title: Localization.t("Insert sample..."), target: nil, action: nil)
        insertPresetButton.setAccessibilityLabel(Localization.t("Insert sample template"))
        insertPresetButton.setContextHelp(Localization.t("Opens a menu of sample templates. The chosen sample is inserted at the cursor in the clipboard text field."))
        insertPresetButton.target = self
        insertPresetButton.action = #selector(entryPropertiesInsertTemplateItem(_:))
        insertPresetButton.templateTextView = textView
        insertPresetButton.templateCheckbox = templateCheckbox
        insertPresetButton.templateItems = TemplateResolver.presets
        let insertVariableButton = TemplateInsertButton(title: Localization.t("Insert field..."), target: nil, action: nil)
        insertVariableButton.setAccessibilityLabel(Localization.t("Insert template field"))
        insertVariableButton.setContextHelp(Localization.t("Opens a menu of template fields. The chosen field is inserted at the cursor in the clipboard text field."))
        insertVariableButton.target = self
        insertVariableButton.action = #selector(entryPropertiesInsertTemplateItem(_:))
        insertVariableButton.templateTextView = textView
        insertVariableButton.templateCheckbox = templateCheckbox
        insertVariableButton.templateItems = TemplateResolver.variables
        let templateVariablesButton = NSButton(title: Localization.t("Template variables"), target: nil, action: nil)
        templateVariablesButton.setAccessibilityLabel(Localization.t("Template variables"))
        templateVariablesButton.target = self
        templateVariablesButton.action = #selector(entryPropertiesTemplateVariables(_:))
        let templateButtonRow = NSStackView(views: [insertPresetButton, insertVariableButton, previewTemplateButton, templateVariablesButton])
        templateButtonRow.orientation = .horizontal
        templateButtonRow.spacing = 8
        for case let control as NSControl in templateButtonRow.arrangedSubviews {
            control.isEnabled = !hasEmbeddedImage
        }

        let imageEditExplanation = NSTextField(labelWithString: Localization.t("Image content cannot be edited. Use Name to rename how this image appears."))
        imageEditExplanation.maximumNumberOfLines = 0
        imageEditExplanation.setAccessibilityLabel(Localization.t("Image content cannot be edited. Use Name to rename how this image appears."))

        let views = isNew
            ? [nameField, groupField, scroll, pinnedCheckbox, templateCheckbox, templateButtonRow]
            : quickCopyOnly
            ? [quickCopyCheckbox, hotkeyRow, modeStack]
            : hasEmbeddedImage
            ? [nameField, groupField, imageEditExplanation, scroll, templateCheckbox, templateButtonRow, quickCopyCheckbox, hotkeyRow, modeStack]
            : [nameField, groupField, scroll, templateCheckbox, templateButtonRow, quickCopyCheckbox, hotkeyRow, modeStack]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 520, height: quickCopyOnly ? 162 : (hasEmbeddedImage ? 472 : 438))
        alert.accessoryView = stack
        if isNew { alert.window.initialFirstResponder = textView }

        guard runEntryEditor(alert) == .alertFirstButtonReturn else { return }
        if isNew {
            guard !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showPropertyError("Quick Clip was not saved because it contains no text.")
                return
            }
            historyDelegate?.historyWindow(self, didCreateQuickClipWithName: nameField.stringValue, group: groupField.stringValue, text: textView.string, isPinned: pinnedCheckbox.state == .on, isTemplate: templateCheckbox.state == .on)
            return
        }
        let selectedMode = modeRadioGroup.selectedMode
        let capturedHotkey = hotkeyField.descriptor ?? HotkeyDescriptor.parse(hotkeyField.stringValue)
        let requestedQuickCopy = quickCopyCheckbox.state == .on
        let useQuickCopy = requestedQuickCopy && capturedHotkey != nil
        if requestedQuickCopy && capturedHotkey == nil && !hotkeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showPropertyError("Quick Paste needs a valid hotkey.")
            return
        }
        if useQuickCopy {
            guard let capturedHotkey, capturedHotkey.isValid else {
                showPropertyError("Quick Paste needs a valid hotkey.")
                return
            }
            if capturedHotkey == showHistoryHotkey || capturedHotkey == toggleMonitoringHotkey || capturedHotkey == saveCurrentClipboardHotkey || capturedHotkey == quickClipHotkey {
                showPropertyError("Quick Paste must use a different hotkey from Show History, Toggle Monitoring, Save Current Clipboard, and Quick Clip.")
                return
            }
            if quickCopyHotkeys.contains(where: { $0.key != entry.Id && $0.value == capturedHotkey }) {
                showPropertyError(Localization.format("Another Quick Paste entry already uses {0}.", "\(capturedHotkey)"))
                return
            }
            if capturedHotkey.usesSingleModifier && !confirmSingleModifierQuickPasteHotkey() {
                return
            }
        }
        if quickCopyOnly {
            historyDelegate?.historyWindow(self, didUpdateProperties: entry, name: entry.Name, group: entry.Group, text: entry.Text, isTemplate: entry.IsTemplate, useQuickCopy: useQuickCopy, quickCopyHotkey: capturedHotkey, quickPasteMode: selectedMode)
            return
        }
        historyDelegate?.historyWindow(self, didUpdateProperties: entry, name: nameField.stringValue, group: groupField.stringValue, text: textView.string, isTemplate: templateCheckbox.state == .on, useQuickCopy: useQuickCopy, quickCopyHotkey: capturedHotkey, quickPasteMode: selectedMode)
    }

    @objc private func entryPropertiesPreviewTemplate(_ sender: TemplatePreviewButton) {
        guard let textView = sender.templateTextView else {
            NSSound.beep()
            return
        }
        showReadOnlyText(title: Localization.t("Template Preview"), accessibilityLabel: Localization.t("Template preview"), text: TemplateResolver.resolve(textView.string))
    }

    @objc private func entryPropertiesInsertTemplateItem(_ sender: TemplateInsertButton) {
        guard let textView = sender.templateTextView else {
            NSSound.beep()
            return
        }
        guard let selected = chooseTemplateItem(sender.templateItems, title: sender.title) else {
            textView.window?.makeFirstResponder(textView)
            return
        }
        textView.insertText(selected.text, replacementRange: textView.selectedRange())
        sender.templateCheckbox?.state = .on
        textView.window?.makeFirstResponder(textView)
    }

    private func chooseTemplateItem(_ items: [TemplateResolver.TemplateItem], title: String) -> TemplateResolver.TemplateItem? {
        guard let first = items.first else {
            NSSound.beep()
            return nil
        }

        let alert = NSAlert()
        alert.messageText = title.replacingOccurrences(of: "...", with: "")
        alert.informativeText = Localization.t("Choose the template text to insert.")
        alert.addButton(withTitle: Localization.t("Insert"))
        alert.addButton(withTitle: Localization.t("Cancel"))

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 420, height: 26), pullsDown: false)
        for item in items {
            popup.addItem(withTitle: item.name)
            popup.lastItem?.representedObject = item.text
        }
        popup.selectItem(at: 0)
        popup.setAccessibilityLabel(title.replacingOccurrences(of: "...", with: ""))
        alert.accessoryView = popup

        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let index = popup.indexOfSelectedItem
        guard items.indices.contains(index) else { return first }
        return items[index]
    }

    @objc private func entryPropertiesTemplateVariables(_ sender: NSButton) {
        showReadOnlyText(title: Localization.t("Template Variables"), accessibilityLabel: Localization.t("Template variables"), text: TemplateResolver.variableReferenceText)
    }

    private func confirmSingleModifierQuickPasteHotkey() -> Bool {
        let alert = NSAlert()
        alert.messageText = Localization.t("Keep single-modifier Quick Paste hotkey?")
        alert.informativeText = Localization.t("This Quick Paste hotkey uses only one modifier. Paxclip allows this for compatibility, but it is more likely to conflict with other apps or keyboard layouts.")
        alert.addButton(withTitle: Localization.t("Keep"))
        alert.addButton(withTitle: Localization.t("Go Back"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func showPropertyError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = Localization.t("Could Not Save Entry Properties")
        // Callers pass English literals (or already localized text, which falls through).
        alert.informativeText = Localization.t(message)
        alert.runModal()
    }

    private func copySelectedEntries() {
        switch mode {
        case .text, .links, .richText:
            let entries = selectedEntries()
            guard !entries.isEmpty else { return }
            historyDelegate?.historyWindow(self, didCopy: entries)
        case .files:
            let events = selectedFileEvents()
            guard !events.isEmpty else { return }
            historyDelegate?.historyWindow(self, didCopyFilePaths: events)
        }
    }

    private func copySelectedNameAndContent() {
        guard mode != .files else {
            goToSelectedFileEvent()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else { return }
        historyDelegate?.historyWindow(self, didCopyNameAndContent: entries)
    }

    private func moveSelectedItems(direction: Int) {
        switch mode {
        case .text, .links, .richText:
            let entries = selectedEntries()
            guard !entries.isEmpty else {
                NSSound.beep()
                return
            }
            guard let pinned = entries.first?.Pinned,
                  !entries.contains(where: { $0.Pinned != pinned }) else {
                NSSound.beep()
                return
            }
            preferredRowAfterReload = tableView.selectedRowIndexes.min()
            historyDelegate?.historyWindow(self, didMove: entries, direction: direction)
        case .files:
            let events = selectedFileEvents()
            guard !events.isEmpty else {
                NSSound.beep()
                return
            }
            guard let pinned = events.first?.Pinned,
                  !events.contains(where: { $0.Pinned != pinned }) else {
                NSSound.beep()
                return
            }
            preferredRowAfterReload = tableView.selectedRowIndexes.min()
            historyDelegate?.historyWindow(self, didMoveFileEvents: events, direction: direction)
        }
    }

    func visibleEntryIDsForMove(pinned: Bool) -> [String] {
        filteredEntries.filter { $0.Pinned == pinned }.map(\.Id)
    }

    private func cutSelectedEntries() {
        guard mode != .files else {
            copySelectedEntries()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else { return }
        guard confirmDeletion(count: entries.count, itemName: "clipboard entry") else { return }
        preferredRowAfterReload = tableView.selectedRowIndexes.min()
        historyDelegate?.historyWindow(self, didCut: entries)
    }

    private func pushSelectedToOtherMachines() {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        preferredRowAfterReload = tableView.selectedRowIndexes.min()
        historyDelegate?.historyWindow(self, didPushToOtherMachines: entries)
    }

    private func groupSelectedEntries() {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else { return }
        let groups = existingGroups()
        let activeGroup = isDeviceFilterActive || isReservedGroupFilter(groupFilter) ? "" : groupFilter
        let selectedGroups = Set(entries.map {
            $0.Group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        let selectedGroup = entries[0].Group.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalSelectedGroup = groups.first {
            $0.caseInsensitiveCompare(selectedGroup) == .orderedSame
        } ?? selectedGroup
        let initial = !activeGroup.isEmpty ? activeGroup : (selectedGroups.count == 1 ? canonicalSelectedGroup : "")
        let alert = NSAlert()
        alert.messageText = Localization.t("Group Clipboard Entries")
        alert.informativeText = Localization.t("Enter a group name, or leave it blank to remove the selected entries from a group.")
        alert.addButton(withTitle: Localization.t("Save"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        let groupBox = NSComboBox()
        groupBox.stringValue = initial
        groupBox.placeholderString = Localization.t("Group")
        groupBox.setAccessibilityLabel(Localization.t("Entry group"))
        groupBox.addItem(withObjectValue: "(No group)")
        for group in groups {
            groupBox.addItem(withObjectValue: group)
        }
        let stack = NSStackView(views: [groupBox])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 360, height: 28)
        alert.accessoryView = stack
        guard DialogSaveShortcut.runModal(alert, acceptsCommandReturn: false) == .alertFirstButtonReturn else { return }
        let value = groupBox.stringValue == "(No group)" ? "" : groupBox.stringValue
        historyDelegate?.historyWindow(self, didSetGroup: value, for: entries)
    }

    private func groupSelectedEntriesToCurrentFilter() {
        guard mode != .files, !isDeviceFilterActive, !isReservedGroupFilter(groupFilter) else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindow(self, didSetGroup: groupFilter, for: entries)
        updateSelectedGroupStatus()
    }

    private func pasteAfterSelectedEntry() {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindowDidRequestPaste(self, after: selectedEntry())
    }

    private func requestImport() {
        historyDelegate?.historyWindowDidRequestImport(self)
    }

    private func requestExport() {
        historyDelegate?.historyWindowDidRequestExport(self)
    }

    private func cleanSelectedEntriesForTracking() {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindow(self, didCleanURLTracking: entries)
    }

    private func cleanSelectedEntriesForSharing() {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindow(self, didCleanLinksForSharing: entries)
    }

    private func normalizeSelectedLineEndings(_ style: LineEndingStyle) {
        guard mode != .files else {
            NSSound.beep()
            return
        }
        let entries = selectedEntries()
        guard !entries.isEmpty else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindow(self, didNormalizeLineEndings: entries, style: style)
    }

    private func goToSelectedFileEvent() {
        guard mode == .files, let event = selectedFileEvent() else {
            NSSound.beep()
            return
        }
        historyDelegate?.historyWindow(self, didRequestGoToFileEvent: event)
    }

    private func jumpToFirstNormalEntry() {
        guard let index = rows.firstIndex(where: {
            if case .entry(let entry) = $0 { return !entry.Pinned }
            if case .fileEvent(let event) = $0 { return !event.Pinned }
            return false
        }) else { return }
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
    }

    private func focusSearch() {
        window?.makeFirstResponder(searchField)
    }

    private func selectSearchResult(direction: Int) {
        guard !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            focusSearch()
            return
        }
        guard !rows.isEmpty else {
            NSSound.beep()
            return
        }
        let current = tableView.selectedRow >= 0 ? tableView.selectedRow : (direction > 0 ? -1 : rows.count)
        var index = current
        for _ in 0..<rows.count {
            index += direction > 0 ? 1 : -1
            if index >= rows.count { index = 0 }
            if index < 0 { index = rows.count - 1 }
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            tableView.scrollRowToVisible(index)
            tableView.window?.makeFirstResponder(tableView)
            return
        }
    }

    private func selectBoundaryRow(first: Bool) {
        guard !rows.isEmpty else {
            NSSound.beep()
            return
        }
        let index = first ? 0 : rows.count - 1
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        tableView.window?.makeFirstResponder(tableView)
    }

    private func selectPage(direction: Int) {
        guard !rows.isEmpty else {
            NSSound.beep()
            return
        }
        let rowHeight = max(tableView.rowHeight, 1)
        let visibleRows = max(1, Int(scrollView.contentView.bounds.height / rowHeight) - 1)
        let current = tableView.selectedRow >= 0 ? tableView.selectedRow : (direction > 0 ? 0 : rows.count - 1)
        let target = max(0, min(rows.count - 1, current + (direction > 0 ? visibleRows : -visibleRows)))
        tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
        tableView.scrollRowToVisible(target)
        tableView.window?.makeFirstResponder(tableView)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("entryCell")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = id
        let textField = cell.textField ?? NSTextField(labelWithString: "")
        textField.lineBreakMode = .byTruncatingTail
        textField.maximumNumberOfLines = 2
        textField.translatesAutoresizingMaskIntoConstraints = false
        if textField.superview == nil {
            cell.addSubview(textField)
            cell.textField = textField
            NSLayoutConstraint.activate([
                textField.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                textField.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                textField.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        switch rows[row] {
        case .separator(let title):
            textField.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            textField.textColor = .secondaryLabelColor
            textField.stringValue = title
            cell.setAccessibilityLabel(title)
        case .entry(let entry):
            textField.font = .systemFont(ofSize: NSFont.systemFontSize)
            textField.textColor = .labelColor
            var baseLabel = displayText(for: entry)
            let quickPaste = quickPasteLabel(for: entry)
            if !quickPaste.isEmpty {
                baseLabel = Localization.format("{0}: {1}", quickPaste, baseLabel)
            }
            let label = pinnedShortcutNumber(for: entry).map { Localization.format("{0}. {1}", $0, baseLabel) } ?? baseLabel
            let metadata = metadataText(for: entry)
            textField.stringValue = metadata.isEmpty ? label : "\(label)\n\(metadata)"
            cell.setAccessibilityLabel(textField.stringValue.replacingOccurrences(of: "\n", with: ", "))
        case .fileEvent(let event):
            textField.font = .systemFont(ofSize: NSFont.systemFontSize)
            textField.textColor = .labelColor
            let baseLabel = fileEventLabel(event)
            let label = pinnedShortcutNumber(for: event).map { Localization.format("{0}. {1}", $0, baseLabel) } ?? baseLabel
            let metadata = fileEventMetadata(event)
            textField.stringValue = metadata.isEmpty ? label : "\(label)\n\(metadata)"
            cell.setAccessibilityLabel(textField.stringValue.replacingOccurrences(of: "\n", with: ", "))
        }
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .separator = rows[row] { return 28 }
        return 56
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        return true
    }

    private func firstSelectableRow(startingAt start: Int) -> Int? {
        guard !rows.isEmpty else { return nil }
        for index in start..<rows.count {
            return index
        }
        for index in stride(from: start, through: 0, by: -1) {
            return index
        }
        return nil
    }

    private func pinnedShortcutNumber(for entry: ClipEntry) -> String? {
        guard entry.Pinned,
              let index = filteredEntries.filter(\.Pinned).firstIndex(where: { $0.Id == entry.Id }),
              index < 10 else {
            return nil
        }
        return index == 9 ? "0" : "\(index + 1)"
    }

    private func pinnedShortcutNumber(for event: FileClipboardEvent) -> String? {
        guard event.Pinned,
              let index = filteredFileEvents.filter(\.Pinned).firstIndex(where: { $0.Id == event.Id }),
              index < 10 else {
            return nil
        }
        return index == 9 ? "0" : "\(index + 1)"
    }

    private func groupFilterItems() -> [String] {
        reservedGroupFilterItems() + numberedGroupFilterItems()
    }

    private func reservedGroupFilterItems() -> [String] {
        ["All", "Pinned", "Named", "Ungrouped"]
    }

    private func numberedGroupFilterItems() -> [String] {
        existingGroups()
    }

    private func groupShortcutLabel(index: Int) -> String? {
        guard index >= 0 && index < 10 else { return nil }
        return "Option+\(index == 9 ? "0" : "\(index + 1)")"
    }

    private func isReservedGroupFilter(_ group: String) -> Bool {
        reservedGroupFilterItems().contains { $0.caseInsensitiveCompare(group) == .orderedSame }
    }

    private func updateSelectedGroupStatus() {
        guard mode != .files else { return }
        let entries = selectedEntries()
        let label: String
        if entries.isEmpty {
            label = "Selected group: None"
        } else {
            let groups = Set(entries.map {
                $0.Group.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            })
            if groups.count == 1 {
                let storedGroup = entries[0].Group.trimmingCharacters(in: .whitespacesAndNewlines)
                let group = existingGroups().first {
                    $0.caseInsensitiveCompare(storedGroup) == .orderedSame
                } ?? storedGroup
                label = group.isEmpty ? Localization.t("Selected group: Ungrouped") : Localization.format("Selected group: {0}", group)
            } else {
                label = Localization.t("Selected group: Mixed")
            }
        }
        selectedGroupLabel.stringValue = label
        selectedGroupLabel.setAccessibilityValue(label)
    }

    private func existingGroups() -> [String] {
        let reserved = Set(["all", "pinned", "named", "ungrouped"])
        return canonicalLabels { $0.Group }
            .filter { !reserved.contains($0.lowercased()) }
    }

    private var isDeviceFilterActive: Bool {
        historyFilterType.caseInsensitiveCompare("Device") == .orderedSame
    }

    private func existingDevices() -> [String] {
        canonicalLabels { $0.SourceMachine }
    }

    private func canonicalLabels(_ selector: (ClipEntry) -> String) -> [String] {
        let candidates = allEntries.compactMap { entry -> (String, ClipEntry)? in
            let label = selector(entry).trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? nil : (label, entry)
        }
        let clusters = Dictionary(grouping: candidates) { $0.0.lowercased() }
        return clusters.values.compactMap { cluster in
            Dictionary(grouping: cluster) { $0.0 }.values
                .map { spelling in
                    (
                        label: spelling[0].0,
                        count: spelling.count,
                        latest: spelling.map { max($0.1.ModifiedUnixMs, $0.1.LastUsedUnixMs, $0.1.CreatedUnixMs) }.max() ?? 0
                    )
                }
                .sorted {
                    if $0.count != $1.count { return $0.count > $1.count }
                    if $0.latest != $1.latest { return $0.latest > $1.latest }
                    return $0.label < $1.label
                }
                .first?.label
        }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private func addDeviceFilterSection(to menu: NSMenu) {
        let devices = existingDevices()
        guard !devices.isEmpty else { return }
        menu.addItem(.separator())
        let heading = NSMenuItem(title: Localization.t("Devices"), action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        for device in devices {
            let item = addMenuItem(device, action: #selector(menuDeviceFilterChanged(_:)), to: menu)
            item.representedObject = device
            item.state = isDeviceFilterActive && device.caseInsensitiveCompare(deviceFilter) == .orderedSame ? .on : .off
        }
    }

    private func metadataText(for entry: ClipEntry) -> String {
        var parts: [String] = []
        if !entry.Group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Group: \(entry.Group)")
        }
        if !entry.SourceMachine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Device: \(entry.SourceMachine)")
        }
        if entry.LastUsedUnixMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(entry.LastUsedUnixMs) / 1000.0)
            parts.append("Last used: \(dateFormatter.string(from: date))")
        }
        if entry.Pinned {
            parts.append("Pinned: Yes")
        }
        if entry.IsTemplate {
            parts.append("Template: Yes")
        }
        return parts.joined(separator: " - ")
    }

    private func quickPasteLabel(for entry: ClipEntry) -> String {
        guard let hotkey = quickCopyHotkeys[entry.Id] else { return "" }
        return Localization.format("Quick Paste {0}, {1}", hotkey.description, QuickPasteMode.normalize(quickPasteModes[entry.Id]).displayText)
    }

    private func quickPasteTargets() -> [(entry: ClipEntry, hotkey: HotkeyDescriptor, mode: QuickPasteMode)] {
        quickCopyHotkeys.compactMap { id, hotkey in
            guard let entry = allEntries.first(where: { $0.Id == id }) else { return nil }
            return (entry, hotkey, QuickPasteMode.normalize(quickPasteModes[id]))
        }
        .sorted {
            let hotkeyOrder = $0.hotkey.description.localizedCaseInsensitiveCompare($1.hotkey.description)
            if hotkeyOrder != .orderedSame { return hotkeyOrder == .orderedAscending }
            return displayText(for: $0.entry).localizedCaseInsensitiveCompare(displayText(for: $1.entry)) == .orderedAscending
        }
    }

    private func quickPasteTargetMenuTitle(entry: ClipEntry, hotkey: HotkeyDescriptor, mode: QuickPasteMode) -> String {
        var text = displayText(for: entry)
        if text.count > 60 {
            text = String(text.prefix(57)) + "..."
        }
        return Localization.format("{0}, {1}: {2}", hotkey.description, mode.displayText, text)
    }

    private func focusEntry(id: String) {
        if let entry = allEntries.first(where: { $0.Id == id }),
           linksHistoryEnabled,
           LinkClassifier.isLinkOnlyText(entry.Text) {
            setMode(.links, notify: true)
        } else {
            setMode(.text, notify: true)
        }
        if !rows.contains(where: {
            if case .entry(let entry) = $0 { return entry.Id == id }
            return false
        }), isDeviceFilterActive || groupFilter.caseInsensitiveCompare("All") != .orderedSame {
            setGroupFilter("All")
        }
        applyFilter(preferredSelectedID: id)
        focusHistoryTable()
    }

    private func displayText(for entry: ClipEntry) -> String {
        if let image = EmbeddedImageHTML.imageInfo(from: entry.RichText) {
            let name = entry.Name.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Image: \(image.filename)" : name
        }
        if LinkClassifier.isLinkOnlyText(entry.Text),
           let presentation = LinkPresentation.make(urlText: entry.Text, assignedName: entry.Name) {
            return presentation.rowText
        }
        return entry.Name.isEmpty ? entry.Text : Localization.format("{0}: {1}", entry.Name, entry.Text)
    }

    private func fileEventLabel(_ event: FileClipboardEvent) -> String {
        let primary = event.Files.first.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "File event"
        let count = event.Files.count
        let suffix = count == 1 ? "1 item" : "\(count) items"
        return "\(primary), \(event.Operation.isEmpty ? "Copy" : event.Operation), \(suffix)"
    }

    private func fileEventMetadata(_ event: FileClipboardEvent) -> String {
        var parts: [String] = []
        if !event.Source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Source: \(event.Source)")
        }
        if !event.SourceMachine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("Device: \(event.SourceMachine)")
        }
        if event.CapturedUnixMs > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(event.CapturedUnixMs) / 1000.0)
            parts.append("Captured: \(dateFormatter.string(from: date))")
        }
        if event.Pinned {
            parts.append("Pinned: Yes")
        }
        return parts.joined(separator: " - ")
    }
}
