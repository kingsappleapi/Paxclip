import XCTest
@testable import Paxclip

/// Translation behaviour covered by the shared language pack: known sentences resolve to
/// their Chinese entry, unknown sentences fall back to English, placeholders are filled
/// in order, and a translated title still recovers its English key so the F1 contextual
/// help dictionary keeps matching.
final class LocalizationTests: XCTestCase {

    private static let pack = LocalizationTests.loadPack()

    override func setUp() {
        super.setUp()
        Localization.installLookup { key in
            LocalizationTests.pack[key] ?? key
        }
    }

    override func tearDown() {
        Localization.restoreLookup()
        super.tearDown()
    }

    func testKnownSentencesTranslate() throws {
        try XCTSkipIf(LocalizationTests.pack.isEmpty, "locales/zh-CN.json is not reachable from the test bundle")
        XCTAssertEqual(Localization.t("Cancel"), "取消")
        XCTAssertEqual(Localization.t("Copy"), "复制")
        XCTAssertEqual(Localization.t("File transfer"), "文件传输")
    }

    func testUnknownSentenceStaysEnglish() {
        let notInPack = "A sentence that no language pack contains."
        XCTAssertEqual(Localization.t(notInPack), notInPack)
        XCTAssertEqual(Localization.t("Paxclip"), "Paxclip")
    }

    func testEmptyKeyIsReturnedAsIs() {
        XCTAssertEqual(Localization.t(""), "")
    }

    func testFormatFillsPlaceholdersInOrder() {
        XCTAssertEqual(
            Localization.format("{0} wants to send {1}", "Alice", "clipboard.txt"),
            "Alice 想要发送 clipboard.txt"
        )
    }

    func testFormatToleratesMissingArguments() {
        // The translation keeps its {1} placeholder; substituting fewer arguments must not throw.
        let message = Localization.format("{0} wants to send {1}", "Alice")
        XCTAssertTrue(message.contains("Alice"))
        XCTAssertTrue(message.contains("{1}"))
    }

    func testTranslatedTitleKeepsItsEnglishHelpKey() {
        let rendered = Localization.t("Cancel")
        XCTAssertEqual(rendered, "取消")
        XCTAssertEqual(Localization.englishKey(for: rendered), "Cancel")
    }

    // MARK: - Helpers

    /// Walks up from this source file until it finds the repository's language pack,
    /// mirroring how the Windows regression tests locate it.
    private static func loadPack() -> [String: String] {
        var directory = URL(fileURLWithPath: #filePath)
        let fileManager = FileManager.default
        while true {
            let candidate = directory.appendingPathComponent("locales/zh-CN.json")
            if fileManager.fileExists(atPath: candidate.path) {
                guard let data = try? Data(contentsOf: candidate),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: String]
                else { return [:] }
                return object
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { return [:] }
            directory = parent
        }
    }
}
