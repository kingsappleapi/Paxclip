using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferEntry
    {
        public int Index { get; set; }
        public string EntryId { get; set; }
        public string RelativePath { get; set; }
        public string Type { get; set; }
        public long Size { get; set; }
        public string Sha256 { get; set; }
        public long ModifiedTime { get; set; }

        public FileTransferEntry()
        {
            EntryId = string.Empty;
            RelativePath = string.Empty;
            Type = FileTransferProtocol.EntryFile;
            Sha256 = string.Empty;
        }

        public bool IsDirectory
        {
            get { return string.Equals(Type, FileTransferProtocol.EntryDirectory, StringComparison.Ordinal); }
        }

        public IDictionary<string, object> ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["entry_id"] = EntryId;
            map["relative_path"] = RelativePath;
            map["type"] = Type;
            if (!IsDirectory)
            {
                map["size"] = Size;
                map["sha256"] = Sha256;
                if (ModifiedTime > 0) map["modified_time"] = ModifiedTime;
            }
            return map;
        }

        public static FileTransferEntry FromJson(IDictionary<string, object> source, out string error)
        {
            error = string.Empty;
            try
            {
                var entry = new FileTransferEntry();
                entry.EntryId = FileTransferJson.RequireString(source, "entry_id", 128);
                entry.RelativePath = FileTransferJson.RequireString(source, "relative_path", 4096);
                entry.Type = FileTransferJson.RequireString(source, "type", 16);
                if (string.Equals(entry.Type, FileTransferProtocol.EntryFile, StringComparison.Ordinal))
                {
                    entry.Size = FileTransferJson.GetLong(source, "size", -1);
                    entry.Sha256 = FileTransferJson.GetString(source, "sha256", string.Empty);
                    entry.ModifiedTime = FileTransferJson.GetLong(source, "modified_time", 0);
                }
                else if (!string.Equals(entry.Type, FileTransferProtocol.EntryDirectory, StringComparison.Ordinal))
                {
                    error = "unknown_entry_type";
                    return null;
                }
                return entry;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }

    internal sealed partial class FileTransferManifest
    {
        public string Protocol { get; set; }
        public string TransferId { get; set; }
        public string SourceDeviceId { get; set; }
        public string SourceDeviceName { get; set; }
        public string Operation { get; set; }
        public string RootName { get; set; }
        public string Layout { get; set; }
        /// <summary>"files" for a normal selection; "text" when the one entry is clipboard text.</summary>
        public string Payload { get; set; }
        public int TotalFiles { get; set; }
        public int TotalDirectories { get; set; }
        public long TotalBytes { get; set; }
        public int ChunkSize { get; set; }
        public long CreatedUnixMs { get; set; }
        public long ExpiresUnixMs { get; set; }
        public List<FileTransferEntry> Entries { get; set; }

        public FileTransferManifest()
        {
            Protocol = FileTransferProtocol.ProtocolId;
            TransferId = string.Empty;
            SourceDeviceId = string.Empty;
            SourceDeviceName = string.Empty;
            Operation = FileTransferProtocol.OperationCopy;
            RootName = string.Empty;
            Layout = FileTransferProtocol.LayoutFlat;
            Payload = FileTransferProtocol.PayloadFiles;
            Entries = new List<FileTransferEntry>();
            ChunkSize = FileTransferProtocol.DefaultChunkSize;
        }

        public static string NewTransferId()
        {
            return Guid.NewGuid().ToString("N");
        }

        public int ChunkCount(FileTransferEntry entry)
        {
            if (entry == null || entry.IsDirectory) return 0;
            if (entry.Size <= 0) return 1;
            var size = ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : ChunkSize;
            var count = (entry.Size + size - 1) / size;
            if (count > int.MaxValue) throw new InvalidDataException("A file needs more chunks than this version supports.");
            return (int)count;
        }

        public long ChunkLength(FileTransferEntry entry, int chunkIndex)
        {
            if (entry == null || entry.IsDirectory) return 0;
            var size = ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : ChunkSize;
            var start = (long)chunkIndex * size;
            var remaining = entry.Size - start;
            if (remaining <= 0) return 0;
            return Math.Min(size, remaining);
        }

        public int TotalChunks()
        {
            var total = 0;
            for (var index = 0; index < Entries.Count; index++)
            {
                total += ChunkCount(Entries[index]);
            }
            return total;
        }

        /// <summary>
        /// Canonical digest over the entry table. Both sides compare it, so a manifest edited in
        /// flight is rejected even before any file data moves.
        /// </summary>
        public string ComputeDigest()
        {
            var builder = new StringBuilder();
            for (var index = 0; index < Entries.Count; index++)
            {
                var entry = Entries[index];
                if (index > 0) builder.Append('\n');
                builder.Append(index.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(entry.RelativePath ?? string.Empty).Append('\u001f');
                builder.Append(entry.Type ?? string.Empty).Append('\u001f');
                builder.Append(entry.IsDirectory ? "0" : entry.Size.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(entry.IsDirectory ? string.Empty : (entry.Sha256 ?? string.Empty));
            }
            using (var sha = SHA256.Create())
            {
                return FileTransferProtocol.Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(builder.ToString())));
            }
        }

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["protocol"] = Protocol;
            map["transfer_id"] = TransferId;
            map["source_device_id"] = SourceDeviceId;
            map["source_device_name"] = SourceDeviceName;
            map["operation"] = Operation;
            map["root_name"] = RootName;
            map["layout"] = Layout;
            if (!string.IsNullOrEmpty(Payload) &&
                !string.Equals(Payload, FileTransferProtocol.PayloadFiles, StringComparison.Ordinal))
            {
                map["payload"] = Payload;
            }
            map["total_files"] = TotalFiles;
            map["total_directories"] = TotalDirectories;
            map["total_bytes"] = TotalBytes;
            map["chunk_size"] = ChunkSize;
            map["created_unix_ms"] = CreatedUnixMs;
            map["expires_unix_ms"] = ExpiresUnixMs;
            map["manifest_digest"] = ComputeDigest();
            var entries = new List<object>(Entries.Count);
            for (var index = 0; index < Entries.Count; index++)
            {
                entries.Add(Entries[index].ToJson());
            }
            map["entries"] = entries;
            return FileTransferJson.Write(map);
        }

        public static FileTransferManifest FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var manifest = new FileTransferManifest();
                manifest.Protocol = FileTransferJson.RequireString(source, "protocol", 32);
                if (!string.Equals(manifest.Protocol, FileTransferProtocol.ProtocolId, StringComparison.Ordinal))
                {
                    error = "unsupported_protocol";
                    return null;
                }
                manifest.TransferId = FileTransferJson.RequireString(source, "transfer_id", 64);
                manifest.SourceDeviceId = FileTransferJson.RequireString(source, "source_device_id", 200);
                manifest.SourceDeviceName = FileTransferJson.GetString(source, "source_device_name", string.Empty);
                manifest.Operation = FileTransferJson.GetString(source, "operation", FileTransferProtocol.OperationCopy);
                manifest.RootName = FileTransferJson.RequireString(source, "root_name", 4096);
                manifest.Layout = FileTransferJson.GetString(source, "layout", FileTransferProtocol.LayoutFlat);
                manifest.Payload = FileTransferJson.GetString(source, "payload", FileTransferProtocol.PayloadFiles);
                if (!string.Equals(manifest.Payload, FileTransferProtocol.PayloadFiles, StringComparison.Ordinal) &&
                    !string.Equals(manifest.Payload, FileTransferProtocol.PayloadText, StringComparison.Ordinal))
                {
                    error = "unknown_payload_kind";
                    return null;
                }
                manifest.TotalFiles = FileTransferJson.GetInt(source, "total_files", -1);
                manifest.TotalDirectories = FileTransferJson.GetInt(source, "total_directories", -1);
                manifest.TotalBytes = FileTransferJson.GetLong(source, "total_bytes", -1);
                manifest.ChunkSize = FileTransferJson.GetInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize);
                manifest.CreatedUnixMs = FileTransferJson.GetLong(source, "created_unix_ms", 0);
                manifest.ExpiresUnixMs = FileTransferJson.GetLong(source, "expires_unix_ms", 0);

                var entries = FileTransferJson.GetArray(source, "entries");
                for (var index = 0; index < entries.Count; index++)
                {
                    var item = entries[index] as IDictionary<string, object>;
                    if (item == null)
                    {
                        error = "entry_not_an_object";
                        return null;
                    }
                    string entryError;
                    var entry = FileTransferEntry.FromJson(item, out entryError);
                    if (entry == null)
                    {
                        error = "entry_invalid: " + entryError;
                        return null;
                    }
                    entry.Index = index;
                    manifest.Entries.Add(entry);
                }

                var expected = FileTransferJson.GetString(source, "manifest_digest", string.Empty);
                if (!string.IsNullOrEmpty(expected) &&
                    !string.Equals(expected, manifest.ComputeDigest(), StringComparison.Ordinal))
                {
                    error = "manifest_digest_mismatch";
                    return null;
                }
                return manifest;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }
}