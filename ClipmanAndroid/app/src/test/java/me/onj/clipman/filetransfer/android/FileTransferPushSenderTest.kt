package me.onj.clipman.filetransfer

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Loopback mTLS tests for [FileTransferPushSender] against [FileTransferListener].
 */
class FileTransferPushSenderTest {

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

    @Test
    fun sendTextDeliversTextWithoutCreatingCachedFiles() {
        val textLatch = CountDownLatch(1)
        val receivedClipId = AtomicReference<String>("")
        val receivedSource = AtomicReference<String>("")
        val receivedText = AtomicReference<String>("")

        val listener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(TestTlsFixtures.phone),
            identity = TestTlsFixtures.phone.localIdentity,
            trustStore = trustStore,
            inboxStore = inboxStore,
            cache = cache,
            onTextReceived = { clipId, sourceDeviceName, text ->
                receivedClipId.set(clipId)
                receivedSource.set(sourceDeviceName)
                receivedText.set(text)
                textLatch.countDown()
            }
        )
        listener.start()
        activeListener = listener

        val payload = "Clipboard text from sender\nUnicode: 你好 Paxclip!"
        val result = FileTransferPushSender.sendText(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.desktop,
                TestTlsFixtures.phone.certificatePin
            ),
            host = "127.0.0.1",
            port = listener.port,
            expectedDeviceId = TestTlsFixtures.phone.deviceId,
            identity = TestTlsFixtures.desktop.localIdentity,
            listenPort = 47777,
            text = payload
        )

        assertTrue("Expected sendText to succeed, got: ${result.reason} ${result.message}", result.succeeded)
        assertTrue(textLatch.await(5, TimeUnit.SECONDS))
        assertEquals(payload, receivedText.get())
        assertEquals(TestTlsFixtures.desktop.name, receivedSource.get())

        val clipId = receivedClipId.get()
        assertTrue(FileTransferProtocol.isClipId(clipId))
        val record = inboxStore.find(clipId)
        assertNotNull(record)
        assertTrue(record!!.isText)
        assertEquals(FileTransferInboxStore.STATE_CACHED, record.state)
        assertEquals(payload, record.textContent)
        assertTrue(record.cachedPaths.isEmpty())
        assertTrue(cache.entriesFor(clipId).isEmpty())
        assertFalse(cache.clipFolder(clipId).exists())
    }

    @Test
    fun sendFileDeliversMultiChunkFileToReceiverCache() {
        val cachedLatch = CountDownLatch(1)
        val cachedClipId = AtomicReference<String>("")
        val listener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(TestTlsFixtures.phone),
            identity = TestTlsFixtures.phone.localIdentity,
            trustStore = trustStore,
            inboxStore = inboxStore,
            cache = cache,
            onCached = { clipId, _ ->
                cachedClipId.set(clipId)
                cachedLatch.countDown()
            }
        )
        listener.start()
        activeListener = listener

        val fileBytes = ByteArray(FileTransferProtocol.MinimumChunkSize + 12_345) { idx ->
            ((idx * 29 + 11) and 0xFF).toByte()
        }
        val sourceFile = File(root, "multi-chunk.bin")
        sourceFile.writeBytes(fileBytes)
        val sha256 = FileTransferProtocol.sha256Hex(fileBytes)

        val result = FileTransferPushSender.sendFile(
            socketFactory = TestTlsFixtures.clientSocketFactory(
                TestTlsFixtures.desktop,
                TestTlsFixtures.phone.certificatePin
            ),
            host = "127.0.0.1",
            port = listener.port,
            expectedDeviceId = TestTlsFixtures.phone.deviceId,
            identity = TestTlsFixtures.desktop.localIdentity,
            listenPort = 47777,
            fileName = "multi-chunk.bin",
            fileSize = fileBytes.size.toLong(),
            sha256Hex = sha256,
            chunkSize = FileTransferProtocol.MinimumChunkSize,
            openStream = { sourceFile.inputStream() }
        )

        assertTrue("Expected sendFile to succeed, got: ${result.reason} ${result.message}", result.succeeded)
        assertTrue(cachedLatch.await(5, TimeUnit.SECONDS))

        val clipId = cachedClipId.get()
        val record = inboxStore.find(clipId)
        assertNotNull(record)
        assertFalse(record!!.isText)
        assertEquals(FileTransferInboxStore.STATE_CACHED, record.state)
        assertEquals(1, record.cachedPaths.size)

        val cachedEntries = cache.entriesFor(clipId)
        assertEquals(1, cachedEntries.size)
        assertEquals("multi-chunk.bin", cachedEntries[0].name)
        assertArrayEquals(fileBytes, File(cachedEntries[0].path).readBytes())
    }
}
