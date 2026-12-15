package me.onj.clipman.filetransfer

import org.junit.After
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
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Loopback mTLS tests for [FileTransferListener] and [FileTransferPairingServer].
 */
class FileTransferListenerTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var trustFile: File
    private lateinit var inboxFile: File
    private lateinit var trustStore: FileTransferTrustStore
    private lateinit var inboxStore: FileTransferInboxStore
    private lateinit var cache: FileTransferCache
    private var activeListener: FileTransferListener? = null

    @Before
    fun setUp() {
        root = temporary.newFolder()
        trustFile = File(root, "trust.json")
        inboxFile = File(root, "inbox.json")
        trustStore = FileTransferTrustStore(trustFile)
        inboxStore = FileTransferInboxStore(inboxFile)
        cache = FileTransferCache(File(root, "cache"))
    }

    @After
    fun tearDown() {
        activeListener?.close()
        activeListener = null
    }

    private fun startListener(
        acceptIncoming: () -> Boolean = { true },
        approvePairing: ((FileTransferPairRequest) -> Boolean)? = null,
        onPaired: (FileTransferTrustStore.Device) -> Unit = {},
        onInboxChanged: () -> Unit = {}
    ): FileTransferListener {
        val listener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(TestTlsFixtures.phone),
            identity = TestTlsFixtures.phone.localIdentity,
            trustStore = trustStore,
            inboxStore = inboxStore,
            cache = cache,
            acceptIncoming = acceptIncoming,
            approvePairing = approvePairing,
            onPaired = onPaired,
            onInboxChanged = onInboxChanged
        )
        listener.start()
        activeListener = listener
        return listener
    }

    private fun pairDesktopInTrustStore(receiveAllowed: Boolean = true) {
        val desktop = TestTlsFixtures.desktop
        trustStore.upsert(
            FileTransferTrustStore.Device(
                deviceId = desktop.deviceId,
                name = desktop.name,
                certificatePin = desktop.certificatePin,
                publicKeyB64 = desktop.relayPublicKeyB64,
                receiveAllowed = receiveAllowed,
                pairedUnixMs = FileTransferProtocol.nowUnixMs(),
                address = "127.0.0.1",
                port = 47777
            )
        )
    }

    private fun sampleClipMeta(
        clipId: String = "0123456789abcdef0123456789abcdef",
        sourceDeviceId: String = TestTlsFixtures.desktop.deviceId,
        transferMode: String = FileTransferClipMeta.MODE_ON_DEMAND,
        expiresUnixMs: Long = FileTransferProtocol.nowUnixMs() + 3_600_000L,
        sha256: String = "a".repeat(64)
    ): FileTransferClipMeta {
        val file = FileTransferClipFile(
            entryIndex = 0,
            relativeName = "notes.txt",
            extension = ".txt",
            mimeType = "text/plain",
            size = 128L,
            modifiedUnixMs = 1_765_000_000_000L,
            sha256 = sha256
        )
        return FileTransferClipMeta.fromSelection(
            clipId = clipId,
            sourceDeviceId = sourceDeviceId,
            mode = transferMode,
            files = listOf(file),
            chunkSize = FileTransferProtocol.MinimumChunkSize,
            createdUnixMs = FileTransferProtocol.nowUnixMs(),
            expiresUnixMs = expiresUnixMs
        )
    }

    private fun sendPairRequestHello(
        output: BufferedOutputStream,
        fixture: TestTlsFixtures.TlsIdentityFixture,
        eph: FileTransferEcKey,
        deviceId: String = fixture.deviceId,
        listenPort: Int = 47777
    ) {
        FileTransferFrames.writeJson(
            output,
            FileTransferProtocol.FrameHello,
            FileTransferJson.write(
                linkedMapOf<String, Any?>(
                    "protocol" to FileTransferProtocol.ProtocolIdV1,
                    "mode" to FileTransferProtocol.ModePairRequest,
                    "device_id" to deviceId,
                    "device_name" to fixture.name,
                    "transfer_id" to "11111111111111111111111111111111",
                    "listen_port" to listenPort,
                    "eph" to eph.publicKeyBase64(),
                    "relay_pub" to fixture.relayPublicKeyB64
                )
            )
        )
    }

    @Test
    fun untrustedPinRefusedForClipMetaTransferAndPullAndSocketClosesImmediately() {
        val listener = startListener()
        val stranger = TestTlsFixtures.stranger
        val cases = listOf(
            FileTransferProtocol.ModeClipMeta to FileTransferProtocol.ProtocolIdV3,
            FileTransferProtocol.ModeTransfer to FileTransferProtocol.ProtocolIdV1,
            FileTransferProtocol.ModePull to FileTransferProtocol.ProtocolIdV3
        )

        for ((mode, protocol) in cases) {
            TestTlsFixtures.openTlsClient(
                "127.0.0.1",
                listener.port,
                stranger,
                TestTlsFixtures.phone.certificatePin
            ).use { socket ->
                val input = BufferedInputStream(socket.inputStream)
                val output = BufferedOutputStream(socket.outputStream)
                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameHello,
                    FileTransferJson.write(
                        linkedMapOf<String, Any?>(
                            "protocol" to protocol,
                            "mode" to mode,
                            "device_id" to stranger.deviceId,
                            "device_name" to stranger.name,
                            "transfer_id" to "0123456789abcdef0123456789abcdef"
                        )
                    )
                )

                val ack = FileTransferFrames.read(input)
                assertNotNull("Expected HELLO_ACK refusal for mode=$mode", ack)
                assertEquals(FileTransferProtocol.FrameHelloAck, ack!!.type)
                val ackJson = FileTransferJson.parseObject(ack.text)
                assertFalse(FileTransferJson.getBool(ackJson, "ok", true))
                assertEquals("pair_required", FileTransferJson.getString(ackJson, "reason"))

                // Server must close immediately without reading any follow-up frame.
                val followUpRead = try {
                    FileTransferFrames.read(input)
                } catch (_: IOException) {
                    null
                }
                assertNull("Expected immediate EOF after pair_required refusal for mode=$mode", followUpRead)
            }
        }
    }

    @Test
    fun pairRequestApprovedCompletesHandshakePersistsTrustAndShortCircuitsRepeat() {
        val capturedRequest = AtomicReference<FileTransferPairRequest?>()
        val pairedLatch = CountDownLatch(1)
        val listener = startListener(
            approvePairing = { req ->
                capturedRequest.set(req)
                true
            },
            onPaired = {
                pairedLatch.countDown()
            }
        )

        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop
        val clientEph = FileTransferEcKey.create()

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            sendPairRequestHello(output, desktop, clientEph, listenPort = 47890)

            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertTrue(FileTransferJson.getBool(ackJson, "ok"))
            assertEquals("prompting", FileTransferJson.getString(ackJson, "state"))
            assertEquals(phone.deviceId, FileTransferJson.getString(ackJson, "device_id"))
            assertEquals(phone.relayPublicKeyB64, FileTransferJson.getString(ackJson, "relay_pub"))
            val serverEph = FileTransferEcKey.fromPublicBase64(FileTransferJson.getString(ackJson, "eph"))
            assertNotNull("Server ephemeral key must be valid P-256 point", serverEph)

            val acceptedFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FramePairAccepted, acceptedFrame.type)

            val shared = FileTransferCrypto.rawAgree(clientEph, serverEph!!)
            val c2sProof = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairClientRole,
                "",
                desktop.certificatePin,
                phone.certificatePin,
                shared
            )
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FramePairProof,
                FileTransferJson.write(linkedMapOf("proof" to c2sProof))
            )

            val serverProofFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FramePairProof, serverProofFrame.type)
            val serverProof = FileTransferJson.getString(
                FileTransferJson.parseObject(serverProofFrame.text),
                "proof"
            )
            val expectedServerProof = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairServerRole,
                "",
                desktop.certificatePin,
                phone.certificatePin,
                shared
            )
            assertTrue(FileTransferCrypto.verifyPairingProof(expectedServerProof, serverProof))

            val resultFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FramePairResult, resultFrame.type)
            val resultJson = FileTransferJson.parseObject(resultFrame.text)
            assertTrue(FileTransferJson.getBool(resultJson, "ok"))
            assertEquals(phone.deviceId, FileTransferJson.getString(resultJson, "device_id"))
        }

        assertTrue("onPaired callback must complete", pairedLatch.await(5, TimeUnit.SECONDS))
        assertEquals(desktop.certificatePin, capturedRequest.get()?.certificatePin)

        val persisted = trustStore.findByPin(desktop.certificatePin)
        assertNotNull(persisted)
        assertEquals(desktop.deviceId, persisted!!.deviceId)
        assertEquals(desktop.name, persisted.name)
        assertEquals("127.0.0.1", persisted.address)
        assertEquals(47890, persisted.port)
        assertEquals(desktop.relayPublicKeyB64, persisted.publicKeyB64)
        assertTrue(persisted.receiveAllowed)

        // Second pair_request from the already-paired desktop short-circuits with already_paired: true.
        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            sendPairRequestHello(output, desktop, FileTransferEcKey.create(), listenPort = 47890)

            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertTrue(FileTransferJson.getBool(ackJson, "ok"))
            assertTrue(FileTransferJson.getBool(ackJson, "already_paired"))
            assertEquals(phone.deviceId, FileTransferJson.getString(ackJson, "device_id"))
        }
    }

    @Test
    fun pairRequestDeclinedSendsPairingDeclinedAndLeavesTrustStoreEmpty() {
        val listener = startListener(approvePairing = { false })
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            sendPairRequestHello(output, desktop, FileTransferEcKey.create())

            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(ackFrame.text), "ok"))

            val resultFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FramePairResult, resultFrame.type)
            val resultJson = FileTransferJson.parseObject(resultFrame.text)
            assertFalse(FileTransferJson.getBool(resultJson, "ok", true))
            assertEquals("pairing_declined", FileTransferJson.getString(resultJson, "reason"))
            assertNull(FileTransferFrames.read(input))
        }

        assertTrue(trustStore.devices().isEmpty())
    }

    @Test
    fun pairRequestWithBadProofSendsMismatchAndLeavesTrustStoreEmpty() {
        val listener = startListener(approvePairing = { true })
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            sendPairRequestHello(output, desktop, FileTransferEcKey.create())

            assertEquals(FileTransferProtocol.FrameHelloAck, FileTransferFrames.read(input)!!.type)
            assertEquals(FileTransferProtocol.FramePairAccepted, FileTransferFrames.read(input)!!.type)

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FramePairProof,
                FileTransferJson.write(linkedMapOf("proof" to "dGhpcyBpcyBub3QgYSB2YWxpZCBwcm9vZg=="))
            )

            val resultFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FramePairResult, resultFrame.type)
            val resultJson = FileTransferJson.parseObject(resultFrame.text)
            assertFalse(FileTransferJson.getBool(resultJson, "ok", true))
            assertEquals("pairing_proof_mismatch", FileTransferJson.getString(resultJson, "reason"))
            assertNull(FileTransferFrames.read(input))
        }

        assertTrue(trustStore.devices().isEmpty())
    }

    @Test
    fun pairRequestWithMismatchedDeviceIdRefusedAndLeavesTrustStoreEmpty() {
        val listener = startListener(approvePairing = { true })
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            sendPairRequestHello(
                output,
                desktop,
                FileTransferEcKey.create(),
                deviceId = "did:clipman:cert:" + "0".repeat(32)
            )

            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertFalse(FileTransferJson.getBool(ackJson, "ok", true))
            assertEquals("device_mismatch", FileTransferJson.getString(ackJson, "reason"))
            assertNull(FileTransferFrames.read(input))
        }

        assertTrue(trustStore.devices().isEmpty())
    }

    @Test
    fun concurrentSecondPairRequestReceivesPairingBusy() {
        val firstPromptEntered = CountDownLatch(1)
        val releaseFirstPrompt = CountDownLatch(1)
        val listener = startListener(
            approvePairing = {
                firstPromptEntered.countDown()
                releaseFirstPrompt.await(5, TimeUnit.SECONDS)
                false
            }
        )
        val phone = TestTlsFixtures.phone

        TestTlsFixtures.openTlsClient(
            "127.0.0.1",
            listener.port,
            TestTlsFixtures.desktop,
            phone.certificatePin
        ).use { firstSocket ->
            val firstIn = BufferedInputStream(firstSocket.inputStream)
            val firstOut = BufferedOutputStream(firstSocket.outputStream)
            sendPairRequestHello(firstOut, TestTlsFixtures.desktop, FileTransferEcKey.create())

            val firstAck = FileTransferFrames.read(firstIn)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, firstAck.type)
            assertEquals("prompting", FileTransferJson.getString(FileTransferJson.parseObject(firstAck.text), "state"))
            assertTrue("First pairing prompt did not enter approvePairing", firstPromptEntered.await(5, TimeUnit.SECONDS))

            TestTlsFixtures.openTlsClient(
                "127.0.0.1",
                listener.port,
                TestTlsFixtures.stranger,
                phone.certificatePin
            ).use { secondSocket ->
                val secondIn = BufferedInputStream(secondSocket.inputStream)
                val secondOut = BufferedOutputStream(secondSocket.outputStream)
                sendPairRequestHello(secondOut, TestTlsFixtures.stranger, FileTransferEcKey.create())

                val secondAck = FileTransferFrames.read(secondIn)!!
                assertEquals(FileTransferProtocol.FrameHelloAck, secondAck.type)
                val secondAckJson = FileTransferJson.parseObject(secondAck.text)
                assertFalse(FileTransferJson.getBool(secondAckJson, "ok", true))
                assertEquals("pairing_busy", FileTransferJson.getString(secondAckJson, "reason"))
            }

            releaseFirstPrompt.countDown()
            val firstResult = FileTransferFrames.read(firstIn)!!
            assertEquals(FileTransferProtocol.FramePairResult, firstResult.type)
            assertEquals(
                "pairing_declined",
                FileTransferJson.getString(FileTransferJson.parseObject(firstResult.text), "reason")
            )
        }
    }

    @Test
    fun clipMetaValidFromPairedDevicePersistsBeforeAckAndRepeatsAsAlreadyCached() {
        pairDesktopInTrustStore()
        val clipId = "0123456789abcdef0123456789abcdef"
        val ackReadByClient = AtomicBoolean(false)
        val persistedBeforeAck = AtomicBoolean(false)
        val inboxCallbackCount = CountDownLatch(1)

        val listener = startListener(
            onInboxChanged = {
                val diskStore = FileTransferInboxStore(inboxFile)
                val record = diskStore.find(clipId)
                if (record != null &&
                    record.state == FileTransferInboxStore.STATE_WAITING_DOWNLOAD &&
                    !ackReadByClient.get()
                ) {
                    persistedBeforeAck.set(true)
                }
                inboxCallbackCount.countDown()
            }
        )

        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop
        val meta = sampleClipMeta(clipId = clipId)

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    FileTransferProtocol.ModeClipMeta,
                    desktop.deviceId,
                    desktop.name,
                    clipId,
                    listenPort = 47777
                )
            )
            val helloAck = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, helloAck.type)
            assertTrue(FileTransferJson.getBool(FileTransferJson.parseObject(helloAck.text), "ok"))

            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameClipMeta, meta.toJson())

            val ackFrame = FileTransferFrames.read(input)!!
            ackReadByClient.set(true)
            assertEquals(FileTransferProtocol.FrameClipMetaAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertEquals(clipId, FileTransferJson.getString(ackJson, "clip_id"))
            assertTrue(FileTransferJson.getBool(ackJson, "accepted"))
            assertFalse(FileTransferJson.getBool(ackJson, "already_cached", true))
        }

        assertTrue(inboxCallbackCount.await(5, TimeUnit.SECONDS))
        assertTrue(
            "ClipMeta must be persisted as STATE_WAITING_DOWNLOAD on disk before FILE_CLIP_META_ACK",
            persistedBeforeAck.get()
        )
        assertEquals(FileTransferInboxStore.STATE_WAITING_DOWNLOAD, inboxStore.find(clipId)?.state)

        // Repeat announcement of the same clipId returns already_cached: true.
        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    FileTransferProtocol.ModeClipMeta,
                    desktop.deviceId,
                    desktop.name,
                    clipId
                )
            )
            assertTrue(
                FileTransferJson.getBool(
                    FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text),
                    "ok"
                )
            )

            FileTransferFrames.writeJson(output, FileTransferProtocol.FrameClipMeta, meta.toJson())
            val repeatAck = FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text)
            assertTrue(FileTransferJson.getBool(repeatAck, "accepted"))
            assertTrue(FileTransferJson.getBool(repeatAck, "already_cached"))
        }
    }

    @Test
    fun clipMetaInvalidCasesRefusedWithExactReasonsAndNotPersisted() {
        pairDesktopInTrustStore()
        val listener = startListener()
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        val shaMissingMeta = sampleClipMeta(
            clipId = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            transferMode = FileTransferClipMeta.MODE_AUTO_CACHE,
            sha256 = ""
        ).toJson()

        val expiredMeta = sampleClipMeta(
            clipId = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            expiresUnixMs = FileTransferProtocol.nowUnixMs() - 10_000L
        ).toJson()

        val digestMismatchBase = sampleClipMeta(clipId = "cccccccccccccccccccccccccccccccc").toMap().toMutableMap()
        digestMismatchBase["meta_digest"] = "0".repeat(64)
        val digestMismatchMeta = FileTransferJson.write(digestMismatchBase)

        val deviceMismatchMeta = sampleClipMeta(
            clipId = "dddddddddddddddddddddddddddddddd",
            sourceDeviceId = "did:clipman:cert:" + "f".repeat(32)
        ).toJson()

        val cases = listOf(
            Triple("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", shaMissingMeta, "sha_missing"),
            Triple("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", expiredMeta, "clip_expired"),
            Triple("cccccccccccccccccccccccccccccccc", digestMismatchMeta, "meta_digest_mismatch"),
            Triple("dddddddddddddddddddddddddddddddd", deviceMismatchMeta, "device_mismatch")
        )

        for ((clipId, json, expectedReason) in cases) {
            TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
                val input = BufferedInputStream(socket.inputStream)
                val output = BufferedOutputStream(socket.outputStream)
                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameHello,
                    FileTransferProtocol.helloJson(
                        FileTransferProtocol.ModeClipMeta,
                        desktop.deviceId,
                        desktop.name,
                        clipId
                    )
                )
                assertTrue(
                    FileTransferJson.getBool(
                        FileTransferJson.parseObject(FileTransferFrames.read(input)!!.text),
                        "ok"
                    )
                )

                FileTransferFrames.writeJson(output, FileTransferProtocol.FrameClipMeta, json)
                val ackFrame = FileTransferFrames.read(input)!!
                assertEquals(FileTransferProtocol.FrameClipMetaAck, ackFrame.type)
                val ackJson = FileTransferJson.parseObject(ackFrame.text)
                assertFalse("Expected accepted=false for $expectedReason", FileTransferJson.getBool(ackJson, "accepted", true))
                assertEquals(expectedReason, FileTransferJson.getString(ackJson, "reason"))
            }
            assertNull("Refused clip $clipId must not be persisted", inboxStore.find(clipId))
        }
    }

    @Test
    fun pullModeFromPairedDeviceRefusedAsModeNotSupported() {
        pairDesktopInTrustStore()
        val listener = startListener()
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    FileTransferProtocol.ModePull,
                    desktop.deviceId,
                    desktop.name,
                    "0123456789abcdef0123456789abcdef"
                )
            )
            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertFalse(FileTransferJson.getBool(ackJson, "ok", true))
            assertEquals("mode_not_supported", FileTransferJson.getString(ackJson, "reason"))
        }
    }

    @Test
    fun receiveDisabledPairedDeviceRefusedWithReceiveDisabled() {
        pairDesktopInTrustStore(receiveAllowed = false)
        val listener = startListener()
        val phone = TestTlsFixtures.phone
        val desktop = TestTlsFixtures.desktop

        TestTlsFixtures.openTlsClient("127.0.0.1", listener.port, desktop, phone.certificatePin).use { socket ->
            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferProtocol.helloJson(
                    FileTransferProtocol.ModeClipMeta,
                    desktop.deviceId,
                    desktop.name,
                    "0123456789abcdef0123456789abcdef"
                )
            )
            val ackFrame = FileTransferFrames.read(input)!!
            assertEquals(FileTransferProtocol.FrameHelloAck, ackFrame.type)
            val ackJson = FileTransferJson.parseObject(ackFrame.text)
            assertFalse(FileTransferJson.getBool(ackJson, "ok", true))
            assertEquals("receive_disabled", FileTransferJson.getString(ackJson, "reason"))
        }
    }
}
