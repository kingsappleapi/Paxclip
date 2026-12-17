package me.onj.clipman.filetransfer

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File
import java.io.IOException

/**
 * Copies a document-picker selection into the phone's own staging area before anything is
 * announced.
 *
 * The reason is not caution but correctness: a pull only reads the announced file minutes later,
 * and a `content://` grant can be revoked, so the announced file has to be a real path with a
 * stable size and modified time. The staging folder lives under the app's private files, one folder
 * per clip, and is reclaimed by [FileTransferOutboxStore.sweep] once the offer ends.
 */
object FileTransferStaging {
    const val MAXIMUM_FILES = 50
    private const val OUTBOX_DIRECTORY = "file-transfer/outbox"
    private const val BUFFER_BYTES = 64 * 1024

    private val RESERVED_NAMES = setOf(
        "con", "prn", "aux", "nul",
        "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
        "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"
    )

    data class StagedFile(val path: String, val name: String, val size: Long) {
        fun toFilterRequest(): FileTransferFilterRequest =
            FileTransferFilterRequest(path = path, size = size)
    }

    class Outcome(val staged: List<StagedFile>, val error: String)

    fun stagingRoot(context: Context): File = File(context.filesDir, OUTBOX_DIRECTORY)

    /**
     * Stages every selected document. One problem fails the whole selection, because a clip must
     * never describe files the user did not pick.
     */
    fun stage(
        context: Context,
        clipId: String,
        uris: List<Uri>,
        rules: FileTransferFilterRules = FileTransferFilterRules.DEFAULT,
        limits: FileTransferLimits = FileTransferLimits.DEFAULT
    ): Outcome {
        if (uris.isEmpty()) return Outcome(emptyList(), "files_empty")
        if (uris.size > MAXIMUM_FILES) return Outcome(emptyList(), "too_many_files")
        val folder = File(stagingRoot(context), clipId)
        try {
            if (folder.exists()) folder.deleteRecursively()
            if (!folder.mkdirs()) return Outcome(emptyList(), "staging_unavailable")
        } catch (_: SecurityException) {
            return Outcome(emptyList(), "staging_unavailable")
        }

        val staged = ArrayList<StagedFile>()
        val names = HashSet<String>()
        var total = 0L
        for (uri in uris) {
            val name = sanitiseName(displayName(context, uri))
            if (name.isEmpty()) {
                deleteFolder(folder)
                return Outcome(emptyList(), "name_invalid")
            }
            if (!names.add(name.lowercase())) {
                // Two files with one name cannot both survive in a flat clip, exactly as on Windows.
                deleteFolder(folder)
                return Outcome(emptyList(), "duplicate_name")
            }
            val extension = FileTransferFilter.extensionOf(name)
            if (rules.isBlockedExtension(extension)) {
                deleteFolder(folder)
                return Outcome(emptyList(), "blocked_extension")
            }
            val target = File(folder, name)
            val size = try {
                copy(context, uri, target, limits.maximumFileBytes)
            } catch (_: IOException) {
                -1L
            } catch (_: SecurityException) {
                -1L
            }
            if (size < 0L) {
                deleteFolder(folder)
                return Outcome(emptyList(), "source_unreadable")
            }
            total += size
            if (limits.maximumTransferBytes > 0 && total > limits.maximumTransferBytes) {
                deleteFolder(folder)
                return Outcome(emptyList(), "clip_too_large")
            }
            staged.add(StagedFile(target.absolutePath, name, size))
        }
        if (staged.isEmpty()) {
            deleteFolder(folder)
            return Outcome(emptyList(), "files_empty")
        }
        return Outcome(staged, "")
    }

    /** Best effort removal of a staged folder, used when a clip is withdrawn or the send failed. */
    fun discard(context: Context, clipId: String) {
        deleteFolder(File(stagingRoot(context), clipId))
    }

    fun displayName(context: Context, uri: Uri): String {
        runCatching {
            context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (index >= 0) {
                            val value = cursor.getString(index)
                            if (!value.isNullOrBlank()) return value
                        }
                    }
                }
        }
        return uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: "file.bin"
    }

    /**
     * Makes a display name safe for one flat clip: no path separators, no control characters, no
     * trailing dot or space, and no Windows device name.
     */
    fun sanitiseName(rawName: String): String {
        val base = rawName.substringAfterLast('/').substringAfterLast('\\').trim()
        val illegal = "<>:\"|?*"
        val builder = StringBuilder(base.length)
        for (character in base) {
            builder.append(
                if (character.code < 0x20 || character.code == 0x7F || illegal.indexOf(character) >= 0) '_' else character
            )
        }
        var cleaned = builder.toString().trim().trimEnd('.', ' ').trimStart('.')
        if (cleaned.isEmpty()) cleaned = "file.bin"
        if (cleaned.substringBefore('.', cleaned).lowercase() in RESERVED_NAMES) {
            cleaned = "_$cleaned"
        }
        if (cleaned.toByteArray(Charsets.UTF_8).size > 255) {
            val bytes = cleaned.toByteArray(Charsets.UTF_8)
            var length = 255
            while (length > 0 && (bytes[length].toInt() and 0xC0) == 0x80) length--
            cleaned = String(bytes, 0, length, Charsets.UTF_8).trimEnd('.', ' ').ifEmpty { "file.bin" }
        }
        return cleaned
    }

    /** Copies one document; returns the byte count, or -1 when it cannot be read or is too large. */
    private fun copy(context: Context, uri: Uri, target: File, maximumBytes: Long): Long {
        val input = context.contentResolver.openInputStream(uri) ?: return -1L
        var written = 0L
        input.use { stream ->
            target.outputStream().use { output ->
                val buffer = ByteArray(BUFFER_BYTES)
                while (true) {
                    val read = stream.read(buffer)
                    if (read <= 0) break
                    written += read
                    if (maximumBytes > 0 && written > maximumBytes) {
                        output.flush()
                        target.delete()
                        return -1L
                    }
                    output.write(buffer, 0, read)
                }
                output.flush()
            }
        }
        if (!target.isFile || target.length() != written) {
            target.delete()
            return -1L
        }
        return written
    }

    private fun deleteFolder(folder: File) {
        runCatching { folder.deleteRecursively() }
    }
}