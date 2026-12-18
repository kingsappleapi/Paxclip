import ClipmanCore
import Foundation
import XCTest
@testable import Paxclip

private struct DiscoveryTimeoutError: Error {}

/// Wire-format and live-service coverage for LAN discovery. The DNS encoding is shared with the
/// Windows and Linux implementations, so the packet shapes are pinned here exactly rather than
/// merely round-tripped.
final class FileTransferDiscoveryTests: XCTestCase {
    // MARK: - DNS packets

    func testQueryPacketMatchesSharedWireFormat() throws {
        let packet = FileTransferDiscovery.queryPacket(id: 0)
        // id 0, no flags, one question; name `_clipman-file._tcp.local`; PTR; class IN|QU.
        let expected: [UInt8] = [
            0x00, 0x00,             // id
            0x00, 0x00,             // flags: QR=0, RD=0
            0x00, 0x01,             // QDCOUNT
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x0D,                   // "_clipman-file"
            0x5F, 0x63, 0x6C, 0x69, 0x70, 0x6D, 0x61, 0x6E, 0x2D, 0x66, 0x69, 0x6C, 0x65,
            0x04, 0x5F, 0x74, 0x63, 0x70, // "_tcp"
            0x05, 0x6C, 0x6F, 0x63, 0x61, 0x6C, // "local"
            0x00,
            0x00, 0x0C,             // PTR
            0x80, 0x01              // class IN with the unicast-response bit
        ]
        XCTAssertEqual([UInt8](packet), expected)

        let message = try FileTransferDns.decode(packet)
        XCTAssertFalse(message.isResponse)
        XCTAssertEqual(message.questions.count, 1)
        XCTAssertEqual(message.questions[0].name, "_clipman-file._tcp.local")
        XCTAssertEqual(message.questions[0].type, FileTransferDnsRecord.typePtr)
        XCTAssertEqual(message.questions[0].recordClass & 0x8000, 0x8000)
    }

    func testAnnouncementRoundTripCarriesEveryRecord() throws {
        let packet = FileTransferDiscovery.announcePacket(
            id: 0,
            instance: "Mac A._clipman-file._tcp.local",
            host: "mac-a-clipman.local",
            port: 41234,
            deviceID: "did:clipman:cert:abcdef",
            name: "Mac A",
            address: "192.168.8.105"
        )
        XCTAssertGreaterThan(packet.count, 12)
        let message = try FileTransferDns.decode(packet)
        XCTAssertTrue(message.isResponse)
        XCTAssertTrue(message.authoritative)
        XCTAssertEqual(message.answers.count, 3)
        XCTAssertEqual(message.additionals.count, 1)

        let ptr = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typePtr })
        XCTAssertEqual(ptr.name, "_clipman-file._tcp.local")
        XCTAssertEqual(ptr.target, "Mac A._clipman-file._tcp.local")
        XCTAssertEqual(ptr.ttl, 120)

        let srv = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typeSrv })
        XCTAssertEqual(srv.name, "Mac A._clipman-file._tcp.local")
        XCTAssertEqual(srv.port, 41234)
        XCTAssertEqual(srv.target, "mac-a-clipman.local")

        let txt = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typeTxt })
        XCTAssertEqual(txt.texts, ["v=file-transfer/1", "id=did:clipman:cert:abcdef", "name=Mac A", "v3=1"])

        let a = try XCTUnwrap(message.additionals.first { $0.type == FileTransferDnsRecord.typeA })
        XCTAssertEqual(a.name, "mac-a-clipman.local")
        XCTAssertEqual(a.address, "192.168.8.105")
    }

    func testEncodedAnnouncementUsesLowerCaseHostAndSafeInstance() async throws {
        let discovery = FileTransferDiscovery()
        discovery.start(port: 41234, deviceID: "did:clipman:cert:local", nameProvider: { "My Mac.pro" })
        defer { discovery.stop() }
        let deadline = Date().addingTimeInterval(5)
        while !discovery.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(discovery.isRunning)
        let packet = discovery.announcePacket(id: 7)
        let message = try FileTransferDns.decode(packet)
        let ptr = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typePtr })
        let srv = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typeSrv })
        XCTAssertEqual(ptr.target, "My Mac-pro._clipman-file._tcp.local")
        XCTAssertEqual(srv.target, "my mac-pro-clipman.local")
        XCTAssertEqual(message.id, 7)
        // Never advertise ourselves to ourselves.
        XCTAssertNotEqual(discovery.peers().first?.deviceID, "did:clipman:cert:local")
    }

    func testDecodeFollowsCompressionPointers() throws {
        // A real mDNS response repeats one name across records. The PTR answer owns the service
        // name at offset 12; the SRV answer then references it with a compression pointer, both
        // in its own name and again as its target.
        func encodedName(_ value: String) -> [UInt8] {
            var bytes: [UInt8] = []
            for label in value.split(separator: ".", omittingEmptySubsequences: false) {
                let chunk = Array(label.utf8)
                bytes.append(UInt8(chunk.count))
                bytes.append(contentsOf: chunk)
            }
            bytes.append(0)
            return bytes
        }

        let service = "_clipman-file._tcp.local"
        let instance = "Mac-A._clipman-file._tcp.local"

        var packet = Data()
        packet.append(contentsOf: [0x00, 0x00, 0x84, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00])
        // Answer 1, starting at offset 12: PTR record naming the service itself.
        packet.append(contentsOf: encodedName(service))
        packet.append(contentsOf: [0x00, 0x0C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x78])
        let ptrTarget = encodedName(instance)
        packet.append(UInt8(ptrTarget.count >> 8))
        packet.append(UInt8(ptrTarget.count & 0xFF))
        packet.append(contentsOf: ptrTarget)
        // Answer 2: SRV whose name and target both point back at offset 12.
        packet.append(contentsOf: [0xC0, 0x0C, 0x00, 0x21, 0x00, 0x01, 0x00, 0x00, 0x00, 0x78])
        packet.append(contentsOf: [0x00, 0x08])
        packet.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0xA0, 0x00, 0xC0, 0x0C])

        let message = try FileTransferDns.decode(packet)
        XCTAssertEqual(message.answers.count, 2)
        let ptr = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typePtr })
        XCTAssertEqual(ptr.name, service)
        XCTAssertEqual(ptr.target, instance)
        let srv = try XCTUnwrap(message.answers.first { $0.type == FileTransferDnsRecord.typeSrv })
        XCTAssertEqual(srv.name, service)
        XCTAssertEqual(srv.target, service)
        XCTAssertEqual(srv.port, 40960)
    }

    func testMalformedPacketsAreRejected() {
        XCTAssertThrowsError(try FileTransferDns.decode(Data([0x00, 0x01])))
        XCTAssertThrowsError(try FileTransferDns.decode(Data(repeating: 0x00, count: 20)))

        // Label length overruns the packet.
        var overrun = Data(repeating: 0x00, count: 12)
        overrun.append(0x40)
        overrun.append(0x01)
        XCTAssertThrowsError(try FileTransferDns.decode(overrun))

        // Unreasonable record count.
        var count = Data(repeating: 0x00, count: 4)
        count.append(contentsOf: [0x00, 0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00])
        XCTAssertThrowsError(try FileTransferDns.decode(count))

        // A record with three rdata bytes is not an IPv4 address.
        var shortA = Data()
        shortA.append(contentsOf: [0x00, 0x00, 0x84, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00])
        shortA.append(0x01)
        shortA.append(0x6C)
        shortA.append(0x00)
        shortA.append(contentsOf: [0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x78, 0x00, 0x03, 0x01, 0x02, 0x03])
        XCTAssertThrowsError(try FileTransferDns.decode(shortA))
    }

    func testSafeInstanceNameRules() {
        XCTAssertEqual(FileTransferDiscovery.safeInstanceName("My Mac.pro"), "My Mac-pro")
        XCTAssertEqual(FileTransferDiscovery.safeInstanceName("a\\b/c.d"), "a-b-c-d")
        XCTAssertEqual(FileTransferDiscovery.safeInstanceName("   "), "Paxclip")
        XCTAssertEqual(FileTransferDiscovery.safeInstanceName(String(repeating: "x", count: 60)).count, 48)
    }

    // MARK: - Live service

    /// Two real services on this machine must see each other over multicast, which exercises the
    /// query/answer path end to end. Like the Linux and Windows suites, it depends on the local
    /// firewall letting multicast through.
    func testTwoServicesDiscoverEachOtherOverMulticast() async throws {
        let a = FileTransferDiscovery()
        let b = FileTransferDiscovery()
        a.start(port: 41234, deviceID: "did:clipman:cert:aaaa", nameProvider: { "Mac A" })
        b.start(port: 41235, deviceID: "did:clipman:cert:bbbb", nameProvider: { "Mac B" })
        defer {
            a.stop()
            b.stop()
        }

        func waitForPeer(_ discovery: FileTransferDiscovery, deviceID: String, timeout: TimeInterval = 15) async throws -> FileTransferDiscoveredPeer {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let peer = discovery.find(deviceID: deviceID) {
                    return peer
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            throw DiscoveryTimeoutError()
        }

        let peerForB = try await waitForPeer(a, deviceID: "did:clipman:cert:bbbb")
        XCTAssertEqual(peerForB.name, "Mac B")
        XCTAssertEqual(peerForB.port, 41235)
        XCTAssertFalse(peerForB.address.isEmpty)

        let peerForA = try await waitForPeer(b, deviceID: "did:clipman:cert:aaaa")
        XCTAssertEqual(peerForA.name, "Mac A")
        XCTAssertEqual(peerForA.port, 41234)

        // A service never lists itself, and the list is ordered by name.
        XCTAssertNil(a.find(deviceID: "did:clipman:cert:aaaa"))
        XCTAssertEqual(a.peers().map(\.deviceID), ["did:clipman:cert:bbbb"])
    }
}
