using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Durable per-transfer state. It keeps the manifest and the set of verified chunks so an
    /// interrupted transfer resumes instead of starting over, and it records the paths that were
    /// published to the clipboard so retention never deletes something still in use.
    /// </summary>
    internal sealed class FileTransferTaskRecord
    {
        public const string DirectionSend = "send";
        public const string DirectionReceive = "receive";
        public const int CurrentVersion = 1;

        public int Version { get; set; }
        public string TransferId { get; set; }
        public string Direction { get; set; }
        public string State { get; set; }
        public string ManifestJson { get; set; }
        public Dictionary<int, List<int>> Received { get; set; }
        public List<string> CompletedEntries { get; set; }
        public List<string> PublishPaths { get; set; }
        public long BytesReceived { get; set; }
        public long TotalBytes { get; set; }
        public string PeerDeviceId { get; set; }
        public string PeerName { get; set; }
        public string RootName { get; set; }
        public DateTime CreatedUtc { get; set; }
        public DateTime UpdatedUtc { get; set; }
        public string ErrorReason { get; set; }
        public string ErrorMessage { get; set; }

        public FileTransferTaskRecord()
        {
            Version = CurrentVersion;
            TransferId = string.Empty;
            Direction = DirectionReceive;
            State = FileTransferStates.Created;
            ManifestJson = string.Empty;
            Received = new Dictionary<int, List<int>>();
            CompletedEntries = new List<string>();
            PublishPaths = new List<string>();
            PeerDeviceId = string.Empty;
            PeerName = string.Empty;
            RootName = string.Empty;
            CreatedUtc = DateTime.UtcNow;
            UpdatedUtc = CreatedUtc;
            ErrorReason = string.Empty;
            ErrorMessage = string.Empty;
        }

        public bool IsFinished
        {
            get
            {
                FileTransferTaskState parsed;
                return FileTransferStates.TryParse(State, out parsed) && FileTransferStates.IsTerminal(parsed);
            }
        }

        public void Touch()
        {
            UpdatedUtc = DateTime.UtcNow;
        }

        public List<int> ReceivedChunks(int entryIndex)
        {
            List<int> chunks;
            if (Received != null && Received.TryGetValue(entryIndex, out chunks) && chunks != null)
            {
                return chunks;
            }
            return new List<int>();
        }

        public void MarkChunk(int entryIndex, int chunkIndex)
        {
            if (Received == null) Received = new Dictionary<int, List<int>>();
            List<int> chunks;
            if (!Received.TryGetValue(entryIndex, out chunks) || chunks == null)
            {
                chunks = new List<int>();
                Received[entryIndex] = chunks;
            }
            if (!chunks.Contains(chunkIndex)) chunks.Add(chunkIndex);
        }

        public void ResetEntry(int entryIndex)
        {
            if (Received != null) Received.Remove(entryIndex);
        }

        public bool IsEntryComplete(int entryIndex, int expectedChunks)
        {
            if (expectedChunks <= 0) return true;
            return ReceivedChunks(entryIndex).Count >= expectedChunks;
        }
    }

    internal static class FileTransferTaskStore
    {
        private const string StateFileName = "transfer-state.json";

        public static string StatePath(string folder)
        {
            return Path.Combine(folder, StateFileName);
        }

        public static FileTransferTaskRecord Load(string folder)
        {
            if (string.IsNullOrWhiteSpace(folder)) return null;
            var path = StatePath(folder);
            if (!File.Exists(path)) return null;
            try
            {
                return Decode(File.ReadAllText(path, Encoding.UTF8));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                return null;
            }
        }

        public static void Save(string folder, FileTransferTaskRecord record)
        {
            if (string.IsNullOrWhiteSpace(folder)) throw new ArgumentException("A task folder is required.", "folder");
            if (record == null) throw new ArgumentNullException("record");
            record.Touch();
            Directory.CreateDirectory(folder);
            var path = StatePath(folder);
            var temp = path + ".tmp";
            var bytes = Encoding.UTF8.GetBytes(Encode(record));
            using (var stream = new FileStream(temp, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes, 0, bytes.Length);
                stream.Flush();
            }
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
            }
            if (File.Exists(path)) File.Delete(path);
            File.Move(temp, path);
        }

        public static string Encode(FileTransferTaskRecord record)
        {
            var map = FileTransferJson.NewObject();
            map["version"] = record.Version;
            map["transfer_id"] = record.TransferId;
            map["direction"] = record.Direction;
            map["state"] = record.State;
            map["manifest"] = record.ManifestJson;
            map["bytes_received"] = record.BytesReceived;
            map["total_bytes"] = record.TotalBytes;
            map["peer_device_id"] = record.PeerDeviceId;
            map["peer_name"] = record.PeerName;
            map["root_name"] = record.RootName;
            map["created_unix_ms"] = ToUnixMs(record.CreatedUtc);
            map["updated_unix_ms"] = ToUnixMs(record.UpdatedUtc);
            map["error_reason"] = record.ErrorReason;
            map["error_message"] = record.ErrorMessage;

            var received = new List<object>();
            foreach (var pair in record.Received)
            {
                var item = FileTransferJson.NewObject();
                item["entry"] = pair.Key;
                item["chunks"] = pair.Value;
                received.Add(item);
            }
            map["received"] = received;
            map["completed_entries"] = record.CompletedEntries;
            map["publish_paths"] = record.PublishPaths;
            return FileTransferJson.Write(map);
        }

        public static FileTransferTaskRecord Decode(string json)
        {
            var source = FileTransferJson.ParseObject(json);
            var record = new FileTransferTaskRecord();
            record.Version = FileTransferJson.GetInt(source, "version", 1);
            record.TransferId = FileTransferJson.GetString(source, "transfer_id", string.Empty);
            record.Direction = FileTransferJson.GetString(source, "direction", FileTransferTaskRecord.DirectionReceive);
            record.State = FileTransferJson.GetString(source, "state", FileTransferStates.Created);
            record.ManifestJson = FileTransferJson.GetString(source, "manifest", string.Empty);
            record.BytesReceived = FileTransferJson.GetLong(source, "bytes_received", 0);
            record.TotalBytes = FileTransferJson.GetLong(source, "total_bytes", 0);
            record.PeerDeviceId = FileTransferJson.GetString(source, "peer_device_id", string.Empty);
            record.PeerName = FileTransferJson.GetString(source, "peer_name", string.Empty);
            record.RootName = FileTransferJson.GetString(source, "root_name", string.Empty);
            record.CreatedUtc = FromUnixMs(FileTransferJson.GetLong(source, "created_unix_ms", 0));
            record.UpdatedUtc = FromUnixMs(FileTransferJson.GetLong(source, "updated_unix_ms", 0));
            record.ErrorReason = FileTransferJson.GetString(source, "error_reason", string.Empty);
            record.ErrorMessage = FileTransferJson.GetString(source, "error_message", string.Empty);

            var received = FileTransferJson.GetArray(source, "received");
            for (var index = 0; index < received.Count; index++)
            {
                var item = received[index] as IDictionary<string, object>;
                if (item == null) continue;
                var entryIndex = FileTransferJson.GetInt(item, "entry", -1);
                if (entryIndex < 0) continue;
                var chunks = new List<int>();
                var values = FileTransferJson.GetArray(item, "chunks");
                for (var chunk = 0; chunk < values.Count; chunk++)
                {
                    if (values[chunk] is long)
                    {
                        chunks.Add((int)(long)values[chunk]);
                    }
                }
                record.Received[entryIndex] = chunks;
            }
            record.CompletedEntries = ReadStrings(source, "completed_entries");
            record.PublishPaths = ReadStrings(source, "publish_paths");
            if (record.CreatedUtc == default(DateTime)) record.CreatedUtc = DateTime.UtcNow;
            if (record.UpdatedUtc == default(DateTime)) record.UpdatedUtc = record.CreatedUtc;
            return record;
        }

        private static List<string> ReadStrings(IDictionary<string, object> source, string name)
        {
            var result = new List<string>();
            var values = FileTransferJson.GetArray(source, name);
            for (var index = 0; index < values.Count; index++)
            {
                var text = values[index] as string;
                if (!string.IsNullOrEmpty(text)) result.Add(text);
            }
            return result;
        }

        private static long ToUnixMs(DateTime value)
        {
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return (long)(value.ToUniversalTime() - epoch).TotalMilliseconds;
        }

        private static DateTime FromUnixMs(long value)
        {
            if (value <= 0) return default(DateTime);
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return epoch.AddMilliseconds(value);
        }

        /// <summary>Finds every task folder under a cache root, newest first.</summary>
        public static List<string> ListFolders(string incomingRoot)
        {
            var result = new List<string>();
            if (string.IsNullOrWhiteSpace(incomingRoot) || !Directory.Exists(incomingRoot)) return result;
            foreach (var folder in Directory.GetDirectories(incomingRoot))
            {
                result.Add(folder);
            }
            result.Sort(delegate(string left, string right)
            {
                return string.Compare(Path.GetFileName(right), Path.GetFileName(left), StringComparison.Ordinal);
            });
            return result;
        }
    }
}