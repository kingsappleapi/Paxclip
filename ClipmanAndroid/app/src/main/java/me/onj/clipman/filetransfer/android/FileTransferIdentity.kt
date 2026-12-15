package me.onj.clipman.filetransfer

import android.content.Context
import android.util.Base64
import java.io.File
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.PrivateKey
import java.security.Signature
import java.security.cert.X509Certificate
import java.security.spec.ECGenParameterSpec
import java.time.Duration
import java.util.Date
import javax.security.auth.x500.X500Principal

/**
 * The Android device identity: one self-signed P-256 certificate whose private key stays inside the
 * Android keystore. The device id is derived from the certificate bytes, so pairing pins the exact
 * certificate rather than a name somebody could retype (docs/file-transfer/01-protocol.md).
 *
 * The relay key lives beside it as a separate P-256 key, because a keystore key is not exportable and
 * the relay needs a private scalar it can use for ECDH on every device.
 */
class FileTransferIdentity private constructor(
    private val context: Context,
    private val entry: KeyStore.PrivateKeyEntry,
    val relay: FileTransferRelayKey
) {
    val certificate: X509Certificate get() = entry.certificate as X509Certificate

    val privateKey: PrivateKey get() = entry.privateKey

    val certificatePin: String
        get() = FileTransferProtocol.sha256Hex(certificate.encoded)

    val deviceId: String
        get() = "did:clipman:cert:" + certificatePin.substring(0, 32)

    /** The public key a peer wraps a relay content key for. */
    val publicKeyB64: String get() = relay.publicKeyB64

    fun sign(data: ByteArray): ByteArray {
        val signature = Signature.getInstance("SHA256withECDSA")
        signature.initSign(entry.privateKey)
        signature.update(data)
        return signature.sign()
    }

    companion object {
        private const val KEYSTORE = "AndroidKeyStore"
        private const val ALIAS = "paxclip-file-transfer-identity"
        private val keyLock = Any()

        fun load(context: Context): FileTransferIdentity = synchronized(keyLock) {
            val store = KeyStore.getInstance(KEYSTORE).apply { load(null) }
            var entry = runCatching { store.getEntry(ALIAS, null) as? KeyStore.PrivateKeyEntry }.getOrNull()
            if (entry == null || !canSignForTls(entry.privateKey)) {
                runCatching { store.deleteEntry(ALIAS) }
                createKey()
                store.load(null)
                entry = store.getEntry(ALIAS, null) as KeyStore.PrivateKeyEntry
            }
            FileTransferIdentity(context, entry, FileTransferRelayKey.open(File(context.filesDir, "file-transfer")))
        }

        private fun canSignForTls(privateKey: PrivateKey): Boolean {
            return try {
                Signature.getInstance("NONEwithECDSA").initSign(privateKey)
                Signature.getInstance("SHA256withECDSA").initSign(privateKey)
                true
            } catch (_: Exception) {
                false
            }
        }

        private fun createKey() {
            val generator = KeyPairGenerator.getInstance("EC", KEYSTORE)
            generator.initialize(
                android.security.keystore.KeyGenParameterSpec.Builder(
                    ALIAS,
                    android.security.keystore.KeyProperties.PURPOSE_SIGN or
                        android.security.keystore.KeyProperties.PURPOSE_VERIFY
                )
                    .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                    .setDigests(
                        android.security.keystore.KeyProperties.DIGEST_NONE,
                        android.security.keystore.KeyProperties.DIGEST_SHA256,
                        android.security.keystore.KeyProperties.DIGEST_SHA384,
                        android.security.keystore.KeyProperties.DIGEST_SHA512
                    )
                    .setCertificateSubject(X500Principal("CN=Paxclip Android"))
                    .setCertificateNotBefore(Date(System.currentTimeMillis() - 86_400_000L))
                    .setCertificateNotAfter(Date(System.currentTimeMillis() + 10L * 365L * 86_400_000L))
                    .build()
            )
            generator.generateKeyPair()
        }
    }
}

/**
 * The relay key pair, stored in the app's private folder. It is not a keystore key because ECDH
 * needs the scalar; the file never leaves the app sandbox and is only readable by this app.
 */
class FileTransferRelayKey private constructor(
    val key: FileTransferEcKey
) {
    val publicKeyB64: String get() = key.publicKeyBase64()

    companion object {
        private const val FILE_NAME = "relay-key.json"

        fun open(directory: File): FileTransferRelayKey {
            directory.mkdirs()
            val file = File(directory, FILE_NAME)
            if (file.isFile) {
                try {
                    val document = FileTransferJson.parseObject(file.readText(Charsets.UTF_8))
                    val key = FileTransferEcKey.fromHex(
                        FileTransferJson.getString(document, "x"),
                        FileTransferJson.getString(document, "y"),
                        FileTransferJson.getString(document, "d")
                    )
                    if (key.hasPrivate) return FileTransferRelayKey(key)
                } catch (error: Exception) {
                    // A damaged key is replaced: pairings must then be made again, which is visible.
                }
            }
            val created = FileTransferEcKey.create()
            val document = linkedMapOf<String, Any?>(
                "version" to 1,
                "x" to FileTransferProtocol.hex(created.x),
                "y" to FileTransferProtocol.hex(created.y),
                "d" to FileTransferProtocol.hex(created.d ?: ByteArray(0)),
                "created_unix_ms" to FileTransferProtocol.nowUnixMs()
            )
            val temporary = File(directory, "$FILE_NAME.tmp")
            temporary.writeText(FileTransferJson.write(document), Charsets.UTF_8)
            if (file.exists()) file.delete()
            temporary.renameTo(file)
            return FileTransferRelayKey(created)
        }
    }
}

/** Base64 helper for the Android side of the wire contract (standard alphabet, no wrapping). */
fun ByteArray.toBase64(): String = Base64.encodeToString(this, Base64.NO_WRAP)!!