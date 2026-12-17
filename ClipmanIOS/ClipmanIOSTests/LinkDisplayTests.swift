import XCTest
@testable import Paxclip

final class LinkDisplayTests: XCTestCase {
    func testGeneratedLabelUsesLastMeaningfulDecodedSegmentWithoutDuplicatingHost() throws {
        let url = try XCTUnwrap(URL(string: "https://www.example.com/guides/using%20clipman-now?tokenless=yes"))
        let info = LinkDisplay.info(for: url)

        XCTAssertEqual(info.generatedLabel, "Using clipman now")
        XCTAssertEqual(info.shortenedDestination, "example.com/guides/using clipman-now")
        XCTAssertEqual(LinkDisplay.rowText(for: url, name: ""), "Using clipman now; example.com/guides/using clipman-now")
    }

    func testGeneratedLabelSkipsUUIDAndHighEntropySegments() throws {
        let uuidURL = try XCTUnwrap(URL(string: "https://www.example.com/articles/550e8400-e29b-41d4-a716-446655440000"))
        XCTAssertEqual(LinkDisplay.info(for: uuidURL).generatedLabel, "Articles")

        let tokenURL = try XCTUnwrap(URL(string: "https://example.com/download/AbCdEf0123456789GhIjKlMnOpQr"))
        XCTAssertEqual(LinkDisplay.info(for: tokenURL).generatedLabel, "Download")
    }

    func testExactCrossPlatformRowContract() throws {
        let issue = try XCTUnwrap(URL(string: "https://github.com/OnjLouis/Clipman/issues/50"))
        XCTAssertEqual(LinkDisplay.rowText(for: issue, name: ""), "Issues 50; github.com/OnjLouis/Clipman/issues/50")

        let dated = try XCTUnwrap(URL(string: "https://example.com/2024/03/how-to-fix-the-thing"))
        XCTAssertEqual(LinkDisplay.rowText(for: dated, name: ""), "How to fix the thing; example.com/2024/03/how-to-fix-the-thing")

        let root = try XCTUnwrap(URL(string: "https://www.example.com/"))
        XCTAssertEqual(LinkDisplay.rowText(for: root, name: ""), "example.com")
        XCTAssertEqual(LinkDisplay.rowText(for: issue, name: " Doug proposal "), "Doug proposal; github.com/OnjLouis/Clipman/issues/50")
    }

    func testExactHTTPURLExtractsStandaloneLinks() throws {
        let selected = try XCTUnwrap(URL(string: "https://example.com/article"))
        let richTextEntry = ClipEntry(
            Text: "https://example.com/article",
            RichText: RichTextPayload(HtmlFragment: "<a href=\"https://example.com/article\">Article</a>")
        )
        XCTAssertEqual(LinkExtractor.exactHTTPURL(in: richTextEntry), selected)
        XCTAssertEqual(LinkDisplay.rowText(for: selected, name: richTextEntry.Name), "Article; example.com/article")
        XCTAssertEqual(richTextEntry.displayText, "Article; example.com/article")
    }

    func testTrailingScreenReaderLinkRoleStillClassifiesAsOneNamedLink() throws {
        let stored = "https://youtu.be/Mu1gjX5fMA4  link"
        let entry = ClipEntry(Text: stored, Name: "Wooden Flute")

        XCTAssertTrue(LinkExtractor.isPureLinkEntry(entry))
        XCTAssertEqual(LinkExtractor.exactHTTPURL(in: entry)?.absoluteString, "https://youtu.be/Mu1gjX5fMA4")
        XCTAssertEqual(entry.Text, stored)
        XCTAssertFalse(LinkExtractor.isPureLinkEntry(ClipEntry(Text: "Read \(stored)")))
    }

    func testNamedLinkClipboardTextKeepsTheStoredURLAndUsesOneLineForTheName() throws {
        let entry = ClipEntry(
            Text: "https://example.org/articles/screen-reader-access  link",
            Name: "  Screen reader access  "
        )
        let url = try XCTUnwrap(LinkExtractor.exactHTTPURL(in: entry))

        XCTAssertEqual(
            LinkClipboardText.make(entry: entry, url: url, includeName: true),
            "Screen reader access\nhttps://example.org/articles/screen-reader-access"
        )
        XCTAssertEqual(
            LinkClipboardText.make(entry: entry, url: url, includeName: false),
            "https://example.org/articles/screen-reader-access"
        )
        XCTAssertEqual(
            LinkClipboardText.make(entry: ClipEntry(Text: entry.Text), url: url, includeName: true),
            "https://example.org/articles/screen-reader-access"
        )
    }

    func testNamedPrivateConfigurationLinkCanUseTheSameCopyChoices() throws {
        let entry = ClipEntry(Text: "clipman://server.example/setup", Name: "Home server")
        let url = try XCTUnwrap(LinkExtractor.exactURL(in: entry))

        XCTAssertEqual(
            LinkClipboardText.make(entry: entry, url: url, includeName: true),
            "Home server\nclipman://server.example/setup"
        )
        XCTAssertNil(LinkExtractor.exactHTTPURL(in: entry))
    }

    func testLinksHistoryContainsOnlyStandaloneLinkEntries() throws {
        let standalone = ClipEntry(Id: "standalone", Text: "https://example.com/one", Pinned: true)
        let prose = ClipEntry(
            Id: "prose",
            Text: "Read https://example.com/two and https://example.com/three",
            Pinned: true
        )

        let items = LinkExtractor.historyLinkItems(in: [standalone, prose])

        XCTAssertEqual(items.map(\.entry.Id), ["standalone"])
        XCTAssertEqual(items.map(\.url.absoluteString), ["https://example.com/one"])
        XCTAssertTrue(items[0].entry.Pinned)
    }

    func testOfflineLabelsStripUnsafeUnicodeConsistently() throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/alpha%0Abeta%E2%80%8Dgamma%EF%BF%BDdelta"))
        XCTAssertEqual(
            LinkDisplay.rowText(for: url, name: "  Named\u{0009}entry\u{200D}\u{FFFD}\u{2028}\u{2029}  "),
            "Namedentry; example.com/alphabetagammadelta"
        )
    }

    func testOverlongURLsAreRejectedBeforeExtraction() throws {
        let prefix = "https://example.com/"
        let exact = prefix + String(repeating: "a", count: LinkPresentationSafety.maximumURLScalars - prefix.unicodeScalars.count)
        XCTAssertEqual(exact.unicodeScalars.count, LinkPresentationSafety.maximumURLScalars)
        XCTAssertEqual(LinkExtractor.links(in: exact).count, 1)
        let raw = exact + "a"
        let url = try XCTUnwrap(URL(string: raw))
        XCTAssertTrue(LinkExtractor.links(in: raw).isEmpty)
        XCTAssertEqual(LinkDisplay.info(for: url), LinkDisplayInfo(generatedLabel: "Link", shortenedDestination: "Link"))
    }
}

final class DatabaseContainerLimitTests: XCTestCase {
    func testContainerAndDecodedLimitsAcceptCapAndRejectCapPlusOne() throws {
        XCTAssertEqual(ClipDatabaseFile.maximumFileBytes, 272 * 1024 * 1024)
        XCTAssertEqual(ClipDatabaseFile.maximumEncodedJSONBytes, 256 * 1024 * 1024)
        XCTAssertNoThrow(try ClipDatabaseFile.validateFileSize(ClipDatabaseFile.maximumFileBytes))
        XCTAssertThrowsError(try ClipDatabaseFile.validateFileSize(ClipDatabaseFile.maximumFileBytes + 1)) {
            XCTAssertEqual($0 as? ClipDatabaseError, .databaseFileTooLarge)
        }
        XCTAssertNoThrow(try ClipDatabaseFile.validateEncodedJSONSize(ClipDatabaseFile.maximumEncodedJSONBytes))
        XCTAssertThrowsError(try ClipDatabaseFile.validateEncodedJSONSize(ClipDatabaseFile.maximumEncodedJSONBytes + 1)) {
            XCTAssertEqual($0 as? ClipDatabaseError, .encodedDatabaseTooLarge)
        }
    }

    func testLocalReadersAcceptExactBoundAndRejectOneExtraByte() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipman-bounded-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.clipdb")
        try Data(repeating: 0x41, count: 32).write(to: file)
        XCTAssertEqual(try ClipDatabaseFile.readBounded(from: file, maximumBytes: 32).count, 32)
        XCTAssertThrowsError(try ClipDatabaseFile.readBounded(from: file, maximumBytes: 31))
    }
}
