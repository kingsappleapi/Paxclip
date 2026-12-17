package me.onj.clipman.filetransfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/**
 * Pure-JVM rules for the sending side: what an announcement says about a selection, and what the
 * ledger does with the staged bytes afterwards. No TLS and no Android API here, so these run in
 * `verify-filetransfer-kernel.ps1` as well as under Gradle.
 */
class FileTransferOutboxStoreTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var stagingRoot: File
    private lateinit var ledgerFile: File

    @Before
    fun setUp() {
        root = temporary.newFolder()
        stagingRoot = File(root, "outbox")
        ledgerFile = File(root, "outbox.json")
    }

    private fun newStore(): FileTransferOutboxStore =
        FileTransferOutboxStore(ledgerFile, stagingRoot)

    private fun staged(clipId: String, name: String, bytes: ByteArray): File {
        val folder = File(stagingRoot, clipId)
        folder.mkdirs()
        val file = File(folder, name)
        file.writeBytes(bytes)
        return file
    }

    private fun clipId(seed: String): String =
        FileTransferProtocol.sha256Hex(seed.toByteArray(Charsets.UTF_8)).substring(0, 32)

    // ---- announcement building ----

    @Test
    fun announcementCarriesNamesSizesAndDigestsForSmallFiles() {
        val clip = clipId("small")
        val first = staged(clip, "notes.txt", "hello".toByteArray())
        val second = staged(clip, "photo.png", ByteArray(64) { it.toByte() })
        val sources = listOf(
            FileTransferClipAnnouncer.Source("notes.txt", first),
            FileTransferClipAnnouncer.Source("photo.png", second)
        )

        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did:clipman:cert:abc",
            sources = sources,
            rules = FileTransferFilterRules.DEFAULT
        )
        val meta = built.meta
        assertNotNull("A selection of two small files must be announceable.", meta)
        assertEquals("", built.error)
        assertEquals(2, meta!!.files.size)
        assertEquals(2, meta.totalFiles)
        assertEquals(69L, meta.totalBytes)
        assertEquals(FileTransferClipMeta.MODE_ON_DEMAND, meta.transferMode)
        assertEquals(".txt", meta.files[0].extension)
        assertEquals("text/plain", meta.files[0].mimeType)
        assertTrue("A small file carries its digest so the receiver can verify it.", meta.files[0].hasHash)
        assertEquals(FileTransferCache.digestOf(first), meta.files[0].sha256)
        assertEquals(FileTransferProtocol.DefaultChunkSize, meta.chunkSize)
        assertTrue(meta.expiresUnixMs > meta.createdUnixMs)
        assertNull("The built announcement must pass the shared 12-step validation.", meta.validate(FileTransferLimits.DEFAULT, FileTransferProtocol.nowUnixMs()))
    }

    @Test
    fun aLargeFileIsAnnouncedWithoutADigestSoNothingIsRead() {
        val clip = clipId("large")
        val big = staged(clip, "video.mp4", ByteArray(4096))
        val rules = FileTransferFilterRules.DEFAULT.copy(autoCacheMaxBytes = 1024L)

        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did:clipman:cert:abc",
            sources = listOf(FileTransferClipAnnouncer.Source("video.mp4", big)),
            rules = rules
        )

        assertNotNull(built.meta)
        assertFalse("A file above the auto-cache limit must not be hashed up front.", built.meta!!.files[0].hasHash)
        assertEquals(".mp4", built.meta!!.files[0].extension)
        assertEquals("video/mp4", built.meta!!.files[0].mimeType)
    }

    @Test
    fun duplicateNamesFailTheWholeSelection() {
        val clip = clipId("duplicate")
        val first = staged(clip, "report.pdf", ByteArray(8))
        val otherFolder = File(stagingRoot, "${clip}b")
        otherFolder.mkdirs()
        val second = File(otherFolder, "REPORT.PDF").apply { writeBytes(ByteArray(8)) }

        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did:clipman:cert:abc",
            sources = listOf(
                FileTransferClipAnnouncer.Source("report.pdf", first),
                FileTransferClipAnnouncer.Source("REPORT.PDF", second)
            )
        )

        assertNull(built.meta)
        assertEquals("duplicate_name", built.error)
    }

    @Test
    fun aMissingSourceOrABadClipIdIsRefused() {
        val clip = clipId("missing")
        val file = staged(clip, "gone.txt", ByteArray(4))
        assertTrue(file.delete())

        val missing = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("gone.txt", file))
        )
        assertNull(missing.meta)
        assertEquals("source_missing", missing.error)

        val badId = FileTransferClipAnnouncer.buildMeta(
            clipId = "not-a-clip-id",
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("gone.txt", file))
        )
        assertNull(badId.meta)
        assertEquals("clip_id_invalid", badId.error)
    }

    // ---- ledger ----

    @Test
    fun aRecordSurvivesARestartWithItsSourcePaths() {
        val clip = clipId("roundtrip")
        val file = staged(clip, "a.txt", "abc".toByteArray())
        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("a.txt", file))
        )
        val meta = built.meta!!
        newStore().upsert(
            FileTransferOutboxStore.Record(
                clipId = clip,
                deviceName = "Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = meta.toJson(),
                sourcePaths = mutableListOf(file.absolutePath)
            )
        )

        val reloaded = newStore().find(clip)
        assertNotNull(reloaded)
        assertEquals(FileTransferOutboxStore.STATE_WAITING_DOWNLOAD, reloaded!!.state)
        assertEquals(file.absolutePath, reloaded.sourcePathFor(0))
        assertNull(reloaded.sourcePathFor(1))
        assertEquals("a.txt", reloaded.meta()!!.files[0].relativeName)
        assertFalse(reloaded.isExpired())
    }

    @Test
    fun anExpiredOfferStopsBeingActiveAndLosesItsStagedBytes() {
        val clip = clipId("expiry")
        val file = staged(clip, "old.txt", ByteArray(16))
        val store = newStore()
        val alreadyExpired = FileTransferClipMeta.fromSelection(
            clipId = clip,
            sourceDeviceId = "did",
            mode = FileTransferClipMeta.MODE_ON_DEMAND,
            files = listOf(
                FileTransferClipFile(
                    entryIndex = 0,
                    relativeName = "old.txt",
                    extension = ".txt",
                    mimeType = "text/plain",
                    size = 16,
                    modifiedUnixMs = file.lastModified(),
                    sha256 = ""
                )
            ),
            chunkSize = FileTransferProtocol.DefaultChunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs() - 10_000,
            expiresUnixMs = FileTransferProtocol.nowUnixMs() - 5_000
        )
        store.upsert(
            FileTransferOutboxStore.Record(
                clipId = clip,
                deviceName = "Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = alreadyExpired.toJson(),
                sourcePaths = mutableListOf(file.absolutePath)
            )
        )

        assertEquals(1, store.expire())
        assertEquals(FileTransferOutboxStore.STATE_EXPIRED, store.find(clip)!!.state)
        assertFalse("An expired offer is no longer active.", FileTransferOutboxStore.isActive(store.find(clip)!!.state))

        assertEquals(1, store.sweep())
        assertFalse("The staged file must be reclaimed with the offer.", file.exists())
        assertFalse(File(stagingRoot, clip).exists())
    }

    @Test
    fun sweepRemovesOrphanFoldersAndKeepsLiveOnes() {
        val live = clipId("live")
        val liveFile = staged(live, "keep.txt", ByteArray(8))
        val store = newStore()
        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = live,
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("keep.txt", liveFile))
        )
        store.upsert(
            FileTransferOutboxStore.Record(
                clipId = live,
                deviceName = "Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = built.meta!!.toJson(),
                sourcePaths = mutableListOf(liveFile.absolutePath)
            )
        )
        val orphan = File(stagingRoot, clipId("orphan"))
        orphan.mkdirs()
        File(orphan, "leftover.tmp").writeBytes(ByteArray(4))

        assertEquals(1, store.sweep())
        assertTrue("A live offer keeps its staged file.", liveFile.exists())
        assertFalse("A folder with no record is a leftover.", orphan.exists())
    }

    @Test
    fun withdrawingAnOfferDeletesItsFolderAndRecord() {
        val clip = clipId("withdraw")
        val file = staged(clip, "stop.txt", ByteArray(4))
        val store = newStore()
        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("stop.txt", file))
        )
        store.upsert(
            FileTransferOutboxStore.Record(
                clipId = clip,
                deviceName = "Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = built.meta!!.toJson(),
                sourcePaths = mutableListOf(file.absolutePath)
            )
        )

        assertTrue(store.remove(clip))
        assertNull(store.find(clip))
        assertFalse(file.exists())
        assertFalse("Removing an unknown clip is a no-op.", store.remove(clip))
    }

    @Test
    fun aServedOfferRecordsWhoDownloadedIt() {
        val clip = clipId("served")
        val file = staged(clip, "done.txt", ByteArray(4))
        val store = newStore()
        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = "did",
            sources = listOf(FileTransferClipAnnouncer.Source("done.txt", file))
        )
        store.upsert(
            FileTransferOutboxStore.Record(
                clipId = clip,
                deviceName = "Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = built.meta!!.toJson(),
                sourcePaths = mutableListOf(file.absolutePath)
            )
        )

        store.markState(
            clip,
            FileTransferOutboxStore.STATE_SERVED,
            servedDeviceName = "Work Desktop"
        )

        val record = store.find(clip)!!
        assertEquals(FileTransferOutboxStore.STATE_SERVED, record.state)
        assertEquals("Work Desktop", record.servedDeviceName)
        assertFalse("A served offer is no longer waiting for anything.", FileTransferOutboxStore.isActive(record.state))
    }
}