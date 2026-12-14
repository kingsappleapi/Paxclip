import CryptoKit
import Foundation

/// Ephemeral P-256 ECDH for a single pairing exchange. Public points travel as
/// SEC1 uncompressed bytes (`0x04 || X || Y`) so every platform derives the same
/// 32-byte shared secret. Ported from `src/FileTransferKeyAgreement.cs`.
public struct FileTransferKeyAgreement: Sendable {
    private let privateKey: P256.KeyAgreement.PrivateKey

    public init() {
        privateKey = P256.KeyAgreement.PrivateKey()
    }

    /// SEC1 uncompressed point: `0x04 || X || Y` (65 bytes).
    public var publicPoint: Data {
        Data(privateKey.publicKey.x963Representation)
    }

    public func sharedSecret(withPeerPoint point: Data) throws -> Data {
        guard point.count == 65, point.first == 0x04 else {
            throw FileTransferProtocolError("pairing_key_invalid")
        }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: [UInt8](point))
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        return shared.withUnsafeBytes { Data($0) }
    }
}

/// Pairing math shared by both sides. The six-digit code never crosses the
/// wire; it keys a proof bound to both certificate pins and a fresh ephemeral
/// ECDH secret, so a relayed or replayed attempt cannot succeed.
public enum FileTransferPairing {
    public static let clientRole = "c2s"
    public static let serverRole = "s2c"
    public static let domain = "clipman-pair/1"

    public static func deriveProof(
        role: String,
        code: String,
        clientPin: String,
        serverPin: String,
        sharedSecret: Data
    ) -> String {
        var keyMaterial = sharedSecret
        keyMaterial.append(Data(domain.utf8))
        let key = Data(SHA256.hash(data: keyMaterial))
        let binding = "\(domain)|\(role)|\(code)|\(clientPin)|\(serverPin)"
        return FileTransferHashing.hmacSHA256(key: key, data: Data(binding.utf8)).base64EncodedString()
    }

    public static func verifyProof(expected: String, supplied: String) -> Bool {
        guard let left = Data(base64Encoded: expected),
              let right = Data(base64Encoded: supplied) else { return false }
        return FileTransferHashing.constantTimeEquals(left, right)
    }

    public static func newCode() -> String {
        var random = SystemRandomNumberGenerator()
        let value = UInt32(truncatingIfNeeded: random.next()) % 1_000_000
        return String(format: "%06d", value)
    }

    /// Human-readable fingerprint shown on the approval prompt: first 16 hex
    /// characters of the pin, grouped into four blocks of four.
    public static func fingerprint(pin: String) -> String {
        let prefix = String(pin.prefix(16))
        var groups: [String] = []
        var index = prefix.startIndex
        while index < prefix.endIndex {
            let end = prefix.index(index, offsetBy: 4, limitedBy: prefix.endIndex) ?? prefix.endIndex
            groups.append(String(prefix[index..<end]))
            index = end
        }
        return groups.joined(separator: "-")
    }
}

/// The six-digit-code pairing window: 60 seconds and at most five failures.
public struct FileTransferPairingWindow: Sendable, Equatable {
    public let code: String
    public let expiresAt: Date
    public var attempts: Int

    public static let durationSeconds: TimeInterval = 60
    public static let maximumAttempts = 5

    public init(now: Date = Date(), code: String = FileTransferPairing.newCode()) {
        self.code = code
        self.expiresAt = now.addingTimeInterval(Self.durationSeconds)
        self.attempts = 0
    }

    public func isOpen(at now: Date = Date()) -> Bool {
        now < expiresAt && attempts < Self.maximumAttempts
    }

    public mutating func noteFailure() {
        attempts += 1
    }
}

/// Snapshot of an incoming request-to-pair, shown in the approval dialog.
public struct FileTransferPairRequest: Sendable, Equatable {
    public var deviceID: String
    public var deviceName: String
    public var address: String
    public var certificatePin: String

    public init(deviceID: String, deviceName: String, address: String, certificatePin: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.address = address
        self.certificatePin = certificatePin
    }

    public var fingerprint: String { FileTransferPairing.fingerprint(pin: certificatePin) }
}

/// Only one approval prompt may be active at a time (`pairing_busy`).
public struct FileTransferPairRequestState: Sendable, Equatable {
    public var request: FileTransferPairRequest?
    public var expiresAt: Date?

    public static let approvalSeconds: TimeInterval = 45

    public init() {}

    public mutating func begin(_ request: FileTransferPairRequest, now: Date = Date()) -> Bool {
        if isPending(at: now) { return false }
        self.request = request
        self.expiresAt = now.addingTimeInterval(Self.approvalSeconds)
        return true
    }

    public func isPending(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return now < expiresAt
    }

    public mutating func clear() {
        request = nil
        expiresAt = nil
    }
}
