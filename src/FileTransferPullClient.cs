using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Security;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Pulls an announced clip on the receiving device. Each range is requested explicitly, so a
    /// paused download resumes by asking for the chunks the part file still lacks, and nothing is
    /// placed under its real name until the whole-file digest matches what the sender reports.
    /// </summary>
    internal static class FileTransferPullClient
    {
        public static FileTransferPullResult Pull(FileTransferIdentity identity, FileTransferPairedDevice peer,
            FileTransferClipMeta meta, FileTransferCache cache, FileTransferLimits limits,
            Func<bool> cancelled, Action<FileTransferProgress> progress)
        {
            var result = new FileTransferPullResult();
            if (identity == null || peer == null || string.IsNullOrEmpty(peer.Address) || peer.Port <= 0)
            {
                result.Reason = "peer_unavailable";
                result.Message = Localization.T("The device that offered this clip is not reachable.");
                return result;
            }
            result.PeerName = peer.Name;
            var target = new FileTransferPullTarget(cache, meta, limits, peer.DeviceId, peer.Name);
            string reason;
            string message;
            if (!target.Prepare(out reason, out message))
            {
                result.Reason = reason;
                result.Message = message;
                return result;
            }
            result.TaskFolder = target.TaskFolder;

            System.Net.Sockets.TcpClient client = null;
            SslStream ssl = null;
            try
            {
                client = FileTransferSession.Connect(peer.Address, peer.Port, FileTransferSession.DefaultTimeoutMilliseconds);
                string observedPin;
                ssl = FileTransferSession.OpenTlsCapturing(client, identity, peer.CertificatePin, out observedPin);
                var hello = new FileTransferHello
                {
                    Protocol = FileTransferProtocol.ProtocolIdV3,
                    Mode = FileTransferPullServer.ModePull,
                    DeviceId = identity.DeviceId,
                    DeviceName = identity.Name,
                    TransferId = meta.ClipId
                };
                hello.Capabilities.AddRange(FileTransferProtocol.CapabilitiesV3());
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.Hello, hello.ToJson());

                var scratch = new FileTransferSessionResult();
                var ack = FileTransferSession.ReadControl(ssl, FileTransferFrames.HelloAck, scratch);
                if (ack == null)
                {
                    result.Reason = string.IsNullOrEmpty(scratch.Reason) ? "peer_closed" : scratch.Reason;
                    result.Message = "The other device closed the connection before answering.";
                    target.Fail(result.Reason, result.Message);
                    return result;
                }
                if (!FileTransferJson.GetBool(ack, "ok", false))
                {
                    result.Reason = FileTransferJson.GetString(ack, "reason", "hello_rejected");
                    result.Message = FileTransferJson.GetString(ack, "message", "The other device refused the download.");
                    target.Fail(result.Reason, result.Message);
                    return result;
                }

                var report = new FileTransferProgress
                {
                    TotalBytes = meta.TotalBytes,
                    TotalEntries = meta.TotalFiles,
                    PeerName = peer.Name,
                    Direction = FileTransferTaskRecord.DirectionReceive
                };

                for (var entryIndex = 0; entryIndex < meta.Files.Count; entryIndex++)
                {
                    var file = meta.Files[entryIndex];
                    while (true)
                    {
                        if (cancelled != null && cancelled())
                        {
                            try { FileTransferFrames.WriteJson(ssl, FileTransferFrames.Cancel, "{}"); } catch { }
                            target.Cancel();
                            result.Cancelled = true;
                            result.Reason = "cancelled";
                            result.Message = Localization.T("The download was cancelled.");
                            return result;
                        }
                        var missing = target.MissingChunks(entryIndex);
                        if (missing.Count == 0) break;
                        var from = missing[0];
                        var count = 0;
                        for (var index = 0; index < missing.Count && count < FileTransferProtocol.PullRequestMaximumChunks; index++)
                        {
                            if (missing[index] != from + count) break;
                            count++;
                        }
                        var request = FileTransferJson.NewObject();
                        request["transfer_id"] = meta.ClipId;
                        request["entry_index"] = entryIndex;
                        request["from_chunk"] = from;
                        request["count"] = count;
                        FileTransferFrames.WriteJson(ssl, FileTransferFrames.ChunkRequest, FileTransferJson.Write(request));

                        for (var received = 0; received < count; received++)
                        {
                            var frame = FileTransferFrames.Read(ssl);
                            if (frame == null)
                            {
                                result.Reason = "sender_disconnected";
                                result.Message = "The other device disconnected part way through the download.";
                                target.Fail(result.Reason, result.Message);
                                return result;
                            }
                            if (frame.Type == FileTransferFrames.Ping)
                            {
                                FileTransferFrames.WriteJson(ssl, FileTransferFrames.Pong, "{}");
                                received--;
                                continue;
                            }
                            if (frame.Type == FileTransferFrames.TaskStateUpdate)
                            {
                                // Progress notices may arrive between chunks; they are not a reply.
                                received--;
                                continue;
                            }
                            if (frame.Type == FileTransferFrames.ErrorFrame)
                            {
                                var error = FileTransferJson.ParseObject(frame.PayloadText);
                                result.Reason = FileTransferJson.GetString(error, "reason", "peer_error");
                                result.Message = FileTransferJson.GetString(error, "message",
                                    "The other device stopped the download.");
                                target.Fail(result.Reason, result.Message);
                                return result;
                            }
                            if (frame.Type == FileTransferFrames.Cancel)
                            {
                                target.Cancel();
                                result.Cancelled = true;
                                result.Reason = "cancelled_by_peer";
                                result.Message = Localization.T("The other device cancelled the download.");
                                return result;
                            }
                            if (frame.Type != FileTransferFrames.ChunkData)
                            {
                                result.Reason = "unexpected_frame";
                                result.Message = "The other device sent a message this version did not expect.";
                                target.Fail(result.Reason, result.Message);
                                return result;
                            }
                            int entry;
                            int chunk;
                            byte[] digest;
                            byte[] data;
                            int length;
                            if (!FileTransferFrames.TryReadChunk(frame, out entry, out chunk, out digest, out data, out length) ||
                                entry != entryIndex)
                            {
                                result.Reason = "chunk_malformed";
                                result.Message = Localization.T("A downloaded chunk could not be read.");
                                target.Fail(result.Reason, result.Message);
                                return result;
                            }
                            if (!target.TryWrite(entryIndex, chunk, data, digest, out reason, out message))
                            {
                                result.Reason = reason;
                                result.Message = message;
                                target.Fail(reason, message);
                                return result;
                            }
                            report.BytesTransferred = target.BytesReceived;
                            report.CurrentEntry = file.RelativeName;
                            FileTransferSession.Report(progress, report);
                        }
                    }

                    var finish = FileTransferJson.NewObject();
                    finish["entry"] = entryIndex;
                    finish["verify"] = true;
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.EntryComplete, FileTransferJson.Write(finish));
                    var confirmation = ReadEntryConfirmation(ssl, out reason, out message);
                    if (confirmation == null)
                    {
                        result.Reason = reason;
                        result.Message = message;
                        target.Fail(reason, message);
                        return result;
                    }
                    if (!FileTransferJson.GetBool(confirmation, "ok", false))
                    {
                        result.Reason = FileTransferJson.GetString(confirmation, "reason", "entry_rejected");
                        result.Message = FileTransferJson.GetString(confirmation, "message",
                            Localization.T("The other device could not confirm this file."));
                        target.Fail(result.Reason, result.Message);
                        return result;
                    }
                    var senderDigest = FileTransferJson.GetString(confirmation, "sha256", string.Empty);
                    if (!target.TryCommit(entryIndex, senderDigest, out reason, out message))
                    {
                        result.Reason = reason;
                        result.Message = message;
                        target.Fail(reason, message);
                        return result;
                    }
                    report.EntriesCompleted++;
                    report.BytesTransferred = target.BytesReceived;
                    FileTransferSession.Report(progress, report);
                }

                List<string> cached;
                if (!target.TryFinish(out cached, out reason, out message))
                {
                    result.Reason = reason;
                    result.Message = message;
                    target.Fail(reason, message);
                    return result;
                }
                result.CachedPaths = cached;
                result.BytesReceived = target.BytesReceived;
                result.Succeeded = true;
                if (meta.IsCut) SendCutReceipt(ssl, meta, cached);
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
                result.Message = Localization.T("The download could not finish: ") + ex.Message;
                target.Fail(result.Reason, result.Message);
                return result;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
            }
        }

        /// <summary>
        /// Sends FILE_CLIP_CUT_CONFIRM (frame 28) only after every file of a Cut clip is committed:
        /// the entries carry the digests of the stored copies the sender will match against its sources.
        /// </summary>
        private static void SendCutReceipt(Stream stream, FileTransferClipMeta meta, List<string> cachedPaths)
        {
            var confirmation = new FileTransferCutConfirm();
            confirmation.Protocol = FileTransferProtocol.ProtocolIdV3;
            confirmation.ClipId = meta.ClipId;
            var confirmed = cachedPaths != null && cachedPaths.Count == meta.Files.Count;
            if (confirmed)
            {
                for (var index = 0; index < meta.Files.Count; index++)
                {
                    try
                    {
                        long bytesRead;
                        var digest = FileTransferHashing.HashFileHex(cachedPaths[index], out bytesRead);
                        if (bytesRead != meta.Files[index].Size)
                        {
                            confirmed = false;
                            break;
                        }
                        var entry = new FileTransferCutConfirmEntry();
                        entry.EntryIndex = index;
                        entry.Sha256 = digest;
                        entry.Size = bytesRead;
                        confirmation.Entries.Add(entry);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException ||
                              ex is ArgumentException || ex is NotSupportedException ||
                              ex is System.Security.SecurityException))
                        {
                            throw;
                        }
                        confirmed = false;
                        break;
                    }
                }
            }
            confirmation.Confirmed = confirmed;
            if (!confirmed)
            {
                confirmation.Entries.Clear();
                confirmation.Reason = "commit_failed";
                confirmation.Message = "Paxclip could not verify the stored file for the Cut receipt.";
            }
            try
            {
                FileTransferFrames.WriteJson(stream, FileTransferFrames.FileClipCutConfirm, confirmation.ToJson());
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ObjectDisposedException || ex is InvalidOperationException ||
                      ex is System.Net.Sockets.SocketException))
                {
                    throw;
                }
            }
        }

        private static IDictionary<string, object> ReadEntryConfirmation(Stream stream, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            while (true)
            {
                var frame = FileTransferFrames.Read(stream);
                if (frame == null)
                {
                    reason = "sender_disconnected";
                    message = Localization.T("The other device disconnected before confirming the file.");
                    return null;
                }
                if (frame.Type == FileTransferFrames.Ping)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                    continue;
                }
                if (frame.Type == FileTransferFrames.TaskStateUpdate) continue;
                if (frame.Type == FileTransferFrames.ErrorFrame)
                {
                    try
                    {
                        var error = FileTransferJson.ParseObject(frame.PayloadText);
                        reason = FileTransferJson.GetString(error, "reason", "peer_error");
                        message = FileTransferJson.GetString(error, "message", "The other device stopped the download.");
                    }
                    catch (InvalidDataException)
                    {
                        reason = "peer_error";
                        message = "The other device stopped the download.";
                    }
                    return null;
                }
                if (frame.Type != FileTransferFrames.EntryComplete)
                {
                    reason = "unexpected_frame";
                    message = "The other device sent a message this version did not expect.";
                    return null;
                }
                return FileTransferJson.ParseObject(frame.PayloadText);
            }
        }
    }
}