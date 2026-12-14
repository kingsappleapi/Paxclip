import XCTest
@testable import ClipmanCore

final class FileTransferPairingExchangeTests: XCTestCase {
    private func identity(seed: String, name: String) -> FTPairingEndpointIdentity {
        FTPairingEndpointIdentity(
            pin: FileTransferHashing.sha256Hex(Data(seed.utf8)),
            name: name
        )
    }

    /// Delivers frames alternately to each side until both stop replying.
    private func runHandshake(
        initiator: FTPairingInitiator,
        acceptor: FTPairingAcceptor,
        initiatorPin: String,
        acceptorPin: String
    ) throws {
        var queue: [(toAcceptor: Bool, frame: FileTransferFrame)] = [
            (true, try initiator.start())
        ]
        var steps = 0
        while let (toAcceptor, frame) = queue.first, steps < 24 {
            queue.removeFirst()
            steps += 1
            let replies: [FileTransferFrame]
            if toAcceptor {
                replies = try acceptor.handle(frame, peerPin: initiatorPin, peerAddress: "192.168.1.20")
            } else {
                replies = try initiator.handle(frame, peerPin: acceptorPin)
            }
            for reply in replies { queue.append((!toAcceptor, reply)) }
        }
        XCTAssertLessThan(steps, 24, "The pairing handshake must terminate")
    }

    func testCodePairingSucceedsOnBothSides() throws {
        let alice = identity(seed: "office-mac", name: "Office Mac")
        let bob = identity(seed: "laptop", name: "Laptop")
        let initiator = FTPairingInitiator(flow: .code, local: alice, code: "123456")
        let acceptor = FTPairingAcceptor(flow: .code, local: bob, code: "123456")

        try runHandshake(initiator: initiator, acceptor: acceptor,
                         initiatorPin: alice.pin, acceptorPin: bob.pin)

        XCTAssertEqual(initiator.result?.succeeded, true)
        XCTAssertEqual(acceptor.result?.succeeded, true)
        XCTAssertEqual(initiator.result?.peerPin, bob.pin)
        XCTAssertEqual(acceptor.result?.peerPin, alice.pin)
        XCTAssertEqual(initiator.result?.peerDeviceID, bob.deviceID)
        XCTAssertEqual(acceptor.result?.peerDeviceID, alice.deviceID)
        XCTAssertEqual(initiator.result?.peerName, "Laptop")
    }

    func testWrongCodeIsRejectedByAcceptor() throws {
        let alice = identity(seed: "office-mac", name: "Office Mac")
        let bob = identity(seed: "laptop", name: "Laptop")
        let initiator = FTPairingInitiator(flow: .code, local: alice, code: "000000")
        let acceptor = FTPairingAcceptor(flow: .code, local: bob, code: "123456")

        try runHandshake(initiator: initiator, acceptor: acceptor,
                         initiatorPin: alice.pin, acceptorPin: bob.pin)

        XCTAssertEqual(acceptor.result?.reason, "pairing_code_mismatch")
        XCTAssertEqual(initiator.result?.reason, "pairing_code_mismatch")
        XCTAssertEqual(initiator.result?.succeeded, false)
    }

    func testRequestPairingSucceedsWhenApproved() throws {
        let alice = identity(seed: "office-mac", name: "Office Mac")
        let bob = identity(seed: "laptop", name: "Laptop")
        let initiator = FTPairingInitiator(flow: .request, local: alice, listenPort: 33001)
        let acceptor = FTPairingAcceptor(flow: .request, local: bob, approve: { _ in true })

        try runHandshake(initiator: initiator, acceptor: acceptor,
                         initiatorPin: alice.pin, acceptorPin: bob.pin)

        XCTAssertEqual(initiator.result?.succeeded, true)
        XCTAssertEqual(acceptor.result?.succeeded, true)
        XCTAssertEqual(acceptor.result?.peerPort, 33001)
        XCTAssertEqual(initiator.result?.peerName, "Laptop")
    }

    func testRequestPairingDeclined() throws {
        let alice = identity(seed: "office-mac", name: "Office Mac")
        let bob = identity(seed: "laptop", name: "Laptop")
        let initiator = FTPairingInitiator(flow: .request, local: alice)
        let acceptor = FTPairingAcceptor(flow: .request, local: bob, approve: { _ in false })

        try runHandshake(initiator: initiator, acceptor: acceptor,
                         initiatorPin: alice.pin, acceptorPin: bob.pin)

        XCTAssertEqual(acceptor.result?.reason, "pairing_declined")
        XCTAssertEqual(initiator.result?.reason, "pairing_declined")
    }

    func testRequestPairingAlreadyPairedSkipsProof() throws {
        let alice = identity(seed: "office-mac", name: "Office Mac")
        let bob = identity(seed: "laptop", name: "Laptop")
        let initiator = FTPairingInitiator(flow: .request, local: alice)
        let acceptor = FTPairingAcceptor(
            flow: .request, local: bob, alreadyPaired: { $0 == alice.pin }, approve: { _ in false }
        )

        try runHandshake(initiator: initiator, acceptor: acceptor,
                         initiatorPin: alice.pin, acceptorPin: bob.pin)

        XCTAssertEqual(initiator.result?.alreadyPaired, true)
        XCTAssertEqual(initiator.result?.succeeded, true)
        XCTAssertEqual(acceptor.result?.alreadyPaired, true)
    }

    func testControlFramesUseTheWireKeySpellings() throws {
        let pin = identity(seed: "office-mac", name: "Office Mac").pin
        let hello = try FileTransferControl.json(FTHello(
            mode: "pair", deviceID: "did:one", deviceName: "Office", eph: "AAAA"
        ))
        XCTAssertTrue(hello.contains("\"device_id\""))
        XCTAssertTrue(hello.contains("\"device_name\""))
        XCTAssertTrue(hello.contains("\"protocol\":\"file-transfer/1\""))
        XCTAssertFalse(hello.contains("\"transfer_id\""))

        let ack = try FileTransferControl.json(FTHelloAck(mode: "pair_request", ok: true, alreadyPaired: true))
        XCTAssertTrue(ack.contains("\"already_paired\":true"))

        XCTAssertEqual(try FileTransferControl.json(FTEmptyPayload()), "{}")
        XCTAssertEqual(
            FileTransferCertificate.deviceID(forPin: pin),
            "did:clipman:cert:" + pin.prefix(32)
        )
    }
}
