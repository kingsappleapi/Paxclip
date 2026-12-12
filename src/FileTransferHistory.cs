using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferHistoryEntry
    {
        public string Id { get; set; }
        public string Direction { get; set; }
        public string PeerDeviceId { get; set; }
        public string PeerName { get; set; }
        public string Summary { get; set; }
        public int FileCount { get; set; }
        public long TotalBytes { get; set; }
        public string State { get; set; }
        public string ErrorMessage { get; set; }
        public long PeakBytesPerSecond { get; set; }
        public DateTime StartedUtc { get; set; }
        public DateTime FinishedUtc { get; set; }

        public FileTransferHistoryEntry()
        {
            Id = string.Empty;
            Direction = FileTransferTaskRecord.DirectionSend;
            PeerDeviceId = string.Empty;
            PeerName = string.Empty;
            Summary = string.Empty;
            State = FileTransferStates.Created;
            ErrorMessage = string.Empty;
        }

        public bool Succeeded
        {
            get
            {
                return string.Equals(State, FileTransferStates.Completed, StringComparison.Ordinal) ||
                       string.Equals(State, FileTransferStates.ClipboardReady, StringComparison.Ordinal);
            }
        }

        public string StateLabel
        {
            get
            {
                switch ((State ?? string.Empty).ToUpperInvariant())
                {
                    case FileTransferStates.Created: return Localization.T("Waiting");
                    case FileTransferStates.ManifestSent: return Localization.T("Contacting device");
                    case FileTransferStates.Accepted: return Localization.T("Accepted");
                    case FileTransferStates.Transferring: return Localization.T("Transferring");
                    case FileTransferStates.Verifying: return Localization.T("Checking files");
                    case FileTransferStates.Completed: return Localization.T("Completed");
                    case FileTransferStates.ClipboardReady: return Localization.T("On the clipboard");
                    case FileTransferStates.Failed: return Localization.T("Failed");
                    case FileTransferStates.Cancelled: return Localization.T("Cancelled");
                    case FileTransferStates.Paused: return Localization.T("Interrupted");
                    case FileTransferStates.Expired: return Localization.T("Expired");
                    default: return State ?? string.Empty;
                }
            }
        }
    }

    /// <summary>
    /// A small capped log of finished transfers for the File transfer settings page. It stores names
    /// and sizes only, never clipboard text or file contents, and it lives beside the settings so the
    /// machine-local history database is untouched.
    /// </summary>
    internal sealed class FileTransferHistoryStore
    {
        private const int MaximumEntries = 100;
        private readonly object sync = new object();
        private readonly string path;
        private List<FileTransferHistoryEntry> entries = new List<FileTransferHistoryEntry>();

        public string Path
        {
            get { return path; }
        }

        public FileTransferHistoryStore(string directory)
        {
            if (string.IsNullOrWhiteSpace(directory)) throw new ArgumentException("A history folder is required.", "directory");
            path = System.IO.Path.Combine(directory, "file-transfer-history.json");
            Load();
        }

        public void Load()
        {
            lock (sync)
            {
                entries = new List<FileTransferHistoryEntry>();
                if (!File.Exists(path)) return;
                try
                {
                    var source = FileTransferJson.ParseObject(File.ReadAllText(path, Encoding.UTF8));
                    var items = FileTransferJson.GetArray(source, "transfers");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var entry = new FileTransferHistoryEntry();
                        entry.Id = FileTransferJson.GetString(item, "id", string.Empty);
                        entry.Direction = FileTransferJson.GetString(item, "direction", FileTransferTaskRecord.DirectionSend);
                        entry.PeerDeviceId = FileTransferJson.GetString(item, "peer_device_id", string.Empty);
                        entry.PeerName = FileTransferJson.GetString(item, "peer_name", string.Empty);
                        entry.Summary = FileTransferJson.GetString(item, "summary", string.Empty);
                        entry.FileCount = FileTransferJson.GetInt(item, "file_count", 0);
                        entry.TotalBytes = FileTransferJson.GetLong(item, "total_bytes", 0);
                        entry.State = FileTransferJson.GetString(item, "state", FileTransferStates.Completed);
                        entry.ErrorMessage = FileTransferJson.GetString(item, "error_message", string.Empty);
                        entry.PeakBytesPerSecond = FileTransferJson.GetLong(item, "peak_bytes_per_second", 0);
                        entry.StartedUtc = FromUnixMs(FileTransferJson.GetLong(item, "started_unix_ms", 0));
                        entry.FinishedUtc = FromUnixMs(FileTransferJson.GetLong(item, "finished_unix_ms", 0));
                        if (entry.Id.Length == 0) continue;
                        entries.Add(entry);
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                    entries = new List<FileTransferHistoryEntry>();
                }
            }
        }

        public void Add(FileTransferHistoryEntry entry)
        {
            if (entry == null) return;
            lock (sync)
            {
                var existing = entries.FindIndex(item => string.Equals(item.Id, entry.Id, StringComparison.Ordinal));
                if (existing >= 0) entries.RemoveAt(existing);
                entries.Insert(0, entry);
                if (entries.Count > MaximumEntries)
                {
                    entries.RemoveRange(MaximumEntries, entries.Count - MaximumEntries);
                }
                SaveLocked();
            }
        }

        public List<FileTransferHistoryEntry> Recent(int maximum)
        {
            lock (sync)
            {
                var limit = maximum <= 0 ? entries.Count : Math.Min(maximum, entries.Count);
                return entries.Take(limit).Select(Clone).ToList();
            }
        }

        public int Clear()
        {
            lock (sync)
            {
                var count = entries.Count;
                entries.Clear();
                SaveLocked();
                return count;
            }
        }

        private static FileTransferHistoryEntry Clone(FileTransferHistoryEntry source)
        {
            return new FileTransferHistoryEntry
            {
                Id = source.Id,
                Direction = source.Direction,
                PeerDeviceId = source.PeerDeviceId,
                PeerName = source.PeerName,
                Summary = source.Summary,
                FileCount = source.FileCount,
                TotalBytes = source.TotalBytes,
                State = source.State,
                ErrorMessage = source.ErrorMessage,
                PeakBytesPerSecond = source.PeakBytesPerSecond,
                StartedUtc = source.StartedUtc,
                FinishedUtc = source.FinishedUtc
            };
        }

        private void SaveLocked()
        {
            var items = new List<object>(entries.Count);
            foreach (var entry in entries)
            {
                var map = FileTransferJson.NewObject();
                map["id"] = entry.Id;
                map["direction"] = entry.Direction;
                map["peer_device_id"] = entry.PeerDeviceId;
                map["peer_name"] = entry.PeerName;
                map["summary"] = entry.Summary;
                map["file_count"] = entry.FileCount;
                map["total_bytes"] = entry.TotalBytes;
                map["state"] = entry.State;
                map["error_message"] = entry.ErrorMessage;
                map["peak_bytes_per_second"] = entry.PeakBytesPerSecond;
                map["started_unix_ms"] = ToUnixMs(entry.StartedUtc);
                map["finished_unix_ms"] = ToUnixMs(entry.FinishedUtc);
                items.Add(map);
            }
            var root = FileTransferJson.NewObject();
            root["version"] = 1;
            root["transfers"] = items;

            var directory = System.IO.Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory)) System.IO.Directory.CreateDirectory(directory);
            var temp = path + ".tmp";
            File.WriteAllText(temp, FileTransferJson.Write(root), new UTF8Encoding(false));
            if (File.Exists(path))
            {
                try
                {
                    File.Replace(temp, path, null, true);
                    return;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PlatformNotSupportedException)) throw;
                }
                File.Delete(path);
            }
            File.Move(temp, path);
        }

        private static long ToUnixMs(DateTime value)
        {
            if (value == default(DateTime)) return 0;
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return (long)(value.ToUniversalTime() - epoch).TotalMilliseconds;
        }

        private static DateTime FromUnixMs(long value)
        {
            if (value <= 0) return default(DateTime);
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return epoch.AddMilliseconds(value).ToLocalTime();
        }
    }
}