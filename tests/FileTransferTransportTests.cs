using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Text;
using System.Threading;

namespace Clipman.Tests
{
    /// <summary>
    /// Phase 2 tests. Two real endpoints on this machine pair over TLS and exchange real files, so
    /// the framing, certificate pinning, chunk acknowledgements and resume path are exercised end to
    /// end rather than described.
    /// </summary>
    internal static class FileTransferTransportTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("two endpoints pair with a six-digit code", EndpointsPairWithCode);
            run("a pairing request pairs after the other device approves it", EndpointsPairWithApproval);
            run("a declined pairing request leaves both devices unpaired", PairingRequestCanBeDeclined);
            run("pairing refuses a wrong code and closes the window", PairingRefusesWrongCode);
            run("an unpaired device cannot reach the transfer endpoint", UnpairedDeviceIsRefused);
            run("a paired transfer delivers verified files and folders", PairedTransferDelivers);
            run("clipboard text travels as a marked one-file transfer", TextPayloadDelivers);
            run("a manifest keeps the text payload flag across JSON", ManifestKeepsTextPayload);
            run("an interrupted transfer resumes from the chunks on disk", InterruptedTransferResumes);
            run("cancelling a transfer stops it before completion", CancellingStopsTransfer);
            if (string.Equals(Environment.GetEnvironmentVariable("CLIPMAN_PERF_TESTS"), "1", StringComparison.Ordinal))
            {
                run("a large transfer completes at LAN speed", LargeTransferThroughput);
            }
        }

        private sealed class Peer
        {
            public FileTransferIdentity Identity;
            public FileTransferTrustStore Trust;
            public FileTransferCache Cache;
            public FileTransferEndpoint Endpoint;
            public string Root;
        }

        private static Peer NewPeer(string workspace, string label, string name)
        {
            var root = Path.Combine(workspace, label);
            Directory.CreateDirectory(root);
            var peer = new Peer { Root = root };
            peer.Identity = FileTransferIdentity.LoadOrCreate(Path.Combine(root, "identity"), name);
            peer.Trust = new FileTransferTrustStore(Path.Combine(root, "trust"));
            peer.Cache = new FileTransferCache(Path.Combine(root, "cache"), 5L * 1024L * 1024L * 1024L, TimeSpan.FromHours(24));
            peer.Endpoint = new FileTransferEndpoint(peer.Identity, peer.Trust, peer.Cache, FileTransferLimits.Default(),
                delegate { return true; },
                delegate(string message, Exception error)
                {
                    Console.WriteLine("    transport log: " + message +
                        (error == null ? string.Empty : " [" + error.GetType().Name + "]"));
                });
            peer.Endpoint.Start(IPAddress.Loopback, 0);
            return peer;
        }

        private static void DisposePeer(Peer peer)
        {
            if (peer == null) return;
            try { peer.Endpoint.Dispose(); } catch { }
            try { peer.Identity.Dispose(); } catch { }
        }

        private static void EndpointsPairWithApproval()
        {
            var workspace = NewWorkspace("pair-approval");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                FileTransferPairRequest seen = null;
                receiver.Endpoint.PairRequestApprover = delegate(FileTransferPairRequest request)
                {
                    seen = request;
                    return true;
                };

                var result = FileTransferPairingSession.Request(sender.Identity, "127.0.0.1",
                    receiver.Endpoint.Port, receiver.Identity.DeviceId, string.Empty, sender.Endpoint.Port,
                    null, null);
                FileTransferTests.Assert(result.Succeeded,
                    "Approving the request must pair the devices: " + result.Message);
                FileTransferTests.Assert(seen != null, "The receiving device must be asked before anything is trusted.");
                FileTransferTests.Assert(seen.DeviceId == sender.Identity.DeviceId,
                    "The prompt must identify the requesting device.");
                FileTransferTests.Assert(seen.CertificatePin == sender.Identity.CertificatePin,
                    "The prompt must carry the requesting certificate pin.");
                FileTransferTests.Assert(seen.Fingerprint.Length == 19,
                    "The prompt must show a readable certificate fingerprint.");
                FileTransferTests.Assert(result.DeviceId == receiver.Identity.DeviceId,
                    "The sender must learn the receiving device id.");
                FileTransferTests.Assert(result.CertificatePin == receiver.Identity.CertificatePin,
                    "The sender must pin the receiving certificate.");
                FileTransferTests.Assert(!result.AlreadyPaired, "A first pairing is not an existing pairing.");

                sender.Trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, "127.0.0.1",
                    receiver.Endpoint.Port);
                var stored = receiver.Trust.Snapshot();
                FileTransferTests.Assert(stored.Count == 1 &&
                    stored[0].CertificatePin == sender.Identity.CertificatePin,
                    "The receiver must remember the approved device.");
                FileTransferTests.Assert(stored[0].Preferred, "The first paired device becomes the preferred target.");
                FileTransferTests.Assert(stored[0].Port == sender.Endpoint.Port,
                    "The receiver must record the sender's listening port, not its own (" + stored[0].Port +
                    " instead of " + sender.Endpoint.Port + ").");

                var askedAgain = false;
                receiver.Endpoint.PairRequestApprover = delegate { askedAgain = true; return false; };
                var again = FileTransferPairingSession.Request(sender.Identity, "127.0.0.1",
                    receiver.Endpoint.Port, receiver.Identity.DeviceId, receiver.Identity.CertificatePin,
                    sender.Endpoint.Port, null, null);
                FileTransferTests.Assert(again.Succeeded && again.AlreadyPaired,
                    "A second request from a trusted device must succeed without another prompt: " + again.Message);
                FileTransferTests.Assert(!askedAgain, "A trusted device must not ask the user again.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void PairingRequestCanBeDeclined()
        {
            var workspace = NewWorkspace("pair-declined");
            Peer receiver = null;
            Peer stranger = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                stranger = NewPeer(workspace, "stranger", "STRANGER");
                var asked = false;
                receiver.Endpoint.PairRequestApprover = delegate { asked = true; return false; };

                var result = FileTransferPairingSession.Request(stranger.Identity, "127.0.0.1",
                    receiver.Endpoint.Port, receiver.Identity.DeviceId, string.Empty, stranger.Endpoint.Port,
                    null, null);
                FileTransferTests.Assert(asked, "The user must be asked before the request is refused.");
                FileTransferTests.Assert(!result.Succeeded, "A declined request must not pair.");
                FileTransferTests.Assert(result.Reason == "pairing_declined",
                    "A declined request must report that it was declined, not a transport failure (got " +
                    result.Reason + ": " + result.Message + ").");
                FileTransferTests.Assert(receiver.Trust.Snapshot().Count == 0,
                    "Nothing may be trusted after a declined request.");
            }
            finally
            {
                DisposePeer(stranger);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void EndpointsPairWithCode()
        {
            var workspace = NewWorkspace("pair");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                var code = receiver.Endpoint.BeginPairing();
                FileTransferTests.Assert(code.Length == 6, "The pair code must be six digits.");

                var result = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1", receiver.Endpoint.Port,
                    code, null);
                FileTransferTests.Assert(result.Succeeded, "Pairing must succeed with the right code: " + result.Message);
                FileTransferTests.Assert(result.CertificatePin.Length == 64, "Pairing must return a certificate pin.");
                sender.Trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, "127.0.0.1", receiver.Endpoint.Port);

                FileTransferTests.Assert(sender.Trust.IsTrusted(result.CertificatePin), "The sender must trust the receiver.");
                var stored = receiver.Trust.Snapshot();
                FileTransferTests.Assert(stored.Count == 1, "The receiver must remember exactly one paired device.");
                FileTransferTests.Assert(stored[0].CertificatePin == sender.Identity.CertificatePin,
                    "The receiver must pin the sender's certificate.");
                FileTransferTests.Assert(stored[0].Preferred, "The first paired device becomes the preferred target.");
                FileTransferTests.Assert(!receiver.Endpoint.PairingOpen, "A successful pairing closes the window.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void PairingRefusesWrongCode()
        {
            var workspace = NewWorkspace("pair-wrong");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                var code = receiver.Endpoint.BeginPairing();
                var wrong = code == "000000" ? "111111" : "000000";

                var result = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1", receiver.Endpoint.Port,
                    wrong, null);
                FileTransferTests.Assert(!result.Succeeded, "A wrong code must not pair.");
                FileTransferTests.Assert(!sender.Trust.IsTrusted(result.CertificatePin), "Nothing may be trusted after a failure.");
                FileTransferTests.Assert(receiver.Trust.Snapshot().Count == 0, "The receiver must not remember a failed pairing.");

                for (var attempt = 0; attempt < FileTransferPairingSession.MaximumAttempts; attempt++)
                {
                    FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1", receiver.Endpoint.Port, wrong, null);
                }
                FileTransferTests.Assert(!receiver.Endpoint.PairingOpen,
                    "Repeated wrong codes must close the pairing window.");
                var after = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1", receiver.Endpoint.Port, code, null);
                FileTransferTests.Assert(!after.Succeeded && after.Reason.Length > 0,
                    "A closed window must refuse pairing even with the right code.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void UnpairedDeviceIsRefused()
        {
            var workspace = NewWorkspace("unpaired");
            Peer receiver = null;
            Peer stranger = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                stranger = NewPeer(workspace, "stranger", "STRANGER");
                var secret = Path.Combine(workspace, "secret.txt");
                WriteFixture(secret, "do not send");
                var scan = FileTransferScanner.Scan(new[] { secret }, OptionsFor(stranger));
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan.");

                // The stranger pretends to know the receiver but its trust store is empty.
                var fakePeer = new FileTransferPairedDevice
                {
                    DeviceId = receiver.Identity.DeviceId,
                    Name = "RECEIVER",
                    Address = "127.0.0.1",
                    Port = receiver.Endpoint.Port,
                    CertificatePin = receiver.Identity.CertificatePin
                };
                var result = FileTransferSession.Send(stranger.Identity, stranger.Trust, fakePeer,
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(!result.Succeeded, "An unpaired device must not be able to start a transfer.");
                FileTransferTests.Assert(result.Message.Length > 0, "The refusal needs a message a person can read.");
                var wroteAnyTask = Directory.Exists(receiver.Cache.IncomingRoot) &&
                    Directory.GetDirectories(receiver.Cache.IncomingRoot).Length > 0;
                FileTransferTests.Assert(!wroteAnyTask, "Nothing may be written for a refused device.");
            }
            finally
            {
                DisposePeer(stranger);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void PairedTransferDelivers()
        {
            var workspace = NewWorkspace("transfer");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                PairTogether(sender, receiver);

                var tree = Path.Combine(workspace, "selection", "资料");
                Directory.CreateDirectory(Path.Combine(tree, "empty folder"));
                Directory.CreateDirectory(Path.Combine(tree, "nested"));
                WriteFixture(Path.Combine(tree, "中文.txt"), "中文内容 alpha");
                WriteFixture(Path.Combine(tree, "nested", "binary.bin"), new string('z', 300000));

                var completed = new ManualResetEvent(false);
                FileTransferSessionResult received = null;
                receiver.Endpoint.Completed += delegate(object sender2, FileTransferCompletedEventArgs args)
                {
                    received = args.Result;
                    completed.Set();
                };

                var scan = FileTransferScanner.Scan(new[] { tree }, OptionsFor(sender));
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan: " + scan.ErrorMessage);
                var target = sender.Trust.PreferredDevice();
                FileTransferTests.Assert(target != null && target.Address.Length > 0, "The paired device needs an address.");

                var result = FileTransferSession.Send(sender.Identity, sender.Trust, target,
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(result.Succeeded, "The transfer must succeed: " + result.Message);
                FileTransferTests.Assert(result.TlsVersion == "TLS 1.2" || result.TlsVersion == "TLS 1.3",
                    "The connection must use TLS (got " + result.TlsVersion + ").");
                FileTransferTests.Assert(result.State == FileTransferTaskState.Completed,
                    "The sender must see COMPLETED, not an earlier state.");

                FileTransferTests.Assert(completed.WaitOne(15000), "The receiver must announce the completed transfer.");
                FileTransferTests.Assert(received != null && received.Succeeded, "The receiver must report success.");
                FileTransferTests.Assert(received.PublishPaths.Count == 1, "One folder selection publishes one path.");
                var published = received.PublishPaths[0];
                FileTransferTests.Assert(File.ReadAllText(Path.Combine(published, "中文.txt")) == "中文内容 alpha",
                    "Text files must arrive byte for byte.");
                FileTransferTests.Assert(new FileInfo(Path.Combine(published, "nested", "binary.bin")).Length == 300000,
                    "Large files must keep their length.");
                FileTransferTests.Assert(Directory.Exists(Path.Combine(published, "empty folder")),
                    "Empty folders must survive.");
                FileTransferTests.Assert(!Directory.EnumerateFiles(published, "*.clipvault-part", SearchOption.AllDirectories).Any(),
                    "No partial files may remain.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ManifestKeepsTextPayload()
        {
            var manifest = new FileTransferManifest();
            manifest.TransferId = FileTransferManifest.NewTransferId();
            manifest.SourceDeviceId = "did:clipman:cert:test";
            manifest.SourceDeviceName = "TEST";
            manifest.RootName = "Clipboard-text.txt";
            manifest.Payload = FileTransferProtocol.PayloadText;
            var entry = new FileTransferEntry();
            entry.EntryId = "e1";
            entry.RelativePath = "Clipboard-text.txt";
            entry.Type = FileTransferProtocol.EntryFile;
            entry.Size = 5;
            entry.Sha256 = new string('a', 64);
            manifest.Entries.Add(entry);

            string error;
            var parsed = FileTransferManifest.FromJson(manifest.ToJson(), out error);
            FileTransferTests.Assert(parsed != null, "A text manifest must parse: " + error);
            FileTransferTests.Assert(parsed.Payload == FileTransferProtocol.PayloadText,
                "The text payload flag must survive the round trip.");
            FileTransferTests.Assert(plainManifestPayload() == FileTransferProtocol.PayloadFiles,
                "A manifest without the flag reads as a file payload.");
        }

        private static string plainManifestPayload()
        {
            var manifest = new FileTransferManifest();
            manifest.TransferId = FileTransferManifest.NewTransferId();
            manifest.SourceDeviceId = "did:clipman:cert:test";
            manifest.SourceDeviceName = "TEST";
            manifest.RootName = "file.txt";
            var entry = new FileTransferEntry();
            entry.EntryId = "e1";
            entry.RelativePath = "file.txt";
            entry.Type = FileTransferProtocol.EntryFile;
            entry.Size = 5;
            entry.Sha256 = new string('a', 64);
            manifest.Entries.Add(entry);
            string error;
            var parsed = FileTransferManifest.FromJson(manifest.ToJson(), out error);
            FileTransferTests.Assert(parsed != null, "A plain manifest must parse: " + error);
            return parsed.Payload;
        }

        private static void TextPayloadDelivers()
        {
            var workspace = NewWorkspace("text-payload");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                PairTogether(sender, receiver);

                var file = Path.Combine(workspace, "clipboard-text.txt");
                File.WriteAllText(file, "第一行\nsecond line", new UTF8Encoding(false));

                var completed = new ManualResetEvent(false);
                FileTransferSessionResult received = null;
                receiver.Endpoint.Completed += delegate(object sender2, FileTransferCompletedEventArgs args)
                {
                    received = args.Result;
                    completed.Set();
                };

                var scan = FileTransferScanner.Scan(new[] { file }, OptionsFor(sender));
                FileTransferTests.Assert(scan.Succeeded, "The text fixture must scan: " + scan.ErrorMessage);
                var manifest = scan.Manifest;
                manifest.Payload = FileTransferProtocol.PayloadText;
                manifest.RootName = "Clipboard-text.txt";

                var target = sender.Trust.PreferredDevice();
                var result = FileTransferSession.Send(sender.Identity, sender.Trust, target,
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(result.Succeeded, "The text transfer must succeed: " + result.Message);
                FileTransferTests.Assert(completed.WaitOne(15000), "The receiver must announce the text transfer.");
                FileTransferTests.Assert(received != null && received.Succeeded, "The receiver must accept the text.");
                FileTransferTests.Assert(received.Manifest.Payload == FileTransferProtocol.PayloadText,
                    "The receiver must see the text payload flag.");
                FileTransferTests.Assert(received.PublishPaths.Count == 1, "Text arrives as one path to read.");
                FileTransferTests.Assert(File.ReadAllText(received.PublishPaths[0], Encoding.UTF8) == "第一行\nsecond line",
                    "The received text must match byte for byte.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void InterruptedTransferResumes()
        {
            var workspace = NewWorkspace("resume-wire");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                PairTogether(sender, receiver);

                var file = Path.Combine(workspace, "big.bin");
                var bytes = new byte[600000];
                for (var index = 0; index < bytes.Length; index++) bytes[index] = (byte)(index % 253);
                File.WriteAllBytes(file, bytes);

                var scan = FileTransferScanner.Scan(new[] { file }, OptionsFor(sender));
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan.");
                var manifest = scan.Manifest;

                // Stand in for a session that died after its first chunk: the cache already holds the
                // task folder and one verified chunk.
                var partial = new FileTransferReceiver(receiver.Cache, manifest, FileTransferLimits.Default(),
                    sender.Identity.DeviceId, sender.Identity.Name);
                string reason;
                string message;
                FileTransferTests.Assert(partial.Prepare(out reason, out message), "Partial prepare failed: " + message);
                partial.BeginTransfer();
                var chunkSize = manifest.ChunkSize;
                var firstLength = (int)manifest.ChunkLength(manifest.Entries[0], 0);
                var first = new byte[firstLength];
                Buffer.BlockCopy(bytes, 0, first, 0, firstLength);
                FileTransferTests.Assert(partial.TryWriteChunk(0, 0, first, FileTransferHashing.HashBytes(first, 0, first.Length),
                    out reason, out message), "The partial chunk must be accepted: " + message);

                var completed = new ManualResetEvent(false);
                FileTransferSessionResult received = null;
                receiver.Endpoint.Completed += delegate(object sender2, FileTransferCompletedEventArgs args)
                {
                    received = args.Result;
                    completed.Set();
                };

                var result = FileTransferSession.Send(sender.Identity, sender.Trust, sender.Trust.PreferredDevice(),
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(result.Succeeded, "A resumed transfer must succeed: " + result.Message);
                FileTransferTests.Assert(completed.WaitOne(15000), "The receiver must announce the resumed transfer.");
                FileTransferTests.Assert(received != null && File.ReadAllBytes(received.PublishPaths[0]).SequenceEqual(bytes),
                    "The resumed file must match the source byte for byte.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void CancellingStopsTransfer()
        {
            var workspace = NewWorkspace("cancel");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                PairTogether(sender, receiver);

                var file = Path.Combine(workspace, "many.bin");
                var bytes = new byte[9 * 1024 * 1024];
                for (var index = 0; index < bytes.Length; index++) bytes[index] = (byte)(index % 199);
                File.WriteAllBytes(file, bytes);

                var scan = FileTransferScanner.Scan(new[] { file }, OptionsFor(sender));
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan.");

                var cancelled = false;
                Action<FileTransferProgress> progress = delegate(FileTransferProgress value)
                {
                    if (value.BytesTransferred > 0) cancelled = true;
                };
                var result = FileTransferSession.Send(sender.Identity, sender.Trust, sender.Trust.PreferredDevice(),
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(),
                    delegate { return Volatile.Read(ref cancelled); }, progress);
                FileTransferTests.Assert(!result.Succeeded, "A cancelled transfer must not report success.");
                FileTransferTests.Assert(result.Cancelled || result.State == FileTransferTaskState.Cancelled,
                    "The result must be reported as cancelled (was " + result.State + ").");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void LargeTransferThroughput()
        {
            var workspace = NewWorkspace("perf");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                PairTogether(sender, receiver);

                var file = Path.Combine(workspace, "large.bin");
                const int size = 128 * 1024 * 1024;
                using (var stream = new FileStream(file, FileMode.Create, FileAccess.Write))
                {
                    var block = new byte[1024 * 1024];
                    for (var index = 0; index < block.Length; index++) block[index] = (byte)(index % 251);
                    for (var written = 0; written < size; written += block.Length) stream.Write(block, 0, block.Length);
                }
                var scan = FileTransferScanner.Scan(new[] { file }, OptionsFor(sender));
                FileTransferTests.Assert(scan.Succeeded, "The large fixture must scan.");

                var started = DateTime.UtcNow;
                var result = FileTransferSession.Send(sender.Identity, sender.Trust, sender.Trust.PreferredDevice(),
                    FileTransferSourceSet.FromScan(scan), FileTransferLimits.Default(), null, null);
                var elapsed = DateTime.UtcNow - started;
                FileTransferTests.Assert(result.Succeeded, "The large transfer must succeed: " + result.Message);
                var megabytes = 128.0 / Math.Max(0.001, elapsed.TotalSeconds);
                Console.WriteLine("    throughput: " + megabytes.ToString("0.0") + " MiB/s over TLS " + result.TlsVersion +
                    " (" + elapsed.TotalMilliseconds.ToString("0") + " ms)");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void PairTogether(Peer sender, Peer receiver)
        {
            var code = receiver.Endpoint.BeginPairing();
            var result = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1", receiver.Endpoint.Port, code, null);
            FileTransferTests.Assert(result.Succeeded, "Test pairing failed: " + result.Message);
            sender.Trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, "127.0.0.1", receiver.Endpoint.Port);
        }

        private static FileTransferScanner.ScanOptions OptionsFor(Peer peer)
        {
            var options = new FileTransferScanner.ScanOptions();
            options.SourceDeviceId = peer.Identity.DeviceId;
            options.SourceDeviceName = peer.Identity.Name;
            return options;
        }

        private static string NewWorkspace(string label)
        {
            var path = Path.Combine(Path.GetTempPath(), "ClipVaultWire-" + label + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(path);
            return path;
        }

        private static string WriteFixture(string path, string contents)
        {
            var directory = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
            FileTransferTests.WriteTextFile(path, contents);
            return path;
        }
    }
}