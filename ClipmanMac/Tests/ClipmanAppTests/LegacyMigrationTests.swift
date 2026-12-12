import XCTest
@testable import ClipVault

final class LegacyMigrationTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory
            .appendingPathComponent("ClipVaultLegacyMigration-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root {
            try? fileManager.removeItem(at: root)
        }
    }

    func testMovesLegacyFolderAndRenamesHistoryDatabase() throws {
        let support = root.appendingPathComponent("ClipVault", isDirectory: true)
        let legacy = root.appendingPathComponent("Clipman", isDirectory: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)

        let legacyDatabase = legacy.appendingPathComponent(LegacyDataMigration.legacyHistoryFileName)
        try Data("history".utf8).write(to: legacyDatabase)
        try Data("secrets".utf8).write(to: legacy.appendingPathComponent("Mac-secrets.clipdb"))
        try writeJSON(["machineName": "Mac", "databasePath": legacyDatabase.path],
                      to: legacy.appendingPathComponent("Mac-settings.json"))
        try writeJSON(["clients": ["Mac": legacy.path]],
                      to: legacy.appendingPathComponent("settings-location.json"))

        LegacyDataMigration.run(applicationSupportURL: support)

        XCTAssertFalse(fileManager.fileExists(atPath: legacy.path), "The emptied legacy folder should be removed")
        let migratedDatabase = support.appendingPathComponent(LegacyDataMigration.historyFileName)
        XCTAssertTrue(fileManager.fileExists(atPath: migratedDatabase.path))
        XCTAssertFalse(fileManager.fileExists(atPath: support.appendingPathComponent(LegacyDataMigration.legacyHistoryFileName).path))
        XCTAssertTrue(fileManager.fileExists(atPath: support.appendingPathComponent("Mac-secrets.clipdb").path))

        let settings = try readJSON(support.appendingPathComponent("Mac-settings.json"))
        XCTAssertEqual(settings["databasePath"] as? String, migratedDatabase.path)

        let pointer = try readJSON(support.appendingPathComponent("settings-location.json"))
        XCTAssertEqual((pointer["clients"] as? [String: String])?["Mac"], support.path)

        XCTAssertTrue(fileManager.fileExists(atPath: support.appendingPathComponent(LegacyDataMigration.markerFileName).path))
    }

    func testRenamesHistoryDatabaseInTheConfiguredDataFolder() throws {
        let support = root.appendingPathComponent("ClipVault", isDirectory: true)
        let shared = root.appendingPathComponent("Shared", isDirectory: true)
        try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: shared, withIntermediateDirectories: true)

        let legacyDatabase = shared.appendingPathComponent(LegacyDataMigration.legacyHistoryFileName)
        try Data("shared history".utf8).write(to: legacyDatabase)
        try writeJSON(["machineName": "Mac", "databasePath": legacyDatabase.path],
                      to: shared.appendingPathComponent("Mac-settings.json"))
        try writeJSON(["clients": ["Mac": shared.path]],
                      to: support.appendingPathComponent("settings-location.json"))

        LegacyDataMigration.run(applicationSupportURL: support)

        let migratedDatabase = shared.appendingPathComponent(LegacyDataMigration.historyFileName)
        XCTAssertTrue(fileManager.fileExists(atPath: migratedDatabase.path))
        XCTAssertFalse(fileManager.fileExists(atPath: legacyDatabase.path))
        let settings = try readJSON(shared.appendingPathComponent("Mac-settings.json"))
        XCTAssertEqual(settings["databasePath"] as? String, migratedDatabase.path)
    }

    func testAdoptsHistoryWhenClipVaultFolderWasAlreadyCreated() throws {
        let support = root.appendingPathComponent("ClipVault", isDirectory: true)
        let legacy = root.appendingPathComponent("Clipman", isDirectory: true)
        try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)

        let supportDatabase = support.appendingPathComponent(LegacyDataMigration.historyFileName)
        try writeJSON(["machineName": "Mac", "databasePath": supportDatabase.path],
                      to: support.appendingPathComponent("Mac-settings.json"))
        let legacyDatabase = legacy.appendingPathComponent(LegacyDataMigration.legacyHistoryFileName)
        try Data("old history".utf8).write(to: legacyDatabase)
        try writeJSON(["machineName": "Mac", "databasePath": legacyDatabase.path],
                      to: legacy.appendingPathComponent("Mac-settings.json"))

        LegacyDataMigration.run(applicationSupportURL: support)

        XCTAssertEqual(try Data(contentsOf: supportDatabase), Data("old history".utf8))
        XCTAssertFalse(fileManager.fileExists(atPath: legacyDatabase.path))
    }

    func testMarkerPreventsASecondRun() throws {
        let support = root.appendingPathComponent("ClipVault", isDirectory: true)
        let legacy = root.appendingPathComponent("Clipman", isDirectory: true)
        try fileManager.createDirectory(at: support, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: legacy, withIntermediateDirectories: true)

        let marker = support.appendingPathComponent(LegacyDataMigration.markerFileName)
        try writeJSON(["version": 1], to: marker)
        let leftover = legacy.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: leftover)

        LegacyDataMigration.run(applicationSupportURL: support)

        XCTAssertTrue(fileManager.fileExists(atPath: leftover.path))
        XCTAssertFalse(fileManager.fileExists(atPath: support.appendingPathComponent("keep.txt").path))
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted])
        try data.write(to: url)
    }

    private func readJSON(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
