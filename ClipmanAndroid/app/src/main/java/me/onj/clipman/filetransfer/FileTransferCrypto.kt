package me.onj.clipman.filetransfer

import java.math.BigInteger
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPrivateKey
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPrivateKeySpec
import java.security.spec.ECPublicKeySpec
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * A P-256 key in the shape every Paxclip client agrees on: the public part is the SEC1 uncompressed
 * point (0x04 || X || Y) and the private part is the raw scalar. Only JCA is used, so the same code
 * runs on Android and in a plain JVM test.
 */
class FileTransferEcKey(
    val x: ByteArray,
    val y: ByteArray,
    val d: ByteArray?
) {
    val hasPrivate: Boolean get() = d != null && d.size == COORDINATE_BYTES
    val hasPoint: Boolean get() = x.size == COORDINATE_BYTES && y.size == COORDINATE_BYTES

    /** SEC1 uncompressed point as base64. */
    fun publicKeyBase64(): String {
        val point = ByteArray(POINT_BYTES)
        point[0] = 0x04
        x.copyInto(point, 1)
        y.copyInto(point, 1 + COORDINATE_BYTES)
        return androidFreeBase64(point)
    }

    companion object {
        const val COORDINATE_BYTES = 32
        const val POINT_BYTES = 65

        private val curve: ECParameterSpec by lazy {
            val parameters = AlgorithmParameters.getInstance("EC")
            parameters.init(ECGenParameterSpec("secp256r1"))
            parameters.getParameterSpec(ECParameterSpec::class.java)
        }

        fun curveParameters(): ECParameterSpec = curve

        fun fromHex(x: String, y: String, d: String?): FileTransferEcKey =
            FileTransferEcKey(hexToBytes(x), hexToBytes(y), d?.let { hexToBytes(it) })

        fun fromPublicPoint(point: ByteArray): FileTransferEcKey? {
            if (point.size != POINT_BYTES || point[0] != 0x04.toByte()) return null
            return FileTransferEcKey(point.copyOfRange(1, 1 + COORDINATE_BYTES),
                point.copyOfRange(1 + COORDINATE_BYTES, POINT_BYTES), null)
        }

        fun fromPublicBase64(value: String): FileTransferEcKey? {
            val bytes = base64ToBytes(value) ?: return null
            return fromPublicPoint(bytes)
        }

        /** A fresh ephemeral key, used once per transfer and then dropped. */
        fun create(): FileTransferEcKey {
            val generator = KeyPairGenerator.getInstance("EC")
            generator.initialize(ECGenParameterSpec("secp256r1"), SecureRandom())
            val pair = generator.generateKeyPair()
            val public = pair.public as ECPublicKey
            val private = pair.private as ECPrivateKey
            return FileTransferEcKey(
                unsignedFixed(public.w.affineX),
                unsignedFixed(public.w.affineY),
                unsignedFixed(private.s)
            )
        }

        fun toPublicKey(key: FileTransferEcKey): ECPublicKey {
            val point = ECPoint(BigInteger(1, key.x), BigInteger(1, key.y))
            return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, curve)) as ECPublicKey
        }

        fun toPrivateKey(key: FileTransferEcKey): ECPrivateKey {
            val scalar = key.d ?: throw IllegalArgumentException("The key has no private scalar.")
            return KeyFactory.getInstance("EC").generatePrivate(ECPrivateKeySpec(BigInteger(1, scalar), curve)) as ECPrivateKey
        }

        private fun unsignedFixed(value: BigInteger): ByteArray {
            val bytes = value.toByteArray()
            if (bytes.size == COORDINATE_BYTES) return bytes
            val out = ByteArray(COORDINATE_BYTES)
            if (bytes.size > COORDINATE_BYTES) {
                // BigInteger keeps a leading zero byte for positive values; drop it.
                bytes.copyInto(out, 0, bytes.size - COORDINATE_BYTES, bytes.size)
            } else {
                bytes.copyInto(out, COORDINATE_BYTES - bytes.size)
            }
            return out
        }
    }
}

/** Base64 in the standard alphabet; kept here so the kernel never depends on Android classes. */
internal fun androidFreeBase64(bytes: ByteArray): String = java.util.Base64.getEncoder().encodeToString(bytes)

internal fun base64ToBytes(value: String?): ByteArray? {
    if (value.isNullOrEmpty()) return null
    return try {
        java.util.Base64.getDecoder().decode(value)
    } catch (error: IllegalArgumentException) {
        null
    }
}

internal fun hexToBytes(value: String): ByteArray {
    val clean = value.trim()
    val out = ByteArray(clean.length / 2)
    for (index in out.indices) {
        out[index] = clean.substring(index * 2, index * 2 + 2).toInt(16).toByte()
    }
    return out
}

/**
 * Cryptographic primitives for LAN pairing (ephemeral ECDH P-256 and HMAC-SHA256 pairing proofs).
 */
object FileTransferCrypto {
    const val KEY_BYTES = 32

    /** Raw 32-byte x-coordinate from ECDH P-256, without hashing. */
    fun rawAgree(own: FileTransferEcKey, peer: FileTransferEcKey): ByteArray {
        require(own.hasPrivate) { "The local P-256 key must include its private scalar." }
        val exchange = KeyAgreement.getInstance("ECDH")
        exchange.init(FileTransferEcKey.toPrivateKey(own))
        exchange.doPhase(FileTransferEcKey.toPublicKey(peer), true)
        val raw = exchange.generateSecret()
        if (raw.size == KEY_BYTES) return raw
        val normalized = ByteArray(KEY_BYTES)
        if (raw.size > KEY_BYTES) {
            raw.copyInto(normalized, 0, raw.size - KEY_BYTES, raw.size)
        } else {
            raw.copyInto(normalized, KEY_BYTES - raw.size)
        }
        return normalized
    }

    /** Pairing proof bound to both certificate pins, the pairing code, and the ECDH secret. */
    fun derivePairingProof(
        role: String,
        code: String,
        clientPin: String,
        serverPin: String,
        sharedSecret: ByteArray
    ): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(sharedSecret)
        digest.update(FileTransferProtocol.PairingDomain.toByteArray(Charsets.UTF_8))
        val key = digest.digest()
        val binding = "${FileTransferProtocol.PairingDomain}|$role|$code|$clientPin|$serverPin"
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return androidFreeBase64(mac.doFinal(binding.toByteArray(Charsets.UTF_8)))
    }

    fun verifyPairingProof(expected: String, supplied: String): Boolean {
        if (expected.isEmpty() || supplied.isEmpty()) return false
        val left = base64ToBytes(expected) ?: return false
        val right = base64ToBytes(supplied) ?: return false
        return constantTimeEquals(left, right)
    }

    fun constantTimeEquals(first: ByteArray?, second: ByteArray?): Boolean {
        if (first == null || second == null || first.size != second.size) return false
        var difference = 0
        for (index in first.indices) difference = difference or (first[index].toInt() xor second[index].toInt())
        return difference == 0
    }
}