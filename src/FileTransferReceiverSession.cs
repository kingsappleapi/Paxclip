using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Security;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// The receiving half of a transfer. It answers the sender's manifest with the chunks it already
    /// has, acknowledges each verified chunk, verifies each whole file, and only then reports
    /// VERIFYING and COMPLETED. Nothing is published to the clipboard here; the caller does that
    /// after this returns.
    /// </summary>
    internal static class FileTransferReceiverSession
    {
        public static FileTransferSessionResult Receive(SslStream stream, FileTransferHello hello,
            FileTransferIdentity identity, FileTransferTrustStore trust, FileTransferCache cache,
            FileTransferLimits limits, Func<bool> cancelled, Action<FileTransferProgress> progress)
        {
            var result = new FileTransferSessionResult();
            result.PeerDeviceId = hello == null ? string.Empty : hello.DeviceId;
            result.PeerName = hello == null ? string.Empty : hello.DeviceName;
            result.TlsVersion = FileTransferTls.DescribeNegotiated(stream);
            if (hello == null)
            {
                result.Reason = "hello_missing";
                result.Message = Localization.T("The other device did not identify itself.");
                return result;
            }

            FileTransferReceiver receiver = null;
            try
            {
                var manifestFrame = FileTransferFrames.Read(stream);
                if (manifestFrame == null || manifestFrame.Type != FileTransferFrames.Manifest)
                {
                    FileTransferSession.WriteError(stream, "manifest_missing", "The other device did not send a file list.");
                    result.Reason = "manifest_missing";
                    result.Message = "The other device did not send a file list.";
                    return result;
                }
                string manifestError;
                var manifest = FileTransferManifest.FromJson(manifestFrame.PayloadText, out manifestError);
                if (manifest == null)
                {
                    FileTransferSession.WriteError(stream, "manifest_invalid",
                        Localization.T("The file list could not be read: ") + manifestError);
                    result.Reason = "manifest_invalid";
                    result.Message = Localization.T("The file list could not be read: ") + manifestError;
                    return result;
                }
                result.Manifest = manifest;
                result.State = FileTransferTaskState.ManifestSent;

                if (!string.IsNullOrEmpty(manifest.SourceDeviceId) && !string.IsNullOrEmpty(hello.DeviceId) &&
                    !string.Equals(manifest.SourceDeviceId, hello.DeviceId, StringComparison.OrdinalIgnoreCase))
                {
                    FileTransferSession.WriteError(stream, "device_mismatch",
                        Localization.T("The file list was signed by a different device than the one connected."));
                    result.Reason = "device_mismatch";
                    result.Message = "The file list did not come from the device that connected.";
                    return result;
                }

                string reason;
                string message;
                if (!manifest.TryValidate(limits, false, out reason, out message))
                {
                    FileTransferSession.WriteError(stream, reason, message);
                    result.Reason = reason;
                    result.Message = message;
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                receiver = new FileTransferReceiver(cache, manifest, limits, hello.DeviceId, hello.DeviceName);
                var resuming = cache.TaskExists(manifest.TransferId);
                if (resuming)
                {
                    if (!receiver.Resume(cache.TaskFolder(manifest.TransferId), out reason, out message))
                    {
                        FileTransferSession.WriteError(stream, reason, message);
                        result.Reason = reason;
                        result.Message = message;
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                }
                else if (!receiver.Prepare(out reason, out message))
                {
                    FileTransferSession.WriteError(stream, reason, message);
                    result.Reason = reason;
                    result.Message = message;
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }
                result.Receiver = receiver;
                result.State = FileTransferTaskState.Accepted;

                var projection = new FileTransferTaskRecord();
                projection.TransferId = manifest.TransferId;
                projection.State = FileTransferStates.Accepted;

                var accept = FileTransferJson.NewObject();
                accept["accepted"] = true;
                accept["transfer_id"] = manifest.TransferId;
                accept["protocol"] = FileTransferProtocol.ProtocolId;
                var receivedList = new List<object>();
                for (var index = 0; index < manifest.Entries.Count; index++)
                {
                    var chunks = receiver.ReceivedChunks(index);
                    if (chunks.Count == 0) continue;
                    var item = FileTransferJson.NewObject();
                    item["entry"] = index;
                    item["chunks"] = chunks;
                    receivedList.Add(item);
                }
                accept["received"] = receivedList;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.ManifestResult, FileTransferJson.Write(accept));
                FileTransferSession.WriteState(stream, manifest.TransferId, FileTransferTaskState.Accepted,
                    receiver.BytesReceived, string.Empty, string.Empty);

                var totalEntries = manifest.Entries.Count;
                var expectedFiles = 0;
                for (var index = 0; index < manifest.Entries.Count; index++)
                {
                    if (!manifest.Entries[index].IsDirectory) expectedFiles++;
                }
                var report = new FileTransferProgress
                {
                    BytesTransferred = receiver.BytesReceived,
                    TotalBytes = manifest.TotalBytes,
                    TotalEntries = totalEntries,
                    PeerName = result.PeerName,
                    Direction = FileTransferTaskRecord.DirectionReceive
                };

                receiver.BeginTransfer();
                if (expectedFiles == 0)
                {
                    var emptyReason = string.Empty;
                    var emptyMessage = string.Empty;
                    if (!Complete(stream, result, out emptyReason, out emptyMessage))
                    {
                        result.Reason = emptyReason;
                        result.Message = emptyMessage;
                        return result;
                    }
                    result.Succeeded = true;
                    return result;
                }

                while (true)
                {
                    if (cancelled != null && cancelled())
                    {
                        receiver.Cancel();
                        FileTransferSession.WriteState(stream, manifest.TransferId, FileTransferTaskState.Cancelled,
                            receiver.BytesReceived, "cancelled", "The transfer was cancelled.");
                        result.Cancelled = true;
                        result.Reason = "cancelled";
                        result.Message = "The transfer was cancelled.";
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }

                    var frame = FileTransferFrames.Read(stream);
                    if (frame == null)
                    {
                        result.Reason = "sender_disconnected";
                        result.Message = "The other device disconnected part way through the transfer.";
                        result.State = FileTransferTaskState.Paused;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.Ping)
                    {
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.Pong) continue;
                    if (frame.Type == FileTransferFrames.Cancel)
                    {
                        receiver.Cancel();
                        FileTransferSession.WriteState(stream, manifest.TransferId, FileTransferTaskState.Cancelled,
                            receiver.BytesReceived, "cancelled", "The other device cancelled the transfer.");
                        result.Cancelled = true;
                        result.Reason = "cancelled_by_peer";
                        result.Message = "The other device cancelled the transfer.";
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.ChunkRequest)
                    {
                        // This version pushes chunks; a pull request is refused rather than guessed at.
                        int ignoredEntry;
                        int ignoredChunk;
                        FileTransferFrames.TryReadChunkRequest(frame, out ignoredEntry, out ignoredChunk);
                        FileTransferSession.WriteError(stream, "pull_unsupported",
                            "This version of Paxclip receives files by push only.");
                        result.Reason = "pull_unsupported";
                        result.Message = "This version of Paxclip receives files by push only.";
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.ChunkData)
                    {
                        int entryIndex;
                        int chunkIndex;
                        byte[] digest;
                        byte[] data;
                        int length;
                        if (!FileTransferFrames.TryReadChunk(frame, out entryIndex, out chunkIndex, out digest, out data, out length))
                        {
                            FileTransferSession.WriteError(stream, "chunk_malformed", "A file chunk could not be read.");
                            result.Reason = "chunk_malformed";
                            result.Message = "A file chunk could not be read.";
                            result.State = FileTransferTaskState.Failed;
                            return result;
                        }
                        var ok = receiver.TryWriteChunk(entryIndex, chunkIndex, data, digest, out reason, out message);
                        var reply = FileTransferJson.NewObject();
                        reply["entry"] = entryIndex;
                        reply["chunk"] = chunkIndex;
                        reply["ok"] = ok;
                        if (!ok)
                        {
                            reply["reason"] = reason;
                            reply["message"] = message;
                        }
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.ChunkResult, FileTransferJson.Write(reply));
                        if (!ok)
                        {
                            receiver.Fail(reason, message);
                            FileTransferSession.WriteState(stream, manifest.TransferId, FileTransferTaskState.Failed,
                                receiver.BytesReceived, reason, message);
                            result.Reason = reason;
                            result.Message = message;
                            result.State = FileTransferTaskState.Failed;
                            return result;
                        }
                        report.BytesTransferred = receiver.BytesReceived;
                        report.CurrentEntry = manifest.Entries[entryIndex].RelativePath;
                        FileTransferSession.Report(progress, report);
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
                            FileTransferSession.WriteError(stream, "entry_malformed", "A file completion message could not be read.");
                            result.Reason = "entry_malformed";
                            result.Message = "A file completion message could not be read.";
                            result.State = FileTransferTaskState.Failed;
                            return result;
                        }
                        var entryIndex = FileTransferJson.GetInt(request, "entry", -1);
                        var ok = receiver.TryCompleteEntry(entryIndex, out reason, out message);
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.EntryComplete,
                            FileTransferSession.EntryCompleteJson(entryIndex, ok, reason, message));
                        if (!ok)
                        {
                            receiver.Fail(reason, message);
                            FileTransferSession.WriteState(stream, manifest.TransferId, FileTransferTaskState.Failed,
                                receiver.BytesReceived, reason, message);
                            result.Reason = reason;
                            result.Message = message;
                            result.State = FileTransferTaskState.Failed;
                            return result;
                        }
                        report.EntriesCompleted++;
                        report.BytesTransferred = receiver.BytesReceived;
                        FileTransferSession.Report(progress, report);
                        if (report.EntriesCompleted >= expectedFiles)
                        {
                            if (!Complete(stream, result, out reason, out message))
                            {
                                result.Reason = reason;
                                result.Message = message;
                                return result;
                            }
                            result.Succeeded = true;
                            result.State = FileTransferTaskState.Completed;
                            FileTransferSession.Report(progress, report);
                            return result;
                        }
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.TaskStateUpdate)
                    {
                        // The sender may report PAUSED or CANCELLED; nothing else changes state here.
                        continue;
                    }
                    FileTransferSession.WriteError(stream, "unexpected_frame", "The other device sent an unexpected message.");
                    result.Reason = "unexpected_frame";
                    result.Message = "The other device sent an unexpected message.";
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is System.Net.Sockets.SocketException ||
                      ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException || ex is InvalidDataException ||
                      ex is EndOfStreamException || ex is UnauthorizedAccessException ||
                      ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                if (receiver != null) receiver.Fail("connection_failed", Localization.T("The connection was lost: ") + ex.Message);
                FileTransferSession.WriteError(stream, "connection_failed", "The connection was lost.");
                result.Reason = "connection_failed";
                result.Message = Localization.T("The connection was lost: ") + ex.Message;
                result.State = FileTransferTaskState.Failed;
                return result;
            }
        }

        /// <summary>
        /// Called after the loop above has verified every entry. VERIFYING is reported first so a
        /// client can never observe COMPLETED before the files were checked.
        /// </summary>
        public static bool Complete(SslStream stream, FileTransferSessionResult result, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (result == null || result.Receiver == null) return false;
            var receiver = result.Receiver;
            FileTransferSession.WriteState(stream, result.Manifest.TransferId, FileTransferTaskState.Verifying,
                receiver.BytesReceived, string.Empty, string.Empty);
            result.State = FileTransferTaskState.Verifying;
            List<string> publish;
            if (!receiver.TryFinish(out publish, out reason, out message))
            {
                receiver.Fail(reason, message);
                FileTransferSession.WriteState(stream, result.Manifest.TransferId, FileTransferTaskState.Failed,
                    receiver.BytesReceived, reason, message);
                result.Reason = reason;
                result.Message = message;
                result.State = FileTransferTaskState.Failed;
                return false;
            }
            result.PublishPaths = publish;
            result.State = FileTransferTaskState.Completed;
            FileTransferSession.WriteState(stream, result.Manifest.TransferId, FileTransferTaskState.Completed,
                receiver.BytesReceived, string.Empty, string.Empty);
            return true;
        }
    }
}