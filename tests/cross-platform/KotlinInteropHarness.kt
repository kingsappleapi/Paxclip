package me.onj.clipman.filetransfer

import java.io.BufferedReader
import java.io.File
import java.io.InputStreamReader
import java.io.OutputStreamWriter
import java.io.PrintWriter
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Base64
import javax.net.ssl.KeyManagerFactory
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocketFactory
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.TrustManager
import javax.net.ssl.X509TrustManager

/**
 * Interactive cross-process harness for running real production Android Kotlin
 * file-transfer classes over mutual TLS against Windows C# (Schannel).
 */
object KotlinInteropHarness {
    @Volatile
    private var approvePairing = true
    private var lastReceivedText = ""
    private var textReceivedCount = 0

    @JvmStatic
    fun main(args: Array<String>) {
        val reader = BufferedReader(InputStreamReader(System.`in`, Charsets.UTF_8))
        val writer = PrintWriter(OutputStreamWriter(System.out, Charsets.UTF_8), true)

        var trust: FileTransferTrustStore? = null
        var inbox: FileTransferInboxStore? = null
        var cache: FileTransferCache? = null
        var outbox: FileTransferOutboxStore? = null
        var listener: FileTransferListener? = null
        var keyStore: KeyStore? = null
        var localIdentity: FileTransferLocalIdentity? = null
        val password = "interop-test-password".toCharArray()

        while (true) {
            val line = reader.readLine() ?: break
            if (line.isBlank()) continue
            val cleanLine = line.trimStart('\uFEFF')
            val parts = cleanLine.split(' ')
            val cmd = parts[0].uppercase()
            try {
                when (cmd) {
                    "QUIT" -> {
                        listener?.close()
                        writer.println("OK")
                        return
                    }
                    "START" -> {
                        // START <workDirB64> <nameB64> <allow|deny>
                        val dir = File(unb64(parts[1]))
                        val name = unb64(parts[2])
                        approvePairing = parts[3].equals("allow", ignoreCase = true)
                        dir.mkdirs()

                        val p12 = File(dir, "identity.p12")
                        generateIdentityP12(p12, name, password)
                        val ks = KeyStore.getInstance("PKCS12").apply {
                            p12.inputStream().use { load(it, password) }
                        }
                        keyStore = ks
                        val cert = ks.getCertificate("paxclip") as X509Certificate
                        val pin = FileTransferProtocol.sha256Hex(cert.encoded)
                        val did = FileTransferProtocol.deviceIdFor(pin)
                        val id = FileTransferLocalIdentity(did, name, pin)
                        localIdentity = id

                        val ts = FileTransferTrustStore(File(dir, "paired-devices.json"))
                        val ib = FileTransferInboxStore(File(dir, "inbox.json"))
                        val cc = FileTransferCache(File(dir, "cache"))
                        val ob = FileTransferOutboxStore(File(dir, "outbox.json"), File(dir, "outbox"))
                        trust = ts
                        inbox = ib
                        cache = cc
                        outbox = ob

                        val srv = FileTransferListener(
                            serverSocketFactory = serverFactory(ks, password),
                            identity = id,
                            trustStore = ts,
                            inboxStore = ib,
                            cache = cc,
                            outboxStore = ob,
                            approvePairing = { _ -> approvePairing },
                            onTextReceived = { _, _, text ->
                                lastReceivedText = text
                                textReceivedCount++
                            },
                            onError = { msg, err ->
                                System.err.println("[KT] $msg: ${err.javaClass.simpleName}: ${err.message}")
                            },
                            onClipServed = { served ->
                                if (served.succeeded && served.clipId.isNotEmpty()) {
                                    ob.markState(
                                        served.clipId,
                                        FileTransferOutboxStore.STATE_SERVED,
                                        servedDeviceName = served.peerName
                                    )
                                }
                            }
                        )
                        srv.start()
                        listener = srv
                        writer.println("READY port=${srv.port} pin=$pin deviceId=$did")
                    }
                    "SET_APPROVE" -> {
                        approvePairing = parts[1].equals("allow", ignoreCase = true)
                        writer.println("OK approve=$approvePairing")
                    }
                    "DNS_ANNOUNCE" -> {
                        // DNS_ANNOUNCE <port> <deviceId> <nameB64> <pin> <ipv4>
                        val pkt = FileTransferDns.encodeAnnouncement(
                            port = parts[1].toInt(),
                            deviceId = parts[2],
                            deviceName = unb64(parts[3]),
                            certificatePin = parts[4],
                            ipv4Address = parts[5]
                        )
                        writer.println("OK packet=${Base64.getEncoder().encodeToString(pkt)}")
                    }
                    "DNS_DECODE" -> {
                        // DNS_DECODE <packetB64> <senderIp>
                        val pkt = Base64.getDecoder().decode(parts[1])
                        val decoded = FileTransferDns.decodeAnnouncement(pkt, pkt.size, parts[2])
                        if (decoded == null) {
                            writer.println("OK found=false")
                        } else {
                            writer.println(
                                "OK found=true deviceId=${decoded.deviceId} name=${b64(decoded.name)} " +
                                    "address=${decoded.address} port=${decoded.port} pin=${decoded.certificatePin} v3=${decoded.v3}"
                            )
                        }
                    }
                    "DNS_ENCODE_QUERY" -> {
                        val pkt = FileTransferDns.encodeQuery(parts[1].toInt())
                        writer.println("OK packet=${Base64.getEncoder().encodeToString(pkt)}")
                    }
                    "DNS_IS_QUERY" -> {
                        val pkt = Base64.getDecoder().decode(parts[1])
                        val qid = FileTransferDns.isServiceQuery(pkt, pkt.size)
                        writer.println("OK queryId=${qid ?: -1}")
                    }
                    "PAIR_REQUEST" -> {
                        // PAIR_REQUEST <host> <port> <expectedDeviceId> <expectedPin>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val expectedId = if (parts.size > 3 && parts[3] != "-") parts[3] else ""
                        val expectedPin = if (parts.size > 4 && parts[4] != "-") parts[4] else ""
                        val ks = keyStore!!
                        val ts = trust!!
                        val id = localIdentity!!
                        val sf = clientFactory(ks, password, expectedPin)
                        val outcome = FileTransferPairingClient.requestPairing(
                            socketFactory = sf,
                            host = host,
                            port = port,
                            expectedPin = expectedPin,
                            expectedDeviceId = expectedId,
                            identity = id,
                            listenPort = listener!!.port,
                            trustStore = ts
                        )
                        writer.println(
                            "OK succeeded=${outcome.succeeded} alreadyPaired=${outcome.alreadyPaired} " +
                                "reason=${outcome.reason} message=${b64(outcome.message)} trustCount=${ts.devices().size}"
                        )
                    }
                    "PULL_CLIP" -> {
                        // PULL_CLIP <host> <port> <serverPin> <clipId>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val serverPin = parts[3]
                        val clipId = parts[4]
                        val ib = inbox!!
                        val cc = cache!!
                        val id = localIdentity!!
                        val record = ib.find(clipId) ?: throw IllegalStateException("Clip $clipId not in inbox")
                        val meta = record.meta() ?: throw IllegalStateException("Clip $clipId meta unreadable")
                        val puller = FileTransferPuller(cc)
                        val res = puller.pull(
                            socketFactory = clientFactory(keyStore!!, password, serverPin),
                            host = host,
                            port = port,
                            deviceId = id.deviceId,
                            deviceName = id.deviceName,
                            meta = meta
                        )
                        if (res.succeeded) {
                            ib.markState(clipId, FileTransferInboxStore.STATE_CACHED, cachedPaths = res.cachedPaths)
                        } else {
                            ib.markState(clipId, FileTransferInboxStore.STATE_FAILED, res.message)
                        }
                        writer.println(
                            "OK succeeded=${res.succeeded} reason=${res.reason} message=${b64(res.message)} " +
                                "paths=${b64(res.cachedPaths.joinToString("|"))}"
                        )
                    }
                    "SEND_TEXT" -> {
                        // SEND_TEXT <host> <port> <serverPin> <serverDeviceId> <textB64>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val serverPin = parts[3]
                        val serverDid = parts[4]
                        val text = unb64(parts[5])
                        val res = FileTransferPushSender.sendText(
                            socketFactory = clientFactory(keyStore!!, password, serverPin),
                            host = host,
                            port = port,
                            expectedDeviceId = serverDid,
                            identity = localIdentity!!,
                            listenPort = listener!!.port,
                            text = text
                        )
                        writer.println("OK succeeded=${res.succeeded} reason=${res.reason} message=${b64(res.message)}")
                    }
                    "SEND_FILE" -> {
                        // SEND_FILE <host> <port> <serverPin> <serverDeviceId> <filePathB64>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val serverPin = parts[3]
                        val serverDid = parts[4]
                        val file = File(unb64(parts[5]))
                        val sha = FileTransferCache.digestOf(file)
                        val res = FileTransferPushSender.sendFile(
                            socketFactory = clientFactory(keyStore!!, password, serverPin),
                            host = host,
                            port = port,
                            expectedDeviceId = serverDid,
                            identity = localIdentity!!,
                            listenPort = listener!!.port,
                            fileName = file.name,
                            fileSize = file.length(),
                            sha256Hex = sha,
                            openStream = { file.inputStream() }
                        )
                        writer.println("OK succeeded=${res.succeeded} reason=${res.reason} message=${b64(res.message)}")
                    }
                    "SEND_FILES" -> {
                        // SEND_FILES <host> <port> <serverPin> <serverDeviceId> <pathsB64 joined by |>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val serverPin = parts[3]
                        val serverDid = parts[4]
                        val paths = unb64(parts[5]).split('|').map { File(it) }
                        val res = FileTransferPushSender.sendFiles(
                            socketFactory = clientFactory(keyStore!!, password, serverPin),
                            host = host,
                            port = port,
                            expectedDeviceId = serverDid,
                            identity = localIdentity!!,
                            listenPort = listener!!.port,
                            files = paths.map { file ->
                                FileTransferPushSender.SendEntry(
                                    name = file.name,
                                    size = file.length(),
                                    sha256Hex = FileTransferCache.digestOf(file),
                                    openStream = { file.inputStream() }
                                )
                            }
                        )
                        writer.println("OK succeeded=${res.succeeded} reason=${res.reason} message=${b64(res.message)}")
                    }
                    "ANNOUNCE_CLIP" -> {
                        // ANNOUNCE_CLIP <host> <port> <peerPin> <peerDid> <pathsB64 joined by |>
                        val host = parts[1]
                        val port = parts[2].toInt()
                        val peerPin = parts[3]
                        val peerDid = parts[4]
                        val paths = unb64(parts[5]).split('|').map { File(it) }
                        val id = localIdentity!!
                        val clipId = FileTransferClipAnnouncer.newClipId()
                        val built = FileTransferClipAnnouncer.buildMeta(
                            clipId = clipId,
                            deviceId = id.deviceId,
                            sources = paths.map { file -> FileTransferClipAnnouncer.Source(file.name, file) }
                        )
                        val meta = built.meta
                            ?: throw IllegalStateException("Clip could not be announced: ${built.error}")
                        outbox!!.upsert(
                            FileTransferOutboxStore.Record(
                                clipId = clipId,
                                deviceName = id.deviceName,
                                state = FileTransferOutboxStore.STATE_WAITING_DOWNLOAD,
                                metaJson = meta.toJson(),
                                sourcePaths = paths.map { it.absolutePath }.toMutableList()
                            )
                        )
                        val res = FileTransferClipAnnouncer.announce(
                            socketFactory = clientFactory(keyStore!!, password, peerPin),
                            host = host,
                            port = port,
                            expectedDeviceId = peerDid,
                            deviceId = id.deviceId,
                            deviceName = id.deviceName,
                            listenPort = listener!!.port,
                            meta = meta
                        )
                        writer.println(
                            "OK succeeded=${res.succeeded} alreadyCached=${res.alreadyCached} " +
                                "reason=${res.reason} message=${b64(res.message)} clipId=$clipId"
                        )
                    }
                    "OUTBOX_INFO" -> {
                        // OUTBOX_INFO [clipId]
                        val ob = outbox!!
                        val clipId = if (parts.size > 1) parts[1] else ""
                        val record = if (clipId.isEmpty()) ob.all().firstOrNull() else ob.find(clipId)
                        if (record == null) {
                            writer.println("OK count=${ob.all().size} state=none")
                        } else {
                            val meta = record.meta()
                            writer.println(
                                "OK count=${ob.all().size} clipId=${record.clipId} state=${record.state} " +
                                    "servedName=${b64(record.servedDeviceName)} error=${b64(record.errorMessage)} " +
                                    "files=${meta?.files?.size ?: 0} bytes=${meta?.totalBytes ?: 0L} " +
                                    "names=${b64(meta?.files?.joinToString("|") { it.relativeName } ?: "")}"
                            )
                        }
                    }
                    "INBOX_INFO" -> {
                        val ib = inbox!!
                        val cc = cache!!
                        val all = ib.all()
                        if (all.isEmpty()) {
                            writer.println(
                                "OK count=0 cacheBytes=${cc.totalBytes()} textEvents=$textReceivedCount " +
                                    "lastText=${b64(lastReceivedText)}"
                            )
                        } else {
                            val r = all[0]
                            writer.println(
                                "OK count=${all.size} state=${r.state} isText=${r.isText} " +
                                    "text=${b64(r.textContent)} paths=${b64(r.cachedPaths.joinToString("|"))} " +
                                    "cacheBytes=${cc.totalBytes()} textEvents=$textReceivedCount " +
                                    "lastText=${b64(lastReceivedText)}"
                            )
                        }
                    }
                    "TRUST_INFO" -> {
                        val list = trust!!.devices()
                        if (list.isEmpty()) {
                            writer.println("OK count=0")
                        } else {
                            val d = list[0]
                            writer.println(
                                "OK count=${list.size} deviceId=${d.deviceId} name=${b64(d.name)} " +
                                    "pin=${d.certificatePin} address=${d.address} port=${d.port}"
                            )
                        }
                    }
                    else -> writer.println("ERR message=${b64("Unknown command: $cmd")}")
                }
            } catch (ex: Throwable) {
                writer.println("ERR message=${b64(ex.stackTraceToString())}")
            }
        }
        listener?.close()
    }

    private fun generateIdentityP12(target: File, cn: String, password: CharArray) {
        if (target.exists()) target.delete()
        val javaHome = System.getProperty("java.home")
        val exe = if (File(javaHome, "bin/keytool.exe").isFile) "bin/keytool.exe" else "bin/keytool"
        val keytool = File(javaHome, exe).absolutePath
        val pass = String(password)
        val cmd = listOf(
            keytool, "-genkeypair",
            "-alias", "paxclip",
            "-keyalg", "EC",
            "-groupname", "secp256r1",
            "-sigalg", "SHA256withECDSA",
            "-validity", "365",
            "-keystore", target.absolutePath,
            "-storetype", "PKCS12",
            "-storepass", pass,
            "-keypass", pass,
            "-dname", "CN=$cn"
        )
        val proc = ProcessBuilder(cmd).redirectErrorStream(true).start()
        val out = proc.inputStream.bufferedReader().readText()
        val exit = proc.waitFor()
        require(exit == 0) { "keytool failed ($exit): $out" }
    }

    private fun serverFactory(keyStore: KeyStore, password: CharArray): SSLServerSocketFactory {
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, password)
        }
        val trustAllValidLeaf = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException("No client certificate presented.")
                if (FileTransferProtocol.sha256Hex(leaf.encoded).length != 64) {
                    throw CertificateException("Invalid client certificate.")
                }
            }

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException("Server does not act as client.")
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val ctx = SSLContext.getInstance("TLS")
        ctx.init(kmf.keyManagers, arrayOf<TrustManager>(trustAllValidLeaf), null)
        return ctx.serverSocketFactory
    }

    private fun clientFactory(keyStore: KeyStore, password: CharArray, expectedPin: String): SSLSocketFactory {
        val kmf = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm()).apply {
            init(keyStore, password)
        }
        val trustPinned = object : X509TrustManager {
            override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                throw CertificateException("Client does not verify client.")
            }

            override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
                val leaf = chain?.firstOrNull()
                    ?: throw CertificateException("No server certificate presented.")
                val pin = FileTransferProtocol.sha256Hex(leaf.encoded)
                if (expectedPin.isNotEmpty() && !pin.equals(expectedPin, ignoreCase = true)) {
                    throw CertificateException("Server pin mismatch: expected $expectedPin got $pin")
                }
            }

            override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
        }
        val ctx = SSLContext.getInstance("TLS")
        ctx.init(kmf.keyManagers, arrayOf<TrustManager>(trustPinned), null)
        return ctx.socketFactory
    }

    private fun b64(s: String): String = Base64.getEncoder().encodeToString(s.toByteArray(Charsets.UTF_8))
    private fun unb64(s: String): String = String(Base64.getDecoder().decode(s), Charsets.UTF_8)
}
