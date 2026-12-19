import QuickLook
import SwiftUI
import UIKit

@MainActor
final class FileTransferViewModel: ObservableObject {
    @Published var records: [FileTransferClipRecord] = []
    @Published var devices: [FileTransferPairedDevice] = []
    @Published var statusLine = ""
    @Published var localAddress = ""
    @Published var listeningPort: UInt16?
    @Published var pairingCode = ""
    @Published var enabled: Bool
    @Published var autoReceive: Bool
    @Published var pendingRequest: FileTransferPairRequest?
    @Published var busyClipID: String?
    @Published var message = ""
    @Published var progressBytes: [String: Int64] = [:]
    @Published var cacheBytes: Int64 = 0

    let service: FileTransferReceiverService

    init(deviceName: String) {
        let defaults = UserDefaults.standard
        let savedEnabled = defaults.object(forKey: "fileTransferEnabled") as? Bool ?? true
        let savedAutoReceive = defaults.object(forKey: "fileTransferAutoReceive") as? Bool ?? true
        enabled = savedEnabled
        autoReceive = savedAutoReceive
        service = FileTransferReceiverService(deviceNameProvider: { deviceName })
        service.onChanged = { [weak self] in
            Task { @MainActor in self?.reload() }
        }
        service.apply(enabled: savedEnabled, autoReceive: savedAutoReceive)
        reload()
    }

    func reload() {
        records = service.clipRecords()
        devices = service.pairedDevices()
        localAddress = service.localAddress()
        listeningPort = service.currentPort()
        pendingRequest = service.pendingPairRequest()
        let code = service.currentPairingCode()
        if !code.isEmpty { pairingCode = code } else if pairingCodeExpired { pairingCode = "" }
        var progress: [String: Int64] = [:]
        for record in records {
            progress[record.clipID] = service.progressBytes(for: record.clipID)
        }
        progressBytes = progress
        statusLine = makeStatusLine()
    }

    private var pairingCodeCreatedAt = Date.distantPast
    private var pairingCodeExpired: Bool {
        Date().timeIntervalSince(pairingCodeCreatedAt) > 65
    }

    private func makeStatusLine() -> String {
        if !enabled {
            return Localization.t("Receiving files is off.")
        }
        if let listeningPort {
            let address = localAddress.isEmpty ? Localization.t("unavailable") : localAddress
            return Localization.format("Listening on {0}:{1}. {2} paired device(s).", address, String(listeningPort), String(devices.count))
        }
        return Localization.t("Starting the local-network listener…")
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "fileTransferEnabled")
        service.apply(enabled: on, autoReceive: autoReceive)
        reload()
    }

    func setAutoReceive(_ on: Bool) {
        autoReceive = on
        UserDefaults.standard.set(on, forKey: "fileTransferAutoReceive")
        service.apply(enabled: enabled, autoReceive: on)
        reload()
    }

    func createPairingCode() {
        if let code = service.beginPairingCode() {
            pairingCode = code
            pairingCodeCreatedAt = Date()
            message = Localization.t("Enter this code on the other device together with the address and port shown here.")
        } else {
            message = Localization.t("Paxclip could not start the listener for pairing.")
        }
        reload()
    }

    func resolvePairing(_ approved: Bool) {
        service.resolvePendingPairRequest(approved)
        pendingRequest = nil
        reload()
    }

    func download(_ record: FileTransferClipRecord) {
        guard busyClipID == nil else { return }
        busyClipID = record.clipID
        message = Localization.t("Downloading…")
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.service.pullClip(clipID: record.clipID)
            self.busyClipID = nil
            if result.succeeded {
                self.message = Localization.format("Downloaded {0} file(s).", String(result.cachedPaths.count))
            } else {
                let detail = result.message.isEmpty ? result.reason : result.message
                self.message = Localization.format("Could not download this clip: {0}", detail)
            }
            self.reload()
        }
    }

    func remove(_ record: FileTransferClipRecord) {
        _ = service.removeClip(clipID: record.clipID)
        reload()
    }

    /// Deletes the clip's cached files and removes its record from the inbox.
    func removeClip(_ record: FileTransferClipRecord) {
        _ = service.removeRecord(clipID: record.clipID)
        message = Localization.t("Removed from the inbox.")
        reload()
        refreshCacheUsage()
    }

    func refreshCacheUsage() {
        cacheBytes = service.cacheBytes()
    }

    func cleanExpiredCache() {
        let before = service.cacheBytes()
        service.pruneExpiredCache()
        let after = service.cacheBytes()
        cacheBytes = after
        let freed = max(0, before - after)
        message = freed > 0
            ? Localization.format(
                "Cleaned expired files and freed {0}.",
                FileTransferClipStates.formatSize(freed, localize: { Localization.t($0) })
            )
            : Localization.t("Nothing expired to clean.")
        reload()
    }

    func forget(_ device: FileTransferPairedDevice) {
        service.forgetDevice(deviceID: device.deviceID)
        reload()
    }
}

struct FileTransferCrossDeviceView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: FileTransferViewModel
    @State private var shareURLs: [URL]?
    @State private var exportURLs: [URL]?
    @State private var previewURL: URL?
    @State private var pendingRemove: FileTransferClipRecord?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(deviceName: String) {
        _model = StateObject(wrappedValue: FileTransferViewModel(deviceName: deviceName))
    }

    var body: some View {
        NavigationStack {
            List {
                settingsSection
                pairingSection
                devicesSection
                inboxSection
            }
            .navigationTitle("Cross-device Files")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onReceive(timer) { _ in model.reload() }
            .alert("Pairing Request", isPresented: Binding(
                get: { model.pendingRequest != nil },
                set: { if !$0, model.pendingRequest != nil { model.resolvePairing(false) } }
            )) {
                Button("Approve") { model.resolvePairing(true) }
                Button("Decline", role: .cancel) { model.resolvePairing(false) }
            } message: {
                if let request = model.pendingRequest {
                    Text(Localization.format("{0} at {1} wants to pair with this iPhone. Certificate pin: {2}…", request.deviceName, request.address, String(request.certificatePin.prefix(8))))
                }
            }
            .alert("Remove from Cache?", isPresented: Binding(
                get: { pendingRemove != nil },
                set: { if !$0 { pendingRemove = nil } }
            )) {
                Button("Remove from Cache", role: .destructive) {
                    if let record = pendingRemove { model.remove(record) }
                    pendingRemove = nil
                }
                Button("Cancel", role: .cancel) { pendingRemove = nil }
            } message: {
                Text("The files are deleted from the Paxclip cache. The list keeps a record showing they were cleared.")
            }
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
        }
    }

    private var settingsSection: some View {
        Section("Cross-device file clipboard") {
            Toggle("Receive files from paired devices", isOn: Binding(
                get: { model.enabled },
                set: { model.setEnabled($0) }
            ))
            Toggle("Accept announcements automatically", isOn: Binding(
                get: { model.autoReceive },
                set: { model.setAutoReceive($0) }
            ))
            .disabled(!model.enabled)
            Text(model.statusLine)
                .font(.footnote)
                .foregroundColor(.secondary)
            if !model.message.isEmpty {
                Text(model.message)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Text("Files stay in Paxclip's private cache until you save or share them. Paxclip never pretends iOS can paste files directly.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private var pairingSection: some View {
        Section("Pair a device") {
            if model.pairingCode.isEmpty {
                Button("Create Pairing Code") { model.createPairingCode() }
            } else {
                Text(model.pairingCode)
                    .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityLabel(Localization.format("Pairing code {0}", model.pairingCode))
                if let port = model.listeningPort {
                    Text(Localization.format("Enter {0} and port {1} on the other device together with this code.", model.localAddress.isEmpty ? "this iPhone's address" : model.localAddress, String(port)))
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
                Button("Create a New Code") { model.createPairingCode() }
            }
        }
    }

    private var devicesSection: some View {
        Section("Paired devices") {
            if model.devices.isEmpty {
                Text("No paired devices yet.")
                    .foregroundColor(.secondary)
            }
            ForEach(model.devices, id: \.deviceID) { device in
                HStack {
                    VStack(alignment: .leading) {
                        Text(device.name.isEmpty ? device.deviceID : device.name)
                        Text(device.address.isEmpty ? Localization.t("Address unknown") : "\(device.address):\(device.port)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button("Forget") { model.forget(device) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    private var inboxSection: some View {
        Section("Received files") {
            if model.records.isEmpty {
                Text("No cross-device files yet. Copy a file on a paired device, or wait for one to arrive.")
                    .foregroundColor(.secondary)
            }
            ForEach(model.records, id: \.clipID) { record in
                FileTransferClipRow(
                    record: record,
                    busy: model.busyClipID == record.clipID,
                    progress: model.progressBytes[record.clipID],
                    onDownload: { model.download(record) },
                    onSave: { exportURLs = existing(record.cachedPaths) },
                    onShare: { shareURLs = existing(record.cachedPaths) },
                    onOpen: { previewURL = existing(record.cachedPaths).first },
                    onRemove: { pendingRemove = record }
                )
            }
        }
    }

    private func existing(_ paths: [String]) -> [URL] {
        paths.filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}

struct FileTransferSharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
}

private struct FileTransferClipRow: View {
    let record: FileTransferClipRecord
    let busy: Bool
    let progress: Int64?
    let onDownload: () -> Void
    let onSave: () -> Void
    let onShare: () -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void

    private var displayState: String {
        FileTransferClipStates.displayState(for: record)
    }

    private var title: String {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.headline)
                Spacer()
                Text(FileTransferClipStates.label(displayState, localize: { Localization.t($0) }))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(Localization.format("From {0} · {1} · {2}", record.sourceDeviceName, String(record.totalFiles), FileTransferClipStates.formatSize(record.totalBytes, localize: { Localization.t($0) })))
                .font(.footnote)
                .foregroundColor(.secondary)
            Text(FileTransferClipStates.describe(displayState, fileCount: record.totalFiles, totalBytes: record.totalBytes, localize: { Localization.t($0) }))
                .font(.footnote)
                .foregroundColor(.secondary)
            if let progress, busy, progress > 0 {
                ProgressView(value: Double(min(progress, max(1, record.totalBytes))), total: Double(max(1, record.totalBytes)))
            }
            if !record.errorMessage.isEmpty {
                Text(record.errorMessage)
                    .font(.footnote)
                    .foregroundColor(.red)
            }
            HStack(spacing: 12) {
                if FileTransferClipStates.canDownload(displayState) || FileTransferClipStates.canRetry(displayState) {
                    Button(displayState == FileTransferClipStates.failed ? "Retry" : "Download") { onDownload() }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                }
                if FileTransferClipStates.canCopy(displayState) {
                    Button("Save to Files") { onSave() }
                    Button("Share") { onShare() }
                    Button("Open") { onOpen() }
                }
                if FileTransferClipStates.canRemove(displayState) {
                    Button("Remove", role: .destructive) { onRemove() }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

struct FileTransferActivitySheet: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

struct FileTransferExportPicker: UIViewControllerRepresentable {
    let urls: [URL]

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: urls, asCopy: true)
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}

struct FileTransferQuickLook: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}
