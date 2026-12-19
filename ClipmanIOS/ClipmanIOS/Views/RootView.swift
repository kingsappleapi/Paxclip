import SwiftUI
import UIKit

struct RootView: View {
    @EnvironmentObject private var app: ClipmanAppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if app.isUnlocked {
                MobileRootView(deviceName: app.settings.deviceName)
            } else {
                LockedView()
            }
        }
        .fullScreenCover(isPresented: $app.showingSettings) {
            SettingsView()
                .environmentObject(app)
        }
        .onAppear {
            app.sceneBecameActive()
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .active:
                app.sceneBecameActive()
            case .background:
                app.sceneMovedToBackground()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onChange(of: app.showingSettings) { isShowing in
            if !isShowing {
                app.settingsClosed()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .clipmanQuickActionRequested)) { _ in
            app.processPendingQuickAction()
        }
    }
}

struct LockedView: View {
    @EnvironmentObject private var app: ClipmanAppModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Text(app.settings.requireAuthentication ? Localization.t("Paxclip Locked") : Localization.t("Opening Paxclip"))
                    .font(.largeTitle)
                    .bold()
                Text(app.settings.requireAuthentication ? Localization.t("Unlock to access clipboard history.") : Localization.t("Loading clipboard history."))
                    .font(.body)
                if app.settings.requireAuthentication {
                    Button("Unlock") {
                        app.unlock()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    ProgressView()
                        .accessibilityLabel("Loading clipboard history")
                }
                Text(app.status)
                    .font(.callout)
            }
            .padding()
            .navigationTitle("Paxclip")
        }
    }
}

// MARK: - Mobile redesign palette and shared pieces

private enum MobileColors {
    static let bg = Color(mobileHex: 0xF2F4F1)
    static let surface = Color(mobileHex: 0xFFFFFF)
    static let surface2 = Color(mobileHex: 0xF7F9F6)
    static let ink = Color(mobileHex: 0x1D2723)
    static let ink2 = Color(mobileHex: 0x55615B)
    static let ink3 = Color(mobileHex: 0x8A948E)
    static let line = Color(mobileHex: 0xE3E8E3)
    static let accent = Color(mobileHex: 0x3F6F5F)
    static let accentStrong = Color(mobileHex: 0x335C4E)
    static let accentSoft = Color(mobileHex: 0xE6F0EC)
    static let warn = Color(mobileHex: 0x9A6418)
    static let warnSoft = Color(mobileHex: 0xFAF1E1)
    static let danger = Color(mobileHex: 0xA4493D)
    static let dangerSoft = Color(mobileHex: 0xF8EAE7)
    static let dotOff = Color(mobileHex: 0xC5CEC8)
}

private extension Color {
    init(mobileHex: UInt32) {
        self.init(
            .sRGB,
            red: Double((mobileHex >> 16) & 0xFF) / 255.0,
            green: Double((mobileHex >> 8) & 0xFF) / 255.0,
            blue: Double(mobileHex & 0xFF) / 255.0,
            opacity: 1.0
        )
    }
}

private enum MobileTab: String, CaseIterable, Identifiable {
    case inbox
    case devices
    case settings

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .inbox: return "Inbox"
        case .devices: return "Devices"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: return "tray.and.arrow.down"
        case .devices: return "desktopcomputer"
        case .settings: return "gearshape"
        }
    }
}

private enum MobileUserFileState {
    case waiting
    case downloading
    case cached
    case expired
}

private func mobileUserState(_ record: FileTransferClipRecord) -> MobileUserFileState {
    let display = FileTransferClipStates.displayState(for: record)
    switch display {
    case FileTransferClipStates.waitingDownload, FileTransferClipStates.failed:
        return .waiting
    case FileTransferClipStates.waitingTransfer, FileTransferClipStates.transferring:
        return .downloading
    case FileTransferClipStates.cached:
        return .cached
    default:
        return .expired
    }
}

private func mobileBytes(_ bytes: Int64) -> String {
    FileTransferClipStates.formatSize(bytes, localize: { Localization.t($0) })
}

private func mobileRelativeTime(_ unixMs: Int64) -> String {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    let diff = max(0, now - unixMs)
    if diff < 60_000 { return Localization.t("Just now") }
    if diff < 3_600_000 { return Localization.format("{0} min ago", String(diff / 60_000)) }
    if diff < 86_400_000 { return Localization.format("{0} h ago", String(diff / 3_600_000)) }
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter.string(from: Date(timeIntervalSince1970: Double(unixMs) / 1000.0))
}

private func mobileExtensionLabel(_ name: String) -> String {
    let ext = (name as NSString).pathExtension
    if ext.isEmpty || ext.count > 5 { return "FILE" }
    return String(ext.uppercased().prefix(4))
}

private enum MobileButtonKind {
    case primary
    case soft
    case ghost
}

private struct MobileCard<Content: View>: View {
    let padding: CGFloat
    let content: Content

    init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(MobileColors.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(MobileColors.line, lineWidth: 1)
            )
    }
}

private struct MobilePill: View {
    let text: String
    let fg: Color
    let bg: Color

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(fg)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bg)
            .clipShape(Capsule())
    }
}

private struct MobileButton: View {
    let title: String
    var kind: MobileButtonKind = .primary
    var danger: Bool = false
    var compact: Bool = true
    var enabled: Bool = true
    let action: () -> Void

    private var background: Color {
        switch kind {
        case .primary: return MobileColors.accent
        case .soft: return MobileColors.accentSoft
        case .ghost: return Color.clear
        }
    }

    private var foreground: Color {
        if !enabled { return MobileColors.ink3.opacity(0.6) }
        if kind == .primary { return Color.white }
        if danger { return MobileColors.danger }
        if kind == .soft { return MobileColors.accentStrong }
        return MobileColors.ink
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 13 : 14.5, weight: .semibold))
                .foregroundColor(foreground)
                .lineLimit(1)
                .padding(.horizontal, compact ? 13 : 16)
                .padding(.vertical, compact ? 8 : 12)
                .frame(maxWidth: compact ? nil : .infinity)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(kind == .ghost ? MobileColors.line : Color.clear, lineWidth: 1)
                )
                .opacity(enabled ? 1 : 0.6)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

private struct MobileFileBadge: View {
    let label: String
    var size: CGFloat = 44

    var body: some View {
        Text(label)
            .font(.system(size: size < 40 ? 9 : 10, weight: .bold))
            .foregroundColor(MobileColors.accentStrong)
            .lineLimit(1)
            .frame(width: size, height: size)
            .background(MobileColors.accentSoft)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct MobilePageHeader: View {
    let title: String
    let subtitle: String
    var dotColor: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 25, weight: .bold))
                .foregroundColor(MobileColors.ink)
            HStack(spacing: 6) {
                if let dotColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                }
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundColor(MobileColors.ink2)
            }
        }
        .padding(.bottom, 2)
    }
}

private struct MobileSectionTitle: View {
    let left: String
    let right: String

    var body: some View {
        HStack {
            Text(left)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(MobileColors.ink)
            Spacer()
            Text(right)
                .font(.system(size: 12))
                .foregroundColor(MobileColors.ink3)
        }
        .padding(.top, 6)
    }
}

private struct MobileGroupLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(MobileColors.ink2)
            .padding(.leading, 4)
            .padding(.top, 8)
    }
}

private enum MobileBannerTone {
    case info
    case warn
}

private struct MobileInfoBanner: View {
    let text: String
    var tone: MobileBannerTone = .info
    var actionTitle: String?
    var action: (() -> Void)?
    var dismissTitle: String?
    var onDismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(tone == .warn ? MobileColors.warn : MobileColors.accentStrong)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(tone == .warn ? MobileColors.warn : MobileColors.accentStrong)
                    .buttonStyle(.plain)
            }
            if let dismissTitle, let onDismiss {
                Button(dismissTitle, action: onDismiss)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(tone == .warn ? MobileColors.warn : MobileColors.accentStrong)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(tone == .warn ? MobileColors.warnSoft : MobileColors.accentSoft)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct MobileEmptyState: View {
    let symbol: String
    let title: String
    let bodyText: String
    let buttonTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(MobileColors.accentSoft)
                    .frame(width: 64, height: 64)
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(MobileColors.accentStrong)
            }
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(MobileColors.ink)
            Text(bodyText)
                .font(.system(size: 13))
                .foregroundColor(MobileColors.ink2)
                .multilineTextAlignment(.center)
            MobileButton(title: buttonTitle, kind: .soft, action: action)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 34)
        .padding(.bottom, 20)
    }
}

// MARK: - Mobile root with three first-level tabs (iPhone receives only)

private struct MobileRootView: View {
    @EnvironmentObject private var app: ClipmanAppModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var transfer: FileTransferViewModel
    @State private var tab: MobileTab = .inbox
    @State private var showLegacyHistory = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(deviceName: String) {
        _transfer = StateObject(wrappedValue: FileTransferViewModel(deviceName: deviceName))
    }

    private var waitingCount: Int {
        transfer.records.filter { record in
            let state = mobileUserState(record)
            return state == .waiting || state == .downloading
        }.count
    }

    var body: some View {
        ZStack {
            MobileColors.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                Group {
                    switch tab {
                    case .inbox:
                        MobileInboxPage(
                            model: transfer,
                            onGoDevices: { tab = .devices },
                            onOpenSettings: { tab = .settings }
                        )
                    case .devices:
                        MobileDevicesPage(model: transfer)
                    case .settings:
                        MobileSettingsPage(
                            model: transfer,
                            deviceName: app.settings.deviceName,
                            onOpenLegacy: { showLegacyHistory = true }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Rectangle()
                    .fill(MobileColors.line)
                    .frame(height: 1)
                mobileTabBar
            }
        }
        .onReceive(timer) { _ in
            transfer.reload()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active { transfer.reload() }
        }
        .fullScreenCover(isPresented: $showLegacyHistory) {
            HistoryView()
                .environmentObject(app)
        }
        .alert("Pairing Request", isPresented: Binding(
            get: { transfer.pendingRequest != nil },
            set: { if !$0, transfer.pendingRequest != nil { transfer.resolvePairing(false) } }
        )) {
            Button("Approve") { transfer.resolvePairing(true) }
            Button("Decline", role: .cancel) { transfer.resolvePairing(false) }
        } message: {
            if let request = transfer.pendingRequest {
                Text(Localization.format("{0} at {1} wants to pair with this iPhone. Certificate pin: {2}…", request.deviceName, request.address, String(request.certificatePin.prefix(8))))
            }
        }
        .sheet(isPresented: Binding(
            get: { app.showingEntryView && !showLegacyHistory },
            set: { if !$0 { app.closeViewedEntry() } }
        )) {
            if let entry = app.viewedEntry {
                EntryView(entry: entry)
            }
        }
        .sheet(isPresented: Binding(
            get: { app.showingEntryEdit && !showLegacyHistory },
            set: { app.showingEntryEdit = $0 }
        )) {
            if let draft = app.entryEditDraft {
                EntryEditView(entryEditDraft: draft)
            }
        }
        .sheet(isPresented: Binding(
            get: { app.showingQuickClip && !showLegacyHistory },
            set: { app.showingQuickClip = $0 }
        )) {
            EntryEditView(quickClipDraft: app.quickClipDraft ?? ClipEntry())
        }
    }

    private var mobileTabBar: some View {
        HStack(spacing: 0) {
            ForEach(MobileTab.allCases) { item in
                let active = tab == item
                Button {
                    tab = item
                } label: {
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 19, weight: active ? .semibold : .regular))
                                .foregroundColor(active ? MobileColors.accent : MobileColors.ink3)
                                .frame(width: 32, height: 24)
                            if item == .inbox && waitingCount > 0 {
                                Text(String(min(waitingCount, 9)))
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(minWidth: 15, minHeight: 15)
                                    .background(MobileColors.accent)
                                    .clipShape(Circle())
                                    .offset(x: 4, y: -4)
                            }
                        }
                        Text(Localization.t(item.titleKey))
                            .font(.system(size: 11, weight: active ? .semibold : .regular))
                            .foregroundColor(active ? MobileColors.accentStrong : MobileColors.ink3)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Localization.t(item.titleKey))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .background(MobileColors.surface.ignoresSafeArea(edges: .bottom))
    }
}

// MARK: - Inbox

private struct MobileInboxPage: View {
    @ObservedObject var model: FileTransferViewModel
    let onGoDevices: () -> Void
    let onOpenSettings: () -> Void

    @State private var shareURLs: [URL]?
    @State private var exportURLs: [URL]?
    @State private var previewURL: URL?
    @State private var pendingRemove: FileTransferClipRecord?
    @State private var moreRecord: FileTransferClipRecord?

    private var subtitle: String {
        if !model.enabled {
            return Localization.t("Cross-device transfer is off")
        }
        if let port = model.listeningPort {
            return Localization.format("Receiving · port {0}", String(port))
        }
        return Localization.t("Starting receiver…")
    }

    private var subtitleDot: Color {
        if !model.enabled { return MobileColors.dotOff }
        return model.listeningPort == nil ? MobileColors.warn : MobileColors.accent
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MobilePageHeader(title: Localization.t("Inbox"), subtitle: subtitle, dotColor: subtitleDot)
                if !model.enabled {
                    MobileInfoBanner(
                        text: Localization.t("Cross-device transfer is off. Turn it on to receive or send files."),
                        actionTitle: Localization.t("Turn on"),
                        action: { model.setEnabled(true) }
                    )
                }
                if !model.message.isEmpty {
                    MobileInfoBanner(text: model.message, dismissTitle: Localization.t("Got it"), onDismiss: { model.message = "" })
                }
                if model.records.isEmpty {
                    MobileEmptyState(
                        symbol: "tray.and.arrow.down",
                        title: Localization.t("No files yet"),
                        bodyText: Localization.t("Copy or send files on a paired computer and they will appear here."),
                        buttonTitle: Localization.t("Open Devices"),
                        action: onGoDevices
                    )
                } else {
                    MobileSectionTitle(
                        left: Localization.t("Received files"),
                        right: Localization.format("{0} items", String(model.records.count))
                    )
                    ForEach(model.records, id: \.clipID) { record in
                        fileCard(record)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 22)
        }
        .background(MobileColors.bg)
        .sheet(item: Binding(
            get: { shareURLs.map { FileTransferSharePayload(urls: $0) } },
            set: { if $0 == nil { shareURLs = nil } }
        )) { payload in
            FileTransferActivitySheet(urls: payload.urls)
        }
        .sheet(item: Binding(
            get: { exportURLs.map { FileTransferSharePayload(urls: $0) } },
            set: { if $0 == nil { exportURLs = nil } }
        )) { payload in
            FileTransferExportPicker(urls: payload.urls)
        }
        .sheet(item: Binding(
            get: { previewURL.map { FileTransferSharePayload(urls: [$0]) } },
            set: { if $0 == nil { previewURL = nil } }
        )) { payload in
            if let url = payload.urls.first {
                FileTransferQuickLook(url: url)
            }
        }
        .confirmationDialog(
            Localization.t("More"),
            isPresented: Binding(
                get: { moreRecord != nil },
                set: { if !$0 { moreRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = moreRecord {
                Button(Localization.t("Remove record"), role: .destructive) {
                    moreRecord = nil
                    pendingRemove = record
                }
            }
            Button(Localization.t("Cancel"), role: .cancel) { moreRecord = nil }
        } message: {
            Text(Localization.t("Only clears the record on this phone; the sender is not affected."))
        }
        .alert("Remove from Cache?", isPresented: Binding(
            get: { pendingRemove != nil },
            set: { if !$0 { pendingRemove = nil } }
        )) {
            Button("Remove from Cache", role: .destructive) {
                if let record = pendingRemove { model.removeClip(record) }
                pendingRemove = nil
            }
            Button("Cancel", role: .cancel) { pendingRemove = nil }
        } message: {
            Text("The files are deleted from the Paxclip cache, and the record is removed from this phone.")
        }
    }

    @ViewBuilder
    private func fileCard(_ record: FileTransferClipRecord) -> some View {
        let state = mobileUserState(record)
        let display = FileTransferClipStates.displayState(for: record)
        let title = recordTitle(record)
        let ext = mobileExtensionLabel(title)
        let fromText = Localization.format(
            "From {0} · {1} · {2}",
            record.sourceDeviceName.isEmpty ? Localization.t("Unknown device") : record.sourceDeviceName,
            mobileRelativeTime(record.updatedUnixMs),
            mobileBytes(record.totalBytes)
        )
        MobileCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    MobileFileBadge(label: ext)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(MobileColors.ink)
                            .lineLimit(2)
                        Text(fromText)
                            .font(.system(size: 12))
                            .foregroundColor(MobileColors.ink2)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    statePill(state)
                }

                switch state {
                case .waiting:
                    if display == FileTransferClipStates.failed && !record.errorMessage.isEmpty {
                        Text(record.errorMessage)
                            .font(.system(size: 12.5))
                            .foregroundColor(MobileColors.danger)
                    } else if record.totalBytes > FileTransferFilterRules.defaultAutoCacheMaxBytes {
                        Text(Localization.t("Larger than 20 MB. It downloads only when you ask, so it never uses data in the background."))
                            .font(.system(size: 12.5))
                            .foregroundColor(MobileColors.ink2)
                    } else {
                        Text(Localization.t("Tap Download to fetch it from the computer."))
                            .font(.system(size: 12.5))
                            .foregroundColor(MobileColors.ink2)
                    }
                    HStack(spacing: 8) {
                        MobileButton(
                            title: display == FileTransferClipStates.failed ? Localization.t("Retry") : Localization.t("Download"),
                            enabled: model.busyClipID == nil
                        ) {
                            model.download(record)
                        }
                        MobileButton(
                            title: Localization.t("Remove"),
                            kind: .ghost,
                            danger: true
                        ) {
                            pendingRemove = record
                        }
                    }
                case .downloading:
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: downloadProgress(record))
                            .tint(MobileColors.accent)
                        Text(Localization.t("Downloading · direct over this Wi-Fi"))
                            .font(.system(size: 12))
                            .foregroundColor(MobileColors.ink2)
                    }
                case .cached:
                    let urls = existing(record.cachedPaths)
                    HStack(spacing: 6) {
                        MobileButton(title: Localization.t("Save to Files")) {
                            exportURLs = urls
                        }
                        MobileButton(title: Localization.t("Share"), kind: .ghost) {
                            shareURLs = urls
                        }
                        MobileButton(title: Localization.t("Open"), kind: .ghost) {
                            previewURL = urls.first
                        }
                        Spacer(minLength: 0)
                        Button {
                            moreRecord = record
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(MobileColors.ink2)
                                .frame(width: 34, height: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Localization.t("More"))
                    }
                case .expired:
                    Text(display == FileTransferClipStates.cleaned
                        ? Localization.t("The cached files were deleted from this phone.")
                        : Localization.t("Past the 7-day retention window, so the cached files were cleaned up."))
                        .font(.system(size: 12.5))
                        .foregroundColor(MobileColors.ink2)
                    MobileButton(title: Localization.t("Remove record"), kind: .ghost, danger: true) {
                        pendingRemove = record
                    }
                }
            }
        }
    }

    private func statePill(_ state: MobileUserFileState) -> MobilePill {
        switch state {
        case .waiting:
            return MobilePill(text: Localization.t("Waiting for download"), fg: MobileColors.warn, bg: MobileColors.warnSoft)
        case .downloading:
            return MobilePill(text: Localization.t("Downloading"), fg: MobileColors.accentStrong, bg: MobileColors.accentSoft)
        case .cached:
            return MobilePill(text: Localization.t("Cached"), fg: MobileColors.accentStrong, bg: MobileColors.accentSoft)
        case .expired:
            return MobilePill(text: Localization.t("Expired"), fg: MobileColors.ink3, bg: MobileColors.surface2)
        }
    }

    private func recordTitle(_ record: FileTransferClipRecord) -> String {
        if let meta = record.meta(), let first = meta.files.first?.relativeName {
            if meta.files.count > 1 {
                return Localization.format("{0} and {1} more", first, String(meta.files.count - 1))
            }
            return first
        }
        if let first = record.cachedPaths.first {
            return (first as NSString).lastPathComponent
        }
        return record.clipID
    }

    private func downloadProgress(_ record: FileTransferClipRecord) -> Double {
        let total = Double(max(1, record.totalBytes))
        let received = Double(max(0, model.progressBytes[record.clipID] ?? 0))
        return min(1.0, received / total)
    }

    private func existing(_ paths: [String]) -> [URL] {
        paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}

// MARK: - Devices (iPhone pairs with a six-digit code shown here)

private struct MobileDevicesPage: View {
    @ObservedObject var model: FileTransferViewModel
    @EnvironmentObject private var app: ClipmanAppModel
    @State private var unpairCandidate: FileTransferPairedDevice?
    @State private var showPairingSheet = false

    private var active: Bool {
        model.enabled && model.listeningPort != nil
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MobilePageHeader(
                    title: Localization.t("Devices"),
                    subtitle: Localization.t("Visible to each other on the same Wi-Fi; files travel only over the local network")
                )
                if !model.message.isEmpty {
                    MobileInfoBanner(text: model.message, dismissTitle: Localization.t("Got it"), onDismiss: { model.message = "" })
                }
                MobileCard(padding: 13) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .fill(MobileColors.accentSoft)
                                .frame(width: 42, height: 42)
                            Text("ME")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(MobileColors.accentStrong)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(app.settings.deviceName)
                                    .font(.system(size: 15.5, weight: .semibold))
                                    .foregroundColor(MobileColors.ink)
                                    .lineLimit(1)
                                MobilePill(text: Localization.t("This phone"), fg: MobileColors.ink2, bg: MobileColors.surface2)
                            }
                            Text(Localization.format("iOS {0} · receives files only", UIDevice.current.systemVersion))
                                .font(.system(size: 12))
                                .foregroundColor(MobileColors.ink2)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Circle()
                            .fill(active ? MobileColors.accent : MobileColors.dotOff)
                            .frame(width: 9, height: 9)
                    }
                }

                MobileSectionTitle(
                    left: Localization.t("Paired computers"),
                    right: Localization.format("{0} computers", String(model.devices.count))
                )
                if model.devices.isEmpty {
                    MobileCard(padding: 16) {
                        Text(Localization.t("No paired computers yet. Tap Pair a computer to link this phone with a computer on the same Wi-Fi."))
                            .font(.system(size: 13))
                            .foregroundColor(MobileColors.ink2)
                    }
                } else {
                    ForEach(model.devices, id: \.deviceID) { device in
                        MobileCard {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(MobileColors.accentSoft)
                                            .frame(width: 42, height: 42)
                                        Text("PC")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(MobileColors.accentStrong)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(device.name.isEmpty ? device.deviceID : device.name)
                                                .font(.system(size: 15.5, weight: .semibold))
                                                .foregroundColor(MobileColors.ink)
                                                .lineLimit(1)
                                            if device.preferred {
                                                MobilePill(text: Localization.t("Preferred"), fg: MobileColors.accentStrong, bg: MobileColors.accentSoft)
                                            }
                                        }
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(MobileColors.accent)
                                                .frame(width: 7, height: 7)
                                            Text(Localization.t("Paired"))
                                                .font(.system(size: 12))
                                                .foregroundColor(MobileColors.ink2)
                                            if !device.address.isEmpty {
                                                Text("\(device.address):\(String(device.port))")
                                                    .font(.system(size: 11.5))
                                                    .foregroundColor(MobileColors.ink3)
                                                    .lineLimit(1)
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                HStack {
                                    Spacer()
                                    MobileButton(title: Localization.t("Unpair"), kind: .ghost, danger: true) {
                                        unpairCandidate = device
                                    }
                                }
                            }
                        }
                    }
                }

                MobileButton(
                    title: Localization.t("Pair a computer"),
                    kind: .ghost,
                    compact: false
                ) {
                    showPairingSheet = true
                }
                MobileCard {
                    Text(Localization.t("Both devices need to be on the same Wi-Fi. Files travel directly between them, never through a cloud service or relay server."))
                        .font(.system(size: 12.5))
                        .foregroundColor(MobileColors.ink2)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 22)
        }
        .background(MobileColors.bg)
        .onAppear { model.refreshCacheUsage() }
        .sheet(isPresented: $showPairingSheet) {
            MobilePairingSheet(model: model)
        }
        .alert(
            Localization.format("Unpair from {0}?", unpairCandidate.map { $0.name.isEmpty ? $0.deviceID : $0.name } ?? ""),
            isPresented: Binding(
                get: { unpairCandidate != nil },
                set: { if !$0 { unpairCandidate = nil } }
            )
        ) {
            Button(Localization.t("Unpair"), role: .destructive) {
                if let device = unpairCandidate {
                    model.forget(device)
                    model.message = Localization.format("Unpaired {0}.", device.name)
                }
                unpairCandidate = nil
            }
            Button(Localization.t("Cancel"), role: .cancel) { unpairCandidate = nil }
        } message: {
            Text(Localization.t("This phone will stop exchanging files with that computer until it is paired again."))
        }
    }
}

private struct MobilePairingSheet: View {
    @ObservedObject var model: FileTransferViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(Localization.t("Pair a computer"))
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(MobileColors.ink)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(MobileColors.ink2)
                        .frame(width: 32, height: 32)
                        .background(MobileColors.surface2)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Localization.t("Close"))
            }
            Text(Localization.t("Enter this code on the other device together with the address and port shown here."))
                .font(.system(size: 13))
                .foregroundColor(MobileColors.ink2)
            if model.pairingCode.isEmpty {
                MobileButton(title: Localization.t("Create Pairing Code"), compact: false) {
                    model.createPairingCode()
                }
            } else {
                Text(model.pairingCode)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .foregroundColor(MobileColors.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(MobileColors.surface2)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel(Localization.format("Pairing code {0}", model.pairingCode))
                if let port = model.listeningPort {
                    let address = model.localAddress.isEmpty ? Localization.t("unavailable") : model.localAddress
                    Text(Localization.format("Listening on {0}:{1}. {2} paired device(s).", address, String(port), String(model.devices.count)))
                        .font(.system(size: 12.5))
                        .foregroundColor(MobileColors.ink2)
                }
                MobileButton(title: Localization.t("Create a New Code"), kind: .soft, compact: false) {
                    model.createPairingCode()
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 24)
        .background(MobileColors.surface.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .onAppear { model.reload() }
    }
}

// MARK: - Settings

private struct MobileSettingsPage: View {
    @EnvironmentObject private var app: ClipmanAppModel
    @ObservedObject var model: FileTransferViewModel
    let deviceName: String
    let onOpenLegacy: () -> Void

    @State private var showStorageSheet = false
    @State private var showAdvancedSheet = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                MobilePageHeader(
                    title: Localization.t("Settings"),
                    subtitle: Localization.t("Only the choices you use day to day; everything else lives under Advanced settings")
                )
                MobileInfoBanner(
                    text: Localization.t("The iPhone version only receives files from paired devices; it cannot send from the phone.")
                )
                MobileGroupLabel(text: Localization.t("Receiving"))
                MobileCard(padding: 4) {
                    VStack(spacing: 0) {
                        settingToggle(
                            title: Localization.t("Cross-device transfer"),
                            description: Localization.t("Master switch. When off, this phone sends and receives nothing and is not discoverable."),
                            isOn: Binding(get: { model.enabled }, set: { model.setEnabled($0) }),
                            enabled: true
                        )
                        mobileDivider
                        settingToggle(
                            title: Localization.t("Accept announcements automatically"),
                            description: Localization.t("Files within the direct receive range go straight into the inbox; larger ones wait until you tap Download."),
                            isOn: Binding(get: { model.autoReceive }, set: { model.setAutoReceive($0) }),
                            enabled: model.enabled
                        )
                        mobileDivider
                        HStack {
                            Text(Localization.t("Receiver status"))
                                .font(.system(size: 13))
                                .foregroundColor(MobileColors.ink2)
                            Spacer()
                            Text(model.statusLine)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(MobileColors.ink)
                                .multilineTextAlignment(.trailing)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                    }
                }
                MobileGroupLabel(text: Localization.t("Storage"))
                MobileCard(padding: 4) {
                    Button {
                        model.refreshCacheUsage()
                        showStorageSheet = true
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(Localization.t("Inbox and cache"))
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundColor(MobileColors.ink)
                                Text(Localization.t("Kept for up to 7 days, then cleaned up automatically"))
                                    .font(.system(size: 12))
                                    .foregroundColor(MobileColors.ink2)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Text(Localization.format("Used {0}", mobileBytes(model.cacheBytes)))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(MobileColors.ink2)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(MobileColors.ink3)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                MobileGroupLabel(text: Localization.t("More"))
                MobileCard(padding: 4) {
                    VStack(spacing: 0) {
                        linkRow(
                            title: Localization.t("Advanced settings"),
                            description: Localization.t("Receive range, retention, filters, discovery and port")
                        ) { showAdvancedSheet = true }
                        mobileDivider
                        linkRow(
                            title: Localization.t("Clipboard history and more"),
                            description: Localization.t("The existing clipboard history, shared folder sync and full settings")
                        ) { onOpenLegacy() }
                    }
                }
                Text(Localization.format("Paxclip for iPhone · {0}", version))
                    .font(.system(size: 11.5))
                    .foregroundColor(MobileColors.ink3)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 22)
        }
        .background(MobileColors.bg)
        .sheet(isPresented: $showStorageSheet) {
            MobileStorageSheet(model: model)
        }
        .sheet(isPresented: $showAdvancedSheet) {
            MobileAdvancedSheet(model: model, deviceName: deviceName, version: version)
        }
    }

    private var mobileDivider: some View {
        Rectangle()
            .fill(MobileColors.line)
            .frame(height: 1)
    }

    private func settingToggle(title: String, description: String, isOn: Binding<Bool>, enabled: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(MobileColors.ink)
                Text(description)
                    .font(.system(size: 12))
                    .foregroundColor(MobileColors.ink2)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(MobileColors.accent)
                .disabled(!enabled)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .opacity(enabled ? 1 : 0.55)
    }

    private func linkRow(title: String, description: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(MobileColors.ink)
                    Text(description)
                        .font(.system(size: 12))
                        .foregroundColor(MobileColors.ink2)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(MobileColors.ink3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct MobileSheetHeader: View {
    let title: String
    let onClose: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .foregroundColor(MobileColors.ink)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(MobileColors.ink2)
                    .frame(width: 32, height: 32)
                    .background(MobileColors.surface2)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Localization.t("Close"))
        }
    }
}

private struct MobileSheetInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(MobileColors.ink2)
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(MobileColors.ink)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .background(MobileColors.surface2)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct MobileStorageSheet: View {
    @ObservedObject var model: FileTransferViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MobileSheetHeader(title: Localization.t("Inbox and cache"), onClose: { dismiss() })
                MobileCard(padding: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Localization.format("Used {0}", mobileBytes(model.cacheBytes)))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundColor(MobileColors.ink)
                        Text(Localization.t("Cached received files stored on this iPhone."))
                            .font(.system(size: 13))
                            .foregroundColor(MobileColors.ink2)
                    }
                }
                MobileSheetInfoRow(title: Localization.t("Retention"), value: Localization.t("Set by the sending computer (7 days by default)"))
                MobileSheetInfoRow(title: Localization.t("Inbox entries"), value: Localization.format("{0} entries", String(model.records.count)))
                MobileButton(title: Localization.t("Clean expired cache"), compact: false) {
                    model.cleanExpiredCache()
                }
                if !model.message.isEmpty {
                    MobileInfoBanner(text: model.message)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .background(MobileColors.surface.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .onAppear { model.refreshCacheUsage() }
    }
}

private struct MobileAdvancedSheet: View {
    @ObservedObject var model: FileTransferViewModel
    let deviceName: String
    let version: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                MobileSheetHeader(title: Localization.t("Advanced settings"), onClose: { dismiss() })
                Text(Localization.t("These values come from the transfer rules and are read-only. The computer sending files decides whether a file arrives now or waits for you to tap Download."))
                    .font(.system(size: 13))
                    .foregroundColor(MobileColors.ink2)
                MobileSheetInfoRow(
                    title: Localization.t("Direct receive range"),
                    value: Localization.format("Up to {0}", mobileBytes(FileTransferFilterRules.defaultAutoCacheMaxBytes))
                )
                MobileSheetInfoRow(
                    title: Localization.t("Larger files"),
                    value: Localization.t("Wait in the inbox until you tap Download")
                )
                MobileSheetInfoRow(
                    title: Localization.t("Blocked extensions"),
                    value: FileTransferFilterRules.defaultBlockedExtensions.joined(separator: ", ")
                )
                MobileSheetInfoRow(
                    title: Localization.t("Listening port"),
                    value: model.listeningPort.map { String($0) } ?? Localization.t("Not receiving")
                )
                MobileSheetInfoRow(
                    title: Localization.t("Network discovery"),
                    value: Localization.t("On while Paxclip is in front")
                )
                MobileSheetInfoRow(title: Localization.t("Visible to other devices as"), value: deviceName)
                MobileSheetInfoRow(title: Localization.t("Version"), value: version)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 26)
        }
        .background(MobileColors.surface.ignoresSafeArea())
        .presentationDetents([.medium, .large])
    }
}