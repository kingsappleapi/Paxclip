import AppKit
import ClipmanCore
import Foundation

/// The redesigned Settings page. Only the day-to-day decisions stay on the surface; the other
/// detailed options live behind "Open advanced settings".
@MainActor
final class FileTransferSettingsSectionView: NSView {
    private let settingsProvider: () -> ClipmanSettings
    private let serviceProvider: () -> FileTransferService?
    private let onApplySettings: (ClipmanSettings) -> Void
    private let onShowFullPreferences: () -> Void
    private let onAllowUnpairedEnabled: () -> Void

    private let scroll = RedesignScrollStack(top: 20, left: 28, bottom: 18, right: 28, spacing: 12)
    private let banner = RedesignCardStackView(
        insets: NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14),
        spacing: 0,
        fillColor: RedesignTheme.warningSoft,
        outlineColor: RedesignTheme.warningLine
    )
    private let bannerLabel = redesignLabel(
        Localization.t("Cross-device transfer is off. Turn it on to be found, paired and able to exchange files."),
        size: 12,
        weight: .medium,
        color: RedesignTheme.warning,
        wrapping: true
    )
    private let masterCard = RedesignCardStackView()
    private let masterSwitch = NSSwitch()
    private let masterStateLabel = redesignLabel(Localization.t("On"), size: 12, color: RedesignTheme.inkSecondary)
    private let receiveCard = RedesignCardStackView()
    private let scopeCard = RedesignCardStackView()
    private let radioInbox = NSButton(radioButtonWithTitle: Localization.t("Keep it in the Inbox until I choose to paste"), target: nil, action: nil)
    private let radioClipboard = NSButton(radioButtonWithTitle: Localization.t("Put it on the clipboard right away"), target: nil, action: nil)
    private let autoReceiveSwitch = NSSwitch()
    private let syncTextSwitch = NSSwitch()
    private let radioPreferred = NSButton(radioButtonWithTitle: Localization.t("Send only to the preferred device"), target: nil, action: nil)
    private let radioAll = NSButton(radioButtonWithTitle: Localization.t("Send to every paired device that is online"), target: nil, action: nil)
    private var loading = false

    init(
        settingsProvider: @escaping () -> ClipmanSettings,
        serviceProvider: @escaping () -> FileTransferService?,
        onApplySettings: @escaping (ClipmanSettings) -> Void,
        onShowFullPreferences: @escaping () -> Void,
        onAllowUnpairedEnabled: @escaping () -> Void
    ) {
        self.settingsProvider = settingsProvider
        self.serviceProvider = serviceProvider
        self.onApplySettings = onApplySettings
        self.onShowFullPreferences = onShowFullPreferences
        self.onAllowUnpairedEnabled = onAllowUnpairedEnabled
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = RedesignTheme.background.cgColor
        buildUI()
        reloadFromSettings()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    private func buildUI() {
        addSubview(scroll)
        scroll.pin(to: self)

        scroll.addIntrinsic(redesignLabel(Localization.t("Settings"), size: 22, weight: .bold, color: RedesignTheme.ink))
        let subtitle = redesignLabel(
            Localization.t("Only the choices you make day to day live here. Everything else keeps a sensible default and stays behind advanced settings."),
            size: 13,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        scroll.addFullWidth(subtitle, spacingAfter: 4)

        banner.stack.alignment = .leading
        banner.addFullWidth(bannerLabel)
        scroll.addFullWidth(banner)

        buildMasterCard()
        scroll.addIntrinsic(redesignLabel(Localization.t("Receive and paste"), size: 12, weight: .semibold, color: RedesignTheme.inkSecondary))
        buildReceiveCard()
        scroll.addFullWidth(receiveCard)

        scroll.addIntrinsic(redesignLabel(Localization.t("Who gets the files I copy"), size: 12, weight: .semibold, color: RedesignTheme.inkSecondary))
        buildScopeCard()
        scroll.addFullWidth(scopeCard)

        scroll.addIntrinsic(redesignLabel(Localization.t("More"), size: 12, weight: .semibold, color: RedesignTheme.inkSecondary))
        let advancedCard = RedesignCardStackView()
        addActionCard(
            to: advancedCard,
            title: Localization.t("Advanced transfer settings"),
            description: Localization.t("Auto-cache size limit, sending filters, cache folder and limits, retention, concurrency, discovery: 15 options. Defaults suit almost everyone."),
            buttonTitle: Localization.t("Open advanced settings"),
            style: .primary,
            action: #selector(openAdvancedClicked)
        )
        scroll.addFullWidth(advancedCard)

        let otherCard = RedesignCardStackView()
        addActionCard(
            to: otherCard,
            title: Localization.t("Other Paxclip settings"),
            description: Localization.t("Hotkeys, storage and password, startup and updates, sensitive data, clipboard history."),
            buttonTitle: Localization.t("Open full settings..."),
            style: .secondary,
            action: #selector(openFullPreferencesClicked)
        )
        scroll.addFullWidth(otherCard)

        scroll.addFullWidth(redesignLabel(
            Localization.t("Simple defaults suit most people. Everything further is one click away under Advanced transfer settings."),
            size: 11,
            color: RedesignTheme.inkMuted,
            wrapping: true
        ))
    }

    private func buildMasterCard() {
        masterSwitch.state = settingsProvider().fileTransferEnabled ? .on : .off
        masterSwitch.target = self
        masterSwitch.action = #selector(masterChanged)
        masterSwitch.setAccessibilityLabel(Localization.t("Cross-device transfer"))
        masterSwitch.setContextHelp(Localization.t("Turn cross-device transfer on or off. While this is off, nothing is heard, sent or received."))

        let title = redesignLabel(Localization.t("Cross-device transfer"), size: 14, weight: .bold, color: RedesignTheme.ink)
        let desc = redesignLabel(
            Localization.t("Send and receive files with paired devices on the same Wi‑Fi. While this is off, nothing is heard, sent or received."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        let textStack = NSStackView(views: [title, desc])
        textStack.orientation = .vertical
        textStack.spacing = 3
        textStack.alignment = .leading
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [textStack, redesignSpacer(), masterStateLabel, masterSwitch])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        masterCard.addFullWidth(row)
        scroll.addFullWidth(masterCard)
    }

    private func buildReceiveCard() {
        let title = redesignLabel(Localization.t("When a file arrives"), size: 14, weight: .bold, color: RedesignTheme.ink)
        let desc = redesignLabel(
            Localization.t("Most of the time keeping it in the Inbox is safest: nothing you copied gets replaced without asking."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        receiveCard.addFullWidth(vertical([title, desc], spacing: 3))

        configureRadio(radioInbox, action: #selector(inboxDeliveryChosen), help: "Keep verified files in Paxclip's own cache until you copy them to the clipboard from Transfers.")
        configureRadio(radioClipboard, action: #selector(clipboardDeliveryChosen), help: "Put verified files on the clipboard right away when you did not copy anything else while they were on their way.")
        receiveCard.addFullWidth(radioInbox)
        receiveCard.addFullWidth(indentedDescription(Localization.t("Checked files wait in Paxclip's own cache. Open Transfers and choose Copy to clipboard when you want them.")))
        receiveCard.stack.setCustomSpacing(4, after: receiveCard.stack.arrangedSubviews[receiveCard.stack.arrangedSubviews.count - 1])
        receiveCard.addFullWidth(radioClipboard)
        receiveCard.addFullWidth(indentedDescription(Localization.t("Only fills the clipboard if you did not copy anything else while the file was on its way; otherwise the file stays in the Inbox.")))
        receiveCard.stack.setCustomSpacing(10, after: receiveCard.stack.arrangedSubviews[receiveCard.stack.arrangedSubviews.count - 1])

        autoReceiveSwitch.target = self
        autoReceiveSwitch.action = #selector(autoReceiveChanged)
        autoReceiveSwitch.setAccessibilityLabel(Localization.t("Receive files automatically from paired devices"))
        autoReceiveSwitch.setContextHelp(Localization.t("When off, files offered by paired devices are declined; you can still download them from the Inbox manually."))
        receiveCard.addFullWidth(switchRow(title: Localization.t("Receive files automatically from paired devices"), toggle: autoReceiveSwitch))
        receiveCard.addFullWidth(redesignLabel(
            Localization.t("When off, files offered by paired devices are declined; you can still download them from the Inbox manually."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        ))
        receiveCard.stack.setCustomSpacing(10, after: receiveCard.stack.arrangedSubviews[receiveCard.stack.arrangedSubviews.count - 1])

        syncTextSwitch.target = self
        syncTextSwitch.action = #selector(syncTextChanged)
        syncTextSwitch.setAccessibilityLabel(Localization.t("Also sync the text I copy"))
        syncTextSwitch.setContextHelp(Localization.t("Copied text goes straight into the other device's clipboard without becoming a file. Passwords and keys are never sent."))
        receiveCard.addFullWidth(switchRow(title: Localization.t("Also sync the text I copy"), toggle: syncTextSwitch))
        receiveCard.addFullWidth(redesignLabel(
            Localization.t("Copied text goes straight into the other device's clipboard without becoming a file. Passwords and keys are never sent."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        ))
    }

    private func buildScopeCard() {
        let title = redesignLabel(Localization.t("When I copy files"), size: 14, weight: .bold, color: RedesignTheme.ink)
        let desc = redesignLabel(
            Localization.t("With only one paired device both choices do the same thing."),
            size: 12,
            color: RedesignTheme.inkSecondary,
            wrapping: true
        )
        scopeCard.addFullWidth(vertical([title, desc], spacing: 3))

        configureRadio(radioPreferred, action: #selector(preferredScopeChosen), help: "Send copied files only to the preferred device chosen on the Devices page.")
        configureRadio(radioAll, action: #selector(allScopeChosen), help: "Send copied files to every paired device that is online.")
        scopeCard.addFullWidth(radioPreferred)
        scopeCard.addFullWidth(indentedDescription(Localization.t("Saves network and disk space. Pick the preferred device on the Devices page at any time.")))
        scopeCard.stack.setCustomSpacing(6, after: scopeCard.stack.arrangedSubviews[scopeCard.stack.arrangedSubviews.count - 1])
        scopeCard.addFullWidth(radioAll)
        scopeCard.addFullWidth(indentedDescription(Localization.t("Useful when several of your own devices should all stay in sync.")))
    }

    private func addActionCard(
        to card: RedesignCardStackView,
        title: String,
        description: String,
        buttonTitle: String,
        style: RedesignButtonStyle,
        action: Selector
    ) {
        let titleLabel = redesignLabel(title, size: 14, weight: .bold, color: RedesignTheme.ink)
        let descLabel = redesignLabel(description, size: 12, color: RedesignTheme.inkSecondary, wrapping: true)
        let textStack = NSStackView(views: [titleLabel, descLabel])
        textStack.orientation = .vertical
        textStack.spacing = 3
        textStack.alignment = .leading
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = redesignButton(buttonTitle, style: style, target: self, action: action)
        button.setContextHelp(Localization.t(buttonTitle))
        let row = NSStackView(views: [textStack, redesignSpacer(), button])
        row.orientation = .horizontal
        row.spacing = 12
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addFullWidth(row)
    }

    private func configureRadio(_ button: NSButton, action: Selector, help: String) {
        button.target = self
        button.action = action
        button.font = .systemFont(ofSize: 13)
        button.setAccessibilityLabel(button.title)
        button.setContextHelp(Localization.t(help))
    }

    private func indentedDescription(_ text: String) -> NSView {
        let label = redesignLabel(text, size: 12, color: RedesignTheme.inkMuted, wrapping: true)
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        return container
    }

    private func switchRow(title: String, toggle: NSSwitch) -> NSView {
        let label = redesignLabel(title, size: 13, color: RedesignTheme.ink, wrapping: true)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, redesignSpacer(), toggle])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func vertical(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.spacing = spacing
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    func reloadFromSettings() {
        loading = true
        let settings = settingsProvider()
        masterSwitch.state = settings.fileTransferEnabled ? .on : .off
        masterStateLabel.stringValue = settings.fileTransferEnabled
            ? Localization.t("On")
            : Localization.t("Off")
        radioInbox.state = settings.fileTransferPublishToClipboard ? .off : .on
        radioClipboard.state = settings.fileTransferPublishToClipboard ? .on : .off
        autoReceiveSwitch.state = settings.fileTransferAutoReceive ? .on : .off
        syncTextSwitch.state = settings.fileTransferSyncText ? .on : .off
        radioPreferred.state = settings.fileTransferBroadcastToAll ? .off : .on
        radioAll.state = settings.fileTransferBroadcastToAll ? .on : .off
        loading = false
        updateEnabledState()
    }

    private func updateEnabledState() {
        let on = masterSwitch.state == .on
        banner.isHidden = on
        masterStateLabel.stringValue = on ? Localization.t("On") : Localization.t("Off")
        receiveCard.alphaValue = on ? 1 : 0.55
        scopeCard.alphaValue = on ? 1 : 0.55
        let controls: [NSControl] = [radioInbox, radioClipboard, autoReceiveSwitch, syncTextSwitch, radioPreferred, radioAll]
        for control in controls {
            control.isEnabled = on
        }
    }

    private func commit(_ mutate: (inout ClipmanSettings) -> Void) {
        guard !loading else { return }
        var updated = settingsProvider()
        mutate(&updated)
        onApplySettings(updated)
        reloadFromSettings()
    }

    @objc private func masterChanged() {
        commit { $0.fileTransferEnabled = masterSwitch.state == .on }
    }

    @objc private func inboxDeliveryChosen() {
        guard radioInbox.state == .on else { return }
        commit { $0.fileTransferPublishToClipboard = false }
    }

    @objc private func clipboardDeliveryChosen() {
        guard radioClipboard.state == .on else { return }
        commit { $0.fileTransferPublishToClipboard = true }
    }

    @objc private func autoReceiveChanged() {
        commit { $0.fileTransferAutoReceive = autoReceiveSwitch.state == .on }
    }

    @objc private func syncTextChanged() {
        commit { $0.fileTransferSyncText = syncTextSwitch.state == .on }
    }

    @objc private func preferredScopeChosen() {
        guard radioPreferred.state == .on else { return }
        commit { $0.fileTransferBroadcastToAll = false }
    }

    @objc private func allScopeChosen() {
        guard radioAll.state == .on else { return }
        commit { $0.fileTransferBroadcastToAll = true }
    }

    @objc private func openAdvancedClicked() {
        let advanced = FileTransferAdvancedWindowController(
            settings: settingsProvider(),
            service: serviceProvider(),
            onDone: { [weak self] updated in
                guard let self else { return }
                self.onApplySettings(updated)
                if updated.fileTransferAllowUnpairedOffers && !updated.fileTransferUnpairedHintShown {
                    self.onAllowUnpairedEnabled()
                }
                self.reloadFromSettings()
            },
            onApplyDraft: { [weak self] draft in
                guard let self else { return }
                self.onApplySettings(draft)
            },
            onAllowUnpairedEnabled: {}
        )
        advanced.runModal()
        reloadFromSettings()
    }

    @objc private func openFullPreferencesClicked() {
        onShowFullPreferences()
        reloadFromSettings()
    }
}
