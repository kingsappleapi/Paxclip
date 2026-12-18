import Foundation

/// Single place where "is this name safe to create on every platform?" is
/// decided. The same rules run on sender and receiver, so a modified manifest
/// cannot escape the destination folder. Ported from
/// `src/FileTransferPathPolicy.cs`; reason strings are cross-client contract.
public enum FileTransferPathPolicy {
    public static let reasonBlank = "blank_name"
    public static let reasonSeparator = "wrong_separator"
    public static let reasonAbsolute = "absolute_path"
    public static let reasonTraversal = "path_traversal"
    public static let reasonEmptySegment = "empty_segment"
    public static let reasonTooDeep = "too_deep"
    public static let reasonTooLong = "too_long"
    public static let reasonSegmentTooLong = "segment_too_long"
    public static let reasonReserved = "reserved_name"
    public static let reasonDots = "dot_name"
    public static let reasonTrailingDot = "trailing_dot_or_space"
    public static let reasonIllegalCharacter = "illegal_character"
    public static let reasonStream = "alternate_data_stream"

    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        "CONIN$", "CONOUT$"
    ]

    /// Validates one forward-slash relative path. Returns the stable reason on
    /// refusal, or nil when the path is acceptable.
    public static func validateRelativePath(_ path: String, limits: FileTransferLimits = FileTransferLimits()) -> String? {
        if path.isEmpty { return reasonBlank }
        if path.count > limits.maximumPathLength { return reasonTooLong }
        if path.contains("\\") { return reasonSeparator }
        if path.hasPrefix("/") { return reasonAbsolute }
        if path.contains(":") { return reasonStream }

        let segments = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if segments.count > limits.maximumPathDepth { return reasonTooDeep }
        for segment in segments {
            if let reason = validateSegment(segment, limits: limits) { return reason }
        }
        return nil
    }

    public static func validateRootName(_ name: String, limits: FileTransferLimits = FileTransferLimits()) -> String? {
        if name.isEmpty { return reasonBlank }
        if name.contains("/") || name.contains("\\") { return reasonSeparator }
        return validateSegment(name, limits: limits)
    }

    /// v2 offer `root_name` check. The frozen vector `offer-cases.json` expects
    /// `path_traversal` for a name such as `../etc` while still expecting
    /// `wrong_separator` for `资料/子`; `validateRootName` alone returns
    /// `wrong_separator` for both because it rejects separators first. Run the relative-path
    /// check first so dot-dot segments keep their dedicated reason, then fall back to the
    /// single-segment root rule. The vocabulary is unchanged; see the delivery report for
    /// the discrepancy against `docs/file-transfer/06-direct-send-adr.md` §3.3.
    public static func validateOfferRootName(
        _ name: String,
        limits: FileTransferLimits = FileTransferLimits()
    ) -> String? {
        if let reason = validateRelativePath(name, limits: limits), reason != reasonBlank {
            return reason
        }
        return validateRootName(name, limits: limits)
    }

    private static func validateSegment(_ segment: String, limits: FileTransferLimits) -> String? {
        if segment.isEmpty { return reasonEmptySegment }
        if segment == "." || segment == ".." { return reasonTraversal }
        if segment.utf8.count > limits.maximumSegmentBytes { return reasonSegmentTooLong }

        if let last = segment.last, last == "." || last == " " {
            return reasonTrailingDot
        }
        for scalar in segment.unicodeScalars {
            let value = scalar.value
            if value < 0x20 || value == 0x7f { return reasonIllegalCharacter }
            if value == 0x3C || value == 0x3E || value == 0x22 || value == 0x7C ||
               value == 0x3F || value == 0x2A || value == 0x5C || value == 0x2F {
                return reasonIllegalCharacter
            }
        }

        var stem = segment
        if let dot = stem.firstIndex(of: ".") { stem = String(stem[..<dot]) }
        stem = stem.replacingOccurrences(of: " +$", with: "", options: .regularExpression)
        if reservedNames.contains(stem.uppercased()) { return reasonReserved }
        if segment.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty { return reasonDots }
        return nil
    }

    /// Joins a validated relative path to a destination root and proves the
    /// result stays inside it. Second line of defence behind manifest validation.
    public static func combine(root: String, relativePath: String) throws -> String {
        guard !root.isEmpty else { throw FileTransferProtocolError("missing_root") }
        if let reason = validateRelativePath(relativePath) {
            throw FileTransferProtocolError(reason)
        }

        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        var rootPath = rootURL.path
        if !rootPath.hasSuffix("/") { rootPath += "/" }

        let candidate = URL(fileURLWithPath: rootPath + relativePath).standardizedFileURL.path
        guard candidate.lowercased().hasPrefix(rootPath.lowercased()) else {
            throw FileTransferProtocolError(reasonTraversal)
        }
        return candidate
    }

    /// Refuses to walk through a symlink below the destination root, so a
    /// pre-existing link cannot redirect a write outside the cache folder.
    public static func guardExistingPath(destinationRoot: String, fullPath: String) -> String? {
        let rootURL = URL(fileURLWithPath: destinationRoot).standardizedFileURL
        var rootPath = rootURL.path
        if !rootPath.hasSuffix("/") { rootPath += "/" }

        var directory = (fullPath as NSString).deletingLastPathComponent
        while !directory.isEmpty,
              directory.utf8.count >= rootPath.utf8.count,
              directory.lowercased().hasPrefix(rootPath.lowercased()) {
            if isSymbolicLink(directory) { return "reparse_point_in_path" }
            if String(directory.dropLast()).lowercased() == String(rootPath.dropLast()).lowercased() { break }
            directory = (directory as NSString).deletingLastPathComponent
        }
        if FileManager.default.fileExists(atPath: fullPath), isSymbolicLink(fullPath) {
            return "reparse_point_target"
        }
        return nil
    }

    public static func isSymbolicLink(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
        return values?.isSymbolicLink ?? false
    }
}
