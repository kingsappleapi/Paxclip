import Security
import XCTest
@testable import ClipmanCore

final class FileTransferPairingTests: XCTestCase {
    private let clientPin = String(repeating: "a", count: 64)
    private let serverPin = String(repeating: "b", count: 64)

    func testPairingProofMatchesFixedVector() {
        let shared = Data("0123456789abcdef0123456789abcdef".utf8)
        let proof = FileTransferPairing.deriveProof(
            role: FileTransferPairing.clientRole,
            code: "123456",
            clientPin: clientPin,
            serverPin: serverPin,
            sharedSecret: shared
        )
        XCTAssertEqual(proof, "DqosFkHLqJ2R4Djj+6jrfjw/EQQwC0ygRMxl4UFfE7A=")

        let verifier = FileTransferPairing.deriveProof(
            role: FileTransferPairing.clientRole,
            code: "123456",
            clientPin: clientPin,
            serverPin: serverPin,
            sharedSecret: shared
        )
        XCTAssertTrue(FileTransferPairing.verifyProof(expected: verifier, supplied: proof))

        XCTAssertNotEqual(
            proof,
            FileTransferPairing.deriveProof(
                role: FileTransferPairing.serverRole, code: "123456",
                clientPin: clientPin, serverPin: serverPin, sharedSecret: shared
            )
        )
        XCTAssertNotEqual(
            proof,
            FileTransferPairing.deriveProof(
                role: FileTransferPairing.clientRole, code: "000000",
                clientPin: clientPin, serverPin: serverPin, sharedSecret: shared
            )
        )
        XCTAssertFalse(FileTransferPairing.verifyProof(expected: proof, supplied: "aGVsbG8="))
        XCTAssertFalse(FileTransferPairing.verifyProof(expected: proof, supplied: "not-base64!"))
    }

    func testEllipticCurveAgreementProducesTheSameSecret() throws {
        let alice = FileTransferKeyAgreement()
        let bob = FileTransferKeyAgreement()
        XCTAssertEqual(alice.publicPoint.count, 65)
        XCTAssertEqual(alice.publicPoint.first, 0x04)

        let aliceSecret = try alice.sharedSecret(withPeerPoint: bob.publicPoint)
        let bobSecret = try bob.sharedSecret(withPeerPoint: alice.publicPoint)
        XCTAssertEqual(aliceSecret.count, 32)
        XCTAssertEqual(aliceSecret, bobSecret)

        XCTAssertThrowsError(try alice.sharedSecret(withPeerPoint: Data([0x04, 0x01]))) { error in
            XCTAssertEqual((error as? FileTransferProtocolError)?.reason, "pairing_key_invalid")
        }
    }

    func testPairingCodeAndWindowLimits() {
        for _ in 0..<20 {
            let code = FileTransferPairing.newCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy { $0.isNumber })
        }

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        var window = FileTransferPairingWindow(now: now, code: "123456")
        XCTAssertTrue(window.isOpen(at: now))
        XCTAssertTrue(window.isOpen(at: now.addingTimeInterval(59)))
        XCTAssertFalse(window.isOpen(at: now.addingTimeInterval(61)))
        for _ in 0..<5 { window.noteFailure() }
        XCTAssertFalse(window.isOpen(at: now))
    }

    func testPairRequestFingerprintAndSinglePendingApproval() {
        let request = FileTransferPairRequest(
            deviceID: FileTransferCertificate.deviceID(forPin: clientPin),
            deviceName: "Office Mac",
            address: "192.168.1.20",
            certificatePin: clientPin
        )
        XCTAssertEqual(request.fingerprint, "aaaa-aaaa-aaaa-aaaa")

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        var state = FileTransferPairRequestState()
        XCTAssertTrue(state.begin(request, now: now))
        XCTAssertTrue(state.isPending(at: now.addingTimeInterval(44)))
        XCTAssertFalse(state.isPending(at: now.addingTimeInterval(46)))
        var second = state
        XCTAssertFalse(second.begin(request, now: now))
        second.clear()
        XCTAssertFalse(second.isPending(at: now))
    }

    func testCertificateDERParsesAndIdentityUsesCertificateBytes() throws {
        let der = try FileTransferCertificate.buildDER(
            commonName: FileTransferCertificate.safeCommonName("Office, Mac"),
            publicKeyPoint: FileTransferKeyAgreement().publicPoint,
            notBefore: Date(timeIntervalSince1970: 1_790_000_000),
            notAfter: Date(timeIntervalSince1970: 2_100_000_000),
            serial: Data([0x01, 0x02, 0x03, 0x04])
        ) { digest in
            // Parsing does not verify the signature; return a well-formed DER
            // ECDSA signature so only the structure is under test here.
            FileTransferASN1.sequence([FileTransferASN1.integer(1), FileTransferASN1.integer(1)])
        }

        XCTAssertNotNil(SecCertificateCreateWithData(nil, der as CFData))
        let pin = FileTransferCertificate.pin(certificateDER: der)
        XCTAssertEqual(pin.count, 64)
        XCTAssertTrue(FileTransferProtocol.isSha256Hex(pin))
        XCTAssertEqual(
            FileTransferCertificate.deviceID(forPin: pin),
            "did:clipman:cert:" + pin.prefix(32)
        )
        XCTAssertEqual(FileTransferCertificate.safeCommonName("Office, Mac"), "Office  Mac")
    }

    func testTrustStorePersistsAcrossReloads() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-trust-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = FileTransferTrustStore(directory: root)
        XCTAssertTrue(store.snapshot().isEmpty)

        let first = try store.upsert(
            pin: clientPin, deviceID: "did:one", name: "Office", address: "192.168.1.20",
            port: 33001, now: 1_790_000_000_000
        )
        XCTAssertTrue(first.preferred)
        XCTAssertTrue(store.isTrusted(clientPin))
        XCTAssertEqual(store.findByPin(clientPin)?.name, "Office")

        try store.upsert(
            pin: serverPin, deviceID: "did:two", name: "Laptop", address: "192.168.1.21",
            port: 33002, now: 1_790_000_000_000
        )
        try store.setPreferred(deviceID: "did:two")
        XCTAssertEqual(store.preferredDevice()?.deviceID, "did:two")

        let reloaded = FileTransferTrustStore(directory: root)
        XCTAssertEqual(reloaded.snapshot().count, 2)
        XCTAssertEqual(reloaded.findByID("did:one")?.address, "192.168.1.20")

        XCTAssertTrue(try store.remove(deviceID: "did:two"))
        XCTAssertEqual(store.preferredDevice()?.deviceID, "did:one")
        XCTAssertFalse(try store.remove(deviceID: "did:missing"))

        let afterRemove = FileTransferTrustStore(directory: root)
        XCTAssertEqual(afterRemove.snapshot().count, 1)
    }
}
