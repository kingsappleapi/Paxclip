using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>What the receiving side knows about the device that is offering files.</summary>
    internal sealed class FileTransferPeerInfo
    {
        public string CertificatePin = string.Empty;
        public string DeviceId = string.Empty;
        public string DeviceName = string.Empty;
        public string Address = string.Empty;
        /// <summary>True when the certificate pin is in paired-devices.json.</summary>
        public bool Paired;
    }

    /// <summary>The user's answer to an offer: save (optionally open the folder) or decline.</summary>
    internal sealed class FileTransferOfferDecision
    {
        public bool Accepted;
        public bool OpenFolder;
        public string DestinationDirectory = string.Empty;
        public string Reason = "user_declined";
        public string Message = Localization.T("The other person declined this transfer.");
    }

    internal interface IFileTransferOfferApprover
    {
        /// <summary>
        /// Shows the offer to the user. Called on the receiving session's thread; the implementation
        /// is responsible for marshalling to the UI thread and for the 60 second expiry.
        /// <paramref name="previous"/> is the unfinished attempt of the same transfer, or null; it
        /// drives the resume hint and the "another folder starts over" confirmation (ADR-010).
        /// </summary>
        FileTransferOfferDecision Ask(FileTransferOffer offer, FileTransferPeerInfo peer, FileTransferPendingPartRecord previous);
    }

    /// <summary>
    /// Sending half of a direct send (file-transfer/2). It quotes first and moves no file bytes until
    /// the other person pressed Save: OFFER_RESULT{accepted:true} is the gate (ADR-002).
    /// </summary>
    internal static class FileTransferOfferSender
    {
        public static FileTransferSessionResult Send(Stream stream, FileTransferIdentity identity,
            FileTransferStreamPlan plan, string peerDeviceId, string peerCertificatePin, string peerAddress,
            Action<FileTransferProgress> progress, Func<bool> cancelled)
        {
            var result = new FileTransferSessionResult();
            result.State = FileTransferTaskState.Created;
            result.PeerDeviceId = peerDeviceId ?? string.Empty;
            result.PeerName = string.Empty;
            var offer = plan.Offer;
            result.Manifest = null;
            if (identity == null || stream == null || plan == null || offer == null)
            {
                result.Reason = "peer_unavailable";
                result.Message = Localization.T("There was nothing to offer.");
                result.State = FileTransferTaskState.Failed;
                return result;
            }

            var report = new FileTransferProgress();
            report.Direction = "send";
            report.PeerName = result.PeerName;
            report.TotalBytes = plan.TotalBytes();
            report.TotalEntries = plan.Entries.Count;
            var bytesSent = 0L;

            try
            {
                var hello = new FileTransferHello();
                hello.Protocol = FileTransferProtocol.ProtocolIdV2;
                hello.Mode = FileTransferProtocol.ModeOffer;
                hello.DeviceId = identity.DeviceId;
                hello.DeviceName = identity.Name;
                hello.TransferId = offer.TransferId;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.Hello, hello.ToJson());

                var ack = FileTransferSession.ReadControl(stream, FileTransferFrames.HelloAck, result);
                if (ack == null) return result;
                if (!FileTransferJson.GetBool(ack, "ok", false))
                {
                    result.Reason = FileTransferJson.GetString(ack, "reason", "hello_rejected");
                    result.Message = FileTransferJson.GetString(ack, "message", "The other device refused the connection.");
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                var capabilities = FileTransferJson.GetArray(ack, "capabilities");
                if (!HasCapability(capabilities, FileTransferProtocol.CapabilityOffer))
                {
                    result.Reason = "direct_send_unsupported";
                    result.Message = Localization.T("The other device cannot receive a direct send. Update Paxclip there first.");
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                // ADR-011: the greeting may not claim an identity the certificate does not back.
                var ackDeviceId = FileTransferJson.GetString(ack, "device_id", string.Empty);
                var expectedId = string.IsNullOrEmpty(peerCertificatePin)
                    ? peerDeviceId
                    : FileTransferIdentity.DeviceIdFor(peerCertificatePin);
                if (!string.IsNullOrEmpty(expectedId) && !string.IsNullOrEmpty(ackDeviceId) &&
                    !string.Equals(ackDeviceId, expectedId, StringComparison.OrdinalIgnoreCase))
                {
                    result.Reason = "device_id_mismatch";
                    result.Message = Localization.T("The device that answered is not the device that owns that certificate.");
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }
                var ackName = FileTransferJson.GetString(ack, "device_name", string.Empty);
                if (!string.IsNullOrEmpty(ackName))
                {
                    result.PeerName = ackName;
                    report.PeerName = ackName;
                }

                result.State = FileTransferTaskState.Offered;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.Offer, offer.ToJson());
                Report(progress, report);

                var decision = FileTransferSession.ReadControl(stream, FileTransferFrames.OfferResult, result);
                if (decision == null) return result;
                if (!FileTransferJson.GetBool(decision, "accepted", false))
                {
                    var reason = FileTransferJson.GetString(decision, "reason", "declined");
                    result.Reason = reason;
                    result.Message = FileTransferJson.GetString(decision, "message",
                        string.Equals(reason, "user_declined", StringComparison.Ordinal)
                            ? Localization.T("The other person declined this transfer.")
                            : Localization.T("The other device could not accept this transfer."));
                    result.State = string.Equals(reason, "user_declined", StringComparison.Ordinal)
                        ? FileTransferTaskState.Declined
                        : FileTransferTaskState.Failed;
                    return result;
                }

                result.State = FileTransferTaskState.Accepted;
                // One window at a time: the plan may be backed by a disk table, so the split is
                // produced on demand instead of being built whole (ADR-003).
                var windowsSent = 0;
                foreach (var window in plan.Windows())
                {
                    if (cancelled != null && cancelled())
                    {
                        result.Cancelled = true;
                        result.Reason = "cancelled";
                        result.Message = "The transfer was cancelled.";
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.ManifestPart, window.ToJson());

                    // Exactly one ACK per window: the sender frees the window's memory on it
                    // (ADR §7.1), so batching would let a large folder grow without bound.
                    var ackFrame = FileTransferSession.ReadControl(stream, FileTransferFrames.ManifestWindowAck, result);
                    if (ackFrame == null) return result;
                    FileTransferWindowAck windowAck;
                    string ackError;
                    windowAck = FileTransferWindowAck.FromJson(FileTransferJson.Write(ackFrame), out ackError);
                    if (windowAck == null)
                    {
                        result.Reason = "window_ack_invalid";
                        result.Message = Localization.T("The other device sent an unusable acknowledgement.");
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }

                    result.State = FileTransferTaskState.Transferring;
                    for (var index = 0; index < window.Entries.Count; index++)
                    {
                        var entry = window.Entries[index];
                        if (entry.IsDirectory) continue;
                        if (!SendFile(stream, plan, entry, windowAck, result, report, ref bytesSent, cancelled)) return result;
                    }
                    windowsSent++;
                }

                var end = plan.BuildEnd(windowsSent);
                FileTransferFrames.WriteJson(stream, FileTransferFrames.ManifestEnd, end.ToJson());
                result.State = FileTransferTaskState.Verifying;
                Report(progress, report);
                if (!WaitForCompletion(stream, result)) return result;

                result.Succeeded = true;
                result.State = FileTransferTaskState.Completed;
                result.Reason = string.Empty;
                result.Message = string.Empty;
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is InvalidDataException || ex is EndOfStreamException ||
                      ex is UnauthorizedAccessException || ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                result.Reason = "connection_failed";
                result.Message = Localization.T("The direct send could not finish: ") + ex.Message;
                result.State = FileTransferTaskState.Failed;
                return result;
            }
        }

        private static bool SendFile(Stream stream, FileTransferStreamPlan plan, FileTransferStreamEntry entry,
            FileTransferWindowAck windowAck, FileTransferSessionResult result, FileTransferProgress report,
            ref long bytesSent, Func<bool> cancelled)
        {
            byte[] buffer;
            long size;
            long modified;
            var source = plan.SourceOf(entry.Index);
            if (string.IsNullOrEmpty(source) || !FileTransferStreamScanner.TryStat(source, out size, out modified))
            {
                result.Reason = "source_missing";
                result.Message = Localization.T("A file in this selection disappeared before it could be sent.");
                result.State = FileTransferTaskState.Failed;
                return false;
            }
            if (size != entry.Size || (entry.ModifiedUnix != 0 && modified != entry.ModifiedUnix))
            {
                // ADR-004: without a pre-hash the stat snapshot is the best "did it change?" probe.
                result.Reason = "source_changed";
                result.Message = Localization.T("A file changed after the offer was made. Send it again to quote the new size.");
                result.State = FileTransferTaskState.Failed;
                return false;
            }

            var chunks = plan.ChunkCount(entry);
            var alreadySent = windowAck == null ? null : windowAck.ChunksFor(entry.Index);
            var skip = new HashSet<int>();
            if (alreadySent != null)
            {
                for (var index = 0; index < alreadySent.Count; index++) skip.Add(alreadySent[index]);
            }

            using (var file = new FileStream(source, FileMode.Open, FileAccess.Read, FileShare.Read,
                FileTransferHashing.BufferBytes, FileOptions.SequentialScan))
            using (var sha = System.Security.Cryptography.SHA256.Create())
            {
                var chunkSize = plan.Offer.ChunkSize;
                buffer = new byte[chunkSize];
                for (var chunkIndex = 0; chunkIndex < chunks; chunkIndex++)
                {
                    if (cancelled != null && cancelled())
                    {
                        result.Cancelled = true;
                        result.Reason = "cancelled";
                        result.Message = "The transfer was cancelled.";
                        result.State = FileTransferTaskState.Cancelled;
                        return false;
                    }
                    var length = plan.ChunkLength(entry, chunkIndex);
                    var read = 0;
                    while (read < length)
                    {
                        var got = file.Read(buffer, read, length - read);
                        if (got <= 0) break;
                        read += got;
                    }
                    if (read != length)
                    {
                        result.Reason = "source_changed";
                        result.Message = Localization.T("A file ended earlier than the offer said it would.");
                        result.State = FileTransferTaskState.Failed;
                        return false;
                    }
                    sha.TransformBlock(buffer, 0, length, null, 0);
                    if (!skip.Contains(chunkIndex))
                    {
                        byte[] digest;
                        using (var chunkHash = System.Security.Cryptography.SHA256.Create())
                        {
                            digest = chunkHash.ComputeHash(buffer, 0, length);
                        }
                        FileTransferFrames.WriteChunk(stream, entry.Index, chunkIndex, digest, buffer, length);
                        bytesSent += length;
                        report.BytesTransferred = bytesSent;
                        report.CurrentEntry = entry.RelativePath;
                        Report(null, report);
                    }
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                var digestHex = FileTransferProtocol.Hex(sha.Hash);

                var complete = FileTransferJson.NewObject();
                complete["entry"] = entry.Index;
                complete["ok"] = true;
                complete["sha256"] = digestHex;
                complete["size"] = size;
                complete["modified_unix"] = modified;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.EntryComplete, FileTransferJson.Write(complete));
                report.EntriesCompleted++;
                report.BytesTransferred = bytesSent;
                Report(null, report);
                return true;
            }
        }

        private static bool WaitForCompletion(Stream stream, FileTransferSessionResult result)
        {
            while (true)
            {
                var frame = FileTransferFrames.Read(stream);
                if (frame == null)
                {
                    result.Reason = "peer_closed";
                    result.Message = "The other device closed the connection before confirming the transfer.";
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                if (frame.Type == FileTransferFrames.Ping)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                    continue;
                }
                if (frame.Type == FileTransferFrames.ErrorFrame)
                {
                    var error = FileTransferJson.ParseObject(frame.PayloadText);
                    result.Reason = FileTransferJson.GetString(error, "reason", "peer_error");
                    result.Message = FileTransferJson.GetString(error, "message", "The other device reported a problem.");
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                if (frame.Type == FileTransferFrames.Cancel)
                {
                    result.Cancelled = true;
                    result.Reason = "cancelled_by_peer";
                    result.Message = "The other device cancelled the transfer.";
                    result.State = FileTransferTaskState.Cancelled;
                    return false;
                }
                if (frame.Type != FileTransferFrames.TaskStateUpdate) continue;
                var update = FileTransferJson.ParseObject(frame.PayloadText);
                var stateText = FileTransferJson.GetString(update, "state", string.Empty);
                FileTransferTaskState state;
                if (!FileTransferStates.TryParse(stateText, out state)) continue;
                result.State = state;
                if (state == FileTransferTaskState.Completed) return true;
                if (state == FileTransferTaskState.Failed)
                {
                    result.Reason = FileTransferJson.GetString(update, "reason", "not_completed");
                    result.Message = FileTransferJson.GetString(update, "message", "The other device could not finish the transfer.");
                    return false;
                }
                if (state == FileTransferTaskState.Cancelled)
                {
                    result.Cancelled = true;
                    result.Reason = "cancelled_by_peer";
                    return false;
                }
            }
        }

        private static bool HasCapability(List<object> capabilities, string capability)
        {
            if (capabilities == null) return false;
            for (var index = 0; index < capabilities.Count; index++)
            {
                var value = capabilities[index] as string;
                if (string.Equals(value, capability, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        private static void Report(Action<FileTransferProgress> progress, FileTransferProgress report)
        {
            if (progress == null) return;
            try { progress(report); } catch { }
        }
    }

    /// <summary>
    /// Receiving half of a direct send. Nothing touches the disk before the user pressed Save: the
    /// writer is created only after OFFER_RESULT{accepted:true} went out (ADR §7.4).
    /// </summary>
    internal static class FileTransferOfferReceiver
    {
        public static FileTransferSessionResult Receive(Stream stream, FileTransferHello hello,
            FileTransferIdentity identity, IFileTransferOfferApprover approver, FileTransferPendingPartsStore pending,
            FileTransferLimits limits, string peerPin, string peerAddress, bool peerPaired,
            Action<FileTransferProgress> progress, Func<bool> cancelled)
        {
            var result = new FileTransferSessionResult();
            result.State = FileTransferTaskState.Created;
            result.Delivery = FileTransferStates.DeliveryDirect;
            result.PeerDeviceId = hello == null ? string.Empty : hello.DeviceId;
            result.PeerName = hello == null ? string.Empty : hello.DeviceName;
            limits = limits ?? FileTransferLimits.V2();

            var report = new FileTransferProgress();
            report.Direction = "receive";
            report.PeerName = result.PeerName;
            FileTransferDirectWriter writer = null;
            FileTransferStreamIndex streamIndex = null;
            try
            {
                if (hello == null || identity == null || stream == null)
                {
                    result.Reason = "hello_invalid";
                    result.Message = "The connecting device did not identify itself.";
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                // ADR-011: the identity the sender claims must be derived from its own certificate.
                if (!string.IsNullOrEmpty(peerPin))
                {
                    var expected = FileTransferIdentity.DeviceIdFor(peerPin);
                    if (!string.IsNullOrEmpty(hello.DeviceId) &&
                        !string.Equals(expected, hello.DeviceId, StringComparison.OrdinalIgnoreCase))
                    {
                        result.Reason = "device_id_mismatch";
                        result.Message = Localization.T("The device claimed an identity its certificate does not back.");
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                }

                var ack = FileTransferJson.NewObject();
                ack["protocol"] = FileTransferProtocol.ProtocolIdV2;
                ack["mode"] = FileTransferProtocol.ModeTransfer;
                ack["ok"] = true;
                ack["device_id"] = identity.DeviceId;
                ack["device_name"] = identity.Name;
                var capabilities = new List<object>();
                var advertised = FileTransferProtocol.Capabilities();
                for (var index = 0; index < advertised.Length; index++) capabilities.Add(advertised[index]);
                ack["capabilities"] = capabilities;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.HelloAck, FileTransferJson.Write(ack));

                var offerFrame = FileTransferSession.ReadControl(stream, FileTransferFrames.Offer, result);
                if (offerFrame == null) return result;
                string offerError;
                var offer = FileTransferOffer.FromJson(FileTransferJson.Write(offerFrame), out offerError);
                if (offer == null)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.OfferResult,
                        Refusal("offer_invalid", Localization.T("The offer could not be read.")));
                    result.Reason = "offer_invalid";
                    result.Message = offerError;
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                string reason;
                string message;
                if (!offer.TryValidate(limits, FileTransferProtocol.NowUnixMs(), null, out reason, out message))
                {
                    // A refused offer creates no task and touches no disk (ADR §7.4).
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.OfferResult, Refusal(reason, message));
                    result.Reason = reason;
                    result.Message = message;
                    result.State = string.Equals(reason, "offer_expired", StringComparison.Ordinal)
                        ? FileTransferTaskState.Expired
                        : FileTransferTaskState.Failed;
                    return result;
                }

                result.State = FileTransferTaskState.Offered;
                var peer = new FileTransferPeerInfo();
                peer.CertificatePin = peerPin ?? string.Empty;
                peer.DeviceId = hello.DeviceId ?? string.Empty;
                peer.DeviceName = hello.DeviceName ?? string.Empty;
                peer.Address = peerAddress ?? string.Empty;
                peer.Paired = peerPaired;

                // ADR-010: an unfinished attempt of this very transfer decides whether the dialog talks about a
                // resume or warns that another folder starts over.
                var previous = pending == null ? null : pending.Find(offer.TransferId, FileTransferProtocol.NowUnixMs());
                var decision = approver == null ? null : approver.Ask(offer, peer, previous);
                if (decision == null || !decision.Accepted)
                {
                    var declineReason = decision == null ? "offer_timeout" : decision.Reason;
                    var declineMessage = decision == null
                        ? Localization.T("Nobody answered this offer in time.")
                        : decision.Message;
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.OfferResult,
                        Refusal(declineReason, declineMessage));
                    result.Reason = declineReason;
                    result.Message = declineMessage;
                    result.State = string.Equals(declineReason, "user_declined", StringComparison.Ordinal)
                        ? FileTransferTaskState.Declined
                        : FileTransferTaskState.Failed;
                    return result;
                }

                var landing = ResolveLanding(offer, decision.DestinationDirectory, previous);
                var folder = Path.GetDirectoryName(landing);
                var landingName = Path.GetFileName(landing);
                long available;
                long? free = FileTransferDirectWriter.TryGetAvailableBytes(folder, out available) ? available : (long?)null;
                if (!offer.TryValidate(limits, FileTransferProtocol.NowUnixMs(), free, out reason, out message))
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.OfferResult, Refusal(reason, message));
                    result.Reason = reason;
                    result.Message = message;
                    result.State = FileTransferTaskState.Failed;
                    return result;
                }

                var accepted = FileTransferJson.NewObject();
                accepted["accepted"] = true;
                if (!string.IsNullOrEmpty(landingName) && offer.IsSingleRoot) accepted["landing_name"] = landingName;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.OfferResult, FileTransferJson.Write(accepted));

                writer = new FileTransferDirectWriter(folder, landingName, offer.IsSingleRoot, offer.ChunkSize);
                result.TransferId = offer.TransferId;
                result.State = FileTransferTaskState.Accepted;
                result.OpenFolderWhenDone = decision.OpenFolder;
                result.DestinationPath = landing;
                report.TotalBytes = offer.BytesEstimate ?? 0;

                streamIndex = new FileTransferStreamIndex(limits, IndexSpillDirectory(offer.TransferId));
                var receivedBytes = 0L;

                while (true)
                {
                    var frame = FileTransferFrames.Read(stream);
                    if (frame == null)
                    {
                        result.Reason = "peer_closed";
                        result.Message = Localization.T("The other device closed the connection before the file list ended.");
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.Ping)
                    {
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.Cancel)
                    {
                        result.Cancelled = true;
                        result.Reason = "cancelled_by_peer";
                        result.Message = "The other device cancelled the transfer.";
                        result.State = FileTransferTaskState.Cancelled;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.ErrorFrame)
                    {
                        var error = FileTransferJson.ParseObject(frame.PayloadText);
                        result.Reason = FileTransferJson.GetString(error, "reason", "peer_error");
                        result.Message = FileTransferJson.GetString(error, "message", "The other device reported a problem.");
                        result.State = FileTransferTaskState.Failed;
                        return result;
                    }
                    if (frame.Type == FileTransferFrames.ManifestPart)
                    {
                        var window = FileTransferManifestWindow.FromJson(frame.PayloadText, out offerError);
                        var errorReason = offerError;
                        if (window == null)
                        {
                            Fail(stream, result, "manifest_invalid", Localization.T("The file list could not be read: ") + errorReason); return result;
                        }
                        int firstIndex;
                        if (!streamIndex.AppendWindow(window, out firstIndex, out reason, out message))
                        {
                            Fail(stream, result, reason, message); return result;
                        }
                        var windowAck = new FileTransferWindowAck();
                        windowAck.Window = window.Window;
                        for (var position = firstIndex; position < streamIndex.Count; position++)
                        {
                            var entry = streamIndex.Get(position);
                            if (!writer.TryPrepare(entry, out reason, out message))
                            {
                                Fail(stream, result, reason, message); return result;
                            }
                            if (entry.IsDirectory) continue;
                            long resumeOffset;
                            if (!writer.TryOpen(entry, out resumeOffset, out reason, out message))
                            {
                                Fail(stream, result, reason, message); return result;
                            }
                            if (resumeOffset <= 0) continue;
                            var ackEntry = new FileTransferWindowAckEntry();
                            ackEntry.Entry = entry.Index;
                            var have = (int)(resumeOffset / Math.Max(1, offer.ChunkSize));
                            for (var chunk = 0; chunk < have; chunk++) ackEntry.Chunks.Add(chunk);
                            windowAck.Entries.Add(ackEntry);
                            receivedBytes += resumeOffset;
                        }
                        windowAck.BytesReceived = receivedBytes;
                        FileTransferFrames.WriteJson(stream, FileTransferFrames.ManifestWindowAck,
                            TrimAck(windowAck).ToJson());
                        report.BytesTransferred = receivedBytes;
                        if (progress != null) { try { progress(report); } catch { } }
                        result.State = FileTransferTaskState.Transferring;

                        // Every declared file in this window must complete before the next window.
                        if (!ReadWindow(stream, writer, streamIndex, firstIndex, result, report, progress, ref receivedBytes)) return result;
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.ManifestEnd)
                    {
                        var end = FileTransferManifestEnd.FromJson(frame.PayloadText, out offerError);
                        if (end == null)
                        {
                            Fail(stream, result, "manifest_invalid", Localization.T("The file list could not be read: ") + offerError); return result;
                        }
                        if (!streamIndex.TryFinish(end, out reason, out message))
                        {
                            Fail(stream, result, reason, message); return result;
                        }
                        if (!writer.TryCheckSpace(end.TotalBytes - receivedBytes, true, out reason, out message))
                        {
                            Fail(stream, result, reason, message); return result;
                        }
                        result.State = FileTransferTaskState.Verifying;
                        result.Manifest = null;
                        result.Succeeded = true;
                        result.State = FileTransferTaskState.Completed;
                        result.BytesTransferred = receivedBytes;
                        FileTransferSession.WriteState(stream, offer.TransferId, FileTransferTaskState.Completed,
                            receivedBytes, string.Empty, string.Empty);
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
                            Fail(stream, result, "chunk_invalid", Localization.T("A chunk frame was malformed.")); return result;
                        }
                        FileTransferStreamEntry entry;
                        if (TryEntry(streamIndex, entryIndex, out entry) == null)
                        {
                            // Windows outside the declared table are never tolerated (ADR §7.2).
                            Fail(stream, result, "chunk_before_declaration", Localization.T("A file arrived before it was declared.")); return result;
                        }
                        if (!writer.TryWriteChunk(entry, chunkIndex, digest, data, length, out reason, out message))
                        {
                            Fail(stream, result, reason, message); return result;
                        }
                        receivedBytes += length;
                        report.BytesTransferred = receivedBytes;
                        report.CurrentEntry = entry.RelativePath;
                        if (progress != null) { try { progress(report); } catch { } }
                        continue;
                    }
                    if (frame.Type == FileTransferFrames.EntryComplete)
                    {
                        var complete = FileTransferJson.ParseObject(frame.PayloadText);
                        var entryIndex = FileTransferJson.GetInt(complete, "entry", -1);
                        var ok = FileTransferJson.GetBool(complete, "ok", false);
                        if (!ok)
                        {
                            Fail(stream, result, "entry_rejected",
                                FileTransferJson.GetString(complete, "message", Localization.T("The other device could not send a file."))); return result;
                        }
                        FileTransferStreamEntry entry;
                        if (TryEntry(streamIndex, entryIndex, out entry) == null)
                        {
                            Fail(stream, result, "chunk_before_declaration", Localization.T("A file completed before it was declared.")); return result;
                        }
                        var sha = FileTransferJson.GetString(complete, "sha256", string.Empty);
                        var size = FileTransferJson.GetLong(complete, "size", -1);
                        var modified = FileTransferJson.GetLong(complete, "modified_unix", -1);
                        if (!writer.TryComplete(entry, sha, size, modified, out reason, out message))
                        {
                            Fail(stream, result, reason, message); return result;
                        }
                        report.EntriesCompleted++;
                        if (progress != null) { try { progress(report); } catch { } }
                        continue;
                    }
                    // Anything else between windows is a protocol error, not something to ignore.
                    Fail(stream, result, "unexpected_frame", "The other device sent a message this version did not expect."); return result;
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is InvalidDataException || ex is EndOfStreamException ||
                      ex is UnauthorizedAccessException || ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                result.Reason = "connection_failed";
                result.Message = Localization.T("The direct send could not finish: ") + ex.Message;
                result.State = FileTransferTaskState.Failed;
                return result;
            }
            finally
            {
                if (writer != null)
                {
                    result.DestinationPath = writer.LandingPath;
                    // A failed or cancelled session leaves part files behind: hand them to the caller
                    // so they reach the pending ledger instead of becoming invisible litter.
                    if (!result.Succeeded) result.PendingParts = writer.PartsOnDisk();
                    writer.Dispose();
                }
                if (streamIndex != null) streamIndex.Dispose();
            }
        }

        /// <summary>
        /// ADR-010: the same folder resumes the bytes already on disk instead of reserving a new
        /// " (2)" name, so the second attempt really continues where the first one stopped. Another
        /// folder starts a new task and leaves the old parts to the retention sweep.
        /// </summary>
        internal static string ResolveLanding(FileTransferOffer offer, string chosenDirectory, FileTransferPendingPartRecord previous)
        {
            if (previous != null && previous.Parts.Count > 0 && !string.IsNullOrEmpty(previous.RootPath) &&
                SameDirectory(previous.RootPath, chosenDirectory))
            {
                return previous.RootPath;
            }
            return FileTransferDirectWriter.ReserveRoot(chosenDirectory, offer.RootName);
        }

        /// <summary>True when the recorded landing sits directly in the folder the user just chose.</summary>
        internal static bool SameDirectory(string rootPath, string chosenDirectory)
        {
            if (string.IsNullOrEmpty(rootPath) || string.IsNullOrEmpty(chosenDirectory)) return false;
            try
            {
                var left = Path.GetFullPath(rootPath).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                var chosen = Path.GetFullPath(chosenDirectory).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                if (string.Equals(left, chosen, StringComparison.OrdinalIgnoreCase)) return true;
                var parent = Path.GetDirectoryName(left) ?? string.Empty;
                return string.Equals(parent, chosen, StringComparison.OrdinalIgnoreCase);
            }
            catch (Exception ex)
            {
                if (!(ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException)) throw;
                return false;
            }
        }

        /// <summary>Reads chunks and entry completions until every file of the window is finished.</summary>
        private static bool ReadWindow(Stream stream, FileTransferDirectWriter writer, FileTransferStreamIndex index,
            int firstIndex, FileTransferSessionResult result, FileTransferProgress report, Action<FileTransferProgress> progress, ref long receivedBytes)
        {
            var remaining = new HashSet<int>();
            for (var position = firstIndex; position < index.Count; position++)
            {
                var entry = index.Get(position);
                if (entry.IsDirectory) continue;
                if (!writer.IsCompleted(entry.Index)) remaining.Add(entry.Index);
            }

            while (remaining.Count > 0)
            {
                var frame = FileTransferFrames.Read(stream);
                if (frame == null)
                {
                    result.Reason = "peer_closed";
                    result.Message = Localization.T("The other device closed the connection part way through.");
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                if (frame.Type == FileTransferFrames.Ping)
                {
                    FileTransferFrames.WriteJson(stream, FileTransferFrames.Pong, "{}");
                    continue;
                }
                if (frame.Type == FileTransferFrames.Cancel)
                {
                    result.Cancelled = true;
                    result.Reason = "cancelled_by_peer";
                    result.Message = "The other device cancelled the transfer.";
                    result.State = FileTransferTaskState.Cancelled;
                    return false;
                }
                if (frame.Type == FileTransferFrames.ErrorFrame)
                {
                    var error = FileTransferJson.ParseObject(frame.PayloadText);
                    result.Reason = FileTransferJson.GetString(error, "reason", "peer_error");
                    result.Message = FileTransferJson.GetString(error, "message", "The other device reported a problem.");
                    result.State = FileTransferTaskState.Failed;
                    return false;
                }
                string reason;
                string message;
                if (frame.Type == FileTransferFrames.ChunkData)
                {
                    int entryIndex;
                    int chunkIndex;
                    byte[] digest;
                    byte[] data;
                    int length;
                    if (!FileTransferFrames.TryReadChunk(frame, out entryIndex, out chunkIndex, out digest, out data, out length))
                    {
                        return Fail(stream, result, "chunk_invalid", Localization.T("A chunk frame was malformed."));
                    }
                    FileTransferStreamEntry entry;
                    if (TryEntry(index, entryIndex, out entry) == null)
                    {
                        return Fail(stream, result, "chunk_before_declaration", Localization.T("A file arrived before it was declared."));
                    }
                    if (!writer.TryWriteChunk(entry, chunkIndex, digest, data, length, out reason, out message))
                    {
                        return Fail(stream, result, reason, message);
                    }
                    receivedBytes += length;
                    report.BytesTransferred = receivedBytes;
                    report.CurrentEntry = entry.RelativePath;
                    if (progress != null) { try { progress(report); } catch { } }
                    continue;
                }
                if (frame.Type == FileTransferFrames.EntryComplete)
                {
                    var complete = FileTransferJson.ParseObject(frame.PayloadText);
                    var entryIndex = FileTransferJson.GetInt(complete, "entry", -1);
                    if (!FileTransferJson.GetBool(complete, "ok", false))
                    {
                        return Fail(stream, result, "entry_rejected",
                            FileTransferJson.GetString(complete, "message", Localization.T("The other device could not send a file.")));
                    }
                    FileTransferStreamEntry entry;
                    if (TryEntry(index, entryIndex, out entry) == null)
                    {
                        return Fail(stream, result, "chunk_before_declaration", Localization.T("A file completed before it was declared."));
                    }
                    var sha = FileTransferJson.GetString(complete, "sha256", string.Empty);
                    var size = FileTransferJson.GetLong(complete, "size", -1);
                    var modified = FileTransferJson.GetLong(complete, "modified_unix", -1);
                    if (!writer.TryComplete(entry, sha, size, modified, out reason, out message))
                    {
                        return Fail(stream, result, reason, message);
                    }
                    remaining.Remove(entryIndex);
                    report.EntriesCompleted++;
                    if (progress != null) { try { progress(report); } catch { } }
                    continue;
                }
                return Fail(stream, result, "unexpected_frame", "The other device sent a message this version did not expect.");
            }
            return true;
        }

        private static FileTransferStreamEntry TryEntry(FileTransferStreamIndex index, int entryIndex, out FileTransferStreamEntry entry)
        {
            entry = null;
            if (index == null || entryIndex < 0 || entryIndex >= index.Count) return null;
            entry = index.Get(entryIndex);
            return entry;
        }

        /// <summary>
        /// Where the receiving side keeps the entry table while a transfer runs (ADR-003). It lives in
        /// the temp directory, keyed by transfer, and is removed as soon as the session ends.
        /// </summary>
        internal static string IndexSpillDirectory(string transferId)
        {
            var name = string.IsNullOrEmpty(transferId)
                ? Guid.NewGuid().ToString("N")
                : transferId + "-" + Guid.NewGuid().ToString("N").Substring(0, 8);
            return Path.Combine(Path.GetTempPath(), "paxclip-index", name);
        }

        private static bool Fail(Stream stream, FileTransferSessionResult result, string reason, string message)
        {
            result.Reason = reason;
            result.Message = message;
            result.State = FileTransferTaskState.Failed;
            FileTransferSession.WriteError(stream, reason, message);
            return false;
        }

        private static string Refusal(string reason, string message)
        {
            var map = FileTransferJson.NewObject();
            map["accepted"] = false;
            map["reason"] = reason ?? string.Empty;
            map["message"] = message ?? string.Empty;
            return FileTransferJson.Write(map);
        }

        /// <summary>
        /// Keeps the acknowledgement inside the 1 MiB control-frame ceiling. Dropping entries only
        /// makes the sender resend chunks that are already on disk; the writer skips those.
        /// </summary>
        private static FileTransferWindowAck TrimAck(FileTransferWindowAck ack)
        {
            if (Encoding.UTF8.GetByteCount(ack.ToJson()) <= FileTransferProtocol.ManifestWindowMaximumBytes) return ack;
            ack.Entries.Clear();
            return ack;
        }
    }
}





