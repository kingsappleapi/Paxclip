using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    /// <summary>One entry inside a MANIFEST_PART window. No digest: file digests arrive in ENTRY_COMPLETE.</summary>
    internal sealed class FileTransferStreamEntry
    {
        public string EntryId;
        public string RelativePath;
        public string Type;
        public long Size;
        public long ModifiedUnix;
        /// <summary>Position in the whole entry table; always equal to the accumulated index.</summary>
        public int Index;

        public FileTransferStreamEntry()
        {
            EntryId = string.Empty;
            RelativePath = string.Empty;
            Type = FileTransferProtocol.EntryFile;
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
                map["modified_unix"] = ModifiedUnix;
            }
            return map;
        }

        public static FileTransferStreamEntry FromJson(IDictionary<string, object> source, out string error)
        {
            error = string.Empty;
            if (source == null)
            {
                error = "entry_not_an_object";
                return null;
            }
            try
            {
                var entry = new FileTransferStreamEntry();
                entry.EntryId = FileTransferJson.GetString(source, "entry_id", string.Empty);
                entry.RelativePath = FileTransferJson.GetString(source, "relative_path", string.Empty);
                entry.Type = FileTransferJson.GetString(source, "type", FileTransferProtocol.EntryFile);
                if (entry.IsDirectory)
                {
                    entry.Size = 0;
                    entry.ModifiedUnix = 0;
                }
                else if (string.Equals(entry.Type, FileTransferProtocol.EntryFile, StringComparison.Ordinal))
                {
                    entry.Size = FileTransferJson.GetLong(source, "size", -1);
                    entry.ModifiedUnix = FileTransferJson.GetLong(source, "modified_unix", 0);
                }
                else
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

    /// <summary>MANIFEST_PART (frame 23): one window of the entry table.</summary>
    internal sealed class FileTransferManifestWindow
    {
        public int Window;
        public List<FileTransferStreamEntry> Entries = new List<FileTransferStreamEntry>();

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["window"] = Window;
            var entries = new List<object>(Entries.Count);
            for (var index = 0; index < Entries.Count; index++) entries.Add(Entries[index].ToJson());
            map["entries"] = entries;
            return FileTransferJson.Write(map);
        }

        public static FileTransferManifestWindow FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var window = new FileTransferManifestWindow();
                window.Window = FileTransferJson.GetInt(source, "window", -1);
                if (window.Window < 0)
                {
                    error = "window_invalid";
                    return null;
                }
                var entries = FileTransferJson.GetArray(source, "entries");
                for (var index = 0; index < entries.Count; index++)
                {
                    string entryError;
                    var entry = FileTransferStreamEntry.FromJson(entries[index] as IDictionary<string, object>, out entryError);
                    if (entry == null)
                    {
                        error = "entry_invalid: " + entryError;
                        return null;
                    }
                    window.Entries.Add(entry);
                }
                return window;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }

    /// <summary>MANIFEST_END (frame 25): exact counters plus the digest of the whole table.</summary>
    internal sealed class FileTransferManifestEnd
    {
        public int TotalFiles;
        public int TotalDirectories;
        public long TotalBytes;
        public int Windows;
        public string ManifestDigest = string.Empty;

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["total_files"] = TotalFiles;
            map["total_directories"] = TotalDirectories;
            map["total_bytes"] = TotalBytes;
            map["windows"] = Windows;
            map["manifest_digest"] = ManifestDigest;
            return FileTransferJson.Write(map);
        }

        public static FileTransferManifestEnd FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var end = new FileTransferManifestEnd();
                end.TotalFiles = FileTransferJson.GetInt(source, "total_files", -1);
                end.TotalDirectories = FileTransferJson.GetInt(source, "total_directories", -1);
                end.TotalBytes = FileTransferJson.GetLong(source, "total_bytes", -1);
                end.Windows = FileTransferJson.GetInt(source, "windows", -1);
                end.ManifestDigest = FileTransferJson.GetString(source, "manifest_digest", string.Empty);
                return end;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }

    /// <summary>MANIFEST_WINDOW_ACK (frame 24): what this side already holds inside one window.</summary>
    internal sealed class FileTransferWindowAck
    {
        public int Window;
        public long BytesReceived;
        public List<FileTransferWindowAckEntry> Entries = new List<FileTransferWindowAckEntry>();

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["window"] = Window;
            map["bytes_received"] = BytesReceived;
            var entries = new List<object>(Entries.Count);
            for (var index = 0; index < Entries.Count; index++) entries.Add(Entries[index].ToJson());
            map["received"] = entries;
            return FileTransferJson.Write(map);
        }

        public static FileTransferWindowAck FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var ack = new FileTransferWindowAck();
                ack.Window = FileTransferJson.GetInt(source, "window", -1);
                ack.BytesReceived = FileTransferJson.GetLong(source, "bytes_received", 0);
                var entries = FileTransferJson.GetArray(source, "received");
                for (var index = 0; index < entries.Count; index++)
                {
                    var item = entries[index] as IDictionary<string, object>;
                    if (item == null) continue;
                    var entry = new FileTransferWindowAckEntry();
                    entry.Entry = FileTransferJson.GetInt(item, "entry", -1);
                    var chunks = FileTransferJson.GetArray(item, "chunks");
                    for (var chunk = 0; chunk < chunks.Count; chunk++)
                    {
                        if (chunks[chunk] is long) entry.Chunks.Add((int)(long)chunks[chunk]);
                    }
                    ack.Entries.Add(entry);
                }
                return ack;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }

        public List<int> ChunksFor(int entryIndex)
        {
            for (var index = 0; index < Entries.Count; index++)
            {
                if (Entries[index].Entry == entryIndex) return Entries[index].Chunks;
            }
            return null;
        }
    }

    internal sealed class FileTransferWindowAckEntry
    {
        public int Entry = -1;
        public List<int> Chunks = new List<int>();

        public IDictionary<string, object> ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["entry"] = Entry;
            var chunks = new List<object>(Chunks.Count);
            for (var index = 0; index < Chunks.Count; index++) chunks.Add(Chunks[index]);
            map["chunks"] = chunks;
            return map;
        }
    }

    /// <summary>
    /// The receiving side's entry table. Windows are appended one at a time and every refusal is a
    /// stable reason; the digest covers the flattened table, so how the sender split the windows
    /// cannot change it (manifest-digest/2, ADR §3.5).
    /// </summary>
    internal sealed class FileTransferStreamIndex : IDisposable
    {
        private readonly FileTransferEntryTable table;
        private readonly FileTransferLimits limits;
        private int windows;
        private int files;
        private long bytes;

        public FileTransferStreamIndex(FileTransferLimits limits)
            : this(limits, null)
        {
        }

        /// <summary>
        /// A spill directory keeps the entry table on disk (ADR-003), which is how the desktop receiver
        /// runs. Passing null keeps the rows in memory, matching the behaviour small selections want.
        /// </summary>
        public FileTransferStreamIndex(FileTransferLimits limits, string spillDirectory)
        {
            this.limits = limits ?? FileTransferLimits.V2();
            table = string.IsNullOrEmpty(spillDirectory)
                ? (FileTransferEntryTable)new MemoryFileTransferEntryTable()
                : new DiskFileTransferEntryTable(spillDirectory);
        }

        public int Count
        {
            get { return table.Count; }
        }

        /// <summary>Entry N, in table order; the caller never sees whether it came off disk.</summary>
        public FileTransferStreamEntry Get(int index)
        {
            return table.Get(index);
        }

        public void Dispose()
        {
            table.Dispose();
        }

        public int WindowsSeen
        {
            get { return windows; }
        }

        /// <summary>
        /// Appends one window. Returns the first entry index of the window so the caller knows which
        /// entries it must materialise; the table itself only ever grows.
        /// </summary>
        public bool AppendWindow(FileTransferManifestWindow window, out int firstIndex, out string reason, out string message)
        {
            firstIndex = table.Count;
            reason = string.Empty;
            message = string.Empty;
            if (window == null)
            {
                reason = "window_missing";
                message = "The sending device sent an empty file list.";
                return false;
            }
            if (window.Window != windows)
            {
                reason = "window_out_of_order";
                message = "The file list arrived out of order.";
                return false;
            }
            for (var index = 0; index < window.Entries.Count; index++)
            {
                var entry = window.Entries[index];
                if (!FileTransferPathPolicy.TryValidateRelativePath(entry.RelativePath, limits, out reason))
                {
                    message = "The sending device proposed a name Paxclip will not create.";
                    return false;
                }
                if (table.Contains(entry.RelativePath))
                {
                    reason = "duplicate_path";
                    message = "The file list repeated the same name.";
                    return false;
                }
                var slash = entry.RelativePath.LastIndexOf('/');
                if (slash > 0)
                {
                    var parent = entry.RelativePath.Substring(0, slash);
                    if (!table.Contains(parent))
                    {
                        // Parents must be declared before their children; the table is append only.
                        reason = "parent_directory_missing";
                        message = "The file list skipped a required folder.";
                        return false;
                    }
                }
                if (entry.IsDirectory)
                {
                    if (entry.Size != 0)
                    {
                        reason = "directory_has_size";
                        message = "The file list described a folder as a file.";
                        return false;
                    }
                }
                else if (entry.Size < 0)
                {
                    reason = "entry_size_invalid";
                    message = "The file list did not say how large a file is.";
                    return false;
                }
                entry.Index = table.Count;
                table.Add(entry);
                if (!entry.IsDirectory)
                {
                    files++;
                    bytes += entry.Size;
                }
            }
            windows++;
            if (table.Count > limits.MaximumEntries)
            {
                reason = "too_many_entries";
                message = "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder.";
                return false;
            }
            return true;
        }

        public long TotalBytes()
        {
            return bytes;
        }

        public int FileCount()
        {
            return files;
        }

        public int DirectoryCount()
        {
            return table.Count - files;
        }

        /// <summary>manifest-digest/2 over the flattened table; the index is global and never resets.</summary>
        public string ComputeDigest()
        {
            // Streamed instead of concatenated: the table may be backed by a 200,000 row file, and the
            // digest must stay byte-identical to what this side used to build in one string.
            var position = 0;
            var newline = new byte[] { (byte)'\n' };
            using (var sha = SHA256.Create())
            {
                table.ForEach(delegate(FileTransferStreamEntry entry)
                {
                    if (position > 0) sha.TransformBlock(newline, 0, newline.Length, null, 0);
                    var line = Encoding.UTF8.GetBytes(DigestLine(entry, position));
                    position++;
                    sha.TransformBlock(line, 0, line.Length, null, 0);
                });
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return FileTransferProtocol.Hex(sha.Hash);
            }
        }

        private static string DigestLine(FileTransferStreamEntry entry, int index)
        {
            var builder = new StringBuilder();
            builder.Append(index.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
            builder.Append(entry.RelativePath ?? string.Empty).Append('\u001f');
            builder.Append(entry.Type ?? string.Empty).Append('\u001f');
            builder.Append((entry.IsDirectory ? 0L : entry.Size).ToString(CultureInfo.InvariantCulture)).Append('\u001f');
            if (!entry.IsDirectory) builder.Append(entry.ModifiedUnix.ToString(CultureInfo.InvariantCulture));
            return builder.ToString();
        }

        public FileTransferManifestEnd BuildEnd()
        {
            var end = new FileTransferManifestEnd();
            end.TotalFiles = FileCount();
            end.TotalDirectories = DirectoryCount();
            end.TotalBytes = TotalBytes();
            end.Windows = windows;
            end.ManifestDigest = ComputeDigest();
            return end;
        }

        /// <summary>
        /// Compares MANIFEST_END with what this side actually received. Counters are checked before
        /// the digest so a truncated stream is reported as such instead of as tampering.
        /// </summary>
        public bool TryFinish(FileTransferManifestEnd end, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (end == null)
            {
                reason = "manifest_end_missing";
                message = "The file list never ended.";
                return false;
            }
            if (end.TotalFiles != FileCount() ||
                end.TotalDirectories != DirectoryCount() ||
                end.TotalBytes != TotalBytes() ||
                end.Windows != windows)
            {
                reason = "counters_mismatch";
                message = "The file list did not match its own item counts.";
                return false;
            }
            if (!string.Equals(end.ManifestDigest, ComputeDigest(), StringComparison.Ordinal))
            {
                reason = "manifest_digest_mismatch";
                message = "The file list was altered in transit.";
                return false;
            }
            if (table.Count == 0)
            {
                reason = "empty_manifest";
                message = "There was nothing to copy.";
                return false;
            }
            return true;
        }
    }
}
