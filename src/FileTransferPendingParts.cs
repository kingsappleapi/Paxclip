using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// One destination whose direct send never finished. The record is local-only
    /// (<c>file-transfer-pending.json</c>) and never crosses the wire: it exists so an interrupted
    /// save can resume from the same folder and, once the retention window passes, be cleaned up
    /// (ADR-006 / ADR-010).
    /// </summary>
    internal sealed class FileTransferPendingPartRecord
    {
        public string TransferId { get; set; }
        public string RootPath { get; set; }
        /// <summary>Absolute paths of the <c>*.clipvault-part</c> files that survived the interruption.</summary>
        public List<string> Parts { get; set; }
        public long CreatedAtUnixMs { get; set; }

        public FileTransferPendingPartRecord()
        {
            TransferId = string.Empty;
            RootPath = string.Empty;
            Parts = new List<string>();
        }

        public bool IsExpired(long retentionMilliseconds, long now)
        {
            return now - CreatedAtUnixMs >= retentionMilliseconds;
        }
    }

    /// <summary>
    /// Ledger of abandoned direct-send parts. Everything is keyed by transfer id and destination:
    /// choosing another folder starts a fresh task, and cleanup only ever deletes the part files it
    /// recorded, never a completed file.
    /// </summary>
    internal sealed class FileTransferPendingPartsStore
    {
        private readonly object sync = new object();
        private readonly string filePath;
        private List<FileTransferPendingPartRecord> records = new List<FileTransferPendingPartRecord>();

        public FileTransferPendingPartsStore(string filePath)
        {
            this.filePath = filePath ?? string.Empty;
        }

        public string FilePath
        {
            get { return filePath; }
        }

        /// <summary>
        /// How long a record stays resumable. Set from the "Keep received files for" setting; zero
        /// means records never expire on their own.
        /// </summary>
        public long RetentionMilliseconds { get; set; }

        /// <summary>
        /// The unfinished attempt of one transfer, or null when there is none inside the retention
        /// window. Used to offer a resume and to warn before a different folder starts over.
        /// </summary>
        public FileTransferPendingPartRecord Find(string transferId, long now)
        {
            if (string.IsNullOrEmpty(transferId)) return null;
            lock (sync)
            {
                foreach (var record in records)
                {
                    if (!string.Equals(record.TransferId, transferId, StringComparison.Ordinal)) continue;
                    if (RetentionMilliseconds > 0 && record.IsExpired(RetentionMilliseconds, now)) return null;
                    return Clone(record);
                }
                return null;
            }
        }

        /// <summary>Reads the ledger. A missing or unreadable file leaves an empty ledger behind.</summary>
        public void Load()
        {
            lock (sync)
            {
                records = new List<FileTransferPendingPartRecord>();
                if (filePath.Length == 0 || !File.Exists(filePath)) return;
                try
                {
                    var source = FileTransferJson.ParseObject(File.ReadAllText(filePath, Encoding.UTF8));
                    var items = FileTransferJson.GetArray(source, "pending");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var record = new FileTransferPendingPartRecord();
                        record.TransferId = FileTransferJson.GetString(item, "transfer_id", string.Empty);
                        record.RootPath = FileTransferJson.GetString(item, "root_path", string.Empty);
                        record.CreatedAtUnixMs = FileTransferJson.GetLong(item, "created_unix_ms", 0);
                        var parts = FileTransferJson.GetArray(item, "parts");
                        for (var part = 0; part < parts.Count; part++)
                        {
                            var text = parts[part] as string;
                            if (!string.IsNullOrWhiteSpace(text)) record.Parts.Add(text);
                        }
                        if (record.Parts.Count > 0) records.Add(record);
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                          ex is FormatException || ex is InvalidCastException))
                    {
                        throw;
                    }
                    records = new List<FileTransferPendingPartRecord>();
                }
            }
        }

        public List<FileTransferPendingPartRecord> Records()
        {
            lock (sync)
            {
                return records.Select(Clone).ToList();
            }
        }

        public int Count
        {
            get { lock (sync) { return records.Count; } }
        }

        /// <summary>How many part files the ledger currently points at.</summary>
        public int FileCount
        {
            get { lock (sync) { return records.Sum(record => record.Parts.Count); } }
        }

        /// <summary>
        /// Records the parts left by one interrupted transfer. A second record with the same transfer
        /// id replaces the first, so retries never accumulate duplicates.
        /// </summary>
        public void Add(string transferId, string rootPath, IEnumerable<string> parts, long createdAtUnixMs)
        {
            if (parts == null) return;
            var list = parts.Where(part => !string.IsNullOrWhiteSpace(part)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (list.Count == 0) return;

            var record = new FileTransferPendingPartRecord();
            record.TransferId = transferId ?? string.Empty;
            record.RootPath = rootPath ?? string.Empty;
            record.Parts = list;
            record.CreatedAtUnixMs = createdAtUnixMs;

            lock (sync)
            {
                records.RemoveAll(existing => string.Equals(existing.TransferId, record.TransferId, StringComparison.Ordinal));
                records.Add(record);
                SaveLocked();
            }
        }

        /// <summary>Forgets one transfer and deletes its parts. Returns how many files were removed.</summary>
        public int Remove(string transferId)
        {
            lock (sync)
            {
                var matches = records.Where(record => string.Equals(record.TransferId, transferId, StringComparison.Ordinal)).ToList();
                if (matches.Count == 0) return 0;
                records.RemoveAll(record => string.Equals(record.TransferId, transferId, StringComparison.Ordinal));
                var removed = 0;
                foreach (var record in matches)
                {
                    foreach (var part in record.Parts)
                    {
                        if (DeletePart(part)) removed++;
                    }
                }
                SaveLocked();
                return removed;
            }
        }

        /// <summary>Deletes every recorded part and empties the ledger. Returns the removed file count.</summary>
        public int RemoveAll()
        {
            lock (sync)
            {
                var removed = 0;
                foreach (var record in records)
                {
                    foreach (var part in record.Parts)
                    {
                        if (DeletePart(part)) removed++;
                    }
                }
                records = new List<FileTransferPendingPartRecord>();
                SaveLocked();
                return removed;
            }
        }

        /// <summary>
        /// Deletes the parts of every record older than the retention window and forgets those
        /// records. Records that are still inside the window are kept so the transfer can resume.
        /// </summary>
        public List<FileTransferPendingPartRecord> Sweep(long retentionMilliseconds, long now)
        {
            if (retentionMilliseconds <= 0) return new List<FileTransferPendingPartRecord>();
            lock (sync)
            {
                var expired = records.Where(record => record.IsExpired(retentionMilliseconds, now)).ToList();
                if (expired.Count == 0) return new List<FileTransferPendingPartRecord>();
                var expiredIds = new HashSet<string>(expired.Select(record => record.TransferId), StringComparer.Ordinal);
                records.RemoveAll(record => expiredIds.Contains(record.TransferId));
                foreach (var record in expired)
                {
                    foreach (var part in record.Parts) DeletePart(part);
                }
                SaveLocked();
                return expired;
            }
        }

        private static bool DeletePart(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            try
            {
                if (!File.Exists(path)) return false;
                File.Delete(path);
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                      ex is NotSupportedException))
                {
                    throw;
                }
                return false;
            }
        }

        private void SaveLocked()
        {
            if (filePath.Length == 0) return;
            var map = FileTransferJson.NewObject();
            var items = new List<object>();
            foreach (var record in records)
            {
                var item = FileTransferJson.NewObject();
                item["transfer_id"] = record.TransferId;
                item["root_path"] = record.RootPath;
                item["created_unix_ms"] = record.CreatedAtUnixMs;
                item["parts"] = new List<string>(record.Parts);
                items.Add(item);
            }
            map["pending"] = items;
            try
            {
                var directory = Path.GetDirectoryName(filePath);
                if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
                var temp = filePath + ".tmp";
                File.WriteAllText(temp, FileTransferJson.Write(map), new UTF8Encoding(false));
                if (File.Exists(filePath)) File.Delete(filePath);
                File.Move(temp, filePath);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException))
                {
                    throw;
                }
            }
        }

        private static FileTransferPendingPartRecord Clone(FileTransferPendingPartRecord record)
        {
            var copy = new FileTransferPendingPartRecord();
            copy.TransferId = record.TransferId;
            copy.RootPath = record.RootPath;
            copy.CreatedAtUnixMs = record.CreatedAtUnixMs;
            copy.Parts = new List<string>(record.Parts);
            return copy;
        }
    }
}