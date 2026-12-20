import ClipmanCore
import Foundation
import Security
import XCTest
@testable import Paxclip

private struct TransferTimeoutError: Error {}

/// Each service gets its own store so two loopback peers can mint distinct identities without
/// touching the user's Keychain or colliding on the shared identity tag.
private final class ServiceIdentityStore: FileTransferIdentityKeyStoring {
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

private final class PublishedFileBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "test.paxclip.published-files")
    private var published: [[String]] = []

    func store(_ paths: [String]) {
        queue.sync { published.append(paths) }
    }

    func first() -> [String]? {
        queue.sync { published.first }
    }

    func waitForFirst(timeout: TimeInterval) async throws -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let first = first() { return first }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TransferTimeoutError()
    }
}

private final class PublishedTextBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "test.paxclip.published-text")
    private var values: [String] = []

    func store(_ text: String) {
        queue.sync { values.append(text) }
    }

    func first() -> String? {
        queue.sync { values.first }
    }

    func waitForFirst(timeout: TimeInterval) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let first = first() { return first }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TransferTimeoutError()
    }
}

/// End-to-end coverage for the real send path: one `FileTransferService` copies a
/// selection, the bytes travel over loopback TLS to a second service, and the
/// receiving service publishes the verified files/text to its clipboard callbacks.
final class FileTransferServiceTests: XCTestCase {
    private func temporaryDirectory(_ label: String) -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ft-service-test-\(label)-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeService(directory: URL, name: String) -> FileTransferService {
        FileTransferService(
            dataDirectory: directory,
            deviceNameProvider: { name },
            identityStore: ServiceIdentityStore()
        )
    }

    private func waitForPort(_ service: FileTransferService, timeout: TimeInterval = 10) async throws -> UInt16 {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let port = service.currentPort { return port }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TransferTimeoutError()
    }

    private func waitForActivity(
        _ service: FileTransferService,
        direction: String,
        state: FileTransferTaskState,
        timeout: TimeInterval = 20
    ) async throws -> FileTransferActivitySnapshot {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let activity = service.activities().first(where: { $0.direction == direction }),
               activity.state == state.wireValue {
                return activity
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TransferTimeoutError()
    }

    private func waitForReceivedActivity(
        _ service: FileTransferService,
        state: FileTransferTaskState,
        timeout: TimeInterval = 20
    ) async throws -> FileTransferActivitySnapshot {
        try await waitForActivity(service, direction: FileTransferTaskRecord.directionReceive, state: state, timeout: timeout)
    }

    func testFileTransferBetweenTwoServicesOverLoopbackTLS() async throws {
        let folderA = temporaryDirectory("a")
        let folderB = temporaryDirectory("b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let serviceA = makeService(directory: folderA, name: "MacA")
        let serviceB = makeService(directory: folderB, name: "MacB")
        let configuration = FileTransferServiceConfiguration(enabled: true, publishToClipboard: true)
        serviceA.apply(configuration: configuration)
        serviceB.apply(configuration: configuration)

        let portB = try await waitForPort(serviceB)
        let code = serviceB.beginPairing()
        XCTAssertEqual(code.count, 6)
        let pairing = await serviceA.pairWith(address: "127.0.0.1", port: portB, code: code)
        XCTAssertTrue(pairing.succeeded, "reason: \(pairing.reason) — \(pairing.message)")

        let targets = serviceA.pairedDevices
        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(targets.first?.port, Int(portB))

        let source = temporaryDirectory("source")
        defer { try? FileManager.default.removeItem(at: source) }
        let fileURL = source.appendingPathComponent("from-mac-a.txt")
        try Data("Hello from MacA".utf8).write(to: fileURL)

        let published = PublishedFileBox()
        serviceB.onPublishFiles = { paths in
            published.store(paths)
            return true
        }

        serviceA.queueClipboardCopy(paths: [fileURL.path], operation: "Copy")

        let paths = try await published.waitForFirst(timeout: 20)
        XCTAssertEqual(paths.count, 1)
        XCTAssertEqual(try String(contentsOfFile: paths[0], encoding: .utf8), "Hello from MacA")

        let activity = try await waitForReceivedActivity(serviceB, state: .clipboardReady)
        XCTAssertEqual(activity.bytesTransferred, Int64("Hello from MacA".utf8.count))

        // The sender must observe the terminal state too; the receiver leaves the connection
        // open until those last frames have been read.
        let sent = try await waitForActivity(serviceA, direction: FileTransferTaskRecord.directionSend, state: .completed)
        XCTAssertEqual(sent.errorMessage, "")
        XCTAssertEqual(sent.bytesTransferred, Int64("Hello from MacA".utf8.count))

        // The received file must stay on disk while the clipboard references it: a cache
        // cleanup pass may not delete a protected, finished task.
        XCTAssertEqual(serviceB.clearCache(), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths[0]))
    }

    func testAutoCachedFilesStayInCacheWhenPublishToClipboardIsOff() async throws {
        let folderA = temporaryDirectory("cache-a")
        let folderB = temporaryDirectory("cache-b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let serviceA = makeService(directory: folderA, name: "MacA")
        let serviceB = makeService(directory: folderB, name: "MacB")
        let configuration = FileTransferServiceConfiguration(enabled: true)
        serviceA.apply(configuration: configuration)
        serviceB.apply(configuration: configuration)

        let portB = try await waitForPort(serviceB)
        let code = serviceB.beginPairing()
        let pairing = await serviceA.pairWith(address: "127.0.0.1", port: portB, code: code)
        XCTAssertTrue(pairing.succeeded, "reason: \(pairing.reason) — \(pairing.message)")

        let source = temporaryDirectory("cache-source")
        defer { try? FileManager.default.removeItem(at: source) }
        let fileURL = source.appendingPathComponent("stay-cached.txt")
        let content = Data("Keep this in the Inbox".utf8)
        try content.write(to: fileURL)

        let published = PublishedFileBox()
        serviceB.onPublishFiles = { paths in
            published.store(paths)
            return true
        }

        serviceA.queueClipboardCopy(paths: [fileURL.path], operation: "Copy")

        let received = try await waitForReceivedActivity(serviceB, state: .completed, timeout: 20)
        XCTAssertNil(published.first(), "Files must not reach the clipboard while publishToClipboard is off.")
        let sent = try await waitForActivity(serviceA, direction: FileTransferTaskRecord.directionSend, state: .completed, timeout: 20)
        XCTAssertEqual(sent.bytesTransferred, Int64(content.count))
        XCTAssertEqual(received.bytesTransferred, Int64(content.count))
        XCTAssertFalse(received.errorMessage.isEmpty)
        XCTAssertEqual(serviceB.clearCache(), 0, "Received files stay protected in the cache.")
    }

    func testTextTransferBetweenTwoServicesOverLoopbackTLS() async throws {
        let folderA = temporaryDirectory("text-a")
        let folderB = temporaryDirectory("text-b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }

        let serviceA = makeService(directory: folderA, name: "MacA")
        let serviceB = makeService(directory: folderB, name: "MacB")
        serviceA.apply(configuration: FileTransferServiceConfiguration(enabled: true))
        serviceB.apply(configuration: FileTransferServiceConfiguration(enabled: true))

        let portB = try await waitForPort(serviceB)
        let code = serviceB.beginPairing()
        let pairing = await serviceA.pairWith(address: "127.0.0.1", port: portB, code: code)
        XCTAssertTrue(pairing.succeeded, "reason: \(pairing.reason) — \(pairing.message)")

        let publishedText = PublishedTextBox()
        serviceB.onPublishText = { text in
            publishedText.store(text)
            return true
        }

        serviceA.queueTextCopy("Clipboard text from MacA")

        let text = try await publishedText.waitForFirst(timeout: 20)
        XCTAssertEqual(text, "Clipboard text from MacA")
    }

    func testMoveOperationIsNotForwarded() async throws {
        let folderA = temporaryDirectory("move-a")
        defer { try? FileManager.default.removeItem(at: folderA) }
        let serviceA = makeService(directory: folderA, name: "MacA")
        serviceA.apply(configuration: FileTransferServiceConfiguration(enabled: true))
        _ = try await waitForPort(serviceA)

        let source = temporaryDirectory("move-source")
        defer { try? FileManager.default.removeItem(at: source) }
        let fileURL = source.appendingPathComponent("cut.txt")
        try Data("cut".utf8).write(to: fileURL)

        serviceA.queueClipboardCopy(paths: [fileURL.path], operation: "Move")
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertTrue(serviceA.activities().isEmpty)
    }

    func testOnDemandAnnouncementPullPublishAndRemoveBetweenTwoServices() async throws {
        let folderA = temporaryDirectory("v3-a")
        let folderB = temporaryDirectory("v3-b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }
        let serviceA = makeService(directory: folderA, name: "MacA")
        let serviceB = makeService(directory: folderB, name: "MacB")
        var rules = FileTransferFilterRules.default
        rules.autoCacheMaxBytes = 4
        let configuration = FileTransferServiceConfiguration(enabled: true, filterRules: rules)
        serviceA.apply(configuration: configuration)
        serviceB.apply(configuration: configuration)
        let portA = try await waitForPort(serviceA)
        let portB = try await waitForPort(serviceB)
        XCTAssertNotEqual(portA, portB)

        let code = serviceB.beginPairing()
        let pairing = await serviceA.pairWith(address: "127.0.0.1", port: portB, code: code)
        XCTAssertTrue(pairing.succeeded, "reason: \(pairing.reason) — \(pairing.message)")

        let source = temporaryDirectory("v3-source")
        defer { try? FileManager.default.removeItem(at: source) }
        let fileURL = source.appendingPathComponent("big-clip.txt")
        let content = Data("This file is larger than the four-byte auto-cache threshold.".utf8)
        try content.write(to: fileURL)

        serviceA.queueClipboardCopy(paths: [fileURL.path], operation: "Copy")

        let deadline = Date().addingTimeInterval(20)
        var announced: FileTransferClipRecord?
        while Date() < deadline {
            if let record = serviceB.clipRecords().first {
                announced = record
                break
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let record = try XCTUnwrap(announced, "The receiving service must list the announced clip.")
        XCTAssertEqual(record.state, FileTransferClipRecord.stateWaitingDownload)
        XCTAssertEqual(record.totalFiles, 1)
        XCTAssertEqual(record.totalBytes, Int64(content.count))
        XCTAssertEqual(record.meta()?.files.first?.relativeName, "big-clip.txt")
        XCTAssertEqual(FileTransferClipStates.displayState(for: record), FileTransferClipStates.waitingDownload)

        let published = PublishedFileBox()
        serviceB.onPublishFiles = { paths in
            published.store(paths)
            return true
        }
        let result = await serviceB.pullClip(clipID: record.clipID, publish: true)
        XCTAssertTrue(result.succeeded, "reason: \(result.reason) — \(result.message)")
        XCTAssertEqual(result.cachedPaths.count, 1)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: result.cachedPaths[0])), content)
        let publishedPaths = try await published.waitForFirst(timeout: 5)
        XCTAssertEqual(publishedPaths, result.cachedPaths)
        let cached = try XCTUnwrap(serviceB.clipRecords().first { $0.clipID == record.clipID })
        XCTAssertEqual(cached.state, FileTransferTaskState.clipboardReady.wireValue)
        XCTAssertEqual(FileTransferClipStates.displayState(for: cached), FileTransferClipStates.cached)
        XCTAssertTrue(FileTransferClipStates.canCopy(FileTransferClipStates.displayState(for: cached)))

        XCTAssertTrue(serviceB.removeCachedClip(clipID: record.clipID))
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.cachedPaths[0]))
        let cleaned = try XCTUnwrap(serviceB.clipRecords().first { $0.clipID == record.clipID })
        XCTAssertEqual(cleaned.state, FileTransferClipRecord.stateCleaned)
        XCTAssertEqual(FileTransferClipStates.displayState(for: cleaned), FileTransferClipStates.cleaned)
    }

    func testCutClipDeletesSourcesOnlyAfterReceiverConfirms() async throws {
        let folderA = temporaryDirectory("cut-a")
        let folderB = temporaryDirectory("cut-b")
        defer {
            try? FileManager.default.removeItem(at: folderA)
            try? FileManager.default.removeItem(at: folderB)
        }
        let serviceA = makeService(directory: folderA, name: "MacA")
        let serviceB = makeService(directory: folderB, name: "MacB")
        var rules = FileTransferFilterRules.default
        rules.autoCacheMaxBytes = 4
        let configuration = FileTransferServiceConfiguration(enabled: true, filterRules: rules)
        serviceA.apply(configuration: configuration)
        serviceB.apply(configuration: configuration)
        _ = try await waitForPort(serviceA)
        let portB = try await waitForPort(serviceB)
        let code = serviceB.beginPairing()
        let pairing = await serviceA.pairWith(address: "127.0.0.1", port: portB, code: code)
        XCTAssertTrue(pairing.succeeded, pairing.message)

        let source = temporaryDirectory("cut-source")
        defer { try? FileManager.default.removeItem(at: source) }
        let fileURL = source.appendingPathComponent("cut-me.txt")
        let content = Data("This cut file is larger than four bytes.".utf8)
        try content.write(to: fileURL)
        let trashRoot = temporaryDirectory("cut-trash")
        defer { try? FileManager.default.removeItem(at: trashRoot) }
        serviceA.cutTrashHandler = { url in
            let destination = trashRoot.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        serviceA.cutRestoreHandler = { trashed, original in
            try FileManager.default.moveItem(at: trashed, to: original)
        }

        serviceA.queueClipboardCopy(paths: [fileURL.path], operation: "Cut")

        var announced: FileTransferClipRecord?
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if let record = serviceB.clipRecords().first { announced = record; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let record = try XCTUnwrap(announced)
        XCTAssertEqual(record.meta()?.operation, FileTransferClipMeta.operationCut)
        // Before the receiver confirms, the source must still be in place.
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        let result = await serviceB.pullClip(clipID: record.clipID, publish: false)
        XCTAssertTrue(result.succeeded, "\(result.reason) — \(result.message)")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: result.cachedPaths[0])), content)

        let cutDeadline = Date().addingTimeInterval(10)
        while Date() < cutDeadline, FileManager.default.fileExists(atPath: fileURL.path) {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path), "The confirmed cut must move the source to the Trash.")
        let trashed = trashRoot.appendingPathComponent("cut-me.txt")
        XCTAssertEqual(try Data(contentsOf: trashed), content)
    }
}
