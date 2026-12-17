package me.onj.clipman.filetransfer

import java.io.File

/**
 * The paired-device ledger. Only a device whose certificate pin is recorded here may announce a clip
 * or download one (ADR-0003, ADR-0008).
 *
 * Written with java.io only so the rules can be tested without a device.
 */
class FileTransferTrustStore(private val file: File) {
    data class Device(
        val deviceId: String,
        val name: String,
        val certificatePin: String,
        val pairedUnixMs: Long = 0L,
        val address: String = "",
        val port: Int = 0
    ) {
        fun toMap(): Map<String, Any?> = linkedMapOf(
            "device_id" to deviceId,
            "name" to name,
            "certificate_pin" to certificatePin,
            "paired_unix_ms" to pairedUnixMs,
            "address" to address,
            "port" to port
        )

        companion object {
            fun fromMap(source: Map<String, Any?>): Device = Device(
                deviceId = FileTransferJson.getString(source, "device_id"),
                name = FileTransferJson.getString(source, "name"),
                certificatePin = FileTransferJson.getString(source, "certificate_pin"),
                pairedUnixMs = FileTransferJson.getLong(source, "paired_unix_ms"),
                address = FileTransferJson.getString(source, "address"),
                port = FileTransferJson.getInt(source, "port", 0)
            )
        }
    }

    private val sync = Any()
    private val devices = LinkedHashMap<String, Device>()

    init {
        load()
    }

    fun load() {
        synchronized(sync) {
            devices.clear()
            if (!file.isFile) return
            try {
                val root = FileTransferJson.parseObject(file.readText(Charsets.UTF_8))
                for (item in FileTransferJson.getArray(root, "devices")) {
                    @Suppress("UNCHECKED_CAST")
                    val map = item as? Map<String, Any?> ?: continue
                    val device = Device.fromMap(map)
                    if (device.certificatePin.length != 64 || device.deviceId.isEmpty()) continue
                    devices[device.deviceId] = device
                }
            } catch (error: FileTransferJson.Invalid) {
                devices.clear()
            }
        }
    }

    fun save() {
        synchronized(sync) {
            file.parentFile?.mkdirs()
            val document = linkedMapOf<String, Any?>(
                "version" to 1,
                "devices" to devices.values.map { it.toMap() }
            )
            val temporary = File(file.parentFile, "${file.name}.tmp")
            temporary.writeText(FileTransferJson.write(document), Charsets.UTF_8)
            if (file.exists()) file.delete()
            temporary.renameTo(file)
        }
    }

    fun devices(): List<Device> = synchronized(sync) { devices.values.toList() }

    fun findById(deviceId: String): Device? = synchronized(sync) { devices[deviceId] }

    fun findByPin(certificatePin: String): Device? =
        synchronized(sync) { devices.values.firstOrNull { it.certificatePin.equals(certificatePin, ignoreCase = true) } }

    fun isTrusted(certificatePin: String): Boolean = findByPin(certificatePin) != null

    fun upsert(device: Device): Device {
        synchronized(sync) {
            val existing = devices[device.deviceId]
            val merged = device.copy(
                address = device.address.ifEmpty { existing?.address ?: "" },
                port = if (device.port > 0) device.port else (existing?.port ?: 0)
            )
            devices[device.deviceId] = merged
            save()
            return merged
        }
    }

    fun noteAddress(deviceId: String, address: String, port: Int): Boolean {
        if (deviceId.isEmpty()) return false
        val cleanAddress = address.trim().let { raw ->
            if (raw.isNotEmpty() && FileTransferLocalNetworkPolicy.isAllowedLiteral(raw)) raw else ""
        }
        synchronized(sync) {
            val existing = devices[deviceId] ?: return false
            val nextAddress = if (cleanAddress.isNotEmpty()) cleanAddress else existing.address
            val nextPort = if (port > 0) port else existing.port
            if (nextAddress == existing.address && nextPort == existing.port) return false
            devices[deviceId] = existing.copy(address = nextAddress, port = nextPort)
            save()
            return true
        }
    }

    fun remove(deviceId: String): Boolean {
        synchronized(sync) {
            if (devices.remove(deviceId) == null) return false
            save()
            return true
        }
    }

    /** A short grouped fingerprint both screens show before either side trusts the other. */
    fun shortFingerprint(certificatePin: String): String = fingerprintGroups(certificatePin, 2)

    fun fingerprintGroups(certificatePin: String, groups: Int = 8): String {
        if (groups <= 0) return ""
        val pin = certificatePin.trim().lowercase()
        if (pin.length < 16) return ""
        val count = minOf(pin.length, groups * 4)
        val builder = StringBuilder()
        for (index in 0 until count) {
            if (index > 0 && index % 4 == 0) builder.append('-')
            builder.append(pin[index])
        }
        return builder.toString().uppercase()
    }
}