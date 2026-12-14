import ClipmanCore
import Security
import XCTest
@testable import Paxclip

private final class LoopbackIdentityStore: FileTransferIdentityKeyStoring {
    var keys: [Data: SecKey] = [:]
    var certificates: [String: Data] = [:]

    func privateKey(tag: Data) throws -> SecKey? { keys[tag] }

    func createPrivateKey(tag: Data, label: String) throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrIsPermanent as String: false
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw FileTransferIdentityError.keyUnavailable
        }
        keys[tag] = key
        return key
    }

    func deletePrivateKey(tag: Data) throws { keys.removeValue(forKey: tag) }
    func certificateDER(account: String) throws -> Data? { certificates[account] }
    func saveCertificateDER(_ der: Data, account: String) throws { certificates[account] = der }
    func deleteCertificateDER(account: String) throws { certificates.removeValue(forKey: account) }
}

private final class RequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: FileTransferPairRequest?
    var request: FileTransferPairRequest? {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}

final class FileTransferPairingServiceTests: XCTestCase {
    private func identity(seed: String) throws -> (identity: FileTransferIdentity, url: URL) {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-service-\(seed)-\(UUID().uuidString)")
        let identity = try FileTransferIdentity.loadOrCreate(
            directory: url, deviceName: seed, machine: seed, store: LoopbackIdentityStore()
        )
        return (identity, url)
    }

    private func startListener(_ service: FileTransferPairingService) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { continuation in
            do {
                try service.startListening(port: 0) { port in
                    continuation.resume(returning: port ?? 0)
                }
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    func testCodePairingOverLoopbackTLS() async throws {
        let (identityA, folderA) = try identity(seed: "MacA")
        let (identityB, folderB) = try identity(seed: "MacB")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let trustA = FileTransferTrustStore(directory: folderA.appendingPathComponent("trust"))
        let trustB = FileTransferTrustStore(directory: folderB.appendingPathComponent("trust"))
        let serviceA = FileTransferPairingService(identity: identityA, trustStore: trustA)
        let serviceB = FileTransferPairingService(identity: identityB, trustStore: trustB)
        defer { serviceB.stopListening() }

        let port = try await startListener(serviceB)
        XCTAssertGreaterThan(port, 0)

        let code = serviceB.beginPairing()
        XCTAssertEqual(code.count, 6)
        let result = await serviceA.pairWith(address: "127.0.0.1", port: port, code: code)

        XCTAssertEqual(result.succeeded, true, "reason: \(result.reason) — \(result.message)")
        XCTAssertEqual(result.peerPin, identityB.pin)
        XCTAssertEqual(result.peerDeviceID, identityB.deviceID)
        XCTAssertTrue(trustA.isTrusted(identityB.pin))
    }

    func testRequestPairingOverLoopbackTLS() async throws {
        let (identityA, folderA) = try identity(seed: "MacA")
        let (identityB, folderB) = try identity(seed: "MacB")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let trustA = FileTransferTrustStore(directory: folderA.appendingPathComponent("trust"))
        let trustB = FileTransferTrustStore(directory: folderB.appendingPathComponent("trust"))
        let serviceA = FileTransferPairingService(identity: identityA, trustStore: trustA)
        let serviceB = FileTransferPairingService(identity: identityB, trustStore: trustB)
        let seenRequest = RequestBox()
        serviceB.onPairRequest = { request, respond in
            seenRequest.request = request
            respond(true)
        }
        defer { serviceB.stopListening() }

        let port = try await startListener(serviceB)
        let result = await serviceA.requestPair(address: "127.0.0.1", port: port)

        XCTAssertEqual(result.succeeded, true, "reason: \(result.reason) — \(result.message)")
        XCTAssertEqual(result.peerPin, identityB.pin)
        XCTAssertEqual(seenRequest.request?.certificatePin, identityA.pin)
        XCTAssertEqual(seenRequest.request?.deviceName, "MacA")
        XCTAssertTrue(trustA.isTrusted(identityB.pin))
    }

    func testWrongCodeIsRejectedOverLoopbackTLS() async throws {
        let (identityA, folderA) = try identity(seed: "MacA")
        let (identityB, folderB) = try identity(seed: "MacB")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let serviceA = FileTransferPairingService(
            identity: identityA,
            trustStore: FileTransferTrustStore(directory: folderA.appendingPathComponent("trust"))
        )
        let serviceB = FileTransferPairingService(
            identity: identityB,
            trustStore: FileTransferTrustStore(directory: folderB.appendingPathComponent("trust"))
        )
        defer { serviceB.stopListening() }

        let port = try await startListener(serviceB)
        _ = serviceB.beginPairing()
        let result = await serviceA.pairWith(address: "127.0.0.1", port: port, code: "000000")

        XCTAssertEqual(result.succeeded, false)
        XCTAssertEqual(result.reason, "pairing_code_mismatch")
    }
}
