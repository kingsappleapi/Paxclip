import XCTest
@testable import Paxclip

/// Placeholder and fallback behaviour of the runtime translation wrapper that feeds
/// enum labels and dynamically assembled status messages on iOS.  The stubbed lookup
/// mirrors the pack entries so the expectation does not depend on the device locale.
final class LocalizationTests: XCTestCase {

    private let stub: [String: String] = [
        "Cancel": "取消",
        "File transfer": "文件传输",
        "Group: {0}": "分组：{0}",
        "{0} clipboard history. Page {1} of {2}.": "{0} 剪贴板历史记录。第 {1} 页，共 {2} 页。",
    ]

    override func setUp() {
        super.setUp()
        Localization.installLookup { [stub] key in stub[key] ?? key }
    }

    override func tearDown() {
        Localization.restoreLookup()
        super.tearDown()
    }

    func testKnownSentencesTranslate() {
        XCTAssertEqual(Localization.t("Cancel"), "取消")
        XCTAssertEqual(Localization.t("File transfer"), "文件传输")
    }

    func testUnknownSentenceStaysEnglish() {
        let notInPack = "A sentence that no language pack contains."
        XCTAssertEqual(Localization.t(notInPack), notInPack)
    }

    func testEmptyKeyIsReturnedAsIs() {
        XCTAssertEqual(Localization.t(""), "")
    }

    func testFormatFillsPlaceholdersInOrder() {
        XCTAssertEqual(Localization.format("Group: {0}", "Work"), "分组：Work")
        XCTAssertEqual(
            Localization.format("{0} clipboard history. Page {1} of {2}.", "Paxclip", 2, 9),
            "Paxclip 剪贴板历史记录。第 2 页，共 9 页。"
        )
    }

    func testFormatToleratesMissingArguments() {
        // The translation keeps its {1} / {2} placeholders; substituting fewer arguments
        // must not throw and the unprovided placeholders stay literal.
        let message = Localization.format("{0} clipboard history. Page {1} of {2}.", "Paxclip")
        XCTAssertTrue(message.contains("Paxclip"))
        XCTAssertTrue(message.contains("{1}"))
        XCTAssertTrue(message.contains("{2}"))
    }
}
