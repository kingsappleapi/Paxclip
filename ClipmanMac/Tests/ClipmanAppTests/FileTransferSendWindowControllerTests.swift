import ClipmanCore
import Foundation
import XCTest
@testable import Paxclip

/// Target-list rules for the explicit direct-send picker (ADR-008 / implementation prompt L6):
/// paired devices are always selectable; a discovered peer only when it advertises `offer`, has
/// an addressable id, and is not already paired under that id.
final class FileTransferSendWindowControllerTests: XCTestCase {
    private func paired(
        _ id: String,
        name: String,
        address: String = "192.0.2.10",
        port: Int = 43123,
        preferred: Bool = false
    ) -> FileTransferPairedDevice {
        FileTransferPairedDevice(deviceID: id, name: name, certificatePin: String(repeating: "a", count: 64), address: address, port: port, pairedUnixMs: 5, lastSeenUnixMs: 7, preferred: preferred)
    }

    private func peer(
        _ id: String,
        name: String,
        caps: [String],
        address: String = "192.0.2.20",
        port: Int = 43124
    ) -> FileTransferDiscoveredPeer {
        var value = FileTransferDiscoveredPeer()
        value.deviceID = id
        value.name = name
        value.address = address
        value.port = port
        value.proto = "file-transfer/2"
        value.caps = caps
        value.lastSeenUnixMs = 9
        return value
    }

    func testPairedDevicesAreAlwaysSelectable() {
        let targets = FileTransferSendWindowController.makeTargets(
            paired: [paired("did:pair:A", name: "Studio")],
            peers: []
        )
        XCTAssertEqual(targets.count, 1)
        XCTAssertTrue(targets[0].isPaired)
        XCTAssertTrue(targets[0].hasAddress)
        XCTAssertFalse(targets[0].preferred)
    }

    func testPeersWithoutOfferCapabilityAreExcluded() {
        let targets = FileTransferSendWindowController.makeTargets(
            paired: [],
            peers: [
                peer("did:peer:v1", name: "Old Mac", caps: []),
                peer("did:peer:v2", name: "New Mac", caps: ["offer"])
            ]
        )
        XCTAssertEqual(targets.map(\.deviceID), ["did:peer:v2"])
        XCTAssertFalse(targets[0].isPaired)
    }

    func testPeersWithoutAnIdCannotBeAddressed() {
        let targets = FileTransferSendWindowController.makeTargets(
            paired: [],
            peers: [peer("", name: "Anonymous", caps: ["offer"])]
        )
        XCTAssertTrue(targets.isEmpty)
    }

    func testPairedEntryWinsOverDiscoveryRecordForTheSameDevice() {
        let targets = FileTransferSendWindowController.makeTargets(
            paired: [paired("did:pair:A", name: "Studio", address: "192.0.2.11")],
            peers: [peer("DID:PAIR:A", name: "Studio (stale)", caps: ["offer"], address: "192.0.2.99")]
        )
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets[0].address, "192.0.2.11")
        XCTAssertTrue(targets[0].isPaired)
    }

    func testTargetsAreSortedByName() {
        let targets = FileTransferSendWindowController.makeTargets(
            paired: [paired("did:pair:B", name: "Zed"), paired("did:pair:A", name: "Alpha")],
            peers: [peer("did:peer:C", name: "Mike", caps: ["offer"])]
        )
        XCTAssertEqual(targets.map(\.name), ["Alpha", "Mike", "Zed"])
    }

    func testEmptyListsProduceNoTargets() {
        XCTAssertTrue(FileTransferSendWindowController.makeTargets(paired: [], peers: []).isEmpty)
    }
}
