package me.onj.clipman.filetransfer

import android.content.Context
import android.util.Base64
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
 */
class FileTransferIdentity private constructor(
    private val context: Context,
    private val entry: KeyStore.PrivateKeyEntry
) {
    val certificate: X509Certificate get() = entry.certificate as X509Certificate

    val privateKey: PrivateKey get() = entry.privateKey

    val certificatePin: String
        get() = FileTransferProtocol.sha256Hex(certificate.encoded)

    val deviceId: String
        get() = "did:clipman:cert:" + certificatePin.substring(0, 32)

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
            FileTransferIdentity(context, entry)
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

/** Base64 helper for the Android side of the wire contract (standard alphabet, no wrapping). */
fun ByteArray.toBase64(): String = Base64.encodeToString(this, Base64.NO_WRAP)!!