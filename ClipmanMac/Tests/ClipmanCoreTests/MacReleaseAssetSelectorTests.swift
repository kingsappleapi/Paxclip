import XCTest
@testable import ClipmanCore

final class MacReleaseAssetSelectorTests: XCTestCase {
    func testAppleSiliconSelectsItsOwnAssetRegardlessOfListingOrder() {
        let assets = ["Paxclip-macOS-Intel-3.1.5.zip", "Paxclip-macOS-3.1.5.zip"]

        XCTAssertEqual(
            MacReleaseAssetSelector.preferredName(in: assets, version: "3.1.5", architecture: .appleSilicon),
            "Paxclip-macOS-3.1.5.zip"
        )
    }

    func testIntelSelectsOnlyAnIntelAsset() {
        let assets = ["Paxclip-macOS-3.1.5.zip", "Paxclip-macOS-Intel-3.1.5.zip"]

        XCTAssertEqual(
            MacReleaseAssetSelector.preferredName(in: assets, version: "3.1.5", architecture: .intel),
            "Paxclip-macOS-Intel-3.1.5.zip"
        )
        XCTAssertNil(MacReleaseAssetSelector.preferredName(
            in: ["Paxclip-macOS-3.1.5.zip", "ClipVaultMac-3.1.5.zip"],
            version: "3.1.5",
            architecture: .intel
        ))
    }

    func testIgnoresDifferentVersionsAndLookalikeNames() {
        XCTAssertNil(MacReleaseAssetSelector.preferredName(
            in: ["Paxclip-macOS-Intel-3.1.4.zip", "Paxclip-macOS-Intel-3.1.5-debug.zip"],
            version: "3.1.5",
            architecture: .intel
        ))
    }

    func testFetchesReleaseAssetsWhenEmbeddedListIsStale() async throws {
        var fetchCount = 0
        let selected = try await MacReleaseAssetSelector.preferredAsset(
            in: ["ClipVault-3.1.5.zip"],
            name: \.self,
            version: "3.1.5",
            architecture: .intel
        ) {
            fetchCount += 1
            return ["Paxclip-macOS-3.1.5.zip", "Paxclip-macOS-Intel-3.1.5.zip"]
        }

        XCTAssertEqual(selected, "Paxclip-macOS-Intel-3.1.5.zip")
        XCTAssertEqual(fetchCount, 1)
    }

    func testDoesNotFetchWhenEmbeddedListContainsTheMatchingAsset() async throws {
        let selected = try await MacReleaseAssetSelector.preferredAsset(
            in: ["Paxclip-macOS-3.1.5.zip"],
            name: \.self,
            version: "3.1.5",
            architecture: .appleSilicon
        ) {
            XCTFail("A complete embedded asset list should not be fetched again")
            return []
        }

        XCTAssertEqual(selected, "Paxclip-macOS-3.1.5.zip")
    }
}
