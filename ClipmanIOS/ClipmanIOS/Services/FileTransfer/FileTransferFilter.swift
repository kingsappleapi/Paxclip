import Foundation

/// How a selection is handled: `auto_cache` moves the bytes now, `on_demand` announces metadata
/// and waits for the receiver to ask (ADR-0004).
public enum FileTransferModes {
    public static let off = "off"
    public static let small = "small"
    public static let types = "types"

    public static func normalize(_ mode: String?) -> String {
        switch (mode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case off: return off
        case types: return types
        default: return small
        }
    }
}

/// Broad file kinds the "types" policy can cache automatically.
public enum FileTransferKinds {
    public static let document = "document"
    public static let image = "image"
    public static let audio = "audio"
    public static let video = "video"
    public static let archive = "archive"
    public static let code = "code"
    public static let other = "other"

    private static let byExtension: [String: String] = {
        var table: [String: String] = [:]
        for ext in [".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".md", ".rtf",
                    ".odt", ".ods", ".odp", ".csv", ".epub", ".pages", ".numbers", ".keynote"] {
            table[ext] = document
        }
        for ext in [".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".heic", ".svg"] {
            table[ext] = image
        }
        for ext in [".mp3", ".wav", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wma"] {
            table[ext] = audio
        }
        for ext in [".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".wmv"] {
            table[ext] = video
        }
        for ext in [".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".tgz", ".iso"] {
            table[ext] = archive
        }
        for ext in [".json", ".xml", ".yaml", ".yml", ".cs", ".js", ".ts", ".kt", ".py", ".go", ".swift",
                    ".java", ".c", ".h", ".cpp", ".sh", ".ps1", ".html", ".css", ".sql", ".ini", ".toml"] {
            table[ext] = code
        }
        return table
    }()

    public static func of(_ ext: String?) -> String {
        byExtension[(ext ?? "").lowercased()] ?? other
    }
}

/// A conservative extension-to-MIME table; unknown types are declared as octets, never guessed.
public enum FileTransferMime {
    public static let fallback = "application/octet-stream"

    private static let table: [String: String] = [
        ".pdf": "application/pdf", ".txt": "text/plain", ".md": "text/markdown",
        ".csv": "text/csv", ".json": "application/json", ".xml": "application/xml",
        ".html": "text/html", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
        ".gif": "image/gif", ".bmp": "image/bmp", ".webp": "image/webp", ".svg": "image/svg+xml",
        ".mp3": "audio/mpeg", ".wav": "audio/wav", ".m4a": "audio/mp4", ".mp4": "video/mp4",
        ".mov": "video/quicktime", ".mkv": "video/x-matroska", ".webm": "video/webm",
        ".zip": "application/zip", ".7z": "application/x-7z-compressed", ".tar": "application/x-tar",
        ".gz": "application/gzip", ".doc": "application/msword",
        ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".xls": "application/vnd.ms-excel",
        ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ".ppt": "application/vnd.ms-powerpoint",
        ".pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    ]

    public static func typeOf(_ ext: String?) -> String {
        table[(ext ?? "").lowercased()] ?? fallback
    }
}

/// The user-editable part of the filter, persisted in the app settings.
public struct FileTransferFilterRules: Sendable, Equatable {
    public static let defaultAutoCacheMaxBytes: Int64 = 20 * 1024 * 1024
    public static let defaultBlockedExtensions: [String] = [
        ".key", ".pem", ".p12", ".pfx", ".kdbx", ".env", ".ppk", ".ovpn", ".tmp"
    ]

    public var autoCacheMode: String
    public var autoCacheMaxBytes: Int64
    public var skipHidden: Bool
    public var skipSystem: Bool
    public var blockedExtensions: [String]
    public var excludedDirectories: [String]
    public var excludedApplications: [String]
    public var autoCacheKinds: [String]

    public init(
        autoCacheMode: String = FileTransferModes.small,
        autoCacheMaxBytes: Int64 = FileTransferFilterRules.defaultAutoCacheMaxBytes,
        skipHidden: Bool = true,
        skipSystem: Bool = true,
        blockedExtensions: [String] = FileTransferFilterRules.defaultBlockedExtensions,
        excludedDirectories: [String] = [],
        excludedApplications: [String] = [],
        autoCacheKinds: [String] = [
            FileTransferKinds.document, FileTransferKinds.image, FileTransferKinds.audio
        ]
    ) {
        self.autoCacheMode = autoCacheMode
        self.autoCacheMaxBytes = autoCacheMaxBytes
        self.skipHidden = skipHidden
        self.skipSystem = skipSystem
        self.blockedExtensions = blockedExtensions
        self.excludedDirectories = excludedDirectories
        self.excludedApplications = excludedApplications
        self.autoCacheKinds = autoCacheKinds
    }

    public static let `default` = FileTransferFilterRules()

    public func isBlockedExtension(_ ext: String) -> Bool {
        blockedExtensions.contains { $0.caseInsensitiveCompare(ext) == .orderedSame }
    }

    public func isExcludedApplication(_ application: String?) -> Bool {
        guard let application, !application.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        var name = application.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = name.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            name = String(name[name.index(after: slash)...])
        }
        if name.lowercased().hasSuffix(".exe") { name = String(name.dropLast(4)) }
        return excludedApplications.contains { entry in
            var candidate = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.lowercased().hasSuffix(".exe") { candidate = String(candidate.dropLast(4)) }
            return !candidate.isEmpty && candidate.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    public func isInExcludedDirectory(_ path: String?) -> Bool {
        guard let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let normalised = path.replacingOccurrences(of: "\\", with: "/")
        return excludedDirectories.contains { entry in
            var prefix = entry.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\\", with: "/")
            while prefix.hasSuffix("/") { prefix.removeLast() }
            return !prefix.isEmpty && (normalised == prefix || normalised.hasPrefix(prefix + "/"))
        }
    }

    public func isAutoCacheKind(_ kind: String) -> Bool {
        autoCacheKinds.contains { $0.caseInsensitiveCompare(kind) == .orderedSame }
    }
}

/// One artefact the policy has to classify before anything leaves the device.
public struct FileTransferFilterRequest: Sendable, Equatable {
    public var path: String
    public var sourceApplication: String
    public var isDirectory: Bool
    public var isReparsePoint: Bool
    public var isDevice: Bool
    public var isHidden: Bool
    public var isSystem: Bool
    public var size: Int64

    public init(
        path: String,
        sourceApplication: String = "",
        isDirectory: Bool = false,
        isReparsePoint: Bool = false,
        isDevice: Bool = false,
        isHidden: Bool = false,
        isSystem: Bool = false,
        size: Int64 = 0
    ) {
        self.path = path
        self.sourceApplication = sourceApplication
        self.isDirectory = isDirectory
        self.isReparsePoint = isReparsePoint
        self.isDevice = isDevice
        self.isHidden = isHidden
        self.isSystem = isSystem
        self.size = size
    }

    public var name: String {
        var value = path
        while value.hasSuffix("/") || value.hasSuffix("\\") { value.removeLast() }
        if let slash = value.lastIndex(where: { $0 == "/" || $0 == "\\" }) {
            value = String(value[value.index(after: slash)...])
        }
        return value
    }

    public var fileExtension: String { FileTransferFilter.extensionOf(name) }
}

/// The verdict for one artefact.
public struct FileTransferPolicyDecision: Sendable, Equatable {
    public var skipped: Bool
    public var mode: String
    public var reason: String

    public init(skipped: Bool, mode: String, reason: String) {
        self.skipped = skipped
        self.mode = mode
        self.reason = reason
    }
}

/// The pre-transfer filter and size policy. The order is part of the frozen contract: a folder or a
/// link is refused before its attributes are read, and a hidden, excluded or secret file is refused
/// before its size could make it eligible (`docs/file-transfer/12-file-transfer-3-contract-freeze.md`).
public enum FileTransferFilter {
    public static let reasonFolder = "skip_folder"
    public static let reasonReparse = "skip_reparse"
    public static let reasonSpecial = "skip_special"
    public static let reasonHidden = "skip_hidden"
    public static let reasonSystem = "skip_system"
    public static let reasonExcludedDirectory = "skip_excluded_directory"
    public static let reasonExtension = "skip_extension"
    public static let reasonSourceApplication = "skip_source_app"
    public static let reasonAutoCacheSmall = "auto_cache_small"
    public static let reasonAutoCacheType = "auto_cache_type"
    public static let reasonOnDemandLarge = "on_demand_large"
    public static let reasonAutoCacheOff = "on_demand_policy_off"
    public static let reasonOnDemandType = "on_demand_type"

    /// Lower-case extension including the dot, or an empty string when there is none.
    public static func extensionOf(_ name: String?) -> String {
        guard var trimmed = name, !trimmed.isEmpty else { return "" }
        while trimmed.hasSuffix(" ") || trimmed.hasSuffix(".") { trimmed.removeLast() }
        guard let dot = trimmed.lastIndex(of: ".") else { return "" }
        if trimmed.index(after: dot) == trimmed.endIndex { return "" }
        return String(trimmed[dot...]).lowercased()
    }

    public static func evaluate(
        request: FileTransferFilterRequest,
        rules: FileTransferFilterRules = .default
    ) -> FileTransferPolicyDecision {
        // 1. A folder, a link or a special file never travels through the automatic clip.
        if request.isDirectory { return skip(reasonFolder) }
        if request.isReparsePoint { return skip(reasonReparse) }
        if request.isDevice { return skip(reasonSpecial) }

        // 2. Hidden and system artefacts are skipped by default.
        if rules.skipHidden && request.isHidden { return skip(reasonHidden) }
        if rules.skipSystem && request.isSystem { return skip(reasonSystem) }

        // 3. A folder the user excluded, or a file inside one of them.
        if rules.isInExcludedDirectory(request.path) { return skip(reasonExcludedDirectory) }

        // 4. Apps the user asked Paxclip to ignore keep their copies on this device.
        if rules.isExcludedApplication(request.sourceApplication) { return skip(reasonSourceApplication) }

        // 5. Known secret and key material never leaves the device automatically.
        if rules.isBlockedExtension(request.fileExtension) { return skip(reasonExtension) }

        // 6. Size and type decide whether the bytes move now or wait for a request.
        let mode = FileTransferModes.normalize(rules.autoCacheMode)
        if mode == FileTransferModes.off {
            return allow(FileTransferClipMeta.modeOnDemand, reasonAutoCacheOff)
        }
        let size = max(0, request.size)
        if rules.autoCacheMaxBytes > 0 && size > rules.autoCacheMaxBytes {
            return allow(FileTransferClipMeta.modeOnDemand, reasonOnDemandLarge)
        }
        if mode == FileTransferModes.types {
            let kind = FileTransferKinds.of(request.fileExtension)
            return rules.isAutoCacheKind(kind)
                ? allow(FileTransferClipMeta.modeAutoCache, reasonAutoCacheType)
                : allow(FileTransferClipMeta.modeOnDemand, reasonOnDemandType)
        }
        return allow(FileTransferClipMeta.modeAutoCache, reasonAutoCacheSmall)
    }

    /// Classifies a whole selection. One oversized file makes the batch wait for requests, because
    /// the batch limit is the same number as the single-file limit.
    public static func modeForSelection(
        requests: [FileTransferFilterRequest],
        rules: FileTransferFilterRules = .default
    ) -> String {
        let mode = FileTransferModes.normalize(rules.autoCacheMode)
        if mode == FileTransferModes.off { return FileTransferClipMeta.modeOnDemand }
        var total: Int64 = 0
        var anyOnDemand = false
        for request in requests {
            total += max(0, request.size)
            let decision = evaluate(request: request, rules: rules)
            if decision.skipped { continue }
            if decision.mode == FileTransferClipMeta.modeOnDemand { anyOnDemand = true }
        }
        if anyOnDemand { return FileTransferClipMeta.modeOnDemand }
        if rules.autoCacheMaxBytes > 0 && total > rules.autoCacheMaxBytes {
            return FileTransferClipMeta.modeOnDemand
        }
        return FileTransferClipMeta.modeAutoCache
    }

    private static func skip(_ reason: String) -> FileTransferPolicyDecision {
        FileTransferPolicyDecision(skipped: true, mode: "", reason: reason)
    }

    private static func allow(_ mode: String, _ reason: String) -> FileTransferPolicyDecision {
        FileTransferPolicyDecision(skipped: false, mode: mode, reason: reason)
    }
}
