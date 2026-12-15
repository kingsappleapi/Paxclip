package me.onj.clipman.filetransfer

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket

/**
 * Loopback mTLS tests for [FileTransferPuller] against a mock v3 `FileTransferPullServer`.
 */
class FileTransferPullerTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var cache: FileTransferCache

    @Before
    fun setUp() {
        cache = FileTransferCache(temporary.newFolder())
    }

    private data class RecordedChunkRequest(
        val transferId: String,
        val entryIndex: Int,
        val fromChunk: Int,
        val count: Int
    )

    private fun startMockPullServer(
        files: List<ByteArray>,
        chunkSize: Int,
        sendMidBatchPing: Boolean = false,
        tamperChunkDigest: Boolean = false,
        mismatchEntrySha256: Boolean = false,
        recordedRequests: MutableList<RecordedChunkRequest> = Collections.synchronizedList(ArrayList()),
        pongCount: AtomicInteger = AtomicInteger(0),
        serverError: AtomicReference<Throwable?> = AtomicReference(null)
    ): Pair<Int, Thread> {
        val desktop = TestTlsFixtures.desktop
        val phone = TestTlsFixtures.phone
        val serverSocket = TestTlsFixtures.serverSocketFactory(desktop).createServerSocket(0) as SSLServerSocket
        serverSocket.needClientAuth = true
        FileTransferTls.configureProtocols(serverSocket)
        val port = serverSocket.localPort

        val thread = Thread({
            try {
                serverSocket.use { srv ->
                    srv.soTimeout = 10_000
                    (srv.accept() as SSLSocket).use { socket ->
                        socket.soTimeout = 10_000
                        FileTransferTls.configureProtocols(socket)
                        socket.startHandshake()

                        val input = BufferedInputStream(socket.inputStream)
                        val output = BufferedOutputStream(socket.outputStream)

                        val helloFrame = FileTransferFrames.read(input)
                            ?: error("Expected HELLO frame")
                        assertEquals(FileTransferProtocol.FrameHello, helloFrame.type)
                        val hello = FileTransferJson.parseObject(helloFrame.text)
                        assertEquals(FileTransferProtocol.ProtocolIdV3, FileTransferJson.getString(hello, "protocol"))
                        assertEquals(FileTransferProtocol.ModePull, FileTransferJson.getString(hello, "mode"))
                        assertEquals(phone.deviceId, FileTransferJson.getString(hello, "device_id"))
                        val transferId = FileTransferJson.getString(hello, "transfer_id")

                        FileTransferFrames.writeJson(
                            output,
                            FileTransferProtocol.FrameHelloAck,
                            FileTransferJson.write(
                                linkedMapOf<String, Any?>(
                                    "protocol" to FileTransferProtocol.ProtocolIdV3,
                                    "mode" to FileTransferProtocol.ModePull,
                                    "ok" to true,
                                    "device_id" to desktop.deviceId,
                                    "device_name" to desktop.name
                                )
                            )
                        )
                        FileTransferFrames.writeTaskState(output, transferId, "TRANSFERRING", 0L)

                        var bytesSent = 0L
                        var pingSent = false
                        while (true) {
                            val frame = FileTransferFrames.read(input) ?: break
                            when (frame.type) {
                                FileTransferProtocol.FramePong -> pongCount.incrementAndGet()
                                FileTransferProtocol.FrameChunkRequest -> {
                                    val req = FileTransferJson.parseObject(frame.text)
                                    val entryIndex = FileTransferJson.getInt(req, "entry_index", -1)
                                    val fromChunk = FileTransferJson.getInt(req, "from_chunk", -1)
                                    val count = FileTransferJson.getInt(req, "count", 0)
                                    recordedRequests.add(
                                        RecordedChunkRequest(
                                            FileTransferJson.getString(req, "transfer_id"),
                                            entryIndex,
                                            fromChunk,
                                            count
                                        )
                                    )

                                    val content = files[entryIndex]
                                    for (i in 0 until count) {
                                        val chunkIdx = fromChunk + i
                                        val start = chunkIdx * chunkSize
                                        val end = minOf(content.size, start + chunkSize)
                                        val slice = if (start >= content.size) ByteArray(0) else content.copyOfRange(start, end)
                                        val digest = MessageDigest.getInstance("SHA-256").digest(slice)
                                        if (tamperChunkDigest) {
                                            digest[0] = (digest[0].toInt() xor 0xFF).toByte()
                                        }
                                        FileTransferFrames.writeChunk(output, entryIndex, chunkIdx, digest, slice)
                                        bytesSent += slice.size

                                        if (sendMidBatchPing && !pingSent && entryIndex == 0 && i == 0 && count > 1) {
                                            pingSent = true
                                            FileTransferFrames.writeJson(output, FileTransferProtocol.FramePing, "{}")
                                            val pong = FileTransferFrames.read(input)
                                                ?: error("Client closed without answering PING")
                                            assertEquals(FileTransferProtocol.FramePong, pong.type)
                                            pongCount.incrementAndGet()
                                        }
                                    }
                                }
                                FileTransferProtocol.FrameEntryComplete -> {
                                    val req = FileTransferJson.parseObject(frame.text)
                                    val entryIndex = FileTransferJson.getInt(req, "entry", -1)
                                    assertTrue(FileTransferJson.getBool(req, "verify", false))

                                    val actualSha = FileTransferProtocol.sha256Hex(files[entryIndex])
                                    val replySha = if (mismatchEntrySha256) "f".repeat(64) else actualSha
                                    FileTransferFrames.writeJson(
                                        output,
                                        FileTransferProtocol.FrameEntryComplete,
                                        FileTransferJson.write(
                                            linkedMapOf<String, Any?>(
                                                "entry" to entryIndex,
                                                "ok" to true,
                                                "sha256" to replySha
                                            )
                                        )
                                    )
                                    if (entryIndex == files.lastIndex) {
                                        try {
                                            FileTransferFrames.writeTaskState(output, transferId, "COMPLETED", bytesSent)
                                        } catch (_: IOException) {
                                            // Puller may close immediately after verifying the final ENTRY_COMPLETE.
                                        }
                                    }
                                }
                                else -> error("Unexpected frame type from puller: ${frame.type}")
                            }
                        }
                    }
                }
            } catch (_: IOException) {
                // Expected if puller aborts on validation error.
            } catch (t: Throwable) {
                serverError.compareAndSet(null, t)
            }
        }, "mock-v3-pull-server").apply {
            isDaemon = true
            start()
        }
        return port to thread
    }

    private fun buildClipMeta(
        clipId: String,
        files: List<Pair<String, ByteArray>>,
        chunkSize: Int
    ): FileTransferClipMeta {
        val now = FileTransferProtocol.nowUnixMs()
        val clipFiles = files.mapIndexed { idx, (name, data) ->
            val ext = FileTransferFilter.extensionOf(name)
            FileTransferClipFile(
                entryIndex = idx,
                relativeName = name,
                extension = ext,
                mimeType = FileTransferMime.typeOf(ext),
                size = data.size.toLong(),
                modifiedUnixMs = 1_765_000_000_000L,
                sha256 = FileTransferProtocol.sha256Hex(data)
            )
        }
        return FileTransferClipMeta.fromSelection(
            clipId = clipId,
            sourceDeviceId = TestTlsFixtures.desktop.deviceId,
            mode = FileTransferClipMeta.MODE_ON_DEMAND,
            files = clipFiles,
            chunkSize = chunkSize,
            createdUnixMs = now,
            expiresUnixMs = now + 3_600_000L
        )
    }

    @Test
    fun pullMultiFileClipWithMidBatchPingSucceedsAndCommitsVerifiedFiles() {
        val chunkSize = FileTransferProtocol.MinimumChunkSize // 65536
        val file0 = ByteArray(140_000) { (it * 17 + 1).toByte() } // 3 chunks
        val file1 = ByteArray(0) // 0-byte file
        val file2 = ByteArray(5_000) { (it * 29 + 5).toByte() } // 1 chunk

        val clipId = "a023456789abcdef0123456789abcdef"
        val meta = buildClipMeta(
            clipId = clipId,
            files = listOf("alpha.txt" to file0, "zero.bin" to file1, "photo.jpg" to file2),
            chunkSize = chunkSize
        )

        val pongCount = AtomicInteger(0)
        val serverError = AtomicReference<Throwable?>(null)
        val (port, serverThread) = startMockPullServer(
            files = listOf(file0, file1, file2),
            chunkSize = chunkSize,
            sendMidBatchPing = true,
            pongCount = pongCount,
            serverError = serverError
        )

        val progress = ArrayList<Pair<Long, Long>>()
        val puller = FileTransferPuller(cache)
        val result = puller.pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.phone,
                TestTlsFixtures.desktop.certificatePin
            ),
            host = "127.0.0.1",
            port = port,
            deviceId = TestTlsFixtures.phone.deviceId,
            deviceName = TestTlsFixtures.phone.name,
            meta = meta,
            onProgress = { received, total -> progress.add(received to total) }
        )

        serverThread.join(5_000)
        assertNull("Mock pull server threw: ${serverError.get()}", serverError.get())
        assertTrue("Expected pull to succeed, got ${result.reason}: ${result.message}", result.succeeded)
        assertEquals(3, result.cachedPaths.size)
        assertEquals("Mid-batch FramePing must receive FramePong", 1, pongCount.get())
        assertTrue(progress.isNotEmpty())
        assertEquals(meta.totalBytes, progress.last().first)

        val entries = cache.entriesFor(clipId)
        assertEquals(3, entries.size)
        assertArrayEquals(file0, File(entries[0].path).readBytes())
        assertArrayEquals(file1, File(entries[1].path).readBytes())
        assertArrayEquals(file2, File(entries[2].path).readBytes())
        assertFalse(cache.partFile(clipId, 0).exists())
        assertFalse(cache.partFile(clipId, 1).exists())
        assertFalse(cache.partFile(clipId, 2).exists())
    }

    @Test
    fun pullFailsWithoutCommittingWhenEntryCompleteSha256Mismatches() {
        val chunkSize = FileTransferProtocol.MinimumChunkSize
        val file0 = "payload for entry sha mismatch".toByteArray(Charsets.UTF_8)
        val clipId = "b023456789abcdef0123456789abcdef"
        val meta = buildClipMeta(clipId, listOf("bad.txt" to file0), chunkSize)

        val serverError = AtomicReference<Throwable?>(null)
        val (port, serverThread) = startMockPullServer(
            files = listOf(file0),
            chunkSize = chunkSize,
            mismatchEntrySha256 = true,
            serverError = serverError
        )

        val result = FileTransferPuller(cache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.phone,
                TestTlsFixtures.desktop.certificatePin
            ),
            host = "127.0.0.1",
            port = port,
            deviceId = TestTlsFixtures.phone.deviceId,
            deviceName = TestTlsFixtures.phone.name,
            meta = meta
        )

        serverThread.join(5_000)
        assertNull("Mock pull server threw: ${serverError.get()}", serverError.get())
        assertFalse(result.succeeded)
        assertEquals("file_digest_mismatch", result.reason)
        assertTrue(cache.entriesFor(clipId).isEmpty())
        assertFalse(cache.partFile(clipId, 0).exists())
    }

    @Test
    fun pullFailsWithoutCommittingWhenChunkDigestIsTampered() {
        val chunkSize = FileTransferProtocol.MinimumChunkSize
        val file0 = ByteArray(1024) { (it * 7).toByte() }
        val clipId = "c023456789abcdef0123456789abcdef"
        val meta = buildClipMeta(clipId, listOf("tampered.bin" to file0), chunkSize)

        val serverError = AtomicReference<Throwable?>(null)
        val (port, serverThread) = startMockPullServer(
            files = listOf(file0),
            chunkSize = chunkSize,
            tamperChunkDigest = true,
            serverError = serverError
        )

        val result = FileTransferPuller(cache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.phone,
                TestTlsFixtures.desktop.certificatePin
            ),
            host = "127.0.0.1",
            port = port,
            deviceId = TestTlsFixtures.phone.deviceId,
            deviceName = TestTlsFixtures.phone.name,
            meta = meta
        )

        serverThread.join(5_000)
        assertNull("Mock pull server threw: ${serverError.get()}", serverError.get())
        assertFalse(result.succeeded)
        assertEquals("chunk_digest_mismatch", result.reason)
        assertTrue(cache.entriesFor(clipId).isEmpty())
    }

    @Test
    fun pullResumesFromAlignedPartPrefixAfterTruncatingUnalignedTail() {
        val chunkSize = FileTransferProtocol.MinimumChunkSize // 65536
        val fileSize = 70_000
        val file0 = ByteArray(fileSize) { (it * 19 + 11).toByte() }
        val clipId = "d023456789abcdef0123456789abcdef"
        val meta = buildClipMeta(clipId, listOf("resumed.bin" to file0), chunkSize)

        // Pre-populate chunk 0 plus a 10-byte unaligned tail to verify truncation + from_chunk=1.
        val part = cache.partFile(clipId, 0)
        part.parentFile?.mkdirs()
        part.writeBytes(file0.copyOfRange(0, chunkSize) + ByteArray(10) { 0x7F })
        assertEquals((chunkSize + 10).toLong(), part.length())

        val recordedRequests = Collections.synchronizedList(ArrayList<RecordedChunkRequest>())
        val serverError = AtomicReference<Throwable?>(null)
        val (port, serverThread) = startMockPullServer(
            files = listOf(file0),
            chunkSize = chunkSize,
            recordedRequests = recordedRequests,
            serverError = serverError
        )

        val result = FileTransferPuller(cache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.phone,
                TestTlsFixtures.desktop.certificatePin
            ),
            host = "127.0.0.1",
            port = port,
            deviceId = TestTlsFixtures.phone.deviceId,
            deviceName = TestTlsFixtures.phone.name,
            meta = meta
        )

        serverThread.join(5_000)
        assertNull("Mock pull server threw: ${serverError.get()}", serverError.get())
        assertTrue("Expected resumed pull to succeed, got ${result.reason}: ${result.message}", result.succeeded)
        assertEquals(1, recordedRequests.size)
        assertEquals(RecordedChunkRequest(clipId, entryIndex = 0, fromChunk = 1, count = 1), recordedRequests[0])

        val entries = cache.entriesFor(clipId)
        assertEquals(1, entries.size)
        assertArrayEquals(file0, File(entries[0].path).readBytes())
        assertFalse(part.exists())
    }
}
