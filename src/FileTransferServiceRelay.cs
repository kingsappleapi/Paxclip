using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    /// <summary>Result of a relay publish or download, in the shape the UI needs.</summary>
    internal sealed class FileTransferRelayOperation
    {
        public bool Succeeded { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public string ClipId { get; set; }
        public List<string> Files { get; set; }
        public List<string> Devices { get; set; }

        public FileTransferRelayOperation()
        {
            Reason = string.Empty;
            Message = string.Empty;
            ClipId = string.Empty;
            Files = new List<string>();
            Devices = new List<string>();
        }

        public static FileTransferRelayOperation Failure(string reason, string message)
        {
            return new FileTransferRelayOperation { Reason = reason, Message = message };
        }
    }

    /// <summary>
    /// The relay transport of the file clipboard (M1.3). It shares the policy, the clip metadata and
    /// the cache with the LAN path; only the wire changes, so a clip announced over Paxclip Server is
    /// validated, downloaded and verified by exactly the same rules as one announced next door.
    /// </summary>
    internal sealed partial class FileTransferService
    {
        private const string RelayContentKeyEntropy = "Clipman.FileTransfer.RelayContentKey.v1";

        /// <summary>True when the relay is switched on and a server address and token are configured.</summary>
        public bool RelayAvailable
        {
            get
            {
                if (RelayClient() == null) return false;
                var store = trust;
                return store != null && store.RelayTargets().Count > 0;
            }
        }

        private FileTransferRelayClient RelayClient()
        {
            var local = identity;
            if (local == null) return null;
            return FileTransferRelayClient.Create(settings, local.DeviceId);
        }

        /// <summary>
        /// Announces a selection through Paxclip Server and, for a small clip, uploads its sealed
        /// chunks right away. Nothing leaves this machine in a form the server can read.
        /// </summary>
        public FileTransferRelayOperation PublishViaRelay(IList<string> paths)
        {
            var client = RelayClient();
            if (client == null)
            {
                return FileTransferRelayOperation.Failure("relay_disabled",
                    "Turn on the Paxclip Server relay and configure a server first.");
            }
            var store = trust;
            var targets = store == null ? new List<FileTransferPairedDevice>() : store.RelayTargets();
            if (targets.Count == 0)
            {
                return FileTransferRelayOperation.Failure("no_relay_target",
                    "No paired device has a relay key yet. Pair the device again on this version of Paxclip.");
            }
            var local = identity;
            var rules = FileTransferFilterRules.FromSettings(settings);
            var clipId = FileTransferCrypto.Hex(NewClipId());
            string error;
            var meta = BuildClipMeta(clipId, local == null ? string.Empty : local.DeviceId, paths, rules,
                Math.Max(1, settings.FileTransferRelayTtlHours) * 3600000L, out error);
            if (meta == null)
            {
                return FileTransferRelayOperation.Failure("selection_invalid", error);
            }

            FileTransferRelayEnvelopeBuild built;
            try
            {
                built = FileTransferRelayEnvelope.Build(meta, FileTransferRelayEnvelope.RandomContentKey(),
                    targets, local == null ? string.Empty : local.DeviceId, settings.FileTransferRelayTtlHours);
            }
            catch (InvalidOperationException ex)
            {
                return FileTransferRelayOperation.Failure("no_relay_key", ex.Message);
            }

            var published = client.Publish(built.Json);
            if (!published.Succeeded)
            {
                client.Dispose();
                return FileTransferRelayOperation.Failure(published.Reason, published.Message);
            }

            var operation = new FileTransferRelayOperation
            {
                ClipId = meta.ClipId,
                Succeeded = true
            };
            foreach (var device in built.Targets) operation.Devices.Add(device.Name);

            var record = FileTransferClipStore.FromMeta(meta, local == null ? string.Empty : local.Name,
                FileTransferClipRecord.StateWaitingDownload);
            record.Transport = FileTransferClipRecord.TransportRelay;
            record.ProtectedContentKey = ProtectContentKey(built.ContentKey);
            for (var index = 0; index < paths.Count; index++) record.SourcePaths[index] = paths[index];
            var outboxStore = outbox;
            if (outboxStore != null)
            {
                outboxStore.Upsert(record);
                try
                {
                    outboxStore.Save();
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    if (log != null) log("Paxclip could not record a relayed clip.", ex);
                }
            }

            // A small clip is sealed and uploaded now, so the other device can fetch it whenever it
            // next polls. A large one waits for pull_requested and is sealed chunk by chunk then.
            if (string.Equals(meta.TransferMode, FileTransferClipMeta.ModeAutoCache, StringComparison.Ordinal))
            {
                var upload = UploadRelayChunks(client, meta, built.ContentKey, paths);
                if (!upload.Succeeded)
                {
                    record.State = FileTransferClipRecord.StateFailed;
                    record.ErrorMessage = upload.Message;
                    if (outboxStore != null) outboxStore.Upsert(record);
                    operation.Succeeded = false;
                    operation.Reason = upload.Reason;
                    operation.Message = upload.Message;
                }
            }
            client.Dispose();
            OnChanged();
            return operation;
        }

        /// <summary>
        /// Polls the relay once. Envelopes become inbox entries in the waiting-download state, pull
        /// requests are answered by uploading the chunks the other device asked for, and
        /// acknowledgements are folded back into the local ledger.
        /// </summary>
        public int PollRelay(int waitSeconds, out List<string> messages)
        {
            messages = new List<string>();
            var client = RelayClient();
            if (client == null) return settings.FileTransferRelayCursor;
            try
            {
                var poll = client.GetEvents(settings.FileTransferRelayCursor, waitSeconds);
                if (!poll.Succeeded)
                {
                    if (log != null) log("Paxclip relay poll failed: " + poll.Reason + " " + poll.Message, null);
                    return settings.FileTransferRelayCursor;
                }
                int cursor;
                var events = FileTransferRelayClient.ParseEvents(poll.Body, out cursor);
                settings.FileTransferRelayCursor = cursor;
                foreach (var item in events)
                {
                    HandleRelayEvent(client, item, messages);
                }
                return cursor;
            }
            finally
            {
                client.Dispose();
            }
        }

        private void HandleRelayEvent(FileTransferRelayClient client, FileTransferRelayEvent item, List<string> messages)
        {
            var local = identity;
            if (local == null || item == null) return;
            if (string.Equals(item.Kind, "envelope", StringComparison.Ordinal))
            {
                var key = FileTransferEcKey.FromCertificate(local.Certificate, true);
                FileTransferClipMeta meta;
                byte[] contentKey;
                string reason;
                string message;
                if (!FileTransferRelayEnvelope.TryOpen(item.EnvelopeB64, key, local.DeviceId, out meta, out contentKey,
                    out reason, out message))
                {
                    if (log != null) log("Paxclip could not open a relayed clip: " + reason + " " + message, null);
                    messages.Add(message);
                    return;
                }
                var sender = trust == null ? null : trust.FindById(item.SenderDeviceId);
                var record = FileTransferClipStore.FromMeta(meta, sender == null ? item.SenderDeviceId : sender.Name,
                    FileTransferClipRecord.StateWaitingDownload);
                record.Transport = FileTransferClipRecord.TransportRelay;
                record.ProtectedContentKey = ProtectContentKey(contentKey);
                var inboxStore = inbox;
                if (inboxStore != null)
                {
                    inboxStore.Upsert(record);
                    try
                    {
                        inboxStore.Save();
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                        if (log != null) log("Paxclip could not record a relayed clip in the inbox.", ex);
                    }
                }
                messages.Add(meta.Files.Count + " file(s) are waiting for download from " +
                    (sender == null ? "another device" : sender.Name) + ".");
                OnChanged();
                return;
            }
            if (string.Equals(item.Kind, "pull_requested", StringComparison.Ordinal))
            {
                UploadRequestedRelayChunks(client, item.TransferId, messages);
                return;
            }
            if (string.Equals(item.Kind, "cleared", StringComparison.Ordinal))
            {
                var outboxStore = outbox;
                var record = outboxStore == null ? null : outboxStore.Find(item.TransferId);
                if (record != null)
                {
                    record.State = FileTransferClipRecord.StateCleaned;
                    record.ProtectedContentKey = string.Empty;
                    outboxStore.Upsert(record);
                    try { outboxStore.Save(); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                }
                OnChanged();
            }
        }

        /// <summary>Re-seals the announced clip after a pull request, so a large clip is only read then.</summary>
        private void UploadRequestedRelayChunks(FileTransferRelayClient client, string clipId, List<string> messages)
        {
            var outboxStore = outbox;
            var record = outboxStore == null ? null : outboxStore.Find(clipId);
            if (record == null)
            {
                messages.Add("A device asked for a clip this one no longer has.");
                return;
            }
            var meta = record.Meta();
            var contentKey = UnprotectContentKey(record.ProtectedContentKey);
            if (meta == null || contentKey == null)
            {
                record.State = FileTransferClipRecord.StateFailed;
                record.ErrorMessage = "The sealed key for this clip is no longer available on this device.";
                outboxStore.Upsert(record);
                messages.Add(record.ErrorMessage);
                return;
            }
            var paths = new List<string>();
            for (var index = 0; index < meta.Files.Count; index++)
            {
                var path = record.SourcePathFor(index);
                if (string.IsNullOrEmpty(path) || !File.Exists(path))
                {
                    record.State = FileTransferClipRecord.StateExpired;
                    outboxStore.Upsert(record);
                    messages.Add("A source file for this clip is no longer on disk, so it cannot be relayed.");
                    return;
                }
                paths.Add(path);
            }
            var upload = UploadRelayChunks(client, meta, contentKey, paths);
            if (!upload.Succeeded)
            {
                record.State = FileTransferClipRecord.StateFailed;
                record.ErrorMessage = upload.Message;
                outboxStore.Upsert(record);
                messages.Add(upload.Message);
                return;
            }
            record.State = FileTransferClipRecord.StateWaitingDownload;
            record.ErrorMessage = string.Empty;
            outboxStore.Upsert(record);
            OnChanged();
        }

        private FileTransferRelayOperation UploadRelayChunks(FileTransferRelayClient client, FileTransferClipMeta meta,
            byte[] contentKey, IList<string> paths)
        {
            var chunkSize = meta.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : meta.ChunkSize;
            var buffer = new byte[chunkSize];
            for (var entryIndex = 0; entryIndex < meta.Files.Count; entryIndex++)
            {
                var path = paths[entryIndex];
                var file = meta.Files[entryIndex];
                try
                {
                    using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                    {
                        var chunkIndex = 0;
                        while (true)
                        {
                            var read = ReadBlock(input, buffer);
                            if (read <= 0)
                            {
                                // An empty file still needs one chunk so the receiver can create it.
                                if (file.Size == 0 && chunkIndex == 0)
                                {
                                    var emptySealed = FileTransferRelayEnvelope.SealChunk(contentKey, meta.ClipId,
                                        entryIndex, 0, new byte[0]);
                                    var emptyResult = client.UploadChunk(meta.ClipId, entryIndex, 0, emptySealed);
                                    if (!emptyResult.Succeeded)
                                    {
                                        return FileTransferRelayOperation.Failure(emptyResult.Reason, emptyResult.Message);
                                    }
                                }
                                break;
                            }
                            var plain = new byte[read];
                            Buffer.BlockCopy(buffer, 0, plain, 0, read);
                            var sealedBytes = FileTransferRelayEnvelope.SealChunk(contentKey, meta.ClipId,
                                entryIndex, chunkIndex, plain);
                            var result = client.UploadChunk(meta.ClipId, entryIndex, chunkIndex, sealedBytes);
                            if (!result.Succeeded)
                            {
                                return FileTransferRelayOperation.Failure(result.Reason, result.Message);
                            }
                            chunkIndex++;
                        }
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    return FileTransferRelayOperation.Failure("source_unreadable",
                        "A file could not be read while it was being relayed: " + ex.Message);
                }
            }
            var operation = new FileTransferRelayOperation { Succeeded = true, ClipId = meta.ClipId };
            return operation;
        }

        /// <summary>
        /// Downloads one relayed clip into the cache. Chunks are opened with the sealed content key,
        /// each file is checked against the announced SHA-256, and only then does it appear under its
        /// real name — the same contract the LAN pull path follows.
        /// </summary>
        public FileTransferRelayOperation DownloadViaRelay(string clipId)
        {
            var client = RelayClient();
            if (client == null)
            {
                return FileTransferRelayOperation.Failure("relay_disabled", "The Paxclip Server relay is switched off.");
            }
            try
            {
                var inboxStore = inbox;
                var record = inboxStore == null ? null : inboxStore.Find(clipId);
                if (record == null)
                {
                    return FileTransferRelayOperation.Failure("clip_missing", "This clip is not in the inbox any more.");
                }
                var meta = record.Meta();
                var contentKey = UnprotectContentKey(record.ProtectedContentKey);
                if (meta == null || contentKey == null)
                {
                    return FileTransferRelayOperation.Failure("clip_invalid",
                        "The sealed key for this clip is no longer available on this device.");
                }
                var askForChunks = client.RequestPull(meta.ClipId);
                if (!askForChunks.Succeeded && !string.Equals(askForChunks.Reason, "relay_not_found", StringComparison.Ordinal))
                {
                    if (log != null) log("Paxclip relay pull request failed: " + askForChunks.Reason, null);
                }

                var cacheStore = cache;
                var target = new FileTransferPullTarget(cacheStore, meta, LimitsFor(settings),
                    record.SourceDeviceId, record.SourceDeviceName);
                string reason;
                string message;
                if (!target.Prepare(out reason, out message))
                {
                    return FileTransferRelayOperation.Failure(reason, message);
                }
                record.State = FileTransferClipRecord.StateTransferring;
                inboxStore.Upsert(record);

                for (var entryIndex = 0; entryIndex < meta.Files.Count; entryIndex++)
                {
                    var file = meta.Files[entryIndex];
                    var chunkCount = target.ChunkCount(entryIndex);
                    for (var chunkIndex = 0; chunkIndex < chunkCount; chunkIndex++)
                    {
                        byte[] sealedBytes = null;
                        var fetched = FetchChunkWithWait(client, meta.ClipId, entryIndex, chunkIndex, out sealedBytes);
                        if (!fetched.Succeeded)
                        {
                            target.Fail(fetched.Reason, fetched.Message);
                            return FailRecord(inboxStore, record, fetched.Reason, fetched.Message);
                        }
                        byte[] plain;
                        if (!FileTransferRelayEnvelope.TryOpenChunk(contentKey, meta.ClipId, entryIndex, chunkIndex,
                            sealedBytes, out plain))
                        {
                            target.Fail("chunk_auth_failed", "chunk_auth_failed");
                            return FailRecord(inboxStore, record, "chunk_auth_failed",
                                "A relayed chunk failed its authentication check.");
                        }
                        byte[] digest;
                        using (var sha = SHA256.Create())
                        {
                            digest = sha.ComputeHash(plain);
                        }
                        if (!target.TryWrite(entryIndex, chunkIndex, plain, digest, out reason, out message))
                        {
                            return FailRecord(inboxStore, record, reason, message);
                        }
                    }
                    if (!target.TryCommit(entryIndex, file.Sha256, out reason, out message))
                    {
                        return FailRecord(inboxStore, record, reason, message);
                    }
                }

                List<string> files;
                if (!target.TryFinish(out files, out reason, out message))
                {
                    return FailRecord(inboxStore, record, reason, message);
                }
                var ack = client.Acknowledge(meta.ClipId, "completed");
                record.State = FileTransferClipRecord.StateCached;
                record.CachedPaths = new List<string>(files);
                record.ErrorMessage = string.Empty;
                record.ProtectedContentKey = string.Empty;
                inboxStore.Upsert(record);
                try { inboxStore.Save(); } catch (IOException) { } catch (UnauthorizedAccessException) { }
                cacheStore.ProtectAll(files, DateTime.UtcNow.Add(cacheStore.Retention));
                if (!ack.Succeeded && log != null)
                {
                    log("Paxclip could not acknowledge a relayed clip: " + ack.Reason, null);
                }
                var operation = new FileTransferRelayOperation { Succeeded = true, ClipId = meta.ClipId };
                operation.Files.AddRange(files);
                OnChanged();
                return operation;
            }
            finally
            {
                client.Dispose();
            }
        }

        /// <summary>
        /// Fetches one chunk, waiting briefly for an on-demand sender to upload it. A relayed clip is
        /// announced before its bytes exist, so the first requests legitimately come back empty.
        /// </summary>
        private static FileTransferRelayResult FetchChunkWithWait(FileTransferRelayClient client, string clipId,
            int entryIndex, int chunkIndex, out byte[] data)
        {
            var attempts = 3;
            FileTransferRelayResult result = null;
            for (var attempt = 0; attempt < attempts; attempt++)
            {
                result = client.DownloadChunk(clipId, entryIndex, chunkIndex, out data);
                if (result.Succeeded) return result;
                if (!string.Equals(result.Reason, "relay_not_found", StringComparison.Ordinal)) return result;
                System.Threading.Thread.Sleep(700 * (attempt + 1));
            }
            data = null;
            return result;
        }

        private FileTransferRelayOperation FailRecord(FileTransferClipStore store, FileTransferClipRecord record,
            string reason, string message)
        {
            record.State = FileTransferClipRecord.StateFailed;
            record.ErrorMessage = message;
            store.Upsert(record);
            try { store.Save(); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            OnChanged();
            return FileTransferRelayOperation.Failure(reason, message);
        }

        /// <summary>
        /// The content key is only ever stored protected by the current Windows user, so a copied JSON
        /// file cannot decrypt anything (ADR-0005).
        /// </summary>
        private static string ProtectContentKey(byte[] contentKey)
        {
            if (contentKey == null) return string.Empty;
            try
            {
                var entropy = Encoding.UTF8.GetBytes(RelayContentKeyEntropy);
                var protectedBytes = ProtectedData.Protect(contentKey, entropy, DataProtectionScope.CurrentUser);
                return Convert.ToBase64String(protectedBytes);
            }
            catch (CryptographicException)
            {
                return string.Empty;
            }
        }

        private static byte[] UnprotectContentKey(string value)
        {
            if (string.IsNullOrEmpty(value)) return null;
            try
            {
                var entropy = Encoding.UTF8.GetBytes(RelayContentKeyEntropy);
                var bytes = ProtectedData.Unprotect(Convert.FromBase64String(value), entropy,
                    DataProtectionScope.CurrentUser);
                return bytes != null && bytes.Length == FileTransferCrypto.KeyBytes ? bytes : null;
            }
            catch (Exception ex)
            {
                if (!(ex is CryptographicException || ex is FormatException)) throw;
                return null;
            }
        }

        private static byte[] NewClipId()
        {
            var bytes = new byte[16];
            using (var random = RandomNumberGenerator.Create())
            {
                random.GetBytes(bytes);
            }
            return bytes;
        }

        private static int ReadBlock(Stream input, byte[] buffer)
        {
            var total = 0;
            while (total < buffer.Length)
            {
                var read = input.Read(buffer, total, buffer.Length - total);
                if (read <= 0) break;
                total += read;
            }
            return total;
        }
    }}
