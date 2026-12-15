package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.security.GeneralSecurityException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * Outbound `pair_request` handshake client matching `src/FileTransferPairingSession.cs:Request`.
 *
 * Kept free of `android.*` imports so JVM loopback tests can exercise it directly against
 * [FileTransferListener].
 */
object FileTransferPairingClient {
    private const val CONNECT_TIMEOUT_MILLIS = 10_000
    private val OLDER_DEVICE_MESSAGE: String
        get() = Localization.t("The other device runs an older version of Paxclip that cannot answer pairing requests.")

    fun requestPairing(
        socketFactory: SSLSocketFactory,
        host: String,
        port: Int,
        expectedPin: String,
        expectedDeviceId: String,
        identity: FileTransferLocalIdentity,
        listenPort: Int,
        trustStore: FileTransferTrustStore,
        onStatus: (String) -> Unit = {}
    ): FileTransferPairingOutcome {
        var rawSocket: Socket? = null
        var sslSocket: SSLSocket? = null
        try {
            runCatching { onStatus(Localization.format("Connecting to {0}:{1}…", host, port)) }
            rawSocket = Socket()
            rawSocket.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MILLIS)
            rawSocket.soTimeout = FileTransferProtocol.DefaultTimeoutMillis

            val ssl = socketFactory.createSocket(rawSocket, host, port, true) as SSLSocket
            sslSocket = ssl
            configureProtocols(ssl)
            ssl.soTimeout = FileTransferProtocol.DefaultTimeoutMillis
            ssl.startHandshake()

            val peerCert = ssl.session.peerCertificates.firstOrNull() as? X509Certificate
            if (peerCert == null) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "server_certificate_missing",
                    message = Localization.t("The other device did not present a usable certificate.")
                )
            }
            val serverPin = FileTransferProtocol.sha256Hex(peerCert.encoded)
            val normalizedExpectedPin = expectedPin.trim()
            if (serverPin.length != 64 ||
                (normalizedExpectedPin.isNotEmpty() && !serverPin.equals(normalizedExpectedPin, ignoreCase = true))
            ) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_tls_refused",
                    message = Localization.t("The other device did not present the expected certificate.")
                )
            }

            val input = BufferedInputStream(ssl.inputStream)
            val output = BufferedOutputStream(ssl.outputStream)

            val localEph = FileTransferEcKey.create()
            val helloMap = linkedMapOf<String, Any?>(
                "protocol" to FileTransferProtocol.ProtocolIdV1,
                "mode" to FileTransferProtocol.ModePairRequest,
                "device_id" to identity.deviceId,
                "device_name" to identity.deviceName,
                "transfer_id" to "",
                "eph" to localEph.publicKeyBase64(),
                "relay_pub" to identity.relayPublicKeyB64
            )
            if (listenPort > 0) {
                helloMap["listen_port"] = listenPort
            }
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHello,
                FileTransferJson.write(helloMap)
            )

            val ackFrame = readNextNonPingFrame(input, output)
            if (ackFrame == null || ackFrame.type != FileTransferProtocol.FrameHelloAck) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_refused",
                    message = Localization.t("The other device did not accept the pairing request.")
                )
            }
            val ack = FileTransferJson.parseObject(ackFrame.text)
            if (!FileTransferJson.getBool(ack, "ok", false)) {
                val reason = FileTransferJson.getString(ack, "reason", "pairing_refused")
                val defaultMessage = FileTransferJson.getString(
                    ack,
                    "message",
                    Localization.t("The other device refused the pairing request.")
                )
                val message = if (reason == "pair_required" || reason == "unsupported_mode") {
                    OLDER_DEVICE_MESSAGE
                } else {
                    defaultMessage
                }
                return FileTransferPairingOutcome(succeeded = false, reason = reason, message = message)
            }
            if (FileTransferJson.getString(ack, "mode") != FileTransferProtocol.ModePairRequest) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_unsupported",
                    message = OLDER_DEVICE_MESSAGE
                )
            }

            val derivedId = FileTransferProtocol.deviceIdFor(serverPin)
            val ackId = FileTransferJson.getString(ack, "device_id")
            if (ackId.isNotEmpty() && !ackId.equals(derivedId, ignoreCase = true)) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "device_mismatch",
                    message = Localization.t("The other device claimed an identity that does not match its certificate.")
                )
            }
            val effectiveId = ackId.ifEmpty { derivedId }
            if (expectedDeviceId.isNotEmpty() && !effectiveId.equals(expectedDeviceId, ignoreCase = true)) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "device_mismatch",
                    message = Localization.t("The device that answered is not the one you selected. Look for it again and retry.")
                )
            }

            val serverName = FileTransferJson.getString(ack, "device_name", Localization.t("Paxclip device"))
                .trim()
                .ifEmpty { Localization.t("Paxclip device") }
            val serverRelayPub = FileTransferEcKey
                .fromPublicBase64(FileTransferJson.getString(ack, "relay_pub"))
                ?.publicKeyBase64()
                .orEmpty()

            if (FileTransferJson.getBool(ack, "already_paired", false)) {
                val saved = trustStore.upsert(
                    FileTransferTrustStore.Device(
                        deviceId = derivedId,
                        name = serverName,
                        certificatePin = serverPin,
                        publicKeyB64 = serverRelayPub,
                        receiveAllowed = true,
                        pairedUnixMs = FileTransferProtocol.nowUnixMs(),
                        address = host,
                        port = port
                    )
                )
                return FileTransferPairingOutcome(
                    succeeded = true,
                    alreadyPaired = true,
                    device = saved
                )
            }

            val serverEph = FileTransferEcKey.fromPublicBase64(FileTransferJson.getString(ack, "eph"))
                ?: return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_key_invalid",
                    message = Localization.t("The other device sent an unusable pairing key.")
                )

            ssl.soTimeout = FileTransferProtocol.PairDecisionTimeoutMillis
            runCatching { onStatus(Localization.format("Waiting for {0} to approve…", serverName)) }

            val decision = readNextNonPingFrame(input, output)
                ?: return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_cancelled",
                    message = Localization.t("The other device closed the pairing request.")
                )
            if (decision.type == FileTransferProtocol.FramePairResult) {
                val refused = FileTransferJson.parseObject(decision.text)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = FileTransferJson.getString(refused, "reason", "pairing_declined"),
                    message = FileTransferJson.getString(
                        refused,
                        "message",
                        Localization.t("The other device did not approve the pairing request.")
                    )
                )
            }
            if (decision.type != FileTransferProtocol.FramePairAccepted) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_failed",
                    message = Localization.t("Pairing did not complete.")
                )
            }

            val shared = FileTransferCrypto.rawAgree(localEph, serverEph)
            val clientProof = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairClientRole,
                "",
                identity.certificatePin,
                serverPin,
                shared
            )
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FramePairProof,
                FileTransferJson.write(linkedMapOf("proof" to clientProof))
            )

            val answer = readNextNonPingFrame(input, output)
                ?: return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_cancelled",
                    message = Localization.t("The other device closed the pairing request.")
                )
            if (answer.type == FileTransferProtocol.FramePairResult) {
                val refused = FileTransferJson.parseObject(answer.text)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = FileTransferJson.getString(refused, "reason", "pairing_failed"),
                    message = FileTransferJson.getString(refused, "message", Localization.t("Pairing did not complete."))
                )
            }
            if (answer.type != FileTransferProtocol.FramePairProof) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_failed",
                    message = Localization.t("Pairing did not complete.")
                )
            }
            val serverProofObj = FileTransferJson.parseObject(answer.text)
            val expectedServerProof = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairServerRole,
                "",
                identity.certificatePin,
                serverPin,
                shared
            )
            if (!FileTransferCrypto.verifyPairingProof(
                    expectedServerProof,
                    FileTransferJson.getString(serverProofObj, "proof")
                )
            ) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_proof_mismatch",
                    message = Localization.t("The other device could not prove it holds its certificate. Try again.")
                )
            }

            val finalFrame = readNextNonPingFrame(input, output)
                ?: return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_cancelled",
                    message = Localization.t("The other device closed the pairing request.")
                )
            if (finalFrame.type != FileTransferProtocol.FramePairResult) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_failed",
                    message = Localization.t("Pairing did not complete.")
                )
            }
            val finalObj = FileTransferJson.parseObject(finalFrame.text)
            if (!FileTransferJson.getBool(finalObj, "ok", false)) {
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = FileTransferJson.getString(finalObj, "reason", "pairing_failed"),
                    message = FileTransferJson.getString(finalObj, "message", Localization.t("Pairing did not complete."))
                )
            }

            val saved = trustStore.upsert(
                FileTransferTrustStore.Device(
                    deviceId = derivedId,
                    name = serverName,
                    certificatePin = serverPin,
                    publicKeyB64 = serverRelayPub,
                    receiveAllowed = true,
                    pairedUnixMs = FileTransferProtocol.nowUnixMs(),
                    address = host,
                    port = port
                )
            )
            return FileTransferPairingOutcome(succeeded = true, device = saved)
        } catch (ex: SSLException) {
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "pairing_tls_refused",
                message = Localization.format("The other device refused the secure connection ({0}).", ex.message ?: ex.javaClass.simpleName)
            )
        } catch (ex: IOException) {
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "pairing_connection_failed",
                message = Localization.format("Could not reach {0}:{1} ({2}). Tap Search again and check firewall.", host, port, ex.message ?: ex.javaClass.simpleName)
            )
        } catch (ex: FileTransferJson.Invalid) {
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "pairing_failed",
                message = ex.message ?: Localization.t("The other device sent an unreadable pairing message.")
            )
        } catch (ex: GeneralSecurityException) {
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "pairing_key_invalid",
                message = ex.message ?: Localization.t("The pairing key exchange could not complete.")
            )
        } finally {
            runCatching { sslSocket?.close() }
            runCatching { rawSocket?.close() }
        }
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

    private fun configureProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }
}
