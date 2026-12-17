package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

/**
 * Cross-platform path safety policy matching src/FileTransferPathPolicy.cs so a modified manifest
 * cannot write outside the destination cache folder or use names reserved on Windows.
 */
object FileTransferPathPolicy {
    private val RESERVED_NAMES = setOf(
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        "CONIN$", "CONOUT$"
    )

    private const val ILLEGAL_CHARS = "<>:\"|?*\\/"

    fun validateRelativePath(
        path: String,
        limits: FileTransferLimits = FileTransferLimits.DEFAULT
    ): FileTransferRefusal? {
        if (path.isBlank()) {
            return FileTransferRefusal("blank_name", Localization.t("A file name in the list is empty."))
        }
        if (path.length > limits.maximumPathLength) {
            return FileTransferRefusal("too_long", Localization.t("A relative path in the list is too long."))
        }
        if (path.indexOf('\\') >= 0) {
            return FileTransferRefusal("wrong_separator", Localization.t("A relative path used a backslash separator."))
        }
        if (path[0] == '/') {
            return FileTransferRefusal("absolute_path", Localization.t("A relative path cannot start with a slash."))
        }
        if (path.indexOf(':') >= 0) {
            return FileTransferRefusal("alternate_data_stream", Localization.t("A relative path contains a colon."))
        }

        val segments = path.split('/')
        if (segments.size > limits.maximumPathDepth) {
            return FileTransferRefusal("too_deep", Localization.t("A relative path is nested too deeply."))
        }
        for (segment in segments) {
            validateSegment(segment, limits)?.let { return it }
        }
        return null
    }

    fun validateRootName(
        name: String,
        limits: FileTransferLimits = FileTransferLimits.DEFAULT
    ): FileTransferRefusal? {
        if (name.isBlank()) {
            return FileTransferRefusal("blank_name", Localization.t("The top-level name is empty."))
        }
        if (name.indexOf('/') >= 0 || name.indexOf('\\') >= 0) {
            return FileTransferRefusal("wrong_separator", Localization.t("The top-level name contains a path separator."))
        }
        return validateSegment(name, limits)
    }

    private fun validateSegment(segment: String, limits: FileTransferLimits): FileTransferRefusal? {
        if (segment.isEmpty()) {
            return FileTransferRefusal("empty_segment", Localization.t("A relative path contains an empty segment."))
        }
        if (segment == "." || segment == "..") {
            return FileTransferRefusal("path_traversal", Localization.t("A relative path contains a traversal segment."))
        }
        if (segment.toByteArray(Charsets.UTF_8).size > limits.maximumSegmentBytes) {
            return FileTransferRefusal("segment_too_long", Localization.t("A path segment exceeds 255 UTF-8 bytes."))
        }
        val last = segment[segment.length - 1]
        if (last == '.' || last == ' ') {
            return FileTransferRefusal("trailing_dot_or_space", Localization.t("A file name ends with a dot or space."))
        }
        for (character in segment) {
            if (character.code < 0x20 || character.code == 0x7F || ILLEGAL_CHARS.indexOf(character) >= 0) {
                return FileTransferRefusal("illegal_character", Localization.t("A file name contains an illegal character."))
            }
        }
        val dot = segment.indexOf('.')
        val stem = (if (dot >= 0) segment.substring(0, dot) else segment).trimEnd(' ').uppercase()
        if (stem in RESERVED_NAMES) {
            return FileTransferRefusal("reserved_name", Localization.t("A file name in the list is reserved by the operating system."))
        }
        if (segment.trim('.').isEmpty()) {
            return FileTransferRefusal("dot_name", Localization.t("A file name consists only of dots."))
        }
        return null
    }
}

data class FileTransferManifestEntry(
    val entryId: String,
    val relativePath: String,
    val type: String,
    val size: Long = 0L,
    val sha256: String = "",
    val modifiedTime: Long = 0L
) {
    val isDirectory: Boolean get() = type == FileTransferProtocol.EntryDirectory

    fun toMap(): Map<String, Any?> {
        val map = linkedMapOf<String, Any?>(
            "entry_id" to entryId,
            "relative_path" to relativePath,
            "type" to type
        )
        if (!isDirectory) {
            map["size"] = size
            map["sha256"] = sha256
            if (modifiedTime > 0L) map["modified_time"] = modifiedTime
        }
        return map
    }

    companion object {
        fun fromMap(source: Map<String, Any?>): FileTransferManifestEntry {
            val entryId = FileTransferJson.getString(source, "entry_id")
            val relativePath = FileTransferJson.getString(source, "relative_path")
            val type = FileTransferJson.getString(source, "type")
            return when (type) {
                FileTransferProtocol.EntryFile -> FileTransferManifestEntry(
                    entryId = entryId,
                    relativePath = relativePath,
                    type = type,
                    size = FileTransferJson.getLong(source, "size", -1L),
                    sha256 = FileTransferJson.getString(source, "sha256"),
                    modifiedTime = FileTransferJson.getLong(source, "modified_time", 0L)
                )
                FileTransferProtocol.EntryDirectory -> FileTransferManifestEntry(
                    entryId = entryId,
                    relativePath = relativePath,
                    type = type,
                    size = FileTransferJson.getLong(source, "size", 0L),
                    sha256 = "",
                    modifiedTime = 0L
                )
                else -> throw FileTransferJson.Invalid("unknown_entry_type")
            }
        }
    }
}

/**
 * Push-transfer manifest (file-transfer/1, frame 3). Validates paths, counters, limits, and
 * canonical manifest_digest before any chunk data is accepted, and bridges v1 file pushes into
 * [FileTransferClipMeta] for the inbox UI.
 */
class FileTransferManifest(
    var protocol: String = FileTransferProtocol.ProtocolIdV1,
    var transferId: String = "",
    var sourceDeviceId: String = "",
    var sourceDeviceName: String = "",
    var operation: String = FileTransferProtocol.OperationCopy,
    var rootName: String = "",
    var layout: String = FileTransferProtocol.LayoutFlat,
    var payload: String = FileTransferProtocol.PayloadFiles,
    var totalFiles: Int = 0,
    var totalDirectories: Int = 0,
    var totalBytes: Long = 0L,
    var chunkSize: Int = FileTransferProtocol.DefaultChunkSize,
    var createdUnixMs: Long = 0L,
    var expiresUnixMs: Long = 0L,
    val entries: MutableList<FileTransferManifestEntry> = ArrayList()
) {
    fun computeDigest(): String {
        val builder = StringBuilder()
        entries.forEachIndexed { index, entry ->
            if (index > 0) builder.append('\n')
            builder.append(index).append('\u001f')
            builder.append(entry.relativePath).append('\u001f')
            builder.append(entry.type).append('\u001f')
            builder.append(if (entry.isDirectory) "0" else entry.size.toString()).append('\u001f')
            builder.append(if (entry.isDirectory) "" else entry.sha256)
        }
        return FileTransferProtocol.sha256Hex(builder.toString().toByteArray(Charsets.UTF_8))
    }

    fun chunkCount(entry: FileTransferManifestEntry): Int {
        if (entry.isDirectory) return 0
        if (entry.size <= 0L) return 1
        val size = if (chunkSize <= 0) FileTransferProtocol.DefaultChunkSize.toLong() else chunkSize.toLong()
        return ((entry.size + size - 1L) / size).toInt()
    }

    fun chunkLength(entry: FileTransferManifestEntry, chunkIndex: Int): Int {
        if (entry.isDirectory || chunkIndex < 0) return 0
        val size = if (chunkSize <= 0) FileTransferProtocol.DefaultChunkSize.toLong() else chunkSize.toLong()
        val start = chunkIndex.toLong() * size
        val remaining = entry.size - start
        if (remaining <= 0L) return 0
        return minOf(size, remaining).toInt()
    }

    fun validate(
        limits: FileTransferLimits = FileTransferLimits.DEFAULT,
        nowUnixMs: Long = FileTransferProtocol.nowUnixMs()
    ): FileTransferRefusal? {
        if (protocol != FileTransferProtocol.ProtocolIdV1) {
            return FileTransferRefusal("unsupported_protocol", Localization.t("The manifest used an unsupported protocol version."))
        }
        if (!FileTransferProtocol.isClipId(transferId)) {
            return FileTransferRefusal("transfer_id_invalid", Localization.t("The transfer identifier is not in the expected form."))
        }
        if (operation != FileTransferProtocol.OperationCopy) {
            return FileTransferRefusal(
                "operation_not_supported",
                Localization.t("Only copying is supported between devices. Cut stays on this computer.")
            )
        }
        if (layout != FileTransferProtocol.LayoutFlat && layout != FileTransferProtocol.LayoutSingleRoot) {
            return FileTransferRefusal(
                "layout_not_supported",
                Localization.t("The sending device used a folder layout this version does not understand.")
            )
        }
        if (payload != FileTransferProtocol.PayloadFiles && payload != FileTransferProtocol.PayloadText) {
            return FileTransferRefusal(
                "unknown_payload_kind",
                Localization.t("The sending device used a payload kind this version does not understand.")
            )
        }
        if (chunkSize < FileTransferProtocol.MinimumChunkSize || chunkSize > FileTransferProtocol.MaximumChunkSize) {
            return FileTransferRefusal(
                "chunk_size_out_of_range",
                Localization.t("The sending device proposed an unsupported chunk size.")
            )
        }
        if (totalFiles < 0 || totalDirectories < 0 || totalBytes < 0L) {
            return FileTransferRefusal("counters_invalid", Localization.t("The file list was incomplete."))
        }
        if (entries.isEmpty()) {
            return FileTransferRefusal("empty_manifest", Localization.t("There was nothing to copy."))
        }
        if (entries.size > limits.maximumEntries) {
            return FileTransferRefusal(
                "too_many_entries",
                Localization.t("This selection has more items than Paxclip can transfer at once.")
            )
        }
        if (totalFiles > limits.maximumFiles) {
            return FileTransferRefusal(
                "too_many_files",
                Localization.t("This selection has more files than Paxclip can transfer at once.")
            )
        }
        if (limits.maximumTransferBytes > 0L && totalBytes > limits.maximumTransferBytes) {
            return FileTransferRefusal(
                "transfer_too_large",
                Localization.t("This selection is larger than the configured transfer limit.")
            )
        }
        if (expiresUnixMs > 0L && nowUnixMs > expiresUnixMs) {
            return FileTransferRefusal("expired", Localization.t("This transfer expired before it finished."))
        }
        FileTransferPathPolicy.validateRootName(rootName, limits)?.let { return it }

        val seenPaths = HashSet<String>(entries.size)
        var files = 0
        var directories = 0
        var bytes = 0L
        for (entry in entries) {
            FileTransferPathPolicy.validateRelativePath(entry.relativePath, limits)?.let { return it }
            if (!seenPaths.add(entry.relativePath.lowercase())) {
                return FileTransferRefusal("duplicate_path", Localization.t("The file list repeated the same name."))
            }
            if (entry.isDirectory) {
                directories++
                if (entry.size != 0L) {
                    return FileTransferRefusal("directory_has_size", Localization.t("The file list described a folder as a file."))
                }
            } else {
                files++
                if (entry.size < 0L) {
                    return FileTransferRefusal("counters_invalid", Localization.t("The file list contained a negative file size."))
                }
                if (limits.maximumFileBytes > 0L && entry.size > limits.maximumFileBytes) {
                    return FileTransferRefusal(
                        "file_too_large",
                        Localization.t("A file in this selection is larger than the configured limit.")
                    )
                }
                if (!FileTransferProtocol.isSha256Hex(entry.sha256)) {
                    return FileTransferRefusal(
                        "entry_hash_invalid",
                        Localization.t("The file list did not include a usable checksum.")
                    )
                }
                bytes += entry.size
            }
        }

        if (files != totalFiles || directories != totalDirectories) {
            return FileTransferRefusal("counters_mismatch", Localization.t("The file list did not match its own item counts."))
        }
        if (bytes != totalBytes) {
            return FileTransferRefusal("byte_count_mismatch", Localization.t("The file list did not match its own size."))
        }
        for (entry in entries) {
            val slash = entry.relativePath.lastIndexOf('/')
            if (slash < 0) continue
            val parent = entry.relativePath.substring(0, slash)
            if (parent.lowercase() !in seenPaths) {
                return FileTransferRefusal("parent_directory_missing", Localization.t("The file list skipped a required folder."))
            }
        }
        return null
    }

    fun toMap(): Map<String, Any?> {
        val map = linkedMapOf<String, Any?>(
            "protocol" to protocol,
            "transfer_id" to transferId,
            "source_device_id" to sourceDeviceId,
            "source_device_name" to sourceDeviceName,
            "operation" to operation,
            "root_name" to rootName,
            "layout" to layout
        )
        if (payload.isNotEmpty() && payload != FileTransferProtocol.PayloadFiles) {
            map["payload"] = payload
        }
        map["total_files"] = totalFiles
        map["total_directories"] = totalDirectories
        map["total_bytes"] = totalBytes
        map["chunk_size"] = chunkSize
        map["created_unix_ms"] = createdUnixMs
        map["expires_unix_ms"] = expiresUnixMs
        map["manifest_digest"] = computeDigest()
        map["entries"] = entries.map { it.toMap() }
        return map
    }

    fun toJson(): String = FileTransferJson.write(toMap())

    fun toClipMeta(): FileTransferClipMeta {
        val clipFiles = entries
            .filter { !it.isDirectory }
            .mapIndexed { index, entry ->
                val relativeName = entry.relativePath.substringAfterLast('/')
                val extension = FileTransferFilter.extensionOf(relativeName)
                val mimeType = FileTransferMime.typeOf(extension)
                FileTransferClipFile(
                    entryIndex = index,
                    relativeName = relativeName,
                    extension = extension,
                    mimeType = mimeType,
                    size = entry.size,
                    modifiedUnixMs = entry.modifiedTime * 1000L,
                    sha256 = entry.sha256
                )
            }
        return FileTransferClipMeta.fromSelection(
            clipId = transferId,
            sourceDeviceId = sourceDeviceId,
            mode = FileTransferClipMeta.MODE_AUTO_CACHE,
            files = clipFiles,
            chunkSize = chunkSize,
            createdUnixMs = createdUnixMs,
            expiresUnixMs = expiresUnixMs
        )
    }

    companion object {
        fun parseJson(json: String): FileTransferManifest {
            val source = FileTransferJson.parseObject(json)
            val protocol = FileTransferJson.getString(source, "protocol")
            if (protocol != FileTransferProtocol.ProtocolIdV1) {
                throw FileTransferJson.Invalid("unsupported_protocol")
            }
            val manifest = FileTransferManifest(
                protocol = protocol,
                transferId = FileTransferJson.getString(source, "transfer_id"),
                sourceDeviceId = FileTransferJson.getString(source, "source_device_id"),
                sourceDeviceName = FileTransferJson.getString(source, "source_device_name"),
                operation = FileTransferJson.getString(source, "operation", FileTransferProtocol.OperationCopy),
                rootName = FileTransferJson.getString(source, "root_name"),
                layout = FileTransferJson.getString(source, "layout", FileTransferProtocol.LayoutFlat),
                payload = FileTransferJson.getString(source, "payload", FileTransferProtocol.PayloadFiles),
                totalFiles = FileTransferJson.getInt(source, "total_files", -1),
                totalDirectories = FileTransferJson.getInt(source, "total_directories", -1),
                totalBytes = FileTransferJson.getLong(source, "total_bytes", -1L),
                chunkSize = FileTransferJson.getInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize),
                createdUnixMs = FileTransferJson.getLong(source, "created_unix_ms", 0L),
                expiresUnixMs = FileTransferJson.getLong(source, "expires_unix_ms", 0L)
            )
            for (item in FileTransferJson.getArray(source, "entries")) {
                @Suppress("UNCHECKED_CAST")
                val map = item as? Map<String, Any?>
                    ?: throw FileTransferJson.Invalid("entry_not_an_object")
                manifest.entries.add(FileTransferManifestEntry.fromMap(map))
            }
            val expectedDigest = FileTransferJson.getString(source, "manifest_digest")
            if (expectedDigest.isEmpty()) {
                throw FileTransferJson.Invalid("manifest_digest_missing")
            }
            if (expectedDigest != manifest.computeDigest()) {
                throw FileTransferJson.Invalid("manifest_digest_mismatch")
            }
            return manifest
        }
    }
}
