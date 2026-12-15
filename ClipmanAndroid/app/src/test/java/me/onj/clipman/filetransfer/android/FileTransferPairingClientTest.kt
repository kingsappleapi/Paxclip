package me.onj.clipman.filetransfer

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Loopback mTLS tests between [FileTransferPairingClient] and [FileTransferListener].
 */
class FileTransferPairingClientTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private lateinit var root: File
    private lateinit var serverTrustStore: FileTransferTrustStore
    private lateinit var clientTrustStore: FileTransferTrustStore
    private lateinit var inboxStore: FileTransferInboxStore
    private lateinit var cache: FileTransferCache
    private var activeListener: FileTransferListener? = null

    @Before
    fun setUp() {
        root = temporary.newFolder()
        serverTrustStore = FileTransferTrustStore(File(root, "server-trust.json"))
        clientTrustStore = FileTransferTrustStore(File(root, "client-trust.json"))
        inboxStore = FileTransferInboxStore(File(root, "inbox.json"))
        cache = FileTransferCache(File(root, "cache"))
    }

    @After
    fun tearDown() {
        activeListener?.close()
        activeListener = null
    }

    private fun startDesktopListener(
        approvePairing: ((FileTransferPairRequest) -> Boolean)?
    ): FileTransferListener {
        val listener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(TestTlsFixtures.desktop),
            identity = TestTlsFixtures.desktop.localIdentity,
            trustStore = serverTrustStore,
            inboxStore = inboxStore,
            cache = cache,
            approvePairing = approvePairing
        )
        listener.start()
        activeListener = listener
        return listener
    }

    @Test
    fun approvedPairingPersistsTrustOnBothSidesAndRepeatHitsAlreadyPaired() {
        val desktop = TestTlsFixtures.desktop
        val phone = TestTlsFixtures.phone
        val listener = startDesktopListener(approvePairing = { true })
        val statuses = CopyOnWriteArrayList<String>()

        val outcome = FileTransferPairingClient.requestPairing(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = listener.port,
            expectedPin = desktop.certificatePin,
            expectedDeviceId = desktop.deviceId,
            identity = phone.localIdentity,
            listenPort = 45678,
            trustStore = clientTrustStore,
            onStatus = { statuses.add(it) }
        )

        assertTrue("Expected pairing to succeed (${outcome.reason}: ${outcome.message})", outcome.succeeded)
        assertFalse(outcome.alreadyPaired)
        assertNotNull(outcome.device)
        assertTrue(statuses.any { it.contains(desktop.name) })

        val savedOnClient = clientTrustStore.findByPin(desktop.certificatePin)
        assertNotNull(savedOnClient)
        assertEquals(desktop.deviceId, savedOnClient?.deviceId)
        assertEquals(desktop.name, savedOnClient?.name)
        assertEquals(desktop.relayPublicKeyB64, savedOnClient?.publicKeyB64)
        assertEquals("127.0.0.1", savedOnClient?.address)
        assertEquals(listener.port, savedOnClient?.port)
        assertTrue(savedOnClient?.receiveAllowed == true)

        val savedOnServer = serverTrustStore.findByPin(phone.certificatePin)
        assertNotNull(savedOnServer)
        assertEquals(phone.deviceId, savedOnServer?.deviceId)
        assertEquals(phone.relayPublicKeyB64, savedOnServer?.publicKeyB64)
        assertEquals(45678, savedOnServer?.port)
        assertTrue(savedOnServer?.receiveAllowed == true)

        val repeatOutcome = FileTransferPairingClient.requestPairing(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = listener.port,
            expectedPin = desktop.certificatePin,
            expectedDeviceId = desktop.deviceId,
            identity = phone.localIdentity,
            listenPort = 45678,
            trustStore = clientTrustStore
        )

        assertTrue(repeatOutcome.succeeded)
        assertTrue(repeatOutcome.alreadyPaired)
        assertEquals(desktop.relayPublicKeyB64, clientTrustStore.findByPin(desktop.certificatePin)?.publicKeyB64)
    }

    @Test
    fun declinedPairingReturnsPairingDeclinedAndLeavesBothTrustStoresEmpty() {
        val desktop = TestTlsFixtures.desktop
        val phone = TestTlsFixtures.phone
        val listener = startDesktopListener(approvePairing = { false })

        val outcome = FileTransferPairingClient.requestPairing(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = listener.port,
            expectedPin = desktop.certificatePin,
            expectedDeviceId = desktop.deviceId,
            identity = phone.localIdentity,
            listenPort = 45678,
            trustStore = clientTrustStore
        )

        assertFalse(outcome.succeeded)
        assertEquals("pairing_declined", outcome.reason)
        assertTrue(clientTrustStore.devices().isEmpty())
        assertTrue(serverTrustStore.devices().isEmpty())
    }

    @Test
    fun mismatchedExpectedPinFailsTlsHandshakeAndLeavesTrustStoreEmpty() {
        val desktop = TestTlsFixtures.desktop
        val phone = TestTlsFixtures.phone
        val stranger = TestTlsFixtures.stranger
        val listener = startDesktopListener(approvePairing = { true })

        val outcome = FileTransferPairingClient.requestPairing(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, stranger.certificatePin),
            host = "127.0.0.1",
            port = listener.port,
            expectedPin = stranger.certificatePin,
            expectedDeviceId = desktop.deviceId,
            identity = phone.localIdentity,
            listenPort = 45678,
            trustStore = clientTrustStore
        )

        assertFalse(outcome.succeeded)
        assertEquals("pairing_tls_refused", outcome.reason)
        assertTrue(clientTrustStore.devices().isEmpty())
        assertTrue(serverTrustStore.devices().isEmpty())
    }
}
