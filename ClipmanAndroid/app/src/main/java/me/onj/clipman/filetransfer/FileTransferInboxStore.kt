package me.onj.clipman.filetransfer

import java.io.File

/**
 * The phone's inbox: what another device announced, what it is waiting for, and where the verified
 * bytes landed. One JSON file, so the seven states are readable after a restart.
 */
class FileTransferInboxStore(private val file: File) {
    companion object {
        const val STATE_WAITING_TRANSFER = "WAITING_TRANSFER"
        const val STATE_TRANSFERRING = "TRANSFERRING"
        const val STATE_WAITING_DOWNLOAD = "WAITING_DOWNLOAD"
        const val STATE_CACHED = "CACHED"
        const val STATE_FAILED = "FAILED"
        const val STATE_EXPIRED = "EXPIRED"
        const val STATE_CLEANED = "CLEANED"
        private const val MAXIMUM_RECORDS = 500
    }

    class Record(
        val clipId: String,
        var sourceDeviceId: String,
        var sourceDeviceName: String,
        var sourceAddress: String,
        var sourcePort: Int,
        var sourcePin: String,
        var state: String,
        var metaJson: String,
        var errorMessage: String = "",
        var cachedPaths: MutableList<String> = ArrayList(),
        var updatedUnixMs: Long = FileTransferProtocol.nowUnixMs(),
        var payloadKind: String = FileTransferProtocol.PayloadFiles,
        var textContent: String = ""
    ) {
        val isText: Boolean get() = payloadKind == FileTransferProtocol.PayloadText

        fun meta(): FileTransferClipMeta? {
            if (metaJson.isEmpty()) return null
            return try {
                FileTransferMetaParsing.ofJson(metaJson)
            } catch (error: FileTransferJson.Invalid) {
                null
            }
        }

        fun toMap(): Map<String, Any?> {
            val map = linkedMapOf<String, Any?>(
                "clip_id" to clipId,
                "source_device_id" to sourceDeviceId,
                "source_device_name" to sourceDeviceName,
                "source_address" to sourceAddress,
                "source_port" to sourcePort,
                "source_pin" to sourcePin,
                "state" to state,
                "meta" to metaJson,
                "error" to errorMessage,
                "cached_paths" to cachedPaths,
                "updated_unix_ms" to updatedUnixMs
            )
            if (payloadKind != FileTransferProtocol.PayloadFiles) {
                map["payload_kind"] = payloadKind
            }
            if (textContent.isNotEmpty() || isText) {
                map["text_content"] = textContent
            }
            return map
        }

        companion object {
            fun fromMap(source: Map<String, Any?>): Record = Record(
                clipId = FileTransferJson.getString(source, "clip_id"),
                sourceDeviceId = FileTransferJson.getString(source, "source_device_id"),
                sourceDeviceName = FileTransferJson.getString(source, "source_device_name"),
                sourceAddress = FileTransferJson.getString(source, "source_address"),
                sourcePort = FileTransferJson.getInt(source, "source_port"),
                sourcePin = FileTransferJson.getString(source, "source_pin"),
                state = FileTransferJson.getString(source, "state", STATE_WAITING_DOWNLOAD),
                metaJson = FileTransferJson.getString(source, "meta"),
                errorMessage = FileTransferJson.getString(source, "error"),
                cachedPaths = FileTransferJson.getArray(source, "cached_paths").mapNotNull { it as? String }
                    .toMutableList(),
                updatedUnixMs = FileTransferJson.getLong(source, "updated_unix_ms"),
                payloadKind = FileTransferJson.getString(source, "payload_kind", FileTransferProtocol.PayloadFiles),
                textContent = FileTransferJson.getString(source, "text_content", "")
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
            } catch (error: FileTransferJson.Invalid) {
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

    fun upsert(record: Record) {
        synchronized(sync) {
            record.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            records[record.clipId] = record
            save()
        }
    }

    /** Stores a freshly announced clip; an announcement for a known clip keeps its cached files. */
    fun accept(
        meta: FileTransferClipMeta,
        sourceDeviceId: String,
        sourceDeviceName: String,
        sourceAddress: String,
        sourcePort: Int,
        sourcePin: String,
        nowUnixMs: Long = FileTransferProtocol.nowUnixMs()
    ): Record {
        synchronized(sync) {
            val existing = records[meta.clipId]
            if (existing != null && existing.state == STATE_CACHED) return existing
            val state = if (meta.isExpired(nowUnixMs)) STATE_EXPIRED else STATE_WAITING_DOWNLOAD
            val record = existing ?: Record(
                clipId = meta.clipId,
                sourceDeviceId = sourceDeviceId,
                sourceDeviceName = sourceDeviceName,
                sourceAddress = sourceAddress,
                sourcePort = sourcePort,
                sourcePin = sourcePin,
                state = state,
                metaJson = meta.toJson()
            )
            record.sourceDeviceId = sourceDeviceId
            record.sourceDeviceName = sourceDeviceName
            record.sourceAddress = sourceAddress
            record.sourcePort = sourcePort
            record.sourcePin = sourcePin
            record.state = state
            record.metaJson = meta.toJson()
            record.updatedUnixMs = nowUnixMs
            records[meta.clipId] = record
            save()
            return record
        }
    }

    fun acceptText(
        clipId: String,
        sourceDeviceId: String,
        sourceDeviceName: String,
        sourceAddress: String,
        sourcePort: Int,
        sourcePin: String,
        text: String,
        nowUnixMs: Long = FileTransferProtocol.nowUnixMs()
    ): Record {
        synchronized(sync) {
            val record = records[clipId] ?: Record(
                clipId = clipId,
                sourceDeviceId = sourceDeviceId,
                sourceDeviceName = sourceDeviceName,
                sourceAddress = sourceAddress,
                sourcePort = sourcePort,
                sourcePin = sourcePin,
                state = STATE_CACHED,
                metaJson = ""
            )
            record.sourceDeviceId = sourceDeviceId
            record.sourceDeviceName = sourceDeviceName
            record.sourceAddress = sourceAddress
            record.sourcePort = sourcePort
            record.sourcePin = sourcePin
            record.state = STATE_CACHED
            record.payloadKind = FileTransferProtocol.PayloadText
            record.textContent = text
            record.metaJson = ""
            record.errorMessage = ""
            record.cachedPaths = ArrayList()
            record.updatedUnixMs = nowUnixMs
            records[clipId] = record
            save()
            return record
        }
    }

    fun markState(clipId: String, state: String, error: String = "", cachedPaths: List<String> = emptyList()) {
        synchronized(sync) {
            val record = records[clipId] ?: return
            record.state = state
            record.errorMessage = error
            if (cachedPaths.isNotEmpty()) record.cachedPaths = cachedPaths.toMutableList()
            record.updatedUnixMs = FileTransferProtocol.nowUnixMs()
            save()
        }
    }

    /** Expires what is past its lifetime; returns how many entries changed. */
    fun expire(nowUnixMs: Long = FileTransferProtocol.nowUnixMs()): Int {
        synchronized(sync) {
            var changed = 0
            for (record in records.values) {
                val meta = record.meta() ?: continue
                if (record.state == STATE_CACHED) continue
                if (meta.isExpired(nowUnixMs) && record.state != STATE_EXPIRED) {
                    record.state = STATE_EXPIRED
                    changed++
                }
            }
            if (changed > 0) save()
            return changed
        }
    }

    fun remove(clipId: String): Boolean {
        synchronized(sync) {
            if (records.remove(clipId) == null) return false
            save()
            return true
        }
    }
}