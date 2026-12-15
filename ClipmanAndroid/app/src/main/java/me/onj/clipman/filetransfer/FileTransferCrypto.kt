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
import javax.crypto.Cipher
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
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

    /** SEC1 uncompressed point as base64; the only public-key spelling the relay accepts. */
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
 * The relay envelope profile frozen in docs/file-transfer/13-relay-contract.md:
 * ECDH P-256 -> SHA-256(Z) -> HKDF-SHA256 -> AES-256-CBC + HMAC-SHA256. The server never holds a key,
 * so everything here runs on the two devices only (ADR-0002, ADR-0005).
 */
object FileTransferCrypto {
    const val KEY_BYTES = 32
    const val IV_BYTES = 16
    const val TAG_BYTES = 32

    const val RELAY_SALT = "paxclip-relay-v1"
    const val KEK_INFO = "paxclip-relay-kek-v1"
    const val META_KEY_INFO = "paxclip-relay-meta-enc-v1"
    const val META_MAC_INFO = "paxclip-relay-meta-mac-v1"
    const val CHUNK_KEY_INFO = "paxclip-relay-chunk-enc-v1"
    const val CHUNK_MAC_INFO = "paxclip-relay-chunk-mac-v1"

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

    /** SHA-256 of the raw x-coordinate, which is what every client feeds into HKDF. */
    fun agree(own: FileTransferEcKey, peer: FileTransferEcKey): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(rawAgree(own, peer))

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

    /** RFC 5869 HKDF with SHA-256, over UTF-8 salt and info strings from the frozen list. */
    fun hkdfSha256(ikm: ByteArray, salt: String, info: String, length: Int): ByteArray =
        hkdfSha256(ikm, salt.toByteArray(Charsets.UTF_8), info.toByteArray(Charsets.UTF_8), length)

    fun hkdfSha256(ikm: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        require(length in 1..255 * KEY_BYTES) { "HKDF output must be between 1 and 8160 bytes." }
        val effectiveSalt = if (salt.isEmpty()) ByteArray(KEY_BYTES) else salt
        val extract = Mac.getInstance("HmacSHA256")
        extract.init(SecretKeySpec(effectiveSalt, "HmacSHA256"))
        val pseudoRandomKey = extract.doFinal(ikm)
        val expand = Mac.getInstance("HmacSHA256")
        expand.init(SecretKeySpec(pseudoRandomKey, "HmacSHA256"))
        val output = ByteArray(length)
        var previous = ByteArray(0)
        var offset = 0
        var counter = 1
        while (offset < length) {
            expand.reset()
            expand.update(previous)
            expand.update(info)
            expand.update(counter.toByte())
            previous = expand.doFinal()
            val take = minOf(previous.size, length - offset)
            previous.copyInto(output, offset, 0, take)
            offset += take
            counter++
        }
        return output
    }

    fun kek(sharedSecret: ByteArray): ByteArray = hkdfSha256(sharedSecret, RELAY_SALT, KEK_INFO, KEY_BYTES)
    fun metaKey(cek: ByteArray): ByteArray = hkdfSha256(cek, RELAY_SALT, META_KEY_INFO, KEY_BYTES)
    fun metaMacKey(cek: ByteArray): ByteArray = hkdfSha256(cek, RELAY_SALT, META_MAC_INFO, KEY_BYTES)
    fun chunkKey(cek: ByteArray): ByteArray = hkdfSha256(cek, RELAY_SALT, CHUNK_KEY_INFO, KEY_BYTES)
    fun chunkMacKey(cek: ByteArray): ByteArray = hkdfSha256(cek, RELAY_SALT, CHUNK_MAC_INFO, KEY_BYTES)

    /** Wraps the content key with the key-encryption key; two AES blocks, no padding. */
    fun wrapCek(sharedSecret: ByteArray, cek: ByteArray): ByteArray {
        require(cek.size == KEY_BYTES) { "A content key must be 32 bytes." }
        return aesCbcEncrypt(kek(sharedSecret), ByteArray(IV_BYTES), cek, false)
    }

    fun unwrapCek(sharedSecret: ByteArray, wrapped: ByteArray): ByteArray {
        require(wrapped.size == KEY_BYTES) { "A wrapped content key must be 32 bytes." }
        return aesCbcDecrypt(kek(sharedSecret), ByteArray(IV_BYTES), wrapped, false)
    }

    fun metaTag(cek: ByteArray, iv: ByteArray, ciphertext: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(metaMacKey(cek), "HmacSHA256"))
        mac.update(iv)
        mac.update(ciphertext)
        return mac.doFinal()
    }

    /** Seals the clip metadata; the tag covers the IV and the ciphertext. */
    fun metaEncrypt(cek: ByteArray, iv: ByteArray, plaintext: ByteArray): Pair<ByteArray, ByteArray> {
        val ciphertext = aesCbcEncrypt(metaKey(cek), iv, plaintext, true)
        return ciphertext to metaTag(cek, iv, ciphertext)
    }

    fun metaDecrypt(cek: ByteArray, iv: ByteArray, ciphertext: ByteArray, tag: ByteArray): ByteArray? {
        if (cek.size != KEY_BYTES || iv.size != IV_BYTES || tag.size != TAG_BYTES) return null
        if (ciphertext.isEmpty() || ciphertext.size % 16 != 0) return null
        val expected = metaTag(cek, iv, ciphertext)
        if (!constantTimeEquals(expected, tag)) return null
        return try {
            aesCbcDecrypt(metaKey(cek), iv, ciphertext, true)
        } catch (error: Exception) {
            null
        }
    }

    /**
     * The associated data a relay chunk is bound to. Binding the slot into the MAC is what stops a
     * chunk from being replayed in another position.
     */
    fun chunkAad(transferId: String, entryIndex: Int, chunkIndex: Int): String =
        "paxclip-relay-chunk-v1|$transferId|$entryIndex|$chunkIndex"

    fun chunkTag(cek: ByteArray, aad: String, iv: ByteArray, ciphertext: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(chunkMacKey(cek), "HmacSHA256"))
        mac.update(aad.toByteArray(Charsets.UTF_8))
        mac.update(iv)
        mac.update(ciphertext)
        return mac.doFinal()
    }

    /** Seals one chunk as iv || ciphertext || tag, exactly what the relay stores. */
    fun sealChunk(cek: ByteArray, iv: ByteArray, aad: String, plaintext: ByteArray): ByteArray {
        require(iv.size == IV_BYTES) { "A 16-byte IV is required." }
        val ciphertext = aesCbcEncrypt(chunkKey(cek), iv, plaintext, true)
        val tag = chunkTag(cek, aad, iv, ciphertext)
        return iv + ciphertext + tag
    }

    fun openChunk(cek: ByteArray, aad: String, sealed: ByteArray): ByteArray? {
        if (cek.size != KEY_BYTES) return null
        if (sealed.size <= IV_BYTES + TAG_BYTES) return null
        val ciphertextLength = sealed.size - IV_BYTES - TAG_BYTES
        if (ciphertextLength % 16 != 0) return null
        val iv = sealed.copyOfRange(0, IV_BYTES)
        val ciphertext = sealed.copyOfRange(IV_BYTES, IV_BYTES + ciphertextLength)
        val tag = sealed.copyOfRange(IV_BYTES + ciphertextLength, sealed.size)
        val expected = chunkTag(cek, aad, iv, ciphertext)
        if (!constantTimeEquals(expected, tag)) return null
        return try {
            aesCbcDecrypt(chunkKey(cek), iv, ciphertext, true)
        } catch (error: Exception) {
            null
        }
    }

    fun randomIv(): ByteArray = ByteArray(IV_BYTES).also { SecureRandom().nextBytes(it) }
    fun randomContentKey(): ByteArray = ByteArray(KEY_BYTES).also { SecureRandom().nextBytes(it) }

    fun constantTimeEquals(first: ByteArray?, second: ByteArray?): Boolean {
        if (first == null || second == null || first.size != second.size) return false
        var difference = 0
        for (index in first.indices) difference = difference or (first[index].toInt() xor second[index].toInt())
        return difference == 0
    }

    private fun aesCbcEncrypt(key: ByteArray, iv: ByteArray, data: ByteArray, padding: Boolean): ByteArray {
        val cipher = Cipher.getInstance("AES/CBC/" + if (padding) "PKCS5Padding" else "NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return cipher.doFinal(data)
    }

    private fun aesCbcDecrypt(key: ByteArray, iv: ByteArray, data: ByteArray, padding: Boolean): ByteArray {
        val cipher = Cipher.getInstance("AES/CBC/" + if (padding) "PKCS5Padding" else "NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return cipher.doFinal(data)
    }
}