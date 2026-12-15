package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicBoolean
import javax.security.auth.x500.X500Principal

data class FileTransferLocalIdentity(
    val deviceId: String,
    val deviceName: String,
    val certificatePin: String,
    val relayPublicKeyB64: String
)

data class FileTransferPairRequest(
    val deviceId: String,
    val deviceName: String,
    val address: String,
    val certificatePin: String,
    val fingerprint: String,
    val expiresAtMs: Long
)

data class FileTransferPairingOutcome(
    val succeeded: Boolean,
    val alreadyPaired: Boolean = false,
    val reason: String = "",
    val message: String = "",
    val device: FileTransferTrustStore.Device? = null
)

/**
 * Handles inbound `pair_request` handshakes from peer devices on the LAN.
 *
 * Follows the Paxclip pairing contract (`FileTransferEndpoint.cs` / `FileTransferPairingSession.cs`):
 * only one prompt is active at a time, explicit user approval is required before key confirmation
 * runs, and trust is persisted only after both sides complete the ECDH-bound proof and `PAIR_RESULT`.
 */
class FileTransferPairingServer(
    private val identity: FileTransferLocalIdentity,
    private val trustStore: FileTransferTrustStore,
    private val approve: ((FileTransferPairRequest) -> Boolean)? = null,
    private val onPaired: (FileTransferTrustStore.Device) -> Unit = {}
) {
    private val pairingActive = AtomicBoolean(false)

    fun handle(
        input: InputStream,
        output: OutputStream,
        hello: Map<String, Any?>,
        peerCertificate: X509Certificate?,
        peerAddress: String
    ): FileTransferPairingOutcome {
        val mode = FileTransferJson.getString(hello, "mode")
        if (mode != FileTransferProtocol.ModePairRequest) {
            val message = Localization.t("This device is not accepting pairing requests.")
            tryWriteHelloAckRefusal(output, mode, "not_pairing", message)
            return FileTransferPairingOutcome(succeeded = false, reason = "not_pairing", message = message)
        }

        if (peerCertificate == null) {
            val message = Localization.t("The other device did not present a usable certificate.")
            tryWriteHelloAckRefusal(output, mode, "client_certificate_missing", message)
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "client_certificate_missing",
                message = message
            )
        }

        val peerPin = FileTransferProtocol.sha256Hex(peerCertificate.encoded)
        if (peerPin.length != 64) {
            val message = Localization.t("The other device did not present a usable certificate.")
            tryWriteHelloAckRefusal(output, mode, "client_certificate_missing", message)
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "client_certificate_missing",
                message = message
            )
        }

        val expectedDeviceId = FileTransferProtocol.deviceIdFor(peerPin)
        val helloDeviceId = FileTransferJson.getString(hello, "device_id")
        if (helloDeviceId.isNotEmpty() && !helloDeviceId.equals(expectedDeviceId, ignoreCase = true)) {
            val message = Localization.t("The device identified itself with an identity that does not match its certificate.")
            tryWriteHelloAckRefusal(output, mode, "device_mismatch", message)
            return FileTransferPairingOutcome(succeeded = false, reason = "device_mismatch", message = message)
        }

        val listenPort = FileTransferJson.getInt(hello, "listen_port", 0)
        val known = trustStore.findByPin(peerPin)
        if (known != null) {
            val updated = if (peerAddress.isNotEmpty() && listenPort > 0) {
                trustStore.noteAddress(known.deviceId, peerAddress, listenPort)
                trustStore.findByPin(peerPin) ?: known
            } else {
                known
            }
            return try {
                FileTransferFrames.writeJson(
                    output,
                    FileTransferProtocol.FrameHelloAck,
                    FileTransferJson.write(
                        linkedMapOf<String, Any?>(
                            "protocol" to FileTransferProtocol.ProtocolIdV1,
                            "mode" to FileTransferProtocol.ModePairRequest,
                            "ok" to true,
                            "already_paired" to true,
                            "device_id" to identity.deviceId,
                            "device_name" to identity.deviceName
                        )
                    )
                )
                FileTransferPairingOutcome(succeeded = true, alreadyPaired = true, device = updated)
            } catch (error: IOException) {
                FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "connection_failed",
                    message = error.message ?: Localization.t("The pairing connection closed.")
                )
            }
        }

        val approver = approve
        if (approver == null) {
            val message = Localization.t("This device is not accepting pairing requests right now.")
            tryWriteHelloAckRefusal(output, mode, "pairing_unavailable", message)
            return FileTransferPairingOutcome(succeeded = false, reason = "pairing_unavailable", message = message)
        }

        if (!pairingActive.compareAndSet(false, true)) {
            val message = Localization.t("Another pairing request is already waiting on this device. Try again in a moment.")
            tryWriteHelloAckRefusal(output, mode, "pairing_busy", message)
            return FileTransferPairingOutcome(succeeded = false, reason = "pairing_busy", message = message)
        }

        try {
            val rawName = extractCommonName(peerCertificate).ifEmpty {
                FileTransferJson.getString(hello, "device_name").trim().ifEmpty { Localization.t("Paxclip device") }
            }
            val peerName = if (rawName.length > 64) rawName.substring(0, 64) else rawName

            val localEph = FileTransferEcKey.create()
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FrameHelloAck,
                FileTransferJson.write(
                    linkedMapOf<String, Any?>(
                        "protocol" to FileTransferProtocol.ProtocolIdV1,
                        "mode" to FileTransferProtocol.ModePairRequest,
                        "ok" to true,
                        "state" to "prompting",
                        "device_id" to identity.deviceId,
                        "device_name" to identity.deviceName,
                        "eph" to localEph.publicKeyBase64(),
                        "relay_pub" to identity.relayPublicKeyB64
                    )
                )
            )

            val request = FileTransferPairRequest(
                deviceId = expectedDeviceId,
                deviceName = peerName,
                address = peerAddress,
                certificatePin = peerPin,
                fingerprint = trustStore.fingerprintGroups(peerPin, 8),
                expiresAtMs = System.currentTimeMillis() + FileTransferProtocol.PairDecisionSeconds * 1000L
            )

            val approved = try {
                approver(request)
            } catch (_: Exception) {
                false
            }
            if (!approved) {
                val message = Localization.t("The other device did not approve the pairing request.")
                tryWritePairResult(output, ok = false, reason = "pairing_declined", message = message)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_declined",
                    message = message
                )
            }

            FileTransferFrames.writeJson(output, FileTransferProtocol.FramePairAccepted, "{}")

            val helloEph = FileTransferJson.getString(hello, "eph")
            val peerEph = FileTransferEcKey.fromPublicBase64(helloEph)
            if (peerEph == null) {
                val message = Localization.t("The other device sent an unusable pairing key.")
                tryWritePairResult(output, ok = false, reason = "pairing_key_invalid", message = message)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_key_invalid",
                    message = message
                )
            }

            val shared = try {
                FileTransferCrypto.rawAgree(localEph, peerEph)
            } catch (_: Exception) {
                val message = Localization.t("The other device sent an unusable pairing key.")
                tryWritePairResult(output, ok = false, reason = "pairing_key_invalid", message = message)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_key_invalid",
                    message = message
                )
            }

            val proofFrame = readNextNonPingFrame(input, output)
            if (proofFrame == null || proofFrame.type != FileTransferProtocol.FramePairProof) {
                val message = Localization.t("The other device did not complete the pairing proof.")
                tryWritePairResult(output, ok = false, reason = "pairing_failed", message = message)
                return FileTransferPairingOutcome(succeeded = false, reason = "pairing_failed", message = message)
            }

            val suppliedProof = try {
                FileTransferJson.getString(FileTransferJson.parseObject(proofFrame.text), "proof")
            } catch (_: FileTransferJson.Invalid) {
                val message = Localization.t("The other device did not complete the pairing proof.")
                tryWritePairResult(output, ok = false, reason = "pairing_failed", message = message)
                return FileTransferPairingOutcome(succeeded = false, reason = "pairing_failed", message = message)
            }

            val expectedClient = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairClientRole,
                "",
                peerPin,
                identity.certificatePin,
                shared
            )
            if (!FileTransferCrypto.verifyPairingProof(expectedClient, suppliedProof)) {
                val message = Localization.t("The other device could not prove it holds its certificate.")
                tryWritePairResult(output, ok = false, reason = "pairing_proof_mismatch", message = message)
                return FileTransferPairingOutcome(
                    succeeded = false,
                    reason = "pairing_proof_mismatch",
                    message = message
                )
            }

            val serverProof = FileTransferCrypto.derivePairingProof(
                FileTransferProtocol.PairServerRole,
                "",
                peerPin,
                identity.certificatePin,
                shared
            )
            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FramePairProof,
                FileTransferJson.write(linkedMapOf("proof" to serverProof))
            )

            FileTransferFrames.writeJson(
                output,
                FileTransferProtocol.FramePairResult,
                FileTransferJson.write(
                    linkedMapOf<String, Any?>(
                        "ok" to true,
                        "device_id" to identity.deviceId,
                        "device_name" to identity.deviceName
                    )
                )
            )

            val peerRelayPub = FileTransferJson.getString(hello, "relay_pub")
            val validRelayPub = FileTransferEcKey.fromPublicBase64(peerRelayPub)?.publicKeyBase64().orEmpty()
            val device = trustStore.upsert(
                FileTransferTrustStore.Device(
                    deviceId = expectedDeviceId,
                    name = peerName,
                    certificatePin = peerPin,
                    publicKeyB64 = validRelayPub,
                    receiveAllowed = true,
                    pairedUnixMs = FileTransferProtocol.nowUnixMs(),
                    address = peerAddress,
                    port = if (listenPort > 0) listenPort else 0
                )
            )
            onPaired(device)
            return FileTransferPairingOutcome(succeeded = true, device = device)
        } catch (error: IOException) {
            return FileTransferPairingOutcome(
                succeeded = false,
                reason = "connection_failed",
                message = error.message ?: Localization.t("The pairing connection closed.")
            )
        } finally {
            pairingActive.set(false)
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

    private fun tryWriteHelloAckRefusal(
        output: OutputStream,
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
                        "protocol" to FileTransferProtocol.ProtocolIdV1,
                        "mode" to mode.ifEmpty { FileTransferProtocol.ModePairRequest },
                        "ok" to false,
                        "reason" to reason,
                        "message" to message
                    )
                )
            )
        } catch (_: IOException) {
        }
    }

    private fun tryWritePairResult(
        output: OutputStream,
        ok: Boolean,
        reason: String,
        message: String
    ) {
        try {
            val payload = linkedMapOf<String, Any?>("ok" to ok)
            if (reason.isNotEmpty()) payload["reason"] = reason
            if (message.isNotEmpty()) payload["message"] = message
            FileTransferFrames.writeJson(output, FileTransferProtocol.FramePairResult, FileTransferJson.write(payload))
        } catch (_: IOException) {
        }
    }

    private fun extractCommonName(certificate: X509Certificate): String {
        val rfc2253 = try {
            certificate.subjectX500Principal.getName(X500Principal.RFC2253)
        } catch (_: Exception) {
            return ""
        }
        for (rdn in splitUnescaped(rfc2253, ',')) {
            for (attribute in splitUnescaped(rdn, '+')) {
                val eq = attribute.indexOf('=')
                if (eq <= 0) continue
                val key = attribute.substring(0, eq).trim()
                if (key.equals("CN", ignoreCase = true) || key == "2.5.4.3") {
                    val value = unescapeRfc2253Value(attribute.substring(eq + 1).trim())
                    if (value.isNotBlank()) return value
                }
            }
        }
        return ""
    }

    private fun splitUnescaped(text: String, delimiter: Char): List<String> {
        val parts = ArrayList<String>()
        val current = StringBuilder()
        var inQuotes = false
        var escaped = false
        for (ch in text) {
            when {
                escaped -> {
                    current.append(ch)
                    escaped = false
                }
                ch == '\\' -> {
                    current.append(ch)
                    escaped = true
                }
                ch == '"' -> {
                    current.append(ch)
                    inQuotes = !inQuotes
                }
                ch == delimiter && !inQuotes -> {
                    parts.add(current.toString())
                    current.setLength(0)
                }
                else -> current.append(ch)
            }
        }
        parts.add(current.toString())
        return parts
    }

    private fun unescapeRfc2253Value(raw: String): String {
        if (raw.isEmpty() || raw.startsWith('#')) return ""
        val unwrapped = if (raw.length >= 2 && raw.startsWith('"') && raw.endsWith('"')) {
            raw.substring(1, raw.length - 1)
        } else {
            raw
        }
        val out = StringBuilder(unwrapped.length)
        var i = 0
        while (i < unwrapped.length) {
            val ch = unwrapped[i]
            if (ch == '\\' && i + 1 < unwrapped.length) {
                val next = unwrapped[i + 1]
                if (next.isHexDigit() && i + 2 < unwrapped.length && unwrapped[i + 2].isHexDigit()) {
                    // Collect consecutive hex-escaped UTF-8 bytes
                    val bytes = ArrayList<Byte>()
                    while (i + 2 < unwrapped.length &&
                        unwrapped[i] == '\\' &&
                        unwrapped[i + 1].isHexDigit() &&
                        unwrapped[i + 2].isHexDigit()
                    ) {
                        val b = unwrapped.substring(i + 1, i + 3).toInt(16).toByte()
                        bytes.add(b)
                        i += 3
                    }
                    out.append(String(bytes.toByteArray(), Charsets.UTF_8))
                    continue
                }
                out.append(next)
                i += 2
            } else {
                out.append(ch)
                i++
            }
        }
        return out.toString().trim()
    }

    private fun Char.isHexDigit(): Boolean =
        this in '0'..'9' || this in 'a'..'f' || this in 'A'..'F'
}
