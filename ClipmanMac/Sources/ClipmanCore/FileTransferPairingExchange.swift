import Foundation

public struct FTPairingEndpointIdentity: Sendable, Equatable {
    public let pin: String
    public let deviceID: String
    public let name: String

    public init(pin: String, name: String) {
        self.pin = pin
        self.deviceID = FileTransferCertificate.deviceID(forPin: pin)
        self.name = name
    }
}

public struct FTPairingResult: Sendable, Equatable {
    public var succeeded: Bool
    public var reason: String
    public var message: String
    public var peerPin: String
    public var peerDeviceID: String
    public var peerName: String
    public var peerPort: Int
    public var alreadyPaired: Bool

    public init(
        succeeded: Bool = false,
        reason: String = "",
        message: String = "",
        peerPin: String = "",
        peerDeviceID: String = "",
        peerName: String = "",
        peerPort: Int = 0,
        alreadyPaired: Bool = false
    ) {
        self.succeeded = succeeded
        self.reason = reason
        self.message = message
        self.peerPin = peerPin
        self.peerDeviceID = peerDeviceID
        self.peerName = peerName
        self.peerPort = peerPort
        self.alreadyPaired = alreadyPaired
    }

    public static func failure(_ reason: String, _ message: String) -> FTPairingResult {
        FTPairingResult(reason: reason, message: message)
    }
}

public enum FTPairingFlow: Sendable, Equatable {
    /// Six-digit code typed on the initiator, shown by the acceptor.
    case code
    /// Request/approval with no typed code.
    case request

    public var helloMode: String {
        switch self {
        case .code: return "pair"
        case .request: return "pair_request"
        }
    }
}

/// Drives the pairing handshake from the connecting device. The peer pin is
/// supplied by the TLS verifier, so the identity claimed in HELLO can be
/// checked against the certificate actually presented.
public final class FTPairingInitiator {
    private let flow: FTPairingFlow
    private let local: FTPairingEndpointIdentity
    private let code: String
    private let listenPort: Int
    private let expectedPin: String?
    private let expectedDeviceID: String?
    private let agreement = FileTransferKeyAgreement()

    private var peerPin = ""
    private var peerPoint: Data?
    private var peerName = "Paxclip device"
    private var peerDeviceID = ""

    public private(set) var result: FTPairingResult?

    public init(
        flow: FTPairingFlow,
        local: FTPairingEndpointIdentity,
        code: String = "",
        listenPort: Int = 0,
        expectedPin: String? = nil,
        expectedDeviceID: String? = nil
    ) {
        self.flow = flow
        self.local = local
        self.code = code
        self.listenPort = listenPort
        self.expectedPin = expectedPin
        self.expectedDeviceID = expectedDeviceID
    }

    public func start() throws -> FileTransferFrame {
        var hello = FTHello(
            mode: flow.helloMode,
            deviceID: local.deviceID,
            deviceName: local.name,
            eph: agreement.publicPoint.base64EncodedString()
        )
        // Advertise our inbound port in every flow so the peer can record where to
        // reach us for later file transfers.
        if listenPort > 0 { hello.listenPort = listenPort }
        return try FileTransferControl.frame(type: FileTransferFrameType.hello, hello)
    }

    public func handle(_ frame: FileTransferFrame, peerPin: String) throws -> [FileTransferFrame] {
        self.peerPin = peerPin
        switch frame.type {
        case FileTransferFrameType.helloAck:
            return try handleHelloAck(try FileTransferControl.decode(FTHelloAck.self, from: frame))
        case FileTransferFrameType.pairProof:
            return try handlePeerProof(try FileTransferControl.decode(FTPairProof.self, from: frame))
        case FileTransferFrameType.pairAccepted:
            return try handlePairAccepted()
        case FileTransferFrameType.pairResult:
            return try handlePairResult(try FileTransferControl.decode(FTPairResult.self, from: frame))
        default:
            return fail("unexpected_frame", "The other device sent an unexpected pairing frame.")
        }
    }

    private func handleHelloAck(_ ack: FTHelloAck) throws -> [FileTransferFrame] {
        guard ack.ok else {
            return fail(ack.reason ?? "pairing_refused",
                        ack.message ?? "The other device refused pairing.")
        }
        guard ack.mode == flow.helloMode else {
            return fail("pairing_unsupported", "The other device is running an older version of Paxclip.")
        }
        let derivedID = FileTransferCertificate.deviceID(forPin: peerPin)
        if let claimed = ack.deviceID, !claimed.isEmpty,
           claimed.caseInsensitiveCompare(derivedID) != .orderedSame {
            return fail("device_mismatch", "The other device claimed an identity that does not match its certificate.")
        }
        if flow == .request {
            if let expectedPin, !expectedPin.isEmpty,
               peerPin.caseInsensitiveCompare(expectedPin) != .orderedSame {
                return fail("device_mismatch", "The device that answered is not the one you selected.")
            }
            if let expectedDeviceID, !expectedDeviceID.isEmpty,
               derivedID.caseInsensitiveCompare(expectedDeviceID) != .orderedSame {
                return fail("device_mismatch", "The device that answered is not the one you selected.")
            }
            peerName = ack.deviceName ?? "Paxclip device"
            peerDeviceID = derivedID
            if ack.alreadyPaired == true {
                result = FTPairingResult(
                    succeeded: true, peerPin: peerPin, peerDeviceID: derivedID,
                    peerName: peerName, alreadyPaired: true
                )
                return []
            }
        } else {
            peerName = ack.deviceName ?? "Paxclip device"
            peerDeviceID = derivedID
        }

        guard let encodedPoint = ack.eph,
              let point = Data(base64Encoded: encodedPoint) else {
            return fail("pairing_key_invalid", "The other device sent an unusable pairing key.")
        }
        self.peerPoint = point
        if flow == .code {
            return try proofFrames()
        }
        // Request flow waits for PAIR_ACCEPTED before sending anything.
        return []
    }

    private func handlePairAccepted() throws -> [FileTransferFrame] {
        guard flow == .request else {
            return fail("unexpected_frame", "The other device sent an unexpected approval.")
        }
        return try proofFrames()
    }

    private func proofFrames() throws -> [FileTransferFrame] {
        guard let peerPoint else {
            return fail("pairing_key_invalid", "The other device sent an unusable pairing key.")
        }
        let shared = try agreement.sharedSecret(withPeerPoint: peerPoint)
        let proof = FileTransferPairing.deriveProof(
            role: FileTransferPairing.clientRole,
            code: flow == .code ? code : "",
            clientPin: local.pin,
            serverPin: peerPin,
            sharedSecret: shared
        )
        return [try FileTransferControl.frame(type: FileTransferFrameType.pairProof, FTPairProof(proof: proof))]
    }

    private func handlePeerProof(_ supplied: FTPairProof) throws -> [FileTransferFrame] {
        guard let peerPoint else {
            return fail("pairing_key_invalid", "The other device sent an unusable pairing key.")
        }
        let shared = try agreement.sharedSecret(withPeerPoint: peerPoint)
        let expected = FileTransferPairing.deriveProof(
            role: FileTransferPairing.serverRole,
            code: flow == .code ? code : "",
            clientPin: local.pin,
            serverPin: peerPin,
            sharedSecret: shared
        )
        guard FileTransferPairing.verifyProof(expected: expected, supplied: supplied.proof) else {
            return fail(flow == .code ? "pairing_code_mismatch" : "pairing_proof_mismatch",
                        flow == .code ? "The pairing code did not match the other device."
                                      : "The other device could not prove it holds its certificate.")
        }
        return []
    }

    private func handlePairResult(_ final: FTPairResult) throws -> [FileTransferFrame] {
        guard final.ok else {
            return fail(final.reason ?? "pairing_failed", final.message ?? "Pairing did not complete.")
        }
        result = FTPairingResult(
            succeeded: true,
            peerPin: peerPin,
            peerDeviceID: peerDeviceID.isEmpty ? FileTransferCertificate.deviceID(forPin: peerPin) : peerDeviceID,
            peerName: final.deviceName ?? peerName,
            peerPort: 0
        )
        return []
    }

    private func fail(_ reason: String, _ message: String) -> [FileTransferFrame] {
        result = FTPairingResult.failure(reason, message)
        return []
    }
}

/// Drives the accepting device. A single pending request is enforced by the
/// service layer before `handle` is called.
public final class FTPairingAcceptor {
    private let flow: FTPairingFlow
    private let local: FTPairingEndpointIdentity
    private let code: String
    private let alreadyPaired: (String) -> Bool
    private let approve: (FileTransferPairRequest) -> Bool
    private var agreement: FileTransferKeyAgreement?
    private var peerPin = ""
    private var hello: FTHello?

    public private(set) var result: FTPairingResult?

    public init(
        flow: FTPairingFlow,
        local: FTPairingEndpointIdentity,
        code: String = "",
        alreadyPaired: @escaping (String) -> Bool = { _ in false },
        approve: @escaping (FileTransferPairRequest) -> Bool = { _ in false }
    ) {
        self.flow = flow
        self.local = local
        self.code = code
        self.alreadyPaired = alreadyPaired
        self.approve = approve
    }

    public func handle(_ frame: FileTransferFrame, peerPin: String, peerAddress: String) throws -> [FileTransferFrame] {
        self.peerPin = peerPin
        switch frame.type {
        case FileTransferFrameType.hello:
            return try handleHello(try FileTransferControl.decode(FTHello.self, from: frame), peerAddress: peerAddress)
        case FileTransferFrameType.pairProof:
            return try handlePeerProof(try FileTransferControl.decode(FTPairProof.self, from: frame))
        default:
            return refuse("unexpected_frame", "The other device sent an unexpected pairing frame.")
        }
    }

    private func handleHello(_ greeting: FTHello, peerAddress: String) throws -> [FileTransferFrame] {
        guard greeting.mode == flow.helloMode else {
            return refuse("pairing_unsupported", "The other device requested an unsupported pairing mode.")
        }
        let derivedID = FileTransferCertificate.deviceID(forPin: peerPin)
        if !greeting.deviceID.isEmpty,
           greeting.deviceID.caseInsensitiveCompare(derivedID) != .orderedSame {
            return refuse("device_mismatch", "The device identified itself with an identity that does not match its certificate.")
        }
        self.hello = greeting

        if flow == .request, alreadyPaired(peerPin) {
            var ack = FTHelloAck(mode: flow.helloMode, ok: true, deviceID: local.deviceID, deviceName: local.name)
            ack.alreadyPaired = true
            result = FTPairingResult(
                succeeded: true, peerPin: peerPin, peerDeviceID: derivedID,
                peerName: greeting.deviceName, peerPort: greeting.listenPort ?? 0, alreadyPaired: true
            )
            return [try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack)]
        }

        let agreement = FileTransferKeyAgreement()
        self.agreement = agreement
        var ack = FTHelloAck(
            mode: flow.helloMode, ok: true,
            deviceID: local.deviceID, deviceName: local.name,
            eph: agreement.publicPoint.base64EncodedString()
        )
        if flow == .request { ack.state = "prompting" }
        var frames: [FileTransferFrame] = [try FileTransferControl.frame(type: FileTransferFrameType.helloAck, ack)]

        if flow == .request {
            let request = FileTransferPairRequest(
                deviceID: derivedID,
                deviceName: greeting.deviceName,
                address: peerAddress,
                certificatePin: peerPin
            )
            guard approve(request) else {
                result = FTPairingResult.failure("pairing_declined", "The other device did not approve the pairing request.")
                frames.append(try FileTransferControl.frame(
                    type: FileTransferFrameType.pairResult,
                    FTPairResult.refusal(reason: "pairing_declined", message: "The other device did not approve the pairing request.")
                ))
                return frames
            }
            frames.append(FileTransferFrame(type: FileTransferFrameType.pairAccepted))
        }
        return frames
    }

    private func handlePeerProof(_ supplied: FTPairProof) throws -> [FileTransferFrame] {
        guard let agreement, let hello else {
            return refuse("pairing_closed", "The pairing window on this device has closed.")
        }
        guard let point = Data(base64Encoded: hello.eph ?? "") else {
            return refuse("pairing_key_invalid", "The other device sent an unusable pairing key.")
        }
        let shared: Data
        do {
            shared = try agreement.sharedSecret(withPeerPoint: point)
        } catch {
            return refuse("pairing_key_invalid", "The other device sent an unusable pairing key.")
        }
        let expected = FileTransferPairing.deriveProof(
            role: FileTransferPairing.clientRole,
            code: flow == .code ? code : "",
            clientPin: peerPin,
            serverPin: local.pin,
            sharedSecret: shared
        )
        guard FileTransferPairing.verifyProof(expected: expected, supplied: supplied.proof) else {
            let reason = flow == .code ? "pairing_code_mismatch" : "pairing_proof_mismatch"
            result = FTPairingResult.failure(reason, "The pairing proof did not match.")
            return [try FileTransferControl.frame(
                type: FileTransferFrameType.pairResult,
                FTPairResult.refusal(reason: reason, message: "The pairing proof did not match.")
            )]
        }

        let serverProof = FileTransferPairing.deriveProof(
            role: FileTransferPairing.serverRole,
            code: flow == .code ? code : "",
            clientPin: peerPin,
            serverPin: local.pin,
            sharedSecret: shared
        )
        result = FTPairingResult(
            succeeded: true, peerPin: peerPin,
            peerDeviceID: FileTransferCertificate.deviceID(forPin: peerPin),
            peerName: hello.deviceName, peerPort: hello.listenPort ?? 0
        )
        return [
            try FileTransferControl.frame(type: FileTransferFrameType.pairProof, FTPairProof(proof: serverProof)),
            try FileTransferControl.frame(
                type: FileTransferFrameType.pairResult,
                FTPairResult(ok: true, deviceID: local.deviceID, deviceName: local.name)
            )
        ]
    }

    private func refuse(_ reason: String, _ message: String) -> [FileTransferFrame] {
        result = FTPairingResult.failure(reason, message)
        return [try? FileTransferControl.frame(
            type: FileTransferFrameType.helloAck,
            FTHelloAck.refusal(mode: flow.helloMode, reason: reason, message: message)
        )].compactMap { $0 }
    }
}
