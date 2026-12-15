package me.onj.clipman.filetransfer

/**
 * Builds and opens the end-to-end relay envelope on Android. The server only ever stores what this
 * object produces: a content key wrapped once per trusted device plus the sealed clip metadata, so a
 * relay learns neither a file name nor a byte of content (ADR-0002, ADR-0005).
 */
object FileTransferRelayEnvelope {
    const val TTL_HOURS_DEFAULT = 24
    const val TTL_HOURS_MAXIMUM = 168

    /** One trusted device the envelope is wrapped for. */
    data class Target(val deviceId: String, val name: String, val publicKeyB64: String, val receiveAllowed: Boolean = true)

    /** The sealed envelope plus the bookkeeping the sender needs right afterwards. */
    class Build(
        val json: String,
        val encryptedMeta: String,
        val contentKey: ByteArray,
        val metaIv: ByteArray,
        val targets: List<Target>,
        val skippedDeviceNames: List<String>
    )

    /** Packs the metadata blob as iv || ciphertext || tag, the only spelling the relay accepts. */
    fun packMeta(iv: ByteArray, ciphertext: ByteArray, tag: ByteArray): String =
        androidFreeBase64(iv + ciphertext + tag)

    class MetaParts(val iv: ByteArray, val ciphertext: ByteArray, val tag: ByteArray)

    fun unpackMeta(value: String): MetaParts? {
        val all = base64ToBytes(value) ?: return null
        if (all.size <= FileTransferCrypto.IV_BYTES + FileTransferCrypto.TAG_BYTES) return null
        val ciphertextLength = all.size - FileTransferCrypto.IV_BYTES - FileTransferCrypto.TAG_BYTES
        if (ciphertextLength % 16 != 0) return null
        return MetaParts(
            iv = all.copyOfRange(0, FileTransferCrypto.IV_BYTES),
            ciphertext = all.copyOfRange(FileTransferCrypto.IV_BYTES, FileTransferCrypto.IV_BYTES + ciphertextLength),
            tag = all.copyOfRange(FileTransferCrypto.IV_BYTES + ciphertextLength, all.size)
        )
    }

    /**
     * Seals an announcement for every target device. Each recipient gets the same per-transfer content
     * key, wrapped with a key only it can derive from its own P-256 private key.
     */
    fun build(
        meta: FileTransferClipMeta,
        contentKey: ByteArray,
        targets: List<Target>,
        senderDeviceId: String,
        ttlHours: Int
    ): Build {
        require(contentKey.size == FileTransferCrypto.KEY_BYTES) { "A relay content key must be 32 bytes." }
        val addressed = targets.filter { it.receiveAllowed && it.publicKeyB64.isNotEmpty() }
        require(addressed.isNotEmpty()) {
            "No paired device accepts relayed files, so there is nobody to wrap the key for."
        }

        val metaIv = FileTransferCrypto.randomIv()
        val (metaCiphertext, metaTag) = FileTransferCrypto.metaEncrypt(
            contentKey, metaIv, meta.toJson().toByteArray(Charsets.UTF_8)
        )
        val encryptedMeta = packMeta(metaIv, metaCiphertext, metaTag)

        val recipients = ArrayList<Map<String, Any?>>()
        val wrappedTargets = ArrayList<Target>()
        val skipped = ArrayList<String>()
        for (target in addressed) {
            val peer = FileTransferEcKey.fromPublicBase64(target.publicKeyB64)
            if (peer == null || !peer.hasPoint) {
                skipped.add(target.name)
                continue
            }
            val ephemeral = FileTransferEcKey.create()
            val sharedSecret = FileTransferCrypto.agree(ephemeral, peer)
            val wrapped = FileTransferCrypto.wrapCek(sharedSecret, contentKey)
            recipients.add(
                linkedMapOf(
                    "device_id" to target.deviceId,
                    "wrapped_cek_b64" to androidFreeBase64(wrapped),
                    "ephemeral_pub_b64" to ephemeral.publicKeyBase64()
                )
            )
            wrappedTargets.add(target)
        }
        require(recipients.isNotEmpty()) {
            "None of the selected devices has a usable relay public key; pair them again."
        }

        val ttl = ttlHours.coerceIn(1, TTL_HOURS_MAXIMUM)
        val envelope = linkedMapOf<String, Any?>(
            "transfer_id" to meta.clipId,
            "clip_id" to meta.clipId,
            "sender_device_id" to senderDeviceId,
            "target_device_ids" to wrappedTargets.map { it.deviceId },
            "recipients" to recipients,
            "encrypted_meta_b64" to encryptedMeta,
            "mode" to meta.transferMode,
            "total_bytes" to meta.totalBytes,
            "ttl_hours" to ttl
        )
        return Build(FileTransferJson.write(envelope), encryptedMeta, contentKey, metaIv, wrappedTargets, skipped)
    }

    /** What opening an envelope produced; a failure carries the reason the UI shows. */
    class Opened(val meta: FileTransferClipMeta, val contentKey: ByteArray)
    class Refusal(val reason: String, val message: String)

    sealed class OpenResult {
        class Success(val opened: Opened) : OpenResult()
        class Failure(val refusal: Refusal) : OpenResult()
    }

    /**
     * Opens an envelope with this device's own relay key. A device that is not a recipient finds no
     * wrapped key, which is how revocation takes effect immediately.
     */
    fun open(envelopeJson: String, ownKey: FileTransferEcKey?, ownDeviceId: String): OpenResult {
        if (ownKey == null || !ownKey.hasPrivate) {
            return OpenResult.Failure(
                Refusal("identity_missing", "This device has no private key to open the envelope.")
            )
        }
        val envelope = try {
            FileTransferJson.parseObject(envelopeJson)
        } catch (error: FileTransferJson.Invalid) {
            return OpenResult.Failure(Refusal("envelope_invalid", "The relayed envelope could not be read."))
        }

        var wrapped: String? = null
        var ephemeralPoint: String? = null
        for (item in FileTransferJson.getArray(envelope, "recipients")) {
            @Suppress("UNCHECKED_CAST")
            val recipient = item as? Map<String, Any?> ?: continue
            if (FileTransferJson.getString(recipient, "device_id") != ownDeviceId) continue
            wrapped = FileTransferJson.getString(recipient, "wrapped_cek_b64")
            ephemeralPoint = FileTransferJson.getString(recipient, "ephemeral_pub_b64")
            break
        }
        if (wrapped.isNullOrEmpty() || ephemeralPoint.isNullOrEmpty()) {
            return OpenResult.Failure(
                Refusal("not_a_recipient", "This envelope was not addressed to this device.")
            )
        }

        val wrappedBytes = base64ToBytes(wrapped)
            ?: return OpenResult.Failure(Refusal("envelope_invalid", "The wrapped content key is not valid base64."))
        val ephemeral = FileTransferEcKey.fromPublicBase64(ephemeralPoint)
            ?: return OpenResult.Failure(
                Refusal("envelope_invalid", "The sender's ephemeral key is not a P-256 point.")
            )
        val parts = unpackMeta(FileTransferJson.getString(envelope, "encrypted_meta_b64"))
            ?: return OpenResult.Failure(Refusal("envelope_invalid", "The sealed metadata is not a valid blob."))

        val sharedSecret = FileTransferCrypto.agree(ownKey, ephemeral)
        val cek = try {
            FileTransferCrypto.unwrapCek(sharedSecret, wrappedBytes)
        } catch (error: Exception) {
            return OpenResult.Failure(Refusal("envelope_rejected", "The wrapped content key could not be opened."))
        }
        val plaintext = FileTransferCrypto.metaDecrypt(cek, parts.iv, parts.ciphertext, parts.tag)
            ?: return OpenResult.Failure(
                Refusal("envelope_rejected", "The sealed metadata failed its authentication check.")
            )

        val meta = try {
            FileTransferMetaParsing.ofJson(String(plaintext, Charsets.UTF_8))
        } catch (error: FileTransferJson.Invalid) {
            if (error.message == "meta_digest_mismatch") {
                return OpenResult.Failure(
                    Refusal("meta_digest_mismatch", "The sealed file table does not match its digest.")
                )
            }
            return OpenResult.Failure(Refusal("meta_invalid", "The sealed metadata is not a valid clip."))
        }
        if (meta.clipId != FileTransferJson.getString(envelope, "transfer_id")) {
            return OpenResult.Failure(
                Refusal("transfer_mismatch", "The sealed metadata names a different transfer.")
            )
        }
        return OpenResult.Success(Opened(meta, cek))
    }

    fun sealChunk(contentKey: ByteArray, transferId: String, entryIndex: Int, chunkIndex: Int, plaintext: ByteArray): ByteArray {
        val aad = FileTransferCrypto.chunkAad(transferId, entryIndex, chunkIndex)
        return FileTransferCrypto.sealChunk(contentKey, FileTransferCrypto.randomIv(), aad, plaintext)
    }

    fun openChunk(contentKey: ByteArray, transferId: String, entryIndex: Int, chunkIndex: Int, sealed: ByteArray): ByteArray? {
        val aad = FileTransferCrypto.chunkAad(transferId, entryIndex, chunkIndex)
        return FileTransferCrypto.openChunk(contentKey, aad, sealed)
    }
}