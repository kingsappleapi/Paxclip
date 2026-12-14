import Foundation

/// One offer waiting for the receiver's decision. Kept in memory only, exactly like the
/// confirmation grant behind it.
public struct FileTransferPendingOffer: Sendable, Equatable {
    public var transferID: String
    public var deviceID: String
    public var deviceName: String
    public var address: String
    public var certificatePin: String
    public var offer: FileTransferOffer
    public var enqueuedAtUnixMs: Int64
    /// Set when the answer leaves the dialog; used by the UI to close its window.
    public var resolved: Bool

    public init(
        transferID: String,
        deviceID: String,
        deviceName: String,
        address: String,
        certificatePin: String,
        offer: FileTransferOffer,
        enqueuedAtUnixMs: Int64,
        resolved: Bool = false
    ) {
        self.transferID = transferID
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.address = address
        self.certificatePin = certificatePin
        self.offer = offer
        self.enqueuedAtUnixMs = enqueuedAtUnixMs
        self.resolved = resolved
    }

    public func isExpired(now: Int64) -> Bool {
        offer.isExpired(now: now)
    }
}

public enum FileTransferOfferQueueDecision: Sendable, Equatable {
    case present(FileTransferPendingOffer)
    case busy
    case tooManyOffers
}

/// Receiver-side admission control for incoming offers (ADR-009): at most two undecided offers,
/// at most three from one device per minute, and a 60-second lifetime. The queue never touches
/// disk; a refused offer must leave the destination folder untouched.
public final class FileTransferOfferQueue: @unchecked Sendable {
    public static let maximumPendingOffers = 2
    public static let maximumOffersPerDeviceWindow = 3
    public static let perDeviceWindowMilliseconds: Int64 = 60_000
    public static let keepAliveMilliseconds: Int64 = 15_000

    public init() {}

    private let lock = NSLock()
    private var pending: [String: FileTransferPendingOffer] = [:]
    private var recentByDevice: [String: [Int64]] = [:]

    /// Called for every offer that expires, so the presentation layer can close its dialog.
    public var onExpired: (@Sendable (FileTransferPendingOffer) -> Void)?

    /// Adds an offer if the limits allow it. Returns `.present` with the pending record, or the
    /// stable refusal the caller should send back to the sender.
    public func enqueue(
        transferID: String,
        deviceID: String,
        deviceName: String,
        address: String,
        certificatePin: String,
        offer: FileTransferOffer,
        now: Int64 = FileTransferProtocol.nowUnixMs()
    ) -> FileTransferOfferQueueDecision {
        lock.lock()
        defer { lock.unlock() }
        noteAttemptLocked(deviceID: deviceID, now: now)
        let attempts = recentByDevice[deviceID]?.count ?? 0
        guard attempts <= FileTransferOfferQueue.maximumOffersPerDeviceWindow else {
            return .tooManyOffers
        }
        let openCount = pending.values.filter { !$0.resolved }.count
        guard openCount < FileTransferOfferQueue.maximumPendingOffers else {
            return .busy
        }
        let record = FileTransferPendingOffer(
            transferID: transferID,
            deviceID: deviceID,
            deviceName: deviceName,
            address: address,
            certificatePin: certificatePin,
            offer: offer,
            enqueuedAtUnixMs: now
        )
        pending[transferID] = record
        return .present(record)
    }

    public func markResolved(_ transferID: String) {
        lock.lock()
        pending[transferID]?.resolved = true
        lock.unlock()
    }

    public func remove(_ transferID: String) {
        lock.lock()
        pending.removeValue(forKey: transferID)
        lock.unlock()
    }

    public func pendingOffers() -> [FileTransferPendingOffer] {
        lock.lock()
        defer { lock.unlock() }
        return pending.values.sorted { $0.enqueuedAtUnixMs < $1.enqueuedAtUnixMs }
    }

    public func pendingCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.values.filter { !$0.resolved }.count
    }

    /// Returns and forgets every offer whose 60 seconds elapsed, firing `onExpired` for each.
    @discardableResult
    public func expireOffers(now: Int64 = FileTransferProtocol.nowUnixMs()) -> [FileTransferPendingOffer] {
        lock.lock()
        let expired = pending.values.filter { $0.isExpired(now: now) }
        for item in expired { pending.removeValue(forKey: item.transferID) }
        lock.unlock()
        for item in expired { onExpired?(item) }
        return expired
    }

    /// Whether a keep-alive PING is due for a dialog that opened at `openedUnixMs`.
    public func isKeepAliveDue(openedUnixMs: Int64, lastPingUnixMs: Int64, now: Int64) -> Bool {
        now - lastPingUnixMs >= FileTransferOfferQueue.keepAliveMilliseconds
    }

    private func noteAttemptLocked(deviceID: String, now: Int64) {
        guard !deviceID.isEmpty else { return }
        var stamps = recentByDevice[deviceID] ?? []
        stamps.removeAll { now - $0 > FileTransferOfferQueue.perDeviceWindowMilliseconds }
        stamps.append(now)
        recentByDevice[deviceID] = stamps
    }
}
