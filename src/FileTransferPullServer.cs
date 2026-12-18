using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Serves an announced clip on the sending device. Only the chunks the receiver asks for are read
    /// from disk, the source is re-checked before every range, and the whole-file digest is reported
    /// once the receiver says it has every chunk (ADR-0004, ADR §3.4).
    /// </summary>
    internal static class FileTransferPullServer
    {
        public const string ModePull = "pull";

        public static FileTransferSessionResult Serve(Stream stream, FileTransferHello hello,
            FileTransferClipStore outbox, Action<string, Exception> log)
        {
            return Serve(stream, hello, outbox, null, log);
        }

        public static FileTransferSessionResult Serve(Stream stream, FileTransferHello hello,
            FileTransferClipStore outbox, FileTransferCutJournal cutJournal, Action<string, Exception> log)
        {
            var result = new FileTransferSessionResult();
            result.PeerDeviceId = hello == null ? string.Empty : hello.DeviceId;
            result.PeerName = hello == null ? string.Empty : hello.DeviceName;
            if (hello == null)
            {
                WriteState(stream, string.Empty, FileTransferTaskState.Failed, "hello_missing",
                    Localization.T("The other device did not identify itself."));
                result.Reason = "hello_missing";
                return result;
            }
            if (!string.Equals(hello.Mode, ModePull, StringComparison.Ordinal))
            {
                WriteState(stream, hello.TransferId, FileTransferTaskState.Failed, "mode_not_supported",
                    Localization.T("This device only serves announced clips in pull mode."));
                result.Reason = "mode_not_supported";
                return result;
            }

            var record = outbox == null ? null : outbox.Find(hello.TransferId);
            if (record == null)
            {
                WriteState(stream, hello.TransferId, FileTransferTaskState.Failed, "clip_unknown",
                    Localization.T("This device no longer offers that clip."));
                result.Reason = "clip_unknown";
                result.Message = Localization.T("This device no longer offers that clip.");
                return result;
            }
            if (record.IsExpired(FileTransferProtocol.NowUnixMs()))
            {
                WriteState(stream, hello.TransferId, FileTransferTaskState.Expired, "clip_expired",
                    Localization.T("That clip is past its lifetime."));
                result.Reason = "clip_expired";
                result.State = FileTransferTaskState.Expired;
                return result;
            }
            var meta = record.Meta();
            if (meta == null)
            {
                WriteState(stream, hello.TransferId, FileTransferTaskState.Failed, "clip_unreadable",
                    Localization.T("This device cannot read the announcement it stored."));
                result.Reason = "clip_unreadable";
                return result;
            }

            try
            {
                WriteState(stream, meta.ClipId, FileTransferTaskState.Transferring, string.Empty, string.Empty);
                var verified = new HashSet<int>();
                while (true)
                {
                    var frame = FileTransferFrames.Read(stream);
                    if (frame == null) break;
                    if (frame.Type == FileTransferFrames.Ping)
                    {
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.Cancel)
                    {
                        WriteState(stream, meta.ClipId, FileTransferTaskState.Cancelled, "cancelled_by_peer",
                            "The other device stopped the download.");
                        result.Cancelled = true;
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.ChunkRequest)
                    {
                        IDictionary<string, object> request;
                        string reason;
                        string message;
                        if (!TryReadPullRequest(frame, meta, out request, out reason, out message))
                        {
                            FileTransferSession.WriteError(stream, reason, message);
                            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, reason, message);
                            result.Reason = reason;
                            result.Message = message;
                            return result;
                        }
                        long bytes;
                        if (!ServeRange(stream, meta, record, request, out bytes, out reason, out message))
                        {
                            FileTransferSession.WriteError(stream, reason, message);
                            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, reason, message);
                            result.Reason = reason;
                            result.Message = message;
                            return result;
                        }
                        result.BytesTransferred += bytes;
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.EntryComplete)
                    {
                        IDictionary<string, object> request;
                        try
                        {
                            request = FileTransferJson.ParseObject(frame.PayloadText);
                        }
                        catch (InvalidDataException)
                        {
                            FileTransferSession.WriteError(stream, "entry_malformed",
                                "A file completion message could not be read.");
                            result.Reason = "entry_malformed";
                            return result;
                        }
                        var entryIndex = FileTransferJson.GetInt(request, "entry", -1);
                        if (entryIndex < 0 || entryIndex >= meta.Files.Count)
                        {
                            var refusal = FileTransferSession.EntryCompleteJson(entryIndex, false, "entry_out_of_range",
                                Localization.T("The other device finished a file that is not in the clip."));
                            FileTransferFrames.WriteJson(stream, FileTransferFrames.EntryComplete, refusal);
                            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, "entry_out_of_range", string.Empty);
                            result.Reason = "entry_out_of_range";
                            return result;
                        }
                        var source = record.SourcePathFor(entryIndex);
                        string why;
                        string detail;
                        var digest = VerifySource(meta, entryIndex, source, out why, out detail);
                        if (digest == null)
                        {
                            var refusal = FileTransferSession.EntryCompleteJson(entryIndex, false, why, detail);
                            FileTransferFrames.WriteJson(stream, FileTransferFrames.EntryComplete, refusal);
                            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, why, detail);
                            result.Reason = why;
                            result.Message = detail;
                            return result;
                        }
                        var confirmation = FileTransferJson.NewObject();
                        confirmation["entry"] = entryIndex;
                        confirmation["ok"] = true;
                        confirmation["sha256"] = digest;
                        confirmation["size"] = meta.Files[entryIndex].Size;
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.EntryComplete,
                            FileTransferJson.Write(confirmation));
                        verified.Add(entryIndex);
                        if (verified.Count >= meta.Files.Count)
                        {
                            result.Succeeded = true;
                            result.State = FileTransferTaskState.Completed;
                            WriteState(stream, meta.ClipId, FileTransferTaskState.Completed, string.Empty, string.Empty);
                            if (meta.IsCut)
                            {
                                CompleteCut(stream, meta, record, outbox, cutJournal, log, result);
                            }
                            return result;
                        }
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.TaskStateUpdate) continue;
                    FileTransferSession.WriteError(stream, "unexpected_frame", "The other device sent an unexpected message.");
                    result.Reason = "unexpected_frame";
                    result.Message = "The other device sent an unexpected message.";
                    return result;
                }
                result.Reason = "peer_closed";
                result.Message = Localization.T("The other device closed the connection before the clip finished.");
                result.State = FileTransferTaskState.Paused;
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is System.Net.Sockets.SocketException || ex is EndOfStreamException ||
                      ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException || ex is InvalidDataException ||
                      ex is UnauthorizedAccessException || ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                result.Reason = "connection_failed";
                result.Message = Localization.T("Serving the clip failed: ") + ex.Message;
                if (log != null) log("Paxclip could not serve an announced clip.", ex);
                return result;
            }
        }

        /// <summary>
        /// Reads one range request. The count is capped, so a single reply can never exceed the frozen
        /// 64-chunk window.
        /// </summary>
        internal static bool TryReadPullRequest(FileTransferFrame frame, FileTransferClipMeta meta,
            out IDictionary<string, object> request, out string reason, out string message)
        {
            request = null;
            reason = string.Empty;
            message = string.Empty;
            try
            {
                request = FileTransferJson.ParseObject(frame.PayloadText);
            }
            catch (InvalidDataException)
            {
                reason = "chunk_request_malformed";
                message = Localization.T("A download request could not be read.");
                return false;
            }
            var clipId = FileTransferJson.GetString(request, "transfer_id", string.Empty);
            if (!string.Equals(clipId, meta.ClipId, StringComparison.Ordinal))
            {
                reason = "clip_mismatch";
                message = Localization.T("A download request named a different clip.");
                return false;
            }
            var entryIndex = FileTransferJson.GetInt(request, "entry_index", -1);
            if (entryIndex < 0 || entryIndex >= meta.Files.Count)
            {
                reason = "entry_out_of_range";
                message = Localization.T("A download request named a file that is not in the clip.");
                return false;
            }
            var fromChunk = FileTransferJson.GetInt(request, "from_chunk", -1);
            var count = FileTransferJson.GetInt(request, "count", 0);
            if (fromChunk < 0 || count <= 0 || count > FileTransferProtocol.PullRequestMaximumChunks)
            {
                reason = "chunk_request_invalid";
                message = Localization.T("A download request asked for an unusable range.");
                return false;
            }
            return true;
        }

        private static bool ServeRange(Stream stream, FileTransferClipMeta meta, FileTransferClipRecord record,
            IDictionary<string, object> request, out long bytesSent, out string reason, out string message)
        {
            bytesSent = 0;
            reason = string.Empty;
            message = string.Empty;
            var entryIndex = FileTransferJson.GetInt(request, "entry_index", 0);
            var fromChunk = FileTransferJson.GetInt(request, "from_chunk", 0);
            var count = Math.Min(FileTransferJson.GetInt(request, "count", 1), FileTransferProtocol.PullRequestMaximumChunks);
            var file = meta.Files[entryIndex];
            var chunkSize = meta.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : meta.ChunkSize;
            var chunkCount = file.Size <= 0 ? 1 : (int)((file.Size + chunkSize - 1) / chunkSize);
            if (fromChunk >= chunkCount)
            {
                reason = "chunk_out_of_range";
                message = Localization.T("A download request asked for a chunk past the end of the file.");
                return false;
            }
            var source = record.SourcePathFor(entryIndex);
            if (string.IsNullOrEmpty(source) || !File.Exists(source))
            {
                reason = "source_missing";
                message = Localization.T("The file this clip offered is no longer on the sending device.");
                return false;
            }
            var info = new FileInfo(source);
            if (info.Length != file.Size)
            {
                reason = "source_changed";
                message = Localization.T("The file changed after this clip was announced, so the download was stopped.");
                return false;
            }
            if (IsModifiedTimeAwayFrom(file.ModifiedUnixMs, info.LastWriteTimeUtc))
            {
                reason = "source_changed";
                message = Localization.T("The file changed after this clip was announced, so the download was stopped.");
                return false;
            }

            var last = Math.Min(chunkCount - 1, fromChunk + count - 1);
            using (var sourceStream = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read,
                FileTransferHashing.BufferBytes, FileOptions.SequentialScan))
            {
                var buffer = new byte[chunkSize];
                for (var chunk = fromChunk; chunk <= last; chunk++)
                {
                    var offset = (long)chunk * chunkSize;
                    var length = (int)Math.Min(chunkSize, file.Size - offset);
                    sourceStream.Seek(offset, SeekOrigin.Begin);
                    var read = 0;
                    while (read < length)
                    {
                        var got = sourceStream.Read(buffer, read, length - read);
                        if (got <= 0) throw new EndOfStreamException("A source file ended before its announced size.");
                        read += got;
                    }
                    var digest = FileTransferHashing.HashBytes(buffer, 0, length);
                    FileTransferFrames.WriteChunk(stream, entryIndex, chunk, digest, buffer, length);
                    bytesSent += length;
                }
            }
            return true;
        }

        /// <summary>
        /// Re-checks the source and hashes it in one pass. A null return means the file changed or
        /// vanished, and the receiver must not keep what it downloaded.
        /// </summary>
        private static string VerifySource(FileTransferClipMeta meta, int entryIndex, string source,
            out string reason, out string detail)
        {
            reason = string.Empty;
            detail = string.Empty;
            var file = meta.Files[entryIndex];
            if (string.IsNullOrEmpty(source) || !File.Exists(source))
            {
                reason = "source_missing";
                detail = Localization.T("The file this clip offered is no longer on the sending device.");
                return null;
            }
            var info = new FileInfo(source);
            if (info.Length != file.Size || IsModifiedTimeAwayFrom(file.ModifiedUnixMs, info.LastWriteTimeUtc))
            {
                reason = "source_changed";
                detail = Localization.T("The file changed after this clip was announced, so the download was stopped.");
                return null;
            }
            long hashed;
            var digest = FileTransferHashing.HashFileHex(source, out hashed);
            if (hashed != file.Size)
            {
                reason = "source_changed";
                detail = Localization.T("The file changed while it was being read, so the download was stopped.");
                return null;
            }
            if (file.HasHash && !string.Equals(digest, file.Sha256, StringComparison.Ordinal))
            {
                reason = "source_changed";
                detail = Localization.T("The file no longer matches the digest in the clip.");
                return null;
            }
            return digest;
        }

        private static bool IsModifiedTimeAwayFrom(long announcedUnixMs, DateTime writeTimeUtc)
        {
            if (announcedUnixMs <= 0) return false;
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var announced = epoch.AddMilliseconds(announcedUnixMs);
            return Math.Abs((writeTimeUtc - announced).TotalSeconds) > 2;
        }

        /// <summary>
        /// Waits briefly for the receiver's FILE_CLIP_CUT_CONFIRM receipt (frame 28) on the same
        /// connection, verifies it, and only then moves the sources to the Recycle Bin (ADR-0009).
        /// A missing or refused receipt leaves every source file untouched.
        /// </summary>
        private static void CompleteCut(Stream stream, FileTransferClipMeta meta, FileTransferClipRecord record,
            FileTransferClipStore outbox, FileTransferCutJournal journal, Action<string, Exception> log,
            FileTransferSessionResult result)
        {
            var frame = ReadCutReceipt(stream, 10000);
            if (frame == null || frame.Type != FileTransferFrames.FileClipCutConfirm)
            {
                FailCut(stream, meta, record, outbox, result, "cut_not_confirmed",
                    Localization.T("The receiver did not confirm this Cut, so the source files were kept."), log);
                return;
            }
            string error;
            var confirmation = FileTransferCutConfirm.FromJson(frame.PayloadText, out error);
            if (confirmation == null)
            {
                FailCut(stream, meta, record, outbox, result, "cut_not_confirmed",
                    Localization.T("The Cut receipt could not be read, so the source files were kept."), log);
                return;
            }
            if (journal == null)
            {
                FailCut(stream, meta, record, outbox, result, "cut_not_confirmed",
                    Localization.T("Paxclip could not verify the Cut receipt, so the source files were kept."), log);
                return;
            }
            var outcome = journal.PerformCut(meta.ClipId, meta, record.SourcePaths, confirmation);
            if (outbox != null)
            {
                var stored = outbox.Find(meta.ClipId);
                if (stored != null)
                {
                    stored.State = outcome.Succeeded ? FileTransferClipRecord.StateCleaned : FileTransferClipRecord.StateFailed;
                    stored.ErrorMessage = outcome.Succeeded ? string.Empty : outcome.Message;
                    if (outcome.Succeeded) stored.SourcePaths.Clear();
                    try { outbox.Save(); }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                        if (log != null) log("Paxclip could not save the Cut outcome of a clip.", ex);
                    }
                }
            }
            if (outcome.Succeeded) return;
            result.Succeeded = false;
            result.State = FileTransferTaskState.Failed;
            result.Reason = outcome.Reason;
            result.Message = outcome.Message;
            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, outcome.Reason, outcome.Message);
            if (log != null) log("Cut did not delete the source files: " + outcome.Reason + " — " + outcome.Message, null);
        }

        private static void FailCut(Stream stream, FileTransferClipMeta meta, FileTransferClipRecord record,
            FileTransferClipStore outbox, FileTransferSessionResult result, string reason, string message,
            Action<string, Exception> log)
        {
            result.Succeeded = false;
            result.State = FileTransferTaskState.Failed;
            result.Reason = reason;
            result.Message = message;
            WriteState(stream, meta.ClipId, FileTransferTaskState.Failed, reason, message);
            if (outbox != null)
            {
                var stored = outbox.Find(meta.ClipId);
                if (stored != null)
                {
                    stored.State = FileTransferClipRecord.StateFailed;
                    stored.ErrorMessage = message;
                    try { outbox.Save(); }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
            }
            if (log != null) log("Cut kept the source files: " + reason + " — " + message, null);
        }

        private static FileTransferFrame ReadCutReceipt(Stream stream, int timeoutMilliseconds)
        {
            var previous = 0;
            var restoreTimeout = false;
            try
            {
                if (stream.CanTimeout)
                {
                    previous = stream.ReadTimeout;
                    stream.ReadTimeout = timeoutMilliseconds;
                    restoreTimeout = true;
                }
                while (true)
                {
                    var frame = FileTransferFrames.Read(stream);
                    if (frame == null) return null;
                    if (frame.Type == FileTransferFrames.Ping)
                    {
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.TaskStateUpdate) continue;
                    return frame;
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is EndOfStreamException || ex is InvalidDataException ||
                      ex is ObjectDisposedException || ex is InvalidOperationException ||
                      ex is System.Net.Sockets.SocketException))
                {
                    throw;
                }
                return null;
            }
            finally
            {
                if (restoreTimeout)
                {
                    try { stream.ReadTimeout = previous; } catch { }
                }
            }
        }

        private static void WriteState(Stream stream, string clipId, FileTransferTaskState state, string reason, string message)
        {
            try
            {
                FileTransferSession.WriteState(stream, clipId, state, 0, reason, message);
            }
            catch
            {
            }
        }
    }
}