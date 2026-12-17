package me.onj.clipman.filetransfer

import java.io.File

/**
 * The sending half of the announced-clip ledger: what this phone offered, from which staged file,
 * and how long the offer stands.
 *
 * The ledger is a separate JSON document next to the inbox, so neither the `.clipdb` history nor the
 * receiving format changes. Source paths never leave the phone: the announcement carries names,
 * sizes and (for small files) digests only — see
 * `docs/file-transfer/12-file-transfer-3-contract-freeze.md`.
 *
 * Written with `java.io` only, so the rules can be tested on a plain JVM.
 */
class FileTransferOutboxStore(
    private val file: File,
    private val stagingRoot: File? = null
) {
    companion object {
        const val STATE_WAITING_DOWNLOAD = "WAITING_DOWNLOAD"
        const val STATE_TRANSFERRING = "TRANSFERRING"
        const val STATE_SERVED = "SERVED"
        const val STATE_FAILED = "FAILED"
        const val STATE_EXPIRED = "EXPIRED"
        const val STATE_CLEANED = "CLEANED"
        private const val MAXIMUM_RECORDS = 200

        fun isActive(state: String): Boolean =
            state == STATE_WAITING_DOWNLOAD || state == STATE_TRANSFERRING
    }

    /** One clip this phone offered. `sourcePaths` is index-aligned with the announced file list. */
    class Record(
        val clipId: String,
        var deviceName: String,
        var state: String,
        var metaJson: String,
        var sourcePaths: MutableList<String> = ArrayList(),
        var servedDeviceName: String = "",
        var errorMessage: String = "",
        var updatedUnixMs: Long = FileTransferProtocol.nowUnixMs()
    ) {
        fun meta(): FileTransferClipMeta? {
            if (metaJson.isEmpty()) return null
            return try {
                FileTransferMetaParsing.ofJson(metaJson)
            } catch (_: FileTransferJson.Invalid) {
                null
            }
        }

        fun sourcePathFor(entryIndex: Int): String? =
            if (entryIndex < 0 || entryIndex >= sourcePaths.size) null else sourcePaths[entryIndex]

        fun isExpired(nowUnixMs: Long = FileTransferProtocol.nowUnixMs()): Boolean {
            val meta = meta() ?: return false
            return meta.isExpired(nowUnixMs)
        }

        fun toMap(): Map<String, Any?> = linkedMapOf(
            "clip_id" to clipId,
            "device_name" to deviceName,
            "state" to state,
            "meta" to metaJson,
            "source_paths" to sourcePaths,
            "served_device_name" to servedDeviceName,
            "error" to errorMessage,
            "updated_unix_ms" to updatedUnixMs
        )

        companion object {
            fun fromMap(source: Map<String, Any?>): Record = Record(
                clipId = FileTransferJson.getString(source, "clip_id"),
                deviceName = FileTransferJson.getString(source, "device_name"),
                state = FileTransferJson.getString(source, "state", STATE_WAITING_DOWNLOAD),
                metaJson = FileTransferJson.getString(source, "meta"),
                sourcePaths = FileTransferJson.getArray(source, "source_paths")
                    .mapNotNull { it as? String }
                    .toMutableList(),
                servedDeviceName = FileTransferJson.getString(source, "served_device_name"),
                errorMessage = FileTransferJson.getString(source, "error"),
                updatedUnixMs = FileTransferJson.getLong(source, "updated_unix_ms")
            )
        }
    }

    private val sync = Any()
    private val records = LinkedHashMap<String, Record>()

    init {
        load()
    }

    fun load() {
        synchronized(sync) {
            records.clear()
            if (!file.isFile) return
            try {
                val root = FileTransferJson.parseObject(file.readText(Charsets.UTF_8))
                for (item in FileTransferJson.getArray(root, "clips")) {
                    @Suppress("UNCHECKED_CAST")
                    val map = item as? Map<String, Any?> ?: continue
                    val record = Record.fromMap(map)
                    if (record.clipId.isEmpty()) continue
                    records[record.clipId] = record
                }
            } catch (_: FileTransferJson.Invalid) {
                records.clear()
            }
        }
    }

    fun save() {
        synchronized(sync) {
            file.parentFile?.mkdirs()
            val document = linkedMapOf<String, Any?>(
                "version" to 1,
                "clips" to records.values.toList().takeLast(MAXIMUM_RECORDS).map { it.toMap() }
            )
            val temporary = File(file.parentFile, "${file.name}.tmp")
            temporary.writeText(FileTransferJson.write(document), Charsets.UTF_8)
            if (file.exists()) file.delete()
            temporary.renameTo(file)
        }
    }

    fun all(): List<Record> = synchronized(sync) {
        records.values.sortedByDescending { it.updatedUnixMs }
    }

    fun find(clipId: String): Record? = synchronized(sync) { records[clipId] }

    /** Stores a clip this phone just announced, replacing any older record with the same id. */
    fun upsert(record: Record) {
        synchronized(sync) {
            record.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            records[record.clipId] = record
            trimLocked()
            save()
        }
    }

    fun markState(
        clipId: String,
        state: String,
        error: String = "",
        servedDeviceName: String = ""
    ) {
        synchronized(sync) {
            val record = records[clipId] ?: return
            record.state = state
            record.errorMessage = error
            if (servedDeviceName.isNotEmpty()) record.servedDeviceName = servedDeviceName
            record.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            save()
        }
    }

    /**
     * Expires what is past its lifetime. A clip that was already fully served keeps its state so the
     * list still shows that the download happened, but the staged bytes are reclaimed by [sweep].
     */
    fun expire(nowUnixMs: Long = FileTransferProtocol.nowUnixMs()): Int {
        synchronized(sync) {
            var changed = 0
            for (record in records.values) {
                if (record.state == STATE_EXPIRED || record.state == STATE_CLEANED) continue
                if (record.isExpired(nowUnixMs)) {
                    record.state = STATE_EXPIRED
                    record.updatedUnixMs = nowUnixMs
                    changed++
                }
            }
            if (changed > 0) save()
            return changed
        }
    }

    /**
     * Reclaims staged bytes: expired and cleaned clips lose their folder, and a folder whose clip is
     * no longer in the ledger is deleted. Returns the number of folders removed.
     */
    fun sweep(nowUnixMs: Long = FileTransferProtocol.nowUnixMs()): Int {
        expire(nowUnixMs)
        val root = stagingRoot ?: return 0
        val removed = HashSet<String>()
        synchronized(sync) {
            for (record in records.values) {
                if (record.state != STATE_EXPIRED && record.state != STATE_CLEANED) continue
                if (deleteFolder(File(root, record.clipId))) removed.add(record.clipId)
            }
        }
        val children = root.listFiles()
        if (children != null) {
            for (child in children) {
                if (!child.isDirectory) continue
                val known = synchronized(sync) { records.containsKey(child.name) }
                if (known) continue
                if (deleteFolder(child)) removed.add(child.name)
            }
        }
        return removed.size
    }

    /** Drops the record and its staged files. Returns whether a record existed. */
    fun remove(clipId: String): Boolean {
        val existed: Boolean
        synchronized(sync) {
            existed = records.remove(clipId) != null
            if (existed) save()
        }
        stagingRoot?.let { deleteFolder(File(it, clipId)) }
        return existed
    }

    /** The staged folder for a clip, created on demand by the caller. */
    fun stagingDirectory(clipId: String): File? = stagingRoot?.let { File(it, clipId) }

    fun stagingBytes(): Long {
        val root = stagingRoot ?: return 0L
        var total = 0L
        for (child in root.listFiles().orEmpty()) {
            if (!child.isDirectory) continue
            for (entry in child.listFiles().orEmpty()) {
                if (entry.isFile) total += entry.length()
            }
        }
        return total
    }

    private fun trimLocked() {
        while (records.size > MAXIMUM_RECORDS) {
            val oldest = records.values.minByOrNull { it.updatedUnixMs } ?: break
            records.remove(oldest.clipId)
            stagingRoot?.let { deleteFolder(File(it, oldest.clipId)) }
        }
    }

    private fun deleteFolder(folder: File): Boolean {
        if (!folder.exists()) return false
        val children = folder.listFiles().orEmpty()
        for (child in children) {
            if (child.isDirectory) deleteFolder(child) else child.delete()
        }
        return folder.delete()
    }
}