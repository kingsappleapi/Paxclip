package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

/**
 * One file announced by FILE_CLIP_META (frame 26).
 */
data class FileTransferClipFile(
    val entryIndex: Int,
    val relativeName: String,
    val extension: String,
    val mimeType: String,
    val size: Long,
    val modifiedUnixMs: Long,
    val sha256: String
) {
    val hasHash: Boolean get() = sha256.isNotEmpty()

    fun toMap(): Map<String, Any?> = linkedMapOf(
        "entry_index" to entryIndex,
        "relative_name" to relativeName,
        "extension" to extension,
        "mime_type" to mimeType,
        "size" to size,
        "modified_unix_ms" to modifiedUnixMs,
        "sha256" to sha256
    )

    companion object {
        fun fromMap(source: Map<String, Any?>): FileTransferClipFile {
            val name = FileTransferJson.getString(source, "relative_name")
            if (name.isEmpty() || name.length > FileTransferClipMeta.MaximumNameLength) {
                throw FileTransferJson.Invalid(Localization.t("A file in the list has no usable name."))
            }
            return FileTransferClipFile(
                entryIndex = FileTransferJson.getInt(source, "entry_index", -1),
                relativeName = name,
                extension = FileTransferJson.getString(source, "extension"),
                mimeType = FileTransferJson.getString(source, "mime_type"),
                size = FileTransferJson.getLong(source, "size", -1L),
                modifiedUnixMs = FileTransferJson.getLong(source, "modified_unix_ms", 0L),
                sha256 = FileTransferJson.getString(source, "sha256")
            )
        }
    }
}

/** The reason a clip or a file was refused, plus a sentence a person can read. */
data class FileTransferRefusal(val reason: String, val message: String)

/**
 * The metadata-first announcement (file-transfer/3, frame 26). Names and sizes only: a local absolute
 * path is never part of it. The validation order below is frozen in
 * docs/file-transfer/12-file-transfer-3-contract-freeze.md and is checked against
 * tools/file-transfer-vectors/v3-meta-cases.json.
 */
class FileTransferClipMeta(
    var protocol: String = FileTransferProtocol.ProtocolIdV3,
    var clipId: String = "",
    var sourceDeviceId: String = "",
    var createdUnixMs: Long = 0L,
    var expiresUnixMs: Long = 0L,
    var transferMode: String = MODE_ON_DEMAND,
    var totalFiles: Int = 0,
    var totalBytes: Long = 0L,
    var chunkSize: Int = FileTransferProtocol.DefaultChunkSize,
    val files: MutableList<FileTransferClipFile> = ArrayList()
) {
    companion object {
        const val MODE_AUTO_CACHE = "auto_cache"
        const val MODE_ON_DEMAND = "on_demand"
        const val MODE_MANUAL = "manual"

        const val MaximumEntries = 20000
        const val MaximumNameLength = 1024
        const val MaximumExtensionLength = 32
        const val MaximumMimeTypeLength = 128

        /** Names Windows reserves, so a clip can never be written to them on any device. */
        private val RESERVED_NAMES = setOf(
            "con", "prn", "aux", "nul",
            "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
            "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"
        )

        fun isKnownMode(mode: String): Boolean =
            mode == MODE_AUTO_CACHE || mode == MODE_ON_DEMAND || mode == MODE_MANUAL

        /** Builds an announcement from files the policy has already accepted. */
        fun fromSelection(
            clipId: String,
            sourceDeviceId: String,
            mode: String,
            files: List<FileTransferClipFile>,
            chunkSize: Int,
            createdUnixMs: Long,
            expiresUnixMs: Long
        ): FileTransferClipMeta {
            val meta = FileTransferClipMeta(
                clipId = clipId,
                sourceDeviceId = sourceDeviceId,
                createdUnixMs = createdUnixMs,
                expiresUnixMs = expiresUnixMs,
                transferMode = if (isKnownMode(mode)) mode else MODE_ON_DEMAND,
                chunkSize = if (chunkSize <= 0) FileTransferProtocol.DefaultChunkSize else chunkSize
            )
            files.forEachIndexed { index, file -> meta.files.add(file.copy(entryIndex = index)) }
            meta.totalFiles = meta.files.size
            meta.totalBytes = meta.files.sumOf { it.size }
            return meta
        }
    }

    fun isExpired(nowUnixMs: Long = FileTransferProtocol.nowUnixMs()): Boolean =
        expiresUnixMs > 0 && nowUnixMs >= expiresUnixMs

    /**
     * Canonical digest over the announced files: the index, name, extension, type, size, modified
     * time and digest of every file, joined by U+001F within a line and U+000A between lines.
     */
    fun computeDigest(): String {
        val builder = StringBuilder()
        files.forEachIndexed { index, file ->
            if (index > 0) builder.append('\n')
            builder.append(index).append('\u001f')
            builder.append(file.relativeName).append('\u001f')
            builder.append(file.extension).append('\u001f')
            builder.append(file.mimeType).append('\u001f')
            builder.append(file.size).append('\u001f')
            builder.append(file.modifiedUnixMs).append('\u001f')
            builder.append(file.sha256)
        }
        return FileTransferProtocol.sha256Hex(builder.toString().toByteArray(Charsets.UTF_8))
    }

    fun toMap(): Map<String, Any?> = linkedMapOf(
        "protocol" to protocol,
        "clip_id" to clipId,
        "source_device_id" to sourceDeviceId,
        "created_unix_ms" to createdUnixMs,
        "expires_unix_ms" to expiresUnixMs,
        "transfer_mode" to transferMode,
        "total_files" to totalFiles,
        "total_bytes" to totalBytes,
        "chunk_size" to chunkSize,
        "files" to files.map { it.toMap() },
        "meta_digest" to computeDigest()
    )

    fun toJson(): String = FileTransferJson.write(toMap())

    /** Validates this announcement in the frozen order; null when it is acceptable. */
    fun validate(limits: FileTransferLimits, nowUnixMs: Long): FileTransferRefusal? {
        if (protocol != FileTransferProtocol.ProtocolIdV3) {
            return FileTransferRefusal(
                "wrong_protocol",
                Localization.t("This file list was not sent with the cross-device file clipboard protocol.")
            )
        }
        if (!FileTransferProtocol.isClipId(clipId)) {
            return FileTransferRefusal("clip_id_invalid", Localization.t("The clip identifier is not in the expected form."))
        }
        if (!isKnownMode(transferMode)) {
            return FileTransferRefusal(
                "mode_unknown",
                Localization.t("The sending device used a transfer mode this version does not know.")
            )
        }
        if (isExpired(nowUnixMs)) {
            return FileTransferRefusal("clip_expired", Localization.t("This clip is past its lifetime and was not accepted."))
        }
        if (files.isEmpty()) {
            return FileTransferRefusal("files_empty", Localization.t("The clip did not announce any files."))
        }
        if (files.size > minOf(MaximumEntries, limits.maximumEntries)) {
            return FileTransferRefusal("too_many_files", Localization.t("This clip announces more files than Paxclip accepts at once."))
        }
        if (totalFiles != files.size) {
            return FileTransferRefusal("files_mismatch", Localization.t("The announced file count does not match the file list."))
        }
        if (totalBytes < 0) {
            return FileTransferRefusal("bytes_invalid", Localization.t("The announced clip size is not usable."))
        }
        if (chunkSize < FileTransferProtocol.MinimumChunkSize || chunkSize > FileTransferProtocol.MaximumChunkSize) {
            return FileTransferRefusal(
                "chunk_size_invalid",
                Localization.t("The announced chunk size is outside the range this version accepts.")
            )
        }
        if (limits.maximumTransferBytes > 0 && totalBytes > limits.maximumTransferBytes) {
            return FileTransferRefusal("clip_too_large", Localization.t("This clip is larger than Paxclip can prepare at once."))
        }

        var sum = 0L
        files.forEachIndexed { index, file ->
            if (file.entryIndex != index) {
                return FileTransferRefusal(
                    "duplicate_entry_index",
                    Localization.t("The announced file indexes are not in ascending order.")
                )
            }
            validateName(file.relativeName)?.let { return it }
            val expectedExtension = FileTransferFilter.extensionOf(file.relativeName)
            if (file.extension != expectedExtension) {
                return FileTransferRefusal("extension_mismatch", Localization.t("A declared extension does not match its file name."))
            }
            if (file.extension.length > MaximumExtensionLength) {
                return FileTransferRefusal("extension_invalid", Localization.t("A declared extension is longer than Paxclip accepts."))
            }
            if (file.mimeType.isNotEmpty() &&
                (file.mimeType.length > MaximumMimeTypeLength || file.mimeType.indexOf('/') <= 0)
            ) {
                return FileTransferRefusal("mime_invalid", Localization.t("A declared file type is not usable."))
            }
            if (file.size < 0) {
                return FileTransferRefusal("size_invalid", Localization.t("A file in the list has an unusable size."))
            }
            if (limits.maximumFileBytes > 0 && file.size > limits.maximumFileBytes) {
                return FileTransferRefusal("file_too_large", Localization.t("A file in the list is larger than Paxclip accepts at once."))
            }
            if (file.hasHash && !FileTransferProtocol.isSha256Hex(file.sha256)) {
                return FileTransferRefusal("sha_invalid", Localization.t("A file digest in the list is not a SHA-256 value."))
            }
            if (transferMode == MODE_AUTO_CACHE && !file.hasHash) {
                return FileTransferRefusal(
                    "sha_missing",
                    Localization.t("An auto-cache clip must carry a digest for every file.")
                )
            }
            sum += file.size
        }
        if (sum != totalBytes) {
            return FileTransferRefusal("bytes_mismatch", Localization.t("The announced clip size does not match the file list."))
        }
        return null
    }

    private fun validateName(name: String): FileTransferRefusal? {
        if (name.isBlank() || name.length > MaximumNameLength) {
            return FileTransferRefusal("name_invalid", Localization.t("A file name in the list is not safe to store."))
        }
        if (name.contains('/') || name.contains('\\') || name.contains(':')) {
            return FileTransferRefusal("name_not_flat", Localization.t("A file name in the list carries a path."))
        }
        if (name.trim() != name) {
            return FileTransferRefusal("name_not_trimmed", Localization.t("A file name in the list has surrounding spaces."))
        }
        if (name == "." || name == ".." || name.any { it.code < 0x20 }) {
            return FileTransferRefusal("name_invalid", Localization.t("A file name in the list is not safe to store."))
        }
        val stem = name.substringBefore('.', name).lowercase()
        if (stem in RESERVED_NAMES) {
            return FileTransferRefusal("reserved_name", Localization.t("A file name in the list is reserved by the operating system."))
        }
        if (name.endsWith(".")) {
            return FileTransferRefusal("name_invalid", Localization.t("A file name in the list ends with a dot."))
        }
        return null
    }
}

/**
 * Parsing lives in its own object so the announcement can keep one companion object; callers use
 * [ofJson] to turn a received frame into a clip or a refusal.
 */
object FileTransferMetaParsing {
    /** Parses an announcement and rejects one whose digest does not match its own file table. */
    fun ofJson(json: String): FileTransferClipMeta {
        val source = FileTransferJson.parseObject(json)
        val meta = FileTransferClipMeta(
            protocol = FileTransferJson.getString(source, "protocol", FileTransferProtocol.ProtocolIdV3),
            clipId = FileTransferJson.getString(source, "clip_id"),
            sourceDeviceId = FileTransferJson.getString(source, "source_device_id"),
            createdUnixMs = FileTransferJson.getLong(source, "created_unix_ms", 0L),
            expiresUnixMs = FileTransferJson.getLong(source, "expires_unix_ms", 0L),
            transferMode = FileTransferJson.getString(source, "transfer_mode", FileTransferClipMeta.MODE_ON_DEMAND),
            totalFiles = FileTransferJson.getInt(source, "total_files", 0),
            totalBytes = FileTransferJson.getLong(source, "total_bytes", 0L),
            chunkSize = FileTransferJson.getInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize)
        )
        for (item in FileTransferJson.getArray(source, "files")) {
            @Suppress("UNCHECKED_CAST")
            val map = item as? Map<String, Any?>
                ?: throw FileTransferJson.Invalid(Localization.t("A file entry is not an object."))
            meta.files.add(FileTransferClipFile.fromMap(map))
        }
        val expected = FileTransferJson.getString(source, "meta_digest")
        if (expected.isNotEmpty() && expected != meta.computeDigest()) {
            throw FileTransferJson.Invalid("meta_digest_mismatch")
        }
        return meta
    }
}
