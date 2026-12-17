package me.onj.clipman.filetransfer

import me.onj.clipman.Localization

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest

/**
 * Serves a clip this phone announced earlier, so the desktop can download it on demand
 * (`file-transfer/3` pull session, see `docs/file-transfer/12-file-transfer-3-contract-freeze.md`).
 *
 * Only the ranges the receiver asks for are read, the source is re-checked before every range, and
 * the whole-file digest is reported once the receiver says it has every chunk. This mirrors
 * `src/FileTransferPullServer.cs` reason-for-reason; the receiver refuses to keep anything when a
 * reason comes back.
 *
 * Uses `java.io` and JCA only, so the rules can be tested on a plain JVM.
 */
object FileTransferPullServer {
    /** States written on the wire; the spelling matches the desktop enumeration. */
    const val STATE_TRANSFERRING = "TRANSFERRING"
    const val STATE_COMPLETED = "COMPLETED"
    const val STATE_FAILED = "FAILED"
    const val STATE_CANCELLED = "CANCELLED"
    const val STATE_EXPIRED = "EXPIRED"

    private const val MODIFIED_TIME_TOLERANCE_SECONDS = 2L

    data class Result(
        val succeeded: Boolean,
        val cancelled: Boolean,
        val state: String,
        val reason: String,
        val message: String,
        val bytesSent: Long,
        val entriesVerified: Int,
        val peerDeviceId: String,
        val peerName: String,
        val clipId: String
    )

    /**
     * Runs one pull session. The greeting acknowledgement is the caller's job, exactly as on the
     * desktop: the requester waits for `HELLO_ACK` before it asks for a single chunk.
     */
    fun serve(
        input: InputStream,
        output: OutputStream,
        hello: Map<String, Any?>,
        outbox: FileTransferOutboxStore?,
        onProgress: (bytesSent: Long) -> Unit = {}
    ): Result {
        val peerDeviceId = FileTransferJson.getString(hello, "device_id")
        val peerName = FileTransferJson.getString(hello, "device_name")
        val transferId = FileTransferJson.getString(hello, "transfer_id")
        if (hello.isEmpty()) {
            writeError(output, "hello_missing", Localization.t("The other device did not identify itself."))
            writeState(output, "", STATE_FAILED, "hello_missing", Localization.t("The other device did not identify itself."))
            return failed("hello_missing", Localization.t("The other device did not identify itself."), peerDeviceId, peerName, transferId)
        }
        if (FileTransferJson.getString(hello, "mode") != FileTransferProtocol.ModePull) {
            writeError(output, "mode_not_supported", Localization.t("This device only serves announced clips in pull mode."))
            writeState(
                output,
                transferId,
                STATE_FAILED,
                "mode_not_supported",
                Localization.t("This device only serves announced clips in pull mode.")
            )
            return failed(
                "mode_not_supported",
                Localization.t("This device only serves announced clips in pull mode."),
                peerDeviceId,
                peerName,
                transferId
            )
        }

        val record = outbox?.find(transferId)
        if (record == null) {
            val message = Localization.t("This device no longer offers that clip.")
            // Both an ERROR and a state notice go out: the desktop reports the former straight away,
            // and a peer that only watches states still sees why the clip is gone.
            writeError(output, "clip_unknown", message)
            writeState(output, transferId, STATE_FAILED, "clip_unknown", message)
            return failed("clip_unknown", message, peerDeviceId, peerName, transferId)
        }
        if (record.isExpired()) {
            val message = Localization.t("That clip is past its lifetime.")
            writeError(output, "clip_expired", message)
            writeState(output, transferId, STATE_EXPIRED, "clip_expired", message)
            return failed("clip_expired", message, peerDeviceId, peerName, transferId).copy(state = STATE_EXPIRED)
        }
        val meta = record.meta()
        if (meta == null) {
            val message = Localization.t("This device cannot read the announcement it stored.")
            writeError(output, "clip_unreadable", message)
            writeState(output, transferId, STATE_FAILED, "clip_unreadable", message)
            return failed("clip_unreadable", message, peerDeviceId, peerName, transferId)
        }

        var bytesSent = 0L
        val verified = HashSet<Int>()
        try {
            writeState(output, meta.clipId, STATE_TRANSFERRING, "", "")
            while (true) {
                val frame = FileTransferFrames.read(input)
                if (frame == null) {
                    val message = Localization.t("The other device closed the connection before the clip finished.")
                    return Result(
                        succeeded = false,
                        cancelled = false,
                        state = "PAUSED",
                        reason = "peer_closed",
                        message = message,
                        bytesSent = bytesSent,
                        entriesVerified = verified.size,
                        peerDeviceId = peerDeviceId,
                        peerName = peerName,
                        clipId = meta.clipId
                    )
                }
                when (frame.type) {
                    FileTransferProtocol.FramePing -> {
                        FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                        continue
                    }

                    FileTransferProtocol.FramePong, FileTransferProtocol.FrameTaskStateUpdate -> continue

                    FileTransferProtocol.FrameCancel -> {
                        val message = "The other device stopped the download."
                        writeState(output, meta.clipId, STATE_CANCELLED, "cancelled_by_peer", message)
                        return Result(
                            succeeded = false,
                            cancelled = true,
                            state = STATE_CANCELLED,
                            reason = "cancelled_by_peer",
                            message = message,
                            bytesSent = bytesSent,
                            entriesVerified = verified.size,
                            peerDeviceId = peerDeviceId,
                            peerName = peerName,
                            clipId = meta.clipId
                        )
                    }

                    FileTransferProtocol.FrameChunkRequest -> {
                        val request = try {
                            FileTransferJson.parseObject(frame.text)
                        } catch (_: FileTransferJson.Invalid) {
                            return refuse(
                                output, meta.clipId, "chunk_request_malformed",
                                Localization.t("A download request could not be read."), bytesSent, verified,
                                peerDeviceId, peerName
                            )
                        }
                        val problem = validateRequest(request, meta)
                        if (problem != null) {
                            return refuse(
                                output, meta.clipId, problem.first, problem.second, bytesSent, verified,
                                peerDeviceId, peerName
                            )
                        }
                        val entryIndex = FileTransferJson.getInt(request, "entry_index", 0)
                        val fromChunk = FileTransferJson.getInt(request, "from_chunk", 0)
                        val count = minOf(
                            FileTransferJson.getInt(request, "count", 1),
                            FileTransferProtocol.PullRequestMaximumChunks
                        )
                        val served = serveRange(output, meta, record, entryIndex, fromChunk, count)
                        if (served.reason.isNotEmpty()) {
                            return refuse(
                                output, meta.clipId, served.reason, served.message, bytesSent, verified,
                                peerDeviceId, peerName
                            )
                        }
                        bytesSent += served.bytes
                        onProgress(bytesSent)
                        continue
                    }

                    FileTransferProtocol.FrameEntryComplete -> {
                        val request = try {
                            FileTransferJson.parseObject(frame.text)
                        } catch (_: FileTransferJson.Invalid) {
                            writeError(output, "entry_malformed", Localization.t("A file completion message could not be read."))
                            return failed(
                                "entry_malformed",
                                Localization.t("A file completion message could not be read."),
                                peerDeviceId, peerName, meta.clipId
                            ).copy(bytesSent = bytesSent, entriesVerified = verified.size)
                        }
                        val entryIndex = FileTransferJson.getInt(request, "entry", -1)
                        if (entryIndex < 0 || entryIndex >= meta.files.size) {
                            val message = Localization.t("The other device finished a file that is not in the clip.")
                            FileTransferFrames.writeJson(
                                output,
                                FileTransferProtocol.FrameEntryComplete,
                                FileTransferJson.write(
                                    linkedMapOf<String, Any?>(
                                        "entry" to entryIndex,
                                        "ok" to false,
                                        "reason" to "entry_out_of_range",
                                        "message" to message
                                    )
                                )
                            )
                            writeState(output, meta.clipId, STATE_FAILED, "entry_out_of_range", message)
                            return failed(
                                "entry_out_of_range", message, peerDeviceId, peerName, meta.clipId
                            ).copy(bytesSent = bytesSent, entriesVerified = verified.size)
                        }
                        val source = record.sourcePathFor(entryIndex)
                        val verifiedSource = verifySource(meta, entryIndex, source)
                        if (verifiedSource.reason.isNotEmpty()) {
                            FileTransferFrames.writeJson(
                                output,
                                FileTransferProtocol.FrameEntryComplete,
                                FileTransferJson.write(
                                    linkedMapOf<String, Any?>(
                                        "entry" to entryIndex,
                                        "ok" to false,
                                        "reason" to verifiedSource.reason,
                                        "message" to verifiedSource.message
                                    )
                                )
                            )
                            writeState(
                                output, meta.clipId, STATE_FAILED, verifiedSource.reason, verifiedSource.message
                            )
                            return failed(
                                verifiedSource.reason, verifiedSource.message, peerDeviceId, peerName, meta.clipId
                            ).copy(bytesSent = bytesSent, entriesVerified = verified.size)
                        }
                        FileTransferFrames.writeJson(
                            output,
                            FileTransferProtocol.FrameEntryComplete,
                            FileTransferJson.write(
                                linkedMapOf<String, Any?>(
                                    "entry" to entryIndex,
                                    "ok" to true,
                                    "sha256" to verifiedSource.sha256,
                                    "size" to meta.files[entryIndex].size
                                )
                            )
                        )
                        verified.add(entryIndex)
                        if (verified.size >= meta.files.size) {
                            writeState(output, meta.clipId, STATE_COMPLETED, "", "")
                            return Result(
                                succeeded = true,
                                cancelled = false,
                                state = STATE_COMPLETED,
                                reason = "",
                                message = "",
                                bytesSent = bytesSent,
                                entriesVerified = verified.size,
                                peerDeviceId = peerDeviceId,
                                peerName = peerName,
                                clipId = meta.clipId
                            )
                        }
                        continue
                    }

                    else -> {
                        val message = "The other device sent an unexpected message."
                        writeError(output, "unexpected_frame", message)
                        writeState(output, meta.clipId, STATE_FAILED, "unexpected_frame", message)
                        return failed(
                            "unexpected_frame", message, peerDeviceId, peerName, meta.clipId
                        ).copy(bytesSent = bytesSent, entriesVerified = verified.size)
                    }
                }
            }
        } catch (error: IOException) {
            return failed(
                "connection_failed",
                Localization.format("Serving the clip failed: {0}", error.message ?: error.javaClass.simpleName),
                peerDeviceId, peerName, meta.clipId
            ).copy(bytesSent = bytesSent, entriesVerified = verified.size)
        } catch (_: FileTransferJson.Invalid) {
            return failed("protocol_invalid", "protocol_invalid", peerDeviceId, peerName, meta.clipId)
                .copy(bytesSent = bytesSent, entriesVerified = verified.size)
        }
    }

    /** Reads one range request; a single reply can never exceed the frozen 64-chunk window. */
    internal fun validateRequest(request: Map<String, Any?>, meta: FileTransferClipMeta): Pair<String, String>? {
        val transferId = FileTransferJson.getString(request, "transfer_id", "")
        if (transferId != meta.clipId) {
            return "clip_mismatch" to Localization.t("A download request named a different clip.")
        }
        val entryIndex = FileTransferJson.getInt(request, "entry_index", -1)
        if (entryIndex < 0 || entryIndex >= meta.files.size) {
            return "entry_out_of_range" to Localization.t("A download request named a file that is not in the clip.")
        }
        val fromChunk = FileTransferJson.getInt(request, "from_chunk", -1)
        val count = FileTransferJson.getInt(request, "count", 0)
        if (fromChunk < 0 || count <= 0 || count > FileTransferProtocol.PullRequestMaximumChunks) {
            return "chunk_request_invalid" to Localization.t("A download request asked for an unusable range.")
        }
        return null
    }

    private class ServedRange(val bytes: Long, val reason: String, val message: String)

    private fun serveRange(
        output: OutputStream,
        meta: FileTransferClipMeta,
        record: FileTransferOutboxStore.Record,
        entryIndex: Int,
        fromChunk: Int,
        count: Int
    ): ServedRange {
        val file = meta.files[entryIndex]
        val chunkSize = if (meta.chunkSize <= 0) FileTransferProtocol.DefaultChunkSize else meta.chunkSize
        val chunkCount = if (file.size <= 0L) 1 else (((file.size + chunkSize - 1L) / chunkSize)).toInt()
        if (fromChunk >= chunkCount) {
            return ServedRange(
                0L,
                "chunk_out_of_range",
                Localization.t("A download request asked for a chunk past the end of the file.")
            )
        }
        val sourcePath = record.sourcePathFor(entryIndex)
        if (sourcePath.isNullOrEmpty()) {
            return ServedRange(
                0L,
                "source_missing",
                Localization.t("The file this clip offered is no longer on the sending device.")
            )
        }
        val source = File(sourcePath)
        if (!source.isFile) {
            return ServedRange(
                0L,
                "source_missing",
                Localization.t("The file this clip offered is no longer on the sending device.")
            )
        }
        if (source.length() != file.size || isModifiedTimeAwayFrom(file.modifiedUnixMs, source.lastModified())) {
            return ServedRange(
                0L,
                "source_changed",
                Localization.t("The file changed after this clip was announced, so the download was stopped.")
            )
        }

        val last = minOf(chunkCount - 1, fromChunk + count - 1)
        var sent = 0L
        try {
            RandomAccessFile(source, "r").use { reader ->
                val buffer = ByteArray(chunkSize)
                for (chunk in fromChunk..last) {
                    val offset = chunk.toLong() * chunkSize
                    val length = minOf(chunkSize.toLong(), file.size - offset).toInt()
                    reader.seek(offset)
                    var read = 0
                    while (read < length) {
                        val got = reader.read(buffer, read, length - read)
                        if (got <= 0) throw IOException("A source file ended before its announced size.")
                        read += got
                    }
                    val digest = MessageDigest.getInstance("SHA-256").digest(
                        if (length == 0) ByteArray(0) else buffer.copyOf(length)
                    )
                    FileTransferFrames.writeChunk(output, entryIndex, chunk, digest, buffer, length)
                    sent += length
                }
            }
        } catch (error: IOException) {
            return ServedRange(0L, "connection_failed", Localization.format("Serving the clip failed: {0}", error.message))
        }
        return ServedRange(sent, "", "")
    }

    private class VerifiedSource(val sha256: String, val reason: String, val message: String)

    /** Re-checks the source and hashes it in one pass; a reason means the receiver must not keep it. */
    private fun verifySource(
        meta: FileTransferClipMeta,
        entryIndex: Int,
        sourcePath: String?
    ): VerifiedSource {
        val file = meta.files[entryIndex]
        if (sourcePath.isNullOrEmpty()) {
            return VerifiedSource(
                "",
                "source_missing",
                Localization.t("The file this clip offered is no longer on the sending device.")
            )
        }
        val source = File(sourcePath)
        if (!source.isFile) {
            return VerifiedSource(
                "",
                "source_missing",
                Localization.t("The file this clip offered is no longer on the sending device.")
            )
        }
        if (source.length() != file.size ||
            isModifiedTimeAwayFrom(file.modifiedUnixMs, source.lastModified())
        ) {
            return VerifiedSource(
                "",
                "source_changed",
                Localization.t("The file changed after this clip was announced, so the download was stopped.")
            )
        }
        val digest = FileTransferCache.digestOf(source)
        if (source.length() != file.size) {
            return VerifiedSource(
                "",
                "source_changed",
                Localization.t("The file changed while it was being read, so the download was stopped.")
            )
        }
        if (file.hasHash && !digest.equals(file.sha256, ignoreCase = true)) {
            return VerifiedSource(
                "",
                "source_changed",
                Localization.t("The file no longer matches the digest in the clip.")
            )
        }
        return VerifiedSource(digest, "", "")
    }

    private fun isModifiedTimeAwayFrom(announcedUnixMs: Long, fileModifiedUnixMs: Long): Boolean {
        if (announcedUnixMs <= 0 || fileModifiedUnixMs <= 0) return false
        return kotlin.math.abs(fileModifiedUnixMs - announcedUnixMs) > MODIFIED_TIME_TOLERANCE_SECONDS * 1000L
    }

    private fun refuse(
        output: OutputStream,
        clipId: String,
        reason: String,
        message: String,
        bytesSent: Long,
        verified: Set<Int>,
        peerDeviceId: String,
        peerName: String
    ): Result {
        writeError(output, reason, message)
        writeState(output, clipId, STATE_FAILED, reason, message)
        return Result(
            succeeded = false,
            cancelled = false,
            state = STATE_FAILED,
            reason = reason,
            message = message,
            bytesSent = bytesSent,
            entriesVerified = verified.size,
            peerDeviceId = peerDeviceId,
            peerName = peerName,
            clipId = clipId
        )
    }

    private fun failed(
        reason: String,
        message: String,
        peerDeviceId: String,
        peerName: String,
        clipId: String
    ): Result = Result(
        succeeded = false,
        cancelled = false,
        state = STATE_FAILED,
        reason = reason,
        message = message,
        bytesSent = 0L,
        entriesVerified = 0,
        peerDeviceId = peerDeviceId,
        peerName = peerName,
        clipId = clipId
    )

    private fun writeState(output: OutputStream, clipId: String, state: String, reason: String, message: String) {
        try {
            FileTransferFrames.writeTaskState(
                output = output,
                transferId = clipId,
                state = state,
                reason = reason,
                message = message
            )
        } catch (_: IOException) {
            // A peer that has already gone away gets no goodbye.
        }
    }

    private fun writeError(output: OutputStream, reason: String, message: String) {
        try {
            FileTransferFrames.writeError(output, reason, message)
        } catch (_: IOException) {
        }
    }
}