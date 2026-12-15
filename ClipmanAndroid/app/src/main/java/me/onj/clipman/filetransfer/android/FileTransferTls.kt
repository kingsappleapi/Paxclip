package me.onj.clipman.filetransfer

import me.onj.clipman.Localization
import android.content.Context
import java.net.Socket
import java.security.KeyStore
import java.security.Principal
import java.security.PrivateKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.KeyManager
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLServerSocketFactory
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManager
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509KeyManager
import javax.net.ssl.X509TrustManager

/**
 * TLS for the LAN file clipboard.
 *
 * Identity is carried by pinned certificates, not by a certificate authority: the phone only talks to
 * a device whose certificate pin it learned while pairing, and that device only talks to a phone whose
 * pin it learned the same way (docs/file-transfer/01-protocol.md, ADR-0003).
 */
object FileTransferTls {
    private const val KEY_ALIAS = "paxclip-file-transfer-identity"

    /**
     * Wraps [KeyManagerFactory]'s key manager so the local identity alias is selected consistently
     * for both client and server TLS handshakes even when the peer sends an empty or mismatched CA list.
     */
    fun aliasKeyManagers(keyStore: KeyStore, password: CharArray? = null): Array<KeyManager> {
        val factory = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, password)
        }
        val keyAlgorithm = keyStore.getCertificate(KEY_ALIAS)?.publicKey?.algorithm ?: "EC"
        return factory.keyManagers.map { manager ->
            when (manager) {
                is X509ExtendedKeyManager -> object : X509ExtendedKeyManager() {
                    override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                        manager.getClientAliases(keyType, issuers)

                    override fun chooseClientAlias(
                        keyType: Array<out String>?,
                        issuers: Array<out Principal>?,
                        socket: Socket?
                    ): String? = selectAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseClientAlias(keyType, issuers, socket)

                    override fun chooseEngineClientAlias(
                        keyType: Array<out String>?,
                        issuers: Array<out Principal>?,
                        engine: SSLEngine?
                    ): String? = selectAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseEngineClientAlias(keyType, issuers, engine)

                    override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                        manager.getServerAliases(keyType, issuers)

                    override fun chooseServerAlias(
                        keyType: String?,
                        issuers: Array<out Principal>?,
                        socket: Socket?
                    ): String? = selectSingleAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseServerAlias(keyType, issuers, socket)

                    override fun chooseEngineServerAlias(
                        keyType: String?,
                        issuers: Array<out Principal>?,
                        engine: SSLEngine?
                    ): String? = selectSingleAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseEngineServerAlias(keyType, issuers, engine)

                    override fun getCertificateChain(alias: String?): Array<X509Certificate>? =
                        manager.getCertificateChain(alias)

                    override fun getPrivateKey(alias: String?): PrivateKey? =
                        manager.getPrivateKey(alias)
                }
                is X509KeyManager -> object : X509KeyManager {
                    override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                        manager.getClientAliases(keyType, issuers)

                    override fun chooseClientAlias(
                        keyType: Array<out String>?,
                        issuers: Array<out Principal>?,
                        socket: Socket?
                    ): String? = selectAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseClientAlias(keyType, issuers, socket)

                    override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                        manager.getServerAliases(keyType, issuers)

                    override fun chooseServerAlias(
                        keyType: String?,
                        issuers: Array<out Principal>?,
                        socket: Socket?
                    ): String? = selectSingleAlias(keyStore, keyAlgorithm, keyType)
                        ?: manager.chooseServerAlias(keyType, issuers, socket)

                    override fun getCertificateChain(alias: String?): Array<X509Certificate>? =
                        manager.getCertificateChain(alias)

                    override fun getPrivateKey(alias: String?): PrivateKey? =
                        manager.getPrivateKey(alias)
                }
                else -> manager
            }
        }.toTypedArray()
    }

    /**
     * A client socket factory that accepts exactly one certificate pin. Anything else — including a
     * valid public certificate — is refused, because the pin is the whole trust decision.
     */
    fun clientFactory(context: Context, expectedPin: String): SSLSocketFactory {
        val normalizedPin = expectedPin.trim().lowercase()
        require(FileTransferProtocol.isSha256Hex(normalizedPin)) {
            Localization.t("A 64-character SHA-256 certificate pin is required.")
        }
        val identity = FileTransferIdentity.load(context)
        require(identity.certificatePin.length == 64) { Localization.t("The phone has no usable identity certificate.") }
        val keyManagers = identityKeyManager(identity)
        val trust = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException(Localization.t("A phone is never a client here."))
            }

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException(Localization.t("The other device sent no certificate."))
                val pin = FileTransferProtocol.sha256Hex(leaf.encoded)
                if (!pin.equals(normalizedPin, ignoreCase = true)) {
                    throw CertificateException(Localization.t("The other device is not the one that was paired."))
                }
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val contextTls = SSLContext.getInstance("TLS")
        contextTls.init(keyManagers, arrayOf<TrustManager>(trust), null)
        return contextTls.socketFactory
    }

    /**
     * A server socket factory presenting the phone's keystore certificate. Any well-formed client
     * certificate passes the TLS handshake so an unpaired peer can initiate `pair_request`, while
     * [FileTransferListener] enforces trust right after reading `HELLO`.
     */
    fun serverFactory(context: Context): SSLServerSocketFactory {
        val identity = FileTransferIdentity.load(context)
        require(identity.certificatePin.length == 64) { Localization.t("The phone has no usable identity certificate.") }
        val keyManagers = identityKeyManager(identity)
        val trust = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException(Localization.t("The connecting device sent no certificate."))
                val pin = FileTransferProtocol.sha256Hex(leaf.encoded)
                if (pin.length != 64) {
                    throw CertificateException("The connecting device sent an unusable certificate.")
                }
            }

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException("An inbound listener does not act as a TLS client.")
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val contextTls = SSLContext.getInstance("TLS")
        contextTls.init(keyManagers, arrayOf<TrustManager>(trust), null)
        return contextTls.serverSocketFactory
    }

    fun configureProtocols(socket: SSLSocket) {
        val allowed = socket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            socket.enabledProtocols = allowed.toTypedArray()
        }
    }

    fun configureProtocols(serverSocket: SSLServerSocket) {
        val allowed = serverSocket.supportedProtocols.filter { it == "TLSv1.3" || it == "TLSv1.2" }
        if (allowed.isNotEmpty()) {
            serverSocket.enabledProtocols = allowed.toTypedArray()
        }
    }

    /** The pin of this phone's own certificate, which it tells the other device while pairing. */
    fun ownPin(context: Context): String = FileTransferIdentity.load(context).certificatePin

    fun sha256(bytes: ByteArray): String = FileTransferProtocol.sha256Hex(bytes)

    private fun identityKeyManager(identity: FileTransferIdentity): Array<KeyManager> {
        val certificateChain = arrayOf(identity.certificate)
        val privateKey = identity.privateKey
        val keyAlgorithm = identity.certificate.publicKey?.algorithm ?: "EC"
        return arrayOf(
            object : X509ExtendedKeyManager() {
                override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                    if (keyType == null || matchesKeyAlgorithm(keyType, keyAlgorithm)) arrayOf(KEY_ALIAS) else null

                override fun chooseClientAlias(
                    keyTypes: Array<out String>?,
                    issuers: Array<out Principal>?,
                    socket: Socket?
                ): String? =
                    if (keyTypes == null || keyTypes.isEmpty() || keyTypes.any { matchesKeyAlgorithm(it, keyAlgorithm) }) {
                        KEY_ALIAS
                    } else {
                        null
                    }

                override fun chooseEngineClientAlias(
                    keyTypes: Array<out String>?,
                    issuers: Array<out Principal>?,
                    engine: SSLEngine?
                ): String? =
                    if (keyTypes == null || keyTypes.isEmpty() || keyTypes.any { matchesKeyAlgorithm(it, keyAlgorithm) }) {
                        KEY_ALIAS
                    } else {
                        null
                    }

                override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
                    if (keyType == null || matchesKeyAlgorithm(keyType, keyAlgorithm)) arrayOf(KEY_ALIAS) else null

                override fun chooseServerAlias(
                    keyType: String?,
                    issuers: Array<out Principal>?,
                    socket: Socket?
                ): String? =
                    if (keyType == null || matchesKeyAlgorithm(keyType, keyAlgorithm)) KEY_ALIAS else null

                override fun chooseEngineServerAlias(
                    keyType: String?,
                    issuers: Array<out Principal>?,
                    engine: SSLEngine?
                ): String? =
                    if (keyType == null || matchesKeyAlgorithm(keyType, keyAlgorithm)) KEY_ALIAS else null

                override fun getCertificateChain(alias: String?): Array<X509Certificate>? =
                    if (alias == KEY_ALIAS) certificateChain else null

                override fun getPrivateKey(alias: String?): PrivateKey? =
                    if (alias == KEY_ALIAS) privateKey else null
            }
        )
    }

    private fun selectAlias(
        keyStore: KeyStore,
        keyAlgorithm: String,
        keyTypes: Array<out String>?
    ): String? {
        if (!keyStore.containsAlias(KEY_ALIAS)) return null
        if (keyTypes == null || keyTypes.isEmpty()) return KEY_ALIAS
        return if (keyTypes.any { matchesKeyAlgorithm(it, keyAlgorithm) }) KEY_ALIAS else null
    }

    private fun selectSingleAlias(
        keyStore: KeyStore,
        keyAlgorithm: String,
        keyType: String?
    ): String? {
        if (!keyStore.containsAlias(KEY_ALIAS)) return null
        if (keyType == null || matchesKeyAlgorithm(keyType, keyAlgorithm)) return KEY_ALIAS
        return null
    }

    private fun matchesKeyAlgorithm(keyType: String, keyAlgorithm: String): Boolean =
        keyType.equals(keyAlgorithm, ignoreCase = true) ||
            keyType.startsWith("${keyAlgorithm}_", ignoreCase = true) ||
            keyType.equals("ECDSA", ignoreCase = true) ||
            keyType.equals("GENERIC", ignoreCase = true)
}
