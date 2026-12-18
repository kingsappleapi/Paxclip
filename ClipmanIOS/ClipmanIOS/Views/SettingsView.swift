import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var app: ClipmanAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ClipmanSettings.empty
    @State private var showSharedFolderPicker = false
    @State private var folderPickerError = ""
    @State private var settingsValidationError = ""
    @State private var showingCrossDeviceFiles = false

    private var baseForm: some View {
        NavigationStack {
            Form {
                Section("History storage") {
                    Picker("Storage mode", selection: $draft.storageMode) {
                        ForEach(MobileStorageMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(storageModeDescription)
                        .font(.footnote)
                }

                if draft.storageMode == .sharedFolder {
                    sharedFolderSection
                } else {
                    localEncryptionSection
                }

                Section("History display") {
                    Picker("Sort normal entries", selection: $draft.historySortMode) {
                        ForEach(HistorySortMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                }

                Section("Device") {
                    TextField("Device name", text: $draft.deviceName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                    Toggle("Play sounds", isOn: $draft.soundsEnabled)
                    Toggle("Use haptics", isOn: $draft.hapticsEnabled)
                    Toggle("Enable links history", isOn: $draft.linksEnabled)
                    Toggle("Preserve copied formatting and show Rich Text history", isOn: $draft.richTextEnabled)
                        .onChange(of: draft.richTextEnabled) { enabled in
                            if !enabled { draft.includeImagesInRichText = false }
                        }
                    Toggle("Include images in Rich Text history", isOn: $draft.includeImagesInRichText)
                        .disabled(!draft.richTextEnabled)
                        .accessibilityHint("Off by default. Retained metadata can include camera or location information and follows your history encryption and sync choices.")
                    Text("Retained image metadata can include camera or location information. It follows the same encryption and sync choices as the rest of your history.")
                        .font(.footnote)
                    Toggle("Confirm before deleting entries", isOn: $draft.confirmDeletions)
                    Toggle("Copy latest remote item to iOS clipboard", isOn: $draft.autoCopyRemote)
                    Toggle("Add current clipboard on launch", isOn: $draft.addClipboardOnLaunch)
                    Toggle("Copy link names by default", isOn: $draft.copyLinkNamesByDefault)
                        .accessibilityHint("When a link has a name, ordinary copy puts the name on the first line and the link on the second. The opposite copy format remains available as a separate action.")
                    Toggle("Require biometric or device authentication", isOn: $draft.requireAuthentication)
                        .accessibilityHint("When enabled, Paxclip asks for Face ID, Touch ID, or the device passcode whenever the app returns to the foreground.")
                }

                Section("Cross-device files") {
                    Button("Cross-device Files...") { showingCrossDeviceFiles = true }
                    Text("Receive files announced or pushed by paired Paxclip devices on this local network, then save or share them from the inbox.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("Build information") {
                    LabeledContent("Version", value: appVersion)
                    LabeledContent("Build", value: buildStamp)
                    LabeledContent("Built", value: formattedBuildTime)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard draft.storageMode != .sharedFolder
                                || (!draft.historyPassword.isEmpty && !draft.sharedFolderBookmark.isEmpty) else {
                            settingsValidationError = Localization.t("Shared folder sync requires a nonblank history password and a selected folder.")
                            return
                        }
                        app.saveSettings(draft)
                        dismiss()
                    }
                }
            }
        }
    }

    var body: some View {
        AnyView(baseForm)
            .onAppear {
                draft = app.settings
            }
            .sheet(isPresented: $showingCrossDeviceFiles) {
                FileTransferCrossDeviceView(deviceName: app.settings.deviceName)
            }
            .sheet(isPresented: $showSharedFolderPicker) {
                BackupFolderPicker(
                    onSelect: { url in
                        showSharedFolderPicker = false
                        do {
                            draft.sharedFolderBookmark = try SharedFolderStorageClient.bookmark(for: url)
                            draft.sharedFolderName = url.lastPathComponent.isEmpty ? Localization.t("Selected folder") : url.lastPathComponent
                        } catch {
                            folderPickerError = error.localizedDescription
                        }
                    },
                    onCancel: { showSharedFolderPicker = false }
                )
                .ignoresSafeArea()
            }
            .alert("Shared folder error", isPresented: Binding(
                get: { !folderPickerError.isEmpty },
                set: { if !$0 { folderPickerError = "" } }
            )) {
                Button("OK") { folderPickerError = "" }
            } message: {
                Text(folderPickerError)
            }
            .alert("History password required", isPresented: Binding(
                get: { !settingsValidationError.isEmpty },
                set: { if !$0 { settingsValidationError = "" } }
            )) {
                Button("OK") { settingsValidationError = "" }
            } message: {
                Text(settingsValidationError)
            }
            .accessibilityAction(.escape) {
                dismiss()
            }
    }

    private var storageModeDescription: String {
        switch draft.storageMode {
        case .local:
            Localization.t("History is stored privately on this iPhone. Shared-folder details remain saved for later.")
        case .sharedFolder:
            Localization.t("History is cached on this iPhone and merged through a folder selected in Files, such as a local network share. Paxclip syncs while the app is open.")
        }
    }

    private var localEncryptionSection: some View {
        Section("Local history encryption") {
            SecureField("History password (optional)", text: $draft.historyPassword)
                .accessibilityLabel("History password")
                .accessibilityHint("Optional password used to encrypt or unlock clipboard history stored on this device.")
            Text("Leave blank to store unencrypted local history, or enter a password to encrypt or unlock an existing encrypted local database.")
                .font(.footnote)
        }
    }

    private var sharedFolderSection: some View {
        Section("Shared folder sync") {
            SecureField("Shared history password", text: $draft.historyPassword)
                .accessibilityLabel("Shared history password")
                .accessibilityHint("Enter the same password used to encrypt this history on the other devices.")
            Text(draft.sharedFolderName.isEmpty
                ? Localization.t("No shared folder selected.")
                : Localization.format("Shared folder: {0}", draft.sharedFolderName))
                .font(.footnote)
            Button(draft.sharedFolderBookmark.isEmpty ? Localization.t("Choose shared folder") : Localization.t("Change shared folder")) {
                showSharedFolderPicker = true
            }
            Text("Choose the same folder and history password on each device. The location must remain available through Files and allow reading and writing. Paxclip receives access only to the folder you choose, and merges encrypted entries, edits, pins, groups, and deletions; settings and passwords are not shared.")
                .font(.footnote)
        }
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    private var buildStamp: String {
        Bundle.main.object(forInfoDictionaryKey: "ClipmanBuildStampUtcMs") as? String ?? "Unknown"
    }

    private var formattedBuildTime: String {
        guard let milliseconds = Double(buildStamp) else { return "Unknown" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1000))
    }
}
