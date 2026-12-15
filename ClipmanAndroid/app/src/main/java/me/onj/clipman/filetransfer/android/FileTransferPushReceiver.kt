package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.TreeSet

/**
 * Receives a `file-transfer/1` push transfer after `HELLO_ACK{ok:true}` has been sent.
 *
 * Validates the manifest, advertises any already-verified chunks for resume, verifies every
 * chunk SHA-256 before writing it to the part file, verifies the whole-file SHA-256 before
 * committing via [FileTransferCache], and only then moves the inbox record to `CACHED`.
 */
class FileTransferPushReceiver {
    data class Result(
        val succeeded: Boolean,
        val reason: String = "",
        val message: String = "",
        val cachedPaths: List<String> = emptyList()
    )

    fun receive(
        input: InputStream,
        output: OutputStream,
        helloDeviceId: String,
        helloDeviceName: String,
        peerAddress: String,
        peerPort: Int,
        peerPin: String,
        inboxStore: FileTransferInboxStore,
        cache: FileTransferCache,
        limits: FileTransferLimits = FileTransferLimits.DEFAULT,
        onInboxChanged: () -> Unit = {},
        onCached: (clipId: String, fileCount: Int) -> Unit = { _, _ -> },
        onTextReceived: (clipId: String, sourceDeviceName: String, text: String) -> Unit = { _, _, _ -> }
    ): Result {
        var transferId = ""
        try {
            val manifestFrame = readNextNonPingFrame(input, output)
            if (manifestFrame == null || manifestFrame.type != FileTransferProtocol.FrameManifest) {
                val message = Localization.t("The other device did not send a file list.")
                tryWriteError(output, "manifest_missing", message)
                return Result(false, "manifest_missing", message)
            }

            val manifest = try {
                FileTransferManifest.parseJson(manifestFrame.text)
            } catch (error: FileTransferJson.Invalid) {
                val message = Localization.format("The file list could not be read: {0}", error.message)
                tryWriteError(output, "manifest_invalid", message)
                return Result(false, "manifest_invalid", message)
            }
            transferId = manifest.transferId

            if (manifest.sourceDeviceId.isNotEmpty() &&
                helloDeviceId.isNotEmpty() &&
                !manifest.sourceDeviceId.equals(helloDeviceId, ignoreCase = true)
            ) {
                val message = Localization.t("The file list did not come from the device that connected.")
                tryWriteError(output, "device_mismatch", message)
                return Result(false, "device_mismatch", message)
            }

            val refusal = manifest.validate(limits, FileTransferProtocol.nowUnixMs())
            if (refusal != null) {
                tryWriteError(output, refusal.reason, refusal.message)
                return Result(false, refusal.reason, refusal.message)
            }

            if (manifest.payload == FileTransferProtocol.PayloadText) {
                return receiveTextPayload(
                    input = input,
                    output = output,
                    manifest = manifest,
                    helloDeviceId = helloDeviceId,
                    helloDeviceName = helloDeviceName,
                    peerAddress = peerAddress,
                    peerPort = peerPort,
                    peerPin = peerPin,
                    inboxStore = inboxStore,
                    cache = cache,
                    onInboxChanged = onInboxChanged,
                    onTextReceived = onTextReceived
                )
            }

            val clipFolder = cache.clipFolder(manifest.transferId)
            val ledgerFile = File(clipFolder, LEDGER_FILE_NAME)
            val cachedByEntry = cache.entriesFor(manifest.transferId).associateBy { it.entryIndex }
            val verifiedChunks = loadVerifiedChunks(ledgerFile, manifest, cache, cachedByEntry)
            val completedPaths = LinkedHashMap<Int, String>()

            var bytesReceived = 0L
            for ((idx, entry) in manifest.entries.withIndex()) {
                if (entry.isDirectory) continue
                val cachedEntry = cachedByEntry[idx]
                if (cachedEntry != null &&
                    cachedEntry.sha256 == entry.sha256 &&
                    File(cachedEntry.path).isFile
                ) {
                    completedPaths[idx] = cachedEntry.path
                }
                val verified = verifiedChunks[idx] ?: continue
                for (chunkIdx in verified) {
                    bytesReceived += manifest.chunkLength(entry, chunkIdx)
                }
            }

            val existingRecord = inboxStore.find(manifest.transferId)
            val wasAlreadyCached = existingRecord?.state == FileTransferInboxStore.STATE_CACHED
            if (!wasAlreadyCached) {
                val effectiveId = helloDeviceId.ifEmpty { manifest.sourceDeviceId }
                val effectiveName = helloDeviceName.ifEmpty {
                    manifest.sourceDeviceName.ifEmpty {
                        existingRecord?.sourceDeviceName ?: Localization.t("Paxclip device")
                    }
                }
                inboxStore.upsert(
                    FileTransferInboxStore.Record(
                        clipId = manifest.transferId,
                        sourceDeviceId = effectiveId,
                        sourceDeviceName = effectiveName,
                        sourceAddress = peerAddress,
                        sourcePort = peerPort,
                        sourcePin = peerPin,
                        state = FileTransferInboxStore.STATE_WAITING_TRANSFER,
                        metaJson = manifest.toClipMeta().toJson(),
                        cachedPaths = existingRecord?.cachedPaths ?: ArrayList()
                    )
                )
                onInboxChanged()
            }

            val receivedList = ArrayList<Map<String, Any?>>()
            for (idx in manifest.entries.indices) {
                val chunks = verifiedChunks[idx]
                if (chunks != null && chunks.isNotEmpty()) {
                    receivedList.add(
                        linkedMapOf(
                            "entry" to idx,
                            "chunks" to chunks.toList()
                        )
                    )
                }
            }

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameManifestResult,
                FileTransferJson.write(
                    linkedMapOf<String, Any?>(
                        "accepted" to true,
                        "transfer_id" to manifest.transferId,
                        "protocol" to FileTransferProtocol.ProtocolIdV1,
                        "received" to receivedList
                    )
                )
            )
            FileTransferFrames.writeTaskState(
                output,
                manifest.transferId,
                "ACCEPTED",
                bytesReceived
            )

            if (!wasAlreadyCached) {
                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_TRANSFERRING)
                onInboxChanged()
            }

            val expectedFileEntries = manifest.entries.count { !it.isDirectory }
            if (expectedFileEntries == 0) {
                FileTransferFrames.writeTaskState(output, manifest.transferId, "VERIFYING", bytesReceived)
                deleteLedger(ledgerFile)
                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_CACHED, cachedPaths = emptyList())
                FileTransferFrames.writeTaskState(output, manifest.transferId, "COMPLETED", bytesReceived)
                onInboxChanged()
                onCached(manifest.transferId, 0)
                return Result(true, "", Localization.t("The files are cached."), emptyList())
            }

            while (true) {
                val frame = FileTransferFrames.read(input)
                if (frame == null) {
                    val message = Localization.t("The other device disconnected part way through the transfer.")
                    if (!wasAlreadyCached) {
                        inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                        onInboxChanged()
                    }
                    return Result(false, "sender_disconnected", message)
                }

                when (frame.type) {
                    FileTransferProtocol.FramePing -> {
                        FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                    }
                    FileTransferProtocol.FramePong,
                    FileTransferProtocol.FrameTaskStateUpdate -> Unit

                    FileTransferProtocol.FrameCancel -> {
                        val message = Localization.t("The transfer was cancelled.")
                        tryWriteTaskState(output, manifest.transferId, "CANCELLED", bytesReceived, "cancelled", message)
                        if (!wasAlreadyCached) {
                            inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                            onInboxChanged()
                        }
                        return Result(false, "cancelled_by_peer", message)
                    }

                    FileTransferProtocol.FrameChunkRequest -> {
                        val message = Localization.t("This version of Paxclip receives files by push only.")
                        tryWriteError(output, "pull_unsupported", message)
                        if (!wasAlreadyCached) {
                            inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                            onInboxChanged()
                        }
                        return Result(false, "pull_unsupported", message)
                    }

                    FileTransferProtocol.FrameChunkData -> {
                        val chunk = FileTransferFrames.parseChunk(frame)
                        if (chunk == null) {
                            val message = Localization.t("A file chunk could not be read.")
                            tryWriteError(output, "chunk_malformed", message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, "chunk_malformed", message)
                        }

                        val validationFailure = validateChunk(manifest, chunk)
                        if (validationFailure != null) {
                            val (reason, message) = validationFailure
                            tryWriteChunkResult(output, chunk.entryIndex, chunk.chunkIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, reason, message)
                        }

                        val entry = manifest.entries[chunk.entryIndex]
                        val actualSha = MessageDigest.getInstance("SHA-256").digest(chunk.data)
                        if (!FileTransferCrypto.constantTimeEquals(chunk.sha256, actualSha)) {
                            val reason = "chunk_digest_mismatch"
                            val message = Localization.t("A received chunk failed its checksum check.")
                            tryWriteChunkResult(output, chunk.entryIndex, chunk.chunkIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, reason, message)
                        }

                        val flatName = entry.relativePath.substringAfterLast('/')
                        val finalDest = cache.finalFile(manifest.transferId, chunk.entryIndex, flatName)
                        if (finalDest.exists() && cache.entriesFor(manifest.transferId).none { it.entryIndex == chunk.entryIndex }) {
                            val reason = "destination_exists"
                            val message = Localization.t("A destination file already exists.")
                            tryWriteChunkResult(output, chunk.entryIndex, chunk.chunkIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, reason, message)
                        }

                        val part = cache.partFile(manifest.transferId, chunk.entryIndex)
                        part.parentFile?.mkdirs()
                        RandomAccessFile(part, "rw").use { raf ->
                            raf.seek(chunk.chunkIndex.toLong() * manifest.chunkSize)
                            if (chunk.data.isNotEmpty()) raf.write(chunk.data)
                        }

                        val entryChunks = verifiedChunks.getOrPut(chunk.entryIndex) { TreeSet() }
                        if (entryChunks.add(chunk.chunkIndex)) {
                            bytesReceived += chunk.length
                        }
                        saveVerifiedChunks(ledgerFile, verifiedChunks)

                        FileTransferFrames.writeJson(
                            output,
                            FileTransferProtocol.FrameChunkResult,
                            FileTransferJson.write(
                                linkedMapOf<String, Any?>(
                                    "entry" to chunk.entryIndex,
                                    "chunk" to chunk.chunkIndex,
                                    "ok" to true
                                )
                            )
                        )
                    }

                    FileTransferProtocol.FrameEntryComplete -> {
                        val obj = try {
                            FileTransferJson.parseObject(frame.text)
                        } catch (_: FileTransferJson.Invalid) {
                            val message = Localization.t("A file completion message could not be read.")
                            tryWriteError(output, "entry_malformed", message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, "entry_malformed", message)
                        }

                        val entryIndex = FileTransferJson.getInt(obj, "entry", -1)
                        if (entryIndex !in manifest.entries.indices || manifest.entries[entryIndex].isDirectory) {
                            val reason = "entry_out_of_range"
                            val message = Localization.t("The finished file index is not in the list.")
                            tryWriteEntryComplete(output, entryIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            if (!wasAlreadyCached) {
                                inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                onInboxChanged()
                            }
                            return Result(false, reason, message)
                        }

                        val entry = manifest.entries[entryIndex]
                        val flatName = entry.relativePath.substringAfterLast('/')
                        val existingCommitted = cache.entriesFor(manifest.transferId)
                            .firstOrNull { it.entryIndex == entryIndex && it.sha256 == entry.sha256 && File(it.path).isFile }

                        if (existingCommitted != null) {
                            completedPaths[entryIndex] = existingCommitted.path
                            FileTransferFrames.writeJson(
                                output,
                                FileTransferProtocol.FrameEntryComplete,
                                FileTransferJson.write(linkedMapOf<String, Any?>("entry" to entryIndex, "ok" to true))
                            )
                        } else {
                            val chunkCount = manifest.chunkCount(entry)
                            val verified = verifiedChunks[entryIndex]
                            val part = cache.partFile(manifest.transferId, entryIndex)
                            val allPresent = verified != null &&
                                (0 until chunkCount).all { it in verified } &&
                                part.isFile &&
                                part.length() == entry.size
                            if (!allPresent) {
                                val reason = "chunks_missing"
                                val message = Localization.t("Not all chunks of the file were received.")
                                tryWriteEntryComplete(output, entryIndex, false, reason, message)
                                tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                                if (!wasAlreadyCached) {
                                    inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                    onInboxChanged()
                                }
                                return Result(false, reason, message)
                            }

                            val actualDigest = FileTransferCache.digestOf(part)
                            if (actualDigest != entry.sha256) {
                                part.delete()
                                verifiedChunks.remove(entryIndex)
                                saveVerifiedChunks(ledgerFile, verifiedChunks)
                                val reason = "file_digest_mismatch"
                                val message = Localization.t("The received file failed its whole-file checksum check.")
                                tryWriteEntryComplete(output, entryIndex, false, reason, message)
                                tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                                if (!wasAlreadyCached) {
                                    inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                    onInboxChanged()
                                }
                                return Result(false, reason, message)
                            }

                            val dest = cache.finalFile(manifest.transferId, entryIndex, flatName)
                            if (dest.exists() && cache.entriesFor(manifest.transferId).none { it.entryIndex == entryIndex }) {
                                val reason = "destination_exists"
                                val message = Localization.t("A destination file already exists.")
                                tryWriteEntryComplete(output, entryIndex, false, reason, message)
                                tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                                if (!wasAlreadyCached) {
                                    inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                                    onInboxChanged()
                                }
                                return Result(false, reason, message)
                            }

                            val committed = cache.commitFile(manifest.transferId, entryIndex, flatName, part, entry.sha256)
                            part.delete()
                            completedPaths[entryIndex] = committed.path

                            FileTransferFrames.writeJson(
                                output,
                                FileTransferProtocol.FrameEntryComplete,
                                FileTransferJson.write(linkedMapOf<String, Any?>("entry" to entryIndex, "ok" to true))
                            )
                        }

                        if (completedPaths.size == expectedFileEntries) {
                            deleteLedger(ledgerFile)
                            FileTransferFrames.writeTaskState(output, manifest.transferId, "VERIFYING", bytesReceived)
                            val orderedPaths = manifest.entries.indices.mapNotNull { idx ->
                                if (manifest.entries[idx].isDirectory) null else completedPaths[idx]
                            }
                            inboxStore.markState(
                                manifest.transferId,
                                FileTransferInboxStore.STATE_CACHED,
                                cachedPaths = orderedPaths
                            )
                            FileTransferFrames.writeTaskState(output, manifest.transferId, "COMPLETED", bytesReceived)
                            onInboxChanged()
                            onCached(manifest.transferId, orderedPaths.size)
                            return Result(true, "", Localization.t("The files are cached."), orderedPaths)
                        }
                    }

                    else -> {
                        val message = Localization.t("The other device sent an unexpected message.")
                        tryWriteError(output, "unexpected_frame", message)
                        if (!wasAlreadyCached) {
                            inboxStore.markState(manifest.transferId, FileTransferInboxStore.STATE_FAILED, message)
                            onInboxChanged()
                        }
                        return Result(false, "unexpected_frame", message)
                    }
                }
            }
        } catch (error: IOException) {
            val message = Localization.format("The connection was lost: {0}", error.message)
            tryWriteError(output, "connection_failed", Localization.t("The connection was lost."))
            if (transferId.isNotEmpty() && inboxStore.find(transferId)?.state != FileTransferInboxStore.STATE_CACHED) {
                inboxStore.markState(transferId, FileTransferInboxStore.STATE_FAILED, message)
                onInboxChanged()
            }
            return Result(false, "connection_failed", message)
        } catch (error: FileTransferJson.Invalid) {
            val message = Localization.t("The other device sent a malformed message.")
            tryWriteError(output, "protocol_invalid", message)
            if (transferId.isNotEmpty() && inboxStore.find(transferId)?.state != FileTransferInboxStore.STATE_CACHED) {
                inboxStore.markState(transferId, FileTransferInboxStore.STATE_FAILED, message)
                onInboxChanged()
            }
            return Result(false, "protocol_invalid", message)
        }
    }

    private fun receiveTextPayload(
        input: InputStream,
        output: OutputStream,
        manifest: FileTransferManifest,
        helloDeviceId: String,
        helloDeviceName: String,
        peerAddress: String,
        peerPort: Int,
        peerPin: String,
        inboxStore: FileTransferInboxStore,
        cache: FileTransferCache,
        onInboxChanged: () -> Unit,
        onTextReceived: (clipId: String, sourceDeviceName: String, text: String) -> Unit
    ): Result {
        if (manifest.totalFiles != 1 ||
            manifest.entries.size != 1 ||
            manifest.entries[0].isDirectory ||
            manifest.entries[0].size !in 0L..MAX_TEXT_PAYLOAD_BYTES
        ) {
            val message = Localization.t("The text transfer was not in the expected form.")
            tryWriteError(output, "manifest_invalid", message)
            return Result(false, "manifest_invalid", message)
        }

        val entry = manifest.entries[0]
        val clipFolder = cache.clipFolder(manifest.transferId)
        val part = cache.partFile(manifest.transferId, 0)
        val verifiedChunks = TreeSet<Int>()
        var bytesReceived = 0L

        try {
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameManifestResult,
                FileTransferJson.write(
                    linkedMapOf<String, Any?>(
                        "accepted" to true,
                        "transfer_id" to manifest.transferId,
                        "protocol" to FileTransferProtocol.ProtocolIdV1,
                        "received" to emptyList<Any>()
                    )
                )
            )
            FileTransferFrames.writeTaskState(output, manifest.transferId, "ACCEPTED", bytesReceived)

            while (true) {
                val frame = FileTransferFrames.read(input)
                    ?: return Result(false, "sender_disconnected", Localization.t("The other device disconnected part way through the transfer."))

                when (frame.type) {
                    FileTransferProtocol.FramePing -> {
                        FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                    }
                    FileTransferProtocol.FramePong,
                    FileTransferProtocol.FrameTaskStateUpdate -> Unit

                    FileTransferProtocol.FrameCancel -> {
                        val message = Localization.t("The transfer was cancelled.")
                        tryWriteTaskState(output, manifest.transferId, "CANCELLED", bytesReceived, "cancelled", message)
                        return Result(false, "cancelled_by_peer", message)
                    }

                    FileTransferProtocol.FrameChunkData -> {
                        val chunk = FileTransferFrames.parseChunk(frame)
                        if (chunk == null) {
                            val message = Localization.t("A file chunk could not be read.")
                            tryWriteError(output, "chunk_malformed", message)
                            return Result(false, "chunk_malformed", message)
                        }
                        val validationFailure = validateChunk(manifest, chunk)
                        if (validationFailure != null) {
                            val (reason, message) = validationFailure
                            tryWriteChunkResult(output, chunk.entryIndex, chunk.chunkIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            return Result(false, reason, message)
                        }
                        val actualSha = MessageDigest.getInstance("SHA-256").digest(chunk.data)
                        if (!FileTransferCrypto.constantTimeEquals(chunk.sha256, actualSha)) {
                            val reason = "chunk_digest_mismatch"
                            val message = Localization.t("A received chunk failed its checksum check.")
                            tryWriteChunkResult(output, chunk.entryIndex, chunk.chunkIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            return Result(false, reason, message)
                        }
                        part.parentFile?.mkdirs()
                        RandomAccessFile(part, "rw").use { raf ->
                            raf.seek(chunk.chunkIndex.toLong() * manifest.chunkSize)
                            if (chunk.data.isNotEmpty()) raf.write(chunk.data)
                        }
                        if (verifiedChunks.add(chunk.chunkIndex)) {
                            bytesReceived += chunk.length
                        }
                        FileTransferFrames.writeJson(
                            output,
                            FileTransferProtocol.FrameChunkResult,
                            FileTransferJson.write(
                                linkedMapOf<String, Any?>(
                                    "entry" to chunk.entryIndex,
                                    "chunk" to chunk.chunkIndex,
                                    "ok" to true
                                )
                            )
                        )
                    }

                    FileTransferProtocol.FrameEntryComplete -> {
                        val obj = FileTransferJson.parseObject(frame.text)
                        val entryIndex = FileTransferJson.getInt(obj, "entry", -1)
                        if (entryIndex != 0) {
                            val reason = "entry_out_of_range"
                            val message = Localization.t("The finished file index is not in the list.")
                            tryWriteEntryComplete(output, entryIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            return Result(false, reason, message)
                        }
                        val chunkCount = manifest.chunkCount(entry)
                        val allPresent = (0 until chunkCount).all { it in verifiedChunks } &&
                            part.isFile &&
                            part.length() == entry.size
                        if (!allPresent) {
                            val reason = "chunks_missing"
                            val message = Localization.t("Not all chunks of the text were received.")
                            tryWriteEntryComplete(output, entryIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            return Result(false, reason, message)
                        }
                        val actualDigest = FileTransferCache.digestOf(part)
                        if (actualDigest != entry.sha256) {
                            val reason = "file_digest_mismatch"
                            val message = Localization.t("The received text failed its whole-file checksum check.")
                            tryWriteEntryComplete(output, entryIndex, false, reason, message)
                            tryWriteTaskState(output, manifest.transferId, "FAILED", bytesReceived, reason, message)
                            return Result(false, reason, message)
                        }

                        FileTransferFrames.writeJson(
                            output,
                            FileTransferProtocol.FrameEntryComplete,
                            FileTransferJson.write(linkedMapOf<String, Any?>("entry" to 0, "ok" to true))
                        )
                        FileTransferFrames.writeTaskState(output, manifest.transferId, "VERIFYING", bytesReceived)

                        val text = part.readText(Charsets.UTF_8)
                        runCatching { part.delete() }
                        runCatching {
                            if (cache.entriesFor(manifest.transferId).isEmpty()) {
                                clipFolder.deleteRecursively()
                            }
                        }

                        val effectiveId = helloDeviceId.ifEmpty { manifest.sourceDeviceId }
                        val effectiveName = helloDeviceName.ifEmpty {
                            manifest.sourceDeviceName.ifEmpty { Localization.t("Paxclip device") }
                        }
                        inboxStore.acceptText(
                            clipId = manifest.transferId,
                            sourceDeviceId = effectiveId,
                            sourceDeviceName = effectiveName,
                            sourceAddress = peerAddress,
                            sourcePort = peerPort,
                            sourcePin = peerPin,
                            text = text
                        )
                        FileTransferFrames.writeTaskState(output, manifest.transferId, "COMPLETED", entry.size)
                        onInboxChanged()
                        onTextReceived(manifest.transferId, effectiveName, text)
                        return Result(true, "", Localization.t("Text received."), emptyList())
                    }

                    else -> {
                        val message = Localization.t("The other device sent an unexpected message.")
                        tryWriteError(output, "unexpected_frame", message)
                        return Result(false, "unexpected_frame", message)
                    }
                }
            }
        } catch (error: IOException) {
            val message = Localization.format("The connection was lost: {0}", error.message)
            tryWriteError(output, "connection_failed", Localization.t("The connection was lost."))
            return Result(false, "connection_failed", message)
        } catch (error: FileTransferJson.Invalid) {
            val message = Localization.t("The other device sent a malformed message.")
            tryWriteError(output, "protocol_invalid", message)
            return Result(false, "protocol_invalid", message)
        } finally {
            runCatching { part.delete() }
            runCatching {
                if (cache.entriesFor(manifest.transferId).isEmpty()) {
                    clipFolder.deleteRecursively()
                }
            }
        }
    }

    private fun validateChunk(manifest: FileTransferManifest, chunk: FileTransferChunkData): Pair<String, String>? {
        if (chunk.entryIndex !in manifest.entries.indices) {
            return "entry_out_of_range" to Localization.t("A received chunk named a file that is not in the list.")
        }
        val entry = manifest.entries[chunk.entryIndex]
        if (entry.isDirectory) {
            return "entry_is_directory" to Localization.t("A folder cannot receive file chunks.")
        }
        val chunkCount = manifest.chunkCount(entry)
        if (chunk.chunkIndex !in 0 until chunkCount) {
            return "chunk_out_of_range" to Localization.t("A received chunk index is out of range.")
        }
        val expectedLength = manifest.chunkLength(entry, chunk.chunkIndex)
        if (chunk.length != expectedLength) {
            return "chunk_length_mismatch" to Localization.t("A received chunk had an unexpected length.")
        }
        return null
    }

    private fun loadVerifiedChunks(
        ledgerFile: File,
        manifest: FileTransferManifest,
        cache: FileTransferCache,
        cachedByEntry: Map<Int, FileTransferCache.Entry>
    ): MutableMap<Int, TreeSet<Int>> {
        val result = LinkedHashMap<Int, TreeSet<Int>>()
        if (ledgerFile.isFile) {
            try {
                val root = FileTransferJson.parseObject(ledgerFile.readText(Charsets.UTF_8))
                for (item in FileTransferJson.getArray(root, "entries")) {
                    @Suppress("UNCHECKED_CAST")
                    val obj = item as? Map<String, Any?> ?: continue
                    val entryIndex = FileTransferJson.getInt(obj, "entry", -1)
                    if (entryIndex !in manifest.entries.indices) continue
                    val entry = manifest.entries[entryIndex]
                    if (entry.isDirectory) continue
                    val part = cache.partFile(manifest.transferId, entryIndex)
                    if (!part.isFile) continue
                    val partLength = part.length()
                    val chunkCount = manifest.chunkCount(entry)
                    val set = TreeSet<Int>()
                    for (rawChunk in FileTransferJson.getArray(obj, "chunks")) {
                        val chunkIndex = when (rawChunk) {
                            is Long -> rawChunk.toInt()
                            is Int -> rawChunk
                            else -> continue
                        }
                        if (chunkIndex !in 0 until chunkCount) continue
                        val endOffset = chunkIndex.toLong() * manifest.chunkSize + manifest.chunkLength(entry, chunkIndex)
                        if (endOffset <= partLength) {
                            set.add(chunkIndex)
                        }
                    }
                    if (set.isNotEmpty()) {
                        result[entryIndex] = set
                    }
                }
            } catch (_: Exception) {
                result.clear()
            }
        }

        for ((idx, entry) in manifest.entries.withIndex()) {
            if (entry.isDirectory) continue
            val cachedEntry = cachedByEntry[idx] ?: continue
            if (cachedEntry.sha256 == entry.sha256 && File(cachedEntry.path).isFile) {
                val set = TreeSet<Int>()
                for (c in 0 until manifest.chunkCount(entry)) set.add(c)
                result[idx] = set
            }
        }
        return result
    }

    private fun saveVerifiedChunks(ledgerFile: File, verifiedChunks: Map<Int, TreeSet<Int>>) {
        ledgerFile.parentFile?.mkdirs()
        val entriesList = verifiedChunks.entries
            .sortedBy { it.key }
            .filter { it.value.isNotEmpty() }
            .map { (idx, chunks) ->
                linkedMapOf<String, Any?>(
                    "entry" to idx,
                    "chunks" to chunks.toList()
                )
            }
        val doc = linkedMapOf<String, Any?>(
            "version" to 1,
            "entries" to entriesList
        )
        val tmp = File(ledgerFile.parentFile, "$LEDGER_FILE_NAME.tmp")
        tmp.writeText(FileTransferJson.write(doc), Charsets.UTF_8)
        if (ledgerFile.exists()) ledgerFile.delete()
        tmp.renameTo(ledgerFile)
    }

    private fun deleteLedger(ledgerFile: File) {
        if (ledgerFile.exists()) ledgerFile.delete()
        val tmp = File(ledgerFile.parentFile, "$LEDGER_FILE_NAME.tmp")
        if (tmp.exists()) tmp.delete()
    }

    private fun readNextNonPingFrame(input: InputStream, output: OutputStream): FileTransferFrame? {
        while (true) {
            val frame = FileTransferFrames.read(input) ?: return null
            if (frame.type == FileTransferProtocol.FramePing) {
                FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                continue
            }
            if (frame.type == FileTransferProtocol.FramePong) continue
            return frame
        }
    }

    private fun tryWriteError(output: OutputStream, reason: String, message: String) {
        try {
            FileTransferFrames.writeError(output, reason, message)
        } catch (_: IOException) {
        }
    }

    private fun tryWriteTaskState(
        output: OutputStream,
        transferId: String,
        state: String,
        bytesReceived: Long,
        reason: String,
        message: String
    ) {
        try {
            FileTransferFrames.writeTaskState(output, transferId, state, bytesReceived, reason, message)
        } catch (_: IOException) {
        }
    }

    private fun tryWriteChunkResult(
        output: OutputStream,
        entryIndex: Int,
        chunkIndex: Int,
        ok: Boolean,
        reason: String,
        message: String
    ) {
        try {
            val payload = linkedMapOf<String, Any?>(
                "entry" to entryIndex,
                "chunk" to chunkIndex,
                "ok" to ok
            )
            if (reason.isNotEmpty()) payload["reason"] = reason
            if (message.isNotEmpty()) payload["message"] = message
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameChunkResult, FileTransferJson.write(payload))
        } catch (_: IOException) {
        }
    }

    private fun tryWriteEntryComplete(
        output: OutputStream,
        entryIndex: Int,
        ok: Boolean,
        reason: String,
        message: String
    ) {
        try {
            val payload = linkedMapOf<String, Any?>(
                "entry" to entryIndex,
                "ok" to ok
            )
            if (reason.isNotEmpty()) payload["reason"] = reason
            if (message.isNotEmpty()) payload["message"] = message
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameEntryComplete, FileTransferJson.write(payload))
        } catch (_: IOException) {
        }
    }

    companion object {
        private const val LEDGER_FILE_NAME = "received-chunks.json"
        private const val MAX_TEXT_PAYLOAD_BYTES = 1024L * 1024L
    }
}
