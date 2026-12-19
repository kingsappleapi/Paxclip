import Foundation
import Network
import Security
import UIKit

/// The iOS receiver side of Paxclip's cross-device file clipboard: local-network TLS listener,
/// paired-device trust store, v3 metadata announcements and on-demand pulls, plus the v1 push path
/// used for auto-cached small files. iOS cannot put files on the system pasteboard, so every cached
/// clip stays in the app's inbox for Save to Files, Share or Quick Look.
final class FileTransferReceiverService: @unchecked Sendable {
    struct Configuration: Sendable, Equatable {
        var enabled: Bool = false
        var autoReceive: Bool = true
    }

    private final class PinBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = ""
        var pin: String {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    var onChanged: (@Sendable () -> Void)?

    private let dataDirectory: URL
    let cacheRoot: URL
    private let deviceNameProvider: @Sendable () -> String
    private let queue = DispatchQueue(label: "app.paxclip.ios.filetransfer")
    private let lock = NSLock()
    private let identityStore = FileTransferKeychainStore()

    private var configuration = Configuration()
    private var identity: FileTransferIdentity?
    private var trustStore: FileTransferTrustStore?
    private var inbox: FileTransferClipStore?
    private var listener: FileTransferListener?
    private var listenerPort: UInt16?
    private var pairingWindow: FileTransferPairingWindow?
    private var pendingApprovalContinuation: CheckedContinuation<Bool, Never>?
    private var pendingRequest: FileTransferPairRequest?
    private var lastError = ""
    private var progress: [String: Int64] = [:]

    init(dataDirectory: URL? = nil, cacheRoot: URL? = nil, deviceNameProvider: @escaping @Sendable () -> String) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.dataDirectory = dataDirectory ?? base.appendingPathComponent("PaxclipFileTransfer", isDirectory: true)
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? base
        self.cacheRoot = cacheRoot ?? documents.appendingPathComponent("PaxclipFileCache", isDirectory: true)
        self.deviceNameProvider = deviceNameProvider
        queue.sync { self.bootstrapLedgersLocked() }
    }

    // MARK: - State access

    func apply(enabled: Bool, autoReceive: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.configuration = Configuration(enabled: enabled, autoReceive: autoReceive)
            if enabled {
                self.startListeningLocked()
            } else {
                self.stopListeningLocked()
            }
            self.notifyChange()
        }
    }

    func currentPort() -> UInt16? {
        queue.sync { listenerPort }
    }

    func localAddress() -> String {
        FileTransferNetworkAddresses.primaryIPv4() ?? ""
    }

    func lastErrorMessage() -> String {
        withLock { lastError }
    }

    func pairedDevices() -> [FileTransferPairedDevice] {
        queue.sync { trustStore?.snapshot() ?? [] }
    }

    func forgetDevice(deviceID: String) {
        queue.sync {
            _ = try? trustStore?.remove(deviceID: deviceID)
        }
        notifyChange()
    }

    func clipRecords() -> [FileTransferClipRecord] {
        queue.sync { [weak self] in
            guard let self else { return [] }
            self.refreshLedgersLocked()
            return self.inbox?.snapshot() ?? []
        }
    }

    func progressBytes(for clipID: String) -> Int64 {
        withLock { progress[clipID] ?? 0 }
    }

    // MARK: - Pairing

    /// Creates a fresh six-digit code and returns it together with the current listening port.
    func beginPairingCode() -> String? {
        let code: String? = queue.sync {
            bootstrapIdentityLocked()
            startListeningLocked()
            let window = FileTransferPairingWindow()
            pairingWindow = window
            return window.code
        }
        notifyChange()
        return code
    }

    func endPairingCode() {
        queue.sync { pairingWindow = nil }
    }

    func currentPairingCode() -> String {
        queue.sync { (pairingWindow?.isOpen() ?? false) ? pairingWindow?.code ?? "" : "" }
    }

    func pendingPairRequest() -> FileTransferPairRequest? {
        withLock { pendingRequest }
    }

    func resolvePendingPairRequest(_ approved: Bool) {
        let continuation = withLock { () -> CheckedContinuation<Bool, Never>? in
            let current = pendingApprovalContinuation
            pendingApprovalContinuation = nil
            pendingRequest = nil
            return current
        }
        continuation?.resume(returning: approved)
        notifyChange()
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: - Infrastructure

    private func bootstrapLedgersLocked() {
        if trustStore == nil {
            trustStore = FileTransferTrustStore(directory: dataDirectory)
        }
        if inbox == nil {
            inbox = FileTransferClipStore(
                filePath: dataDirectory.appendingPathComponent("file-clips.json").path,
                keepSourcePaths: false
            )
        }
    }

    private func bootstrapIdentityLocked() {
        bootstrapLedgersLocked()
        if identity == nil {
            do {
                try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
                let name = deviceNameProvider().trimmingCharacters(in: .whitespacesAndNewlines)
                identity = try FileTransferIdentity.loadOrCreate(
                    directory: dataDirectory.appendingPathComponent(FileTransferIdentity.identityFolderName, isDirectory: true),
                    deviceName: name.isEmpty ? "iPhone" : name,
                    machine: "iPhone",
                    store: identityStore
                )
            } catch {
                setLastError("Paxclip could not create its file-transfer identity: \(error.localizedDescription)")
            }
        }
    }

    private func startListeningLocked() {
        bootstrapIdentityLocked()
        guard listener == nil, let identity, let secIdentity = identity.secIdentity else { return }
        let pinBox = PinBox()
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity,
            pinnedPeer: nil,
            requireClientCertificate: true,
            onPeerPin: { pinBox.pin = $0 }
        )
        let safeName = Self.safeInstanceName(identity.name)
        let txt: [String: String] = [
            "v": FileTransferProtocol.protocolID,
            "id": identity.deviceID,
            "name": safeName,
            "cap": ([FileTransferProtocol.capabilityOffer] + FileTransferProtocol.capabilitiesV3).joined(separator: ","),
            "v3": "1",
            "pin": identity.pin.lowercased()
        ]
        do {
            let created = try FileTransferListener(
                port: 0,
                policy: policy,
                bonjourName: safeName,
                bonjourTXT: txt
            )
            created.onConnection = { [weak self] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                self.handleInbound(connection, pinBox: pinBox)
            }
            created.onReady = { [weak self] port in
                guard let self else { return }
                self.queue.async {
                    self.listenerPort = port
                    self.notifyChange()
                }
            }
            created.start()
            listener = created
        } catch {
            setLastError("Paxclip could not start receiving files: \(error.localizedDescription)")
        }
    }

    private func stopListeningLocked() {
        listener?.cancel()
        listener = nil
        listenerPort = nil
    }

    private func refreshLedgersLocked(now: Int64 = FileTransferProtocol.nowUnixMs()) {
        guard let inbox else { return }
        var changed = inbox.expire(nowUnixMs: now)
        for var record in inbox.snapshot() where record.state == FileTransferClipRecord.stateCached {
            let present = record.cachedPaths.contains { FileManager.default.fileExists(atPath: $0) }
            if !present {
                record.state = FileTransferClipRecord.stateCleaned
                record.cachedPaths = []
                inbox.upsert(record)
                changed += 1
            }
        }
        if changed > 0 { try? inbox.save() }
    }

    private func setLastError(_ message: String) {
        withLock { lastError = message }
    }

    private func notifyChange() {
        onChanged?()
    }

    private static func safeInstanceName(_ value: String) -> String {
        var safe = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if safe.isEmpty { safe = "iPhone" }
        for character in [".", "\\", "/"] {
            safe = safe.replacingOccurrences(of: character, with: "-")
        }
        if safe.count > 48 { safe = String(safe.prefix(48)) }
        return safe
    }

    // MARK: - Inbound routing

    private func handleInbound(_ connection: FileTransferConnection, pinBox: PinBox) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.processInbound(connection, pinBox: pinBox)
        }
    }

    private func processInbound(_ connection: FileTransferConnection, pinBox: PinBox) async {
        defer { connection.cancel() }
        do {
            try await connection.startAsync()
            guard let first = try await connection.readFrameAsync(), first.type == FileTransferFrameType.hello else {
                try? await sendHelloAckRefusal(connection, mode: "transfer", reason: "hello_missing", message: "The connecting device did not identify itself.")
                return
            }
            let hello = try FileTransferControl.decode(FTHello.self, from: first)
            let peerPin = pinBox.pin
            switch hello.mode {
            case "pair", "pair_request":
                try await acceptPairing(connection, first: first, hello: hello, peerPin: peerPin)
            case FileTransferProtocol.modeClipMeta:
                try await acceptClipMeta(connection, hello: hello, peerPin: peerPin)
            case "transfer":
                try await receiveV1Push(connection, first: first, hello: hello, peerPin: peerPin)
            default:
                try await sendHelloAckRefusal(connection, mode: hello.mode, reason: "mode_not_supported", message: "This iPhone only receives clip announcements and pushed files.")
            }
        } catch {
            setLastError("Inbound connection failed: \(error.localizedDescription)")
            notifyChange()
        }
    }

    private func sendHelloAckRefusal(
        _ connection: FileTransferConnection,
        mode: String,
        reason: String,
        message: String,
        protocolID: String = FileTransferProtocol.protocolID
    ) async throws {
        let ack = FTHelloAck(mode: mode, ok: false, reason: reason, message: message, protocolID: protocolID)
        try await connection.sendAsync(try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack))
    }

    // MARK: - Pairing inbound

    private func acceptPairing(
        _ connection: FileTransferConnection,
        first: FileTransferFrame,
        hello: FTHello,
        peerPin: String
    ) async throws {
        let flow: FTPairingFlow = hello.mode == "pair_request" ? .request : .code
        let local: FTPairingEndpointIdentity = queue.sync {
            bootstrapIdentityLocked()
            guard let identity else { return FTPairingEndpointIdentity(pin: "", name: "iPhone") }
            return FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        }
        guard !local.pin.isEmpty else {
            try await sendHelloAckRefusal(connection, mode: hello.mode, reason: "receive_disabled", message: "This iPhone is not ready to pair.")
            return
        }
        var code = ""
        if flow == .code {
            let state: (open: Bool, code: String) = queue.sync {
                (pairingWindow?.isOpen() ?? false, pairingWindow?.code ?? "")
            }
            guard state.open else {
                try await sendHelloAckRefusal(connection, mode: "pair", reason: "pairing_closed", message: "Start pairing on this iPhone first, then enter the code it shows.")
                return
            }
            code = state.code
        }
        let alreadyPaired = queue.sync { trustStore?.findByPin(peerPin) != nil }
        var approved = true
        if flow == .request, !alreadyPaired {
            let request = FileTransferPairRequest(
                deviceID: FileTransferCertificate.deviceID(forPin: peerPin),
                deviceName: hello.deviceName,
                address: connection.remoteAddress,
                certificatePin: peerPin
            )
            approved = await askPairApproval(request)
        }
        let acceptor = FTPairingAcceptor(
            flow: flow,
            local: local,
            code: code,
            alreadyPaired: { _ in alreadyPaired },
            approve: { _ in approved }
        )
        var current = first
        while acceptor.result == nil {
            for reply in try acceptor.handle(current, peerPin: peerPin, peerAddress: connection.remoteAddress) {
                try await connection.sendAsync(reply)
            }
            if acceptor.result != nil { break }
            guard let next = try await connection.readFrameAsync() else { break }
            current = next
        }
        if let result = acceptor.result {
            finishPairing(result, address: connection.remoteAddress)
        }
    }

    private func askPairApproval(_ request: FileTransferPairRequest) async -> Bool {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            withLock {
                pendingApprovalContinuation = continuation
                pendingRequest = request
            }
            notifyChange()
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                self?.resolvePendingPairRequest(false)
            }
        }
        return result
    }

    private func finishPairing(_ result: FTPairingResult, address: String) {
        guard result.succeeded else {
            setLastError(result.message.isEmpty ? result.reason : result.message)
            notifyChange()
            return
        }
        queue.sync {
            bootstrapLedgersLocked()
            _ = try? trustStore?.upsert(
                pin: result.peerPin,
                deviceID: result.peerDeviceID,
                name: result.peerName,
                address: address,
                port: result.peerPort
            )
            pairingWindow = nil
        }
        notifyChange()
    }

    // MARK: - v3 clip_meta inbound

    private func acceptClipMeta(
        _ connection: FileTransferConnection,
        hello: FTHello,
        peerPin: String
    ) async throws {
        guard hello.protocolID == FileTransferProtocol.protocolIDV3 else {
            try await sendHelloAckRefusal(connection, mode: FileTransferProtocol.modeClipMeta, reason: "unsupported_protocol", message: "The connecting device used an unsupported protocol version.", protocolID: FileTransferProtocol.protocolIDV3)
            return
        }
        let state: (identity: FileTransferIdentity?, trust: FileTransferTrustStore?, inbox: FileTransferClipStore?, config: Configuration) = queue.sync {
            bootstrapIdentityLocked()
            return (identity, trustStore, inbox, configuration)
        }
        guard state.trust?.findByPin(peerPin) != nil else {
            try await sendHelloAckRefusal(connection, mode: FileTransferProtocol.modeClipMeta, reason: "pair_required", message: "This iPhone is not paired with Paxclip on that device.", protocolID: FileTransferProtocol.protocolIDV3)
            return
        }
        guard state.config.enabled, state.config.autoReceive else {
            try await sendHelloAckRefusal(connection, mode: FileTransferProtocol.modeClipMeta, reason: "receive_disabled", message: "Receiving files is turned off on this iPhone.", protocolID: FileTransferProtocol.protocolIDV3)
            return
        }
        guard let identity = state.identity, let inbox = state.inbox else {
            try await sendHelloAckRefusal(connection, mode: FileTransferProtocol.modeClipMeta, reason: "clipboard_unavailable", message: "This iPhone cannot store the announcement right now.", protocolID: FileTransferProtocol.protocolIDV3)
            return
        }
        let certificateDeviceID = FileTransferCertificate.deviceID(forPin: peerPin)
        if !hello.deviceID.isEmpty, hello.deviceID.caseInsensitiveCompare(certificateDeviceID) != .orderedSame {
            try await sendHelloAckRefusal(connection, mode: FileTransferProtocol.modeClipMeta, reason: "device_mismatch", message: "The sender's identity does not match its certificate.", protocolID: FileTransferProtocol.protocolIDV3)
            return
        }
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        try await connection.sendAsync(try FileTransferControl.frame(
            type: FileTransferFrameType.helloAck,
            ftV3HelloAckOK(mode: FileTransferProtocol.modeClipMeta, local: local)
        ))
        guard let frame = try await connection.readFrameAsync(), frame.type == FileTransferFrameType.clipMeta else {
            try await sendError(connection, "clip_meta_missing", "The other device did not describe the clip.")
            return
        }
        let meta: FileTransferClipMeta
        do {
            meta = try FileTransferClipMeta.parse(frame.payloadText)
        } catch {
            let reason = (error as? FileTransferProtocolError)?.reason ?? "meta_invalid"
            try await sendClipMetaAck(connection, clipID: "", accepted: false, alreadyCached: false, reason: reason, message: "The clip announcement could not be read.")
            return
        }
        let now = FileTransferProtocol.nowUnixMs()
        if let refusal = meta.validate(limits: FileTransferLimits(), nowUnixMs: now) {
            try await sendClipMetaAck(connection, clipID: meta.clipID, accepted: false, alreadyCached: false, reason: refusal.reason, message: refusal.message)
            return
        }
        if !meta.sourceDeviceID.isEmpty, meta.sourceDeviceID.caseInsensitiveCompare(hello.deviceID) != .orderedSame {
            try await sendClipMetaAck(connection, clipID: meta.clipID, accepted: false, alreadyCached: false, reason: "device_mismatch", message: "The clip was announced by a device other than the one connected.")
            return
        }
        if let existing = inbox.find(meta.clipID),
           existing.state == FileTransferClipRecord.stateCached || existing.state == FileTransferClipRecord.stateWaitingDownload {
            try await sendClipMetaAck(connection, clipID: meta.clipID, accepted: true, alreadyCached: true, reason: nil, message: nil)
            return
        }
        var record = FileTransferClipRecord.fromMeta(meta, sourceDeviceName: hello.deviceName, state: FileTransferClipRecord.stateWaitingDownload)
        if record.sourceDeviceName.isEmpty { record.sourceDeviceName = certificateDeviceID }
        inbox.upsert(record)
        do {
            try inbox.save()
        } catch {
            try await sendClipMetaAck(connection, clipID: meta.clipID, accepted: false, alreadyCached: false, reason: "clipboard_unavailable", message: "This iPhone cannot store the announcement right now.")
            return
        }
        if let listenPort = hello.listenPort, listenPort > 0 {
            queue.sync {
                _ = try? trustStore?.noteAddress(
                    deviceID: certificateDeviceID,
                    address: connection.remoteAddress,
                    port: listenPort
                )
            }
        }
        try await sendClipMetaAck(connection, clipID: meta.clipID, accepted: true, alreadyCached: false, reason: nil, message: nil)
        notifyChange()
    }

    private func sendClipMetaAck(
        _ connection: FileTransferConnection,
        clipID: String,
        accepted: Bool,
        alreadyCached: Bool,
        reason: String?,
        message: String?
    ) async throws {
        let ack = FTClipMetaAck(clipID: clipID, accepted: accepted, alreadyCached: alreadyCached, reason: reason, message: message)
        try await connection.sendAsync(try FileTransferV3JSON.frame(type: FileTransferFrameType.clipMetaAck, ack))
    }

    private func sendError(_ connection: FileTransferConnection, _ reason: String, _ message: String) async throws {
        try await connection.sendAsync(try FileTransferV3JSON.frame(
            type: FileTransferFrameType.errorFrame,
            FTErrorFrame(reason: reason, message: message)
        ))
    }

    // MARK: - v1 push inbound (auto-cache small files)

    private func receiveV1Push(
        _ connection: FileTransferConnection,
        first frame: FileTransferFrame,
        hello: FTHello,
        peerPin: String
    ) async throws {
        let state: (identity: FileTransferIdentity?, trust: FileTransferTrustStore?, inbox: FileTransferClipStore?, config: Configuration) = queue.sync {
            bootstrapIdentityLocked()
            return (identity, trustStore, inbox, configuration)
        }
        guard state.trust?.findByPin(peerPin) != nil else {
            try await sendHelloAckRefusal(connection, mode: "transfer", reason: "pair_required", message: "This iPhone is not paired with Paxclip on that device.")
            return
        }
        guard state.config.enabled, state.config.autoReceive, let identity = state.identity, let inbox = state.inbox else {
            try await sendHelloAckRefusal(connection, mode: "transfer", reason: "receive_disabled", message: "Receiving files is turned off on this iPhone.")
            return
        }
        let certificateDeviceID = FileTransferCertificate.deviceID(forPin: peerPin)
        if !hello.deviceID.isEmpty, hello.deviceID.caseInsensitiveCompare(certificateDeviceID) != .orderedSame {
            try await sendHelloAckRefusal(connection, mode: "transfer", reason: "device_mismatch", message: "The sender's identity does not match its certificate.")
            return
        }
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        try await connection.sendAsync(try FileTransferControl.frame(
            type: FileTransferFrameType.helloAck,
            FTHelloAck(mode: "transfer", ok: true, deviceID: local.deviceID, deviceName: local.name)
        ))
        guard let manifestFrame = try await connection.readFrameAsync(),
              manifestFrame.type == FileTransferFrameType.manifest else {
            try await sendError(connection, "manifest_missing", "The sender did not provide a file list.")
            return
        }
        let manifest: FileTransferManifest
        do {
            manifest = try FileTransferManifest.parse(manifestFrame.payloadText)
        } catch {
            try await sendManifestRefusal(connection, transferID: "", reason: "manifest_invalid", message: "The file list was unreadable.")
            return
        }
        if manifest.payload != FileTransferProtocol.payloadFiles {
            try await sendManifestRefusal(connection, transferID: manifest.transferID, reason: "payload_not_supported", message: "This iPhone receives files only.")
            return
        }
        if let failure = manifest.validate(limits: FileTransferLimits(), allowExpired: false) {
            try await sendManifestRefusal(connection, transferID: manifest.transferID, reason: failure.reason, message: failure.message)
            return
        }
        let transferID = Self.safeTransferID(manifest.transferID)
        let incoming = cacheRoot.appendingPathComponent("incoming", isDirectory: true)
            .appendingPathComponent(transferID, isDirectory: true)
        let clipFolder = cacheRoot.appendingPathComponent("clips", isDirectory: true)
            .appendingPathComponent(transferID, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: clipFolder, withIntermediateDirectories: true)
        } catch {
            try await sendManifestRefusal(connection, transferID: manifest.transferID, reason: "cache_unavailable", message: "Paxclip could not prepare its receive folder.")
            return
        }
        let result = FTManifestResult(accepted: true, transferID: manifest.transferID, received: [])
        try await connection.sendAsync(try FileTransferControl.frame(type: FileTransferFrameType.manifestResult, result))
        try await connection.sendAsync(try FileTransferControl.frame(
            type: FileTransferFrameType.taskState,
            FTTaskState(transferID: manifest.transferID, state: .accepted)
        ))

        var handles: [Int: FileHandle] = [:]
        var completed = Set<Int>()
        var cachedPaths: [String] = []
        defer {
            for handle in handles.values { try? handle.close() }
        }
        while true {
            guard let frame = try await connection.readFrameAsync() else { return }
            if frame.type == FileTransferFrameType.ping {
                try await connection.sendAsync(try FileTransferControl.frame(type: FileTransferFrameType.pong, FTEmptyPayload()))
                continue
            }
            if frame.type == FileTransferFrameType.pong || frame.type == FileTransferFrameType.taskState {
                continue
            }
            if frame.type == FileTransferFrameType.cancel {
                return
            }
            if frame.type == FileTransferFrameType.chunkData {
                guard let chunk = try? FileTransferFrames.parseChunk(frame),
                      Int(chunk.entryIndex) >= 0, Int(chunk.entryIndex) < manifest.entries.count,
                      chunk.data.count == chunk.length,
                      FileTransferHashing.constantTimeEquals(FileTransferHashing.sha256(chunk.data), chunk.digest) else {
                    try await connection.sendAsync(try FileTransferControl.frame(
                        type: FileTransferFrameType.chunkResult,
                        FTChunkResult(entry: 0, chunk: 0, ok: false, reason: "chunk_digest_mismatch", message: "A file chunk failed its integrity check.")
                    ))
                    return
                }
                let entryIndex = Int(chunk.entryIndex)
                let chunkIndex = Int(chunk.chunkIndex)
                let part = incoming.appendingPathComponent("\(entryIndex).clipvault-part")
                do {
                    let handle: FileHandle
                    if let existing = handles[entryIndex] {
                        handle = existing
                    } else {
                        if !FileManager.default.fileExists(atPath: part.path) {
                            FileManager.default.createFile(atPath: part.path, contents: nil)
                        }
                        handle = try FileHandle(forWritingTo: part)
                        handles[entryIndex] = handle
                    }
                    let offset = UInt64(chunkIndex) * UInt64(manifest.chunkSize)
                    try handle.seek(toOffset: offset)
                    try handle.write(contentsOf: chunk.data)
                    try handle.synchronize()
                } catch {
                    try await connection.sendAsync(try FileTransferControl.frame(
                        type: FileTransferFrameType.chunkResult,
                        FTChunkResult(entry: entryIndex, chunk: chunkIndex, ok: false, reason: "cache_write_failed", message: "The received chunk could not be written.")
                    ))
                    return
                }
                try await connection.sendAsync(try FileTransferControl.frame(
                    type: FileTransferFrameType.chunkResult,
                    FTChunkResult(entry: entryIndex, chunk: chunkIndex, ok: true)
                ))
                continue
            }
            if frame.type == FileTransferFrameType.entryComplete {
                let notice = try FileTransferControl.decode(FTEntryComplete.self, from: frame)
                guard notice.entry >= 0, notice.entry < manifest.entries.count else {
                    try await sendError(connection, "entry_malformed", "The sender ended an unknown file.")
                    return
                }
                let entry = manifest.entries[notice.entry]
                if entry.isDirectory {
                    if let final = try? FileTransferPathPolicy.combine(root: clipFolder.path, relativePath: entry.relativePath) {
                        try? FileManager.default.createDirectory(atPath: final, withIntermediateDirectories: true)
                    }
                    completed.insert(notice.entry)
                } else {
                    let part = incoming.appendingPathComponent("\(notice.entry).clipvault-part")
                    try? handles[notice.entry]?.close()
                    handles.removeValue(forKey: notice.entry)
                    guard FileManager.default.fileExists(atPath: part.path),
                          let hashed = try? FileTransferHashing.hashFileHex(part),
                          hashed.bytesRead == entry.size,
                          hashed.digest == entry.sha256,
                          let final = try? FileTransferPathPolicy.combine(root: clipFolder.path, relativePath: entry.relativePath) else {
                        try await connection.sendAsync(try FileTransferControl.frame(
                            type: FileTransferFrameType.entryComplete,
                            FTEntryComplete(entry: notice.entry, ok: false, reason: "file_digest_mismatch", message: "A received file failed its integrity check.")
                        ))
                        try await connection.sendAsync(try FileTransferControl.frame(
                            type: FileTransferFrameType.taskState,
                            FTTaskState(transferID: manifest.transferID, state: .failed, reason: "file_digest_mismatch")
                        ))
                        return
                    }
                    do {
                        let parent = (final as NSString).deletingLastPathComponent
                        if !parent.isEmpty {
                            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
                        }
                        if FileManager.default.fileExists(atPath: final) {
                            try FileManager.default.removeItem(atPath: final)
                        }
                        try FileManager.default.moveItem(atPath: part.path, toPath: final)
                    } catch {
                        try await connection.sendAsync(try FileTransferControl.frame(
                            type: FileTransferFrameType.entryComplete,
                            FTEntryComplete(entry: notice.entry, ok: false, reason: "commit_failed", message: "Paxclip could not save a received file.")
                        ))
                        return
                    }
                    cachedPaths.append(final)
                    completed.insert(notice.entry)
                }
                try await connection.sendAsync(try FileTransferControl.frame(
                    type: FileTransferFrameType.entryComplete,
                    FTEntryComplete(entry: notice.entry, ok: true)
                ))
                let fileEntries = manifest.entries.filter { !$0.isDirectory }
                if fileEntries.allSatisfy({ completed.contains($0.index) }) {
                    try await connection.sendAsync(try FileTransferControl.frame(
                        type: FileTransferFrameType.taskState,
                        FTTaskState(transferID: manifest.transferID, state: .verifying)
                    ))
                    var record = FileTransferClipRecord()
                    record.clipID = manifest.transferID
                    record.sourceDeviceID = manifest.sourceDeviceID
                    record.sourceDeviceName = manifest.sourceDeviceName.isEmpty ? hello.deviceName : manifest.sourceDeviceName
                    record.transferMode = FileTransferClipMeta.modeAutoCache
                    record.chunkSize = manifest.chunkSize
                    record.totalFiles = manifest.totalFiles
                    record.totalBytes = manifest.totalBytes
                    record.createdUnixMs = manifest.createdUnixMs
                    record.expiresUnixMs = manifest.expiresUnixMs
                    record.state = FileTransferClipRecord.stateCached
                    record.cachedPaths = cachedPaths.sorted()
                    queue.sync {
                        inbox.upsert(record)
                        try? inbox.save()
                    }
                    try await connection.sendAsync(try FileTransferControl.frame(
                        type: FileTransferFrameType.taskState,
                        FTTaskState(transferID: manifest.transferID, state: .completed)
                    ))
                    try? FileManager.default.removeItem(at: incoming)
                    notifyChange()
                    return
                }
            }
        }
    }

    private func sendManifestRefusal(
        _ connection: FileTransferConnection,
        transferID: String,
        reason: String,
        message: String
    ) async throws {
        let result = FTManifestResult(accepted: false, transferID: transferID, reason: reason, message: message)
        try await connection.sendAsync(try FileTransferControl.frame(type: FileTransferFrameType.manifestResult, result))
    }

    private static func safeTransferID(_ value: String) -> String {
        let allowed = value.utf8.filter { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x7A) ||
            (byte >= 0x41 && byte <= 0x5A) || byte == 0x2D || byte == 0x5F
        }
        let result = String(bytes: allowed, encoding: .utf8) ?? ""
        return result.isEmpty ? UUID().uuidString.lowercased() : String(result.prefix(64))
    }

    // MARK: - Pulling announced clips

    func pullClip(clipID: String) async -> FileTransferPullResult {
        var result = FileTransferPullResult()
        let snapshot: (FileTransferClipStore?, FileTransferClipRecord?, FileTransferTrustStore?, FileTransferIdentity?, Configuration) = queue.sync {
            bootstrapIdentityLocked()
            return (inbox, inbox?.find(clipID), trustStore, identity, configuration)
        }
        guard let inbox = snapshot.0, var record = snapshot.1 else {
            result.reason = "clip_unknown"
            result.message = "That clip is no longer in the list."
            return result
        }
        guard let meta = record.meta() else {
            result.reason = "clip_unreadable"
            result.message = "The stored description of that clip could not be read."
            return result
        }
        guard snapshot.4.enabled else {
            result.reason = "receive_disabled"
            result.message = "Turn on receiving files first."
            return result
        }
        guard let identity = snapshot.3, let trust = snapshot.2,
              let target = trust.findByID(record.sourceDeviceID),
              !target.address.isEmpty, target.port > 0, target.certificatePin.count == 64,
              let port = UInt16(exactly: target.port),
              let secIdentity = identity.secIdentity else {
            result.reason = "peer_unavailable"
            result.message = "The device that offered this clip is no longer reachable."
            return result
        }
        let pullTarget = FileTransferPullTarget(cacheRoot: cacheRoot, meta: meta)
        if let refusal = pullTarget.prepare() {
            markFailed(inbox: inbox, clipID: clipID, reason: refusal.reason, message: refusal.message)
            result.reason = refusal.reason
            result.message = refusal.message
            return result
        }
        record.state = FileTransferClipRecord.stateTransferring
        record.errorMessage = ""
        queue.sync {
            inbox.upsert(record)
            try? inbox.save()
        }
        withLock { progress[clipID] = 0 }
        notifyChange()

        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity,
            pinnedPeer: target.certificatePin,
            requireClientCertificate: true
        )
        do {
            let connection = try FileTransferConnector.connect(host: target.address, port: port, policy: policy)
            defer { connection.cancel() }
            try await connection.startAsync()
            let session = FileTransferPullClientSession(
                local: local,
                meta: meta,
                target: pullTarget,
                peerName: target.name
            ) { [weak self] update in
                self?.withLock { self?.progress[clipID] = update.bytesReceived }
            }
            for frame in session.start() {
                try await connection.sendAsync(frame)
            }
            while !session.isComplete {
                guard let frame = try await connection.readFrameAsync() else {
                    for out in session.feed(nil) { try await connection.sendAsync(out) }
                    break
                }
                for out in session.feed(frame) {
                    try await connection.sendAsync(out)
                }
            }
            result = session.result
            result.taskFolder = pullTarget.taskFolder
            result.peerName = target.name
        } catch {
            result.succeeded = false
            result.reason = "connection_failed"
            result.message = "The download could not finish: \(error.localizedDescription)"
            result.bytesReceived = pullTarget.bytesReceived
            result.taskFolder = pullTarget.taskFolder
        }
        if result.succeeded {
            record.state = FileTransferClipRecord.stateCached
            record.cachedPaths = result.cachedPaths
            record.errorMessage = ""
        } else {
            record.state = FileTransferClipRecord.stateFailed
            record.errorMessage = result.message.isEmpty ? result.reason : result.message
            if !result.message.isEmpty { setLastError(result.message) }
        }
        queue.sync {
            inbox.upsert(record)
            try? inbox.save()
        }
        withLock { progress.removeValue(forKey: clipID) }
        notifyChange()
        return result
    }

    private func markFailed(inbox: FileTransferClipStore, clipID: String, reason: String, message: String) {
        queue.sync {
            guard var record = inbox.find(clipID) else { return }
            record.state = FileTransferClipRecord.stateFailed
            record.errorMessage = message.isEmpty ? reason : message
            inbox.upsert(record)
            try? inbox.save()
        }
        setLastError(message.isEmpty ? reason : message)
        notifyChange()
    }

    @discardableResult
    func removeClip(clipID: String) -> Bool {
        let inbox = queue.sync { self.inbox }
        guard let inbox, var record = inbox.find(clipID) else { return false }
        for path in record.cachedPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
        let safeID = Self.safeTransferID(clipID)
        try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent("clips", isDirectory: true).appendingPathComponent(safeID))
        record.state = FileTransferClipRecord.stateCleaned
        record.cachedPaths = []
        queue.sync {
            inbox.upsert(record)
            try? inbox.save()
        }
        notifyChange()
        return true
    }

    /// Total bytes of files currently in the received-files cache.
    func cacheBytes() -> Int64 {
        let url = cacheRoot
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true {
                total += Int64(values?.fileSize ?? 0)
            }
        }
        return total
    }

    /// Clears cached files behind expired or cleaned records and leftover partial downloads.
    func pruneExpiredCache() {
        let inbox = queue.sync { self.inbox }
        guard let inbox else { return }
        queue.sync { self.refreshLedgersLocked() }
        for record in inbox.snapshot() where record.state == FileTransferClipRecord.stateExpired || record.state == FileTransferClipRecord.stateCleaned {
            for path in record.cachedPaths {
                try? FileManager.default.removeItem(atPath: path)
            }
            let safeID = Self.safeTransferID(record.clipID)
            let folder = cacheRoot.appendingPathComponent("clips", isDirectory: true).appendingPathComponent(safeID)
            try? FileManager.default.removeItem(at: folder)
        }
        let incoming = cacheRoot.appendingPathComponent("incoming", isDirectory: true)
        if let items = try? FileManager.default.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil) {
            for item in items {
                try? FileManager.default.removeItem(at: item)
            }
        }
        notifyChange()
    }

    /// Removes a clip's cached files and deletes its record from the inbox ledger.
    @discardableResult
    func removeRecord(clipID: String) -> Bool {
        let inbox = queue.sync { self.inbox }
        guard let inbox, let record = inbox.find(clipID) else { return false }
        for path in record.cachedPaths {
            try? FileManager.default.removeItem(atPath: path)
        }
        let safeID = Self.safeTransferID(clipID)
        try? FileManager.default.removeItem(at: cacheRoot.appendingPathComponent("clips", isDirectory: true).appendingPathComponent(safeID))
        queue.sync {
            _ = inbox.remove(clipID)
            try? inbox.save()
        }
        notifyChange()
        return true
    }
}
