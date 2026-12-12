import XCTest
@testable import ClipmanCore

final class MacReleaseAssetSelectorTests: XCTestCase {
    func testAppleSiliconSelectsItsOwnAssetRegardlessOfListingOrder() {
        let assets = ["ClipVault-macOS-Intel-3.1.5.zip", "ClipVault-macOS-3.1.5.zip"]

        XCTAssertEqual(
            MacReleaseAssetSelector.preferredName(in: assets, version: "3.1.5", architecture: .appleSilicon),
            "ClipVault-macOS-3.1.5.zip"
        )
    }

    func testIntelSelectsOnlyAnIntelAsset() {
        let assets = ["ClipVault-macOS-3.1.5.zip", "ClipVault-macOS-Intel-3.1.5.zip"]

        XCTAssertEqual(
            MacReleaseAssetSelector.preferredName(in: assets, version: "3.1.5", architecture: .intel),
            "ClipVault-macOS-Intel-3.1.5.zip"
        )
        XCTAssertNil(MacReleaseAssetSelector.preferredName(
            in: ["ClipVault-macOS-3.1.5.zip", "ClipVaultMac-3.1.5.zip"],
            version: "3.1.5",
            architecture: .intel
        ))
    }

    func testIgnoresDifferentVersionsAndLookalikeNames() {
        XCTAssertNil(MacReleaseAssetSelector.preferredName(
            in: ["ClipVault-macOS-Intel-3.1.4.zip", "ClipVault-macOS-Intel-3.1.5-debug.zip"],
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
            return ["ClipVault-macOS-3.1.5.zip", "ClipVault-macOS-Intel-3.1.5.zip"]
        }

        XCTAssertEqual(selected, "ClipVault-macOS-Intel-3.1.5.zip")
        XCTAssertEqual(fetchCount, 1)
    }

    func testDoesNotFetchWhenEmbeddedListContainsTheMatchingAsset() async throws {
        let selected = try await MacReleaseAssetSelector.preferredAsset(
            in: ["ClipVault-macOS-3.1.5.zip"],
            name: \.self,
            version: "3.1.5",
            architecture: .appleSilicon
        ) {
            XCTFail("A complete embedded asset list should not be fetched again")
            return []
        }

        XCTAssertEqual(selected, "ClipVault-macOS-3.1.5.zip")
    }
}
