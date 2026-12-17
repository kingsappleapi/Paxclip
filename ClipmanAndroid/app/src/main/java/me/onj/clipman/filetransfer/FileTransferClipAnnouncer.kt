package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.GeneralSecurityException
import java.security.SecureRandom
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * The metadata-first half of `file-transfer/3` on the phone: it builds an announcement from staged
 * files and delivers it to one paired device.
 *
 * Nothing is read from disk here except names, sizes and modified times — the digest is computed
 * only for files the size policy would move automatically anyway, so offering a 900 MB video costs
 * one `stat` (ADR-0004). The receiver answers with `FILE_CLIP_META_ACK` and downloads afterwards
 * through [FileTransferPullServer]; no bytes move during the announcement.
 */
object FileTransferClipAnnouncer {
    private const val CONNECT_TIMEOUT_MILLIS = 10_000
    private val random = SecureRandom()

    /** One staged file plus the name the other device should see. */
    data class Source(val name: String, val file: File)

    data class Built(val meta: FileTransferClipMeta?, val error: String)

    data class Result(
        val succeeded: Boolean,
        val alreadyCached: Boolean,
        val reason: String,
        val message: String
    )

    /** A fresh 32-character lower-case hex clip identifier, the only spelling the contract accepts. */
    fun newClipId(): String {
        val bytes = ByteArray(16)
        random.nextBytes(bytes)
        return FileTransferProtocol.hex(bytes)
    }

    /**
     * Builds the announcement from staged files. Mirrors `FileTransferService.BuildClipMeta`: a
     * duplicate file name fails the whole selection, and a digest is added only when the file is
     * small enough to be cached automatically.
     */
    fun buildMeta(
        clipId: String,
        deviceId: String,
        sources: List<Source>,
        rules: FileTransferFilterRules = FileTransferFilterRules.DEFAULT,
        lifetimeMillis: Long = DEFAULT_LIFETIME_MILLIS,
        limits: FileTransferLimits = FileTransferLimits.DEFAULT,
        nowUnixMs: Long = FileTransferProtocol.nowUnixMs()
    ): Built {
        if (!FileTransferProtocol.isClipId(clipId)) {
            return Built(null, "clip_id_invalid")
        }
        if (sources.isEmpty()) return Built(null, "files_empty")
        val files = ArrayList<FileTransferClipFile>()
        val names = HashSet<String>()
        for (source in sources) {
            val file = source.file
            if (!file.isFile) return Built(null, "source_missing")
            val name = source.name.trim()
            if (name.isEmpty()) return Built(null, "name_invalid")
            if (!names.add(name.lowercase())) return Built(null, "duplicate_name")
            val size = file.length()
            val digest = if (rules.autoCacheMaxBytes > 0 && size <= rules.autoCacheMaxBytes) {
                val computed = FileTransferCache.digestOf(file)
                // A file that grew or shrank while it was hashed must not be announced at all.
                if (file.length() != size) return Built(null, "source_changed")
                computed
            } else {
                ""
            }
            val extension = FileTransferFilter.extensionOf(name)
            files.add(
                FileTransferClipFile(
                    entryIndex = files.size,
                    relativeName = name,
                    extension = extension,
                    mimeType = FileTransferMime.typeOf(extension),
                    size = size,
                    modifiedUnixMs = maxOf(0L, file.lastModified()),
                    sha256 = digest
                )
            )
        }
        if (files.isEmpty()) return Built(null, "files_empty")
        val meta = FileTransferClipMeta.fromSelection(
            clipId = clipId,
            sourceDeviceId = deviceId,
            mode = FileTransferClipMeta.MODE_ON_DEMAND,
            files = files,
            chunkSize = FileTransferProtocol.DefaultChunkSize,
            createdUnixMs = nowUnixMs,
            expiresUnixMs = nowUnixMs + maxOf(0L, lifetimeMillis)
        )
        val refusal = meta.validate(limits, nowUnixMs)
        if (refusal != null) return Built(null, refusal.reason)
        return Built(meta, "")
    }

    /**
     * Announces [meta] to one device. `listenPort` is this phone's listening port, so the receiver
     * can download without waiting for discovery to list the phone again.
     */
    fun announce(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedDeviceId: String,
        deviceId: String,
        deviceName: String,
        listenPort: Int,
        meta: FileTransferClipMeta
    ): Result {
        if (host.isBlank() || port <= 0) {
            return Result(false, false, "peer_unavailable", "peer_unavailable")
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

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    mode = FileTransferProtocol.ModeClipMeta,
                    deviceId = deviceId,
                    deviceName = deviceName,
                    transferId = meta.clipId,
                    listenPort = listenPort
                )
            )

            val ack = readControl(input, output, FileTransferProtocol.FrameHelloAck)
                ?: return Result(false, false, "peer_closed", Localization.t("The other device closed the connection before answering."))
            if (!FileTransferJson.getBool(ack, "ok", false)) {
                return Result(
                    false,
                    false,
                    FileTransferJson.getString(ack, "reason", "hello_rejected"),
                    FileTransferJson.getString(ack, "message")
                )
            }
            val ackId = FileTransferJson.getString(ack, "device_id")
            if (ackId.isNotEmpty() &&
                expectedDeviceId.isNotEmpty() &&
                !ackId.equals(expectedDeviceId, ignoreCase = true)
            ) {
                return Result(
                    false,
                    false,
                    "device_mismatch",
                    Localization.t("The device that answered is not the paired device Paxclip expected.")
                )
            }

            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameClipMeta, meta.toJson())
            val answer = readControl(input, output, FileTransferProtocol.FrameClipMetaAck)
                ?: return Result(false, false, "peer_closed", Localization.t("The other device did not confirm the clip."))
            if (!FileTransferJson.getBool(answer, "accepted", false)) {
                return Result(
                    false,
                    false,
                    FileTransferJson.getString(answer, "reason", "meta_rejected"),
                    FileTransferJson.getString(answer, "message")
                )
            }
            return Result(
                true,
                FileTransferJson.getBool(answer, "already_cached", false),
                "",
                ""
            )
        } catch (error: IllegalArgumentException) {
            return Result(false, false, "non_local_address", error.message ?: Localization.t("Only local network addresses are allowed."))
        } catch (error: GeneralSecurityException) {
            return Result(false, false, "tls_failed", error.message ?: "tls_failed")
        } catch (error: IOException) {
            return Result(false, false, "connection_failed", error.message ?: "connection_failed")
        } finally {
            runCatching { sslSocket?.close() }
            runCatching { rawSocket?.close() }
        }
    }

    private fun readControl(input: InputStream, output: OutputStream, expectedType: Int): Map<String, Any?>? {
        while (true) {
            val frame = FileTransferFrames.read(input) ?: return null
            when (frame.type) {
                FileTransferProtocol.FramePing -> FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FramePong,
                    "{}"
                )

                FileTransferProtocol.FramePong, FileTransferProtocol.FrameTaskStateUpdate -> continue
                expectedType -> return FileTransferJson.parseObject(frame.text)
                else -> return null
            }
        }
    }

    private fun configureProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }

    /** Seven days, matching the desktop default retention. */
    const val DEFAULT_LIFETIME_MILLIS = 7L * 24L * 60L * 60L * 1000L
}