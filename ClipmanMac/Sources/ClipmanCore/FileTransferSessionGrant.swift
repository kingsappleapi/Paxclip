import Foundation

/// A receiver-side "this session is allowed" grant for an unpaired peer (ADR-007).
///
/// The grant is deliberately memory-only: it maps a certificate pin to an expiry date, is never
/// written to `paired-devices.json`, and is dropped when the connection ends. The next connection
/// must be confirmed by the user again. `FileTransferService` calls `grant(pin:)` only after the
/// user pressed Save on an offer from a device that is not in the trust store.
public final class FileTransferSessionGrant: @unchecked Sendable {
    public static let defaultDuration: TimeInterval = 15 * 60

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private let duration: TimeInterval
    private var expiryByPin: [String: Date] = [:]

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        duration: TimeInterval = FileTransferSessionGrant.defaultDuration
    ) {
        self.now = now
        self.duration = duration
    }

    /// Records that `pin` may open one direct-send session until `now + duration`.
    public func grant(pin: String) {
        guard !pin.isEmpty else { return }
        lock.lock()
        expiryByPin[pin] = now().addingTimeInterval(duration)
        lock.unlock()
    }

    public func isGranted(pin: String) -> Bool {
        guard !pin.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let expiry = expiryByPin[pin] else { return false }
        return now() <= expiry
    }

    public func revoke(pin: String) {
        lock.lock()
        expiryByPin.removeValue(forKey: pin)
        lock.unlock()
    }

    /// Drops every grant whose expiry has passed. Returns how many were removed.
    @discardableResult
    public func revokeExpired() -> Int {
        let current = now()
        lock.lock()
        defer { lock.unlock() }
        let expired = expiryByPin.filter { $0.value < current }.map(\.key)
        for pin in expired { expiryByPin.removeValue(forKey: pin) }
        return expired.count
    }

    public func removeAll() {
        lock.lock()
        expiryByPin.removeAll()
        lock.unlock()
    }
}

/// Decides whether an inbound connection may proceed, mirroring the three branches of ADR-007:
/// already paired, explicitly allowed while unpaired (v2 offers only), or refused.
public enum FileTransferPeerGate {
    public enum Decision: String, Sendable, Equatable {
        case paired
        case allowedUnpaired
        case denied
    }

    public static func decide(
        isPaired: Bool,
        allowUnpairedOffers: Bool,
        mode: String,
        protocolID: String
    ) -> Decision {
        if isPaired { return .paired }
        guard allowUnpairedOffers else { return .denied }
        // Unpaired devices may only use the explicit offer path; automatic clipboard sync stays
        // limited to paired peers (ADR-008).
        guard mode == FileTransferProtocol.modeOffer else { return .denied }
        guard protocolID == FileTransferProtocol.protocolIDV2 else { return .denied }
        return .allowedUnpaired
    }
}
