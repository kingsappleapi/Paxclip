package me.onj.clipman.filetransfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * The phone's inbox ledger: what was announced, what is still waiting, and what survived a restart.
 * The seven states are the contract's, so they are checked by their wire names.
 */
class FileTransferInboxStoreTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private fun meta(clipId: String, expiresUnixMs: Long = FileTransferProtocol.nowUnixMs() + 3_600_000L): FileTransferClipMeta {
        val meta = FileTransferClipMeta(
            clipId = clipId,
            sourceDeviceId = "did:clipman:cert:" + "a".repeat(32),
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = expiresUnixMs,
            transferMode = FileTransferClipMeta.MODE_ON_DEMAND
        )
        meta.files.add(FileTransferClipFile(0, "report.pdf", ".pdf", "application/pdf", 1024, 1765000000000, ""))
        meta.totalFiles = 1
        meta.totalBytes = 1024
        return meta
    }

    @Test
    fun anAnnouncementBecomesAWaitingEntry() {
        val store = FileTransferInboxStore(File(temporary.newFolder(), "inbox.json"))
        val record = store.accept(
            meta("0123456789abcdef0123456789abcdef"),
            "did:clipman:cert:" + "a".repeat(32), "DESKTOP", "192.168.1.10", 46000, "b".repeat(64)
        )
        assertEquals(FileTransferInboxStore.STATE_WAITING_DOWNLOAD, record.state)
        assertEquals(1, store.all().size)
        assertNotNull("The stored metadata must be readable again.", record.meta())
        assertEquals(1024L, record.meta()!!.totalBytes)
        assertEquals("192.168.1.10", record.sourceAddress)
    }

    @Test
    fun aCachedEntryKeepsItsFilesWhenTheAnnouncementRepeats() {
        val store = FileTransferInboxStore(File(temporary.newFolder(), "inbox.json"))
        val clipId = "0123456789abcdef0123456789abcdef"
        store.accept(meta(clipId), "did:clipman:cert:" + "a".repeat(32), "DESKTOP", "192.168.1.10", 46000, "")
        store.markState(clipId, FileTransferInboxStore.STATE_CACHED, cachedPaths = listOf("/cache/file.pdf"))
        store.accept(meta(clipId), "did:clipman:cert:" + "a".repeat(32), "DESKTOP", "192.168.1.10", 46000, "")

        val record = store.find(clipId)!!
        assertEquals(FileTransferInboxStore.STATE_CACHED, record.state)
        assertEquals(listOf("/cache/file.pdf"), record.cachedPaths)
    }

    @Test
    fun anExpiredAnnouncementIsNeverLeftWaiting() {
        val store = FileTransferInboxStore(File(temporary.newFolder(), "inbox.json"))
        val clipId = "fedcba9876543210fedcba9876543210"
        store.accept(meta(clipId, expiresUnixMs = 500L), "did:clipman:cert:" + "a".repeat(32), "DESKTOP",
            "192.168.1.10", 46000, "", nowUnixMs = 1_000L)
        val expired = store.find(clipId)!!
        assertEquals(FileTransferInboxStore.STATE_EXPIRED, expired.state)
        assertEquals("Already expired entries are not counted twice.", 0, store.expire(nowUnixMs = 2_000L))
    }

    @Test
    fun theInboxSurvivesARestart() {
        val file = File(temporary.newFolder(), "inbox.json")
        val clipId = "0123456789abcdef0123456789abcdef"
        val first = FileTransferInboxStore(file)
        first.accept(meta(clipId), "did:clipman:cert:" + "a".repeat(32), "DESKTOP", "192.168.1.10", 46000, "c".repeat(64))
        first.markState(clipId, FileTransferInboxStore.STATE_FAILED, error = "The download stopped.")

        val reopened = FileTransferInboxStore(file)
        val record = reopened.find(clipId)
        assertNotNull("The inbox must load after a restart.", record)
        assertEquals(FileTransferInboxStore.STATE_FAILED, record!!.state)
        assertEquals("The download stopped.", record.errorMessage)
        assertTrue(reopened.remove(clipId))
        assertNull(reopened.find(clipId))
    }

    @Test
    fun aDamagedInboxFileStartsEmptyInsteadOfCrashing() {
        val file = File(temporary.newFolder(), "inbox.json")
        file.writeText("{ this is not json", Charsets.UTF_8)
        val store = FileTransferInboxStore(file)
        assertTrue("A damaged ledger must not stop the app.", store.all().isEmpty())
    }

    @Test
    fun textClipPersistsWithoutFilePaths() {
        val file = File(temporary.newFolder(), "inbox.json")
        val clipId = "0123456789abcdef0123456789abcdef"
        val deviceId = "did:clipman:cert:" + "a".repeat(32)
        val text = "Hello from Windows clipboard!\nLine two."
        val store = FileTransferInboxStore(file)

        val saved = store.acceptText(
            clipId = clipId,
            sourceDeviceId = deviceId,
            sourceDeviceName = "DESKTOP",
            sourceAddress = "192.168.1.10",
            sourcePort = 46000,
            sourcePin = "b".repeat(64),
            text = text,
            nowUnixMs = 1_790_000_000_000L
        )
        assertTrue(saved.isText)
        assertEquals(FileTransferProtocol.PayloadText, saved.payloadKind)
        assertEquals(FileTransferInboxStore.STATE_CACHED, saved.state)
        assertEquals(text, saved.textContent)
        assertTrue(saved.cachedPaths.isEmpty())
        assertNull(saved.meta())

        val reopened = FileTransferInboxStore(file)
        val loaded = reopened.find(clipId)
        assertNotNull(loaded)
        assertTrue(loaded!!.isText)
        assertEquals(FileTransferProtocol.PayloadText, loaded.payloadKind)
        assertEquals(FileTransferInboxStore.STATE_CACHED, loaded.state)
        assertEquals(text, loaded.textContent)
        assertTrue(loaded.cachedPaths.isEmpty())
        assertNull(loaded.meta())
        assertEquals(0, reopened.expire(nowUnixMs = 1_990_000_000_000L))
    }
}