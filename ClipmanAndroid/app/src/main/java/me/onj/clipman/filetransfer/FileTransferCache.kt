package me.onj.clipman.filetransfer

import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest

/**
 * The receive cache: one verified copy per digest, every clip entry a real file pointing at it.
 *
 * Written with java.io only, so the same rules run in a unit test and on a device. Nothing here ever
 * writes outside the cache root, and a file only appears under its real name after its SHA-256
 * matches what the sender announced (ADR §3.6).
 */
class FileTransferCache(
    val rootDirectory: File,
    var maximumBytes: Long = DEFAULT_MAXIMUM_BYTES,
    var retentionMillis: Long = DEFAULT_RETENTION_MILLIS
) {
    companion object {
        const val PART_SUFFIX = ".paxclip-part"
        const val BLOB_DIRECTORY = "blobs"
        const val CLIP_DIRECTORY = "clips"
        const val STATE_FILE = "cache-state.json"
        const val DEFAULT_MAXIMUM_BYTES = 1024L * 1024L * 1024L
        const val DEFAULT_RETENTION_MILLIS = 7L * 24L * 60L * 60L * 1000L

        fun digestOf(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            file.inputStream().use { stream ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = stream.read(buffer)
                    if (read <= 0) break
                    digest.update(buffer, 0, read)
                }
            }
            return FileTransferProtocol.hex(digest.digest())
        }
    }

    /** One cached file, as the inbox shows it. */
    data class Entry(
        val clipId: String,
        val entryIndex: Int,
        val name: String,
        val path: String,
        val sha256: String,
        val size: Long,
        val storedUnixMs: Long
    ) {
        fun toMap(): Map<String, Any?> = linkedMapOf(
            "clip_id" to clipId,
            "entry_index" to entryIndex,
            "name" to name,
            "path" to path,
            "sha256" to sha256,
            "size" to size,
            "stored_unix_ms" to storedUnixMs
        )

        companion object {
            fun fromMap(source: Map<String, Any?>): Entry = Entry(
                clipId = FileTransferJson.getString(source, "clip_id"),
                entryIndex = FileTransferJson.getInt(source, "entry_index"),
                name = FileTransferJson.getString(source, "name"),
                path = FileTransferJson.getString(source, "path"),
                sha256 = FileTransferJson.getString(source, "sha256"),
                size = FileTransferJson.getLong(source, "size"),
                storedUnixMs = FileTransferJson.getLong(source, "stored_unix_ms")
            )
        }
    }

    private val sync = Any()
    private val entries = LinkedHashMap<String, Entry>()

    init {
        load()
    }

    private fun stateFile(): File = File(rootDirectory, STATE_FILE)

    private fun load() {
        synchronized(sync) {
            entries.clear()
            val file = stateFile()
            if (!file.isFile) return
            try {
                val root = FileTransferJson.parseObject(file.readText(Charsets.UTF_8))
                for (item in FileTransferJson.getArray(root, "entries")) {
                    @Suppress("UNCHECKED_CAST")
                    val map = item as? Map<String, Any?> ?: continue
                    val entry = Entry.fromMap(map)
                    if (entry.clipId.isEmpty() || entry.path.isEmpty()) continue
                    entries[key(entry.clipId, entry.entryIndex)] = entry
                }
            } catch (error: FileTransferJson.Invalid) {
                entries.clear()
            }
        }
    }

    fun save() {
        synchronized(sync) {
            rootDirectory.mkdirs()
            val document = linkedMapOf<String, Any?>(
                "version" to 1,
                "entries" to entries.values.map { it.toMap() }
            )
            val temporary = File(rootDirectory, "$STATE_FILE.tmp")
            temporary.writeText(FileTransferJson.write(document), Charsets.UTF_8)
            if (stateFile().exists()) stateFile().delete()
            temporary.renameTo(stateFile())
        }
    }

    fun clipFolder(clipId: String): File = File(rootDirectory, "$CLIP_DIRECTORY/$clipId")

    fun partFile(clipId: String, entryIndex: Int): File =
        File(clipFolder(clipId), "$entryIndex$PART_SUFFIX")

    fun blobFile(sha256: String): File = File(rootDirectory, "$BLOB_DIRECTORY/$sha256")

    /** Where a verified file lands, named so two devices cannot disagree about it. */
    fun finalFile(clipId: String, entryIndex: Int, name: String): File {
        val folder = clipFolder(clipId)
        folder.mkdirs()
        val safe = sanitise(name)
        return File(folder, "$entryIndex-$safe")
    }

    /**
     * Commits one received file. The bytes are checked against the announced digest, then stored once
     * per digest and hard-linked for this clip, so the same video in two clips costs one copy.
     */
    fun commitFile(clipId: String, entryIndex: Int, name: String, part: File, announcedSha256: String): Entry {
        require(part.isFile) { "The received part file is missing." }
        val digest = digestOf(part)
        if (announcedSha256.isNotEmpty() && digest != announcedSha256) {
            throw IllegalStateException("chunk_auth_failed")
        }
        val blob = blobFile(digest)
        synchronized(sync) {
            blob.parentFile?.mkdirs()
            if (!blob.exists()) {
                part.copyTo(blob, overwrite = true)
            }
            val destination = finalFile(clipId, entryIndex, name)
            if (destination.exists()) destination.delete()
            if (!linkOrCopy(blob, destination)) {
                throw IllegalStateException("cache_write_failed")
            }
            val entry = Entry(clipId, entryIndex, name, destination.absolutePath, digest, destination.length(),
                System.currentTimeMillis())
            entries[key(clipId, entryIndex)] = entry
            save()
            return entry
        }
    }

    fun entriesFor(clipId: String): List<Entry> =
        synchronized(sync) { entries.values.filter { it.clipId == clipId }.sortedBy { it.entryIndex } }

    /** Removes one clip's files, and the physical copy only when no other clip still refers to it. */
    fun removeClip(clipId: String): Boolean {
        synchronized(sync) {
            val removed = entries.values.filter { it.clipId == clipId }
            if (removed.isEmpty()) return false
            removed.forEach { entries.remove(key(it.clipId, it.entryIndex)) }
            removed.forEach { entry ->
                val file = File(entry.path)
                if (file.exists()) file.delete()
                releaseBlob(entry.sha256)
            }
            clipFolder(clipId).deleteRecursively()
            save()
            return true
        }
    }

    /** Drops clips past the retention window and then enforces the quota, oldest first. */
    fun sweep(nowUnixMs: Long = System.currentTimeMillis()): Int {
        synchronized(sync) {
            var removed = 0
            for (clipId in entries.values.map { it.clipId }.distinct()) {
                val newest = entriesFor(clipId).maxOfOrNull { it.storedUnixMs } ?: 0L
                if (retentionMillis > 0 && nowUnixMs - newest > retentionMillis) {
                    if (removeClip(clipId)) removed++
                }
            }
            var total = totalBytes()
            if (maximumBytes > 0 && total > maximumBytes) {
                val byAge = entries.values.sortedBy { it.storedUnixMs }
                for (entry in byAge) {
                    if (total <= maximumBytes) break
                    val removedEntry = entries.remove(key(entry.clipId, entry.entryIndex)) ?: continue
                    File(removedEntry.path).delete()
                    releaseBlob(removedEntry.sha256)
                    total -= removedEntry.size
                    removed++
                }
                save()
            }
            return removed
        }
    }

    fun totalBytes(): Long = synchronized(sync) { entries.values.sumOf { it.size } }

    private fun releaseBlob(sha256: String) {
        if (sha256.isEmpty()) return
        val stillUsed = entries.values.any { it.sha256 == sha256 }
        if (!stillUsed) blobFile(sha256).delete()
    }

    private fun linkOrCopy(source: File, destination: File): Boolean {
        return try {
            java.nio.file.Files.createLink(destination.toPath(), source.toPath())
            true
        } catch (error: Exception) {
            // Hard links need the same volume; a copy is slower but keeps the promise of one real file.
            try {
                source.copyTo(destination, overwrite = true)
                true
            } catch (copyError: Exception) {
                false
            }
        }
    }

    private fun key(clipId: String, entryIndex: Int): String = "$clipId#$entryIndex"

    private fun sanitise(name: String): String {
        val builder = StringBuilder()
        for (character in name) {
            builder.append(if (character == '/' || character == '\\' || character == ':' || character < ' ') '_' else character)
        }
        val safe = builder.toString().trim()
        return if (safe.isEmpty() || safe == "." || safe == "..") "received" else safe
    }
}