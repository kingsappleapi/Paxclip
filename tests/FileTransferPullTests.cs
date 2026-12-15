using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;

namespace Clipman.Tests
{
    /// <summary>
    /// End-to-end tests for the metadata-first path of file-transfer/3: a real TLS connection between
    /// two endpoints on this machine announces a clip, stores only its metadata, and downloads it on
    /// request. Nothing here is simulated; the bytes travel over a socket.
    /// </summary>
    internal static class FileTransferPullTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("an announced clip stores metadata only until it is downloaded", AnnounceThenPull);
            run("a pull refuses a source that changed after the announcement", PullRefusesChangedSource);
            run("an unpaired device cannot announce a clip", AnnounceNeedsPairing);
            run("an expired announcement is refused and reported", AnnounceRefusesExpiredClip);
        }

        private sealed class Peer
        {
            public FileTransferIdentity Identity;
            public FileTransferTrustStore Trust;
            public FileTransferCache Cache;
            public FileTransferEndpoint Endpoint;
            public FileTransferClipStore Store;
            public string Root;
        }

        private static Peer NewPeer(string workspace, string label, string name)
        {
            var root = Path.Combine(workspace, label);
            Directory.CreateDirectory(root);
            var peer = new Peer { Root = root };
            peer.Identity = FileTransferIdentity.LoadOrCreate(Path.Combine(root, "identity"), name);
            peer.Trust = new FileTransferTrustStore(Path.Combine(root, "trust"));
            peer.Cache = new FileTransferCache(Path.Combine(root, "cache"), 256L * 1024L * 1024L, TimeSpan.FromHours(24));
            peer.Store = new FileTransferClipStore(Path.Combine(root, "clips.json"), true);
            peer.Endpoint = new FileTransferEndpoint(peer.Identity, peer.Trust, peer.Cache, FileTransferLimits.Default(),
                delegate { return true; },
                delegate(string message, Exception error)
                {
                    Console.WriteLine("    pull log: " + message +
                        (error == null ? string.Empty : " [" + error.GetType().Name + "]"));
                });
            peer.Endpoint.Inbox = peer.Store;
            peer.Endpoint.Outbox = peer.Store;
            peer.Endpoint.Start(IPAddress.Loopback, 0);
            return peer;
        }

        private static void DisposePeer(Peer peer)
        {
            if (peer == null) return;
            try { peer.Endpoint.Dispose(); } catch { }
            try { peer.Identity.Dispose(); } catch { }
        }

        private static string NewWorkspace(string label)
        {
            var path = Path.Combine(Path.GetTempPath(), "PaxclipClip-" + label + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(path);
            return path;
        }

        private static void Pair(Peer receiver, Peer sender)
        {
            var code = receiver.Endpoint.BeginPairing();
            var result = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1",
                receiver.Endpoint.Port, code, null);
            FileTransferTests.Assert(result.Succeeded, "The two test devices must pair: " + result.Message);
            sender.Trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, "127.0.0.1",
                receiver.Endpoint.Port);
            // Pairing by code does not exchange listening ports; on a real network discovery does it.
            // These tests have no discovery, so the address book is filled in here.
            receiver.Trust.NoteAddress(sender.Identity.DeviceId, "127.0.0.1", sender.Endpoint.Port);
        }

        private static FileTransferPairedDevice DeviceOf(Peer peer)
        {
            var devices = peer.Trust.Snapshot();
            FileTransferTests.Assert(devices.Count == 1, "The device list must hold the paired endpoint.");
            return devices[0];
        }

        private static FileTransferClipFile ClipFileFor(string path)
        {
            var info = new FileInfo(path);
            var name = Path.GetFileName(path);
            var file = new FileTransferClipFile();
            file.RelativeName = name;
            file.Extension = FileTransferFilter.ExtensionOf(name);
            file.MimeType = FileTransferMime.TypeOf(file.Extension);
            file.Size = info.Length;
            file.ModifiedUnixMs = FileTransferService.ToUnixMilliseconds(info.LastWriteTimeUtc);
            // Deliberately announced without a digest: this is the on-demand shape of ADR-0004.
            file.Sha256 = string.Empty;
            return file;
        }

        private static FileTransferClipMeta NewMeta(string clipId, string deviceId, string path, long lifetimeMs)
        {
            var created = FileTransferProtocol.NowUnixMs();
            var meta = FileTransferClipMeta.FromSelection(clipId, deviceId, FileTransferClipMeta.ModeOnDemand,
                new List<FileTransferClipFile> { ClipFileFor(path) }, FileTransferProtocol.DefaultChunkSize,
                created, created + lifetimeMs);
            return meta;
        }

        private static void AnnounceThenPull()
        {
            var workspace = NewWorkspace("announce-pull");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                Pair(receiver, sender);

                var source = Path.Combine(workspace, "report.pdf");
                var payload = new byte[64 * 1024 + 17];
                for (var index = 0; index < payload.Length; index++) payload[index] = (byte)(index % 251);
                File.WriteAllBytes(source, payload);

                var clipId = Guid.NewGuid().ToString("N");
                var meta = NewMeta(clipId, sender.Identity.DeviceId, source, 3600000);
                var receiverDevice = DeviceOf(sender);

                // The sending device keeps its own record so it can serve the download later.
                var senderRecord = FileTransferClipStore.FromMeta(meta, "SENDER",
                    FileTransferClipRecord.StateWaitingDownload);
                senderRecord.SourcePaths[0] = source;
                sender.Store.Upsert(senderRecord);
                sender.Store.Save();

                var announced = FileTransferClipAnnouncer.Announce(sender.Identity, receiverDevice, meta,
                    sender.Endpoint.Port, null);
                FileTransferTests.Assert(announced.Succeeded, "The announcement must be accepted: " +
                    announced.Reason + " " + announced.Message);
                FileTransferTests.Assert(!announced.AlreadyCached, "A first announcement is not a duplicate.");

                var stored = receiver.Store.Find(clipId);
                FileTransferTests.Assert(stored != null, "The receiving device must keep the announcement.");
                FileTransferTests.Assert(stored.State == FileTransferClipRecord.StateWaitingDownload,
                    "An announcement without bytes is waiting for download.");
                FileTransferTests.Assert(stored.Meta() != null && stored.Meta().Files.Count == 1,
                    "The stored announcement must keep the file list.");
                FileTransferTests.Assert(stored.TotalBytes == payload.Length,
                    "The stored announcement must keep the announced size.");
                FileTransferTests.Assert(!Directory.Exists(receiver.Cache.TaskFolder(clipId)),
                    "An announcement alone must not create a cache folder.");

                var again = FileTransferClipAnnouncer.Announce(sender.Identity, receiverDevice, meta,
                    sender.Endpoint.Port, null);
                FileTransferTests.Assert(again.Succeeded && again.AlreadyCached,
                    "A repeated announcement must be answered without writing again.");

                var receiverTarget = DeviceOf(receiver);

                var pulled = FileTransferPullClient.Pull(receiver.Identity, receiverTarget,
                    stored.Meta(), receiver.Cache, FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(pulled.Succeeded, "The download must finish: " + pulled.Reason + " " +
                    pulled.Message);
                FileTransferTests.Assert(pulled.CachedPaths.Count == 1, "One file must be cached.");
                var landed = pulled.CachedPaths[0];
                FileTransferTests.Assert(File.Exists(landed), "The downloaded file must exist in the cache.");
                FileTransferTests.Assert(new FileInfo(landed).Length == payload.Length,
                    "The downloaded file must have the announced size.");
                var downloaded = File.ReadAllBytes(landed);
                for (var index = 0; index < payload.Length; index++)
                {
                    if (downloaded[index] != payload[index])
                    {
                        throw new InvalidOperationException("A downloaded byte differed at offset " + index + ".");
                    }
                }
                FileTransferTests.Assert(Path.GetFileName(landed) == "report.pdf",
                    "The file must keep its announced name.");

                var task = FileTransferTaskStore.Load(receiver.Cache.TaskFolder(clipId));
                FileTransferTests.Assert(task != null && task.State == FileTransferStates.Completed,
                    "The download must record a completed task so the cleaner can find it.");
                FileTransferTests.Assert(task.PublishPaths.Contains(landed),
                    "The completed task must record what it produced.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void PullRefusesChangedSource()
        {
            var workspace = NewWorkspace("source-changed");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                Pair(receiver, sender);

                var source = Path.Combine(workspace, "changing.bin");
                File.WriteAllBytes(source, new byte[4096]);
                var clipId = Guid.NewGuid().ToString("N");
                var meta = NewMeta(clipId, sender.Identity.DeviceId, source, 3600000);
                var senderRecord = FileTransferClipStore.FromMeta(meta, "SENDER",
                    FileTransferClipRecord.StateWaitingDownload);
                senderRecord.SourcePaths[0] = source;
                sender.Store.Upsert(senderRecord);
                sender.Store.Save();
                var announced = FileTransferClipAnnouncer.Announce(sender.Identity, DeviceOf(sender), meta,
                    sender.Endpoint.Port, null);
                FileTransferTests.Assert(announced.Succeeded, "The announcement must be accepted first.");

                // The file changes after the announcement, which is exactly the case ADR-0004 guards.
                File.WriteAllBytes(source, new byte[5000]);
                var stored = receiver.Store.Find(clipId);
                var pulled = FileTransferPullClient.Pull(receiver.Identity, DeviceOf(receiver), stored.Meta(),
                    receiver.Cache, FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(!pulled.Succeeded, "A changed source must stop the download.");
                FileTransferTests.Assert(pulled.Reason == "source_changed",
                    "The reason must name the changed source, not a generic failure (" + pulled.Reason + ").");
                FileTransferTests.Assert(pulled.CachedPaths.Count == 0, "Nothing may be cached from a changed source.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void AnnounceNeedsPairing()
        {
            var workspace = NewWorkspace("announce-unpaired");
            Peer receiver = null;
            Peer stranger = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                stranger = NewPeer(workspace, "stranger", "STRANGER");
                var source = Path.Combine(workspace, "secret.txt");
                File.WriteAllText(source, "payload");
                var meta = NewMeta(Guid.NewGuid().ToString("N"), stranger.Identity.DeviceId, source, 3600000);

                var target = new FileTransferPairedDevice();
                target.DeviceId = receiver.Identity.DeviceId;
                target.Name = "RECEIVER";
                target.CertificatePin = receiver.Identity.CertificatePin;
                target.Address = "127.0.0.1";
                target.Port = receiver.Endpoint.Port;
                var refused = FileTransferClipAnnouncer.Announce(stranger.Identity, target, meta,
                    stranger.Endpoint.Port, null);
                FileTransferTests.Assert(!refused.Succeeded, "An unpaired device must not announce a clip.");
                // An unknown certificate is refused at the handshake, before the greeting can even be
                // read, which is what keeps the listener from touching disk for a stranger.
                FileTransferTests.Assert(refused.Reason == "connection_failed" ||
                    refused.Reason == "pair_required",
                    "The refusal must be a refused connection or a pairing request, not a stored clip (" +
                    refused.Reason + ").");
                FileTransferTests.Assert(receiver.Store.Find(meta.ClipId) == null,
                    "Nothing may be stored from an unpaired device.");
            }
            finally
            {
                DisposePeer(stranger);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void AnnounceRefusesExpiredClip()
        {
            var workspace = NewWorkspace("announce-expired");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                Pair(receiver, sender);
                var source = Path.Combine(workspace, "old.txt");
                File.WriteAllText(source, "old");
                var clipId = Guid.NewGuid().ToString("N");
                var meta = NewMeta(clipId, sender.Identity.DeviceId, source, 0);
                meta.ExpiresUnixMs = FileTransferProtocol.NowUnixMs() - 1000;

                var refused = FileTransferClipAnnouncer.Announce(sender.Identity, DeviceOf(sender), meta,
                    sender.Endpoint.Port, null);
                FileTransferTests.Assert(!refused.Succeeded, "An expired clip must be refused.");
                FileTransferTests.Assert(refused.Reason == "clip_expired",
                    "The refusal must name the expiry (" + refused.Reason + ").");
                FileTransferTests.Assert(receiver.Store.Find(clipId) == null,
                    "An expired clip must not be stored.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }
    }
}