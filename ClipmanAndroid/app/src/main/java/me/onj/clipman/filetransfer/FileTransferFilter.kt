package me.onj.clipman.filetransfer

/**
 * How a selection is handled: "auto_cache" moves the bytes now, "on_demand" announces metadata and
 * waits for the receiver to ask (ADR-0004).
 */
object FileTransferModes {
    const val OFF = "off"
    const val SMALL = "small"
    const val TYPES = "types"

    fun normalize(mode: String?): String = when (mode?.trim()?.lowercase()) {
        OFF -> OFF
        TYPES -> TYPES
        else -> SMALL
    }
}

/** Broad file kinds the "types" policy can cache automatically. */
object FileTransferKinds {
    const val DOCUMENT = "document"
    const val IMAGE = "image"
    const val AUDIO = "audio"
    const val VIDEO = "video"
    const val ARCHIVE = "archive"
    const val CODE = "code"
    const val OTHER = "other"

    private val byExtension: Map<String, String> = buildMap {
        listOf(
            ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt", ".md", ".rtf",
            ".odt", ".ods", ".odp", ".csv", ".epub", ".pages", ".numbers", ".keynote"
        ).forEach { put(it, DOCUMENT) }
        listOf(".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".heic", ".svg")
            .forEach { put(it, IMAGE) }
        listOf(".mp3", ".wav", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wma").forEach { put(it, AUDIO) }
        listOf(".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".wmv").forEach { put(it, VIDEO) }
        listOf(".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".tgz", ".iso").forEach { put(it, ARCHIVE) }
        listOf(
            ".json", ".xml", ".yaml", ".yml", ".cs", ".js", ".ts", ".kt", ".py", ".go", ".swift",
            ".java", ".c", ".h", ".cpp", ".sh", ".ps1", ".html", ".css", ".sql", ".ini", ".toml"
        ).forEach { put(it, CODE) }
    }

    fun of(extension: String?): String = byExtension[extension?.lowercase() ?: ""] ?: OTHER
}

/** A conservative extension-to-MIME table; unknown types are declared as octets, never guessed. */
object FileTransferMime {
    const val FALLBACK = "application/octet-stream"

    private val table: Map<String, String> = mapOf(
        ".pdf" to "application/pdf", ".txt" to "text/plain", ".md" to "text/markdown",
        ".csv" to "text/csv", ".json" to "application/json", ".xml" to "application/xml",
        ".html" to "text/html", ".png" to "image/png", ".jpg" to "image/jpeg", ".jpeg" to "image/jpeg",
        ".gif" to "image/gif", ".bmp" to "image/bmp", ".webp" to "image/webp", ".svg" to "image/svg+xml",
        ".mp3" to "audio/mpeg", ".wav" to "audio/wav", ".m4a" to "audio/mp4", ".mp4" to "video/mp4",
        ".mov" to "video/quicktime", ".mkv" to "video/x-matroska", ".webm" to "video/webm",
        ".zip" to "application/zip", ".7z" to "application/x-7z-compressed", ".tar" to "application/x-tar",
        ".gz" to "application/gzip", ".doc" to "application/msword",
        ".docx" to "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        ".xls" to "application/vnd.ms-excel",
        ".xlsx" to "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ".ppt" to "application/vnd.ms-powerpoint",
        ".pptx" to "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    )

    fun typeOf(extension: String?): String = table[extension?.lowercase() ?: ""] ?: FALLBACK
}

/** The user-editable part of the filter, persisted in the app settings. */
data class FileTransferFilterRules(
    val autoCacheMode: String = FileTransferModes.SMALL,
    val autoCacheMaxBytes: Long = DEFAULT_AUTO_CACHE_MAX_BYTES,
    val skipHidden: Boolean = true,
    val skipSystem: Boolean = true,
    val blockedExtensions: List<String> = DEFAULT_BLOCKED_EXTENSIONS,
    val excludedDirectories: List<String> = emptyList(),
    val excludedApplications: List<String> = emptyList(),
    val autoCacheKinds: List<String> = listOf(
        FileTransferKinds.DOCUMENT, FileTransferKinds.IMAGE, FileTransferKinds.AUDIO
    )
) {
    fun isBlockedExtension(extension: String): Boolean =
        blockedExtensions.any { it.equals(extension, ignoreCase = true) }

    fun isExcludedApplication(application: String?): Boolean {
        if (application.isNullOrBlank()) return false
        var name = application.trim().substringAfterLast('/').substringAfterLast('\\')
        if (name.endsWith(".exe", ignoreCase = true)) name = name.dropLast(4)
        return excludedApplications.any { entry ->
            var candidate = entry.trim()
            if (candidate.endsWith(".exe", ignoreCase = true)) candidate = candidate.dropLast(4)
            candidate.isNotEmpty() && candidate.equals(name, ignoreCase = true)
        }
    }

    fun isInExcludedDirectory(path: String?): Boolean {
        if (path.isNullOrBlank()) return false
        val normalised = path.replace('\\', '/')
        return excludedDirectories.any { entry ->
            val prefix = entry.trim().replace('\\', '/').trimEnd('/')
            prefix.isNotEmpty() && (normalised == prefix || normalised.startsWith("$prefix/"))
        }
    }

    fun isAutoCacheKind(kind: String): Boolean = autoCacheKinds.any { it.equals(kind, ignoreCase = true) }

    companion object {
        const val DEFAULT_AUTO_CACHE_MAX_BYTES = 20L * 1024L * 1024L
        val DEFAULT_BLOCKED_EXTENSIONS = listOf(
            ".key", ".pem", ".p12", ".pfx", ".kdbx", ".env", ".ppk", ".ovpn", ".tmp"
        )
        val DEFAULT = FileTransferFilterRules()
    }
}

/** One artefact the policy has to classify before anything leaves the device. */
data class FileTransferFilterRequest(
    val path: String,
    val sourceApplication: String = "",
    val isDirectory: Boolean = false,
    val isReparsePoint: Boolean = false,
    val isDevice: Boolean = false,
    val isHidden: Boolean = false,
    val isSystem: Boolean = false,
    val size: Long = 0L
) {
    val name: String get() = path.trimEnd('/', '\\').substringAfterLast('/').substringAfterLast('\\')
    val extension: String get() = FileTransferFilter.extensionOf(name)
}

/** The verdict for one artefact. */
data class FileTransferPolicyDecision(
    val skipped: Boolean,
    val mode: String,
    val reason: String
)

/**
 * The pre-transfer filter and size policy. The order is part of the frozen contract: a folder or a
 * link is refused before its attributes are read, and a hidden, excluded or secret file is refused
 * before its size could make it eligible (docs/file-transfer/12-file-transfer-3-contract-freeze.md).
 */
object FileTransferFilter {
    const val REASON_FOLDER = "skip_folder"
    const val REASON_REPARSE = "skip_reparse"
    const val REASON_SPECIAL = "skip_special"
    const val REASON_HIDDEN = "skip_hidden"
    const val REASON_SYSTEM = "skip_system"
    const val REASON_EXCLUDED_DIRECTORY = "skip_excluded_directory"
    const val REASON_EXTENSION = "skip_extension"
    const val REASON_SOURCE_APPLICATION = "skip_source_app"
    const val REASON_AUTO_CACHE_SMALL = "auto_cache_small"
    const val REASON_AUTO_CACHE_TYPE = "auto_cache_type"
    const val REASON_ON_DEMAND_LARGE = "on_demand_large"
    const val REASON_AUTO_CACHE_OFF = "on_demand_policy_off"
    const val REASON_ON_DEMAND_TYPE = "on_demand_type"

    /** Lower-case extension including the dot, or an empty string when there is none. */
    fun extensionOf(name: String?): String {
        if (name.isNullOrEmpty()) return ""
        val trimmed = name.trimEnd(' ', '.')
        val dot = trimmed.lastIndexOf('.')
        if (dot < 0 || dot == trimmed.length - 1) return ""
        return trimmed.substring(dot).lowercase()
    }

    fun evaluate(request: FileTransferFilterRequest, rules: FileTransferFilterRules = FileTransferFilterRules.DEFAULT): FileTransferPolicyDecision {
        // 1. A folder, a link or a special file never travels through the automatic clip.
        if (request.isDirectory) return skip(REASON_FOLDER)
        if (request.isReparsePoint) return skip(REASON_REPARSE)
        if (request.isDevice) return skip(REASON_SPECIAL)

        // 2. Hidden and system artefacts are skipped by default.
        if (rules.skipHidden && request.isHidden) return skip(REASON_HIDDEN)
        if (rules.skipSystem && request.isSystem) return skip(REASON_SYSTEM)

        // 3. A folder the user excluded, or a file inside one of them.
        if (rules.isInExcludedDirectory(request.path)) return skip(REASON_EXCLUDED_DIRECTORY)

        // 4. Apps the user asked Paxclip to ignore keep their copies on this device.
        if (rules.isExcludedApplication(request.sourceApplication)) return skip(REASON_SOURCE_APPLICATION)

        // 5. Known secret and key material never leaves the device automatically.
        if (rules.isBlockedExtension(request.extension)) return skip(REASON_EXTENSION)

        // 6. Size and type decide whether the bytes move now or wait for a request.
        val mode = FileTransferModes.normalize(rules.autoCacheMode)
        if (mode == FileTransferModes.OFF) {
            return allow(FileTransferClipMeta.MODE_ON_DEMAND, REASON_AUTO_CACHE_OFF)
        }
        val size = if (request.size < 0) 0L else request.size
        if (rules.autoCacheMaxBytes > 0 && size > rules.autoCacheMaxBytes) {
            return allow(FileTransferClipMeta.MODE_ON_DEMAND, REASON_ON_DEMAND_LARGE)
        }
        if (mode == FileTransferModes.TYPES) {
            val kind = FileTransferKinds.of(request.extension)
            return if (rules.isAutoCacheKind(kind)) {
                allow(FileTransferClipMeta.MODE_AUTO_CACHE, REASON_AUTO_CACHE_TYPE)
            } else {
                allow(FileTransferClipMeta.MODE_ON_DEMAND, REASON_ON_DEMAND_TYPE)
            }
        }
        return allow(FileTransferClipMeta.MODE_AUTO_CACHE, REASON_AUTO_CACHE_SMALL)
    }

    /**
     * Classifies a whole selection. One oversized file makes the batch wait for requests, because the
     * batch limit is the same number as the single-file limit.
     */
    fun modeForSelection(
        requests: List<FileTransferFilterRequest>,
        rules: FileTransferFilterRules = FileTransferFilterRules.DEFAULT
    ): String {
        val mode = FileTransferModes.normalize(rules.autoCacheMode)
        if (mode == FileTransferModes.OFF) return FileTransferClipMeta.MODE_ON_DEMAND
        var total = 0L
        var anyOnDemand = false
        for (request in requests) {
            total += maxOf(0L, request.size)
            val decision = evaluate(request, rules)
            if (decision.skipped) continue
            if (decision.mode == FileTransferClipMeta.MODE_ON_DEMAND) anyOnDemand = true
        }
        if (anyOnDemand) return FileTransferClipMeta.MODE_ON_DEMAND
        if (rules.autoCacheMaxBytes > 0 && total > rules.autoCacheMaxBytes) {
            return FileTransferClipMeta.MODE_ON_DEMAND
        }
        return FileTransferClipMeta.MODE_AUTO_CACHE
    }

    private fun skip(reason: String) = FileTransferPolicyDecision(true, "", reason)

    private fun allow(mode: String, reason: String) = FileTransferPolicyDecision(false, mode, reason)
}