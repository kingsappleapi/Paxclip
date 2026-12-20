using System;
using System.IO;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferFrame
    {
        public byte Type;
        public byte[] Payload;

        public string PayloadText
        {
            get { return Payload == null ? string.Empty : Encoding.UTF8.GetString(Payload); }
        }
    }

    /// <summary>
    /// Length-prefixed framing: uint32 big-endian length (type byte included), one type byte, then
    /// the payload. Control messages are UTF-8 JSON; only CHUNK_DATA carries bulk bytes.
    /// </summary>
    internal static class FileTransferFrames
    {
        public const byte Hello = 1;
        public const byte HelloAck = 2;
        public const byte Manifest = 3;
        public const byte ManifestResult = 4;
        public const byte ChunkRequest = 5;
        public const byte ChunkData = 6;
        public const byte ChunkResult = 7;
        public const byte EntryComplete = 8;
        public const byte TaskStateUpdate = 9;
        public const byte Cancel = 10;
        public const byte ErrorFrame = 11;
        public const byte Ping = 12;
        public const byte Pong = 13;
        public const byte PairProof = 14;
        public const byte PairResult = 15;
        /// <summary>The other person approved the request; the proof exchange may start now.</summary>
        public const byte PairAccepted = 16;

        // ---- file-transfer/2 ---------------------------------------------------------------
        // 16-20 belong to v1 pairing, so the direct-send frames start at 21 (ADR-013). Renumbering
        // them back into the v1 range would make one byte value mean two different things.

        /// <summary>Sending device offers a selection; nothing beyond the estimates is sent yet.</summary>
        public const byte Offer = 21;
        /// <summary>Receiving device answers an offer: accepted plus a stable reason.</summary>
        public const byte OfferResult = 22;
        /// <summary>One manifest window: at most 512 entries and 1 MiB of JSON.</summary>
        public const byte ManifestPart = 23;
        /// <summary>The chunks this side already has inside the window that was just declared.</summary>
        public const byte ManifestWindowAck = 24;
        /// <summary>Exact counters plus the manifest-digest/2 of the whole entry table.</summary>
        public const byte ManifestEnd = 25;

        // ---- file-transfer/3 ---------------------------------------------------------------
        // 26-27 are the metadata-first announcement. Frame 5 keeps its number but carries JSON
        // inside a v3 pull session (docs/file-transfer/12-file-transfer-3-contract-freeze.md).

        /// <summary>Names, sizes and optional digests of a clip; no local path is ever included.</summary>
        public const byte FileClipMeta = 26;
        /// <summary>The receiver's answer to FILE_CLIP_META: accepted (and whether it is cached) or a reason.</summary>
        public const byte FileClipMetaAck = 27;
        /// <summary>A receiver's verified receipt that every file of a Cut clip is stored (ADR-0009).</summary>
        public const byte FileClipCutConfirm = 28;

        public const int ChunkHeaderBytes = 44;

        public static void Write(Stream stream, byte type, byte[] payload)
        {
            if (stream == null) throw new ArgumentNullException("stream");
            payload = payload ?? new byte[0];
            var total = payload.Length + 1;
            if (total > FileTransferProtocol.MaximumFrameBytes)
            {
                throw new InvalidDataException("A transfer frame exceeded the maximum frame size.");
            }
            var header = new byte[4];
            WriteInt32(header, 0, total);
            stream.Write(header, 0, 4);
            stream.WriteByte(type);
            if (payload.Length > 0) stream.Write(payload, 0, payload.Length);
            stream.Flush();
        }

        public static void WriteJson(Stream stream, byte type, string json)
        {
            var payload = Encoding.UTF8.GetBytes(json ?? "{}");
            if (payload.Length > FileTransferProtocol.MaximumControlBytes)
            {
                throw new InvalidDataException("A control message exceeded the 1 MiB limit.");
            }
            Write(stream, type, payload);
        }

        /// <summary>Reads one frame; returns null at a clean end of stream.</summary>
        public static FileTransferFrame Read(Stream stream)
        {
            if (stream == null) throw new ArgumentNullException("stream");
            var header = ReadExactly(stream, 4, true);
            if (header == null) return null;
            var length = (header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3];
            if (length < 1 || length > FileTransferProtocol.MaximumFrameBytes)
            {
                throw new InvalidDataException("A transfer frame declared an invalid length.");
            }
            var type = ReadExactly(stream, 1, false)[0];
            var payloadLength = length - 1;
            if (type != ChunkData && payloadLength > FileTransferProtocol.MaximumControlBytes)
            {
                throw new InvalidDataException("A control message exceeded the 1 MiB limit.");
            }
            var payload = payloadLength == 0 ? new byte[0] : ReadExactly(stream, payloadLength, false);
            return new FileTransferFrame { Type = type, Payload = payload };
        }

        public static byte[] ReadExactly(Stream stream, int count, bool allowCleanEnd)
        {
            if (count == 0) return new byte[0];
            var buffer = new byte[count];
            var offset = 0;
            while (offset < count)
            {
                var read = stream.Read(buffer, offset, count - offset);
                if (read <= 0)
                {
                    if (allowCleanEnd && offset == 0) return null;
                    throw new EndOfStreamException("The connection closed part way through a transfer frame.");
                }
                offset += read;
            }
            return buffer;
        }

        public static void WriteChunk(Stream stream, int entryIndex, int chunkIndex, byte[] digest, byte[] data, int length)
        {
            if (digest == null || digest.Length != 32) throw new ArgumentException("A chunk digest is required.", "digest");
            var payload = new byte[ChunkHeaderBytes + length];
            WriteInt32(payload, 0, entryIndex);
            WriteInt32(payload, 4, chunkIndex);
            WriteInt32(payload, 8, length);
            Buffer.BlockCopy(digest, 0, payload, 12, 32);
            if (length > 0) Buffer.BlockCopy(data, 0, payload, ChunkHeaderBytes, length);
            Write(stream, ChunkData, payload);
        }

        public static bool TryReadChunk(FileTransferFrame frame, out int entryIndex, out int chunkIndex,
            out byte[] digest, out byte[] data, out int length)
        {
            entryIndex = 0;
            chunkIndex = 0;
            digest = null;
            data = null;
            length = 0;
            if (frame == null || frame.Type != ChunkData || frame.Payload.Length < ChunkHeaderBytes) return false;
            entryIndex = ReadInt32(frame.Payload, 0);
            chunkIndex = ReadInt32(frame.Payload, 4);
            length = ReadInt32(frame.Payload, 8);
            if (length < 0 || length > frame.Payload.Length - ChunkHeaderBytes) return false;
            if (entryIndex < 0 || chunkIndex < 0) return false;
            digest = new byte[32];
            Buffer.BlockCopy(frame.Payload, 12, digest, 0, 32);
            data = new byte[length];
            if (length > 0) Buffer.BlockCopy(frame.Payload, ChunkHeaderBytes, data, 0, length);
            return true;
        }

        public static void WriteChunkRequest(Stream stream, int entryIndex, int chunkIndex)
        {
            var payload = new byte[8];
            WriteInt32(payload, 0, entryIndex);
            WriteInt32(payload, 4, chunkIndex);
            Write(stream, ChunkRequest, payload);
        }

        public static bool TryReadChunkRequest(FileTransferFrame frame, out int entryIndex, out int chunkIndex)
        {
            entryIndex = 0;
            chunkIndex = 0;
            if (frame == null || frame.Type != ChunkRequest || frame.Payload.Length != 8) return false;
            entryIndex = ReadInt32(frame.Payload, 0);
            chunkIndex = ReadInt32(frame.Payload, 4);
            return entryIndex >= 0 && chunkIndex >= 0;
        }

        public static void WriteInt32(byte[] target, int offset, int value)
        {
            target[offset] = (byte)((value >> 24) & 0xFF);
            target[offset + 1] = (byte)((value >> 16) & 0xFF);
            target[offset + 2] = (byte)((value >> 8) & 0xFF);
            target[offset + 3] = (byte)(value & 0xFF);
        }

        public static int ReadInt32(byte[] source, int offset)
        {
            return (source[offset] << 24) | (source[offset + 1] << 16) | (source[offset + 2] << 8) | source[offset + 3];
        }
    }
}