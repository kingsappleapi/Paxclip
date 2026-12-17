import AppKit
import ClipmanCore
import Darwin
import Foundation
import Network
import Security

/// Snapshot of the user-facing configuration. Mirrors the Windows/Linux fields so behaviour and
/// limits stay identical across platforms.
public struct FileTransferServiceConfiguration: Equatable, Sendable {
    public var enabled: Bool
    public var autoReceive: Bool
    public var syncText: Bool
    public var discoveryEnabled: Bool
    public var broadcastToAll: Bool
    public var cacheDirectory: String
    public var cacheMaxBytes: Int64
    public var retentionHours: Int
    public var maxConcurrentTransfers: Int
    public var listenPort: Int
    /// Whether an unpaired device may ask for a direct-send confirmation. Off by default so only
    /// paired devices can send anything (ADR-008).
    public var allowUnpairedOffers: Bool

    public init(
        enabled: Bool = false,
        autoReceive: Bool = true,
        syncText: Bool = true,
        discoveryEnabled: Bool = true,
        broadcastToAll: Bool = false,
        cacheDirectory: String = "",
        cacheMaxBytes: Int64 = FileTransferCache.defaultMaximumBytes,
        retentionHours: Int = 24,
        maxConcurrentTransfers: Int = 2,
        listenPort: Int = 0,
        allowUnpairedOffers: Bool = false
    ) {
        self.enabled = enabled
        self.autoReceive = autoReceive
        self.syncText = syncText
        self.discoveryEnabled = discoveryEnabled
        self.broadcastToAll = broadcastToAll
        self.cacheDirectory = cacheDirectory
        self.cacheMaxBytes = cacheMaxBytes
        self.retentionHours = retentionHours
        self.maxConcurrentTransfers = max(1, min(8, maxConcurrentTransfers))
        self.listenPort = listenPort
        self.allowUnpairedOffers = allowUnpairedOffers
    }

    public static let `default` = FileTransferServiceConfiguration()
}

/// Outcome of an explicit `queueDirectSend` call. A declined offer is reported as its own case
/// instead of being folded into "failed" so the UI can explain that nothing was sent.
public struct FileTransferDirectSendResult: Sendable, Equatable {
    public enum Outcome: String, Sendable, Equatable {
        case completed
        case declined
        case failed
    }

    public var outcome: Outcome
    public var reason: String
    public var message: String

    public static func completed() -> FileTransferDirectSendResult {
        FileTransferDirectSendResult(outcome: .completed, reason: "", message: "")
    }

    public static func declined(_ reason: String, _ message: String) -> FileTransferDirectSendResult {
        FileTransferDirectSendResult(outcome: .declined, reason: reason, message: message)
    }

    public static func failed(_ reason: String, _ message: String) -> FileTransferDirectSendResult {
        FileTransferDirectSendResult(outcome: .failed, reason: reason, message: message)
    }
}

/// One visible transfer. Kept in memory only; durable progress lives in the cache's task record.
public struct FileTransferActivitySnapshot: Equatable, Sendable {
    public var transferID: String
    public var direction: String
    public var peerName: String
    public var state: String
    public var summary: String
    public var currentEntry: String
    public var errorMessage: String
    public var bytesTransferred: Int64
    public var totalBytes: Int64
    public var entriesCompleted: Int
    public var totalEntries: Int
    public var startedUnixMs: Int64
    public var updatedUnixMs: Int64

    public init() {
        transferID = ""
        direction = FileTransferTaskRecord.directionSend
        peerName = ""
        state = FileTransferTaskState.created.wireValue
        summary = ""
        currentEntry = ""
        errorMessage = ""
        bytesTransferred = 0
        totalBytes = 0
        entriesCompleted = 0
        totalEntries = 0
        let now = FileTransferProtocol.nowUnixMs()
        startedUnixMs = now
        updatedUnixMs = now
    }

    public var isFinished: Bool {
        FileTransferTaskState.parse(state)?.isTerminal ?? false
    }
}

private enum FileTransferJob: Sendable {
    case files(transferID: String, paths: [String])
    case text(transferID: String, text: String)
}

private final class ReceiverBox: @unchecked Sendable {
    var receiver: FileTransferReceiver?
}

/// One in-flight v2 receive. Owns the session, its connection and the serial write queue so a
/// dialog answer never interleaves bytes with the receiving loop.
private final class OfferReceiveContext: @unchecked Sendable {
    let session: FileTransferOfferReceiverSession
    let connection: FileTransferConnection
    let peerPin: String
    let writeQueue = DispatchQueue(label: "app.paxclip.filetransfer.offer-write")
    /// Sends PING while the dialog is open so an idle offer is never mistaken for a dropped
    /// connection (ADR-009). Cancelled as soon as the offer is resolved or expires.
    var keepAlive: Task<Void, Never>?

    init(session: FileTransferOfferReceiverSession, connection: FileTransferConnection, peerPin: String) {
        self.session = session
        self.connection = connection
        self.peerPin = peerPin
    }
}

/// Mutable file handles shared with the `@Sendable` chunk provider. The sender loop is the only
/// caller, so a lock keeps the closure concurrency-clean without changing the v1 path.
private final class DirectSendHandles: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int: FileHandle] = [:]

    func handle(_ index: Int, _ creator: () throws -> FileHandle) throws -> FileHandle {
        lock.lock()
        defer { lock.unlock() }
        if let existing = storage[index] { return existing }
        let created = try creator()
        storage[index] = created
        return created
    }

    func closeAll() {
        lock.lock()
        defer { lock.unlock() }
        for handle in storage.values { try? handle.close() }
        storage.removeAll()
    }
}

/// Wires the clipboard, the LAN endpoint and the cache together. Copying files queues a transfer to
/// the paired device; receiving publishes the verified files to the clipboard. Everything is opt-in
/// and inert while `enabled` is off.
public final class FileTransferService: @unchecked Sendable {
    public var onPublishFiles: (@MainActor ([String]) -> Bool)?
    public var onPublishText: (@MainActor (String) -> Bool)?
    public var onPairRequest: (@MainActor (FileTransferPairRequest, @escaping (Bool) -> Void) -> Void)?
    public var onPaired: (@MainActor (FTPairingResult) -> Void)?
    public var onLog: (@MainActor (String) -> Void)?
    public var onChanged: (@MainActor () -> Void)?
    /// Presents one inbound `file-transfer/2` offer on the main actor. The reply carries the
    /// user's answer, or nil when the dialog was dismissed without choosing.
    public var onDirectSendOffer: (
        @MainActor (FileTransferOfferRequestContext, @escaping @MainActor (FileTransferOfferAnswer?) -> Void) -> Void
    )?
    /// Tells the presentation layer to close the dialog for a transfer whose offer expired.
    public var onDirectSendOfferExpired: (@MainActor (String) -> Void)?

    let dataDirectory: URL
    private let deviceNameProvider: @Sendable () -> String
    private let machineName: String
    private let identityStore: FileTransferIdentityKeyStoring
    private let queue = DispatchQueue(label: "app.paxclip.filetransfer.service")
    private let lock = NSLock()

    private var configuration = FileTransferServiceConfiguration.default
    private var identity: FileTransferIdentity?
    private var trustStore: FileTransferTrustStore?
    private var cache: FileTransferCache?
    private var historyStore: FileTransferHistoryStore?
    private var pairing: FileTransferPairingService?
    private var discovery: FileTransferDiscovery?
    private var listenerPort: UInt16?
    private var pendingJobs: [FileTransferJob] = []
    private var workers: [Task<Void, Never>] = []
    private var lastError = ""
    private var activitySnapshots: [String: FileTransferActivitySnapshot] = [:]
    private var lastPublishedPaths: [String] = []
    private var lastPublishedPathsAt = Date.distantPast
    private var lastPublishedText = ""
    private var lastPublishedTextAt = Date.distantPast
    /// Receiver-side admission state for `file-transfer/2`: the pending-offer queue, the
    /// unpaired-peer session grants, and the live sessions waiting on a dialog.
    private let offerQueue = FileTransferOfferQueue()
    private let sessionGrant = FileTransferSessionGrant()
    private var activeOffers: [String: OfferReceiveContext] = [:]
    private var offerExpirationTimer: Task<Void, Never>?
    private let offerLock = NSLock()
    /// Local-only ledger of `*.clipvault-part` files left by interrupted direct sends.
    private let pendingParts: FileTransferPendingPartsStore
    private var lastPendingPartsSweepUnixMs: Int64 = 0

    init(
        dataDirectory: URL,
        deviceNameProvider: @escaping @Sendable () -> String,
        identityStore: FileTransferIdentityKeyStoring = FileTransferKeychainStore()
    ) {
        self.dataDirectory = dataDirectory
        self.deviceNameProvider = deviceNameProvider
        self.machineName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        self.identityStore = identityStore
        self.pendingParts = FileTransferPendingPartsStore(
            fileURL: dataDirectory.appendingPathComponent("file-transfer-pending.json")
        )
        try? pendingParts.load()
    }

    public var pairedDevices: [FileTransferPairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return trustStore?.snapshot() ?? []
    }

    public var currentPort: UInt16? {
        lock.lock()
        defer { lock.unlock() }
        return listenerPort
    }

    public var currentLastError: String {
        lock.lock()
        defer { lock.unlock() }
        return lastError
    }

    public func activities() -> [FileTransferActivitySnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return activitySnapshots.values.sorted { $0.updatedUnixMs > $1.updatedUnixMs }
    }

    /// Inbound `file-transfer/2` offers waiting for the user's answer. Shown on the preferences
    /// page so a pending prompt is never invisible (ADR-009).
    public func pendingDirectSendOffers() -> Int {
        offerQueue.pendingCount()
    }

    /// Devices advertising the file clipboard nearby, ordered by name. Empty while discovery is
    /// off or has not heard from anyone yet.
    public func discoveredPeers() -> [FileTransferDiscoveredPeer] {
        queue.sync { self.discovery?.peers() ?? [] }
    }

    /// Sends one discovery query right away and reports whether discovery is running. The pairing
    /// dialog uses it so a fresh device list appears without waiting for the five-second tick.
    @discardableResult
    public func refreshDiscovery() -> Bool {
        if queue.sync(execute: { self.discovery }) == nil {
            _ = ensureRunningForPairing()
        }
        let running = queue.sync(execute: { self.discovery?.isRunning ?? false })
        queue.async { [weak self] in
            self?.discovery?.probe()
        }
        return running
    }

    /// The recent finished transfers, newest first. Received files stay in the cache regardless.
    public func recentTransfers(limit: Int = 80) -> [FileTransferHistoryEntry] {
        queue.sync { self.historyStore?.recent(limit) ?? [] }
    }

    @discardableResult
    public func clearHistory() -> Int {
        queue.sync { self.historyStore?.clear() ?? 0 }
    }

    /// Starts or stops the listener and workers to match the current settings.
    public func apply(configuration: FileTransferServiceConfiguration) {
        queue.async { [weak self] in
            guard let self else { return }
            self.configuration = configuration
            if configuration.enabled {
                self.startInfrastructureLocked()
                self.ensureWorkersLocked()
                self.lastError = ""
            } else {
                self.stopWorkersLocked()
                self.pairing?.stopListening()
                self.pairing = nil
                self.stopDiscoveryLocked()
                self.stopOfferExpirationTimerLocked()
                self.listenerPort = nil
            }
            self.reconcileDiscoveryLocked()
            self.notifyChange()
        }
    }

    /// Starts the listener on demand so a device can be paired even while the feature is off.
    public func ensureRunningForPairing() -> UInt16? {
        queue.sync { [weak self] in
            guard let self else { return nil }
            self.bootstrapIdentityLocked()
            guard let identity = self.identity, let trust = self.trustStore else { return nil }
            if let port = self.listenerPort { return port }
            let service = FileTransferPairingService(identity: identity, trustStore: trust)
            self.configurePairing(service)
            self.pairing = service
            do {
                try service.startListening(port: self.preferredListenPortLocked()) { [weak self] port in
                    guard let self else { return }
                    self.queue.async {
                        self.listenerPort = port
                        // The pairing dialog is an explicit request to find a device, so it
                        // advertises and probes even when the saved setting is off; closing
                        // the dialog reconciles back to that setting.
                        self.startDiscoveryIfNeededLocked(port: port, force: true)
                        self.notifyChange()
                    }
                }
            } catch {
                self.log("The file-transfer listener could not start: \(error.localizedDescription)")
            }
            return self.listenerPort
        }
    }

    public func beginPairing() -> String {
        queue.sync { [weak self] in
            guard let self else { return "" }
            self.bootstrapIdentityLocked()
            guard let pairing = self.pairing else { return "" }
            return pairing.beginPairing()
        }
    }

    public func endPairing() {
        queue.sync { [weak self] in
            self?.pairing?.endPairing()
        }
    }

    public func approvePairRequest(_ approved: Bool) {
        queue.sync { [weak self] in
            self?.pairing?.approve(approved)
        }
    }

    @discardableResult
    public func pairWith(address: String, port: UInt16, code: String) async -> FTPairingResult {
        let identity: FileTransferIdentity? = queue.sync { self.bootstrapIdentityLocked(); return self.identity }
        guard identity != nil else {
            return .failure("not_enabled", "Turn on cross-device file clipboard before pairing.")
        }
        // Pairing also makes this device reachable for inbound transfers, so make sure the
        // listener is up and advertise its port to the peer.
        let listenPort = ensureRunningForPairing() ?? 0
        let service = queue.sync(execute: { self.pairing })
        guard let service else {
            return .failure("not_enabled", "Turn on cross-device file clipboard before pairing.")
        }
        let result = await service.pairWith(address: address, port: port, code: code, listenPort: Int(listenPort))
        await awaitMain { [weak self] in
            guard let self else { return }
            if result.succeeded {
                // The dialed endpoint is the peer's listener; record it even when the peer did
                // not advertise a usable port of its own.
                try? self.trustStore?.noteAddress(
                    deviceID: result.peerDeviceID, address: address, port: Int(port)
                )
                self.log("Paxclip paired with \(result.peerName).")
            } else {
                self.lastError = result.message
            }
            self.notifyChange()
            self.onPaired?(result)
        }
        return result
    }

    /// Marks one paired device as the default target. With broadcast off, copies go to it.
    public func setPreferredDevice(deviceID: String) throws {
        try queue.sync {
            try trustStore?.setPreferred(deviceID: deviceID)
        }
        notifyChange()
    }

    /// Copies an address found during pairing back into the trust store is handled by the pairing
    /// service; this helper only refreshes an address after a successful pairing.
    public func forgetDevice(deviceID: String) throws {
        _ = try queue.sync {
            try trustStore?.remove(deviceID: deviceID)
        }
        notifyChange()
    }

    // MARK: - Queueing

    public func queueClipboardCopy(paths: [String], operation: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.configuration.enabled else { return }
            guard Self.isCopyOperation(operation) else { return }
            let cleaned = Self.cleanPaths(paths)
            guard !cleaned.isEmpty else { return }
            guard !self.isOwnClipboardWriteLocked(cleaned) else { return }
            self.pendingJobs.append(.files(
                transferID: FileTransferManifest.newTransferID(),
                paths: cleaned
            ))
            self.ensureWorkersLocked()
        }
    }

    public func queueTextCopy(_ text: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.configuration.enabled, self.configuration.syncText else { return }
            let trimmed = text
            guard !trimmed.isEmpty else { return }
            guard !self.isOwnTextWriteLocked(trimmed) else { return }
            let limits = FileTransferLimits()
            guard Int64(trimmed.utf8.count) <= limits.maximumFileBytes else {
                self.setLastErrorLocked("This text is too large to share with another device.")
                return
            }
            self.pendingJobs.append(.text(
                transferID: FileTransferManifest.newTransferID(),
                text: trimmed
            ))
            self.ensureWorkersLocked()
        }
    }

    public func clearCache() -> Int {
        queue.sync { [weak self] in
            guard let self, let cache = self.cache else { return 0 }
            let active = Set(self.activitySnapshots.values.filter { !$0.isFinished }.map(\.transferID))
            return cache.clearFinished(activeTransferIDs: active)
        }
    }

    // MARK: - Direct send (file-transfer/2)

    /// Explicitly sends one selection to a chosen device over the v2 offer protocol. There is no
    /// silent fallback to the v1 path: an unreachable or unpaired target fails with a readable
    /// reason so the caller can explain what to fix.
    @discardableResult
    public func queueDirectSend(urls: [URL], deviceID: String) async -> FileTransferDirectSendResult {
        let identity = queue.sync { self.bootstrapIdentityLocked(); return self.identity }
        let config = queue.sync { self.configuration }
        let trust = queue.sync { self.trustStore }
        guard let identity, let trust else {
            return .failed("not_enabled", "Turn on cross-device file clipboard before sending files.")
        }
        guard config.enabled else {
            return .failed("receive_disabled", "Cross-device file clipboard is turned off on this Mac.")
        }
        let resolvedTarget: FileTransferPairedDevice
        if let paired = trust.findByID(deviceID) {
            resolvedTarget = paired
        } else {
            // Unknown device: only usable when the user explicitly allowed unpaired offers, and
            // only if discovery currently knows where to reach it (ADR-008).
            let discovered = queue.sync { self.discovery?.find(deviceID: deviceID) }
            guard config.allowUnpairedOffers,
                  let discovered,
                  !discovered.address.isEmpty, discovered.port > 0 else {
                if config.allowUnpairedOffers {
                    return .failed(
                        "peer_unavailable",
                        "This device is not paired with Paxclip here, and its address was not found on this network."
                    )
                }
                return .failed(
                    "pair_required",
                    "This device is not paired with Paxclip here. Pair it in File transfer settings first."
                )
            }
            resolvedTarget = FileTransferPairedDevice(
                deviceID: deviceID,
                name: discovered.name.isEmpty ? "Paxclip" : discovered.name,
                certificatePin: "",
                address: discovered.address,
                port: discovered.port
            )
        }
        let target = resolvedTarget
        guard !target.address.isEmpty, target.port > 0 else {
            return .failed("peer_unavailable", "\(target.name) has no reachable address. Pair it again in File transfer settings.")
        }

        let transferID = FileTransferManifest.newTransferID()
        let startedUnixMs = FileTransferProtocol.nowUnixMs()
        updateActivityLocked(transferID) { activity in
            activity.direction = FileTransferTaskRecord.directionSend
            activity.peerName = target.name
            activity.state = FileTransferTaskState.offered.wireValue
            activity.summary = urls.count == 1 ? urls[0].lastPathComponent : Localization.format("{0} items", urls.count)
        }

        do {
            let plan = try FileTransferStreamScanner.scan(paths: urls, limits: FileTransferLimits.limitsV2())
            let result = try await runDirectSend(plan, to: target, identity: identity)
            switch result {
            case .completed:
                updateActivityLocked(transferID) { activity in
                    activity.state = FileTransferTaskState.completed.wireValue
                    activity.bytesTransferred = plan.totalBytes
                    activity.entriesCompleted = Int(plan.totalFiles)
                    activity.totalEntries = Int(plan.totalFiles + plan.totalDirectories)
                    activity.errorMessage = ""
                }
                recordDirectSendHistory(
                    transferID: transferID, plan: plan, target: target,
                    succeeded: true, failureMessage: "", startedUnixMs: startedUnixMs
                )
                log("Sent \(plan.totalFiles) file(s) to \(target.name).")
            case .declined(let reason, let message):
                updateActivityLocked(transferID) { activity in
                    activity.state = FileTransferTaskState.declined.wireValue
                    activity.errorMessage = message
                }
                recordDirectSendHistory(
                    transferID: transferID, plan: plan, target: target,
                    succeeded: false, failureMessage: message, startedUnixMs: startedUnixMs
                )
                setLastErrorLocked(message)
            case .failed(let reason, let message):
                updateActivityLocked(transferID) { activity in
                    activity.state = FileTransferTaskState.failed.wireValue
                    activity.errorMessage = message
                }
                recordDirectSendHistory(
                    transferID: transferID, plan: plan, target: target,
                    succeeded: false, failureMessage: message, startedUnixMs: startedUnixMs
                )
                setLastErrorLocked(message)
            }
            notifyChange()
            switch result {
            case .completed: return .completed()
            case .declined(_, let message): return .declined("user_declined", message)
            case .failed(let reason, let message): return .failed(reason, message)
            }
        } catch {
            let message = error.localizedDescription
            updateActivityLocked(transferID) { activity in
                activity.state = FileTransferTaskState.failed.wireValue
                activity.errorMessage = message
            }
            recordDirectSendHistory(
                transferID: transferID, plan: nil, target: target,
                succeeded: false, failureMessage: message, startedUnixMs: startedUnixMs
            )
            setLastErrorLocked(message)
            notifyChange()
            return .failed("direct_send_failed", message)
        }
    }

    private enum DirectSendOutcome {
        case completed
        case declined(reason: String, message: String)
        case failed(reason: String, message: String)
    }

    /// Drives one v2 sender session end to end. The offer is sent first and nothing reads the
    /// sources until the receiver answers `accepted`.
    private func runDirectSend(
        _ plan: FileTransferStreamPlan,
        to target: FileTransferPairedDevice,
        identity: FileTransferIdentity
    ) async throws -> DirectSendOutcome {
        guard let secIdentity = identity.secIdentity else { throw FileTransferTransportError.notReady }
        let port = UInt16(exactly: target.port) ?? 0
        guard port > 0, !target.address.isEmpty else { throw FileTransferProtocolError("peer_unavailable") }
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        // An unpaired target has no stored pin yet: accept the well-formed peer certificate for
        // this session (TOFU-per-session) instead of pinning an empty string.
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity,
            pinnedPeer: target.certificatePin.isEmpty ? nil : target.certificatePin,
            requireClientCertificate: true
        )
        let connection = try FileTransferConnector.connect(host: target.address, port: port, policy: policy)
        defer { connection.cancel() }
        try await start(connection)

        let handles = DirectSendHandles()
        defer { handles.closeAll() }
        let sender = FileTransferOfferSenderSession(local: local, plan: plan) { entryIndex, chunkIndex in
            try Self.readPlanChunk(plan: plan, handles: handles, entryIndex: entryIndex, chunkIndex: chunkIndex)
        }

        var outgoing = try sender.start()
        while !sender.isComplete {
            if let frame = outgoing.first {
                outgoing.removeFirst()
                try await send(frame, on: connection)
                continue
            }
            if sender.offerWaitExpired(), sender.state != .completed {
                throw FileTransferProtocolError("offer_timeout")
            }
            guard let reply = try await read(from: connection) else {
                throw FileTransferTransportError.connectionClosed
            }
            outgoing.append(contentsOf: try sender.feed(reply))
            switch sender.state {
            case .declined:
                return .declined(reason: sender.result.reason, message: sender.result.message)
            case .failed, .cancelled:
                return .failed(
                    reason: sender.result.reason.isEmpty ? "transfer_failed" : sender.result.reason,
                    message: sender.result.message
                )
            default:
                break
            }
        }
        guard sender.result.succeeded else {
            return .failed(reason: sender.result.reason.isEmpty ? "transfer_failed" : sender.result.reason,
                           message: sender.result.message)
        }
        try? trustStore?.noteAddress(deviceID: target.deviceID, address: target.address, port: target.port)
        return .completed
    }

    private static func readPlanChunk(
        plan: FileTransferStreamPlan,
        handles: DirectSendHandles,
        entryIndex: Int,
        chunkIndex: Int
    ) throws -> Data {
        guard entryIndex >= 0, entryIndex < plan.entries.count,
              let source = plan.sources[entryIndex] else {
            throw FileTransferProtocolError("source_missing")
        }
        let entry = plan.entries[entryIndex]
        if entry.isDirectory { return Data() }
        let total = entry.size
        let width = Int64(max(1, plan.offer.chunkSize))
        let expectedLength = Int(min(width, max(0, total - Int64(chunkIndex) * width)))
        let handle = try handles.handle(entryIndex) {
            try FileHandle(forReadingFrom: source)
        }
        let offset = UInt64(chunkIndex) * UInt64(plan.offer.chunkSize)
        if (try? handle.offset()) ?? 0 != offset {
            try handle.seek(toOffset: offset)
        }
        let data = try handle.read(upToCount: expectedLength) ?? Data()
        guard data.count == expectedLength else { throw FileTransferProtocolError("source_changed") }
        return data
    }

    private func recordDirectSendHistory(
        transferID: String,
        plan: FileTransferStreamPlan?,
        target: FileTransferPairedDevice,
        succeeded: Bool,
        failureMessage: String,
        startedUnixMs: Int64
    ) {
        lock.lock()
        let activity = activitySnapshots[transferID]
        lock.unlock()
        var entry = FileTransferHistoryEntry()
        entry.id = transferID
        entry.direction = FileTransferTaskRecord.directionSend
        entry.peerDeviceID = target.deviceID
        entry.peerName = target.name
        entry.summary = activity?.summary ?? plan?.offer.rootName ?? ""
        entry.fileCount = Int(plan?.totalFiles ?? 0)
        entry.totalBytes = activity?.bytesTransferred ?? plan?.totalBytes ?? 0
        entry.state = succeeded
            ? FileTransferTaskState.completed.wireValue
            : (activity?.state.isEmpty == false ? activity!.state : FileTransferTaskState.failed.wireValue)
        entry.errorMessage = succeeded ? "" : failureMessage
        entry.startedUnixMs = startedUnixMs
        entry.finishedUnixMs = FileTransferProtocol.nowUnixMs()
        entry.peakBytesPerSecond = Self.peakBytesPerSecond(
            bytes: entry.totalBytes,
            startedUnixMs: entry.startedUnixMs,
            finishedUnixMs: entry.finishedUnixMs
        )
        queue.sync { self.historyStore }?.add(entry)
    }

    // MARK: - Infrastructure

    private func bootstrapIdentityLocked() {
        if identity == nil {
            do {
                identity = try FileTransferIdentity.loadOrCreate(
                    directory: dataDirectory.appendingPathComponent(FileTransferIdentity.identityFolderName, isDirectory: true),
                    deviceName: deviceNameProvider(),
                    machine: machineName,
                    store: identityStore
                )
            } catch {
                log("Paxclip could not load its file-transfer identity: \(error.localizedDescription)")
            }
        }
        if trustStore == nil {
            trustStore = FileTransferTrustStore(directory: dataDirectory)
        }
        if historyStore == nil {
            historyStore = FileTransferHistoryStore(directory: dataDirectory)
        }
    }

    private func startInfrastructureLocked() {
        bootstrapIdentityLocked()
        guard let identity, let trustStore else { return }
        if cache == nil {
            let root = configuration.cacheDirectory.isEmpty
                ? dataDirectory.appendingPathComponent("FileTransferCache", isDirectory: true).path
                : configuration.cacheDirectory
            cache = FileTransferCache(
                rootDirectory: root,
                maximumBytes: configuration.cacheMaxBytes,
                retention: TimeInterval(max(1, configuration.retentionHours)) * 60 * 60
            )
        }
        cache?.maximumBytes = configuration.cacheMaxBytes
        cache?.retention = TimeInterval(max(1, configuration.retentionHours)) * 60 * 60

        if pairing == nil {
            let service = FileTransferPairingService(identity: identity, trustStore: trustStore)
            configurePairing(service)
            pairing = service
            do {
                try service.startListening(port: preferredListenPortLocked()) { [weak self] port in
                    guard let self else { return }
                    self.queue.async {
                        self.listenerPort = port
                        self.startDiscoveryIfNeededLocked(port: port)
                        self.notifyChange()
                    }
                }
            } catch {
                log("Paxclip could not start the file-transfer listener: \(error.localizedDescription)")
            }
        }
        sweepExpiredPendingPartsLocked()
        startOfferExpirationTimerLocked()
    }

    /// Deletes parts whose retention window has passed. Called at startup and then about hourly,
    /// so an interrupted save cannot linger in a user folder forever (ADR-006).
    private func sweepExpiredPendingPartsLocked() {
        let retentionMilliseconds = Int64(max(1, configuration.retentionHours)) * 3_600_000
        let removed = pendingParts.sweep(retentionMilliseconds: retentionMilliseconds)
        lastPendingPartsSweepUnixMs = FileTransferProtocol.nowUnixMs()
        if !removed.isEmpty {
            log("Cleaned up \(removed.count) unfinished direct send(s) older than the retention period.")
        }
    }

    /// Reclaims expired offers once per second: the dialog closes and the sender is told the offer
    /// lapsed, so nothing half-accepted survives past its 60-second lifetime (ADR-009).
    private func startOfferExpirationTimerLocked() {
        offerExpirationTimer?.cancel()
        let task = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                let expired = self.offerQueue.expireOffers()
                for item in expired {
                    await self.expireActiveDirectSend(item)
                }
                self.sessionGrant.revokeExpired()
                let now = FileTransferProtocol.nowUnixMs()
                if now - self.lastPendingPartsSweepUnixMs >= 3_600_000 {
                    self.sweepExpiredPendingPartsLocked()
                }
            }
        }
        offerExpirationTimer = task
    }

    private func stopOfferExpirationTimerLocked() {
        offerExpirationTimer?.cancel()
        offerExpirationTimer = nil
    }

    /// Advertises this device while the listener is up, so nearby Clipman installs can list it.
    /// Pairing on demand starts discovery too, whatever the setting said; closing the dialog
    /// reconciles back to the saved settings.
    private func startDiscoveryIfNeededLocked(port: UInt16?, force: Bool = false) {
        guard let port, port > 0, (force || configuration.discoveryEnabled) else { return }
        if discovery != nil { return }
        bootstrapIdentityLocked()
        guard let identity else { return }
        let found = FileTransferDiscovery()
        // Advertise the v2 capability so peers know they can ask this Mac for a direct send.
        found.capabilities = [FileTransferProtocol.capabilityOffer]
        found.onChanged = { [weak self] in
            self?.notifyChange()
        }
        found.onLog = { [weak self] message in
            self?.log(message)
        }
        discovery = found
        found.start(
            port: Int(port),
            deviceID: identity.deviceID,
            nameProvider: { [weak self] in
                self?.identity?.name ?? self?.deviceNameProvider() ?? "Paxclip"
            }
        )
        if !found.isRunning, !found.lastError.isEmpty {
            log(found.lastError)
        }
    }

    private func stopDiscoveryLocked() {
        discovery?.stop()
        discovery = nil
    }

    /// Applies a late change to the discovery setting without restarting the listener.
    private func reconcileDiscoveryLocked() {
        if configuration.discoveryEnabled, listenerPort != nil {
            startDiscoveryIfNeededLocked(port: listenerPort)
        } else {
            stopDiscoveryLocked()
        }
    }

    private func configurePairing(_ service: FileTransferPairingService) {
        service.onTransfer = { [weak self] connection, pin, hello in
            self?.handleInboundTransfer(connection, peerPin: pin, hello: hello)
        }
        service.onPairRequest = { [weak self] request, respond in
            guard let self else { return }
            Task { @MainActor in
                self.onPairRequest?(request, respond)
            }
        }
        service.onPaired = { [weak self] result in
            self?.log(result.succeeded
                ? "Paxclip paired with \(result.peerName)."
                : "File-transfer pairing failed: \(result.message)")
            Task { @MainActor [weak self] in
                self?.notifyChange()
                self?.onPaired?(result)
            }
        }
        service.onOffer = { [weak self] connection, pin, hello in
            self?.handleInboundDirectSend(connection, peerPin: pin, hello: hello)
        }
        service.onLog = { [weak self] message in
            self?.log(message)
        }
    }

    /// A stable port derived from the device id keeps paired addresses usable across restarts
    /// without writing settings; a configured port always wins.
    private func preferredListenPortLocked() -> UInt16 {
        if configuration.listenPort > 0, let port = UInt16(exactly: configuration.listenPort) {
            return port
        }
        guard let identity else { return 0 }
        var hash: UInt64 = 0
        for byte in identity.deviceID.utf8 {
            hash = (hash &* 31 &+ UInt64(byte)) & 0x7FFF_FFFF
        }
        return UInt16(33_000 + (hash % 2_000))
    }

    private func stopWorkersLocked() {
        for worker in workers { worker.cancel() }
        workers.removeAll()
        pendingJobs.removeAll()
    }

    private func ensureWorkersLocked() {
        guard workers.isEmpty else { return }
        let count = max(1, configuration.maxConcurrentTransfers)
        for _ in 0..<count {
            let worker = Task.detached(priority: .utility) { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let job = self.nextJob()
                    if let job {
                        await self.execute(job)
                    } else {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }
            }
            workers.append(worker)
        }
    }

    private func nextJob() -> FileTransferJob? {
        lock.lock()
        defer { lock.unlock() }
        return pendingJobs.isEmpty ? nil : pendingJobs.removeFirst()
    }

    // MARK: - Sending

    private func execute(_ job: FileTransferJob) async {
        let transferID: String
        let isText: Bool
        switch job {
        case .files(let id, _): transferID = id; isText = false
        case .text(let id, _): transferID = id; isText = true
        }

        var temporaryTextURL: URL?
        var scanResult: FileTransferScanResult?
        var sentManifest: FileTransferManifest?
        let startedUnixMs = FileTransferProtocol.nowUnixMs()
        var anySucceeded = false
        var lastFailureMessage = ""
        let identity = queue.sync { self.identity }
        let targets = queue.sync { self.resolveTargetsLocked() }

        do {
            guard let identity else { throw FileTransferProtocolError("server_certificate_missing") }
            let limits = FileTransferLimits()
            switch job {
            case .files(_, let paths):
                scanResult = try FileTransferScanner.scan(paths: paths.map { URL(fileURLWithPath: $0) }, limits: limits)
            case .text(_, let text):
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("paxclip-text-\(transferID).txt")
                try Data(text.utf8).write(to: url, options: [.atomic])
                temporaryTextURL = url
                scanResult = try FileTransferScanner.scan(paths: [url], limits: limits)
            }
            guard var manifest = scanResult?.manifest else {
                throw FileTransferProtocolError("no_selection")
            }
            // The queue owns the transfer id so activity rows and durable task state agree.
            manifest.transferID = transferID
            manifest.sourceDeviceID = identity.deviceID
            manifest.sourceDeviceName = identity.name
            if isText {
                manifest.payload = FileTransferProtocol.payloadText
                manifest.rootName = "Clipboard-text.txt"
            }
            sentManifest = manifest
            let scan = FileTransferScanResult(
                manifest: manifest, sources: scanResult?.sources ?? [:]
            )
            updateActivityLocked(transferID) { activity in
                activity.summary = manifest.describeSummary()
                activity.totalBytes = manifest.totalBytes
                activity.totalEntries = manifest.entries.count
                activity.currentEntry = manifest.rootName
                activity.state = FileTransferTaskState.transferring.wireValue
            }

            guard !targets.isEmpty else {
                throw FileTransferProtocolError("No paired device is reachable. Pair a device in File transfer settings.")
            }

            for target in targets {
                updateActivityLocked(transferID) { activity in
                    activity.peerName = target.name
                    activity.state = FileTransferTaskState.transferring.wireValue
                }
                do {
                    try await send(scan, to: target)
                    anySucceeded = true
                    updateActivityLocked(transferID) { activity in
                        activity.state = FileTransferTaskState.completed.wireValue
                        activity.bytesTransferred = manifest.totalBytes
                        activity.entriesCompleted = manifest.totalFiles
                        activity.errorMessage = ""
                    }
                    try? trustStore?.noteAddress(deviceID: target.deviceID, address: target.address, port: target.port)
                } catch {
                    let message = error.localizedDescription
                    lastFailureMessage = message
                    updateActivityLocked(transferID) { activity in
                        activity.state = FileTransferTaskState.failed.wireValue
                        activity.errorMessage = message
                    }
                    setLastErrorLocked(message)
                }
            }
        } catch {
            let message = error.localizedDescription
            lastFailureMessage = message
            updateActivityLocked(transferID) { activity in
                activity.state = FileTransferTaskState.failed.wireValue
                activity.errorMessage = message
            }
            setLastErrorLocked(message)
        }
        if let temporaryTextURL {
            try? FileManager.default.removeItem(at: temporaryTextURL)
        }
        recordSendHistory(
            transferID: transferID,
            manifest: sentManifest,
            targets: targets,
            anySucceeded: anySucceeded,
            failureMessage: lastFailureMessage,
            startedUnixMs: startedUnixMs
        )
        notifyChange()
    }

    /// Writes one history row per transfer so the history window can show it after a restart.
    /// Names and sizes only; clipboard text and file contents are never stored here.
    private func recordSendHistory(
        transferID: String,
        manifest: FileTransferManifest?,
        targets: [FileTransferPairedDevice],
        anySucceeded: Bool,
        failureMessage: String,
        startedUnixMs: Int64
    ) {
        lock.lock()
        let activity = activitySnapshots[transferID]
        lock.unlock()
        var entry = FileTransferHistoryEntry()
        entry.id = transferID
        entry.direction = FileTransferTaskRecord.directionSend
        entry.peerDeviceID = targets.first?.deviceID ?? ""
        entry.peerName = targets.first?.name ?? ""
        entry.summary = activity?.summary ?? manifest?.describeSummary() ?? ""
        entry.fileCount = Int(manifest?.totalFiles ?? 0)
        entry.totalBytes = activity?.bytesTransferred ?? manifest?.totalBytes ?? 0
        entry.state = anySucceeded
            ? FileTransferTaskState.completed.wireValue
            : FileTransferTaskState.failed.wireValue
        entry.errorMessage = anySucceeded ? "" : failureMessage
        entry.startedUnixMs = startedUnixMs
        entry.finishedUnixMs = FileTransferProtocol.nowUnixMs()
        entry.peakBytesPerSecond = Self.peakBytesPerSecond(
            bytes: entry.totalBytes,
            startedUnixMs: entry.startedUnixMs,
            finishedUnixMs: entry.finishedUnixMs
        )
        let history = queue.sync { self.historyStore }
        history?.add(entry)
    }

    private func recordReceiveHistory(
        session: FileTransferReceiverSession,
        peerDeviceID: String,
        startedUnixMs: Int64
    ) {
        guard let manifest = session.manifest else { return }
        let transferID = manifest.transferID
        lock.lock()
        let activity = activitySnapshots[transferID]
        lock.unlock()
        var entry = FileTransferHistoryEntry()
        entry.id = transferID
        entry.direction = FileTransferTaskRecord.directionReceive
        entry.peerDeviceID = peerDeviceID
        entry.peerName = activity?.peerName ?? manifest.sourceDeviceName
        entry.summary = activity?.summary ?? manifest.describeSummary()
        entry.fileCount = Int(manifest.totalFiles)
        entry.totalBytes = activity?.bytesTransferred ?? manifest.totalBytes
        entry.state = activity?.state
            ?? (session.result.succeeded
                ? FileTransferTaskState.clipboardReady.wireValue
                : FileTransferTaskState.failed.wireValue)
        entry.errorMessage = activity?.errorMessage ?? (session.result.succeeded ? "" : session.result.message)
        entry.startedUnixMs = startedUnixMs
        entry.finishedUnixMs = FileTransferProtocol.nowUnixMs()
        entry.peakBytesPerSecond = Self.peakBytesPerSecond(
            bytes: entry.totalBytes,
            startedUnixMs: entry.startedUnixMs,
            finishedUnixMs: entry.finishedUnixMs
        )
        let history = queue.sync { self.historyStore }
        history?.add(entry)
        if let history, entry.state == FileTransferTaskState.clipboardReady.wireValue {
            history.markClipboardReady(id: transferID)
        }
    }

    private static func peakBytesPerSecond(bytes: Int64, startedUnixMs: Int64, finishedUnixMs: Int64) -> Int64 {
        let seconds = max(1, (finishedUnixMs - startedUnixMs) / 1000)
        return bytes / seconds
    }

    private func send(_ scan: FileTransferScanResult, to target: FileTransferPairedDevice) async throws {
        guard let identity = queue.sync(execute: { self.identity }) else {
            throw FileTransferProtocolError("server_certificate_missing")
        }
        guard !target.address.isEmpty, target.port > 0, let port = UInt16(exactly: target.port) else {
            throw FileTransferProtocolError("peer_unavailable")
        }
        guard let secIdentity = identity.secIdentity else {
            throw FileTransferTransportError.notReady
        }
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        let policy = FileTransferTLSPolicy(
            localIdentity: secIdentity,
            pinnedPeer: target.certificatePin,
            requireClientCertificate: true
        )
        let connection = try FileTransferConnector.connect(host: target.address, port: port, policy: policy)
        defer { connection.cancel() }
        try await start(connection)

        let manifest = scan.manifest
        var handles: [Int: FileHandle] = [:]
        defer {
            for handle in handles.values { try? handle.close() }
        }
        let sender = FileTransferSenderSession(local: local, manifest: manifest) { entryIndex, chunkIndex in
            try Self.readChunk(
                scan: scan,
                manifest: manifest,
                handles: &handles,
                entryIndex: entryIndex,
                chunkIndex: chunkIndex
            )
        }
        try await runSenderLoop(sender, on: connection)
    }

    private static func readChunk(
        scan: FileTransferScanResult,
        manifest: FileTransferManifest,
        handles: inout [Int: FileHandle],
        entryIndex: Int,
        chunkIndex: Int
    ) throws -> Data {
        guard entryIndex >= 0, entryIndex < manifest.entries.count,
              let source = scan.sources[entryIndex] else {
            throw FileTransferProtocolError("source_missing")
        }
        let entry = manifest.entries[entryIndex]
        let expectedLength = Int(manifest.chunkLength(for: entry, chunkIndex: chunkIndex))
        if entry.isDirectory { return Data() }
        let handle: FileHandle
        if let existing = handles[entryIndex] {
            handle = existing
        } else {
            handle = try FileHandle(forReadingFrom: source)
            handles[entryIndex] = handle
            let size = (try? FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber)?.int64Value ?? entry.size
            guard size == entry.size else { throw FileTransferProtocolError("source_changed") }
        }
        let offset = UInt64(chunkIndex) * UInt64(manifest.chunkSize)
        if (try? handle.offset()) ?? 0 != offset {
            try handle.seek(toOffset: offset)
        }
        let data = try handle.read(upToCount: expectedLength) ?? Data()
        guard data.count == expectedLength else { throw FileTransferProtocolError("source_changed") }
        return data
    }

    private func runSenderLoop(_ sender: FileTransferSenderSession, on connection: FileTransferConnection) async throws {
        var outgoing = try sender.start()
        while !sender.isComplete {
            if let frame = outgoing.first {
                outgoing.removeFirst()
                try await send(frame, on: connection)
                while outgoing.isEmpty && !sender.isComplete {
                    guard let reply = try await read(from: connection) else {
                        throw FileTransferTransportError.connectionClosed
                    }
                    outgoing.append(contentsOf: try sender.feed(reply))
                }
            } else {
                guard let reply = try await read(from: connection) else {
                    throw FileTransferTransportError.connectionClosed
                }
                outgoing.append(contentsOf: try sender.feed(reply))
            }
            if sender.result.state == .failed {
                throw FileTransferProtocolError(sender.result.reason.isEmpty ? "transfer_failed" : sender.result.reason)
            }
        }
        guard sender.result.succeeded else {
            throw FileTransferProtocolError(sender.result.reason.isEmpty ? "transfer_failed" : sender.result.reason)
        }
    }

    private func resolveTargetsLocked() -> [FileTransferPairedDevice] {
        guard let trustStore else { return [] }
        let devices = trustStore.snapshot().filter { !$0.address.isEmpty && $0.port > 0 }
        guard !devices.isEmpty else { return [] }
        if configuration.broadcastToAll { return devices }
        return [devices.first { $0.preferred } ?? devices[0]]
    }

    // MARK: - Receiving

    /// Entry point for an inbound `file-transfer/2` offer. The TLS identity is already verified by
    /// the pairing layer; this method applies the ADR-007 gate, the ADR-011 pin binding and then
    /// hands the connection to a receiver session.
    private func handleInboundDirectSend(
        _ connection: FileTransferConnection,
        peerPin: String,
        hello: FileTransferFrame
    ) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try await self.receiveDirectSend(connection, peerPin: peerPin, hello: hello)
            } catch {
                self.log("Inbound direct send failed: \(error.localizedDescription)")
                try? await self.sendErrorFrame(on: connection, reason: "connection_failed", message: "The transfer could not finish.")
                connection.cancel()
            }
        }
    }

    private func receiveDirectSend(
        _ connection: FileTransferConnection,
        peerPin: String,
        hello greeting: FileTransferFrame
    ) async throws {
        let config = queue.sync { self.configuration }
        let identity = queue.sync { self.identity }
        let trust = queue.sync { self.trustStore }
        let cache = queue.sync { self.cache }
        guard let identity, let trust, let cache else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "receive_disabled",
                message: "This device is not accepting files."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        guard config.enabled else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "receive_disabled",
                message: "Cross-device file clipboard is turned off on this Mac."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        guard greeting.type == FileTransferFrameType.hello else {
            try await sendErrorFrame(on: connection, reason: "hello_missing", message: "The connecting device did not identify itself.")
            return
        }
        let hello = try FileTransferControl.decode(FTHello.self, from: greeting)
        guard hello.protocolID == FileTransferProtocol.protocolIDV2 else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "unsupported_protocol",
                message: "The connecting device used an unsupported protocol version."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        guard hello.mode == FileTransferProtocol.modeOffer else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "pairing_unsupported",
                message: "The connecting device requested an unsupported mode."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        let deviceID = FileTransferCertificate.deviceID(forPin: peerPin)
        let isPaired = trust.findByPin(peerPin) != nil
        let gate = FileTransferPeerGate.decide(
            isPaired: isPaired,
            allowUnpairedOffers: config.allowUnpairedOffers,
            mode: hello.mode,
            protocolID: hello.protocolID
        )
        guard gate != .denied else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "pair_required",
                message: "This device is not paired with Paxclip here. Pair it in File transfer settings first."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        // ADR-011: the sender's declared device id must match the certificate that authenticated
        // the connection, otherwise a stolen or replayed greeting could reach the dialog.
        guard !hello.deviceID.isEmpty,
              hello.deviceID.caseInsensitiveCompare(deviceID) == .orderedSame else {
            try await send(FTHelloAck.refusal(
                mode: FileTransferProtocol.modeOffer, reason: "device_id_mismatch",
                message: "The sender's identity does not match its certificate."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }

        try await start(connection)
        var handedOffCleanly = false
        defer { if !handedOffCleanly { connection.cancel() } }

        let startedUnixMs = FileTransferProtocol.nowUnixMs()
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        // The trust lookup runs inside a `@Sendable` session closure, so hand it a snapshot of
        // the paired pins instead of the store itself.
        let trustedPins = Set(trust.snapshot().map(\.certificatePin))
        let session = FileTransferOfferReceiverSession(
            local: local,
            limits: FileTransferLimits.limitsV2(),
            peerAddress: connection.remoteAddress,
            trustLookup: { pin in trustedPins.contains(pin) }
        )

        updateActivityLocked(hello.transferID ?? "") { activity in
            activity.direction = FileTransferTaskRecord.directionReceive
            activity.peerName = hello.deviceName
            activity.state = FileTransferTaskState.offered.wireValue
            activity.summary = hello.transferID ?? ""
        }

        session.onPresentOffer = { [weak self] context, _ in
            self?.admitDirectSendOffer(context, session: session, connection: connection, peerPin: peerPin)
        }
        session.onFinished = { [weak self] result in
            let id = session.offer?.transferID ?? ""
            Task { [weak self] in
                await self?.finishDirectSendReceive(
                    session: session, result: result, transferID: id,
                    peerDeviceID: deviceID, peerPin: peerPin, startedUnixMs: startedUnixMs
                )
            }
        }

        let context = OfferReceiveContext(session: session, connection: connection, peerPin: peerPin)
        var outgoing = try session.feed(greeting, peerPin: peerPin)
        while !session.isComplete {
            for frame in outgoing {
                await sendSerialized(frame, context: context)
            }
            if session.isComplete { break }
            guard let frame = try await read(from: connection) else {
                throw FileTransferTransportError.connectionClosed
            }
            outgoing = try session.feed(frame, peerPin: peerPin)
        }
        if session.result.succeeded {
            handedOffCleanly = true
            await waitForRemoteClose(connection)
        }
        notifyChange()
    }

    /// Admission control for one valid offer (ADR-009). A busy queue answers the frozen `busy`
    /// reason; the per-device window drops the excess silently so a misbehaving peer gets no
    /// feedback loop.
    private func admitDirectSendOffer(
        _ context: FileTransferOfferRequestContext,
        session: FileTransferOfferReceiverSession,
        connection: FileTransferConnection,
        peerPin: String
    ) {
        let decision = offerQueue.enqueue(
            transferID: context.transferID,
            deviceID: context.deviceID,
            deviceName: context.deviceName,
            address: context.address,
            certificatePin: context.certificatePin,
            offer: context.offer
        )
        switch decision {
        case .present(let record):
            let receiveContext = OfferReceiveContext(session: session, connection: connection, peerPin: peerPin)
            receiveContext.keepAlive = startDialogKeepAlive(receiveContext)
            offerLock.withLock {
                activeOffers[record.transferID] = receiveContext
            }
            Task { @MainActor [weak self] in
                self?.onDirectSendOffer?(context) { answer in
                    Task { [weak self] in
                        await self?.resolvePendingDirectSend(record.transferID, answer: answer)
                    }
                }
            }
        case .busy:
            Task { [weak self] in
                await self?.resolvePendingDirectSend(
                    context.transferID,
                    answer: .decline(reason: "busy")
                )
            }
        case .tooManyOffers:
            session.cancel()
            connection.cancel()
        }
    }

    private func resolvePendingDirectSend(_ transferID: String, answer: FileTransferOfferAnswer?) async {
        let context = offerLock.withLock({ activeOffers[transferID] })
        guard let context else { return }
        context.keepAlive?.cancel()
        if case .save = answer {
            // A Save grants this unpaired peer a memory-only 15-minute pass (ADR-007).
            sessionGrant.grant(pin: context.peerPin)
        }
        let frames = try? context.session.resolveOffer(answer, peerPin: context.peerPin)
        offerQueue.markResolved(transferID)
        for frame in frames ?? [] {
            await sendSerialized(frame, context: context)
        }
    }

    private func expireActiveDirectSend(_ item: FileTransferPendingOffer) async {
        let context = offerLock.withLock({ activeOffers.removeValue(forKey: item.transferID) })
        guard let context else { return }
        context.keepAlive?.cancel()
        let frames = try? context.session.expireOffer()
        for frame in frames ?? [] {
            await sendSerialized(frame, context: context)
        }
        await MainActor.run { [weak self] in
            self?.onDirectSendOfferExpired?(item.transferID)
        }
    }

    private func finishDirectSendReceive(
        session: FileTransferOfferReceiverSession,
        result: FileTransferTransferResult,
        transferID: String,
        peerDeviceID: String,
        peerPin: String,
        startedUnixMs: Int64
    ) async {
        let context = offerLock.withLock({ activeOffers.removeValue(forKey: transferID) })
        context?.keepAlive?.cancel()

        if result.succeeded {
            // Direct delivery (ADR-006): the files already sit in the folder the user picked.
            // They never enter the clipboard cache and are never written to the clipboard;
            // COMPLETED is terminal for delivery=direct.
            let paths = result.publishedPaths
            guard !paths.isEmpty else {
                updateActivityLocked(transferID) { activity in
                    activity.state = FileTransferTaskState.failed.wireValue
                    activity.errorMessage = "The files arrived but nothing was written to the chosen folder."
                }
                recordDirectReceiveHistory(session: session, peerDeviceID: peerDeviceID, startedUnixMs: startedUnixMs)
                sessionGrant.revoke(pin: peerPin)
                notifyChange()
                return
            }
            if session.shouldOpenFolder, !session.publishedRoot.isEmpty {
                let root = session.publishedRoot
                await MainActor.run {
                    NSWorkspace.shared.open(URL(fileURLWithPath: root))
                }
            }
            updateActivityLocked(transferID) { activity in
                activity.state = FileTransferTaskState.completed.wireValue
                activity.bytesTransferred = session.offer?.bytesEstimate ?? 0
                activity.errorMessage = ""
            }
            log("Received \(paths.count) item(s) from another device and saved them to the chosen folder.")
        } else {
            let terminal = result.state.isTerminal ? result.state : FileTransferTaskState.failed
            updateActivityLocked(transferID) { activity in
                activity.state = terminal.wireValue
                activity.errorMessage = result.message.isEmpty ? result.reason : result.message
            }
            // The landing folder and its part files stay on disk for a same-folder resume; record
            // them so the retention sweep can remove them once they expire (ADR-006 / ADR-010).
            let parts = session.abandonedPartPaths
            if !parts.isEmpty {
                pendingParts.add(FileTransferPendingPartRecord(
                    transferID: transferID,
                    rootPath: session.publishedRoot,
                    parts: parts,
                    createdAtUnixMs: startedUnixMs
                ))
            }
        }
        recordDirectReceiveHistory(session: session, peerDeviceID: peerDeviceID, startedUnixMs: startedUnixMs)
        sessionGrant.revoke(pin: peerPin)
        notifyChange()
    }

    /// Periodic PING while a direct-send dialog waits for the user (ADR-009). The sender answers
    /// with PONG; both offer sessions tolerate PONG so it never disturbs their phase machine.
    private func startDialogKeepAlive(_ context: OfferReceiveContext) -> Task<Void, Never> {
        Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(FileTransferOfferQueue.keepAliveMilliseconds) * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                guard let ping = try? FileTransferControl.frame(type: FileTransferFrameType.ping, FTEmptyPayload()) else {
                    continue
                }
                await self.sendSerialized(ping, context: context)
            }
        }
    }

    private func recordDirectReceiveHistory(
        session: FileTransferOfferReceiverSession,
        peerDeviceID: String,
        startedUnixMs: Int64
    ) {
        let transferID = session.offer?.transferID ?? ""
        lock.lock()
        let activity = activitySnapshots[transferID]
        lock.unlock()
        var entry = FileTransferHistoryEntry()
        entry.id = transferID
        entry.direction = FileTransferTaskRecord.directionReceive
        entry.peerDeviceID = peerDeviceID
        entry.peerName = activity?.peerName ?? ""
        entry.summary = activity?.summary ?? session.offer?.formattedEstimates ?? ""
        entry.fileCount = Int(session.offer?.entriesEstimate ?? 0)
        entry.totalBytes = activity?.bytesTransferred ?? session.offer?.bytesEstimate ?? 0
        entry.state = activity?.state
            ?? (session.result.succeeded
                ? FileTransferTaskState.completed.wireValue
                : FileTransferTaskState.failed.wireValue)
        entry.errorMessage = session.result.succeeded ? "" : (session.result.message.isEmpty ? session.result.reason : session.result.message)
        entry.startedUnixMs = startedUnixMs
        entry.finishedUnixMs = FileTransferProtocol.nowUnixMs()
        entry.peakBytesPerSecond = Self.peakBytesPerSecond(
            bytes: entry.totalBytes,
            startedUnixMs: entry.startedUnixMs,
            finishedUnixMs: entry.finishedUnixMs
        )
        queue.sync { self.historyStore }?.add(entry)
    }

    /// Sends one frame through the per-offer serial queue so a dialog answer never interleaves
    /// bytes with the receiving loop on the same connection.
    private func sendSerialized(_ frame: FileTransferFrame, context: OfferReceiveContext) async {
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                context.writeQueue.async {
                    context.connection.send(frame) { continuation.resume(with: $0) }
                }
            }
        } catch {
            log("The direct-send reply could not be delivered: \(error.localizedDescription)")
        }
    }

    private func handleInboundTransfer(
        _ connection: FileTransferConnection,
        peerPin: String,
        hello: FileTransferFrame
    ) {
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                try await self.receive(connection, peerPin: peerPin, hello: hello)
            } catch {
                self.log("Inbound file transfer failed: \(error.localizedDescription)")
                try? await self.sendErrorFrame(on: connection, reason: "connection_failed", message: "The transfer could not finish.")
                connection.cancel()
            }
        }
    }

    private func receive(
        _ connection: FileTransferConnection,
        peerPin: String,
        hello greeting: FileTransferFrame
    ) async throws {
        let config = queue.sync { self.configuration }
        let cache = queue.sync { self.cache }
        let identity = queue.sync { self.identity }
        let startedUnixMs = FileTransferProtocol.nowUnixMs()
        guard let cache, let identity else {
            try await sendErrorFrame(on: connection, reason: "receive_disabled", message: "This device is not accepting files.")
            return
        }
        try await start(connection)
        // A successful handoff leaves the connection to the sender: it closes once it has read
        // the terminal task-state frame, and cancelling here can race ahead of those bytes.
        var handedOffCleanly = false
        defer { if !handedOffCleanly { connection.cancel() } }

        // The pairing layer already consumed the greeting while routing by mode.
        guard greeting.type == FileTransferFrameType.hello else {
            try await sendErrorFrame(on: connection, reason: "hello_missing", message: "The connecting device did not identify itself.")
            return
        }
        let hello = try FileTransferControl.decode(FTHello.self, from: greeting)
        guard hello.mode == "transfer" else {
            try await sendErrorFrame(on: connection, reason: "pairing_unsupported", message: "The connecting device requested an unsupported mode.")
            return
        }
        let deviceID = FileTransferCertificate.deviceID(forPin: peerPin)
        guard queue.sync(execute: { self.trustStore?.findByPin(peerPin) }) != nil else {
            try await send(FTHelloAck.refusal(
                mode: "transfer", reason: "pair_required",
                message: "This device is not paired with Paxclip here. Pair it in File transfer settings first."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }
        guard config.enabled, config.autoReceive else {
            try await send(FTHelloAck.refusal(
                mode: "transfer", reason: "receive_disabled",
                message: "This device is not accepting files automatically. Turn on automatic receive in File transfer settings."
            ).frame(ofType: FileTransferFrameType.helloAck), on: connection)
            return
        }

        let box = ReceiverBox()
        let local = FTPairingEndpointIdentity(pin: identity.pin, name: identity.name)
        let session = FileTransferReceiverSession(
            local: local,
            limits: FileTransferLimits(),
            prepare: { manifest in
                let receiver = FileTransferReceiver(
                    cache: cache,
                    manifest: manifest,
                    peerDeviceID: deviceID,
                    peerName: hello.deviceName
                )
                let existing = try receiver.prepare()
                box.receiver = receiver
                return existing
            },
            writeChunk: { entry, chunk, data in
                try box.receiver?.writeChunk(entryIndex: entry, chunkIndex: chunk, data: data)
            },
            verifyEntry: { entry in
                (try? box.receiver?.verifyEntry(entry)) ?? false
            },
            commit: { _ in
                try box.receiver?.commit() ?? []
            }
        )

        updateActivityLocked(hello.transferID ?? "") { activity in
            activity.direction = FileTransferTaskRecord.directionReceive
            activity.peerName = hello.deviceName
            activity.state = FileTransferTaskState.accepted.wireValue
        }

        var outgoing = try session.feed(greeting, peerPin: peerPin)
        while true {
            for frame in outgoing {
                try await send(frame, on: connection)
            }
            if session.isComplete { break }
            guard let frame = try await read(from: connection) else {
                throw FileTransferTransportError.connectionClosed
            }
            outgoing = try session.feed(frame, peerPin: peerPin)
        }

        guard let receiver = box.receiver else { return }
        if session.result.succeeded {
            if session.manifest?.payload == FileTransferProtocol.payloadText {
                try await finishTextReceive(session: session, receiver: receiver, cache: cache)
            } else {
                try await finishFileReceive(session: session, receiver: receiver, cache: cache)
            }
            handedOffCleanly = true
            // Releasing the connection here would deallocate it and cancel the socket before
            // the sender has necessarily read the terminal task-state frames. Hold it until
            // the sender (which owns the send direction) closes, or a short grace period.
            await waitForRemoteClose(connection)
        } else {
            receiver.fail(session.result.reason, session.result.message)
        }
        recordReceiveHistory(session: session, peerDeviceID: deviceID, startedUnixMs: startedUnixMs)
        notifyChange()
    }

    private func finishFileReceive(
        session: FileTransferReceiverSession,
        receiver: FileTransferReceiver,
        cache: FileTransferCache
    ) async throws {
        let paths = session.result.publishedPaths
        guard !paths.isEmpty else {
            receiver.fail("nothing_to_publish", "The files arrived but there was nothing to put on the clipboard.")
            return
        }
        let published = await MainActor.run { [weak self] in
            self?.onPublishFiles?(paths) ?? false
        }
        if published {
            receiver.markClipboardReady()
            cache.protectAll(paths, until: Date().addingTimeInterval(cache.retention))
            notePublishedFiles(paths)
            updateActivityLocked(session.manifest?.transferID ?? "") { activity in
                activity.state = FileTransferTaskState.clipboardReady.wireValue
                activity.bytesTransferred = session.manifest?.totalBytes ?? 0
                activity.errorMessage = ""
            }
            log("Received \(paths.count) item(s) from another device and placed them on the clipboard.")
        } else {
            receiver.noteClipboardFailure("The files were received, but another program was holding the clipboard.")
            updateActivityLocked(session.manifest?.transferID ?? "") { activity in
                activity.state = FileTransferTaskState.completed.wireValue
                activity.errorMessage = "The files were received, but another program was holding the clipboard."
            }
        }
    }

    private func finishTextReceive(
        session: FileTransferReceiverSession,
        receiver: FileTransferReceiver,
        cache: FileTransferCache
    ) async throws {
        let path = session.result.publishedPaths.first ?? ""
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var published = false
        if !text.isEmpty {
            published = await MainActor.run { [weak self] in
                self?.onPublishText?(text) ?? false
            }
        }
        if published {
            receiver.markClipboardReady()
            notePublishedText(text)
            try? FileManager.default.removeItem(atPath: path)
            updateActivityLocked(session.manifest?.transferID ?? "") { activity in
                activity.state = FileTransferTaskState.clipboardReady.wireValue
                activity.summary = Localization.format("Clipboard text ({0} characters)", text.count)
                activity.currentEntry = activity.summary
                activity.errorMessage = ""
            }
            log("Received clipboard text from another device.")
        } else {
            receiver.noteClipboardFailure("The text arrived, but another program was holding the clipboard.")
            updateActivityLocked(session.manifest?.transferID ?? "") { activity in
                activity.state = FileTransferTaskState.completed.wireValue
                activity.errorMessage = "The text arrived, but another program was holding the clipboard."
            }
        }
        _ = cache
    }

    // MARK: - Echo suppression

    private func notePublishedFiles(_ paths: [String]) {
        lock.lock()
        lastPublishedPaths = paths
        lastPublishedPathsAt = Date()
        lock.unlock()
    }

    private func notePublishedText(_ text: String) {
        lock.lock()
        lastPublishedText = text
        lastPublishedTextAt = Date()
        lock.unlock()
    }

    private func isOwnClipboardWriteLocked(_ paths: [String]) -> Bool {
        guard Date().timeIntervalSince(lastPublishedPathsAt) <= 10 else { return false }
        guard lastPublishedPaths.count == paths.count else { return false }
        let expected = Set(lastPublishedPaths.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return paths.allSatisfy { expected.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
    }

    private func isOwnTextWriteLocked(_ text: String) -> Bool {
        guard Date().timeIntervalSince(lastPublishedTextAt) <= 10 else { return false }
        return lastPublishedText == text
    }

    // MARK: - Activities and logging

    private func updateActivityLocked(_ transferID: String, _ mutate: (inout FileTransferActivitySnapshot) -> Void) {
        lock.lock()
        if activitySnapshots[transferID] == nil {
            var activity = FileTransferActivitySnapshot()
            activity.transferID = transferID
            activitySnapshots[transferID] = activity
        }
        mutate(&activitySnapshots[transferID]!)
        activitySnapshots[transferID]!.updatedUnixMs = FileTransferProtocol.nowUnixMs()
        lock.unlock()
    }

    private func setLastErrorLocked(_ message: String) {
        lock.lock()
        lastError = message
        lock.unlock()
    }

    private func log(_ message: String) {
        Task { @MainActor [weak self] in
            self?.onLog?(message)
        }
    }

    private func notifyChange() {
        Task { @MainActor [weak self] in
            self?.onChanged?()
        }
    }

    private func awaitMain(_ body: @MainActor () -> Void) async {
        await MainActor.run(body: body)
    }

    // MARK: - Transport helpers

    private func start(_ connection: FileTransferConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.start { continuation.resume(with: $0) }
        }
    }

    private func send(_ frame: FileTransferFrame, on connection: FileTransferConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(frame) { continuation.resume(with: $0) }
        }
    }

    private func read(from connection: FileTransferConnection) async throws -> FileTransferFrame? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<FileTransferFrame?, Error>) in
            connection.readFrame { continuation.resume(with: $0) }
        }
    }

    /// Waits briefly for the peer to close a connection the receiver is done with. The wait
    /// keeps the connection (and therefore the TLS session) alive instead of letting its
    /// deallocation race the sender's final reads.
    private func waitForRemoteClose(_ connection: FileTransferConnection) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [connection] in
                try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    connection.readFrame { _ in continuation.resume(returning: ()) }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func sendErrorFrame(on connection: FileTransferConnection, reason: String, message: String) async throws {
        try await send(
            FileTransferControl.frame(type: FileTransferFrameType.errorFrame, FTErrorFrame(reason: reason, message: message)),
            on: connection
        )
    }

    // MARK: - Utilities

    private static func isCopyOperation(_ operation: String) -> Bool {
        let value = operation.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return true }
        if value.range(of: "Move", options: .caseInsensitive) != nil { return false }
        return value.range(of: "Copy", options: .caseInsensitive) != nil
    }

    private static func cleanPaths<S: Sequence>(_ paths: S) -> [String] where S.Element == String {
        var seen = Set<String>()
        var result: [String] = []
        for path in paths {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}

// MARK: - Network address helper

public enum FileTransferNetworkAddresses {
    /// The first usable IPv4 address, preferring the primary interface. Used by the pairing UI so a
    /// user can type the address of the other Mac without discovery.
    public static func primaryIPv4() -> String? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return nil }
        defer { freeifaddrs(head) }

        var fallback: String?
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(cString: hostname)
            guard FileTransferLocalNetworkPolicy.isAllowedNonLoopbackIPv4(ip) else { continue }
            if fallback == nil { fallback = ip }
            if String(cString: interface.ifa_name) == "en0" { return ip }
        }
        return fallback
    }
}
