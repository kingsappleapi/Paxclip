using System;
using System.Collections.Generic;
using System.IO;

namespace Clipman
{
    /// <summary>
    /// The receiving side of one pulled clip: part files under the cache, per-chunk digests, and one
    /// whole-file check before a file is renamed into place. Its state file is the same one the cache
    /// cleaner reads, so a finished pull is cleaned up on the normal schedule.
    /// </summary>
    internal sealed class FileTransferPullTarget
    {
        private const string PartSuffix = ".clipvault-part";
        private readonly object sync = new object();
        private readonly FileTransferCache cache;
        private readonly FileTransferClipMeta meta;
        private readonly FileTransferLimits limits;
        private readonly FileTransferTaskRecord record;
        private readonly Dictionary<int, string> finalPaths = new Dictionary<int, string>();

        public string TaskFolder { get; private set; }
        public long BytesReceived { get; private set; }
        public int ChunkSize { get; private set; }
        public string State { get; private set; }

        public FileTransferPullTarget(FileTransferCache cache, FileTransferClipMeta meta, FileTransferLimits limits,
            string peerDeviceId, string peerName)
        {
            if (cache == null) throw new ArgumentNullException("cache");
            if (meta == null) throw new ArgumentNullException("meta");
            this.cache = cache;
            this.meta = meta;
            this.limits = limits ?? FileTransferLimits.Default();
            ChunkSize = meta.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : meta.ChunkSize;
            record = new FileTransferTaskRecord();
            record.TransferId = meta.ClipId;
            record.Direction = FileTransferTaskRecord.DirectionReceive;
            record.State = FileTransferStates.Created;
            record.ManifestJson = meta.ToJson();
            record.TotalBytes = meta.TotalBytes;
            record.RootName = meta.Files.Count > 0 ? meta.Files[0].RelativeName : string.Empty;
            record.PeerDeviceId = peerDeviceId ?? string.Empty;
            record.PeerName = peerName ?? string.Empty;
            TaskFolder = string.Empty;
            State = record.State;
        }

        public int ChunkCount(int entryIndex)
        {
            var file = meta.Files[entryIndex];
            if (file.Size <= 0) return 1;
            return (int)((file.Size + ChunkSize - 1) / ChunkSize);
        }

        public bool Prepare(out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                string validateReason;
                string validateMessage;
                if (!meta.TryValidate(limits, FileTransferProtocol.NowUnixMs(), out validateReason, out validateMessage))
                {
                    reason = validateReason;
                    message = validateMessage;
                    return false;
                }
                if (!cache.HasSpaceFor(meta.TotalBytes, out message))
                {
                    reason = "no_disk_space";
                    return false;
                }
                try
                {
                    TaskFolder = cache.TaskFolder(meta.ClipId);
                    if (!Directory.Exists(TaskFolder))
                    {
                        TaskFolder = cache.CreateTaskFolder(meta.ClipId);
                    }
                    record.State = FileTransferStates.Accepted;
                    State = record.State;
                    FileTransferTaskStore.Save(TaskFolder, record);
                    return true;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PathTooLongException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    reason = "cache_unavailable";
                    message = Localization.T("Paxclip could not prepare its receive folder: ") + ex.Message;
                    return false;
                }
            }
        }

        /// <summary>Chunks that are still missing, taken from the part file on disk.</summary>
        public List<int> MissingChunks(int entryIndex)
        {
            lock (sync)
            {
                var missing = new List<int>();
                var total = ChunkCount(entryIndex);
                var present = new HashSet<int>(record.ReceivedChunks(entryIndex));
                var part = PartPathFor(entryIndex);
                if (File.Exists(part))
                {
                    var length = new FileInfo(part).Length;
                    var complete = (int)(length / ChunkSize);
                    for (var chunk = 0; chunk < complete && chunk < total; chunk++) present.Add(chunk);
                }
                for (var chunk = 0; chunk < total; chunk++)
                {
                    if (!present.Contains(chunk)) missing.Add(chunk);
                }
                return missing;
            }
        }

        public bool TryWrite(int entryIndex, int chunkIndex, byte[] data, byte[] digest, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                if (entryIndex < 0 || entryIndex >= meta.Files.Count)
                {
                    reason = "entry_out_of_range";
                    message = Localization.T("The sending device sent a file that is not in the clip.");
                    return false;
                }
                var file = meta.Files[entryIndex];
                var total = ChunkCount(entryIndex);
                if (chunkIndex < 0 || chunkIndex >= total)
                {
                    reason = "chunk_out_of_range";
                    message = Localization.T("The sending device sent an unusable chunk number.");
                    return false;
                }
                var expected = (int)Math.Min(ChunkSize, file.Size - (long)chunkIndex * ChunkSize);
                if (file.Size <= 0) expected = 0;
                if (data == null || data.Length != expected)
                {
                    reason = "chunk_length_mismatch";
                    message = Localization.T("A downloaded chunk did not match the announced size.");
                    return false;
                }
                var actual = FileTransferHashing.HashBytes(data, 0, data.Length);
                if (digest == null || !FileTransferHashing.ConstantTimeEquals(actual, digest))
                {
                    reason = "chunk_digest_mismatch";
                    message = Localization.T("A downloaded chunk failed its integrity check and was rejected.");
                    return false;
                }
                try
                {
                    var part = PartPathFor(entryIndex);
                    var folder = Path.GetDirectoryName(part);
                    if (!string.IsNullOrEmpty(folder)) Directory.CreateDirectory(folder);
                    var offset = (long)chunkIndex * ChunkSize;
                    using (var stream = new FileStream(part, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
                    {
                        if (stream.Length < offset) stream.SetLength(offset);
                        stream.Seek(offset, SeekOrigin.Begin);
                        stream.Write(data, 0, data.Length);
                        stream.Flush();
                    }
                    if (!record.ReceivedChunks(entryIndex).Contains(chunkIndex))
                    {
                        record.MarkChunk(entryIndex, chunkIndex);
                        BytesReceived += data.Length;
                        record.BytesReceived = BytesReceived;
                    }
                    record.State = FileTransferStates.Transferring;
                    State = record.State;
                    FileTransferTaskStore.Save(TaskFolder, record);
                    return true;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PathTooLongException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    reason = "cache_write_failed";
                    message = Localization.T("Paxclip could not write a downloaded file: ") + ex.Message;
                    return false;
                }
            }
        }

        /// <summary>
        /// Compares the whole file with the digest the sender reported, then renames it. The rename is
        /// the only step that makes the bytes visible under their real name.
        /// </summary>
        public bool TryCommit(int entryIndex, string senderDigest, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                var file = meta.Files[entryIndex];
                try
                {
                    var part = PartPathFor(entryIndex);
                    if (!File.Exists(part))
                    {
                        reason = "part_missing";
                        message = Localization.T("A downloaded file disappeared from the cache.");
                        return false;
                    }
                    long hashed;
                    var digest = FileTransferHashing.HashFileHex(part, out hashed);
                    if (hashed != file.Size)
                    {
                        reason = "file_digest_mismatch";
                        message = Localization.T("A downloaded file did not match its announced size.");
                        DeletePart(part);
                        return false;
                    }
                    if (string.IsNullOrEmpty(senderDigest) || !string.Equals(digest, senderDigest, StringComparison.Ordinal))
                    {
                        reason = "file_digest_mismatch";
                        message = Localization.T("A downloaded file failed its integrity check and was not cached.");
                        DeletePart(part);
                        return false;
                    }
                    if (file.HasHash && !string.Equals(digest, file.Sha256, StringComparison.Ordinal))
                    {
                        reason = "file_digest_mismatch";
                        message = Localization.T("A downloaded file does not match the digest in the clip.");
                        DeletePart(part);
                        return false;
                    }
                    var final = FinalPathFor(entryIndex);
                    if (File.Exists(final))
                    {
                        reason = "destination_exists";
                        message = Localization.T("A downloaded file already existed in the cache.");
                        return false;
                    }
                    // Identical bytes are stored once: the file becomes (or links to) the blob for its
                    // digest, so the cache does not grow with duplicates.
                    string ignoredPath;
                    string blobReason;
                    if (!cache.Blobs.TryAdopt(digest, file.Size, part, meta.ClipId, out ignoredPath, out blobReason))
                    {
                        if (File.Exists(part) == false)
                        {
                            reason = blobReason;
                            message = Localization.T("Paxclip could not store the downloaded file.");
                            return false;
                        }
                    }
                    File.Move(part, final);
                    ApplyModifiedTime(final, file.ModifiedUnixMs);
                    finalPaths[entryIndex] = final;
                    var entryKey = file.EntryIndex.ToString();
                    if (!record.CompletedEntries.Contains(entryKey)) record.CompletedEntries.Add(entryKey);
                    record.ResetEntry(entryIndex);
                    FileTransferTaskStore.Save(TaskFolder, record);
                    return true;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PathTooLongException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    reason = "commit_failed";
                    message = Localization.T("Paxclip could not finish a downloaded file: ") + ex.Message;
                    return false;
                }
            }
        }

        public bool TryFinish(out List<string> paths, out string reason, out string message)
        {
            paths = new List<string>();
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                for (var index = 0; index < meta.Files.Count; index++)
                {
                    var final = FinalPathFor(index);
                    if (!File.Exists(final))
                    {
                        reason = "entry_not_verified";
                        message = Localization.T("Not every downloaded file passed its integrity check.");
                        return false;
                    }
                    paths.Add(final);
                }
                record.PublishPaths = new List<string>(paths);
                record.State = FileTransferStates.Completed;
                State = record.State;
                FileTransferTaskStore.Save(TaskFolder, record);
                return true;
            }
        }

        public void Fail(string reason, string message)
        {
            lock (sync)
            {
                record.State = FileTransferStates.Failed;
                record.ErrorReason = reason ?? string.Empty;
                record.ErrorMessage = message ?? string.Empty;
                State = record.State;
                SaveQuietly();
            }
        }

        public void Cancel()
        {
            lock (sync)
            {
                record.State = FileTransferStates.Cancelled;
                State = record.State;
                SaveQuietly();
            }
        }

        private void SaveQuietly()
        {
            if (string.IsNullOrEmpty(TaskFolder)) return;
            try
            {
                FileTransferTaskStore.Save(TaskFolder, record);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
        }

        private string PartPathFor(int entryIndex)
        {
            return FinalPathFor(entryIndex) + PartSuffix;
        }

        private string FinalPathFor(int entryIndex)
        {
            string final;
            if (finalPaths.TryGetValue(entryIndex, out final)) return final;
            return Resolve(entryIndex);
        }

        private string Resolve(int entryIndex)
        {
            var file = meta.Files[entryIndex];
            string reason;
            string full;
            if (!FileTransferPathPolicy.TryCombine(TaskFolder, file.RelativeName, out full, out reason))
            {
                throw new InvalidDataException("A downloaded file name could not be resolved: " + reason);
            }
            string guard;
            if (!FileTransferPathPolicy.TryGuardExistingPath(TaskFolder, full, out guard))
            {
                throw new InvalidDataException("A downloaded file name would have left the cache folder.");
            }
            return full;
        }

        private static void ApplyModifiedTime(string path, long unixMs)
        {
            if (unixMs <= 0) return;
            try
            {
                var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
                var when = epoch.AddMilliseconds(unixMs);
                if (when > DateTime.UtcNow.AddDays(2)) return;
                File.SetLastWriteTimeUtc(path, when);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentOutOfRangeException)) throw;
            }
        }

        private static void DeletePart(string path)
        {
            try
            {
                if (File.Exists(path)) File.Delete(path);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
        }
    }
}