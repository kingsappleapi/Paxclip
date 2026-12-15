package me.onj.clipman.filetransfer

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

data class FileTransferFrame(val type: Int, val payload: ByteArray) {
    val text: String get() = String(payload, Charsets.UTF_8)
}

data class FileTransferChunkData(
    val entryIndex: Int,
    val chunkIndex: Int,
    val length: Int,
    val sha256: ByteArray,
    val data: ByteArray
)

/**
 * Length-prefixed binary framing: uint32 big-endian length (type byte included), 1-byte frame type,
 * then payload. Control frames carry UTF-8 JSON (<= 1 MiB); only CHUNK_DATA carries raw file bytes.
 */
object FileTransferFrames {
    fun read(input: InputStream): FileTransferFrame? {
        val header = readExactly(input, 4, allowCleanEnd = true) ?: return null
        val length = readInt32(header, 0)
        if (length < 1 || length > FileTransferProtocol.MaximumFrameBytes) {
            throw IOException("A transfer frame declared an invalid length: $length")
        }
        val type = readExactly(input, 1, allowCleanEnd = false)!![0].toInt() and 0xFF
        val payloadLength = length - 1
        if (type != FileTransferProtocol.FrameChunkData && payloadLength > FileTransferProtocol.MaximumControlBytes) {
            throw IOException("A control message exceeded the 1 MiB limit.")
        }
        val payload = readExactly(input, payloadLength, allowCleanEnd = false)!!
        return FileTransferFrame(type, payload)
    }

    fun writeJson(output: OutputStream, type: Int, json: String) {
        val payload = json.toByteArray(Charsets.UTF_8)
        if (payload.size > FileTransferProtocol.MaximumControlBytes) {
            throw IOException("A control message exceeded the 1 MiB limit.")
        }
        val frameLength = payload.size + 1
        if (frameLength > FileTransferProtocol.MaximumFrameBytes) {
            throw IOException("A transfer frame exceeded the maximum frame size.")
        }
        val header = ByteArray(5)
        writeInt32(header, 0, frameLength)
        header[4] = (type and 0xFF).toByte()
        output.write(header)
        if (payload.isNotEmpty()) output.write(payload)
        output.flush()
    }

    fun writeChunk(
        output: OutputStream,
        entryIndex: Int,
        chunkIndex: Int,
        sha256: ByteArray,
        data: ByteArray,
        length: Int = data.size
    ) {
        require(sha256.size == 32) { "A 32-byte chunk SHA-256 digest is required." }
        require(entryIndex >= 0) { "Entry index must be non-negative." }
        require(chunkIndex >= 0) { "Chunk index must be non-negative." }
        require(length in 0..data.size) { "Chunk length is out of bounds." }
        val frameLength = 1 + FileTransferProtocol.ChunkHeaderBytes + length
        if (frameLength > FileTransferProtocol.MaximumFrameBytes) {
            throw IOException("A chunk frame exceeded the maximum frame size.")
        }
        val header = ByteArray(5 + FileTransferProtocol.ChunkHeaderBytes)
        writeInt32(header, 0, frameLength)
        header[4] = (FileTransferProtocol.FrameChunkData and 0xFF).toByte()
        writeInt32(header, 5, entryIndex)
        writeInt32(header, 9, chunkIndex)
        writeInt32(header, 13, length)
        sha256.copyInto(header, 17)
        output.write(header)
        if (length > 0) output.write(data, 0, length)
        output.flush()
    }

    fun parseChunk(frame: FileTransferFrame): FileTransferChunkData? {
        if (frame.type != FileTransferProtocol.FrameChunkData) return null
        if (frame.payload.size < FileTransferProtocol.ChunkHeaderBytes) return null
        val entryIndex = readInt32(frame.payload, 0)
        val chunkIndex = readInt32(frame.payload, 4)
        val length = readInt32(frame.payload, 8)
        if (entryIndex < 0 || chunkIndex < 0) return null
        if (length < 0 || length > frame.payload.size - FileTransferProtocol.ChunkHeaderBytes) return null
        val sha256 = frame.payload.copyOfRange(12, FileTransferProtocol.ChunkHeaderBytes)
        val data = frame.payload.copyOfRange(
            FileTransferProtocol.ChunkHeaderBytes,
            FileTransferProtocol.ChunkHeaderBytes + length
        )
        return FileTransferChunkData(entryIndex, chunkIndex, length, sha256, data)
    }

    fun writeError(output: OutputStream, reason: String, message: String) {
        val payload = linkedMapOf<String, Any?>(
            "reason" to reason,
            "message" to message
        )
        writeJson(output, FileTransferProtocol.FrameError, FileTransferJson.write(payload))
    }

    fun writeTaskState(
        output: OutputStream,
        transferId: String,
        state: String,
        bytesReceived: Long = 0L,
        reason: String = "",
        message: String = ""
    ) {
        val payload = linkedMapOf<String, Any?>(
            "transfer_id" to transferId,
            "state" to state,
            "bytes_received" to bytesReceived
        )
        if (reason.isNotEmpty()) payload["reason"] = reason
        if (message.isNotEmpty()) payload["message"] = message
        writeJson(output, FileTransferProtocol.FrameTaskStateUpdate, FileTransferJson.write(payload))
    }

    private fun readExactly(input: InputStream, count: Int, allowCleanEnd: Boolean): ByteArray? {
        if (count == 0) return ByteArray(0)
        val buffer = ByteArray(count)
        var offset = 0
        while (offset < count) {
            val read = input.read(buffer, offset, count - offset)
            if (read <= 0) {
                if (allowCleanEnd && offset == 0) return null
                throw EOFException("The connection closed part way through a transfer frame.")
            }
            offset += read
        }
        return buffer
    }

    private fun writeInt32(target: ByteArray, offset: Int, value: Int) {
        target[offset] = ((value ushr 24) and 0xFF).toByte()
        target[offset + 1] = ((value ushr 16) and 0xFF).toByte()
        target[offset + 2] = ((value ushr 8) and 0xFF).toByte()
        target[offset + 3] = (value and 0xFF).toByte()
    }

    private fun readInt32(source: ByteArray, offset: Int): Int =
        ((source[offset].toInt() and 0xFF) shl 24) or
            ((source[offset + 1].toInt() and 0xFF) shl 16) or
            ((source[offset + 2].toInt() and 0xFF) shl 8) or
            (source[offset + 3].toInt() and 0xFF)
}
