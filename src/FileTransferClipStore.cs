using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace Clipman
{
    /// <summary>One announced clip, as stored by the sending or the receiving device.</summary>
    internal sealed class FileTransferClipRecord
    {
        public const string StateWaitingDownload = "WAITING_DOWNLOAD";
        public const string StateTransferring = "TRANSFERRING";
        public const string StateCached = "CACHED";
        public const string StateFailed = "FAILED";
        public const string StateExpired = "EXPIRED";
        public const string StateCleaned = "CLEANED";
        public const string TransportLan = "lan";
        public const string TransportRelay = "relay";

        public int Version { get; set; }
        public string ClipId { get; set; }
        public string SourceDeviceId { get; set; }
        public string SourceDeviceName { get; set; }
        public string TransferMode { get; set; }
        public int ChunkSize { get; set; }
        public int TotalFiles { get; set; }
        public long TotalBytes { get; set; }
        public long CreatedUnixMs { get; set; }
        public long ExpiresUnixMs { get; set; }
        public string State { get; set; }
        public string ErrorMessage { get; set; }
        public long UpdatedUnixMs { get; set; }
        public string MetaJson { get; set; }
        /// <summary>Sending side only: the local file behind each entry index. Never sent to a peer.</summary>
        public Dictionary<int, string> SourcePaths { get; set; }
        /// <summary>Receiving side only: where the verified files ended up in the cache.</summary>
        public List<string> CachedPaths { get; set; }
        /// <summary>"lan" for a paired device on this network, "relay" for a Paxclip Server transfer.</summary>
        public string Transport { get; set; }
        /// <summary>
        /// Sending side, relay only: the content key protected with the current user's DPAPI key, so a
        /// pull request minutes later can seal chunks without keeping a raw key in a JSON file.
        /// </summary>
        public string ProtectedContentKey { get; set; }

        public FileTransferClipRecord()
        {
            Version = 1;
            ClipId = string.Empty;
            SourceDeviceId = string.Empty;
            SourceDeviceName = string.Empty;
            TransferMode = FileTransferClipMeta.ModeOnDemand;
            ChunkSize = FileTransferProtocol.DefaultChunkSize;
            State = StateWaitingDownload;
            ErrorMessage = string.Empty;
            MetaJson = string.Empty;
            SourcePaths = new Dictionary<int, string>();
            CachedPaths = new List<string>();
            Transport = TransportLan;
            ProtectedContentKey = string.Empty;
        }

        public FileTransferClipMeta Meta()
        {
            if (string.IsNullOrEmpty(MetaJson)) return null;
            string error;
            return FileTransferClipMeta.FromJson(MetaJson, out error);
        }

        public string SourcePathFor(int entryIndex)
        {
            string path;
            return SourcePaths != null && SourcePaths.TryGetValue(entryIndex, out path) ? path : null;
        }

        public bool IsExpired(long nowUnixMs)
        {
            return ExpiresUnixMs > 0 && nowUnixMs >= ExpiresUnixMs;
        }
    }

    /// <summary>
    /// The announced-clip ledger. One file per device: the sender records what it offered from which
    /// local file, the receiver records what it was told and where the bytes landed. It is separate
    /// from .clipdb and from the transfer task folders, so nothing about the existing formats changes.
    /// </summary>
    internal sealed class FileTransferClipStore
    {
        private const int MaximumRecords = 500;
        private readonly object sync = new object();
        private readonly string path;
        private readonly bool keepSourcePaths;
        private readonly Dictionary<string, FileTransferClipRecord> records =
            new Dictionary<string, FileTransferClipRecord>(StringComparer.OrdinalIgnoreCase);

        public FileTransferClipStore(string filePath, bool keepSourcePaths)
        {
            if (string.IsNullOrWhiteSpace(filePath)) throw new ArgumentException("A clip ledger path is required.", "filePath");
            path = filePath;
            this.keepSourcePaths = keepSourcePaths;
            Load();
        }

        public void Load()
        {
            lock (sync)
            {
                records.Clear();
                if (!File.Exists(path)) return;
                try
                {
                    var text = File.ReadAllText(path, Encoding.UTF8);
                    var root = FileTransferJson.ParseObject(text);
                    var items = FileTransferJson.GetArray(root, "clips");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var record = FromJson(item);
                        if (record == null || string.IsNullOrEmpty(record.ClipId)) continue;
                        records[record.ClipId] = record;
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                    records.Clear();
                }
            }
        }

        public void Save()
        {
            lock (sync)
            {
                var list = new List<object>();
                foreach (var record in Ordered())
                {
                    list.Add(ToJson(record));
                }
                var root = FileTransferJson.NewObject();
                root["version"] = 1;
                root["clips"] = list;
                var directory = Path.GetDirectoryName(path);
                if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
                var temporary = path + ".tmp";
                File.WriteAllText(temporary, FileTransferJson.Write(root), new UTF8Encoding(false));
                if (File.Exists(path)) File.Delete(path);
                File.Move(temporary, path);
            }
        }

        private IEnumerable<FileTransferClipRecord> Ordered()
        {
            var items = records.Values.ToList();
            items.Sort(delegate(FileTransferClipRecord left, FileTransferClipRecord right)
            {
                return right.CreatedUnixMs.CompareTo(left.CreatedUnixMs);
            });
            return items;
        }

        public FileTransferClipRecord Find(string clipId)
        {
            if (string.IsNullOrEmpty(clipId)) return null;
            lock (sync)
            {
                FileTransferClipRecord record;
                return records.TryGetValue(clipId, out record) ? record : null;
            }
        }

        public List<FileTransferClipRecord> Snapshot()
        {
            lock (sync)
            {
                return Ordered().ToList();
            }
        }

        public void Upsert(FileTransferClipRecord record)
        {
            if (record == null || string.IsNullOrEmpty(record.ClipId)) return;
            lock (sync)
            {
                if (!keepSourcePaths) record.SourcePaths = new Dictionary<int, string>();
                record.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                records[record.ClipId] = record;
                if (records.Count > MaximumRecords)
                {
                    var oldest = Ordered().ToList().GetRange(MaximumRecords, records.Count - MaximumRecords);
                    for (var index = 0; index < oldest.Count; index++) records.Remove(oldest[index].ClipId);
                }
            }
        }

        public bool Remove(string clipId)
        {
            if (string.IsNullOrEmpty(clipId)) return false;
            lock (sync)
            {
                return records.Remove(clipId);
            }
        }

        /// <summary>Marks every clip past its lifetime as expired and forgets the source paths.</summary>
        public int Expire(long nowUnixMs)
        {
            var changed = 0;
            lock (sync)
            {
                foreach (var record in records.Values.ToList())
                {
                    if (record.IsExpired(nowUnixMs) &&
                        !string.Equals(record.State, FileTransferClipRecord.StateExpired, StringComparison.Ordinal))
                    {
                        record.State = FileTransferClipRecord.StateExpired;
                        record.SourcePaths = new Dictionary<int, string>();
                        changed++;
                    }
                }
            }
            return changed;
        }

        public static FileTransferClipRecord FromMeta(FileTransferClipMeta meta, string sourceDeviceName, string state)
        {
            var record = new FileTransferClipRecord();
            record.ClipId = meta.ClipId;
            record.SourceDeviceId = meta.SourceDeviceId;
            record.SourceDeviceName = sourceDeviceName ?? string.Empty;
            record.TransferMode = meta.TransferMode;
            record.ChunkSize = meta.ChunkSize;
            record.TotalFiles = meta.TotalFiles;
            record.TotalBytes = meta.TotalBytes;
            record.CreatedUnixMs = meta.CreatedUnixMs;
            record.ExpiresUnixMs = meta.ExpiresUnixMs;
            record.State = state;
            record.MetaJson = meta.ToJson();
            return record;
        }

        private IDictionary<string, object> ToJson(FileTransferClipRecord record)
        {
            var map = FileTransferJson.NewObject();
            map["version"] = record.Version;
            map["clip_id"] = record.ClipId;
            map["source_device_id"] = record.SourceDeviceId;
            map["source_device_name"] = record.SourceDeviceName;
            map["transfer_mode"] = record.TransferMode;
            map["chunk_size"] = record.ChunkSize;
            map["total_files"] = record.TotalFiles;
            map["total_bytes"] = record.TotalBytes;
            map["created_unix_ms"] = record.CreatedUnixMs;
            map["expires_unix_ms"] = record.ExpiresUnixMs;
            map["state"] = record.State;
            map["error"] = record.ErrorMessage ?? string.Empty;
            map["updated_unix_ms"] = record.UpdatedUnixMs;
            map["meta"] = record.MetaJson ?? string.Empty;
            if (keepSourcePaths)
            {
                var sources = FileTransferJson.NewObject();
                foreach (var pair in record.SourcePaths ?? new Dictionary<int, string>())
                {
                    sources[pair.Key.ToString()] = pair.Value;
                }
                map["sources"] = sources;
            }
            var cached = new List<object>();
            foreach (var path in record.CachedPaths ?? new List<string>())
            {
                cached.Add(path);
            }
            map["cached_paths"] = cached;
            map["transport"] = string.IsNullOrEmpty(record.Transport) ? FileTransferClipRecord.TransportLan : record.Transport;
            if (!string.IsNullOrEmpty(record.ProtectedContentKey))
            {
                map["protected_content_key"] = record.ProtectedContentKey;
            }
            return map;
        }

        private static FileTransferClipRecord FromJson(IDictionary<string, object> source)
        {
            try
            {
                var record = new FileTransferClipRecord();
                record.Version = FileTransferJson.GetInt(source, "version", 1);
                record.ClipId = FileTransferJson.GetString(source, "clip_id", string.Empty);
                record.SourceDeviceId = FileTransferJson.GetString(source, "source_device_id", string.Empty);
                record.SourceDeviceName = FileTransferJson.GetString(source, "source_device_name", string.Empty);
                record.TransferMode = FileTransferJson.GetString(source, "transfer_mode", FileTransferClipMeta.ModeOnDemand);
                record.ChunkSize = FileTransferJson.GetInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize);
                record.TotalFiles = FileTransferJson.GetInt(source, "total_files", 0);
                record.TotalBytes = FileTransferJson.GetLong(source, "total_bytes", 0);
                record.CreatedUnixMs = FileTransferJson.GetLong(source, "created_unix_ms", 0);
                record.ExpiresUnixMs = FileTransferJson.GetLong(source, "expires_unix_ms", 0);
                record.State = FileTransferJson.GetString(source, "state", FileTransferClipRecord.StateWaitingDownload);
                record.ErrorMessage = FileTransferJson.GetString(source, "error", string.Empty);
                record.UpdatedUnixMs = FileTransferJson.GetLong(source, "updated_unix_ms", 0);
                record.MetaJson = FileTransferJson.GetString(source, "meta", string.Empty);
                object sources;
                if (source.TryGetValue("sources", out sources) && sources is IDictionary<string, object>)
                {
                    var table = (IDictionary<string, object>)sources;
                    foreach (var pair in table)
                    {
                        int index;
                        if (!int.TryParse(pair.Key, out index)) continue;
                        var value = pair.Value as string;
                        if (!string.IsNullOrEmpty(value)) record.SourcePaths[index] = value;
                    }
                }
                record.Transport = FileTransferJson.GetString(source, "transport", FileTransferClipRecord.TransportLan);
                record.ProtectedContentKey = FileTransferJson.GetString(source, "protected_content_key", string.Empty);
                var cached = FileTransferJson.GetArray(source, "cached_paths");
                for (var index = 0; index < cached.Count; index++)
                {
                    var value = cached[index] as string;
                    if (!string.IsNullOrEmpty(value)) record.CachedPaths.Add(value);
                }
                return record;
            }
            catch (InvalidDataException)
            {
                return null;
            }
        }
    }
}