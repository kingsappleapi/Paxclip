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
 * Loopback mTLS tests for the phone as a *sender*: it announces a clip with `file-transfer/3`, serves
 * the bytes on demand with [FileTransferPullServer], and refuses anything that is not a paired device.
 *
 * The "desktop" side here is the real production classes — [FileTransferPuller] for downloading and
 * [FileTransferListener] for receiving an announcement — so the phone↔desktop session is the same
 * pair of implementations that runs on a real network.
 */
class FileTransferServeAndAnnounceTest {

    @get:Rule
    val temporary = TemporaryFolder()

    private val phone = TestTlsFixtures.phone
    private val desktop = TestTlsFixtures.desktop
    private val stranger = TestTlsFixtures.stranger

    private lateinit var root: File
    private lateinit var phoneTrust: FileTransferTrustStore
    private lateinit var phoneOutbox: FileTransferOutboxStore
    private lateinit var phoneStaging: File
    private lateinit var phoneListener: FileTransferListener
    private lateinit var phoneCache: FileTransferCache
    private lateinit var desktopInbox: FileTransferInboxStore
    private lateinit var desktopTrust: FileTransferTrustStore
    private lateinit var desktopCache: FileTransferCache
    private lateinit var desktopListener: FileTransferListener
    private val served = CopyOnWriteArrayList<FileTransferPullServer.Result>()

    @Before
    fun setUp() {
        root = temporary.newFolder()
        phoneStaging = File(root, "phone/outbox")
        phoneTrust = FileTransferTrustStore(File(root, "phone/trust.json"))
        phoneOutbox = FileTransferOutboxStore(File(root, "phone/outbox.json"), phoneStaging)
        phoneCache = FileTransferCache(File(root, "phone/cache"))
        desktopInbox = FileTransferInboxStore(File(root, "desktop/inbox.json"))
        desktopTrust = FileTransferTrustStore(File(root, "desktop/trust.json"))
        desktopCache = FileTransferCache(File(root, "desktop/cache"))

        phoneTrust.upsert(
            FileTransferTrustStore.Device(
                deviceId = desktop.deviceId,
                name = desktop.name,
                certificatePin = desktop.certificatePin,
                pairedUnixMs = FileTransferProtocol.nowUnixMs()
            )
        )
        phoneListener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(phone),
            identity = phone.localIdentity,
            trustStore = phoneTrust,
            inboxStore = FileTransferInboxStore(File(root, "phone/inbox.json")),
            cache = phoneCache,
            outboxStore = phoneOutbox,
            onClipServed = { result -> served.add(result) }
        )
        phoneListener.start()

        desktopListener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(desktop),
            identity = desktop.localIdentity,
            trustStore = desktopTrust,
            inboxStore = desktopInbox,
            cache = desktopCache
        )
        desktopListener.start()
    }

    @After
    fun tearDown() {
        runCatching { phoneListener.close() }
        runCatching { desktopListener.close() }
    }

    private fun clipId(seed: String): String =
        FileTransferProtocol.sha256Hex(seed.toByteArray(Charsets.UTF_8)).substring(0, 32)

    private fun stageAndAnnounce(
        seed: String,
        files: List<Pair<String, ByteArray>>,
        trustDesktop: Boolean = false
    ): FileTransferClipMeta {
        if (trustDesktop) {
            desktopTrust.upsert(
                FileTransferTrustStore.Device(
                    deviceId = phone.deviceId,
                    name = phone.name,
                    certificatePin = phone.certificatePin,
                    pairedUnixMs = FileTransferProtocol.nowUnixMs()
                )
            )
        }
        val clip = clipId(seed)
        val folder = File(phoneStaging, clip)
        folder.mkdirs()
        val sources = files.map { (name, bytes) ->
            val file = File(folder, name)
            file.writeBytes(bytes)
            FileTransferClipAnnouncer.Source(name, file)
        }
        val built = FileTransferClipAnnouncer.buildMeta(
            clipId = clip,
            deviceId = phone.deviceId,
            sources = sources
        )
        val meta = built.meta ?: error("The test clip must be announceable: ${built.error}")
        phoneOutbox.upsert(
            FileTransferOutboxStore.Record(
                clipId = clip,
                deviceName = phone.name,
                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                metaJson = meta.toJson(),
                sourcePaths = sources.map { it.file.absolutePath }.toMutableList()
            )
        )
        return meta
    }

    @Test
    fun theDesktopDownloadsAnAnnouncedClipFromThePhone() {
        val payload = ByteArray(200_000) { ((it * 17 + 3) % 251).toByte() }
        val meta = stageAndAnnounce("pull", listOf("photo.jpg" to payload))

        val pulled = FileTransferPuller(desktopCache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(desktop, phone.certificatePin),
            host = "127.0.0.1",
            port = phoneListener.port,
            deviceId = desktop.deviceId,
            deviceName = desktop.name,
            meta = meta
        )

        assertTrue("Pull failed: ${pulled.reason} ${pulled.message}", pulled.succeeded)
        assertEquals(1, pulled.cachedPaths.size)
        val landed = File(pulled.cachedPaths[0])
        assertTrue(landed.isFile)
        assertTrue("The downloaded bytes must equal the staged file.", landed.readBytes().contentEquals(payload))
        assertEquals(FileTransferCache.digestOf(File(File(phoneStaging, meta.clipId), "photo.jpg")), FileTransferCache.digestOf(landed))

        val recorded = served.single()
        assertTrue(recorded.succeeded)
        assertEquals(meta.clipId, recorded.clipId)
        assertEquals(desktop.name, recorded.peerName)
        assertEquals(payload.size.toLong(), recorded.bytesSent)
    }

    @Test
    fun anUnpairedDeviceCannotDownloadFromThePhone() {
        val meta = stageAndAnnounce("stranger", listOf("secret.pdf" to ByteArray(1024) { 1 }))

        val pulled = FileTransferPuller(desktopCache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(stranger, phone.certificatePin),
            host = "127.0.0.1",
            port = phoneListener.port,
            deviceId = stranger.deviceId,
            deviceName = stranger.name,
            meta = meta
        )

        assertFalse(pulled.succeeded)
        assertEquals("pair_required", pulled.reason)
        assertTrue("Nothing may land in the cache for a refused device.", pulled.cachedPaths.isEmpty())
        assertTrue(served.isEmpty())
    }

    @Test
    fun theReceivingSwitchDoesNotBlockADownloadFromAPairedDevice() {
        phoneListener.close()
        phoneListener = FileTransferListener(
            serverSocketFactory = TestTlsFixtures.serverSocketFactory(phone),
            identity = phone.localIdentity,
            trustStore = phoneTrust,
            inboxStore = FileTransferInboxStore(File(root, "phone/inbox.json")),
            cache = phoneCache,
            outboxStore = phoneOutbox,
            acceptIncoming = { false },
            onClipServed = { result -> served.add(result) }
        )
        phoneListener.start()
        val meta = stageAndAnnounce("receive-off", listOf("shared.txt" to ByteArray(64) { 5 }))

        val pulled = FileTransferPuller(desktopCache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(desktop, phone.certificatePin),
            host = "127.0.0.1",
            port = phoneListener.port,
            deviceId = desktop.deviceId,
            deviceName = desktop.name,
            meta = meta
        )

        assertTrue("Serving a clip this phone offered is not receiving: ${pulled.reason}", pulled.succeeded)
    }

    @Test
    fun aClipThisPhoneWithdrewIsRefused() {
        val meta = stageAndAnnounce("withdrawn", listOf("gone.bin" to ByteArray(128) { 2 }))
        phoneOutbox.remove(meta.clipId)

        val pulled = FileTransferPuller(desktopCache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(desktop, phone.certificatePin),
            host = "127.0.0.1",
            port = phoneListener.port,
            deviceId = desktop.deviceId,
            deviceName = desktop.name,
            meta = meta
        )

        assertFalse(pulled.succeeded)
        assertEquals("clip_unknown", pulled.reason)
    }

    @Test
    fun anAnnouncementReachesAPairedDesktopAndItsClipCanThenBeDownloaded() {
        val payload = ByteArray(32_768) { ((it * 7) % 249).toByte() }
        val meta = stageAndAnnounce("announce", listOf("letter.pdf" to payload), trustDesktop = true)

        val announced = FileTransferClipAnnouncer.announce(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = desktopListener.port,
            expectedDeviceId = desktop.deviceId,
            deviceId = phone.deviceId,
            deviceName = phone.name,
            listenPort = phoneListener.port,
            meta = meta
        )

        assertTrue("Announcement failed: ${announced.reason}", announced.succeeded)
        assertFalse(announced.alreadyCached)

        val record = desktopInbox.find(meta.clipId)
        assertNotNull("The desktop must keep the announcement as metadata only.", record)
        assertEquals(FileTransferInboxStore.STATE_WAITING_DOWNLOAD, record!!.state)
        assertEquals(phone.certificatePin, record.sourcePin)
        assertEquals(phoneListener.port, record.sourcePort)
        assertEquals(1, record.meta()!!.files.size)
        assertTrue("No bytes may be cached by an announcement alone.", desktopCache.entriesFor(meta.clipId).isEmpty())

        val second = FileTransferClipAnnouncer.announce(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = desktopListener.port,
            expectedDeviceId = desktop.deviceId,
            deviceId = phone.deviceId,
            deviceName = phone.name,
            listenPort = phoneListener.port,
            meta = meta
        )
        assertTrue(second.succeeded)
        assertTrue("A repeated announcement is answered as already cached.", second.alreadyCached)

        val pulled = FileTransferPuller(desktopCache).pull(
            socketFactory = TestTlsFixtures.clientSocketFactory(desktop, phone.certificatePin),
            host = "127.0.0.1",
            port = record.sourcePort,
            deviceId = desktop.deviceId,
            deviceName = desktop.name,
            meta = record.meta()!!
        )
        assertTrue("Pull after announce failed: ${pulled.reason} ${pulled.message}", pulled.succeeded)
        assertTrue(File(pulled.cachedPaths[0]).readBytes().contentEquals(payload))
    }

    @Test
    fun anAnnouncementIsRefusedByADesktopThatHasNotPairedThisPhone() {
        val meta = stageAndAnnounce("unpaired-desktop", listOf("nope.txt" to ByteArray(16)))

        val refused = FileTransferClipAnnouncer.announce(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = desktopListener.port,
            expectedDeviceId = desktop.deviceId,
            deviceId = phone.deviceId,
            deviceName = phone.name,
            listenPort = phoneListener.port,
            meta = meta
        )

        assertFalse(refused.succeeded)
        assertEquals("pair_required", refused.reason)
        assertTrue(desktopInbox.all().isEmpty())
    }

    @Test
    fun anAnnouncementForADeviceThatAnswersWithAnotherIdentityIsRefused() {
        val meta = stageAndAnnounce("wrong-peer", listOf("id.txt" to ByteArray(8)), trustDesktop = true)

        val refused = FileTransferClipAnnouncer.announce(
            socketFactory = TestTlsFixtures.clientSocketFactory(phone, desktop.certificatePin),
            host = "127.0.0.1",
            port = desktopListener.port,
            expectedDeviceId = stranger.deviceId,
            deviceId = phone.deviceId,
            deviceName = phone.name,
            listenPort = phoneListener.port,
            meta = meta
        )

        assertFalse(refused.succeeded)
        assertEquals("device_mismatch", refused.reason)
    }
}