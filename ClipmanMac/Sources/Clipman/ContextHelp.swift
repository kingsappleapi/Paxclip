import AppKit
import ObjectiveC

final class EntryDetailsTable: NSTableView {
    var propertyNames: [String] = []

    var selectedPropertyHelp: (name: String, instructions: String)? {
        guard propertyNames.indices.contains(selectedRow) else { return nil }
        let name = propertyNames[selectedRow]
        guard let instructions = Self.propertyHelp[name] else { return nil }
        return (Localization.t(name), Localization.t(instructions))
    }

    private static let propertyHelp: [String: String] = [
        "Name": Localization.t("The label assigned to this clip. Change it in Entry Properties."),
        "Group": Localization.t("The group assigned to this clip. Use the group filter to find clips in that group."),
        "Device": Localization.t("The device that recorded or created this clip."),
        "Pinned": Localization.t("A pinned clip is protected from ordinary history limits and bulk clearing."),
        "Template": Localization.t("A template expands supported fields, such as the current date, when you copy the full clip from History."),
        "Added": Localization.t("When this clip was first saved to History."),
        "Last used": Localization.t("When Paxclip last recorded this clip as used. This can differ from when it was added."),
        "Manual order": Localization.t("The stored position used when History is sorted in Manual order."),
        "Text length": Localization.t("The length of this clip's stored plain text, including spaces and line breaks."),
        "Links": Localization.t("The number of web addresses found in the stored text. The Links list lets you copy or open individual addresses."),
        "Formatting": Localization.t("The rich-text formats stored with this clip."),
        "Image filename": Localization.t("The name stored with the embedded image. It does not identify a file that must still exist on disk."),
        "Image type": Localization.t("The format in which the embedded image is stored, such as PNG or JPEG."),
        "Image dimensions": Localization.t("The width and height of the embedded image, in pixels."),
        "Image size": Localization.t("The amount of stored image data, in bytes or a larger unit."),
        "Entry ID": "A unique identifier Paxclip uses to recognize this entry independently of its name and text."
    ]
}

struct FocusedHelpContent {
    let title: String
    let instructions: String
    let restoreView: NSView?

    @MainActor static func accessibilityFocus() -> NSObject? {
        NSApp.accessibilityFocusedUIElement as? NSObject
    }

    @MainActor static func capture(in window: NSWindow?) -> FocusedHelpContent {
        let responder = window?.firstResponder
        var view = responder as? NSView
        if let editor = view as? NSTextView, editor.isFieldEditor, let root = window?.contentView {
            func editingField(_ candidate: NSView) -> NSTextField? {
                if let field = candidate as? NSTextField, field.currentEditor() === responder { return field }
                for child in candidate.subviews { if let found = editingField(child) { return found } }
                return nil
            }
            view = editingField(root)
        }
        if let details = view as? EntryDetailsTable, let help = details.selectedPropertyHelp {
            return FocusedHelpContent(title: help.name, instructions: help.instructions, restoreView: details)
        }
        var focused = window === NSApp.keyWindow ? accessibilityFocus() : nil
        if view is NSTableView { focused = view }
        func metadata(_ object: NSObject?, _ selector: String) -> String? {
            guard let object, object.responds(to: NSSelectorFromString(selector)),
                  let value = object.perform(NSSelectorFromString(selector))?.takeUnretainedValue() as? String,
                  !value.isEmpty else { return nil }
            return value
        }
        // Descriptions only: field values can contain credentials or private text.
        let focusedTitle = metadata(focused, "accessibilityLabel")
        let focusedHint = (focused as? NSView)?.contextHelpText ?? metadata(focused, "accessibilityHelp")
        let hint = focusedTitle == nil ? focusedHint ?? view?.contextHelpText ?? view?.accessibilityHelp() : focusedHint
        let rawTitle = focusedTitle ?? view?.accessibilityLabel()
            ?? (view as? NSButton)?.title ?? Localization.t("Current window")
        let title = Localization.t(rawTitle)
        return FocusedHelpContent(title: title,
            instructions: ContextHelp.description(title: title, hint: hint),
            restoreView: view)
    }
}

final class HelpPanel: NSPanel {
    var finish: (() -> Void)?
    var manualButton: NSButton?
    var closeButton: NSButton?
    override func sendEvent(_ event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.type == .keyDown {
            if event.keyCode == 53 && modifiers.isEmpty || event.keyCode == 13 && modifiers == .command {
                finish?(); return
            }
            if event.keyCode == 48 && (modifiers.isEmpty || modifiers == .shift) {
                if modifiers == .shift { selectPreviousKeyView(nil) } else { selectNextKeyView(nil) }
                return
            }
        }
        super.sendEvent(event)
    }
    override func cancelOperation(_ sender: Any?) { finish?() }
    override func performClose(_ sender: Any?) { finish?() }
}

@MainActor final class ContextHelp: NSObject {
    static func description(title: String, hint: String?) -> String {
        if let hint, !hint.isEmpty { return hint }
        // The visible title may have been translated. Recover the English key that the
        // help dictionary is keyed by, falling back to the raw title for unmatched controls.
        let helpKey = Localization.englishKey(for: title) ?? title
        if let text = instructions[helpKey.lowercased()] { return Localization.t(text) }
        return Localization.t("Use the focused control to work with this window. Tab moves forward; Shift+Tab moves backward. Open Manual describes the complete workflow.")
    }
    private static let instructions: [String: String] = [
        "history status": Localization.t("Shows the entry count and storage connection state. Temporary action messages return to this useful summary automatically."),
        "selected entry group": Localization.t("The group assigned to the selected entry. Set Group changes its group; the filter only changes what is visible."),
        "paxclip diagnostics report": Localization.t("Read-only diagnostic details for troubleshooting. You can select and copy the report; review it before sharing."),
        "clipman diagnostics report": Localization.t("Read-only diagnostic details for troubleshooting. You can select and copy the report; review it before sharing."),
        "current history password": Localization.t("Unlock the live history before exporting it. This check does not change the password or its remembered state."),
        "import file history password": Localization.t("Password used to encrypt the file being imported. This may differ from your current history password."),
        "export password choice": Localization.t("Choose current encryption, a separate export password, or an unencrypted export. This affects only the exported file, not live history."),
        "new export password": Localization.t("Encrypt this export with a separate password. Keep it safely; it is required to import the file elsewhere."),
        "confirm new export password": Localization.t("Retype the export password to catch mistakes before writing the file."),
        "continue": Localization.t("Accept the reviewed choice and continue. Validation may ask you to correct missing or inconsistent information."),
        "unlock": Localization.t("Unlock the encrypted database with the entered password. This does not change the password."),
        "choose...": Localization.t("Select the dedicated folder that will contain Paxclip's settings and history, or a local or LAN-mounted shared folder for multi-device history sync."),
        "monitoring enabled": Localization.t("Automatically record new clipboard items while Paxclip runs. Turning this off leaves saved history available; explicit capture commands remain separate."),
        "run paxclip at login": Localization.t("Start the menu-extra clipboard manager when you sign into this Mac. History stays hidden until you request it."),
        "run clipman at login": Localization.t("Start the menu-extra clipboard manager when you sign into this Mac. History stays hidden until you request it."),
        "confirm before deleting entries": Localization.t("Ask before removing history entries. Removing a file-history event never deletes the original file."),
        "entry group": Localization.t("Organize this clip under a group. Names differing only by case are treated as the same group."),
        "pinned": Localization.t("Protect this entry from normal history limits and bulk clearing. Unpin it to let those rules apply again."),
        "template entry": Localization.t("Resolve supported template fields when this text is copied. Preview the result before relying on it; images cannot be templates."),
        "use this entry for quick paste": Localization.t("Assign a global shortcut to this entry. The Quick Paste mode determines whether it copies, pastes, or restores the prior clipboard."),
        "preview template": Localization.t("View the result after template fields are resolved without changing the saved template."),
        "template variables": Localization.t("View the available template fields and what each expands to."),
        "paste and restore previous clipboard": Localization.t("Paste this entry into the previous application, then restore the clipboard contents that were there before."),
        "paste and keep target on clipboard": Localization.t("Paste this entry into the previous application and leave it on the clipboard."),
        "copy to clipboard only": Localization.t("Copy this entry without sending a paste command to another application."),
        "secret name": Localization.t("Visible label for this device-local secret. Its private value is not shown in the secrets list."),
        "secret value": Localization.t("Private text kept in this device's encrypted secrets database, not shared clipboard history."),
        "confirm secret value": Localization.t("Retype the private value to catch mistakes before saving. Help never reads the value."),
        "quick paste": Localization.t("Paste the selected secret using its configured mode. Its value is not added to shared history."),
        "add": Localization.t("Create a new device-local secret with a name, private value and optional global shortcut."),
        "properties": Localization.t("Edit the selected secret's name, private value and shortcut."),
        "delete": Localization.t("Remove the selected secret after confirmation. This does not remove shared history."),
        "clip details": Localization.t("Read the selected clip's metadata. Arrow keys move between details; Tab moves to the clip content or Close."),
        "search history, command+f": Localization.t("Filter the visible history by text. Clear the search to show all entries in the current section and group or device filter."),
        "history sections": Localization.t("Choose a history section. Left and Right switch sections; Option+Left and Option+Right reorder the focused tab."),
        "set selected entries group, command+g": Localization.t("Assign a group to the selected clips. Names differing only by case are treated as the same group."),
        "preferences, command+,": Localization.t("Review this Mac's clipboard, storage, privacy and shortcut preferences. Save and Close applies pending changes."),
        "history password": Localization.t("Unlock the encrypted history. Use the same password on devices that share a folder."),
        "confirm password": Localization.t("Retype the new history password before saving. Leave both password fields blank to retain the current password."),
        "duplicate handling": Localization.t("Move to top reuses an existing entry; Ignore leaves it in place; Keep both retains separate copies."),
        "clipmerge window, milliseconds": Localization.t("Time allowed for a deliberate second copy that starts an append, from 200 to 2000 milliseconds. Shorter windows reduce accidental merging."),
        "clipmerge text separator": Localization.t("Choose what separates appended clipboard selections. This is independent of copying several selected history entries."),
        "selected-clips join": Localization.t("Choose what separates entries copied together from history. No separator joins them directly; this is independent of ClipMerge."),
        "multiple-entry separator": Localization.t("Choose what separates entries copied together from history. No separator joins them directly; this is independent of ClipMerge."),
        "maximum entries": Localization.t("Limit normal text history. Zero means no count limit. Pinned entries are retained."),
        "maximum entry age, days": Localization.t("Limit the age of normal text history. Zero means no age limit. Pinned entries are retained."),
        "ignored applications": Localization.t("One application name, bundle identifier or executable name per line. Automatic capture ignores these apps; deliberate imports remain separate."),
        "entry name": Localization.t("Give this clip a descriptive name without changing its text or image content."),
        "name": Localization.t("Give this clip a descriptive name without changing its text or image content."),
        "group": Localization.t("Organize the entry under a group. Group names differing only by case are treated as the same group."),
        "clipboard text": Localization.t("Edit the stored clip text. Return inserts a new line; Command+Enter or Command+S saves."),
        "quick paste mode": Localization.t("Choose whether the global shortcut pastes and restores the previous clipboard, pastes and keeps this clip, or only copies it."),
        "save and close": Localization.t("Save these preferences and close the window. Command+S also saves; closing without saving discards pending changes."),
        "save": Localization.t("Save this entry. Command+Enter or Command+S also saves; Return inserts a new line in its text."),
        "cancel": Localization.t("Close this dialog without accepting its pending changes."),
        "close": Localization.t("Close this window and return to the previous control."),
        "generate password": Localization.t("Generate a strong history password. Keep a safe copy and use it on the devices that should share history."),
        "use no password": Localization.t("Remove history encryption after confirmation."),
        "check for updates": Localization.t("Look for a newer Mac client. This does not alter clipboard history."),
        "save list position": Localization.t("Remember your place in each history section when closing and reopening history."),
        "sensitive data mode": Localization.t("Exclude selected detected patterns from automatic capture only. Existing history, the system clipboard and deliberate imports are unchanged."),
        "check for updates automatically": Localization.t("Choose when automatic update checks run. Manual Check for Updates remains available."),
        "text history": Localization.t("Text clips in the current filter. Select with arrow keys. Return copies and closes; optional paste follows your preference. F2 edits; F4 views."),
        "links history": Localization.t("Web links in the current filter. Return copies and closes; Command+Return includes the name. Option+Return opens the link and closes History."),
        "rich text history": Localization.t("Formatted clips and embedded images. Copy retains supported formatting; Option+Return opens a selected image in its default app."),
        "file history": "Device-local file events, not uploaded files. Return restores the file selection to the clipboard. Option+Return reveals one selected file or folder and closes History. Clearing history never deletes the original files."
    ]

    static let shared = ContextHelp()
    private var monitor: Any?
    private var manual: (() -> Void)?
    private var panel: HelpPanel?
    private var owner: NSWindow?
    private weak var restoreView: NSView?

    func install(openManual: @escaping () -> Void) {
        manual = openManual
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 48, modifiers.isEmpty || modifiers == .shift,
               let window = event.window ?? NSApp.keyWindow,
               KeyboardNavigation.move(in: window, backwards: modifiers == .shift) { return nil }
            guard event.keyCode == 122, modifiers.isEmpty else { return event }
            self?.show(); return nil
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; manual = nil
    }
    func show() {
        guard panel == nil, let owner = NSApp.keyWindow else { return }
        let content = FocusedHelpContent.capture(in: owner)
        self.owner = owner; restoreView = content.restoreView
        let dialog = Self.makePanel(content)
        panel = dialog
        dialog.finish = { [weak self] in self?.finish() }
        dialog.manualButton?.target = self; dialog.manualButton?.action = #selector(openManual)
        dialog.closeButton?.target = self; dialog.closeButton?.action = #selector(closeHelp)
        dialog.center(); dialog.makeKeyAndOrderFront(nil)
        dialog.makeFirstResponder(dialog.initialFirstResponder)
        NSApp.runModal(for: dialog)
        dialog.orderOut(nil); panel = nil
        if owner.isVisible {
            owner.makeKeyAndOrderFront(nil)
            if let restoreView, restoreView.window === owner { owner.makeFirstResponder(restoreView) }
        }
        self.owner = nil; restoreView = nil
    }
    @objc private func openManual() { manual?() }
    @objc private func closeHelp() { finish() }
    private func finish() { NSApp.stopModal() }

    static func makePanel(_ content: FocusedHelpContent) -> HelpPanel {
        let panel = HelpPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 300),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = Localization.t("Help: ") + content.title
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        let editor = HelpTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 220))
        editor.isEditable = false; editor.isSelectable = true; editor.isRichText = false
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.string = content.instructions
        editor.setAccessibilityLabel(Localization.format("{0} help", content.title))
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]; editor.textContainer?.widthTracksTextView = true
        let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.documentView = editor
        let manual = NSButton(title: Localization.t("Open Manual"), target: nil, action: nil)
        manual.setContextHelp(Localization.t("Open the complete manual."))
        let close = NSButton(title: Localization.t("Close"), target: nil, action: nil)
        panel.manualButton = manual; panel.closeButton = close
        close.setContextHelp(Localization.t("Close help and return to the previous control."))
        let buttons = NSStackView(views: [manual, close]); buttons.spacing = 12
        let stack = NSStackView(views: [scroll, buttons]); stack.orientation = .vertical
        stack.alignment = .leading; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView!.addSubview(stack)
        let root = panel.contentView!
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120)
        ])
        editor.nextKeyView = manual; manual.nextKeyView = close; close.nextKeyView = editor
        editor.tabAction = { [weak panel] in panel?.makeFirstResponder(manual) }
        editor.backTabAction = { [weak panel] in panel?.makeFirstResponder(close) }
        panel.initialFirstResponder = editor
        return panel
    }
}


@MainActor private var contextHelpAssociation: UInt8 = 0

extension NSView {
    func setContextHelp(_ text: String?) {
        objc_setAssociatedObject(self, &contextHelpAssociation, text, .OBJC_ASSOCIATION_COPY_NONATOMIC)
        setAccessibilityHelp(nil)
    }
    var contextHelpText: String? {
        if let text = objc_getAssociatedObject(self, &contextHelpAssociation) as? String { return text }
        return superview?.contextHelpText
    }
}

final class HelpTextView: NSTextView {
    var tabAction: (() -> Void)?
    var backTabAction: (() -> Void)?
    override func insertTab(_ sender: Any?) { tabAction?() }
    override func insertBacktab(_ sender: Any?) { backTabAction?() }
}
