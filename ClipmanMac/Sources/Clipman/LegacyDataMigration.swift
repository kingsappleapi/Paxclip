import Foundation

/// One-time migration from the pre-rename Clipman on-disk layout to ClipVault.
///
/// Renaming the product changed three persistent identities at the same time:
/// the Application Support folder, the default history database file name, and
/// the Keychain service names. Without this migration an existing Mac install
/// looks like a fresh install: its history, settings and data-folder pointer all
/// stay behind under the old paths. Every step is best effort and idempotent,
/// and a marker file keeps the work from running twice.
enum LegacyDataMigration {
    static let markerFileName = "clipman-legacy-migration.json"
    static let legacyFolderName = "Clipman"
    static let legacyHistoryFileName = "clipman-history.clipdb"
    static let historyFileName = "clipvault-history.clipdb"

    private static let markerVersion = 1

    static func run(
        applicationSupportURL: URL,
        fileManager: FileManager = .default,
        log: (String) -> Void = { _ in }
    ) {
        let markerURL = applicationSupportURL.appendingPathComponent(markerFileName)
        guard !fileManager.fileExists(atPath: markerURL.path) else { return }

        let legacyDirectory = applicationSupportURL
            .deletingLastPathComponent()
            .appendingPathComponent(legacyFolderName, isDirectory: true)

        do {
            try fileManager.createDirectory(at: applicationSupportURL, withIntermediateDirectories: true)
        } catch {
            log("Legacy migration skipped: could not create \(applicationSupportURL.path). \(error.localizedDescription)")
            return
        }

        var report = Report()
        let legacyDirectoryExists = fileManager.fileExists(atPath: legacyDirectory.path)
        if legacyDirectoryExists {
            let moved = moveContents(
                from: legacyDirectory,
                to: applicationSupportURL,
                fileManager: fileManager,
                report: &report
            )
            report.movedItems = moved
            let adopted = adoptMissingDatabases(
                from: legacyDirectory,
                to: applicationSupportURL,
                fileManager: fileManager,
                report: &report
            )
            report.adoptedDatabases = adopted
        }

        let pointerURL = applicationSupportURL.appendingPathComponent("settings-location.json")
        rewritePaths(
            in: pointerURL,
            legacyDirectory: legacyDirectory,
            applicationSupportURL: applicationSupportURL,
            report: &report,
            log: log
        )

        var folders = [applicationSupportURL]
        if let pointer = readJSONObject(pointerURL) {
            for folder in pointerFolders(pointer) where !folder.isEmpty {
                let url = URL(fileURLWithPath: folder)
                if !folders.contains(where: { $0.standardizedFileURL.path == url.standardizedFileURL.path }) {
                    folders.append(url)
                }
            }
        }

        for folder in folders {
            let renamed = renameHistoryDatabase(in: folder, fileManager: fileManager, report: &report)
            report.renamedDatabases.append(contentsOf: renamed)
            let cacheRenamed = renameServerCacheDatabases(in: folder, fileManager: fileManager, report: &report)
            report.renamedDatabases.append(contentsOf: cacheRenamed)
            for settingsURL in settingsFiles(in: folder, fileManager: fileManager) {
                rewritePaths(
                    in: settingsURL,
                    legacyDirectory: legacyDirectory,
                    applicationSupportURL: applicationSupportURL,
                    report: &report,
                    log: log
                )
            }
        }

        if legacyDirectoryExists, !removeIfEmpty(legacyDirectory, fileManager: fileManager) {
            report.warnings.append("The legacy folder \(legacyDirectory.path) was kept because it still holds files.")
        }

        writeMarker(markerURL, report: report, fileManager: fileManager, log: log)

        let summary = "Legacy migration finished. moved=\(report.movedItems.count) adopted=\(report.adoptedDatabases.count) renamed=\(report.renamedDatabases.count) warnings=\(report.warnings.count)"
        log(summary)
        for warning in report.warnings {
            log("Legacy migration warning: \(warning)")
        }
    }

    // MARK: - Folder moves

    private static func moveContents(
        from source: URL,
        to destination: URL,
        fileManager: FileManager,
        report: inout Report
    ) -> [String] {
        guard let items = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) else {
            report.warnings.append("Could not list \(source.path).")
            return []
        }
        var moved: [String] = []
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: target.path) {
                report.warnings.append("Kept \(item.lastPathComponent) in the legacy folder because a Paxclip copy already exists.")
                continue
            }
            do {
                try fileManager.moveItem(at: item, to: target)
                moved.append(item.lastPathComponent)
            } catch {
                report.warnings.append("Could not move \(item.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return moved
    }

    /// When Paxclip was already started once before this migration ran, its
    /// folder exists but may hold no history yet. Adopt legacy databases whose
    /// names are still free so the old history keeps working.
    private static func adoptMissingDatabases(
        from source: URL,
        to destination: URL,
        fileManager: FileManager,
        report: inout Report
    ) -> [String] {
        guard let items = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) else {
            return []
        }
        var adopted: [String] = []
        for item in items where item.pathExtension.lowercased() == "clipdb" {
            let target = destination.appendingPathComponent(item.lastPathComponent)
            guard !fileManager.fileExists(atPath: target.path) else { continue }
            do {
                try fileManager.moveItem(at: item, to: target)
                adopted.append(item.lastPathComponent)
            } catch {
                report.warnings.append("Could not adopt \(item.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return adopted
    }

    private static func removeIfEmpty(_ directory: URL, fileManager: FileManager) -> Bool {
        guard let remaining = try? fileManager.contentsOfDirectory(atPath: directory.path), remaining.isEmpty else {
            return false
        }
        return (try? fileManager.removeItem(at: directory)) != nil
    }

    // MARK: - Database file names

    private static func renameHistoryDatabase(
        in folder: URL,
        fileManager: FileManager,
        report: inout Report
    ) -> [String] {
        let legacyURL = folder.appendingPathComponent(legacyHistoryFileName)
        let newURL = folder.appendingPathComponent(historyFileName)
        guard fileManager.fileExists(atPath: legacyURL.path) else { return [] }
        guard !fileManager.fileExists(atPath: newURL.path) else {
            report.warnings.append("Left \(legacyURL.path) in place because \(historyFileName) already exists.")
            return []
        }
        do {
            try fileManager.moveItem(at: legacyURL, to: newURL)
            return [newURL.path]
        } catch {
            report.warnings.append("Could not rename \(legacyURL.path): \(error.localizedDescription)")
            return []
        }
    }

    private static func settingsFiles(in folder: URL, fileManager: FileManager) -> [URL] {
        guard let items = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return []
        }
        return items.filter { $0.lastPathComponent.hasSuffix("-settings.json") }
    }

    /// Server storage mode keeps a per-machine history copy under
    /// `<data folder>/ServerCache/<machine>/`, which also used the old file name.
    private static func renameServerCacheDatabases(
        in folder: URL,
        fileManager: FileManager,
        report: inout Report
    ) -> [String] {
        let cache = folder.appendingPathComponent("ServerCache", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: cache.path, isDirectory: &isDirectory), isDirectory.boolValue,
              let machineFolders = try? fileManager.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)
        else { return [] }

        var renamed: [String] = []
        for machineFolder in machineFolders {
            var childIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: machineFolder.path, isDirectory: &childIsDirectory),
                  childIsDirectory.boolValue
            else { continue }
            renamed.append(contentsOf: renameHistoryDatabase(in: machineFolder, fileManager: fileManager, report: &report))
        }
        return renamed
    }

    // MARK: - JSON path rewriting

    private static func rewritePaths(
        in url: URL,
        legacyDirectory: URL,
        applicationSupportURL: URL,
        report: inout Report,
        log: (String) -> Void
    ) {
        guard let object = readJSONObject(url) else { return }
        var changed = false
        let rewritten = rewriteValue(
            object,
            legacyPath: legacyDirectory.standardizedFileURL.path,
            newPath: applicationSupportURL.standardizedFileURL.path,
            changed: &changed
        )
        guard changed, let dictionary = rewritten as? [String: Any] else { return }
        guard let data = try? JSONSerialization.data(
            withJSONObject: dictionary,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else {
            report.warnings.append("Could not encode \(url.path).")
            return
        }
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            report.warnings.append("Could not rewrite \(url.path): \(error.localizedDescription)")
            log("Legacy migration could not rewrite \(url.path).")
        }
    }

    private static func rewriteValue(
        _ value: Any,
        legacyPath: String,
        newPath: String,
        changed: inout Bool
    ) -> Any {
        if let string = value as? String {
            let rewritten = rewriteString(string, legacyPath: legacyPath, newPath: newPath)
            if rewritten != string { changed = true }
            return rewritten
        }
        if let dictionary = value as? [String: Any] {
            var result: [String: Any] = [:]
            for (key, item) in dictionary {
                result[key] = rewriteValue(item, legacyPath: legacyPath, newPath: newPath, changed: &changed)
            }
            return result
        }
        if let array = value as? [Any] {
            return array.map { rewriteValue($0, legacyPath: legacyPath, newPath: newPath, changed: &changed) }
        }
        return value
    }

    private static func rewriteString(_ value: String, legacyPath: String, newPath: String) -> String {
        var result = value
        if result == legacyPath {
            result = newPath
        } else if result.hasPrefix(legacyPath + "/") {
            result = newPath + String(result.dropFirst(legacyPath.count))
        }
        let legacySuffix = "/" + legacyHistoryFileName
        if result.hasSuffix(legacySuffix) {
            result = String(result.dropLast(legacyHistoryFileName.count)) + historyFileName
        }
        return result
    }

    private static func readJSONObject(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private static func pointerFolders(_ object: [String: Any]) -> [String] {
        var folders: [String] = []
        if let dataFolder = object["dataFolder"] as? String {
            folders.append(dataFolder)
        }
        if let clients = object["clients"] as? [String: String] {
            folders.append(contentsOf: clients.values.sorted())
        }
        return folders
    }

    // MARK: - Marker

    private static func writeMarker(
        _ url: URL,
        report: Report,
        fileManager: FileManager,
        log: (String) -> Void
    ) {
        let object: [String: Any] = [
            "version": markerVersion,
            "completedAt": ISO8601DateFormatter().string(from: Date()),
            "movedItems": report.movedItems,
            "adoptedDatabases": report.adoptedDatabases,
            "renamedDatabases": report.renamedDatabases,
            "warnings": report.warnings
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        do {
            try data.write(to: url, options: [.atomic])
        } catch {
            log("Legacy migration could not write its marker at \(url.path). \(error.localizedDescription)")
        }
    }

    private struct Report {
        var movedItems: [String] = []
        var adoptedDatabases: [String] = []
        var renamedDatabases: [String] = []
        var warnings: [String] = []
    }
}
