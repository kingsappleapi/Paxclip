import XCTest
@testable import Paxclip

final class ShareSyncServiceTests: XCTestCase {
    func testSharedConfigurationContainsNoSecrets() throws {
        let configuration = ShareSyncConfiguration(
            storageMode: "sharedFolder",
            deviceName: "Test Phone",
            richTextEnabled: true,
            includeImagesInRichText: false,
            sharedFolderBookmark: Data([1, 2, 3])
        )
        let data = try JSONEncoder().encode(configuration)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("password"))
        XCTAssertFalse(text.localizedCaseInsensitiveContains("token"))
        XCTAssertEqual(try JSONDecoder().decode(ShareSyncConfiguration.self, from: data), configuration)
    }

    func testOlderShareConfigurationWithoutFolderBookmarkStillDecodes() throws {
        let data = Data("""
        {
          "storageMode": "sharedFolder",
          "deviceName": "Test Phone",
          "richTextEnabled": true,
          "includeImagesInRichText": false
        }
        """.utf8)

        let configuration = try JSONDecoder().decode(ShareSyncConfiguration.self, from: data)
        XCTAssertNil(configuration.sharedFolderBookmark)
        XCTAssertEqual(configuration.storageMode, "sharedFolder")
    }

    func testShareMutationAddsTextWithDeviceName() throws {
        let payload = MobileClipboardPayload(text: "Shared text", richText: nil, importError: nil)
        let result = try ShareSyncDatabaseMutation.applying(
            payload: payload,
            to: ClipDatabase(),
            settings: settings()
        )
        XCTAssertFalse(result.alreadyExists)
        XCTAssertEqual(result.database.Entries.count, 1)
        XCTAssertEqual(result.database.Entries[0].Text, "Shared text")
        XCTAssertEqual(result.database.Entries[0].SourceMachine, "Test Phone")
    }

    func testShareMutationRecognizesExistingText() throws {
        let database = ClipDatabase(Entries: [ClipEntry(Text: "Shared text")])
        let payload = MobileClipboardPayload(text: "Shared text", richText: nil, importError: nil)
        let result = try ShareSyncDatabaseMutation.applying(
            payload: payload,
            to: database,
            settings: settings()
        )
        XCTAssertTrue(result.alreadyExists)
        XCTAssertEqual(result.database.Entries.count, 1)
    }

    func testShareMutationKeepsHTMLWhenRichTextIsEnabled() throws {
        let richText = RichTextPayload(
            HtmlFragment: "<p><strong>Shared text</strong></p>",
            PreferredFormat: "Html"
        )
        let payload = MobileClipboardPayload(text: "Shared text", richText: richText, importError: nil)
        let result = try ShareSyncDatabaseMutation.applying(
            payload: payload,
            to: ClipDatabase(),
            settings: settings(richTextEnabled: true)
        )
        XCTAssertEqual(result.database.Entries[0].RichText, richText)
    }

    func testShareSynchronizesSingleSharedFolderBucket() async throws {
        let shareSettings = settings()
        let payload = MobileClipboardPayload(text: "Shared text", richText: nil, importError: nil)
        let bucket = FakeShareBucket(databaseID: "clipvault-history.clipdb")
        let result = try await ShareSyncService().synchronize(
            payload: payload,
            settings: shareSettings,
            bucket: bucket
        )

        XCTAssertEqual(result, .added)
        let uploadedData = await bucket.uploadedData()
        let uploaded = try XCTUnwrap(uploadedData)
        let database = try ClipDatabaseFile.load(uploaded, password: "test-password")
        XCTAssertEqual(database.Entries.map(\.Text), ["Shared text"])
        let usedCreateOnly = await bucket.createOnlyUpload()
        XCTAssertFalse(usedCreateOnly)
    }

    func testStartupCaptureDoesNotRetouchExistingEntry() {
        let original = ClipEntry(
            Text: "Shared text",
            Name: "Original name",
            Group: "Original group",
            SourceMachine: "Windows",
            CreatedUnixMs: 100,
            LastUsedUnixMs: 200,
            ModifiedUnixMs: 150
        )

        let result = SyncConflictResolver.addText(
            database: ClipDatabase(Entries: [original]),
            text: original.Text,
            machineName: "iPhone",
            preserveExistingMetadata: true
        )

        XCTAssertEqual(result.Entries, [original])
    }

    private func settings(richTextEnabled: Bool = false) -> ShareSyncSettings {
        ShareSyncSettings(
            storageMode: "sharedFolder",
            historyPassword: "test-password",
            deviceName: "Test Phone",
            richTextEnabled: richTextEnabled,
            includeImagesInRichText: false,
            sharedFolderBookmark: Data([1, 2, 3])
        )
    }
}

private actor FakeShareBucket: ShareSyncBucket {
    nonisolated let databaseID: String
    private var uploaded: Data?
    private var createOnly = false

    init(databaseID: String) {
        self.databaseID = databaseID
    }

    func download() async throws -> HistoryStorageDownload {
        throw HistoryStorageError.notFound
    }

    func upload(data: Data, expectedRevision: String, createOnly: Bool) async throws -> String {
        uploaded = data
        self.createOnly = createOnly
        return "revision-1"
    }

    func uploadedData() -> Data? { uploaded }

    func createOnlyUpload() -> Bool { createOnly }
}

final class QuickActionTests: XCTestCase {
    @MainActor
    func testQuickClipActionWaitsUntilTheAppConsumesIt() {
        let center = ClipmanQuickActionCenter()
        center.request(.quickClip)

        XCTAssertEqual(center.pendingAction, .quickClip)
        XCTAssertEqual(center.consume(), .quickClip)
        XCTAssertNil(center.pendingAction)
    }
}
