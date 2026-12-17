package me.onj.clipman.filetransfer

import java.io.ByteArrayOutputStream

/**
 * Pure-JVM mDNS / fallback-UDP DNS wire codec for Paxclip LAN discovery.
 *
 * Produces `_clipman-file._tcp.local` PTR/SRV/TXT/A announcement packets and detects incoming
 * service queries without any Android SDK dependency so the offline kernel verifier can compile it.
 */
object FileTransferDns {
    const val SERVICE_NAME = "_clipman-file._tcp.local"
    const val SERVICE_INSTANCE_SUFFIX = "._clipman-file._tcp.local"
    const val MDNS_GROUP = "224.0.0.251"
    const val MDNS_PORT = 5353
    const val DISCOVERY_FALLBACK_PORT = 5399

    const val TYPE_A = 1
    const val TYPE_PTR = 12
    const val TYPE_TXT = 16
    const val TYPE_SRV = 33

    private const val CLASS_IN = 1
    private const val CLASS_UNICAST_RESPONSE = 0x8000
    private const val DEFAULT_TTL_SECONDS = 120
    private const val MAX_LABEL_BYTES = 63
    private const val MAX_NAME_BYTES = 253
    private const val MAX_POINTER_JUMPS = 16
    private const val MAX_PACKET_BYTES = 9000
    private const val HOST_SUFFIX = "-paxclip.local"

    data class DecodedAnnouncement(
        val instance: String,
        val deviceId: String,
        val name: String,
        val address: String,
        val port: Int,
        val certificatePin: String,
        val version: String,
        val v3: Boolean
    )

    fun sanitizeName(name: String): String =
        name.trim()
            .replace('.', '-')
            .replace('\\', '-')
            .replace('/', '-')
            .trim()
            .ifEmpty { "Paxclip Android" }

    fun encodeQuery(queryId: Int = 1): ByteArray {
        val stream = ByteArrayOutputStream(64)
        writeUInt16(stream, queryId and 0xFFFF)
        writeUInt16(stream, 0x0000) // standard query
        writeUInt16(stream, 1) // qdcount
        writeUInt16(stream, 0) // ancount
        writeUInt16(stream, 0) // nscount
        writeUInt16(stream, 0) // arcount
        writeName(stream, SERVICE_NAME)
        writeUInt16(stream, TYPE_PTR)
        writeUInt16(stream, CLASS_IN or CLASS_UNICAST_RESPONSE)
        return stream.toByteArray()
    }

    fun encodeAnnouncement(
        port: Int,
        deviceId: String,
        deviceName: String,
        certificatePin: String,
        ipv4Address: String?,
        queryId: Int = 0
    ): ByteArray {
        val rawSafe = sanitizeName(deviceName)
        // Reserve 8 bytes for "-paxclip" so both `<safeName>` and `<safeName>-paxclip` fit <= 63 bytes.
        var safeName = truncateUtf8(rawSafe, MAX_LABEL_BYTES - 8)
        while (safeName.isNotEmpty() &&
            (safeName.lowercase() + "-paxclip").toByteArray(Charsets.UTF_8).size > MAX_LABEL_BYTES
        ) {
            safeName = truncateUtf8(safeName, safeName.toByteArray(Charsets.UTF_8).size - 1)
        }
        if (safeName.isEmpty()) {
            safeName = "Paxclip Android"
        }

        val instance = "$safeName$SERVICE_INSTANCE_SUFFIX"
        val host = "${safeName.lowercase()}$HOST_SUFFIX"
        val validIpv4 = parseIpv4(ipv4Address)

        val stream = ByteArrayOutputStream(512)
        // Header
        writeUInt16(stream, queryId and 0xFFFF)
        writeUInt16(stream, 0x8400) // response + authoritative
        writeUInt16(stream, 0) // qdcount
        writeUInt16(stream, 3) // ancount: PTR, SRV, TXT
        writeUInt16(stream, 0) // nscount
        writeUInt16(stream, if (validIpv4 != null) 1 else 0) // arcount: A

        // 1. PTR: _clipman-file._tcp.local -> <instance>
        writeRecordHeader(stream, SERVICE_NAME, TYPE_PTR, CLASS_IN, DEFAULT_TTL_SECONDS) { out ->
            writeName(out, instance)
        }

        // 2. SRV: <instance> -> <host>:<port>
        writeRecordHeader(stream, instance, TYPE_SRV, CLASS_IN, DEFAULT_TTL_SECONDS) { out ->
            writeUInt16(out, 0) // priority
            writeUInt16(out, 0) // weight
            writeUInt16(out, port and 0xFFFF)
            writeName(out, host)
        }

        // 3. TXT: <instance>
        val txtStrings = ArrayList<String>(6)
        txtStrings.add("v=${FileTransferProtocol.ProtocolIdV1}")
        txtStrings.add("id=$deviceId")
        txtStrings.add("name=$safeName")
        txtStrings.add("cap=${FileTransferProtocol.capabilitiesV3().joinToString(",")}")
        txtStrings.add("v3=1")
        if (certificatePin.length == 64) {
            txtStrings.add("pin=${certificatePin.lowercase()}")
        }
        writeRecordHeader(stream, instance, TYPE_TXT, CLASS_IN, DEFAULT_TTL_SECONDS) { out ->
            for (entry in txtStrings) {
                val bytes = truncateUtf8Bytes(entry.toByteArray(Charsets.UTF_8), 255)
                out.write(bytes.size and 0xFF)
                out.write(bytes)
            }
        }

        // Additional A record if IPv4 is valid
        if (validIpv4 != null) {
            writeRecordHeader(stream, host, TYPE_A, CLASS_IN, DEFAULT_TTL_SECONDS) { out ->
                out.write(validIpv4)
            }
        }

        return stream.toByteArray()
    }

    fun isServiceQuery(packet: ByteArray, length: Int): Int? {
        if (length < 12 || length > packet.size) return null
        val id = readUInt16(packet, 0)
        val flags = readUInt16(packet, 2)
        if ((flags and 0x8000) != 0) return null
        val qdcount = readUInt16(packet, 4)
        if (qdcount <= 0 || qdcount > 64) return null

        var pos = 12
        for (i in 0 until qdcount) {
            val decoded = readName(packet, length, pos) ?: return null
            val name = decoded.first
            pos = decoded.second
            if (pos + 4 > length) return null
            pos += 4 // skip qtype + qclass
            if (name.equals(SERVICE_NAME, ignoreCase = true) ||
                name.endsWith(SERVICE_INSTANCE_SUFFIX, ignoreCase = true)
            ) {
                return id
            }
        }
        return null
    }

    fun decodeAnnouncement(
        packet: ByteArray,
        length: Int,
        senderAddress: String
    ): DecodedAnnouncement? {
        if (length < 12 || length > packet.size || length > MAX_PACKET_BYTES) return null
        val flags = readUInt16(packet, 2)
        if ((flags and 0x8000) == 0) return null

        val qdcount = readUInt16(packet, 4)
        val ancount = readUInt16(packet, 6)
        val nscount = readUInt16(packet, 8)
        val arcount = readUInt16(packet, 10)
        if (qdcount > 64 || ancount > 256 || nscount > 64 || arcount > 256) return null

        var pos = 12
        for (i in 0 until qdcount) {
            val decoded = readName(packet, length, pos) ?: return null
            pos = decoded.second
            if (pos + 4 > length) return null
            pos += 4
        }

        val totalRecords = ancount + nscount + arcount
        if (totalRecords == 0) return null

        val ptrTargets = ArrayList<String>()
        val originalNames = LinkedHashMap<String, String>()
        val srvRecords = LinkedHashMap<String, Pair<Int, String>>()
        val txtRecords = LinkedHashMap<String, MutableMap<String, String>>()
        val aRecords = LinkedHashMap<String, String>()

        for (i in 0 until totalRecords) {
            val decodedName = readName(packet, length, pos) ?: return null
            val rrName = decodedName.first
            pos = decodedName.second
            if (pos + 10 > length) return null
            val rrType = readUInt16(packet, pos)
            val rdLen = readUInt16(packet, pos + 8)
            pos += 10
            if (pos + rdLen > length) return null
            val rdataEnd = pos + rdLen

            when (rrType) {
                TYPE_PTR -> {
                    val target = readName(packet, length, pos) ?: return null
                    if (target.second > rdataEnd) return null
                    if (rrName.equals(SERVICE_NAME, ignoreCase = true) && target.first.isNotEmpty()) {
                        ptrTargets.add(target.first)
                        originalNames.putIfAbsent(target.first.lowercase(), target.first)
                    }
                }
                TYPE_SRV -> {
                    if (rdLen < 6) return null
                    val srvPort = readUInt16(packet, pos + 4)
                    val target = readName(packet, length, pos + 6) ?: return null
                    if (target.second > rdataEnd) return null
                    val key = rrName.lowercase()
                    originalNames.putIfAbsent(key, rrName)
                    srvRecords[key] = srvPort to target.first
                }
                TYPE_TXT -> {
                    val key = rrName.lowercase()
                    originalNames.putIfAbsent(key, rrName)
                    val map = txtRecords.getOrPut(key) { LinkedHashMap() }
                    var cursor = pos
                    while (cursor < rdataEnd) {
                        val strLen = packet[cursor++].toInt() and 0xFF
                        if (cursor + strLen > rdataEnd) return null
                        if (strLen > 0) {
                            val entry = String(packet, cursor, strLen, Charsets.UTF_8)
                            val eq = entry.indexOf('=')
                            if (eq > 0) {
                                val k = entry.substring(0, eq).trim().lowercase()
                                val v = entry.substring(eq + 1)
                                map[k] = v
                            }
                        }
                        cursor += strLen
                    }
                }
                TYPE_A -> {
                    if (rdLen == 4) {
                        val ipv4 = "${packet[pos].toInt() and 0xFF}." +
                            "${packet[pos + 1].toInt() and 0xFF}." +
                            "${packet[pos + 2].toInt() and 0xFF}." +
                            "${packet[pos + 3].toInt() and 0xFF}"
                        val key = rrName.lowercase()
                        if (!aRecords.containsKey(key) || isUsableAddress(ipv4)) {
                            aRecords[key] = ipv4
                        }
                    }
                }
            }
            pos = rdataEnd
        }

        val instance = ptrTargets.firstOrNull { it.endsWith(SERVICE_INSTANCE_SUFFIX, ignoreCase = true) }
            ?: ptrTargets.firstOrNull()
            ?: txtRecords.keys.firstOrNull { it.endsWith(SERVICE_INSTANCE_SUFFIX, ignoreCase = true) }
                ?.let { originalNames[it] ?: it }
            ?: srvRecords.keys.firstOrNull { it.endsWith(SERVICE_INSTANCE_SUFFIX, ignoreCase = true) }
                ?.let { originalNames[it] ?: it }
            ?: return null

        val instanceKey = instance.lowercase()
        val txt = txtRecords[instanceKey] ?: emptyMap()
        val srv = srvRecords[instanceKey]

        val deviceId = txt["id"]?.trim().orEmpty()
        val fallbackName = instance.substringBefore(SERVICE_INSTANCE_SUFFIX).ifEmpty { instance }
        val name = txt["name"]?.trim()?.ifEmpty { fallbackName } ?: fallbackName
        val rawPin = txt["pin"]?.trim()?.lowercase().orEmpty()
        val certificatePin = if (FileTransferProtocol.isSha256Hex(rawPin)) rawPin else ""
        val version = txt["v"]?.trim().orEmpty()
        val cap = txt["cap"].orEmpty()
        val hasMetadataFirst = cap.split(',').any {
            it.trim().equals(FileTransferProtocol.CapabilityMetadataFirst, ignoreCase = true)
        }
        val v3 = (txt["v3"]?.trim() == "1") || hasMetadataFirst
        val port = srv?.first ?: 0
        val srvTarget = srv?.second.orEmpty()
        val aAddr = if (srvTarget.isNotEmpty()) aRecords[srvTarget.lowercase()].orEmpty() else ""
        val cleanSender = senderAddress.substringBefore('%').trim()
        val address = when {
            isUsableAddress(aAddr) -> aAddr
            isUsableAddress(cleanSender) -> cleanSender
            else -> ""
        }

        if (deviceId.isEmpty() || address.isEmpty() || port <= 0) return null
        return DecodedAnnouncement(
            instance = instance,
            deviceId = deviceId,
            name = name,
            address = address,
            port = port,
            certificatePin = certificatePin,
            version = version,
            v3 = v3
        )
    }

    private fun isUsableAddress(address: String): Boolean {
        val clean = address.substringBefore('%').trim()
        if (clean.isEmpty()) return false
        if (clean == "0.0.0.0" || clean == "::" || clean == "::1") return false
        if (clean.startsWith("127.") || clean.startsWith("169.254.")) return false
        if (clean.lowercase().startsWith("fe80:")) return false
        return FileTransferLocalNetworkPolicy.isAllowedLiteral(clean)
    }

    private inline fun writeRecordHeader(
        stream: ByteArrayOutputStream,
        name: String,
        type: Int,
        clazz: Int,
        ttl: Int,
        writeRdata: (ByteArrayOutputStream) -> Unit
    ) {
        writeName(stream, name)
        writeUInt16(stream, type)
        writeUInt16(stream, clazz)
        writeUInt32(stream, ttl.toLong())
        val rdata = ByteArrayOutputStream(128)
        writeRdata(rdata)
        val bytes = rdata.toByteArray()
        writeUInt16(stream, bytes.size)
        stream.write(bytes)
    }

    private fun writeName(stream: ByteArrayOutputStream, name: String) {
        val trimmed = name.trim('.')
        if (trimmed.isEmpty()) {
            stream.write(0)
            return
        }
        val labels = trimmed.split('.')
        var totalBytes = 1 // terminating root zero byte
        for (rawLabel in labels) {
            if (rawLabel.isEmpty()) continue
            var labelBytes = rawLabel.toByteArray(Charsets.UTF_8)
            if (labelBytes.size > MAX_LABEL_BYTES) {
                labelBytes = truncateUtf8Bytes(labelBytes, MAX_LABEL_BYTES)
            }
            if (labelBytes.isEmpty()) continue
            if (totalBytes + 1 + labelBytes.size > MAX_NAME_BYTES + 2) break
            stream.write(labelBytes.size)
            stream.write(labelBytes)
            totalBytes += 1 + labelBytes.size
        }
        stream.write(0)
    }

    private fun readName(data: ByteArray, limit: Int, startPos: Int): Pair<String, Int>? {
        val builder = StringBuilder()
        var cursor = startPos
        var nextPos = startPos
        var jumped = false
        var jumps = 0
        while (true) {
            if (cursor >= limit) return null
            val count = data[cursor].toInt() and 0xFF
            if (count == 0) {
                cursor++
                if (!jumped) nextPos = cursor
                break
            }
            if ((count and 0xC0) == 0xC0) {
                if (cursor + 1 >= limit) return null
                val pointer = ((count and 0x3F) shl 8) or (data[cursor + 1].toInt() and 0xFF)
                if (!jumped) nextPos = cursor + 2
                jumped = true
                jumps++
                if (jumps > MAX_POINTER_JUMPS || pointer >= limit) return null
                cursor = pointer
                continue
            }
            if ((count and 0xC0) != 0) return null
            cursor++
            if (cursor + count > limit) return null
            if (builder.isNotEmpty()) builder.append('.')
            builder.append(String(data, cursor, count, Charsets.UTF_8))
            cursor += count
            if (builder.length > MAX_NAME_BYTES + 2) return null
        }
        return builder.toString() to nextPos
    }

    private fun parseIpv4(ipv4: String?): ByteArray? {
        if (ipv4.isNullOrBlank()) return null
        val parts = ipv4.trim().split('.')
        if (parts.size != 4) return null
        val out = ByteArray(4)
        for (i in 0 until 4) {
            val part = parts[i]
            if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' }) return null
            val value = part.toIntOrNull() ?: return null
            if (value !in 0..255) return null
            out[i] = value.toByte()
        }
        return out
    }

    private fun truncateUtf8(value: String, maxBytes: Int): String {
        if (maxBytes <= 0 || value.isEmpty()) return ""
        val bytes = value.toByteArray(Charsets.UTF_8)
        if (bytes.size <= maxBytes) return value
        return String(truncateUtf8Bytes(bytes, maxBytes), Charsets.UTF_8)
    }

    private fun truncateUtf8Bytes(bytes: ByteArray, maxBytes: Int): ByteArray {
        if (bytes.size <= maxBytes) return bytes
        var len = maxBytes
        // Walk back past any UTF-8 continuation bytes (10xxxxxx) so we end on a character boundary.
        while (len > 0 && (bytes[len].toInt() and 0xC0) == 0x80) {
            len--
        }
        return bytes.copyOf(len)
    }

    private fun writeUInt16(stream: ByteArrayOutputStream, value: Int) {
        stream.write((value ushr 8) and 0xFF)
        stream.write(value and 0xFF)
    }

    private fun writeUInt32(stream: ByteArrayOutputStream, value: Long) {
        stream.write(((value ushr 24) and 0xFF).toInt())
        stream.write(((value ushr 16) and 0xFF).toInt())
        stream.write(((value ushr 8) and 0xFF).toInt())
        stream.write((value and 0xFF).toInt())
    }

    private fun readUInt16(data: ByteArray, offset: Int): Int =
        ((data[offset].toInt() and 0xFF) shl 8) or (data[offset + 1].toInt() and 0xFF)
}
