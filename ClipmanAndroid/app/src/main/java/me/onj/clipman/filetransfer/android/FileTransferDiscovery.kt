package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.MulticastSocket
import java.net.NetworkInterface
import java.net.SocketTimeoutException
import java.util.ArrayDeque

/**
 * Finds other Paxclip devices on this Wi-Fi through Android's own service discovery and, when the
 * foreground receiver is active, advertises this phone on `_clipman-file._tcp`.
 *
 * Discovery never creates trust: the advertised certificate pin is only compared with the pin
 * already stored while pairing, and a peer whose pin disagrees is shown as a problem rather than
 * accepted.
 */
class FileTransferDiscovery(
    private val context: Context,
    private val trustStore: FileTransferTrustStore
) : AutoCloseable {
    companion object {
        /** The service type every Paxclip client publishes (docs/file-transfer/01-protocol.md). */
        const val SERVICE_TYPE = "_clipman-file._tcp."
        private const val TXT_ID = "id"
        private const val TXT_NAME = "name"
        private const val TXT_PIN = "pin"
        private const val TXT_VERSION = "v"
        private const val TXT_V3 = "v3"
        private const val TXT_CAP = "cap"
        private const val MULTICAST_LOCK_TAG = "paxclip-discovery"
        private const val ANNOUNCE_INTERVAL_MS = 10_000L
        private const val QUERY_INTERVAL_MS = 5_000L
        private const val UDP_PEER_TTL_MS = 45_000L

        private val EXCLUDED_IFACE_PREFIXES = listOf(
            "rmnet", "ccmni", "tun", "tap", "ppp", "dummy", "p2p",
            "lo", "v4-", "clat", "ipsec", "utun", "wg", "r_rmnet", "seth", "epdg"
        )

        private fun isLanInterface(iface: NetworkInterface): Boolean {
            if (!iface.isUp || iface.isLoopback || iface.isPointToPoint || iface.isVirtual) return false
            val name = iface.name.orEmpty().lowercase()
            if (EXCLUDED_IFACE_PREFIXES.any { name.startsWith(it) }) return false
            return iface.interfaceAddresses.any { ifaceAddr ->
                val addr = ifaceAddr.address
                addr is Inet4Address &&
                    !addr.isLoopbackAddress &&
                    !addr.isLinkLocalAddress &&
                    ifaceAddr.broadcast != null
            }
        }

        fun localIpv4Address(): String {
            return runCatching {
                var bestAddr = ""
                var bestScore = Int.MAX_VALUE
                val interfaces = NetworkInterface.getNetworkInterfaces() ?: return ""
                while (interfaces.hasMoreElements()) {
                    val iface = interfaces.nextElement()
                    if (!isLanInterface(iface)) continue
                    val score = interfacePreferenceScore(iface)
                    for (ifaceAddr in iface.interfaceAddresses) {
                        val addr = ifaceAddr.address as? Inet4Address ?: continue
                        if (addr.isLoopbackAddress || addr.isLinkLocalAddress || ifaceAddr.broadcast == null) continue
                        val host = addr.hostAddress?.substringBefore('%').orEmpty()
                        if (host.isEmpty()) continue
                        if (score < bestScore) {
                            bestScore = score
                            bestAddr = host
                            if (bestScore == 0) return bestAddr
                        }
                    }
                }
                bestAddr
            }.getOrDefault("")
        }

        private fun interfacePreferenceScore(iface: NetworkInterface): Int {
            val name = iface.name.orEmpty().lowercase()
            return when {
                name.startsWith("wlan") || name.startsWith("wifi") -> 0
                name.startsWith("eth") || name.startsWith("en") -> 1
                else -> 2
            }
        }

        private val udpBusSync = Any()
        private val activeBrowsers = LinkedHashSet<FileTransferDiscovery>()
        private val activeAdvertisers = LinkedHashSet<FileTransferDiscovery>()

        private fun dispatchAnnouncement(decoded: FileTransferDns.DecodedAnnouncement) {
            val snapshot = synchronized(udpBusSync) { activeBrowsers.toList() }
            for (browser in snapshot) {
                browser.onUdpAnnouncementReceived(decoded)
            }
        }

        private fun dispatchQuery(
            sock: DatagramSocket,
            queryId: Int,
            replyAddress: InetAddress?,
            replyPort: Int
        ) {
            if (replyAddress == null || replyPort <= 0) return
            val snapshot = synchronized(udpBusSync) { activeAdvertisers.toList() }
            for (adv in snapshot) {
                adv.onUdpQueryReceived(sock, queryId, replyAddress, replyPort)
            }
        }
    }

    /** One discovered device, already matched against the trust store. */
    data class Peer(
        val deviceId: String,
        val name: String,
        val address: String,
        val port: Int,
        val certificatePin: String,
        val supportsMetadataFirst: Boolean,
        /** True only when this device is paired and its advertised pin still matches. */
        val usable: Boolean,
        val reason: String,
        val isPaired: Boolean = false
    )

    private data class SeenUdpAnnouncement(
        val announcement: FileTransferDns.DecodedAnnouncement,
        val seenAtMs: Long
    )

    private data class AdvertisementSpec(
        val port: Int,
        val deviceId: String,
        val safeName: String,
        val certificatePin: String
    )

    @Volatile
    private var activeAdSpec: AdvertisementSpec? = null

    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as? NsdManager
    private val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sync = Any()
    private var multicastLock: WifiManager.MulticastLock? = null
    private var listener: NsdManager.DiscoveryListener? = null
    private var registrationListener: NsdManager.RegistrationListener? = null
    private var running = false
    private var advertising = false
    private var udpSocket: DatagramSocket? = null
    private var advertiserThread: Thread? = null
    private var udpBrowserSocket: DatagramSocket? = null
    private var browserThread: Thread? = null
    private val peers = LinkedHashMap<String, Peer>()
    private val resolvedServices = LinkedHashMap<String, NsdServiceInfo>()
    private val udpAnnouncements = LinkedHashMap<String, SeenUdpAnnouncement>()
    private val resolveQueue = ArrayDeque<NsdServiceInfo>()
    private var resolving = false
    private var onChanged: ((List<Peer>) -> Unit)? = null
    private var ownDeviceIdValue: String = ""

    val ownDeviceId: String
        get() = synchronized(sync) { ownDeviceIdValue }

    @Volatile
    var lastError: String = ""
        private set

    fun setOwnDeviceId(deviceId: String) {
        val cleaned = deviceId.trim()
        synchronized(sync) {
            ownDeviceIdValue = cleaned
            rebuildPeersLocked()
            publishLocked()
        }
    }

    /** Starts discovery; the callback fires on every change on the main thread. */
    fun start(onChanged: (List<Peer>) -> Unit) {
        val manager = nsdManager
        synchronized(sync) {
            if (running) return
            this.onChanged = onChanged
            running = true
            lastError = ""
        }
        acquireMulticastLock()
        startUdpBrowser()
        if (manager == null) {
            return
        }
        val discoveryListener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                lastError = ""
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.contains("_clipman-file")) return
                enqueueResolve(serviceInfo)
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                synchronized(sync) {
                    resolvedServices.remove(serviceInfo.serviceName)
                    rebuildPeersLocked()
                    publishLocked()
                }
            }

            override fun onDiscoveryStopped(serviceType: String) {
                synchronized(sync) {
                    if (listener === this) {
                        listener = null
                    }
                }
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                synchronized(sync) {
                    lastError = Localization.format("Discovery could not start (code {0}).", errorCode)
                    if (listener === this) {
                        listener = null
                    }
                    publishLocked()
                }
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                lastError = Localization.format("Discovery could not stop (code {0}).", errorCode)
            }
        }
        synchronized(sync) {
            if (!running) return
            listener = discoveryListener
        }
        try {
            manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
        } catch (error: IllegalArgumentException) {
            synchronized(sync) {
                if (listener === discoveryListener) {
                    listener = null
                }
                lastError = Localization.format("Discovery could not start: {0}", error.message)
                publishLocked()
            }
        }
    }

    fun stop() {
        val manager = nsdManager
        val current: NsdManager.DiscoveryListener?
        val currentBrowserSocket: DatagramSocket?
        val currentBrowserThread: Thread?
        synchronized(sync) {
            current = listener
            listener = null
            running = false
            resolving = false
            currentBrowserSocket = udpBrowserSocket
            udpBrowserSocket = null
            currentBrowserThread = browserThread
            browserThread = null
            resolveQueue.clear()
            peers.clear()
            resolvedServices.clear()
            udpAnnouncements.clear()
        }
        synchronized(udpBusSync) {
            activeBrowsers.remove(this)
        }
        runCatching { currentBrowserSocket?.close() }
        runCatching { currentBrowserThread?.interrupt() }
        if (manager != null && current != null) {
            try {
                manager.stopServiceDiscovery(current)
            } catch (error: IllegalArgumentException) {
                // Already stopped; nothing to undo.
            }
        }
        unregisterService()
        releaseMulticastLockIfIdle()
        publish()
    }

    override fun close() = stop()

    fun refreshTrust() {
        synchronized(sync) {
            rebuildPeersLocked()
            publishLocked()
        }
    }

    fun registerService(port: Int, deviceId: String, deviceName: String, certificatePin: String) {
        if (port <= 0) return

        unregisterService()

        val safeName = FileTransferDns.sanitizeName(deviceName)
        acquireMulticastLock()

        synchronized(sync) {
            if (ownDeviceIdValue.isEmpty() && deviceId.isNotEmpty()) {
                ownDeviceIdValue = deviceId.trim()
            }
            advertising = true
        }

        startUdpAdvertiser(port, deviceId, safeName, certificatePin)

        val manager = nsdManager
        if (manager == null) {
            lastError = Localization.t("This device has no service discovery.")
            return
        }

        val info = NsdServiceInfo().apply {
            serviceType = SERVICE_TYPE
            serviceName = safeName
            this.port = port
            setAttribute(TXT_VERSION, FileTransferProtocol.ProtocolIdV1)
            setAttribute(TXT_ID, deviceId)
            setAttribute(TXT_NAME, safeName)
            setAttribute(TXT_V3, "1")
            setAttribute(TXT_PIN, certificatePin.lowercase())
            setAttribute(TXT_CAP, FileTransferProtocol.capabilitiesV3().joinToString(","))
        }

        val regListener = object : NsdManager.RegistrationListener {
            override fun onServiceRegistered(serviceInfo: NsdServiceInfo) {
                lastError = ""
            }

            override fun onRegistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                synchronized(sync) {
                    if (registrationListener === this) {
                        registrationListener = null
                    }
                }
                lastError = Localization.format("Service registration failed (code {0}).", errorCode)
            }

            override fun onServiceUnregistered(serviceInfo: NsdServiceInfo) = Unit

            override fun onUnregistrationFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = Unit
        }

        synchronized(sync) {
            registrationListener = regListener
        }

        try {
            manager.registerService(info, NsdManager.PROTOCOL_DNS_SD, regListener)
        } catch (error: Exception) {
            synchronized(sync) {
                if (registrationListener === regListener) {
                    registrationListener = null
                }
            }
            lastError = Localization.format("Service registration failed: {0}", error.message)
        }
    }

    fun unregisterService() {
        val currentReg: NsdManager.RegistrationListener?
        val currentSocket: DatagramSocket?
        val currentThread: Thread?
        synchronized(sync) {
            advertising = false
            activeAdSpec = null
            currentReg = registrationListener
            registrationListener = null
            currentSocket = udpSocket
            udpSocket = null
            currentThread = advertiserThread
            advertiserThread = null
        }
        synchronized(udpBusSync) {
            activeAdvertisers.remove(this)
        }
        runCatching { currentSocket?.close() }
        runCatching { currentThread?.interrupt() }
        val manager = nsdManager
        if (manager != null && currentReg != null) {
            runCatching { manager.unregisterService(currentReg) }
        }
        releaseMulticastLockIfIdle()
    }

    private fun startUdpAdvertiser(
        port: Int,
        deviceId: String,
        safeName: String,
        certificatePin: String
    ) {
        val spec = AdvertisementSpec(port, deviceId, safeName, certificatePin)
        activeAdSpec = spec
        synchronized(udpBusSync) {
            activeAdvertisers.add(this)
        }
        val thread = Thread({
            val mdnsGroup = runCatching { InetAddress.getByName(FileTransferDns.MDNS_GROUP) }.getOrNull()
            val sock: DatagramSocket = try {
                MulticastSocket(null).apply {
                    reuseAddress = true
                    bind(InetSocketAddress(FileTransferDns.DISCOVERY_FALLBACK_PORT))
                    soTimeout = 1000
                    if (mdnsGroup != null) {
                        runCatching { joinGroup(mdnsGroup) }
                    }
                }
            } catch (_: Exception) {
                try {
                    DatagramSocket().apply {
                        reuseAddress = true
                        soTimeout = 1000
                    }
                } catch (_: Exception) {
                    synchronized(sync) {
                        advertising = false
                        activeAdSpec = null
                        advertiserThread = null
                    }
                    synchronized(udpBusSync) {
                        activeAdvertisers.remove(this)
                    }
                    releaseMulticastLockIfIdle()
                    return@Thread
                }
            }
            runCatching { sock.broadcast = true }

            synchronized(sync) {
                if (!advertising) {
                    runCatching { sock.close() }
                    synchronized(udpBusSync) {
                        activeAdvertisers.remove(this)
                    }
                    return@Thread
                }
                udpSocket = sock
            }

            try {
                sendUdpAnnouncements(sock, mdnsGroup, port, deviceId, safeName, certificatePin)
                var lastAnnounceAt = System.currentTimeMillis()
                val buf = ByteArray(9000)

                while (synchronized(sync) { advertising && udpSocket === sock } && !sock.isClosed) {
                    try {
                        val pkt = DatagramPacket(buf, buf.size)
                        sock.receive(pkt)
                        if (!FileTransferLocalNetworkPolicy.isAllowedAddress(pkt.address)) {
                            continue
                        }
                        val queryId = FileTransferDns.isServiceQuery(buf, pkt.length)
                        if (queryId != null) {
                            dispatchQuery(sock, queryId, pkt.address, pkt.port)
                        } else {
                            val senderAddress = pkt.address?.hostAddress?.substringBefore('%').orEmpty()
                            val decoded = FileTransferDns.decodeAnnouncement(buf, pkt.length, senderAddress)
                            if (decoded != null) {
                                dispatchAnnouncement(decoded)
                            }
                        }
                    } catch (_: SocketTimeoutException) {
                        // Periodic 1s wakeup for the 10-second announcement cadence.
                    } catch (_: IOException) {
                        if (!synchronized(sync) { advertising && udpSocket === sock } || sock.isClosed) break
                    }

                    val now = System.currentTimeMillis()
                    if (now - lastAnnounceAt >= ANNOUNCE_INTERVAL_MS) {
                        sendUdpAnnouncements(sock, mdnsGroup, port, deviceId, safeName, certificatePin)
                        lastAnnounceAt = now
                    }
                }
            } finally {
                synchronized(udpBusSync) {
                    activeAdvertisers.remove(this)
                }
                runCatching { sock.close() }
            }
        }, "PaxclipUdpAdvertiser").apply {
            isDaemon = true
        }
        synchronized(sync) {
            if (advertising) {
                advertiserThread = thread
                thread.start()
            } else {
                synchronized(udpBusSync) {
                    activeAdvertisers.remove(this)
                }
            }
        }
    }

    private fun onUdpQueryReceived(
        sock: DatagramSocket,
        queryId: Int,
        replyAddress: InetAddress,
        replyPort: Int
    ) {
        if (!FileTransferLocalNetworkPolicy.isAllowedAddress(replyAddress)) return
        val spec = activeAdSpec ?: return
        if (!synchronized(sync) { advertising }) return
        val reply = FileTransferDns.encodeAnnouncement(
            port = spec.port,
            deviceId = spec.deviceId,
            deviceName = spec.safeName,
            certificatePin = spec.certificatePin,
            ipv4Address = localIpv4Address().ifEmpty { null },
            queryId = queryId
        )
        runCatching {
            sock.send(DatagramPacket(reply, reply.size, replyAddress, replyPort))
        }
        val mdnsGroup = runCatching { InetAddress.getByName(FileTransferDns.MDNS_GROUP) }.getOrNull()
        if (mdnsGroup != null) {
            runCatching {
                sock.send(
                    DatagramPacket(
                        reply,
                        reply.size,
                        mdnsGroup,
                        FileTransferDns.DISCOVERY_FALLBACK_PORT
                    )
                )
            }
        }
    }

    private fun onUdpAnnouncementReceived(decoded: FileTransferDns.DecodedAnnouncement) {
        val nowMs = System.currentTimeMillis()
        synchronized(sync) {
            if (!running) return
            if (ownDeviceIdValue.isEmpty() ||
                !decoded.deviceId.equals(ownDeviceIdValue, ignoreCase = true)
            ) {
                val targetKey = decoded.deviceId.lowercase()
                if (decoded.address.isNotEmpty() && decoded.port > 0) {
                    val endpoint = "${decoded.address}:${decoded.port}"
                    val iter = udpAnnouncements.entries.iterator()
                    while (iter.hasNext()) {
                        val entry = iter.next()
                        val other = entry.value.announcement
                        if (entry.key != targetKey && "${other.address}:${other.port}" == endpoint) {
                            iter.remove()
                        }
                    }
                }
                udpAnnouncements[targetKey] = SeenUdpAnnouncement(decoded, nowMs)
                rebuildPeersLocked()
                publishLocked()
            }
        }
    }

    private fun sendUdpAnnouncements(
        sock: DatagramSocket,
        mdnsGroup: InetAddress?,
        port: Int,
        deviceId: String,
        safeName: String,
        certificatePin: String
    ) {
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!isLanInterface(iface)) continue
            for (ifaceAddr in iface.interfaceAddresses) {
                val addr = ifaceAddr.address as? Inet4Address ?: continue
                if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                val broadcast = ifaceAddr.broadcast ?: continue
                val hostIp = addr.hostAddress?.substringBefore('%') ?: continue
                val packet = FileTransferDns.encodeAnnouncement(
                    port = port,
                    deviceId = deviceId,
                    deviceName = safeName,
                    certificatePin = certificatePin,
                    ipv4Address = hostIp
                )
                if (mdnsGroup != null) {
                    runCatching {
                        sock.send(
                            DatagramPacket(packet, packet.size, mdnsGroup, FileTransferDns.DISCOVERY_FALLBACK_PORT)
                        )
                    }
                }
                runCatching {
                    sock.send(
                        DatagramPacket(packet, packet.size, broadcast, FileTransferDns.DISCOVERY_FALLBACK_PORT)
                    )
                }
            }
        }
    }

    private fun startUdpBrowser() {
        synchronized(udpBusSync) {
            activeBrowsers.add(this)
        }
        val thread = Thread({
            val mdnsGroup = runCatching { InetAddress.getByName(FileTransferDns.MDNS_GROUP) }.getOrNull()
            val sock: DatagramSocket = try {
                MulticastSocket(null).apply {
                    reuseAddress = true
                    bind(InetSocketAddress(FileTransferDns.DISCOVERY_FALLBACK_PORT))
                    soTimeout = 1000
                    if (mdnsGroup != null) {
                        runCatching { joinGroup(mdnsGroup) }
                    }
                }
            } catch (_: Exception) {
                try {
                    DatagramSocket().apply {
                        reuseAddress = true
                        soTimeout = 1000
                    }
                } catch (_: Exception) {
                    synchronized(udpBusSync) {
                        activeBrowsers.remove(this)
                    }
                    return@Thread
                }
            }
            runCatching { sock.broadcast = true }

            synchronized(sync) {
                if (!running) {
                    runCatching { sock.close() }
                    synchronized(udpBusSync) {
                        activeBrowsers.remove(this)
                    }
                    return@Thread
                }
                udpBrowserSocket = sock
            }

            try {
                var queryId = 1
                sendUdpQueries(sock, mdnsGroup, queryId++)
                var lastQueryAt = System.currentTimeMillis()
                val buf = ByteArray(9000)

                while (synchronized(sync) { running && udpBrowserSocket === sock } && !sock.isClosed) {
                    try {
                        val pkt = DatagramPacket(buf, buf.size)
                        sock.receive(pkt)
                        if (!FileTransferLocalNetworkPolicy.isAllowedAddress(pkt.address)) {
                            continue
                        }
                        val rxQueryId = FileTransferDns.isServiceQuery(buf, pkt.length)
                        if (rxQueryId != null) {
                            dispatchQuery(sock, rxQueryId, pkt.address, pkt.port)
                        } else {
                            val senderAddress = pkt.address?.hostAddress?.substringBefore('%').orEmpty()
                            val decoded = FileTransferDns.decodeAnnouncement(buf, pkt.length, senderAddress)
                            if (decoded != null) {
                                dispatchAnnouncement(decoded)
                            }
                        }
                    } catch (_: SocketTimeoutException) {
                        // Periodic 1s wakeup for the 5-second query cadence.
                    } catch (_: IOException) {
                        if (!synchronized(sync) { running && udpBrowserSocket === sock } || sock.isClosed) break
                    }

                    val now = System.currentTimeMillis()
                    if (now - lastQueryAt >= QUERY_INTERVAL_MS) {
                        synchronized(sync) {
                            if (pruneExpiredUdpLocked(now)) {
                                rebuildPeersLocked()
                                publishLocked()
                            }
                        }
                        sendUdpQueries(sock, mdnsGroup, queryId++)
                        if (queryId > 0xFFFF) queryId = 1
                        lastQueryAt = now
                    }
                }
            } finally {
                synchronized(udpBusSync) {
                    activeBrowsers.remove(this)
                }
                runCatching { sock.close() }
            }
        }, "PaxclipUdpBrowser").apply {
            isDaemon = true
        }
        synchronized(sync) {
            if (running) {
                browserThread = thread
                thread.start()
            } else {
                synchronized(udpBusSync) {
                    activeBrowsers.remove(this)
                }
            }
        }
    }

    private fun sendUdpQueries(sock: DatagramSocket, mdnsGroup: InetAddress?, queryId: Int) {
        val query = FileTransferDns.encodeQuery(queryId)
        if (mdnsGroup != null) {
            runCatching {
                sock.send(DatagramPacket(query, query.size, mdnsGroup, FileTransferDns.DISCOVERY_FALLBACK_PORT))
            }
            runCatching {
                sock.send(DatagramPacket(query, query.size, mdnsGroup, FileTransferDns.MDNS_PORT))
            }
        }
        val interfaces = runCatching { NetworkInterface.getNetworkInterfaces() }.getOrNull() ?: return
        while (interfaces.hasMoreElements()) {
            val iface = interfaces.nextElement()
            if (!isLanInterface(iface)) continue
            for (ifaceAddr in iface.interfaceAddresses) {
                val addr = ifaceAddr.address as? Inet4Address ?: continue
                if (addr.isLoopbackAddress || addr.isLinkLocalAddress) continue
                val broadcast = ifaceAddr.broadcast ?: continue
                runCatching {
                    sock.send(DatagramPacket(query, query.size, broadcast, FileTransferDns.DISCOVERY_FALLBACK_PORT))
                }
            }
        }
    }

    fun peers(): List<Peer> = synchronized(sync) { peers.values.toList() }

    /** Peers this device may actually pull from: paired and still presenting the paired pin. */
    fun usablePeers(): List<Peer> = synchronized(sync) { peers.values.filter { it.usable } }

    /**
     * Android allows a single service resolution at a time, so requests are queued instead of being
     * dropped when several devices answer at once.
     */
    private fun enqueueResolve(serviceInfo: NsdServiceInfo) {
        synchronized(sync) {
            resolveQueue.addLast(serviceInfo)
        }
        resolveNext()
    }

    private fun resolveNext() {
        val manager: NsdManager
        val next: NsdServiceInfo
        synchronized(sync) {
            if (resolving) return
            manager = nsdManager ?: return
            next = resolveQueue.pollFirst() ?: return
            resolving = true
        }
        @Suppress("DEPRECATION")
        manager.resolveService(next, object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                synchronized(sync) {
                    resolving = false
                }
                lastError = Localization.format("A device answered but could not be resolved (code {0}).", errorCode)
                resolveNext()
            }

            override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                val resolvedHost = serviceInfo.host
                val attributes = attributesOf(serviceInfo)
                val deviceId = attributes[TXT_ID].orEmpty()
                synchronized(sync) {
                    resolving = false
                    if (!FileTransferLocalNetworkPolicy.isAllowedAddress(resolvedHost)) {
                        resolvedServices.remove(serviceInfo.serviceName)
                    } else if (ownDeviceIdValue.isNotEmpty() && deviceId.equals(ownDeviceIdValue, ignoreCase = true)) {
                        resolvedServices.remove(serviceInfo.serviceName)
                    } else {
                        resolvedServices[serviceInfo.serviceName] = serviceInfo
                    }
                    rebuildPeersLocked()
                    publishLocked()
                }
                resolveNext()
            }
        })
    }

    private fun pruneExpiredUdpLocked(nowMs: Long): Boolean {
        var removed = false
        val iter = udpAnnouncements.entries.iterator()
        while (iter.hasNext()) {
            val entry = iter.next()
            if (nowMs - entry.value.seenAtMs > UDP_PEER_TTL_MS) {
                iter.remove()
                removed = true
            }
        }
        return removed
    }

    private fun rebuildPeersLocked() {
        pruneExpiredUdpLocked(System.currentTimeMillis())
        peers.clear()
        val liveUdpEndpoints = HashSet<String>()
        val udpIterator = udpAnnouncements.entries.iterator()
        while (udpIterator.hasNext()) {
            val (key, seen) = udpIterator.next()
            val announcement = seen.announcement
            if (ownDeviceIdValue.isNotEmpty() && announcement.deviceId.equals(ownDeviceIdValue, ignoreCase = true)) {
                udpIterator.remove()
                continue
            }
            if (announcement.address.isNotEmpty() && announcement.port > 0) {
                liveUdpEndpoints.add("${announcement.address}:${announcement.port}")
            }
            peers[key] = describe(announcement)
        }
        val nsdIterator = resolvedServices.entries.iterator()
        while (nsdIterator.hasNext()) {
            val (serviceName, info) = nsdIterator.next()
            val attributes = attributesOf(info)
            val deviceId = attributes[TXT_ID].orEmpty()
            if (ownDeviceIdValue.isNotEmpty() && deviceId.equals(ownDeviceIdValue, ignoreCase = true)) {
                nsdIterator.remove()
                continue
            }
            val peer = describe(info, attributes)
            if (peer.address.isNotEmpty() && peer.port > 0 &&
                liveUdpEndpoints.contains("${peer.address}:${peer.port}")
            ) {
                continue
            }
            val key = if (peer.deviceId.isNotEmpty()) peer.deviceId.lowercase() else "nsd:$serviceName"
            peers.putIfAbsent(key, peer)
        }
    }

    private fun describe(
        serviceInfo: NsdServiceInfo,
        attributes: Map<String, String> = attributesOf(serviceInfo)
    ): Peer {
        val deviceId = attributes[TXT_ID].orEmpty()
        val name = attributes[TXT_NAME].orEmpty()
            .ifEmpty { serviceInfo.serviceName.substringBefore("._clipman-file") }
        val pin = attributes[TXT_PIN].orEmpty().lowercase()
        val version = attributes[TXT_VERSION].orEmpty()
        val cap = attributes[TXT_CAP].orEmpty()
        val v3 = attributes[TXT_V3] == "1" || cap.split(',').any {
            it.trim().equals(FileTransferProtocol.CapabilityMetadataFirst, ignoreCase = true)
        }
        @Suppress("DEPRECATION")
        val resolvedHost = serviceInfo.host
        val address = if (FileTransferLocalNetworkPolicy.isAllowedAddress(resolvedHost)) {
            resolvedHost?.hostAddress?.substringBefore('%') ?: ""
        } else {
            ""
        }
        val port = serviceInfo.port
        return buildPeer(deviceId, name, address, port, pin, version, v3)
    }

    private fun describe(announcement: FileTransferDns.DecodedAnnouncement): Peer =
        buildPeer(
            deviceId = announcement.deviceId,
            name = announcement.name,
            address = announcement.address,
            port = announcement.port,
            pin = announcement.certificatePin,
            version = announcement.version,
            v3 = announcement.v3
        )

    private fun buildPeer(
        deviceId: String,
        name: String,
        address: String,
        port: Int,
        pin: String,
        version: String,
        v3: Boolean
    ): Peer {
        var usable = false
        var isPaired = false
        var reason = ""
        when {
            deviceId.isEmpty() -> reason = Localization.t("A device answered without an identity.")
            address.isEmpty() || port <= 0 -> reason = Localization.t("A device answered without a usable address.")
            !FileTransferLocalNetworkPolicy.isAllowedLiteral(address) ->
                reason = Localization.t("This device address is outside the local network.")
            !v3 -> reason = Localization.t("This device runs a Paxclip version without the cross-device clipboard.")
            pin.length != 64 -> reason = Localization.t("This device did not publish its certificate pin.")
            else -> {
                val known = trustStore.findByPin(pin)
                isPaired = (known != null && known.deviceId.equals(deviceId, ignoreCase = true))
                if (known == null) {
                    reason = Localization.t("Not paired with this phone.")
                } else if (!known.deviceId.equals(deviceId, ignoreCase = true)) {
                    reason = Localization.t("The device identity does not match the paired certificate.")
                } else {
                    usable = true
                }
            }
        }
        if (version.isNotEmpty() && !version.startsWith("file-transfer/")) {
            usable = false
            reason = Localization.t("This device speaks a file-transfer version this app does not know.")
        }
        return Peer(deviceId, name, address, port, pin, v3, usable, reason, isPaired)
    }

    private fun attributesOf(serviceInfo: NsdServiceInfo): Map<String, String> {
        val result = LinkedHashMap<String, String>()
        try {
            for ((key, value) in serviceInfo.attributes) {
                if (value == null || value.isEmpty()) continue
                result[key] = String(value, Charsets.UTF_8)
            }
        } catch (error: Exception) {
            // An attribute that is not UTF-8 simply does not participate; never fail the whole resolve.
        }
        return result
    }

    private fun publish() {
        synchronized(sync) {
            publishLocked()
        }
    }

    private fun publishLocked() {
        val callback = onChanged ?: return
        val snapshot = peers.values.toList()
        mainHandler.post { callback(snapshot) }
    }

    private fun acquireMulticastLock() {
        synchronized(sync) {
            if (multicastLock != null) return
            val wifi = wifiManager ?: return
            multicastLock = wifi.createMulticastLock(MULTICAST_LOCK_TAG).apply {
                setReferenceCounted(false)
                runCatching { acquire() }
            }
        }
    }

    private fun releaseMulticastLockIfIdle() {
        val lock = synchronized(sync) {
            if (running || advertising) return
            val current = multicastLock
            multicastLock = null
            current
        } ?: return
        runCatching { lock.release() }
    }
}