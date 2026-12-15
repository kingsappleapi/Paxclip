package me.onj.clipman.filetransfer

import java.io.ByteArrayInputStream
import java.io.File
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.file.Files
import java.security.KeyStore
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.TimeUnit
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocketFactory
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * Real self-signed EC P-256 (`secp256r1` / `SHA256withECDSA`) TLS identities generated once per
 * test JVM with the JDK `keytool`, for loopback mTLS tests of the Android file-transfer stack.
 */
object TestTlsFixtures {
    private const val KEY_ALIAS = "paxclip-file-transfer-identity"
    private val STORE_PASSWORD = "paxclip-test-password".toCharArray()
    private const val SOCKET_TIMEOUT_MS = 10_000

    data class TlsIdentityFixture(
        val role: String,
        val name: String,
        val keyStore: KeyStore,
        val certificate: X509Certificate,
        val certificatePin: String,
        val deviceId: String,
        val relayKey: FileTransferEcKey
    ) {
        val relayPublicKeyB64: String = relayKey.publicKeyBase64()
        val localIdentity: FileTransferLocalIdentity = FileTransferLocalIdentity(
            deviceId = deviceId,
            deviceName = name,
            certificatePin = certificatePin,
            relayPublicKeyB64 = relayPublicKeyB64
        )
    }

    private val fixtureDir: File by lazy {
        val dir = Files.createTempDirectory("paxclip-ft-tls-fixtures-").toFile()
        Runtime.getRuntime().addShutdownHook(Thread {
            dir.deleteRecursively()
        })
        dir
    }

    val phone: TlsIdentityFixture by lazy { createIdentity("phone", "Pixel Phone") }
    val desktop: TlsIdentityFixture by lazy { createIdentity("desktop", "Work Desktop") }
    val stranger: TlsIdentityFixture by lazy { createIdentity("stranger", "Stranger PC") }

    fun serverSocketFactory(identity: TlsIdentityFixture): SSLServerSocketFactory {
        val keyManagers = FileTransferTls.aliasKeyManagers(identity.keyStore, STORE_PASSWORD)
        val trust = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException("The connecting device sent no certificate.")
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
        val context = SSLContext.getInstance("TLS")
        context.init(keyManagers, arrayOf<TrustManager>(trust), null)
        return context.serverSocketFactory
    }

    fun clientSocketFactory(
        identity: TlsIdentityFixture,
        expectedServerPin: String
    ): SSLSocketFactory {
        val normalizedPin = expectedServerPin.trim().lowercase()
        require(FileTransferProtocol.isSha256Hex(normalizedPin)) {
            "A 64-character SHA-256 certificate pin is required."
        }
        val keyManagers = FileTransferTls.aliasKeyManagers(identity.keyStore, STORE_PASSWORD)
        val trust = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException("A client socket does not accept inbound client certs.")
            }

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException("The server sent no certificate.")
                val pin = FileTransferProtocol.sha256Hex(leaf.encoded)
                if (!pin.equals(normalizedPin, ignoreCase = true)) {
                    throw CertificateException("The server pin $pin did not match expected $normalizedPin.")
                }
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val context = SSLContext.getInstance("TLS")
        context.init(keyManagers, arrayOf<TrustManager>(trust), null)
        return context.socketFactory
    }

    fun openTlsClient(
        host: String,
        port: Int,
        clientFixture: TlsIdentityFixture,
        serverPin: String
    ): SSLSocket {
        val raw = Socket()
        raw.connect(InetSocketAddress(host, port), SOCKET_TIMEOUT_MS)
        raw.soTimeout = SOCKET_TIMEOUT_MS
        val ssl = clientSocketFactory(clientFixture, serverPin)
            .createSocket(raw, host, port, true) as SSLSocket
        FileTransferTls.configureProtocols(ssl)
        ssl.soTimeout = SOCKET_TIMEOUT_MS
        ssl.startHandshake()
        return ssl
    }

    private fun createIdentity(role: String, commonName: String): TlsIdentityFixture {
        val keystoreFile = File(fixtureDir, "$role.p12")
        if (keystoreFile.exists()) keystoreFile.delete()

        val keytool = findKeytool()
        val passwordString = String(STORE_PASSWORD)
        val process = ProcessBuilder(
            keytool,
            "-genkeypair",
            "-alias", KEY_ALIAS,
            "-keyalg", "EC",
            "-groupname", "secp256r1",
            "-sigalg", "SHA256withECDSA",
            "-validity", "3650",
            "-keystore", keystoreFile.absolutePath,
            "-storetype", "PKCS12",
            "-storepass", passwordString,
            "-keypass", passwordString,
            "-dname", "CN=$commonName, O=PaxclipTest",
            "-noprompt"
        ).redirectErrorStream(true).start()

        val output = process.inputStream.bufferedReader().readText()
        val finished = process.waitFor(30, TimeUnit.SECONDS)
        if (!finished || process.exitValue() != 0) {
            error("keytool failed for $role (finished=$finished, exit=${if (finished) process.exitValue() else -1}): $output")
        }

        val keyStore = KeyStore.getInstance("PKCS12")
        ByteArrayInputStream(keystoreFile.readBytes()).use { stream ->
            keyStore.load(stream, STORE_PASSWORD)
        }
        val certificate = keyStore.getCertificate(KEY_ALIAS) as? X509Certificate
            ?: error("Generated keystore for $role has no X509Certificate at $KEY_ALIAS")
        val pin = FileTransferProtocol.sha256Hex(certificate.encoded)
        val deviceId = FileTransferProtocol.deviceIdFor(pin)
        return TlsIdentityFixture(
            role = role,
            name = commonName,
            keyStore = keyStore,
            certificate = certificate,
            certificatePin = pin,
            deviceId = deviceId,
            relayKey = FileTransferEcKey.create()
        )
    }

    private fun findKeytool(): String {
        val javaHome = System.getProperty("java.home")
            ?: error("System property java.home is not set.")
        val binDir = File(javaHome, "bin")
        val candidates = listOf(File(binDir, "keytool"), File(binDir, "keytool.exe"))
        return candidates.firstOrNull { it.isFile }?.absolutePath
            ?: error("Could not locate keytool in ${binDir.absolutePath}")
    }
}
