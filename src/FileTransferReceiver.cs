using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Clipman
{
    /// <summary>
    /// Receives one manifest into the cache. Chunks are written at their protocol offset into a
    /// ".clipvault-part" file, each chunk is checked against the sender's SHA-256 before it is
    /// accepted, and a file only becomes visible under its real name after the whole-file hash
    /// matches. That ordering is what keeps a half-written file out of the clipboard.
    /// </summary>
    internal sealed class FileTransferReceiver
    {
        private const string PartSuffix = ".clipvault-part";
        private const int PersistEveryChunks = 32;

        private readonly object sync = new object();
        private readonly FileTransferCache cache;
        private readonly FileTransferLimits limits;
        private readonly FileTransferTaskRecord record;
        private int chunksSincePersist;

        public FileTransferManifest Manifest { get; private set; }
        public string TaskFolder { get; private set; }
        public string State { get; private set; }
        public string ErrorReason { get; private set; }
        public string ErrorMessage { get; private set; }
        public long BytesReceived { get; private set; }

        public FileTransferReceiver(FileTransferCache cache, FileTransferManifest manifest, FileTransferLimits limits,
            string peerDeviceId, string peerName)
        {
            if (cache == null) throw new ArgumentNullException("cache");
            if (manifest == null) throw new ArgumentNullException("manifest");
            this.cache = cache;
            this.limits = limits ?? FileTransferLimits.Default();
            Manifest = manifest;
            record = new FileTransferTaskRecord();
            record.TransferId = manifest.TransferId;
            record.Direction = FileTransferTaskRecord.DirectionReceive;
            record.State = FileTransferStates.Created;
            record.ManifestJson = manifest.ToJson();
            record.TotalBytes = manifest.TotalBytes;
            record.RootName = manifest.RootName;
            record.PeerDeviceId = peerDeviceId ?? string.Empty;
            record.PeerName = peerName ?? string.Empty;
            State = record.State;
            TaskFolder = string.Empty;
            ErrorReason = string.Empty;
            ErrorMessage = string.Empty;
        }

        /// <summary>
        /// Reserves the task folder, checks disk space, creates folders and loads any previous
        /// partial state so the sender only has to resend missing chunks.
        /// </summary>
        public bool Prepare(out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                try
                {
                    string validateReason;
                    string validateMessage;
                    if (!Manifest.TryValidate(limits, false, out validateReason, out validateMessage))
                    {
                        reason = validateReason;
                        message = validateMessage;
                        return false;
                    }
                    if (!cache.HasSpaceFor(Manifest.TotalBytes, out message))
                    {
                        reason = "no_disk_space";
                        record.State = FileTransferStates.Failed;
                        record.ErrorReason = reason;
                        record.ErrorMessage = message;
                        return false;
                    }

                    TaskFolder = cache.CreateTaskFolder(Manifest.TransferId);
                    var destination = Manifest.DestinationFor(TaskFolder);
                    Directory.CreateDirectory(destination);

                    var created = CreateDirectoryEntries(destination, out reason, out message);
                    if (!created) return false;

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
                    message = Localization.T("Paxclip could not create its receive folder: ") + ex.Message;
                    record.State = FileTransferStates.Failed;
                    record.ErrorReason = reason;
                    record.ErrorMessage = message;
                    return false;
                }
            }
        }

        /// <summary>Re-opens an existing partial receive after a restart or reconnect.</summary>
        public bool Resume(string existingFolder, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                var saved = FileTransferTaskStore.Load(existingFolder);
                if (saved == null || !string.Equals(saved.TransferId, Manifest.TransferId, StringComparison.Ordinal))
                {
                    reason = "resume_state_missing";
                    message = Localization.T("The partial transfer could not be resumed.");
                    return false;
                }
                TaskFolder = existingFolder;

                // The bytes on disk decide what still has to be sent. The state file is only a hint,
                // so a crash between a chunk write and a state save cannot lose or invent progress.
                var fromDisk = new Dictionary<int, List<int>>();
                for (var index = 0; index < Manifest.Entries.Count; index++)
                {
                    var entry = Manifest.Entries[index];
                    if (entry.IsDirectory) continue;
                    var part = PartPathFor(entry);
                    if (!File.Exists(part)) continue;
                    var length = new FileInfo(part).Length;
                    if (length > entry.Size)
                    {
                        TryDelete(part);
                        continue;
                    }
                    var total = Manifest.ChunkCount(entry);
                    var size = Manifest.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : Manifest.ChunkSize;
                    var complete = length >= entry.Size ? total : (int)(length / size);
                    if (complete <= 0) continue;
                    var chunks = new List<int>(complete);
                    for (var chunk = 0; chunk < complete && chunk < total; chunk++) chunks.Add(chunk);
                    fromDisk[index] = chunks;
                }

                record.Received = fromDisk;
                var keptEntries = new List<string>();
                foreach (var entryId in saved.CompletedEntries)
                {
                    keptEntries.Add(entryId);
                }
                record.CompletedEntries = keptEntries;
                record.PublishPaths = saved.PublishPaths;

                var receivedBytes = 0L;
                foreach (var pair in fromDisk)
                {
                    var entry = Manifest.Entries[pair.Key];
                    for (var index = 0; index < pair.Value.Count; index++)
                    {
                        receivedBytes += Manifest.ChunkLength(entry, pair.Value[index]);
                    }
                }
                BytesReceived = receivedBytes;
                record.BytesReceived = receivedBytes;
                State = FileTransferStates.Transferring;
                record.State = State;
                record.ErrorReason = string.Empty;
                record.ErrorMessage = string.Empty;
                FileTransferTaskStore.Save(TaskFolder, record);
                return true;
            }
        }

        public void BeginTransfer()
        {
            lock (sync)
            {
                State = FileTransferStates.Transferring;
                record.State = State;
            }
        }

        public List<int> ReceivedChunks(int entryIndex)
        {
            lock (sync)
            {
                return record.ReceivedChunks(entryIndex);
            }
        }

        public int EntryCount
        {
            get { return Manifest.Entries.Count; }
        }

        /// <summary>
        /// Accepts one chunk. The digest must match the bytes exactly and the offset must be inside
        /// the declared file size, so a modified or truncated chunk never reaches the disk.
        /// </summary>
        public bool TryWriteChunk(int entryIndex, int chunkIndex, byte[] data, byte[] digest,
            out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                if (entryIndex < 0 || entryIndex >= Manifest.Entries.Count)
                {
                    reason = "entry_out_of_range";
                    message = Localization.T("The sending device asked for a file that is not in its list.");
                    return false;
                }
                var entry = Manifest.Entries[entryIndex];
                if (entry.IsDirectory)
                {
                    reason = "chunk_for_directory";
                    message = Localization.T("The sending device sent data for a folder.");
                    return false;
                }
                var chunkCount = Manifest.ChunkCount(entry);
                if (chunkIndex < 0 || chunkIndex >= chunkCount)
                {
                    reason = "chunk_out_of_range";
                    message = Localization.T("The sending device sent an unusable chunk number.");
                    return false;
                }
                var expected = Manifest.ChunkLength(entry, chunkIndex);
                if (data == null || data.Length != expected)
                {
                    reason = "chunk_length_mismatch";
                    message = Localization.T("A file chunk did not match the size in the file list.");
                    return false;
                }
                var actual = FileTransferHashing.HashBytes(data, 0, data.Length);
                if (digest == null || !FileTransferHashing.ConstantTimeEquals(actual, digest))
                {
                    reason = "chunk_digest_mismatch";
                    message = Localization.T("A file chunk failed its integrity check and was rejected.");
                    return false;
                }
                if (record.CompletedEntries.Contains(entry.EntryId))
                {
                    // A duplicate for a finished entry is harmless; acknowledge without writing.
                    return true;
                }

                try
                {
                    var part = PartPathFor(entry);
                    Directory.CreateDirectory(Path.GetDirectoryName(part));
                    var offset = (long)chunkIndex * Manifest.ChunkSize;
                    using (var stream = new FileStream(part, FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
                    {
                        if (stream.Length < offset) stream.SetLength(offset);
                        stream.Seek(offset, SeekOrigin.Begin);
                        stream.Write(data, 0, data.Length);
                        stream.Flush();
                    }
                    var already = record.ReceivedChunks(entryIndex);
                    if (!already.Contains(chunkIndex))
                    {
                        record.MarkChunk(entryIndex, chunkIndex);
                        BytesReceived += data.Length;
                        record.BytesReceived = BytesReceived;
                    }
                    chunksSincePersist++;
                    if (chunksSincePersist >= PersistEveryChunks)
                    {
                        chunksSincePersist = 0;
                        FileTransferTaskStore.Save(TaskFolder, record);
                    }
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
                    message = Localization.T("Paxclip could not write a received file: ") + ex.Message;
                    return false;
                }
            }
        }

        /// <summary>
        /// Verifies the whole file and only then renames it to its final name. Returns false with a
        /// user-facing message when the file does not match the manifest.
        /// </summary>
        public bool TryCompleteEntry(int entryIndex, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                if (entryIndex < 0 || entryIndex >= Manifest.Entries.Count)
                {
                    reason = "entry_out_of_range";
                    message = Localization.T("The sending device finished a file that is not in its list.");
                    return false;
                }
                var entry = Manifest.Entries[entryIndex];
                if (entry.IsDirectory) return true;

                var expectedChunks = Manifest.ChunkCount(entry);
                var chunks = record.ReceivedChunks(entryIndex);
                if (chunks.Count < expectedChunks)
                {
                    reason = "chunks_missing";
                    message = Localization.T("A file finished before all of its chunks arrived.");
                    return false;
                }
                try
                {
                    var part = PartPathFor(entry);
                    if (!File.Exists(part))
                    {
                        reason = "part_missing";
                        message = Localization.T("A received file disappeared from the cache.");
                        return false;
                    }
                    long hashed;
                    var hash = FileTransferHashing.HashFileHex(part, out hashed);
                    if (hashed != entry.Size || !string.Equals(hash, entry.Sha256, StringComparison.Ordinal))
                    {
                        reason = "file_digest_mismatch";
                        message = Localization.T("A received file failed its integrity check and was not placed on the clipboard.");
                        TryDelete(part);
                        record.ResetEntry(entryIndex);
                        return false;
                    }

                    string finalPath;
                    string pathReason;
                    var destination = Manifest.DestinationFor(TaskFolder);
                    if (!Manifest.TryResolveDestination(destination, entry, out finalPath, out pathReason))
                    {
                        reason = pathReason;
                        message = Localization.T("A received file name was refused.");
                        return false;
                    }
                    var guardReason = string.Empty;
                    if (!FileTransferPathPolicy.TryGuardExistingPath(destination, finalPath, out guardReason))
                    {
                        reason = guardReason;
                        message = Localization.T("A received path would have left the cache folder.");
                        return false;
                    }
                    Directory.CreateDirectory(Path.GetDirectoryName(finalPath));
                    if (File.Exists(finalPath) || Directory.Exists(finalPath))
                    {
                        reason = "destination_exists";
                        message = Localization.T("A received file already existed in the cache.");
                        return false;
                    }
                    // The verified file joins the content-addressed pool, so a second clip with the
                    // same bytes only adds a link instead of another copy.
                    string ignoredPath;
                    string blobReason;
                    cache.Blobs.TryAdopt(hash, entry.Size, part, Manifest.TransferId, out ignoredPath, out blobReason);
                    File.Move(part, finalPath);
                    ApplyModifiedTime(finalPath, entry.ModifiedTime);
                    if (!record.CompletedEntries.Contains(entry.EntryId))
                    {
                        record.CompletedEntries.Add(entry.EntryId);
                    }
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
                    message = Localization.T("Paxclip could not finish a received file: ") + ex.Message;
                    return false;
                }
            }
        }

        /// <summary>Final all-files check and publication list; called before COMPLETED.</summary>
        public bool TryFinish(out List<string> publishPaths, out string reason, out string message)
        {
            publishPaths = new List<string>();
            reason = string.Empty;
            message = string.Empty;
            lock (sync)
            {
                for (var index = 0; index < Manifest.Entries.Count; index++)
                {
                    var entry = Manifest.Entries[index];
                    if (entry.IsDirectory) continue;
                    if (!record.CompletedEntries.Contains(entry.EntryId))
                    {
                        reason = "entry_not_verified";
                        message = Localization.T("Not every received file passed its integrity check.");
                        return false;
                    }
                }

                var destination = Manifest.DestinationFor(TaskFolder);
                if (string.Equals(Manifest.Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal))
                {
                    if (Directory.Exists(destination)) publishPaths.Add(destination);
                }
                else
                {
                    var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                    for (var index = 0; index < Manifest.Entries.Count; index++)
                    {
                        var entry = Manifest.Entries[index];
                        var top = entry.RelativePath.Split('/')[0];
                        if (!names.Add(top)) continue;
                        var candidate = Path.Combine(destination, top);
                        if (Directory.Exists(candidate) || File.Exists(candidate)) publishPaths.Add(candidate);
                    }
                }
                if (publishPaths.Count == 0)
                {
                    reason = "nothing_to_publish";
                    message = Localization.T("The received files could not be found in the cache.");
                    return false;
                }

                record.PublishPaths = new List<string>(publishPaths);
                record.State = FileTransferStates.Completed;
                record.Received = record.Received;
                record.BytesReceived = BytesReceived;
                State = record.State;
                FileTransferTaskStore.Save(TaskFolder, record);
                return true;
            }
        }

        public void MarkClipboardReady()
        {
            lock (sync)
            {
                State = FileTransferStates.ClipboardReady;
                record.State = State;
                FileTransferTaskStore.Save(TaskFolder, record);
            }
        }

        public void Fail(string reason, string message)
        {
            lock (sync)
            {
                State = FileTransferStates.Failed;
                ErrorReason = reason ?? string.Empty;
                ErrorMessage = message ?? string.Empty;
                record.State = State;
                record.ErrorReason = ErrorReason;
                record.ErrorMessage = ErrorMessage;
                if (!string.IsNullOrEmpty(TaskFolder))
                {
                    try
                    {
                        FileTransferTaskStore.Save(TaskFolder, record);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
            }
        }

        public void Cancel()
        {
            lock (sync)
            {
                if (State == FileTransferStates.Completed || State == FileTransferStates.ClipboardReady) return;
                State = FileTransferStates.Cancelled;
                record.State = State;
                if (!string.IsNullOrEmpty(TaskFolder))
                {
                    try
                    {
                        FileTransferTaskStore.Save(TaskFolder, record);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
            }
        }

        private bool CreateDirectoryEntries(string destination, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            for (var index = 0; index < Manifest.Entries.Count; index++)
            {
                var entry = Manifest.Entries[index];
                if (!entry.IsDirectory) continue;
                string path;
                if (!Manifest.TryResolveDestination(destination, entry, out path, out reason))
                {
                    if (string.Equals(Manifest.Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal) &&
                        string.Equals(entry.RelativePath, Manifest.RootName, StringComparison.Ordinal))
                    {
                        continue;
                    }
                    message = Localization.T("A received folder name was refused.");
                    return false;
                }
                var guardReason = string.Empty;
                if (!FileTransferPathPolicy.TryGuardExistingPath(destination, path, out guardReason))
                {
                    reason = guardReason;
                    message = Localization.T("A received folder would have left the cache folder.");
                    return false;
                }
                Directory.CreateDirectory(path);
            }
            return true;
        }

        private string PartPathFor(FileTransferEntry entry)
        {
            string finalPath;
            string reason;
            var destination = Manifest.DestinationFor(TaskFolder);
            if (!Manifest.TryResolveDestination(destination, entry, out finalPath, out reason))
            {
                throw new InvalidDataException("A cached file path could not be resolved: " + reason);
            }
            return finalPath + PartSuffix;
        }

        private static long SumChunkBytes(FileTransferEntry entry, List<int> chunks)
        {
            var size = entry.Size;
            var chunk = FileTransferProtocol.DefaultChunkSize;
            var total = 0L;
            for (var index = 0; index < chunks.Count; index++)
            {
                var offset = (long)chunks[index] * chunk;
                if (offset >= size) continue;
                total += Math.Min(chunk, size - offset);
            }
            return total;
        }

        private long MinBytesForChunks(FileTransferEntry entry, List<int> chunks)
        {
            var size = Manifest.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : Manifest.ChunkSize;
            var chunkCount = Manifest.ChunkCount(entry);
            var maxChunk = -1;
            for (var index = 0; index < chunks.Count; index++)
            {
                if (chunks[index] > maxChunk && chunks[index] < chunkCount) maxChunk = chunks[index];
            }
            if (maxChunk < 0) return 0;
            return Math.Min(entry.Size, (long)(maxChunk + 1) * size);
        }

        private static void ApplyModifiedTime(string path, long unixSeconds)
        {
            if (unixSeconds <= 0) return;
            try
            {
                var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
                var value = epoch.AddSeconds(unixSeconds);
                if (value > DateTime.UtcNow.AddDays(2)) return;
                File.SetLastWriteTimeUtc(path, value);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentOutOfRangeException)) throw;
            }
        }

        private static void TryDelete(string path)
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