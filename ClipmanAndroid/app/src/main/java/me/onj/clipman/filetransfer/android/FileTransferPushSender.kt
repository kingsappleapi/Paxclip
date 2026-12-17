package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.security.SecureRandom
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * Outbound `file-transfer/1` push client matching `src/FileTransferSession.cs:Send` and
 * `src/FileTransferReceiverSession.cs:Receive`.
 *
 * Kept free of `android.*` imports so JVM unit tests can exercise it directly against
 * [FileTransferListener].
 */
object FileTransferPushSender {
    private const val CONNECT_TIMEOUT_MILLIS = 10_000
    private const val TEXT_ENTRY_NAME = "Clipboard-text.txt"
    private val RESERVED_NAMES = setOf(
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
        "CONIN$", "CONOUT$"
    )
    private val random = SecureRandom()

    data class Result(
        val succeeded: Boolean,
        val reason: String = "",
        val message: String = ""
    )

    fun sendText(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedDeviceId: String,
        identity: FileTransferLocalIdentity,
        listenPort: Int,
        text: String
    ): Result {
        if (text.isEmpty()) {
            return Result(false, "text_empty", Localization.t("There is no text to send."))
        }
        val bytes = text.toByteArray(Charsets.UTF_8)
        val now = FileTransferProtocol.nowUnixMs()
        val transferId = random32Hex()
        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = identity.deviceId,
            sourceDeviceName = identity.deviceName,
            operation = FileTransferProtocol.OperationCopy,
            rootName = TEXT_ENTRY_NAME,
            layout = FileTransferProtocol.LayoutFlat,
            payload = FileTransferProtocol.PayloadText,
            totalFiles = 1,
            totalDirectories = 0,
            totalBytes = bytes.size.toLong(),
            chunkSize = FileTransferProtocol.DefaultChunkSize,
            createdUnixMs = now,
            expiresUnixMs = now + 24L * 3600L * 1000L
        ).apply {
            entries.add(
                FileTransferManifestEntry(
                    entryId = entryIdFor(TEXT_ENTRY_NAME),
                    relativePath = TEXT_ENTRY_NAME,
                    type = FileTransferProtocol.EntryFile,
                    size = bytes.size.toLong(),
                    sha256 = FileTransferProtocol.sha256Hex(bytes),
                    modifiedTime = now / 1000L
                )
            )
        }
        return sendManifestAndChunks(
            socketFactory = socketFactory,
            host = host,
            port = port,
            expectedDeviceId = expectedDeviceId,
            identity = identity,
            listenPort = listenPort,
            manifest = manifest,
            openStream = { ByteArrayInputStream(bytes) }
        )
    }

    /** One file in a push: the name the receiver sees, its size, digest and a way to read it. */
    class SendEntry(
        val name: String,
        val size: Long,
        val sha256Hex: String,
        val openStream: () -> InputStream
    )

    fun sendFile(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedDeviceId: String,
        identity: FileTransferLocalIdentity,
        listenPort: Int,
        fileName: String,
        fileSize: Long,
        sha256Hex: String,
        chunkSize: Int = FileTransferProtocol.DefaultChunkSize,
        openStream: () -> InputStream
    ): Result = sendFiles(
        socketFactory = socketFactory,
        host = host,
        port = port,
        expectedDeviceId = expectedDeviceId,
        identity = identity,
        listenPort = listenPort,
        files = listOf(SendEntry(fileName, fileSize, sha256Hex, openStream)),
        chunkSize = chunkSize
    )

    /**
     * Pushes a whole selection as one `file-transfer/1` manifest, so a multi-file pick arrives as a
     * single clipboard entry on the receiving device instead of one entry per file.
     */
    fun sendFiles(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedDeviceId: String,
        identity: FileTransferLocalIdentity,
        listenPort: Int,
        files: List<SendEntry>,
        chunkSize: Int = FileTransferProtocol.DefaultChunkSize
    ): Result {
        if (files.isEmpty()) {
            return Result(false, "files_empty", Localization.t("There is nothing to send."))
        }
        if (chunkSize < FileTransferProtocol.MinimumChunkSize || chunkSize > FileTransferProtocol.MaximumChunkSize) {
            return Result(false, "chunk_size_out_of_range", Localization.t("The chunk size is outside the supported range."))
        }
        val safeNames = ArrayList<String>(files.size)
        val digests = ArrayList<String>(files.size)
        for (entry in files) {
            if (entry.size < 0L) {
                return Result(false, "counters_invalid", Localization.t("The file size cannot be negative."))
            }
            val normalizedSha = entry.sha256Hex.trim().lowercase()
            if (!FileTransferProtocol.isSha256Hex(normalizedSha)) {
                return Result(false, "entry_hash_invalid", Localization.t("A 64-character SHA-256 digest is required."))
            }
            digests.add(normalizedSha)
            val safeName = sanitizeFileName(entry.name)
            FileTransferPathPolicy.validateRelativePath(safeName)?.let {
                return Result(false, it.reason, it.message)
            }
            FileTransferPathPolicy.validateRootName(safeName)?.let {
                return Result(false, it.reason, it.message)
            }
            safeNames.add(safeName)
        }
        if (safeNames.map { it.lowercase() }.toSet().size != safeNames.size) {
            return Result(
                false,
                "duplicate_name",
                Localization.t("Two selected files have the same name, so they cannot both stay in one clip.")
            )
        }

        val now = FileTransferProtocol.nowUnixMs()
        val transferId = random32Hex()
        val rootName = safeNames.first()
        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = identity.deviceId,
            sourceDeviceName = identity.deviceName,
            operation = FileTransferProtocol.OperationCopy,
            rootName = rootName,
            layout = FileTransferProtocol.LayoutFlat,
            payload = FileTransferProtocol.PayloadFiles,
            totalFiles = files.size,
            totalDirectories = 0,
            totalBytes = files.sumOf { it.size },
            chunkSize = chunkSize,
            createdUnixMs = now,
            expiresUnixMs = now + 24L * 3600L * 1000L
        )
        files.forEachIndexed { index, entry ->
            manifest.entries.add(
                FileTransferManifestEntry(
                    entryId = entryIdFor(safeNames[index]),
                    relativePath = safeNames[index],
                    type = FileTransferProtocol.EntryFile,
                    size = entry.size,
                    sha256 = digests[index],
                    modifiedTime = now / 1000L
                )
            )
        }
        return sendManifestAndChunks(
            socketFactory = socketFactory,
            host = host,
            port = port,
            expectedDeviceId = expectedDeviceId,
            identity = identity,
            listenPort = listenPort,
            manifest = manifest,
            openStream = { index -> files[index].openStream() }
        )
    }

    private fun sendManifestAndChunks(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedDeviceId: String,
        identity: FileTransferLocalIdentity,
        listenPort: Int,
        manifest: FileTransferManifest,
        openStream: (Int) -> InputStream
    ): Result {
        if (host.isBlank() || port <= 0) {
            return Result(false, "peer_unavailable", Localization.t("No reachable address was available for the receiving device."))
        }

        var rawSocket: Socket? = null
        var sslSocket: SSLSocket? = null
        try {
            val targetAddress = FileTransferLocalNetworkPolicy.resolveAllowedAddress(host)
            rawSocket = Socket()
            rawSocket.connect(InetSocketAddress(targetAddress, port), CONNECT_TIMEOUT_MILLIS)
            rawSocket.soTimeout = FileTransferProtocol.DefaultTimeoutMillis

            val ssl = socketFactory.createSocket(rawSocket, host, port, true) as SSLSocket
            sslSocket = ssl
            configureProtocols(ssl)
            ssl.soTimeout = FileTransferProtocol.DefaultTimeoutMillis
            ssl.startHandshake()

            val input = BufferedInputStream(ssl.inputStream)
            val output = BufferedOutputStream(ssl.outputStream)

            val helloMap = linkedMapOf<String, Any?>(
                "protocol" to FileTransferProtocol.ProtocolIdV1,
                "mode" to FileTransferProtocol.ModeTransfer,
                "device_id" to identity.deviceId,
                "device_name" to identity.deviceName,
                "transfer_id" to manifest.transferId
            )
            if (listenPort > 0) {
                helloMap["listen_port"] = listenPort
            }
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferJson.write(helloMap)
            )

            val (ack, ackError) = readControl(input, output, FileTransferProtocol.FrameHelloAck)
            if (ack == null) return ackError!!
            if (!FileTransferJson.getBool(ack, "ok", false)) {
                return Result(
                    false,
                    FileTransferJson.getString(ack, "reason", "hello_rejected"),
                    FileTransferJson.getString(ack, "message", Localization.t("The other device refused the connection."))
                )
            }
            val ackId = FileTransferJson.getString(ack, "device_id")
            if (ackId.isNotEmpty() &&
                expectedDeviceId.isNotEmpty() &&
                !ackId.equals(expectedDeviceId, ignoreCase = true)
            ) {
                return Result(
                    false,
                    "device_mismatch",
                    Localization.t("The device that answered is not the paired device Paxclip expected.")
                )
            }

            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())

            val (manifestResult, manifestError) = readControl(input, output, FileTransferProtocol.FrameManifestResult)
            if (manifestResult == null) return manifestError!!
            if (!FileTransferJson.getBool(manifestResult, "accepted", false)) {
                return Result(
                    false,
                    FileTransferJson.getString(manifestResult, "reason", "manifest_rejected"),
                    FileTransferJson.getString(manifestResult, "message", Localization.t("The other device refused this selection."))
                )
            }

            val receivedChunks = parseReceivedChunks(manifestResult)
            val buffer = ByteArray(manifest.chunkSize)
            val digest = MessageDigest.getInstance("SHA-256")

            for (entryIndex in manifest.entries.indices) {
                val entry = manifest.entries[entryIndex]
                val alreadyThere = receivedChunks[entryIndex] ?: emptySet<Int>()
                val chunkCount = manifest.chunkCount(entry)

                openStream(entryIndex).use { stream ->
                    for (chunkIndex in 0 until chunkCount) {
                        val length = manifest.chunkLength(entry, chunkIndex)
                        if (length > 0) {
                            readExactly(stream, buffer, length)
                        }
                        if (chunkIndex in alreadyThere) continue

                        digest.reset()
                        if (length > 0) {
                            digest.update(buffer, 0, length)
                        }
                        val sha256 = digest.digest()

                        FileTransferFrames.writeChunk(output, entryIndex, chunkIndex, sha256, buffer, length)

                        val (chunkReply, chunkError) = readControl(input, output, FileTransferProtocol.FrameChunkResult)
                        if (chunkReply == null) return chunkError!!
                        if (!FileTransferJson.getBool(chunkReply, "ok", false)) {
                            return Result(
                                false,
                                FileTransferJson.getString(chunkReply, "reason", "chunk_rejected"),
                                FileTransferJson.getString(chunkReply, "message", Localization.t("The other device rejected a file chunk."))
                            )
                        }
                    }
                }

                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameEntryComplete,
                    FileTransferJson.write(linkedMapOf<String, Any?>("entry" to entryIndex, "ok" to true))
                )

                val (entryDone, entryError) = readControl(input, output, FileTransferProtocol.FrameEntryComplete)
                if (entryDone == null) return entryError!!
                if (!FileTransferJson.getBool(entryDone, "ok", false)) {
                    return Result(
                        false,
                        FileTransferJson.getString(entryDone, "reason", "entry_rejected"),
                        FileTransferJson.getString(entryDone, "message", Localization.t("The sent file failed its check on the other device."))
                    )
                }
            }

            return waitForFinalState(input, output)
        } catch (ex: IllegalArgumentException) {
            return Result(
                false,
                "non_local_address",
                ex.message ?: Localization.t("Only local network addresses are allowed.")
            )
        } catch (ex: SSLException) {
            return Result(
                false,
                "tls_failed",
                Localization.format("The other device refused the secure connection ({0}).", ex.message ?: ex.javaClass.simpleName)
            )
        } catch (ex: IOException) {
            return Result(
                false,
                "connection_failed",
                Localization.format("The transfer could not finish: {0}", ex.message ?: ex.javaClass.simpleName)
            )
        } catch (ex: FileTransferJson.Invalid) {
            return Result(
                false,
                "protocol_invalid",
                ex.message ?: Localization.t("The other device sent an unreadable message.")
            )
        } catch (ex: GeneralSecurityException) {
            return Result(
                false,
                "tls_failed",
                ex.message ?: Localization.t("The secure connection could not be established.")
            )
        } finally {
            runCatching { sslSocket?.close() }
            runCatching { rawSocket?.close() }
        }
    }

    private fun readControl(
        input: InputStream,
        output: OutputStream,
        expectedType: Int
    ): Pair<Map<String, Any?>?, Result?> {
        while (true) {
            val frame = FileTransferFrames.read(input)
                ?: return null to Result(
                    false,
                    "peer_closed",
                    Localization.t("The other device closed the connection before the transfer finished.")
                )
            when (frame.type) {
                FileTransferProtocol.FramePing -> {
                    FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                }
                FileTransferProtocol.FramePong -> Unit
                FileTransferProtocol.FrameError -> {
                    val error = FileTransferJson.parseObject(frame.text)
                    return null to Result(
                        false,
                        FileTransferJson.getString(error, "reason", "peer_error"),
                        FileTransferJson.getString(error, "message", Localization.t("The other device reported a problem."))
                    )
                }
                FileTransferProtocol.FrameCancel -> {
                    return null to Result(
                        false,
                        "cancelled_by_peer",
                        Localization.t("The other device cancelled the transfer.")
                    )
                }
                FileTransferProtocol.FrameTaskStateUpdate -> {
                    if (expectedType == FileTransferProtocol.FrameTaskStateUpdate) {
                        return FileTransferJson.parseObject(frame.text) to null
                    }
                }
                expectedType -> {
                    return FileTransferJson.parseObject(frame.text) to null
                }
                else -> {
                    return null to Result(
                        false,
                        "unexpected_frame",
                        Localization.t("The other device sent a message this version did not expect.")
                    )
                }
            }
        }
    }

    private fun waitForFinalState(input: InputStream, output: OutputStream): Result {
        while (true) {
            val frame = FileTransferFrames.read(input)
                ?: return Result(
                    false,
                    "peer_closed",
                    Localization.t("The other device closed the connection before confirming the transfer.")
                )
            when (frame.type) {
                FileTransferProtocol.FramePing -> {
                    FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                }
                FileTransferProtocol.FramePong -> Unit
                FileTransferProtocol.FrameError -> {
                    val error = FileTransferJson.parseObject(frame.text)
                    return Result(
                        false,
                        FileTransferJson.getString(error, "reason", "peer_error"),
                        FileTransferJson.getString(error, "message", Localization.t("The other device reported a problem."))
                    )
                }
                FileTransferProtocol.FrameCancel -> {
                    return Result(false, "cancelled_by_peer", Localization.t("The other device cancelled the transfer."))
                }
                FileTransferProtocol.FrameTaskStateUpdate -> {
                    val update = FileTransferJson.parseObject(frame.text)
                    when (FileTransferJson.getString(update, "state").uppercase()) {
                        "COMPLETED", "CLIPBOARD_READY" -> return Result(true)
                        "FAILED" -> return Result(
                            false,
                            FileTransferJson.getString(update, "reason", "not_completed"),
                            FileTransferJson.getString(update, "message", Localization.t("The other device could not finish the transfer."))
                        )
                        "CANCELLED" -> return Result(
                            false,
                            "cancelled_by_peer",
                            Localization.t("The other device cancelled the transfer.")
                        )
                        "EXPIRED" -> return Result(
                            false,
                            "expired",
                            Localization.t("The transfer expired before it finished.")
                        )
                    }
                }
                else -> return Result(
                    false,
                    "unexpected_frame",
                    Localization.t("The other device sent a message this version did not expect.")
                )
            }
        }
    }

    private fun parseReceivedChunks(manifestResult: Map<String, Any?>): Map<Int, Set<Int>> {
        val result = HashMap<Int, MutableSet<Int>>()
        for (item in FileTransferJson.getArray(manifestResult, "received")) {
            @Suppress("UNCHECKED_CAST")
            val obj = item as? Map<String, Any?> ?: continue
            val entryIndex = FileTransferJson.getInt(obj, "entry", -1)
            if (entryIndex < 0) continue
            val set = result.getOrPut(entryIndex) { HashSet() }
            for (rawChunk in FileTransferJson.getArray(obj, "chunks")) {
                val idx = when (rawChunk) {
                    is Number -> rawChunk.toInt()
                    else -> continue
                }
                if (idx >= 0) set.add(idx)
            }
        }
        return result
    }

    private fun readExactly(stream: InputStream, target: ByteArray, length: Int) {
        var offset = 0
        while (offset < length) {
            val count = stream.read(target, offset, length - offset)
            if (count <= 0) {
                throw EOFException(Localization.t("The source stream ended before the expected file size."))
            }
            offset += count
        }
    }

    private fun random32Hex(): String {
        val bytes = ByteArray(16)
        random.nextBytes(bytes)
        return FileTransferProtocol.hex(bytes)
    }

    private fun entryIdFor(relativePath: String): String =
        FileTransferProtocol.sha256Hex("entry/1\u001f$relativePath".toByteArray(Charsets.UTF_8)).substring(0, 32)

    private fun sanitizeFileName(rawName: String): String {
        val base = rawName.substringAfterLast('/').substringAfterLast('\\').trim()
        val illegal = "<>:\"|?*\\/"
        val sb = StringBuilder(base.length)
        for (ch in base) {
            sb.append(if (ch.code < 0x20 || ch.code == 0x7F || illegal.indexOf(ch) >= 0) '_' else ch)
        }
        var cleaned = sb.toString().trim().trimEnd('.', ' ')
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            cleaned = "file.bin"
        }
        val stem = cleaned.substringBefore('.', cleaned).trimEnd(' ').uppercase()
        if (stem in RESERVED_NAMES) {
            cleaned = "_$cleaned"
        }
        if (cleaned.toByteArray(Charsets.UTF_8).size > 255) {
            val bytes = cleaned.toByteArray(Charsets.UTF_8)
            var len = 255
            while (len > 0 && (bytes[len].toInt() and 0xC0) == 0x80) len--
            cleaned = String(bytes, 0, len, Charsets.UTF_8).trimEnd('.', ' ').ifEmpty { "file.bin" }
        }
        return cleaned
    }

    private fun configureProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }
}
