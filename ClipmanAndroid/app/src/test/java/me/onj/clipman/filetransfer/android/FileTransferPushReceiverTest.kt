package me.onj.clipman.filetransfer

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * Loopback mTLS tests for [FileTransferPushReceiver] dispatched through [FileTransferListener].
 */
class FileTransferPushReceiverTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var trustStore: FileTransferTrustStore
    private lateinit var inboxStore: FileTransferInboxStore
    private lateinit var cache: FileTransferCache
    private var activeListener: FileTransferListener? = null

    @Before
    fun setUp() {
        root = temporary.newFolder()
        trustStore = FileTransferTrustStore(File(root, "trust.json"))
        inboxStore = FileTransferInboxStore(File(root, "inbox.json"))
        cache = FileTransferCache(File(root, "cache"))

        val desktop = TestTlsFixtures.desktop
        trustStore.upsert(
            FileTransferTrustStore.Device(
                deviceId = desktop.deviceId,
                name = desktop.name,
                certificatePin = desktop.certificatePin,
                publicKeyB64 = desktop.relayPublicKeyB64,
                receiveAllowed = true,
                pairedUnixMs = FileTransferProtocol.nowUnixMs(),
                address = "127.0.0.1",
                port = 47777
            )
        )
    }

    @After
    fun tearDown() {
        activeListener?.close()
        activeListener = null
    }

    private fun startListener(
        onInboxChanged: () -> Unit = {},
        onCached: (String, Int) -> Unit = { _, _ -> }
    ): FileTransferListener {
        val listener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(TestTlsFixtures.phone),
            identity = TestTlsFixtures.phone.localIdentity,
            trustStore = trustStore,
            inboxStore = inboxStore,
            cache = cache,
            onInboxChanged = onInboxChanged,
            onCached = onCached
        )
        listener.start()
        activeListener = listener
        return listener
    }

    private fun sendV1TransferHello(output: BufferedOutputStream, transferId: String) {
        val desktop = TestTlsFixtures.desktop
        FileTransferFrames.writeJson(
            output,
            FileTransferProtocol.FrameHello,
            FileTransferJson.write(
                linkedMapOf<String, Any?>(
                    "protocol" to FileTransferProtocol.ProtocolIdV1,
                    "mode" to FileTransferProtocol.ModeTransfer,
                    "device_id" to desktop.deviceId,
                    "device_name" to desktop.name,
                    "transfer_id" to transferId,
                    "listen_port" to 47777
                )
            )
        )
    }

    private fun sha256Bytes(data: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(data)

    @Test
    fun multiFileAndZeroBytePushSucceedsAndTransitionsInboxStates() {
        val transferId = "1023456789abcdef0123456789abcdef"
        val observedStates = Collections.synchronizedList(ArrayList<String>())
        val cachedLatch = CountDownLatch(1)
        val listener = startListener(
            onInboxChanged = {
                inboxStore.find(transferId)?.state?.let { observedStates.add(it) }
            },
            onCached = { clipId, _ ->
                if (clipId == transferId) cachedLatch.countDown()
            }
        )

        val file0Bytes = "Hello from desktop push!".toByteArray(Charsets.UTF_8)
        val file1Bytes = ByteArray(0)
        val file3Bytes = ByteArray(1500) { (it * 31 + 7).toByte() }

        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = TestTlsFixtures.desktop.deviceId,
            sourceDeviceName = TestTlsFixtures.desktop.name,
            rootName = "clip-bundle",
            layout = FileTransferProtocol.LayoutSingleRoot,
            totalFiles = 3,
            totalDirectories = 1,
            totalBytes = (file0Bytes.size + file1Bytes.size + file3Bytes.size).toLong(),
            chunkSize = FileTransferProtocol.MinimumChunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = FileTransferProtocol.nowUnixMs() + 3_600_000L
        ).apply {
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e0",
                    relativePath = "hello.txt",
                    type = FileTransferProtocol.EntryFile,
                    size = file0Bytes.size.toLong(),
                    sha256 = FileTransferProtocol.sha256Hex(file0Bytes),
                    modifiedTime = 1_765_000_000L
                )
            )
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e1",
                    relativePath = "empty.txt",
                    type = FileTransferProtocol.EntryFile,
                    size = 0L,
                    sha256 = FileTransferProtocol.sha256Hex(file1Bytes),
                    modifiedTime = 1_765_000_000L
                )
            )
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e2",
                    relativePath = "nested",
                    type = FileTransferProtocol.EntryDirectory
                )
            )
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e3",
                    relativePath = "nested/data.bin",
                    type = FileTransferProtocol.EntryFile,
                    size = file3Bytes.size.toLong(),
                    sha256 = FileTransferProtocol.sha256Hex(file3Bytes),
                    modifiedTime = 1_765_000_000L
                )
            )
        }

        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            TestTlsFixtures.phone.certificatePin
        ).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            sendV1TransferHello(output, transferId)
            val helloAck = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(helloAck, "ok"))

            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())

            val manifestResultFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameManifestResult, manifestResultFrame.type)
            val manifestResult = FileTransferJson.parseObject(manifestResultFrame.text)
            assertTrue(FileTransferJson.getBool(manifestResult, "accepted"))
            assertTrue(FileTransferJson.getArray(manifestResult, "received").isEmpty())

            val acceptedUpdate = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, acceptedUpdate.type)
            assertEquals("ACCEPTED", FileTransferJson.getString(FileTransferJson.parseObject(acceptedUpdate.text), "state"))

            val filePayloads = listOf(0 to file0Bytes, 1 to file1Bytes, 3 to file3Bytes)
            for ((entryIdx, bytes) in filePayloads) {
                FileTransferFrames.writeChunk(output, entryIdx, 0, sha256Bytes(bytes), bytes)
                val chunkResultFrame = FileTransferFrames.read(input)!!
                assertEquals(FileTransferProtocol.FrameChunkResult, chunkResultFrame.type)
                val chunkResult = FileTransferJson.parseObject(chunkResultFrame.text)
                assertTrue(FileTransferJson.getBool(chunkResult, "ok"))
                assertEquals(entryIdx, FileTransferJson.getInt(chunkResult, "entry", -1))
                assertEquals(0, FileTransferJson.getInt(chunkResult, "chunk", -1))

                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameEntryComplete,
                    FileTransferJson.write(linkedMapOf("entry" to entryIdx))
                )
                val entryCompleteFrame = FileTransferFrames.read(input)!!
                assertEquals(FileTransferProtocol.FrameEntryComplete, entryCompleteFrame.type)
                val entryComplete = FileTransferJson.parseObject(entryCompleteFrame.text)
                assertTrue(FileTransferJson.getBool(entryComplete, "ok"))
                assertEquals(entryIdx, FileTransferJson.getInt(entryComplete, "entry", -1))
            }

            val verifyingUpdate = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, verifyingUpdate.type)
            assertEquals("VERIFYING", FileTransferJson.getString(FileTransferJson.parseObject(verifyingUpdate.text), "state"))

            val completedUpdate = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, completedUpdate.type)
            assertEquals("COMPLETED", FileTransferJson.getString(FileTransferJson.parseObject(completedUpdate.text), "state"))
        }

        assertTrue(cachedLatch.await(5, TimeUnit.SECONDS))
        assertEquals(
            listOf(
                FileTransferInboxStore.STATE_WAITING_TRANSFER,
                FileTransferInboxStore.STATE_TRANSFERRING,
                FileTransferInboxStore.STATE_CACHED
            ),
            observedStates
        )

        val record = inboxStore.find(transferId)
        assertNotNull(record)
        assertEquals(FileTransferInboxStore.STATE_CACHED, record!!.state)
        assertEquals(3, record.cachedPaths.size)

        val cachedEntries = cache.entriesFor(transferId)
        assertEquals(3, cachedEntries.size)
        assertArrayEquals(file0Bytes, File(cachedEntries[0].path).readBytes())
        assertArrayEquals(file1Bytes, File(cachedEntries[1].path).readBytes())
        assertEquals(0L, File(cachedEntries[1].path).length())
        assertArrayEquals(file3Bytes, File(cachedEntries[2].path).readBytes())
    }

    @Test
    fun tamperedChunkSha256FailsAndDoesNotCommitToCache() {
        val transferId = "2023456789abcdef0123456789abcdef"
        val failedLatch = CountDownLatch(1)
        val listener = startListener(
            onInboxChanged = {
                if (inboxStore.find(transferId)?.state == FileTransferInboxStore.STATE_FAILED) {
                    failedLatch.countDown()
                }
            }
        )

        val content = ByteArray(1024) { (it and 0xFF).toByte() }
        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = TestTlsFixtures.desktop.deviceId,
            sourceDeviceName = TestTlsFixtures.desktop.name,
            rootName = "bad-chunk.bin",
            layout = FileTransferProtocol.LayoutFlat,
            totalFiles = 1,
            totalDirectories = 0,
            totalBytes = content.size.toLong(),
            chunkSize = FileTransferProtocol.MinimumChunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = FileTransferProtocol.nowUnixMs() + 3_600_000L
        ).apply {
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e0",
                    relativePath = "bad-chunk.bin",
                    type = FileTransferProtocol.EntryFile,
                    size = content.size.toLong(),
                    sha256 = FileTransferProtocol.sha256Hex(content)
                )
            )
        }

        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            TestTlsFixtures.phone.certificatePin
        ).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            sendV1TransferHello(output, transferId)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "ok"))
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())
            assertEquals(FileTransferProtocol.FrameManifestResult, FileTransferFrames.read(input)!!.type)
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, FileTransferFrames.read(input)!!.type)

            val tamperedSha = sha256Bytes(content).also { it[0] = (it[0].toInt() xor 0xFF).toByte() }
            FileTransferFrames.writeChunk(output, 0, 0, tamperedSha, content)

            val chunkResult = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameChunkResult, chunkResult.type)
            val chunkJson = FileTransferJson.parseObject(chunkResult.text)
            assertFalse(FileTransferJson.getBool(chunkJson, "ok", true))
            assertEquals("chunk_digest_mismatch", FileTransferJson.getString(chunkJson, "reason"))

            val failedUpdate = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, failedUpdate.type)
            val failedJson = FileTransferJson.parseObject(failedUpdate.text)
            assertEquals("FAILED", FileTransferJson.getString(failedJson, "state"))
            assertEquals("chunk_digest_mismatch", FileTransferJson.getString(failedJson, "reason"))
        }

        assertTrue(failedLatch.await(5, TimeUnit.SECONDS))
        assertTrue(cache.entriesFor(transferId).isEmpty())
        assertEquals(FileTransferInboxStore.STATE_FAILED, inboxStore.find(transferId)?.state)
    }

    @Test
    fun wholeFileSha256MismatchAtEntryCompleteDeletesPartAndFails() {
        val transferId = "3023456789abcdef0123456789abcdef"
        val failedLatch = CountDownLatch(1)
        val listener = startListener(
            onInboxChanged = {
                if (inboxStore.find(transferId)?.state == FileTransferInboxStore.STATE_FAILED) {
                    failedLatch.countDown()
                }
            }
        )

        val content = "actual payload bytes".toByteArray(Charsets.UTF_8)
        val wrongWholeFileDigest = "f".repeat(64)
        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = TestTlsFixtures.desktop.deviceId,
            sourceDeviceName = TestTlsFixtures.desktop.name,
            rootName = "bad-file.txt",
            layout = FileTransferProtocol.LayoutFlat,
            totalFiles = 1,
            totalDirectories = 0,
            totalBytes = content.size.toLong(),
            chunkSize = FileTransferProtocol.MinimumChunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = FileTransferProtocol.nowUnixMs() + 3_600_000L
        ).apply {
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e0",
                    relativePath = "bad-file.txt",
                    type = FileTransferProtocol.EntryFile,
                    size = content.size.toLong(),
                    sha256 = wrongWholeFileDigest
                )
            )
        }

        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            TestTlsFixtures.phone.certificatePin
        ).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            sendV1TransferHello(output, transferId)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "ok"))
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())
            assertEquals(FileTransferProtocol.FrameManifestResult, FileTransferFrames.read(input)!!.type)
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, FileTransferFrames.read(input)!!.type)

            FileTransferFrames.writeChunk(output, 0, 0, sha256Bytes(content), content)
            val chunkResult = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(chunkResult, "ok"))

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameEntryComplete,
                FileTransferJson.write(linkedMapOf("entry" to 0))
            )

            val entryCompleteFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameEntryComplete, entryCompleteFrame.type)
            val entryComplete = FileTransferJson.parseObject(entryCompleteFrame.text)
            assertFalse(FileTransferJson.getBool(entryComplete, "ok", true))
            assertEquals("file_digest_mismatch", FileTransferJson.getString(entryComplete, "reason"))

            val failedUpdate = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, failedUpdate.type)
            assertEquals("FAILED", FileTransferJson.getString(FileTransferJson.parseObject(failedUpdate.text), "state"))
        }

        assertTrue(failedLatch.await(5, TimeUnit.SECONDS))
        assertFalse(cache.partFile(transferId, 0).exists())
        assertTrue(cache.entriesFor(transferId).isEmpty())
        assertEquals(FileTransferInboxStore.STATE_FAILED, inboxStore.find(transferId)?.state)
    }

    @Test
    fun unsafeManifestPathsRefusedWithErrorFrameAndNothingWritten() {
        val listener = startListener()
        val dummyDigest = FileTransferProtocol.sha256Hex("x".toByteArray())
        val cases = listOf(
            Triple("4023456789abcdef0123456789abcdef", "../escape.txt", "path_traversal"),
            Triple("5023456789abcdef0123456789abcdef", "a\\b.txt", "wrong_separator"),
            Triple("6023456789abcdef0123456789abcdef", "CON.txt", "reserved_name")
        )

        for ((transferId, relativePath, expectedReason) in cases) {
            val manifest = FileTransferManifest(
                protocol = FileTransferProtocol.ProtocolIdV1,
                transferId = transferId,
                sourceDeviceId = TestTlsFixtures.desktop.deviceId,
                sourceDeviceName = TestTlsFixtures.desktop.name,
                rootName = "bundle",
                layout = FileTransferProtocol.LayoutFlat,
                totalFiles = 1,
                totalDirectories = 0,
                totalBytes = 1L,
                chunkSize = FileTransferProtocol.MinimumChunkSize,
                createdUnixMs = FileTransferProtocol.nowUnixMs(),
                expiresUnixMs = FileTransferProtocol.nowUnixMs() + 3_600_000L
            ).apply {
                entries.add(
                    FileTransferManifestEntry(
                        entryId = "e0",
                        relativePath = relativePath,
                        type = FileTransferProtocol.EntryFile,
                        size = 1L,
                        sha256 = dummyDigest
                    )
                )
            }

            TestTlsFixtures.openTlsClient(
                "127.0.0.1",
                listener.port,
                TestTlsFixtures.desktop,
                TestTlsFixtures.phone.certificatePin
            ).use { socket ->
                val input = BufferedInputStream(socket.inputStream)
                val output = BufferedOutputStream(socket.outputStream)

                sendV1TransferHello(output, transferId)
                assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "ok"))
                FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())

                val errorFrame = FileTransferFrames.read(input)!!
                assertEquals(FileTransferProtocol.FrameError, errorFrame.type)
                val errorJson = FileTransferJson.parseObject(errorFrame.text)
                assertEquals(expectedReason, FileTransferJson.getString(errorJson, "reason"))
                assertNull(FileTransferFrames.read(input))
            }

            assertTrue(cache.entriesFor(transferId).isEmpty())
            assertFalse(cache.clipFolder(transferId).exists())
            assertNull(inboxStore.find(transferId))
        }
    }

    @Test
    fun resumeSkipsVerifiedChunkZeroAndCompletesTransfer() {
        val transferId = "7023456789abcdef0123456789abcdef"
        val chunkSize = FileTransferProtocol.MinimumChunkSize // 65536
        val fileSize = 70_000
        val fullBytes = ByteArray(fileSize) { (it * 13 + 3).toByte() }
        val chunk0 = fullBytes.copyOfRange(0, chunkSize)
        val chunk1 = fullBytes.copyOfRange(chunkSize, fileSize)

        val firstFailedLatch = CountDownLatch(1)
        val cachedLatch = CountDownLatch(1)
        val listener = startListener(
            onInboxChanged = {
                if (inboxStore.find(transferId)?.state == FileTransferInboxStore.STATE_FAILED) {
                    firstFailedLatch.countDown()
                }
            },
            onCached = { clipId, _ ->
                if (clipId == transferId) cachedLatch.countDown()
            }
        )

        val manifest = FileTransferManifest(
            protocol = FileTransferProtocol.ProtocolIdV1,
            transferId = transferId,
            sourceDeviceId = TestTlsFixtures.desktop.deviceId,
            sourceDeviceName = TestTlsFixtures.desktop.name,
            rootName = "large.bin",
            layout = FileTransferProtocol.LayoutFlat,
            totalFiles = 1,
            totalDirectories = 0,
            totalBytes = fileSize.toLong(),
            chunkSize = chunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = FileTransferProtocol.nowUnixMs() + 3_600_000L
        ).apply {
            entries.add(
                FileTransferManifestEntry(
                    entryId = "e0",
                    relativePath = "large.bin",
                    type = FileTransferProtocol.EntryFile,
                    size = fileSize.toLong(),
                    sha256 = FileTransferProtocol.sha256Hex(fullBytes)
                )
            )
        }

        // First session: send chunk 0, verify CHUNK_RESULT, then drop connection before chunk 1.
        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            TestTlsFixtures.phone.certificatePin
        ).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            sendV1TransferHello(output, transferId)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "ok"))
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())
            assertEquals(FileTransferProtocol.FrameManifestResult, FileTransferFrames.read(input)!!.type)
            assertEquals(FileTransferProtocol.FrameTaskStateUpdate, FileTransferFrames.read(input)!!.type)

            FileTransferFrames.writeChunk(output, 0, 0, sha256Bytes(chunk0), chunk0)
            val chunk0Ack = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(chunk0Ack, "ok"))
        }

        assertTrue("First session should mark inbox FAILED on disconnect", firstFailedLatch.await(5, TimeUnit.SECONDS))

        // Second session: server advertises entry 0 chunk 0 in MANIFEST_RESULT.received; client sends only chunk 1.
        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            TestTlsFixtures.phone.certificatePin
        ).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            sendV1TransferHello(output, transferId)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "ok"))
            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameManifest, manifest.toJson())

            val manifestResultFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameManifestResult, manifestResultFrame.type)
            val manifestResult = FileTransferJson.parseObject(manifestResultFrame.text)
            assertTrue(FileTransferJson.getBool(manifestResult, "accepted"))

            val received = FileTransferJson.getArray(manifestResult, "received")
            assertEquals(1, received.size)
            @Suppress("UNCHECKED_CAST")
            val entryRec = received[0] as Map<String, Any?>
            assertEquals(0, FileTransferJson.getInt(entryRec, "entry", -1))
            val chunkIndices = FileTransferJson.getArray(entryRec, "chunks").map { (it as Number).toInt() }
            assertEquals(listOf(0), chunkIndices)

            val acceptedUpdate = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertEquals("ACCEPTED", FileTransferJson.getString(acceptedUpdate, "state"))
            assertEquals(chunkSize.toLong(), FileTransferJson.getLong(acceptedUpdate, "bytes_received"))

            FileTransferFrames.writeChunk(output, 0, 1, sha256Bytes(chunk1), chunk1)
            val chunk1Ack = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(chunk1Ack, "ok"))
            assertEquals(1, FileTransferJson.getInt(chunk1Ack, "chunk", -1))

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameEntryComplete,
                FileTransferJson.write(linkedMapOf("entry" to 0))
            )
            val entryComplete = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(entryComplete, "ok"))

            assertEquals("VERIFYING", FileTransferJson.getString(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "state"))
            assertEquals("COMPLETED", FileTransferJson.getString(FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text), "state"))
        }

        assertTrue(cachedLatch.await(5, TimeUnit.SECONDS))
        assertEquals(FileTransferInboxStore.STATE_CACHED, inboxStore.find(transferId)?.state)
        val cachedEntries = cache.entriesFor(transferId)
        assertEquals(1, cachedEntries.size)
        assertArrayEquals(fullBytes, File(cachedEntries[0].path).readBytes())
    }
}
