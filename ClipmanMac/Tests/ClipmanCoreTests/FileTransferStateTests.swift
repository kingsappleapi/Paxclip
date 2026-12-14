import XCTest
@testable import ClipmanCore

/// v2 task-state additions must not change any v1 transition behaviour.
final class FileTransferStateTests: XCTestCase {
    func testDirectDeliveryTerminatesAtCompleted() {
        XCTAssertTrue(FileTransferTaskState.completed.isTerminal(delivery: .direct))
        XCTAssertFalse(FileTransferTaskState.completed.isTerminal(delivery: .clipboard))
        XCTAssertTrue(FileTransferTaskState.clipboardReady.isTerminal(delivery: .clipboard))
        XCTAssertTrue(FileTransferTaskState.declined.isTerminal)
        XCTAssertFalse(FileTransferTaskState.offered.isTerminal)
    }

    func testOfferTransitions() {
        XCTAssertEqual(FileTransferTaskState.offered.wireValue, "OFFERED")
        XCTAssertEqual(FileTransferTaskState.declined.wireValue, "DECLINED")
        XCTAssertEqual(FileTransferTaskState.parse(" offered "), .offered)
        XCTAssertTrue(FileTransferTaskState.created.canTransition(to: .offered))
        for target in [FileTransferTaskState.accepted, .declined, .failed, .cancelled, .expired] {
            XCTAssertTrue(FileTransferTaskState.offered.canTransition(to: target), "\(target)")
        }
        XCTAssertFalse(FileTransferTaskState.offered.canTransition(to: .transferring))
        XCTAssertFalse(FileTransferTaskState.offered.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.declined.allowedTargets.isEmpty)
    }

    func testV1TransitionsAreUnchanged() {
        XCTAssertTrue(FileTransferTaskState.transferring.canTransition(to: .verifying))
        XCTAssertFalse(FileTransferTaskState.transferring.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.verifying.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.completed.canTransition(to: .clipboardReady))
        XCTAssertFalse(FileTransferTaskState.clipboardReady.canTransition(to: .completed))
        XCTAssertTrue(FileTransferTaskState.expired.isTerminal)
        XCTAssertFalse(FileTransferTaskState.verifying.isTerminal)
        XCTAssertTrue(FileTransferTaskState.created.canTransition(to: .manifestSent))
    }
}
