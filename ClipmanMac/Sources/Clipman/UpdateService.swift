import AppKit
import ClipmanCore
import CryptoKit
import Foundation

private final class TrustedUpdateRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, UpdateService.isTrustedUpdateURL(url, allowApiHost: false) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor
final class UpdateService {
    private static let maxDownloadBytes: Int64 = 128 * 1024 * 1024
    private static let maxExtractedBytes: Int64 = 512 * 1024 * 1024
    private static let maxArchiveEntries = 10_000
    private static let maxReleasesResponseBytes = 4 * 1024 * 1024
    private static let sha256DigestRegex = try! NSRegularExpression(pattern: "^sha256:[0-9a-fA-F]{64}$")

    private struct GitHubRelease: Decodable {
        let id: Int
        let tag_name: String
        let html_url: String
        let draft: Bool
        let prerelease: Bool
        let assets: [GitHubAsset]
    }

    private struct GitHubAsset: Decodable {
        let name: String
        let browser_download_url: String
        let digest: String?
    }

    private struct UpdateCandidate {
        let version: String
        let releaseURL: URL
        let downloadURL: URL
        let assetName: String
        let digest: String?
    }

    private let releasesURL = URL(string: "https://api.github.com/repos/kingscodesforyou/Paxclip/releases?per_page=20")!
    private let downloadSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config, delegate: TrustedUpdateRedirectDelegate(), delegateQueue: nil)
    }()

    nonisolated static func isTrustedUpdateURL(_ url: URL, allowApiHost: Bool = false) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              (components.user ?? "").isEmpty,
              (components.password ?? "").isEmpty,
              (components.port == nil || components.port == 443),
              var host = components.host?.lowercased(),
              !host.isEmpty
        else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty { return false }
        if allowApiHost && host == "api.github.com" { return true }
        return host == "github.com" || host.hasSuffix(".githubusercontent.com")
    }

    nonisolated static func isTrustedReleasePageURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              (components.user ?? "").isEmpty,
              (components.password ?? "").isEmpty,
              (components.port == nil || components.port == 443),
              var host = components.host?.lowercased(),
              !host.isEmpty
        else { return false }
        while host.hasSuffix(".") { host.removeLast() }
        return host == "github.com"
    }

    func check(currentVersion: String, manual: Bool, installSilently: Bool) {
        let request = URLRequest(url: releasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        URLSession.shared.dataTask(with: request) { [weak self] data, _, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    if manual { self.showError("Could Not Check for Updates", error.localizedDescription) }
                    return
                }
                guard let data,
                      data.count <= Self.maxReleasesResponseBytes,
                      let releases = try? JSONDecoder().decode([GitHubRelease].self, from: data)
                else {
                    if manual { self.showNoUpdate(currentVersion: currentVersion) }
                    return
                }
                let candidate: UpdateCandidate?
                do {
                    candidate = try await self.bestUpdate(in: releases, currentVersion: currentVersion)
                } catch {
                    if manual { self.showError("Could Not Check for Updates", error.localizedDescription) }
                    return
                }
                guard let candidate else {
                    if manual { self.showNoUpdate(currentVersion: currentVersion) }
                    return
                }

                if installSilently {
                    self.downloadAndInstall(candidate, currentVersion: currentVersion)
                } else if manual {
                    self.promptForUpdate(candidate, currentVersion: currentVersion)
                } else {
                    self.showUpdateAvailable(candidate)
                }
            }
        }.resume()
    }

    func openVersionHistory() {
        if let url = URL(string: "https://github.com/kingscodesforyou/Paxclip/releases") {
            openTrustedReleaseURL(url)
        }
    }

    private func openTrustedReleaseURL(_ url: URL) {
        guard Self.isTrustedReleasePageURL(url) else {
            showError("Could Not Open Link", "The release page URL is not a trusted GitHub HTTPS link.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func bestUpdate(in releases: [GitHubRelease], currentVersion: String) async throws -> UpdateCandidate? {
        let ranked = releases
            .filter { !$0.draft && !$0.prerelease && ($0.tag_name.hasPrefix("v") || $0.tag_name.hasPrefix("mac-v")) }
            .sorted {
                versionParts(normalizedVersion($1.tag_name)).lexicographicallyPrecedes(
                    versionParts(normalizedVersion($0.tag_name))
                )
            }
        var lookupError: Error?
        for release in ranked {
            let version = normalizedVersion(release.tag_name)
            guard isVersion(version, newerThan: currentVersion) else { continue }
            let asset: GitHubAsset?
            do {
                asset = try await MacReleaseAssetSelector.preferredAsset(
                    in: release.assets,
                    name: \.name,
                    version: version,
                    architecture: .current
                ) {
                    try await self.fetchReleaseAssets(id: release.id)
                }
            } catch {
                lookupError = error
                continue
            }
            guard let asset,
                  let releaseURL = URL(string: release.html_url),
                  Self.isTrustedReleasePageURL(releaseURL),
                  let downloadURL = URL(string: asset.browser_download_url),
                  Self.isTrustedUpdateURL(downloadURL, allowApiHost: false)
            else { continue }
            let digest = asset.digest?.trimmingCharacters(in: .whitespacesAndNewlines)
            return UpdateCandidate(
                version: version,
                releaseURL: releaseURL,
                downloadURL: downloadURL,
                assetName: asset.name,
                digest: (digest?.isEmpty == false) ? digest : nil
            )
        }
        if let lookupError { throw lookupError }
        return nil
    }

    private func fetchReleaseAssets(id: Int) async throws -> [GitHubAsset] {
        let url = URL(string: "https://api.github.com/repos/kingscodesforyou/Paxclip/releases/\(id)/assets?per_page=100")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              data.count <= Self.maxReleasesResponseBytes
        else {
            throw NSError(domain: "PaxclipUpdate", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "GitHub could not provide the release assets. Try again later."
            ])
        }
        return try JSONDecoder().decode([GitHubAsset].self, from: data)
    }

    private func promptForUpdate(_ candidate: UpdateCandidate, currentVersion: String) {
        let alert = NSAlert()
        alert.messageText = Localization.format("Paxclip {0} Is Available", candidate.version)
        alert.informativeText = Localization.format("Download and install {0}, then relaunch Paxclip?", candidate.assetName)
        alert.addButton(withTitle: Localization.t("Install"))
        alert.addButton(withTitle: Localization.t("Version History"))
        alert.addButton(withTitle: Localization.t("Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            downloadAndInstall(candidate, currentVersion: currentVersion)
        case .alertSecondButtonReturn:
            openTrustedReleaseURL(candidate.releaseURL)
        default:
            break
        }
    }

    private func showUpdateAvailable(_ candidate: UpdateCandidate) {
        let alert = NSAlert()
        alert.messageText = Localization.format("Paxclip {0} Is Available", candidate.version)
        alert.informativeText = Localization.t("Open Version History to download it, or enable silent installs in Preferences.")
        alert.addButton(withTitle: Localization.t("Version History"))
        alert.addButton(withTitle: Localization.t("Later"))
        if alert.runModal() == .alertFirstButtonReturn {
            openTrustedReleaseURL(candidate.releaseURL)
        }
    }

    private func showNoUpdate(currentVersion: String) {
        let alert = NSAlert()
        alert.messageText = Localization.t("Paxclip Is Up to Date")
        alert.informativeText = Localization.format("Installed version: {0}", currentVersion)
        alert.runModal()
    }

    private func downloadAndInstall(_ candidate: UpdateCandidate, currentVersion: String) {
        guard Self.isTrustedUpdateURL(candidate.downloadURL, allowApiHost: false) else {
            showError("Could Not Download Update", "The update download URL is not a trusted GitHub HTTPS link.")
            return
        }
        let request = URLRequest(url: candidate.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        downloadSession.downloadTask(with: request) { [weak self] location, response, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.showError("Could Not Download Update", error.localizedDescription)
                    return
                }
                guard let httpResponse = response as? HTTPURLResponse,
                      (200...299).contains(httpResponse.statusCode)
                else {
                    self.showError("Could Not Download Update", "The update server returned an unexpected response.")
                    return
                }
                if let finalURL = httpResponse.url, !Self.isTrustedUpdateURL(finalURL, allowApiHost: false) {
                    self.showError("Could Not Download Update", "The update download redirected to an untrusted host.")
                    return
                }
                if httpResponse.expectedContentLength > Self.maxDownloadBytes {
                    self.showError("Could Not Download Update", "The update download exceeds the maximum allowed size.")
                    return
                }
                guard let location else {
                    self.showError("Could Not Download Update", "The download did not produce a file.")
                    return
                }
                do {
                    try self.stageAndInstall(
                        zipURL: location,
                        version: candidate.version,
                        currentVersion: currentVersion,
                        expectedDigest: candidate.digest
                    )
                } catch {
                    self.showError("Could Not Install Update", error.localizedDescription)
                }
            }
        }.resume()
    }

    private func stageAndInstall(
        zipURL: URL,
        version: String,
        currentVersion: String,
        expectedDigest: String?
    ) throws {
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: zipURL.path)
        let downloadedBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard downloadedBytes > 0, downloadedBytes <= Self.maxDownloadBytes else {
            throw NSError(domain: "PaxclipUpdate", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "The downloaded update ZIP exceeds the allowed size limit."
            ])
        }

        let staging = fileManager.temporaryDirectory.appendingPathComponent("PaxclipMacUpdate-\(UUID().uuidString)", isDirectory: true)
        var installerStarted = false
        defer {
            if !installerStarted { try? fileManager.removeItem(at: staging) }
        }
        let extract = staging.appendingPathComponent("extract", isDirectory: true)
        try fileManager.createDirectory(at: extract, withIntermediateDirectories: true)

        let copiedZip = staging.appendingPathComponent("PaxclipMac-\(version).zip")
        if fileManager.fileExists(atPath: copiedZip.path) {
            try fileManager.removeItem(at: copiedZip)
        }
        try fileManager.copyItem(at: zipURL, to: copiedZip)

        // Verify publisher-provided SHA-256 digest and inspect archive contents before extraction.
        if let expectedDigest, !expectedDigest.isEmpty {
            try verifyZipDigest(at: copiedZip, expectedDigest: expectedDigest)
        }
        try inspectArchiveBeforeExtraction(at: copiedZip)
        try run("/usr/bin/ditto", arguments: ["-x", "-k", copiedZip.path, extract.path])

        let stagedApp = findPaxclipApp(in: extract)
        guard let stagedApp else {
            throw NSError(domain: "PaxclipUpdate", code: 1, userInfo: [NSLocalizedDescriptionKey: "The update ZIP did not contain Paxclip.app."])
        }

        try validateUpdate(
            of: stagedApp,
            architecture: .current,
            expectedVersion: version,
            currentVersion: currentVersion
        )

        let targetApp = Bundle.main.bundleURL.path.hasPrefix("/Applications/")
            ? Bundle.main.bundleURL
            : URL(fileURLWithPath: "/Applications/Paxclip.app")
        let scriptURL = staging.appendingPathComponent("install-paxclip-update.zsh")
        let script = installationScript(stagedApp: stagedApp, targetApp: targetApp, staging: staging,
                                        processID: ProcessInfo.processInfo.processIdentifier)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [scriptURL.path]
        try process.run()
        installerStarted = true
        NSApp.terminate(nil)
    }

    func installationScript(stagedApp: URL, targetApp: URL, staging: URL, processID: Int32, relaunch: Bool = true) -> String {
        let identifier = UUID().uuidString
        let wait = processID > 0 ? """
        for attempt in {1..150}; do
          if ! kill -0 \(processID) 2>/dev/null; then break; fi
          sleep 0.2
        done
        if kill -0 \(processID) 2>/dev/null; then
          print -r -- 'Paxclip did not exit within 30 seconds; the installed app was not changed.'
          exit 1
        fi
        """ : ""
        return """
        #!/bin/zsh
        set -euo pipefail
        target=\(shellQuote(targetApp.path))
        staging=\(shellQuote(staging.path))
        incoming=\(shellQuote(targetApp.path + ".update-" + identifier))
        backup=\(shellQuote(targetApp.path + ".rollback-" + identifier))
        exec > "$staging/install.log" 2>&1
        finish() {
          local result=$?
          trap - EXIT
          if (( result != 0 )) && [[ -e "$backup" && ! -e "$target" ]]; then
            /bin/mv "$backup" "$target" || print -r -- "Previous app retained at $backup; restore it manually."
          fi
          /bin/rm -rf "$incoming"
          if (( result == 0 )); then /bin/rm -rf "$backup" "$staging"; fi
          exit $result
        }
        trap finish EXIT
        \(wait)
        /usr/bin/ditto \(shellQuote(stagedApp.path)) "$incoming"
        if [[ -e "$target" ]]; then /bin/mv "$target" "$backup"; fi
        /bin/mv "$incoming" "$target"
        \(relaunch ? "/usr/bin/open -g \"$target\"" : "")
        """
    }

    func validateUpdate(
        of appURL: URL,
        architecture: MacReleaseAssetSelector.Architecture,
        expectedVersion: String? = nil,
        currentVersion: String? = nil
    ) throws {
        try verifyReleaseSignature(of: appURL)
        try verifyArchitecture(of: appURL, architecture: architecture)
        if let expectedVersion {
            try verifyBundleVersion(of: appURL, expectedVersion: expectedVersion, currentVersion: currentVersion)
        }
    }

    func verifyBundleVersion(of appURL: URL, expectedVersion: String, currentVersion: String?) throws {
        guard let rawVersion = Bundle(url: appURL)?.infoDictionary?["CFBundleShortVersionString"] as? String else {
            throw NSError(domain: "PaxclipUpdate", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "The update does not declare a readable version number. The installed Paxclip app has not been changed."
            ])
        }
        let bundleVersion = normalizedVersion(rawVersion)
        let targetVersion = normalizedVersion(expectedVersion)
        guard !bundleVersion.isEmpty, bundleVersion == targetVersion else {
            throw NSError(domain: "PaxclipUpdate", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "The downloaded update version (\(bundleVersion)) does not match the expected release version (\(targetVersion))."
            ])
        }
        if let currentVersion, !isVersion(bundleVersion, newerThan: currentVersion) {
            throw NSError(domain: "PaxclipUpdate", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "Refusing to install an older or equal version (\(bundleVersion)) over the installed version (\(normalizedVersion(currentVersion)))."
            ])
        }
    }

    private func verifyZipDigest(at url: URL, expectedDigest: String) throws {
        let trimmed = expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard Self.sha256DigestRegex.firstMatch(in: trimmed, range: range) != nil else {
            throw NSError(domain: "PaxclipUpdate", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "The update metadata contained an invalid SHA-256 digest."
            ])
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let actualHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard trimmed.lowercased() == "sha256:\(actualHex)" else {
            throw NSError(domain: "PaxclipUpdate", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "The downloaded update failed its SHA-256 integrity check."
            ])
        }
    }

    private func inspectArchiveBeforeExtraction(at zipURL: URL) throws {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-l", zipURL.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let output = String(data: data, encoding: .utf8)
        else {
            throw NSError(domain: "PaxclipUpdate", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "The update archive could not be inspected before extraction."
            ])
        }
        var totalBytes: Int64 = 0
        var entryCount = 0
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            // zipinfo -l lines look like: "-rwxr-xr-x  3.0 unx   12345 bx defN 24-Jan-01 12:00 Paxclip.app/..."
            let fields = line.split(maxSplits: 9, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard fields.count == 10,
                  let size = Int64(fields[3])
            else { continue }
            let entryPath = String(fields[9])
            if entryPath.hasPrefix("/") || entryPath.contains("\\") ||
               entryPath.split(separator: "/").contains("..") {
                throw NSError(domain: "PaxclipUpdate", code: 12, userInfo: [
                    NSLocalizedDescriptionKey: "The update archive contains an unsafe file path."
                ])
            }
            entryCount += 1
            totalBytes += size
            if entryCount > Self.maxArchiveEntries || totalBytes > Self.maxExtractedBytes {
                throw NSError(domain: "PaxclipUpdate", code: 13, userInfo: [
                    NSLocalizedDescriptionKey: "The update archive exceeds the allowed extraction size or file count."
                ])
            }
        }
    }

    func verifyArchitecture(of appURL: URL, architecture: MacReleaseAssetSelector.Architecture) throws {
        // Foundation reads Mach-O architecture metadata without developer tools
        // or executing the downloaded app (including Intel apps on Apple Silicon).
        guard let supported = Bundle(url: appURL)?.executableArchitectures, !supported.isEmpty else {
            throw NSError(domain: "PaxclipUpdate", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "The update does not contain a readable Mac executable. The installed Paxclip app has not been changed."
            ])
        }
        let required: Int
        switch architecture {
        case .appleSilicon: required = NSBundleExecutableArchitectureARM64
        case .intel: required = NSBundleExecutableArchitectureX86_64
        }
        guard supported.contains(where: { $0.intValue == required }) else {
            throw NSError(domain: "PaxclipUpdate", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "The update does not support this Mac's processor (\(architecture.machOName)). The installed Paxclip app has not been changed. Download the matching Mac package from Version History."
            ])
        }
    }

    private func verifyReleaseSignature(of appURL: URL) throws {
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"83NN3HS237\" and identifier \"app.paxclip.mac\""
        try run(
            "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "--test-requirement", "=" + requirement, appURL.path]
        )
    }

    private func findPaxclipApp(in folder: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return nil
        }
        for case let url as URL in enumerator where url.lastPathComponent == "Paxclip.app" {
            return url
        }
        return nil
    }

    private func run(_ executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "PaxclipUpdate", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(executable) failed with exit code \(process.terminationStatus)."])
        }
    }

    private func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    private func normalizedVersion(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("mac-v") {
            return String(trimmed.dropFirst("mac-v".count))
        }
        return trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
    }

    private func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let left = versionParts(candidate)
        let right = versionParts(current)
        for index in 0..<max(left.count, right.count) {
            let candidatePart = index < left.count ? left[index] : 0
            let currentPart = index < right.count ? right[index] : 0
            if candidatePart != currentPart {
                return candidatePart > currentPart
            }
        }
        return false
    }

    private func versionParts(_ version: String) -> [Int] {
        version
            .split { !$0.isNumber }
            .map { Int($0) ?? 0 }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
