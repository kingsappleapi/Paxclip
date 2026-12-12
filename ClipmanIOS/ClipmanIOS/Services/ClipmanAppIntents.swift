import AppIntents

struct CreateQuickClipIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Quick Clip"
    static let description = IntentDescription("Opens Paxclip to type and save a new clipboard entry.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ClipmanQuickActionCenter.shared.request(.quickClip)
        return .result(dialog: "Opening Quick Clip.")
    }
}

struct AddClipboardToClipVaultIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Clipboard to Paxclip"
    static let description = IntentDescription("Adds the current iOS clipboard text to Paxclip history.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ClipmanQuickActionCenter.shared.request(.addClipboard)
        return .result(dialog: "Opening Paxclip to add the clipboard.")
    }
}

struct CopyLatestClipVaultEntryIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Latest Clip"
    static let description = IntentDescription("Copies the newest Paxclip history entry to the iOS clipboard.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ClipmanQuickActionCenter.shared.request(.copyLatest)
        return .result(dialog: "Opening Paxclip to copy the latest entry.")
    }
}

struct ClipVaultAppShortcuts: AppShortcutsProvider {
    @AppShortcutsBuilder
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CreateQuickClipIntent(),
            phrases: [
                "Create a Quick Clip in \(.applicationName)",
                "New Quick Clip in \(.applicationName)"
            ],
            shortTitle: "Quick Clip",
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: AddClipboardToClipVaultIntent(),
            phrases: [
                "Add clipboard to \(.applicationName)",
                "Save clipboard in \(.applicationName)",
                "Paste clipboard into \(.applicationName)"
            ],
            shortTitle: "Add Clipboard",
            systemImageName: "clipboard.badge.plus"
        )
        AppShortcut(
            intent: CopyLatestClipVaultEntryIntent(),
            phrases: [
                "Copy latest from \(.applicationName)",
                "Get latest clip from \(.applicationName)"
            ],
            shortTitle: "Copy Latest Clip",
            systemImageName: "doc.on.clipboard"
        )
    }

    static var shortcutTileColor: ShortcutTileColor { .blue }
}
