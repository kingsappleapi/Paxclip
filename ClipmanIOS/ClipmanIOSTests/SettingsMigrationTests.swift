import XCTest
@testable import ClipVault

final class SettingsMigrationTests: XCTestCase {
    @MainActor
    func testExistingBackupFolderSeedsSharedFolder() {
        var settings = ClipmanSettings.empty
        settings.cloudBackupBookmark = Data([1, 2, 3])
        settings.cloudBackupFolderName = "Paxclip Backup"

        settings.reuseBackupFolderForSharedSyncIfNeeded()

        XCTAssertEqual(settings.sharedFolderBookmark, settings.cloudBackupBookmark)
        XCTAssertEqual(settings.sharedFolderName, "Paxclip Backup")
    }

    @MainActor
    func testExplicitSharedFolderIsNotReplacedByBackupFolder() {
        var settings = ClipmanSettings.empty
        settings.cloudBackupBookmark = Data([1, 2, 3])
        settings.cloudBackupFolderName = "Paxclip Backup"
        settings.sharedFolderBookmark = Data([4, 5, 6])
        settings.sharedFolderName = "Paxclip Sync"

        settings.reuseBackupFolderForSharedSyncIfNeeded()

        XCTAssertEqual(settings.sharedFolderBookmark, Data([4, 5, 6]))
        XCTAssertEqual(settings.sharedFolderName, "Paxclip Sync")
    }
}
