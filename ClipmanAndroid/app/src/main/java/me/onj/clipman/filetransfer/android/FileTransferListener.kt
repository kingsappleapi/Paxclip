package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.cert.X509Certificate
import java.util.Collections
import java.util.concurrent.Semaphore
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLServerSocketFactory
import javax.net.ssl.SSLSocket

/**
 * Inbound TLS listener for LAN file transfers on Android.
 *
 * Accepts mutually-authenticated TLS connections, enforces trust immediately after reading
 * `HELLO` (only `pair_request` is reachable before pairing; all other modes require a trusted
 * peer on the local network), and dispatches to [FileTransferPairingServer],
 * `clip_meta` announcement persistence, or [FileTransferPushReceiver].
 */
class FileTransferListener(
    private val serverSocketFactory: SSLServerSocketFactory,
    private val identity: FileTransferLocalIdentity,
    private val trustStore: FileTransferTrustStore,
    private val inboxStore: FileTransferInboxStore,
    private val cache: FileTransferCache,
    private val outboxStore: FileTransferOutboxStore? = null,
    private val limits: FileTransferLimits = FileTransferLimits.DEFAULT,
    private val acceptIncoming: () -> Boolean = { true },
    private val approvePairing: ((FileTransferPairRequest) -> Boolean)? = null,
    private val onPaired: (FileTransferTrustStore.Device) -> Unit = {},
    private val onInboxChanged: () -> Unit = {},
    private val onCached: (clipId: String, fileCount: Int) -> Unit = { _, _ -> },
    private val onError: (String, Throwable) -> Unit = { _, _ -> },
    private val onTextReceived: (clipId: String, sourceDeviceName: String, text: String) -> Unit = { _, _, _ -> },
    private val onClipServed: (FileTransferPullServer.Result) -> Unit = {}
) : AutoCloseable {
    private val globalSemaphore = Semaphore(MAX_GLOBAL_SESSIONS)
    private val pairedSemaphore = Semaphore(MAX_CONCURRENT_SESSIONS)
    private val unpairedSemaphore = Semaphore(MAX_UNPAIRED_SESSIONS)
    private val connectionsByIp = HashMap<String, Int>()
    private val activeSockets = Collections.synchronizedSet(HashSet<SSLSocket>())
    private val pairingServer = FileTransferPairingServer(identity, trustStore, approvePairing, onPaired)
    private val pushReceiver = FileTransferPushReceiver()

    @Volatile
    private var serverSocket: SSLServerSocket? = null

    @Volatile
    private var running = false

    private var acceptThread: Thread? = null

    val port: Int
        get() = serverSocket?.localPort ?: 0

    val isRunning: Boolean
        get() = running

    fun start() {
        synchronized(this) {
            if (running) return
            val socket = serverSocketFactory.createServerSocket(0) as SSLServerSocket
            socket.needClientAuth = true
            configureServerProtocols(socket)
            serverSocket = socket
            running = true
            val thread = Thread({ acceptLoop(socket) }, "paxclip-ft-listener").apply {
                isDaemon = true
            }
            acceptThread = thread
            thread.start()
        }
    }

    override fun close() {
        val toClose: List<SSLSocket>
        val server: SSLServerSocket?
        synchronized(this) {
            running = false
            server = serverSocket
            serverSocket = null
            acceptThread = null
            toClose = synchronized(activeSockets) { activeSockets.toList() }
        }
        try {
            server?.close()
        } catch (_: IOException) {
        }
        for (client in toClose) {
            try {
                client.close()
            } catch (_: IOException) {
            }
        }
    }

    private fun acceptLoop(server: SSLServerSocket) {
        while (running) {
            val accepted = try {
                server.accept() as SSLSocket
            } catch (_: IOException) {
                if (!running) break
                continue
            }
            if (!globalSemaphore.tryAcquire()) {
                try {
                    accepted.close()
                } catch (_: IOException) {
                }
                continue
            }
            val peerIp = accepted.inetAddress?.hostAddress?.substringBefore('%').orEmpty()
            val ipAdmitted = synchronized(connectionsByIp) {
                val count = connectionsByIp[peerIp] ?: 0
                if (count >= MAX_CONNECTIONS_PER_IP) {
                    false
                } else {
                    connectionsByIp[peerIp] = count + 1
                    true
                }
            }
            if (!ipAdmitted) {
                globalSemaphore.release()
                try {
                    accepted.close()
                } catch (_: IOException) {
                }
                continue
            }
            activeSockets.add(accepted)
            val worker = Thread({
                try {
                    handleConnection(accepted)
                } finally {
                    activeSockets.remove(accepted)
                    synchronized(connectionsByIp) {
                        val remaining = (connectionsByIp[peerIp] ?: 1) - 1
                        if (remaining <= 0) connectionsByIp.remove(peerIp)
                        else connectionsByIp[peerIp] = remaining
                    }
                    try {
                        accepted.close()
                    } catch (_: IOException) {
                    }
                    globalSemaphore.release()
                }
            }, "paxclip-ft-session").apply {
                isDaemon = true
            }
            worker.start()
        }
    }

    private fun handleConnection(socket: SSLSocket) {
        var sessionPool: Semaphore? = null
        try {
            if (!FileTransferLocalNetworkPolicy.isAllowedAddress(socket.inetAddress)) {
                return
            }
            socket.soTimeout = PRE_AUTH_TIMEOUT_MILLIS
            configureClientProtocols(socket)
            socket.startHandshake()

            val peerCert = socket.session.peerCertificates.firstOrNull() as? X509Certificate ?: return
            val peerPin = FileTransferProtocol.sha256Hex(peerCert.encoded)
            if (peerPin.length != 64) return
            val peerAddress = socket.inetAddress?.hostAddress?.substringBefore('%').orEmpty()

            val paired = trustStore.findByPin(peerPin)
            val pool = if (paired != null) pairedSemaphore else unpairedSemaphore
            if (!pool.tryAcquire()) return
            sessionPool = pool
            socket.soTimeout = FileTransferProtocol.DefaultTimeoutMillis

            val input = BufferedInputStream(socket.inputStream)
            val output = BufferedOutputStream(socket.outputStream)

            val firstFrame = FileTransferFrames.read(input)
            if (firstFrame == null || firstFrame.type != FileTransferProtocol.FrameHello) {
                tryWriteError(output, "hello_missing", Localization.t("The connecting device did not identify itself."))
                return
            }

            val hello = try {
                FileTransferJson.parseObject(firstFrame.text)
            } catch (_: FileTransferJson.Invalid) {
                tryWriteError(output, "hello_invalid", Localization.t("The connecting device sent an unusable greeting."))
                return
            }

            val helloProtocol = FileTransferJson.getString(hello, "protocol")
            val mode = FileTransferJson.getString(hello, "mode")
            val helloDeviceId = FileTransferJson.getString(hello, "device_id")
            val helloDeviceName = FileTransferJson.getString(hello, "device_name")
            val listenPort = FileTransferJson.getInt(hello, "listen_port", 0)

            if (paired == null) {
                if (mode != FileTransferProtocol.ModePairRequest) {
                    writeHelloAckRefusal(
                        output,
                        helloProtocol.ifEmpty { FileTransferProtocol.ProtocolIdV1 },
                        mode,
                        "pair_required",
                        Localization.t("This device is not paired with this phone.")
                    )
                    return
                }
            }

            when (mode) {
                FileTransferProtocol.ModePairRequest -> {
                    socket.soTimeout = FileTransferProtocol.PairDecisionTimeoutMillis
                    pairingServer.handle(input, output, hello, peerCert, peerAddress)
                }

                // A paired device downloads a clip this phone announced earlier. Pairing is the only
                // gate: the phone is the sender here, so its "accept incoming" switch does not apply.
                FileTransferProtocol.ModePull -> {
                    if (helloProtocol != FileTransferProtocol.ProtocolIdV3) {
                        writeHelloAckRefusal(
                            output,
                            helloProtocol.ifEmpty { FileTransferProtocol.ProtocolIdV3 },
                            mode,
                            "unsupported_protocol",
                            Localization.t("This device used an unsupported protocol for downloads.")
                        )
                        return
                    }
                    val trustedPeer = paired ?: return
                    if (listenPort > 0 && peerAddress.isNotEmpty()) {
                        trustStore.noteAddress(trustedPeer.deviceId, peerAddress, listenPort)
                    }
                    FileTransferFrames.writeJson(
                        output,
                        FileTransferProtocol.FrameHelloAck,
                        FileTransferJson.write(
                            linkedMapOf<String, Any?>(
                                "protocol" to FileTransferProtocol.ProtocolIdV3,
                                "mode" to FileTransferProtocol.ModePull,
                                "ok" to true,
                                "device_id" to identity.deviceId,
                                "device_name" to identity.deviceName
                            )
                        )
                    )
                    val served = FileTransferPullServer.serve(
                        input = input,
                        output = output,
                        hello = hello,
                        outbox = outboxStore
                    )
                    onClipServed(served)
                }

                FileTransferProtocol.ModeClipMeta -> {
                    if (helloProtocol != FileTransferProtocol.ProtocolIdV3) {
                        writeHelloAckRefusal(
                            output,
                            helloProtocol.ifEmpty { FileTransferProtocol.ProtocolIdV3 },
                            mode,
                            "unsupported_protocol",
                            Localization.t("This device used an unsupported protocol for clip metadata.")
                        )
                        return
                    }
                    if (!acceptIncoming()) {
                        writeHelloAckRefusal(
                            output,
                            FileTransferProtocol.ProtocolIdV3,
                            FileTransferProtocol.ModeClipMeta,
                            "receive_disabled",
                            Localization.t("This device is not accepting incoming transfers right now.")
                        )
                        return
                    }
                    val trustedPeer = paired ?: return
                    if (listenPort > 0 && peerAddress.isNotEmpty()) {
                        trustStore.noteAddress(trustedPeer.deviceId, peerAddress, listenPort)
                    }
                    FileTransferFrames.writeJson(
                        output,
                        FileTransferProtocol.FrameHelloAck,
                        FileTransferJson.write(
                            linkedMapOf<String, Any?>(
                                "protocol" to FileTransferProtocol.ProtocolIdV3,
                                "mode" to FileTransferProtocol.ModeClipMeta,
                                "ok" to true,
                                "device_id" to identity.deviceId,
                                "device_name" to identity.deviceName
                            )
                        )
                    )
                    handleClipMeta(
                        input = input,
                        output = output,
                        paired = trustedPeer,
                        helloDeviceId = helloDeviceId,
                        helloDeviceName = helloDeviceName,
                        peerAddress = peerAddress,
                        listenPort = listenPort,
                        peerPin = peerPin
                    )
                }

                FileTransferProtocol.ModeTransfer -> {
                    if (helloProtocol != FileTransferProtocol.ProtocolIdV1) {
                        writeHelloAckRefusal(
                            output,
                            helloProtocol.ifEmpty { FileTransferProtocol.ProtocolIdV1 },
                            mode,
                            "unsupported_protocol",
                            Localization.t("This device used an unsupported protocol for push transfers.")
                        )
                        return
                    }
                    if (!acceptIncoming()) {
                        writeHelloAckRefusal(
                            output,
                            FileTransferProtocol.ProtocolIdV1,
                            FileTransferProtocol.ModeTransfer,
                            "receive_disabled",
                            Localization.t("This device is not accepting incoming transfers right now.")
                        )
                        return
                    }
                    val trustedPeer = paired ?: return
                    if (listenPort > 0 && peerAddress.isNotEmpty()) {
                        trustStore.noteAddress(trustedPeer.deviceId, peerAddress, listenPort)
                    }
                    FileTransferFrames.writeJson(
                        output,
                        FileTransferProtocol.FrameHelloAck,
                        FileTransferJson.write(
                            linkedMapOf<String, Any?>(
                                "protocol" to FileTransferProtocol.ProtocolIdV1,
                                "mode" to FileTransferProtocol.ModeTransfer,
                                "ok" to true,
                                "device_id" to identity.deviceId,
                                "device_name" to identity.deviceName
                            )
                        )
                    )
                    pushReceiver.receive(
                        input = input,
                        output = output,
                        helloDeviceId = helloDeviceId.ifEmpty { trustedPeer.deviceId },
                        helloDeviceName = trustedPeer.name.ifEmpty { helloDeviceName },
                        peerAddress = peerAddress,
                        peerPort = if (listenPort > 0) listenPort else trustedPeer.port,
                        peerPin = peerPin,
                        inboxStore = inboxStore,
                        cache = cache,
                        limits = limits,
                        onInboxChanged = onInboxChanged,
                        onCached = onCached,
                        onTextReceived = onTextReceived
                    )
                }

                else -> {
                    writeHelloAckRefusal(
                        output,
                        helloProtocol.ifEmpty { FileTransferProtocol.ProtocolIdV3 },
                        mode,
                        "mode_not_supported",
                        Localization.t("This phone does not handle that kind of connection.")
                    )
                }
            }
        } catch (error: Exception) {
            // Connection/TLS failures are closed in the worker's finally block.
            onError("Inbound session error", error)
        } finally {
            sessionPool?.release()
        }
    }

    private fun handleClipMeta(
        input: InputStream,
        output: OutputStream,
        paired: FileTransferTrustStore.Device,
        helloDeviceId: String,
        helloDeviceName: String,
        peerAddress: String,
        listenPort: Int,
        peerPin: String
    ) {
        val frame = readNextNonPingFrame(input, output)
        if (frame == null || frame.type != FileTransferProtocol.FrameClipMeta) {
            tryWriteError(output, "clip_meta_missing", Localization.t("The other device did not describe the clip."))
            return
        }

        val meta = try {
            FileTransferMetaParsing.ofJson(frame.text)
        } catch (error: FileTransferJson.Invalid) {
            writeClipMetaAck(
                output = output,
                clipId = "",
                accepted = false,
                alreadyCached = false,
                reason = error.message ?: "clip_meta_invalid",
                message = Localization.t("The clip announcement could not be read.")
            )
            return
        }

        val refusal = meta.validate(limits, FileTransferProtocol.nowUnixMs())
        if (refusal != null) {
            writeClipMetaAck(
                output = output,
                clipId = meta.clipId,
                accepted = false,
                alreadyCached = false,
                reason = refusal.reason,
                message = refusal.message
            )
            return
        }

        if (meta.sourceDeviceId.isNotEmpty() &&
            helloDeviceId.isNotEmpty() &&
            !meta.sourceDeviceId.equals(helloDeviceId, ignoreCase = true)
        ) {
            writeClipMetaAck(
                output = output,
                clipId = meta.clipId,
                accepted = false,
                alreadyCached = false,
                reason = "device_mismatch",
                message = Localization.t("The clip was announced by a device other than the one connected.")
            )
            return
        }

        val existing = inboxStore.find(meta.clipId)
        if (existing != null &&
            (existing.state == FileTransferInboxStore.STATE_CACHED ||
                existing.state == FileTransferInboxStore.STATE_WAITING_DOWNLOAD)
        ) {
            writeClipMetaAck(
                output = output,
                clipId = meta.clipId,
                accepted = true,
                alreadyCached = true
            )
            return
        }

        val effectivePort = if (listenPort > 0) listenPort else paired.port
        inboxStore.accept(
            meta = meta,
            sourceDeviceId = paired.deviceId,
            sourceDeviceName = paired.name.ifEmpty { helloDeviceName },
            sourceAddress = peerAddress,
            sourcePort = effectivePort,
            sourcePin = peerPin
        )
        onInboxChanged()

        writeClipMetaAck(
            output = output,
            clipId = meta.clipId,
            accepted = true,
            alreadyCached = false
        )
    }

    private fun readNextNonPingFrame(input: InputStream, output: OutputStream): FileTransferFrame? {
        while (true) {
            val frame = FileTransferFrames.read(input) ?: return null
            if (frame.type == FileTransferProtocol.FramePing) {
                FileTransferFrames.writeJson(output, FileTransferProtocol.FramePong, "{}")
                continue
            }
            if (frame.type == FileTransferProtocol.FramePong) continue
            return frame
        }
    }

    private fun writeHelloAckRefusal(
        output: OutputStream,
        protocol: String,
        mode: String,
        reason: String,
        message: String
    ) {
        try {
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHelloAck,
                FileTransferJson.write(
                    linkedMapOf<String, Any?>(
                        "protocol" to protocol,
                        "mode" to mode,
                        "ok" to false,
                        "reason" to reason,
                        "message" to message
                    )
                )
            )
        } catch (_: IOException) {
        }
    }

    private fun writeClipMetaAck(
        output: OutputStream,
        clipId: String,
        accepted: Boolean,
        alreadyCached: Boolean,
        reason: String = "",
        message: String = ""
    ) {
        val payload = linkedMapOf<String, Any?>(
            "protocol" to FileTransferProtocol.ProtocolIdV3,
            "clip_id" to clipId,
            "accepted" to accepted,
            "already_cached" to alreadyCached
        )
        if (reason.isNotEmpty()) payload["reason"] = reason
        if (message.isNotEmpty()) payload["message"] = message
        try {
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameClipMetaAck,
                FileTransferJson.write(payload)
            )
        } catch (_: IOException) {
        }
    }

    private fun tryWriteError(output: OutputStream, reason: String, message: String) {
        try {
            FileTransferFrames.writeError(output, reason, message)
        } catch (_: IOException) {
        }
    }

    private fun configureServerProtocols(serverSocket: SSLServerSocket) {
        val allowed = serverSocket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            serverSocket.enabledProtocols = allowed.toTypedArray()
        }
    }

    private fun configureClientProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }

    companion object {
        private const val MAX_CONCURRENT_SESSIONS = 2
        private const val MAX_UNPAIRED_SESSIONS = 2
        private const val MAX_GLOBAL_SESSIONS = 16
        private const val MAX_CONNECTIONS_PER_IP = 4
        private const val PRE_AUTH_TIMEOUT_MILLIS = 10_000
    }
}
