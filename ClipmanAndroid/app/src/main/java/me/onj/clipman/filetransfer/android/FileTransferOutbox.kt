package me.onj.clipman.filetransfer

import android.content.Context
import java.io.File

/**
 * One announced-clip ledger per process, so the sender, the inbound listener and the inbox screen
 * all look at the same records instead of three copies of the same JSON file.
 *
 * The ledger keeps the staged path behind every entry; those paths never leave the phone.
 */
object FileTransferOutbox {
    private val sync = Any()

    @Volatile
    private var cached: FileTransferOutboxStore? = null

    fun store(context: Context): FileTransferOutboxStore = synchronized(sync) {
        val application = context.applicationContext
        cached ?: FileTransferOutboxStore(
            file = File(application.filesDir, "file-transfer/outbox.json"),
            stagingRoot = FileTransferStaging.stagingRoot(application)
        ).also { cached = it }
    }

    /** Expires old offers and reclaims their staged bytes; safe to call on every start. */
    fun sweep(context: Context): Int = store(context).sweep()

    /** Drops the cached instance; only unit tests need this. */
    fun reset() {
        synchronized(sync) { cached = null }
    }
}