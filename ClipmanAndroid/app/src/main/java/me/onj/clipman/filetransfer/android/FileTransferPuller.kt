package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.InetSocketAddress
import java.net.Socket
import java.security.MessageDigest
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * Pulls an announced clip from a paired device over the LAN, using the frozen `file-transfer/3`
 * frames: `HELLO(mode=pull)`, `CHUNK_REQUEST` with up to 64 chunks, `CHUNK_DATA`, `ENTRY_COMPLETE`
 * (`{"entry": idx, "verify": true}`), and `ENTRY_COMPLETE` confirmation with whole-file `sha256`.
 *
 * The part file keeps any aligned prefix on disk, so an interrupted download resumes from the
 * aligned chunk boundary, and each file is only committed once both its per-chunk digests and
 * whole-file SHA-256 match.
 */
class FileTransferPuller(
    private val cache: FileTransferCache,
    private val limits: FileTransferLimits = FileTransferLimits.DEFAULT
) {
    data class Result(
        val succeeded: Boolean,
        val reason: String,
        val message: String,
        val cachedPaths: List<String>
    )

    private sealed class ControlOutcome {
        data class Received(val frame: FileTransferFrame) : ControlOutcome()
        data class Failed(val reason: String, val message: String) : ControlOutcome()
    }

    fun pull(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        deviceId: String,
        deviceName: String,
        meta: FileTransferClipMeta,
        onProgress: (received: Long, total: Long) -> Unit = { _, _ -> }
    ): Result {
        val refusal = meta.validate(limits, FileTransferProtocol.nowUnixMs())
        if (refusal != null) return Result(false, refusal.reason, refusal.message, emptyList())

        var socket: Socket? = null
        val cached = ArrayList<String>()
        try {
            val targetAddress = FileTransferLocalNetworkPolicy.resolveAllowedAddress(host)
            socket = Socket()
            socket.connect(InetSocketAddress(targetAddress, port), CONNECT_TIMEOUT_MILLIS)
            socket.soTimeout = READ_TIMEOUT_MILLIS
            val ssl = socketFactory.createSocket(socket, host, port, true) as SSLSocket
            configureProtocols(ssl)
            ssl.startHandshake()

            val output = BufferedOutputStream(ssl.outputStream)
            val input = BufferedInputStream(ssl.inputStream)

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    FileTransferProtocol.ModePull,
                    deviceId,
                    deviceName,
                    meta.clipId
                )
            )

            val ackFrame = when (val ackOutcome = readControlFrame(
                input = input,
                output = output,
                expectedType = FileTransferProtocol.FrameHelloAck,
                closedReason = "peer_closed",
                closedMessage = Localization.t("The other device closed the connection before answering.")
            )) {
                is ControlOutcome.Failed -> return Result(false, ackOutcome.reason, ackOutcome.message, emptyList())
                is ControlOutcome.Received -> ackOutcome.frame
            }

            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            if (!FileTransferJson.getBool(ackJson, "ok", false)) {
                return Result(
                    false,
                    FileTransferJson.getString(ackJson, "reason", "hello_rejected"),
                    FileTransferJson.getString(ackJson, "message", Localization.t("The other device refused the download.")),
                    emptyList()
                )
            }

            var completedBytes = 0L
            for ((entryIndex, file) in meta.files.withIndex()) {
                val part = cache.partFile(meta.clipId, entryIndex)
                part.parentFile?.mkdirs()

                val chunkSize = meta.chunkSize
                val chunkCount = if (file.size <= 0L) 1 else ((file.size + chunkSize - 1L) / chunkSize).toInt()
                var next = 0
                if (part.isFile) {
                    val alignedChunks = minOf(chunkCount, (part.length() / chunkSize).toInt())
                    val alignedBytes = alignedChunks.toLong() * chunkSize
                    if (part.length() != alignedBytes) {
                        RandomAccessFile(part, "rw").use { it.setLength(alignedBytes) }
                    }
                    next = alignedChunks
                    if (next > 0) {
                        onProgress(completedBytes + minOf(file.size, next.toLong() * chunkSize), meta.totalBytes)
                    }
                }

                while (next < chunkCount) {
                    val count = minOf(FileTransferProtocol.PullRequestMaximumChunks, chunkCount - next)
                    FileTransferFrames.writeJson(
                        output,
                        FileTransferProtocol.FrameChunkRequest,
                        FileTransferJson.write(
                            linkedMapOf(
                                "transfer_id" to meta.clipId,
                                "entry_index" to entryIndex,
                                "from_chunk" to next,
                                "count" to count
                            )
                        )
                    )

                    var receivedInBatch = 0
                    while (receivedInBatch < count) {
                        val frame = FileTransferFrames.read(input)
                            ?: return Result(
                                false,
                                "sender_disconnected",
                                Localization.t("The other device disconnected part way through the download."),
                                cached
                            )
                        when (frame.type) {
                            FileTransferProtocol.FramePing -> {
                                FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                                continue
                            }
                            FileTransferProtocol.FramePong,
                            FileTransferProtocol.FrameTaskStateUpdate -> continue

                            FileTransferProtocol.FrameCancel -> {
                                return Result(
                                    false,
                                    "cancelled_by_peer",
                                    Localization.t("The other device stopped the download."),
                                    cached
                                )
                            }
                            FileTransferProtocol.FrameError -> {
                                val error = FileTransferJson.parseObject(frame.text)
                                return Result(
                                    false,
                                    FileTransferJson.getString(error, "reason", "transfer_failed"),
                                    FileTransferJson.getString(error, "message", Localization.t("The transfer stopped.")),
                                    cached
                                )
                            }
                            FileTransferProtocol.FrameChunkData -> {
                                val chunk = FileTransferFrames.parseChunk(frame)
                                val expectedChunkIndex = next + receivedInBatch
                                if (chunk == null ||
                                    chunk.entryIndex != entryIndex ||
                                    chunk.chunkIndex != expectedChunkIndex
                                ) {
                                    return Result(
                                        false,
                                        "unexpected_chunk",
                                        Localization.t("The other device sent an unexpected file chunk."),
                                        cached
                                    )
                                }
                                val expectedLength = expectedChunkLength(file.size, chunkSize, chunk.chunkIndex)
                                if (chunk.length != expectedLength) {
                                    return Result(
                                        false,
                                        "chunk_length_mismatch",
                                        Localization.t("A received chunk had an unexpected length."),
                                        cached
                                    )
                                }
                                val actualSha = MessageDigest.getInstance("SHA-256").digest(chunk.data)
                                if (!FileTransferCrypto.constantTimeEquals(chunk.sha256, actualSha)) {
                                    return Result(
                                        false,
                                        "chunk_digest_mismatch",
                                        Localization.t("A received chunk failed its own digest check."),
                                        cached
                                    )
                                }
                                RandomAccessFile(part, "rw").use { raf ->
                                    raf.seek(chunk.chunkIndex.toLong() * chunkSize)
                                    if (chunk.data.isNotEmpty()) raf.write(chunk.data)
                                }
                                receivedInBatch++
                                onProgress(
                                    completedBytes + minOf(file.size, (next + receivedInBatch).toLong() * chunkSize),
                                    meta.totalBytes
                                )
                            }
                            else -> return Result(
                                false,
                                "unexpected_frame",
                                Localization.t("The other device sent a message this version did not expect."),
                                cached
                            )
                        }
                    }
                    next += count
                }

                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameEntryComplete,
                    FileTransferJson.write(
                        linkedMapOf<String, Any?>(
                            "entry" to entryIndex,
                            "verify" to true
                        )
                    )
                )

                val verdictFrame = when (val verdictOutcome = readControlFrame(
                    input = input,
                    output = output,
                    expectedType = FileTransferProtocol.FrameEntryComplete,
                    closedReason = "sender_disconnected",
                    closedMessage = Localization.t("The other device closed the connection before verifying the file.")
                )) {
                    is ControlOutcome.Failed -> return Result(false, verdictOutcome.reason, verdictOutcome.message, cached)
                    is ControlOutcome.Received -> verdictOutcome.frame
                }

                val conf = FileTransferJson.parseObject(verdictFrame.text)
                if (!FileTransferJson.getBool(conf, "ok", false)) {
                    return Result(
                        false,
                        FileTransferJson.getString(conf, "reason", "entry_rejected"),
                        FileTransferJson.getString(conf, "message", Localization.t("The other device did not accept the received file.")),
                        cached
                    )
                }

                val senderSha = FileTransferJson.getString(conf, "sha256")
                if (!FileTransferProtocol.isSha256Hex(senderSha) || (file.hasHash && senderSha != file.sha256)) {
                    part.delete()
                    return Result(
                        false,
                        "file_digest_mismatch",
                        Localization.t("The received file digest did not match the announcement."),
                        cached
                    )
                }

                if (!part.isFile || part.length() != file.size) {
                    part.delete()
                    return Result(
                        false,
                        "file_size_mismatch",
                        Localization.t("The received file size did not match the announcement."),
                        cached
                    )
                }

                val committed = try {
                    cache.commitFile(meta.clipId, entryIndex, file.relativeName, part, senderSha)
                } catch (_: IllegalStateException) {
                    part.delete()
                    return Result(
                        false,
                        "file_digest_mismatch",
                        Localization.t("The received file failed its whole-file checksum check."),
                        cached
                    )
                }
                part.delete()
                cached.add(committed.path)
                completedBytes += file.size
            }

            return Result(true, "", Localization.t("The files are downloaded."), cached)
        } catch (error: IllegalArgumentException) {
            return Result(false, "non_local_address", error.message ?: Localization.t("Only local network addresses are allowed."), cached)
        } catch (error: IOException) {
            return Result(false, "connection_failed", Localization.format("The download could not finish: {0}", error.message), cached)
        } catch (_: FileTransferJson.Invalid) {
            return Result(false, "protocol_invalid", Localization.t("The other device sent a malformed message."), cached)
        } finally {
            try {
                socket?.close()
            } catch (_: IOException) {
                // Closing a broken socket is best effort.
            }
        }
    }

    private fun readControlFrame(
        input: InputStream,
        output: OutputStream,
        expectedType: Int,
        closedReason: String,
        closedMessage: String
    ): ControlOutcome {
        while (true) {
            val frame = FileTransferFrames.read(input)
                ?: return ControlOutcome.Failed(closedReason, closedMessage)
            when (frame.type) {
                FileTransferProtocol.FramePing -> {
                    FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                }
                FileTransferProtocol.FramePong -> Unit
                FileTransferProtocol.FrameTaskStateUpdate -> {
                    if (expectedType == FileTransferProtocol.FrameTaskStateUpdate) {
                        return ControlOutcome.Received(frame)
                    }
                }
                FileTransferProtocol.FrameCancel -> {
                    return ControlOutcome.Failed("cancelled_by_peer", Localization.t("The other device stopped the download."))
                }
                FileTransferProtocol.FrameError -> {
                    val error = FileTransferJson.parseObject(frame.text)
                    return ControlOutcome.Failed(
                        FileTransferJson.getString(error, "reason", "transfer_failed"),
                        FileTransferJson.getString(error, "message", Localization.t("The transfer stopped."))
                    )
                }
                expectedType -> return ControlOutcome.Received(frame)
                else -> {
                    return ControlOutcome.Failed(
                        "unexpected_frame",
                        Localization.t("The other device sent a message this version did not expect.")
                    )
                }
            }
        }
    }

    private fun expectedChunkLength(fileSize: Long, chunkSize: Int, chunkIndex: Int): Int {
        if (fileSize <= 0L) return 0
        val offset = chunkIndex.toLong() * chunkSize
        val remaining = fileSize - offset
        if (remaining <= 0L) return 0
        return minOf(chunkSize.toLong(), remaining).toInt()
    }

    private fun configureProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }

    companion object {
        private const val CONNECT_TIMEOUT_MILLIS = 30_000
        private const val READ_TIMEOUT_MILLIS = 30_000
    }
}
