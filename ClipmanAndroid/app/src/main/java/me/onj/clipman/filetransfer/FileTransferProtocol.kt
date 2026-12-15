package me.onj.clipman.filetransfer

import java.security.MessageDigest

/**
 * The frozen file-transfer constants. Frame numbers, protocol names and reason codes are shared with
 * the Windows, macOS, Linux and Server implementations and may only change together with
 * docs/file-transfer/12-file-transfer-3-contract-freeze.md and the vectors in
 * tools/file-transfer-vectors/.
 */
object FileTransferProtocol {
    const val ProtocolIdV1 = "file-transfer/1"
    const val ProtocolIdV2 = "file-transfer/2"
    const val ProtocolIdV3 = "file-transfer/3"

    // ---- frames (v1 1-16, v2 21-25, v3 26-27; 5 is reused inside a v3 pull session) ----
    const val FrameHello = 1
    const val FrameHelloAck = 2
    const val FrameManifest = 3
    const val FrameManifestResult = 4
    const val FrameChunkRequest = 5
    const val FrameChunkData = 6
    const val FrameChunkResult = 7
    const val FrameEntryComplete = 8
    const val FrameTaskStateUpdate = 9
    const val FrameCancel = 10
    const val FrameError = 11
    const val FramePing = 12
    const val FramePong = 13
    const val FramePairProof = 14
    const val FramePairResult = 15
    const val FramePairAccepted = 16
    const val FrameManifestEnd = 25
    const val FrameClipMeta = 26
    const val FrameClipMetaAck = 27

    const val DefaultChunkSize = 4 * 1024 * 1024
    const val MinimumChunkSize = 64 * 1024
    const val MaximumChunkSize = 4 * 1024 * 1024
    const val MaximumControlBytes = 1024 * 1024
    const val MaximumFrameBytes = MaximumChunkSize + 64 * 1024
    const val ChunkHeaderBytes = 44
    const val PullRequestMaximumChunks = 64
    const val DefaultTimeoutMillis = 30_000
    const val PairDecisionSeconds = 45
    const val PairDecisionTimeoutMillis = 65_000

    const val ModeTransfer = "transfer"
    const val ModePair = "pair"
    const val ModePairRequest = "pair_request"
    const val ModePull = "pull"
    const val ModeClipMeta = "clip_meta"

    const val PairClientRole = "c2s"
    const val PairServerRole = "s2c"
    const val PairingDomain = "clipman-pair/1"

    const val CapabilityMetadataFirst = "metadata-first"
    const val CapabilityOnDemandPull = "on-demand-pull"
    const val CapabilityMultiFileClip = "multi-file-clip"
    const val CapabilityRollingDigest = "rolling-digest"

    const val OperationCopy = "copy"

    const val LayoutFlat = "flat"
    const val LayoutSingleRoot = "single_root"

    const val PayloadFiles = "files"
    const val PayloadText = "text"

    const val EntryFile = "file"
    const val EntryDirectory = "directory"

    fun capabilitiesV3(): List<String> = listOf(
        CapabilityMetadataFirst,
        CapabilityOnDemandPull,
        CapabilityMultiFileClip,
        CapabilityRollingDigest
    )

    fun helloJson(
        mode: String,
        deviceId: String,
        deviceName: String,
        transferId: String,
        listenPort: Int = 0
    ): String {
        val map = linkedMapOf<String, Any?>(
            "protocol" to ProtocolIdV3,
            "mode" to mode,
            "device_id" to deviceId,
            "device_name" to deviceName,
            "transfer_id" to transferId,
            "caps" to capabilitiesV3()
        )
        if (listenPort > 0) map["listen_port"] = listenPort
        return FileTransferJson.write(map)
    }

    /** Lower-case hex, the only spelling of a digest this protocol accepts. */
    fun hex(bytes: ByteArray): String {
        val builder = StringBuilder(bytes.size * 2)
        for (byte in bytes) {
            val value = byte.toInt() and 0xFF
            builder.append(HEX[value ushr 4])
            builder.append(HEX[value and 0x0F])
        }
        return builder.toString()
    }

    fun sha256Hex(bytes: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    fun isSha256Hex(value: String?): Boolean {
        if (value == null || value.length != 64) return false
        for (character in value) {
            if (!((character in '0'..'9') || (character in 'a'..'f'))) return false
        }
        return true
    }

    fun isClipId(value: String?): Boolean {
        if (value == null || value.length != 32) return false
        for (character in value) {
            if (!((character in '0'..'9') || (character in 'a'..'f'))) return false
        }
        return true
    }

    fun deviceIdFor(certificatePin: String): String =
        if (certificatePin.length < 32) "" else "did:clipman:cert:" + certificatePin.lowercase().substring(0, 32)

    fun nowUnixMs(): Long = System.currentTimeMillis()

    private const val HEX = "0123456789abcdef"
}

/** Limits a receiving device applies before it stores anything. */
data class FileTransferLimits(
    val maximumEntries: Int = 20000,
    val maximumFileBytes: Long = 20L * 1024L * 1024L * 1024L,
    val maximumTransferBytes: Long = 50L * 1024L * 1024L * 1024L,
    val maximumFiles: Int = 10000,
    val maximumPathDepth: Int = 64,
    val maximumPathLength: Int = 4096,
    val maximumSegmentBytes: Int = 255
) {
    companion object {
        @JvmField
        val DEFAULT = FileTransferLimits()
    }
}