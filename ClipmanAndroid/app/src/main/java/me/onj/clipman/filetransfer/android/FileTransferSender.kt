package me.onj.clipman.filetransfer

import android.content.Context
import android.net.Uri
import android.os.Build
import me.onj.clipman.Localization
import java.io.File

/**
 * The phone's sending path, one entry point for both wire protocols.
 *
 * The size policy decides which one is used, exactly as on the desktop: a selection the policy would
 * cache automatically is pushed now with `file-transfer/1`, and anything larger is announced with
 * `file-transfer/3` so the desktop downloads it only when the person there asks for it (ADR-0004).
 *
 * Either way the selection is staged first, because a pull reads the file minutes later and a
 * `content://` grant may be gone by then.
 */
object FileTransferSender {
    data class Result(
        val succeeded: Boolean,
        val announced: Boolean,
        val reason: String,
        val message: String,
        val clipId: String = "",
        val fileCount: Int = 0,
        val bytes: Long = 0L
    )

    fun sendSelection(
        context: Context,
        peer: FileTransferDiscovery.Peer,
        listenPort: Int,
        uris: List<Uri>,
        rules: FileTransferFilterRules = FileTransferFilterRules.DEFAULT
    ): Result {
        if (uris.isEmpty()) {
            return Result(false, false, "files_empty", Localization.t("No files were selected."))
        }
        val identity = FileTransferIdentity.load(context)
        val deviceName = Build.MODEL?.takeIf { it.isNotBlank() } ?: Localization.t("Android device")
        val localIdentity = FileTransferLocalIdentity(
            identity.deviceId,
            deviceName,
            identity.certificatePin
        )
        val outbox = FileTransferOutbox.store(context)
        outbox.sweep()

        val clipId = FileTransferClipAnnouncer.newClipId()
        val staged = FileTransferStaging.stage(context, clipId, uris, rules)
        if (staged.error.isNotEmpty()) {
            return Result(false, false, staged.error, describeStagingError(staged.error))
        }
        val files = staged.staged
        val totalBytes = files.sumOf { it.size }
        val requests = files.map { it.toFilterRequest() }
        val mode = FileTransferFilter.modeForSelection(requests, rules)

        // An announcement only makes sense while this phone can be reached for the download: without a
        // listening port the desktop would have an entry it can never fetch.
        if (mode == FileTransferClipMeta.MODE_ON_DEMAND && listenPort <= 0) {
            FileTransferStaging.discard(context, clipId)
            return Result(
                false,
                true,
                "listener_off",
                Localization.t("Turn on receiving first, so the other device can download these files.")
            )
        }

        if (mode == FileTransferClipMeta.MODE_AUTO_CACHE) {
            val sent = try {
                FileTransferPushSender.sendFiles(
                    socketFactory = FileTransferTls.clientFactory(context, peer.certificatePin),
                    host = peer.address,
                    port = peer.port,
                    expectedDeviceId = peer.deviceId,
                    identity = localIdentity,
                    listenPort = listenPort,
                    files = files.map { stagedFile ->
                        FileTransferPushSender.SendEntry(
                            name = stagedFile.name,
                            size = stagedFile.size,
                            sha256Hex = FileTransferCache.digestOf(File(stagedFile.path)),
                            openStream = { File(stagedFile.path).inputStream() }
                        )
                    }
                )
            } catch (error: Exception) {
                FileTransferPushSender.Result(
                    succeeded = false,
                    reason = "send_failed",
                    message = error.message ?: Localization.t("Could not send file.")
                )
            } finally {
                // Pushed bytes are already on the other device, so the staged copies have no second use.
                FileTransferStaging.discard(context, clipId)
            }
            return Result(
                succeeded = sent.succeeded,
                announced = false,
                reason = sent.reason,
                message = sent.message,
                clipId = clipId,
                fileCount = files.size,
                bytes = totalBytes
            )
        }

        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clipId,
            deviceId = identity.deviceId,
            sources = files.map { FileTransferClipAnnouncer.Source(it.name, File(it.path)) },
            rules = rules
        )
        val meta = built.meta
        if (meta == null) {
            FileTransferStaging.discard(context, clipId)
            return Result(false, true, built.error, describeStagingError(built.error))
        }
        val record = FileTransferOutboxStore.Record(
            clipId = clipId,
            deviceName = deviceName,
            state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
            metaJson = meta.toJson(),
            sourcePaths = files.map { it.path }.toMutableList()
        )
        outbox.upsert(record)
        FileTransferRuntime.notifyInboxChanged()

        val announced = FileTransferClipAnnouncer.announce(
            socketFactory = FileTransferTls.clientFactory(context, peer.certificatePin),
            host = peer.address,
            port = peer.port,
            expectedDeviceId = peer.deviceId,
            deviceId = identity.deviceId,
            deviceName = deviceName,
            listenPort = listenPort,
            meta = meta
        )
        if (!announced.succeeded) {
            outbox.remove(clipId)
            FileTransferRuntime.notifyInboxChanged()
            return Result(
                succeeded = false,
                announced = true,
                reason = announced.reason,
                message = Localization.format(
                    "Could not offer these files to {0}: {1}",
                    peer.name,
                    announced.message.ifEmpty { announced.reason }
                ),
                clipId = clipId,
                fileCount = files.size,
                bytes = totalBytes
            )
        }
        return Result(
            succeeded = true,
            announced = true,
            reason = if (announced.alreadyCached) "already_cached" else "",
            message = if (announced.alreadyCached) {
                Localization.format("{0} already has these files.", peer.name)
            } else {
                Localization.format("Offered {0} file(s) to {1}. Download them there.", files.size, peer.name)
            },
            clipId = clipId,
            fileCount = files.size,
            bytes = totalBytes
        )
    }

    /** Withdraws an offer: the record goes, the staged bytes go, and a later pull is refused. */
    fun withdraw(context: Context, clipId: String) {
        val outbox = FileTransferOutbox.store(context)
        outbox.remove(clipId)
        FileTransferStaging.discard(context, clipId)
        FileTransferRuntime.notifyInboxChanged()
    }

    private fun describeStagingError(reason: String): String = when (reason) {
        "files_empty" -> Localization.t("No files were selected.")
        "too_many_files" -> Localization.format(
            "Select at most {0} files at a time.",
            FileTransferStaging.MAXIMUM_FILES
        )

        "duplicate_name" -> Localization.t("Two selected files have the same name, so they cannot both stay in one clip.")
        "blocked_extension" -> Localization.t("That file type is never sent automatically, because it may hold a key or a password.")
        "source_unreadable" -> Localization.t("Could not read the selected file.")
        "name_invalid" -> Localization.t("A selected file has no usable name.")
        "clip_too_large" -> Localization.t("The selection is larger than Paxclip can announce at once.")
        "staging_unavailable" -> Localization.t("Paxclip could not prepare a place for the selected files.")
        "clip_id_invalid", "source_missing", "source_changed" -> Localization.t("A selected file changed while it was being prepared.")
        else -> Localization.t("Could not prepare the selected files.")
    }
}