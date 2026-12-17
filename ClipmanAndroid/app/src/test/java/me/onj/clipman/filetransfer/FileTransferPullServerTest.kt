package me.onj.clipman.filetransfer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * The phone as a `pull` server, exercised over plain byte streams (no TLS, no Android API), so these
 * rules also run in `verify-filetransfer-kernel.ps1`.
 *
 * Every refusal the receiver can see is asserted by its wire reason, because the desktop drops the
 * download and keeps nothing when one comes back.
 */
class FileTransferPullServerTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var stagingRoot: File
    private lateinit var store: FileTransferOutboxStore

    private val chunkSize = 64 * 1024

    @Before
    fun setUp() {
        val root = temporary.newFolder()
        stagingRoot = File(root, "outbox")
        store = FileTransferOutboxStore(File(root, "outbox.json"), stagingRoot)
    }

    private fun clipId(seed: String): String =
        FileTransferProtocol.sha256Hex(seed.toByteArray(Charsets.UTF_8)).substring(0, 32)

    private data class Announced(val clipId: String, val meta: FileTransferClipMeta, val sources: List<File>)

    private fun announce(
        clipId: String,
        entries: List<Pair<String, ByteArray>>,
        withDigests: Boolean = true,
        lifetimeMillis: Long = 3_600_000L,
        now: Long = FileTransferProtocol.nowUnixMs()
    ): Announced {
        val folder = File(stagingRoot, clipId)
        folder.mkdirs()
        val sources = ArrayList<File>()
        val files = ArrayList<FileTransferClipFile>()
        entries.forEach { (name, bytes) ->
            val file = File(folder, name)
            file.writeBytes(bytes)
            sources.add(file)
            val extension = FileTransferFilter.extensionOf(name)
            files.add(
                FileTransferClipFile(
                    entryIndex = files.size,
                    relativeName = name,
                    extension = extension,
                    mimeType = FileTransferMime.typeOf(extension),
                    size = file.length(),
                    modifiedUnixMs = file.lastModified(),
                    sha256 = if (withDigests) FileTransferCache.digestOf(file) else ""
                )
            )
        }
        val meta = FileTransferClipMeta.fromSelection(
            clipId = clipId,
            sourceDeviceId = "did:clipman:cert:phone",
            mode = FileTransferClipMeta.MODE_ON_DEMAND,
            files = files,
            chunkSize = chunkSize,
            createdUnixMs = now,
            expiresUnixMs = now + lifetimeMillis
        )
        store.upsert(
            FileTransferOutboxStore.Record(
                clipId = clipId,
                deviceName = "Pixel Phone",
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = meta.toJson(),
                sourcePaths = sources.map { it.absolutePath }.toMutableList()
            )
        )
        return Announced(clipId, meta, sources)
    }

    private fun frame(type: Int, json: String): ByteArray {
        val buffer = ByteArrayOutputStream()
        FileTransferFrames.writeJson(buffer, type, json)
        return buffer.toByteArray()
    }

    private fun jsonOf(vararg pairs: Pair<String, Any?>): String =
        FileTransferJson.write(linkedMapOf(*pairs))

    private fun chunkRequest(clipId: String, entry: Int, fromChunk: Int, count: Int): ByteArray =
        frame(
            FileTransferProtocol.FrameChunkRequest,
            jsonOf(
                "transfer_id" to clipId,
                "entry_index" to entry,
                "from_chunk" to fromChunk,
                "count" to count
            )
        )

    private fun entryComplete(entry: Int): ByteArray =
        frame(
            FileTransferProtocol.FrameEntryComplete,
            jsonOf("entry" to entry, "verify" to true)
        )

    private fun hello(clipId: String, mode: String = FileTransferProtocol.ModePull): Map<String, Any?> =
        linkedMapOf(
            "protocol" to FileTransferProtocol.ProtocolIdV3,
            "mode" to mode,
            "device_id" to "did:clipman:cert:desktop",
            "device_name" to "Work Desktop",
            "transfer_id" to clipId
        )

    private class Served(
        val result: FileTransferPullServer.Result,
        val frames: List<FileTransferFrame>
    ) {
        fun chunks(): List<FileTransferChunkData> = frames.mapNotNull { FileTransferFrames.parseChunk(it) }

        fun states(): List<Map<String, Any?>> = frames
            .filter { it.type == FileTransferProtocol.FrameTaskStateUpdate }
            .map { FileTransferJson.parseObject(it.text) }

        fun entryAnswers(): List<Map<String, Any?>> = frames
            .filter { it.type == FileTransferProtocol.FrameEntryComplete }
            .map { FileTransferJson.parseObject(it.text) }

        fun errors(): List<Map<String, Any?>> = frames
            .filter { it.type == FileTransferProtocol.FrameError }
            .map { FileTransferJson.parseObject(it.text) }

        fun lastStateReason(): String {
            val last = states().lastOrNull() ?: return ""
            return FileTransferJson.getString(last, "reason")
        }
    }

    private fun serve(clipId: String, requests: List<ByteArray>, mode: String = FileTransferProtocol.ModePull): Served {
        val input = ByteArrayInputStream(requests.fold(ByteArray(0)) { acc, next -> acc + next })
        val output = ByteArrayOutputStream()
        val result = FileTransferPullServer.serve(
            input = input,
            output = output,
            hello = hello(clipId, mode),
            outbox = store
        )
        val reader = ByteArrayInputStream(output.toByteArray())
        val frames = ArrayList<FileTransferFrame>()
        while (true) {
            val frame = FileTransferFrames.read(reader) ?: break
            frames.add(frame)
        }
        return Served(result, frames)
    }

    @Test
    fun servesEveryRequestedChunkAndConfirmsTheWholeFileDigest() {
        val bytes = ByteArray(150_000) { ((it * 31 + 7) % 251).toByte() }
        val announced = announce(clipId("multi"), listOf("video.mp4" to bytes))

        val served = serve(
            announced.clipId,
            listOf(
                chunkRequest(announced.clipId, 0, 0, 3),
                entryComplete(0)
            )
        )

        assertTrue(served.result.succeeded)
        assertEquals(FileTransferPullServer.STATE_COMPLETED, served.result.state)
        assertEquals(bytes.size.toLong(), served.result.bytesSent)
        assertEquals(1, served.result.entriesVerified)
        assertEquals("Work Desktop", served.result.peerName)

        val chunks = served.chunks()
        assertEquals(3, chunks.size)
        chunks.forEach { chunk ->
            assertEquals(0, chunk.entryIndex)
            val expectedLength = minOf(chunkSize.toLong(), bytes.size.toLong() - chunk.chunkIndex.toLong() * chunkSize).toInt()
            assertEquals(expectedLength, chunk.length)
        }
        val reassembled = chunks.sortedBy { it.chunkIndex }.flatMap { it.data.toList() }.toByteArray()
        assertTrue("The served bytes must equal the staged file.", reassembled.contentEquals(bytes))

        val answer = served.entryAnswers().single()
        assertEquals(true, FileTransferJson.getBool(answer, "ok", false))
        assertEquals(FileTransferCache.digestOf(announced.sources[0]), FileTransferJson.getString(answer, "sha256"))
        assertEquals(bytes.size.toLong(), FileTransferJson.getLong(answer, "size", -1L))
        assertEquals(FileTransferPullServer.STATE_TRANSFERRING, served.states().first().let { FileTransferJson.getString(it, "state") })
    }

    @Test
    fun servesAZeroByteFileAsOneEmptyChunk() {
        val announced = announce(clipId("empty"), listOf("marker.empty" to ByteArray(0)))

        val served = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 0, 1), entryComplete(0)))

        assertTrue(served.result.succeeded)
        val chunk = served.chunks().single()
        assertEquals(0, chunk.length)
        assertEquals(0, chunk.data.size)
        assertEquals(0L, served.result.bytesSent)
        assertTrue(FileTransferJson.getBool(served.entryAnswers().single(), "ok", false))
    }

    @Test
    fun aClipThisPhoneNoLongerOffersIsRefused() {
        val served = serve(clipId("unknown"), emptyList())

        assertFalse(served.result.succeeded)
        assertEquals("clip_unknown", served.result.reason)
        val state = served.states().single()
        assertEquals(FileTransferPullServer.STATE_FAILED, FileTransferJson.getString(state, "state"))
        assertEquals("clip_unknown", FileTransferJson.getString(state, "reason"))
        assertTrue(served.chunks().isEmpty())
    }

    @Test
    fun anExpiredOfferIsRefusedWithItsOwnReason() {
        val now = FileTransferProtocol.nowUnixMs()
        val announced = announce(
            clipId("expired"),
            listOf("late.txt" to ByteArray(8)),
            lifetimeMillis = 1_000L,
            now = now - 10_000L
        )

        val served = serve(announced.clipId, emptyList())

        assertFalse(served.result.succeeded)
        assertEquals("clip_expired", served.result.reason)
        assertEquals(FileTransferPullServer.STATE_EXPIRED, served.result.state)
        assertEquals("clip_expired", served.lastStateReason())
    }

    @Test
    fun aRequestThatNamesAnotherClipOrFileIsRefused() {
        val announced = announce(clipId("range"), listOf("a.txt" to ByteArray(32)))
        val otherClip = clipId("whatever")

        val foreign = serve(announced.clipId, listOf(chunkRequest(otherClip, 0, 0, 1)))
        assertFalse(foreign.result.succeeded)
        assertEquals("clip_mismatch", foreign.result.reason)
        assertEquals("clip_mismatch", FileTransferJson.getString(foreign.errors().single(), "reason"))

        val farEntry = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 3, 0, 1)))
        assertEquals("entry_out_of_range", farEntry.result.reason)

        val pastEnd = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 1, 1)))
        assertEquals("chunk_out_of_range", pastEnd.result.reason)

        val tooMany = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 0, 65)))
        assertEquals("chunk_request_invalid", tooMany.result.reason)

        val negative = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, -1, 1)))
        assertEquals("chunk_request_invalid", negative.result.reason)
    }

    @Test
    fun aFileThatChangedAfterTheAnnouncementStopsTheDownload() {
        val announced = announce(clipId("grow"), listOf("grow.bin" to ByteArray(64) { 7 }))
        announced.sources[0].writeBytes(ByteArray(96) { 7 })

        val served = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 0, 1)))

        assertFalse(served.result.succeeded)
        assertEquals("source_changed", served.result.reason)
        assertTrue("No byte may be served from a file that changed.", served.chunks().isEmpty())
        assertEquals("source_changed", FileTransferJson.getString(served.errors().single(), "reason"))
    }

    @Test
    fun entryCompleteRefusesContentThatNoLongerMatchesTheAnnouncedDigest() {
        val bytes = ByteArray(4096) { ((it * 13) % 251).toByte() }
        val announced = announce(clipId("rewrite"), listOf("same-size.bin" to bytes))
        // Same length, different content: only the whole-file digest can catch this.
        announced.sources[0].writeBytes(ByteArray(4096) { 9 })

        val served = serve(
            announced.clipId,
            listOf(chunkRequest(announced.clipId, 0, 0, 1), entryComplete(0))
        )

        assertFalse(served.result.succeeded)
        assertEquals("source_changed", served.result.reason)
        assertEquals(1, served.chunks().size)
        val answer = served.entryAnswers().single()
        assertEquals(false, FileTransferJson.getBool(answer, "ok", false))
        assertEquals("source_changed", FileTransferJson.getString(answer, "reason"))
        assertEquals("", FileTransferJson.getString(answer, "sha256"))
    }

    @Test
    fun aMissingStagedFileIsReportedAsMissing() {
        val announced = announce(clipId("vanish"), listOf("vanish.txt" to ByteArray(16)))
        assertTrue(announced.sources[0].delete())

        val served = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 0, 1)))

        assertFalse(served.result.succeeded)
        assertEquals("source_missing", served.result.reason)
    }

    @Test
    fun theReceiverCancellingIsReportedAsCancelledByPeer() {
        val announced = announce(clipId("cancel"), listOf("cancel.txt" to ByteArray(16)))

        val served = serve(
            announced.clipId,
            listOf(frame(FileTransferProtocol.FrameCancel, "{}"))
        )

        assertFalse(served.result.succeeded)
        assertTrue(served.result.cancelled)
        assertEquals("cancelled_by_peer", served.result.reason)
        assertEquals(FileTransferPullServer.STATE_CANCELLED, FileTransferJson.getString(served.states().last(), "state"))
    }

    @Test
    fun anUnexpectedMessageAndAWrongModeAreRefused() {
        val announced = announce(clipId("odd"), listOf("odd.txt" to ByteArray(8)))

        val odd = serve(announced.clipId, listOf(frame(FileTransferProtocol.FrameHello, "{}")))
        assertEquals("unexpected_frame", odd.result.reason)

        val wrongMode = serve(announced.clipId, emptyList(), mode = FileTransferProtocol.ModeClipMeta)
        assertEquals("mode_not_supported", wrongMode.result.reason)
        assertNotNull(wrongMode.states().firstOrNull())
    }

    @Test
    fun aPeerThatHangsUpMidSessionLeavesTheOfferWaiting() {
        val announced = announce(clipId("hangup"), listOf("hang.txt" to ByteArray(32)))

        val served = serve(announced.clipId, listOf(chunkRequest(announced.clipId, 0, 0, 1)))

        assertFalse(served.result.succeeded)
        assertEquals("peer_closed", served.result.reason)
        assertEquals("PAUSED", served.result.state)
        assertEquals(
            "An interrupted download must not throw the offer away.",
            FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
            store.find(announced.clipId)!!.state
        )
    }
}