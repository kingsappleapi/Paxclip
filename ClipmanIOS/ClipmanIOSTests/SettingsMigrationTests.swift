import XCTest
@testable import Paxclip

final class SettingsMigrationTests: XCTestCase {
    @MainActor
    func testLegacyServerModeAndEmptySettingsDefaultToLocal() {
        XCTAssertEqual(ClipmanSettings.empty.storageMode, .local)
        XCTAssertEqual(MobileStorageMode.fromStoredValue(nil), .local)
        XCTAssertEqual(MobileStorageMode.fromStoredValue("server"), .local)
        XCTAssertEqual(MobileStorageMode.fromStoredValue("sharedFolder"), .sharedFolder)
    }

    @MainActor
    func testExistingBackupFolderSeedsSharedFolder() {
        let defaults = UserDefaults.standard
        let keys = [
            "storageMode",
            "sharedFolderBookmark",
            "sharedFolderName",
            "cloudBackupBookmark",
            "cloudBackupFolderName"
        ]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for key in keys {
                if let value = saved[key] ?? nil {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        defaults.set("server", forKey: "storageMode")
        defaults.removeObject(forKey: "sharedFolderBookmark")
        defaults.removeObject(forKey: "sharedFolderName")
        defaults.set(Data([1, 2, 3]), forKey: "cloudBackupBookmark")
        defaults.set("Paxclip Backup", forKey: "cloudBackupFolderName")

        let loaded = SettingsStore.load()

        XCTAssertEqual(loaded.storageMode, .local)
        XCTAssertEqual(loaded.sharedFolderBookmark, Data([1, 2, 3]))
        XCTAssertEqual(loaded.sharedFolderName, "Paxclip Backup")
    }

    @MainActor
    func testExplicitSharedFolderIsNotReplacedByBackupFolder() {
        let defaults = UserDefaults.standard
        let keys = [
            "storageMode",
            "sharedFolderBookmark",
            "sharedFolderName",
            "cloudBackupBookmark",
            "cloudBackupFolderName"
        ]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for key in keys {
                if let value = saved[key] ?? nil {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        defaults.set("sharedFolder", forKey: "storageMode")
        defaults.set(Data([4, 5, 6]), forKey: "sharedFolderBookmark")
        defaults.set("Paxclip Sync", forKey: "sharedFolderName")
        defaults.set(Data([1, 2, 3]), forKey: "cloudBackupBookmark")
        defaults.set("Paxclip Backup", forKey: "cloudBackupFolderName")

        let loaded = SettingsStore.load()

        XCTAssertEqual(loaded.storageMode, .sharedFolder)
        XCTAssertEqual(loaded.sharedFolderBookmark, Data([4, 5, 6]))
        XCTAssertEqual(loaded.sharedFolderName, "Paxclip Sync")
    }
}
