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
    /// Interactive cross-process harness for real Windows C# (.NET Framework 4 / Schannel)
    /// interoperability tests against the Android Kotlin implementation.
    /// </summary>
    internal static class WindowsInteropHarness
    {
        private static readonly object QueueSync = new object();
        private static readonly Queue<FileTransferCompletedEventArgs> ReceivedQueue =
            new Queue<FileTransferCompletedEventArgs>();

        private static string workDir;
        private static FileTransferIdentity identity;
        private static FileTransferTrustStore trust;
        private static FileTransferCache cache;
        private static FileTransferClipStore store;
        private static FileTransferEndpoint endpoint;
        private static FileTransferDiscovery liveDiscovery;
        private static volatile bool approveRequests = true;

        public static int Main(string[] args)
        {
            Console.InputEncoding = Encoding.UTF8;
            Console.OutputEncoding = Encoding.UTF8;

            string line;
            while ((line = Console.ReadLine()) != null)
            {
                if (string.IsNullOrWhiteSpace(line)) continue;
                line = line.TrimStart('\uFEFF');
                var parts = line.Split(' ');
                var cmd = parts[0].ToUpperInvariant();
                try
                {
                    if (cmd == "QUIT")
                    {
                        Cleanup();
                        Console.WriteLine("OK");
                        return 0;
                    }
                    HandleCommand(cmd, parts);
                }
                catch (Exception ex)
                {
                    Console.WriteLine("ERR message=" + B64(ex.ToString()));
                }
            }
            Cleanup();
            return 0;
        }

        private static void HandleCommand(string cmd, string[] parts)
        {
            switch (cmd)
            {
                case "START":
                {
                    // START <workDirB64> <nameB64> <allow|deny> [bindIp]
                    workDir = UnB64(parts[1]);
                    var name = UnB64(parts[2]);
                    approveRequests = string.Equals(parts[3], "allow", StringComparison.OrdinalIgnoreCase);
                    var bindAddress = parts.Length > 4 && !string.IsNullOrWhiteSpace(parts[4])
                        ? IPAddress.Parse(parts[4])
                        : IPAddress.Loopback;
                    Directory.CreateDirectory(workDir);
                    identity = FileTransferIdentity.LoadOrCreate(Path.Combine(workDir, "identity"), name);
                    trust = new FileTransferTrustStore(Path.Combine(workDir, "trust.json"));
                    cache = new FileTransferCache(Path.Combine(workDir, "cache"), 256L * 1024L * 1024L,
                        TimeSpan.FromHours(24));
                    store = new FileTransferClipStore(Path.Combine(workDir, "clips.json"), true);
                    endpoint = new FileTransferEndpoint(identity, trust, cache, FileTransferLimits.Default(),
                        delegate { return true; },
                        delegate(string msg, Exception err)
                        {
                            Console.Error.WriteLine("[WIN] " + msg + (err == null ? "" : " | " + err.GetType().Name + ": " + err.Message));
                        });
                    endpoint.Inbox = store;
                    endpoint.Outbox = store;
                    endpoint.PairRequestApprover = delegate { return approveRequests; };
                    endpoint.Completed += delegate(object sender, FileTransferCompletedEventArgs ev)
                    {
                        lock (QueueSync)
                        {
                            ReceivedQueue.Enqueue(ev);
                            Monitor.PulseAll(QueueSync);
                        }
                    };
                    endpoint.Start(bindAddress, 0);
                    Console.WriteLine("READY port=" + endpoint.Port +
                        " pin=" + identity.CertificatePin +
                        " deviceId=" + identity.DeviceId);
                    break;
                }
                case "DISCOVERY_START":
                {
                    if (liveDiscovery != null)
                    {
                        try { liveDiscovery.Dispose(); } catch { }
                        liveDiscovery = null;
                    }
                    liveDiscovery = new FileTransferDiscovery(delegate(string msg, Exception err)
                    {
                        Console.Error.WriteLine("[WIN DISC] " + msg + (err == null ? "" : ": " + err.Message));
                    });
                    liveDiscovery.Start(endpoint.Port, identity.DeviceId, identity.Name, identity.CertificatePin);
                    Console.WriteLine("OK running=" + liveDiscovery.Running + " error=" + B64(liveDiscovery.LastError));
                    break;
                }
                case "DISCOVERY_PEERS":
                {
                    if (liveDiscovery == null)
                    {
                        Console.WriteLine("OK count=0 peers=");
                    }
                    else
                    {
                        var list = liveDiscovery.Peers();
                        var lines = list.Select(p =>
                            string.Join("|", new[]
                            {
                                p.DeviceId ?? string.Empty,
                                p.Name ?? string.Empty,
                                p.Address ?? string.Empty,
                                p.Port.ToString(),
                                p.CertificatePin ?? string.Empty,
                                p.SupportsMetadataFirst.ToString()
                            })).ToArray();
                        Console.WriteLine("OK count=" + list.Count + " peers=" + B64(string.Join("\n", lines)));
                    }
                    break;
                }
                case "DISCOVERY_STOP":
                {
                    if (liveDiscovery != null)
                    {
                        try { liveDiscovery.Stop(); } catch { }
                        try { liveDiscovery.Dispose(); } catch { }
                        liveDiscovery = null;
                    }
                    Console.WriteLine("OK");
                    break;
                }
                case "SET_APPROVE":
                {
                    approveRequests = string.Equals(parts[1], "allow", StringComparison.OrdinalIgnoreCase);
                    Console.WriteLine("OK approve=" + approveRequests);
                    break;
                }
                case "DNS_ANNOUNCE":
                {
                    // DNS_ANNOUNCE <port> <deviceId> <nameB64> <pin>
                    var port = int.Parse(parts[1]);
                    var did = parts[2];
                    var name = UnB64(parts[3]);
                    var pin = parts[4];
                    using (var discovery = new FileTransferDiscovery(null))
                    {
                        var pkt = discovery.BuildAnnouncementForTest(port, did, name, pin);
                        Console.WriteLine("OK packet=" + Convert.ToBase64String(pkt));
                    }
                    break;
                }
                case "DNS_OBSERVE":
                {
                    var pkt = Convert.FromBase64String(parts[1]);
                    using (var discovery = new FileTransferDiscovery(null))
                    {
                        discovery.ObservePacketForTest(pkt);
                        var peers = discovery.PeersSnapshotForTest();
                        if (peers.Count == 0)
                        {
                            Console.WriteLine("OK count=0");
                        }
                        else
                        {
                            var p = peers[0];
                            Console.WriteLine("OK count=" + peers.Count +
                                " deviceId=" + p.DeviceId +
                                " name=" + B64(p.Name) +
                                " address=" + p.Address +
                                " port=" + p.Port +
                                " pin=" + p.CertificatePin +
                                " v3=" + p.SupportsMetadataFirst);
                        }
                    }
                    break;
                }
                case "DNS_DECODE_QUERY":
                {
                    var pkt = Convert.FromBase64String(parts[1]);
                    var msg = FileTransferDns.Decode(pkt, pkt.Length);
                    if (msg.Questions.Count == 0)
                    {
                        Console.WriteLine("OK qcount=0");
                    }
                    else
                    {
                        var q = msg.Questions[0];
                        Console.WriteLine("OK qcount=" + msg.Questions.Count +
                            " id=" + msg.Id +
                            " qname=" + q.Name +
                            " qtype=" + q.Type +
                            " qu=" + ((q.Class & 0x8000) != 0));
                    }
                    break;
                }
                case "PAIR_REQUEST":
                {
                    // PAIR_REQUEST <host> <port> <expectedDeviceId> <expectedPin>
                    var host = parts[1];
                    var port = int.Parse(parts[2]);
                    var expectedId = parts.Length > 3 && parts[3] != "-" ? parts[3] : string.Empty;
                    var expectedPin = parts.Length > 4 && parts[4] != "-" ? parts[4] : string.Empty;
                    var result = FileTransferPairingSession.Request(identity, host, port, expectedId, expectedPin,
                        endpoint.Port, null, delegate(string m, Exception e)
                        {
                            Console.Error.WriteLine("[WIN PAIR] " + m + (e == null ? "" : ": " + e.Message));
                        });
                    if (result.Succeeded)
                    {
                        trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, host, port);
                    }
                    var list = trust.Snapshot();
                    var peerPort = list.Count > 0 ? list[0].Port : 0;
                    Console.WriteLine("OK succeeded=" + result.Succeeded +
                        " alreadyPaired=" + result.AlreadyPaired +
                        " reason=" + result.Reason +
                        " message=" + B64(result.Message) +
                        " trustCount=" + list.Count +
                        " peerPort=" + peerPort);
                    break;
                }
                case "TRUST_UPSERT":
                {
                    // TRUST_UPSERT <pin> <deviceId> <nameB64> <host> <port> [ignored]
                    var pin = parts[1];
                    var did = parts[2];
                    var name = UnB64(parts[3]);
                    var host = parts[4];
                    var port = int.Parse(parts[5]);
                    trust.Upsert(pin, did, name, host, port);
                    Console.WriteLine("OK trustCount=" + trust.Snapshot().Count);
                    break;
                }
                case "ANNOUNCE_CLIP":
                {
                    // ANNOUNCE_CLIP <host> <port> <peerPin> <peerDid> <chunkSize> <pathsB64JoinedByPipe>
                    var host = parts[1];
                    var port = int.Parse(parts[2]);
                    var peerPin = parts[3];
                    var peerDid = parts[4];
                    var chunkSize = int.Parse(parts[5]);
                    var pathStrings = UnB64(parts[6]).Split('|');

                    var clipId = Guid.NewGuid().ToString("N");
                    var created = FileTransferProtocol.NowUnixMs();
                    var clipFiles = new List<FileTransferClipFile>();
                    for (var i = 0; i < pathStrings.Length; i++)
                    {
                        var info = new FileInfo(pathStrings[i]);
                        var fname = Path.GetFileName(pathStrings[i]);
                        var ext = FileTransferFilter.ExtensionOf(fname);
                        var cf = new FileTransferClipFile
                        {
                            EntryIndex = i,
                            RelativeName = fname,
                            Extension = ext,
                            MimeType = FileTransferMime.TypeOf(ext),
                            Size = info.Length,
                            ModifiedUnixMs = FileTransferService.ToUnixMilliseconds(info.LastWriteTimeUtc),
                            Sha256 = string.Empty
                        };
                        clipFiles.Add(cf);
                    }
                    var meta = FileTransferClipMeta.FromSelection(clipId, identity.DeviceId,
                        FileTransferClipMeta.ModeOnDemand, clipFiles, chunkSize, created, created + 3600000L);
                    var record = FileTransferClipStore.FromMeta(meta, identity.Name,
                        FileTransferClipRecord.StateWaitingDownload);
                    for (var i = 0; i < pathStrings.Length; i++) record.SourcePaths[i] = pathStrings[i];
                    store.Upsert(record);
                    store.Save();

                    var target = new FileTransferPairedDevice
                    {
                        DeviceId = peerDid,
                        Name = "ANDROID",
                        CertificatePin = peerPin,
                        Address = host,
                        Port = port
                    };
                    var res = FileTransferClipAnnouncer.Announce(identity, target, meta, endpoint.Port, null);
                    Console.WriteLine("OK succeeded=" + res.Succeeded +
                        " alreadyCached=" + res.AlreadyCached +
                        " reason=" + res.Reason +
                        " message=" + B64(res.Message) +
                        " clipId=" + clipId);
                    break;
                }
                case "SEND_TEXT":
                {
                    // SEND_TEXT <host> <port> <peerPin> <peerDid> <textB64>
                    var host = parts[1];
                    var port = int.Parse(parts[2]);
                    var peerPin = parts[3];
                    var peerDid = parts[4];
                    var text = UnB64(parts[5]);

                    var tmp = Path.Combine(workDir, "send-text-" + Guid.NewGuid().ToString("N") + ".txt");
                    File.WriteAllText(tmp, text, new UTF8Encoding(false));
                    try
                    {
                        var options = new FileTransferScanner.ScanOptions
                        {
                            Limits = FileTransferLimits.Default(),
                            SourceDeviceId = identity.DeviceId,
                            SourceDeviceName = identity.Name,
                            LifetimeMilliseconds = 3600000L,
                            ChunkSize = FileTransferProtocol.DefaultChunkSize
                        };
                        var scan = FileTransferScanner.Scan(new[] { tmp }, options);
                        if (!scan.Succeeded) throw new InvalidOperationException("Scan failed: " + scan.ErrorMessage);
                        scan.Manifest.Payload = FileTransferProtocol.PayloadText;
                        scan.Manifest.RootName = "Clipboard-text.txt";
                        var source = FileTransferSourceSet.FromScan(scan);
                        var target = new FileTransferPairedDevice
                        {
                            DeviceId = peerDid,
                            Name = "ANDROID",
                            CertificatePin = peerPin,
                            Address = host,
                            Port = port
                        };
                        var res = FileTransferSession.Send(identity, trust, target, source, FileTransferLimits.Default(), null, null);
                        Console.WriteLine("OK succeeded=" + res.Succeeded +
                            " state=" + res.State +
                            " reason=" + res.Reason +
                            " message=" + B64(res.Message));
                    }
                    finally
                    {
                        try { File.Delete(tmp); } catch { }
                    }
                    break;
                }
                case "SEND_FILES":
                {
                    // SEND_FILES <host> <port> <peerPin> <peerDid> <chunkSize> <pathsB64JoinedByPipe>
                    var host = parts[1];
                    var port = int.Parse(parts[2]);
                    var peerPin = parts[3];
                    var peerDid = parts[4];
                    var chunkSize = int.Parse(parts[5]);
                    var paths = UnB64(parts[6]).Split('|');

                    var options = new FileTransferScanner.ScanOptions
                    {
                        Limits = FileTransferLimits.Default(),
                        SourceDeviceId = identity.DeviceId,
                        SourceDeviceName = identity.Name,
                        LifetimeMilliseconds = 3600000L,
                        ChunkSize = chunkSize
                    };
                    var scan = FileTransferScanner.Scan(paths, options);
                    if (!scan.Succeeded) throw new InvalidOperationException("Scan failed: " + scan.ErrorMessage);
                    var source = FileTransferSourceSet.FromScan(scan);
                    var target = new FileTransferPairedDevice
                    {
                        DeviceId = peerDid,
                        Name = "ANDROID",
                        CertificatePin = peerPin,
                        Address = host,
                        Port = port
                    };
                    var res = FileTransferSession.Send(identity, trust, target, source, FileTransferLimits.Default(), null, null);
                    Console.WriteLine("OK succeeded=" + res.Succeeded +
                        " state=" + res.State +
                        " reason=" + res.Reason +
                        " message=" + B64(res.Message));
                    break;
                }
                case "PULL_CLIP":
                {
                    // PULL_CLIP <host> <port> <peerPin> <peerDid> <clipId>
                    var host = parts[1];
                    var port = int.Parse(parts[2]);
                    var peerPin = parts[3];
                    var peerDid = parts[4];
                    var clipId = parts[5];

                    var record = store.Find(clipId);
                    if (record == null)
                    {
                        Console.WriteLine("OK succeeded=False reason=clip_unknown message=" + B64("") +
                            " paths=" + B64("") + " state=unknown");
                        break;
                    }
                    var meta = record.Meta();
                    if (meta == null)
                    {
                        Console.WriteLine("OK succeeded=False reason=clip_unreadable message=" + B64("") +
                            " paths=" + B64("") + " state=" + record.State);
                        break;
                    }

                    record.State = FileTransferClipRecord.StateTransferring;
                    store.Save();
                    var pullTarget = new FileTransferPairedDevice
                    {
                        DeviceId = peerDid,
                        Name = record.SourceDeviceName,
                        CertificatePin = peerPin,
                        Address = host,
                        Port = port
                    };
                    var pulled = FileTransferPullClient.Pull(identity, pullTarget, meta, cache,
                        FileTransferLimits.Default(), null, null);
                    if (pulled.Succeeded)
                    {
                        record.State = FileTransferClipRecord.StateCached;
                        record.CachedPaths = new List<string>(pulled.CachedPaths);
                        record.ErrorMessage = string.Empty;
                    }
                    else
                    {
                        record.State = FileTransferClipRecord.StateFailed;
                        record.ErrorMessage = pulled.Message;
                    }
                    record.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                    store.Save();
                    Console.WriteLine("OK succeeded=" + pulled.Succeeded +
                        " reason=" + pulled.Reason +
                        " message=" + B64(pulled.Message) +
                        " paths=" + B64(string.Join("|", pulled.CachedPaths)) +
                        " state=" + record.State);
                    break;
                }
                case "WAIT_RECEIVED":
                {
                    // WAIT_RECEIVED <timeoutMs>
                    var timeoutMs = int.Parse(parts[1]);
                    FileTransferCompletedEventArgs ev = null;
                    lock (QueueSync)
                    {
                        if (ReceivedQueue.Count == 0) Monitor.Wait(QueueSync, timeoutMs);
                        if (ReceivedQueue.Count > 0) ev = ReceivedQueue.Dequeue();
                    }
                    if (ev == null)
                    {
                        Console.WriteLine("OK found=false");
                    }
                    else
                    {
                        var payload = ev.Result.Manifest != null ? ev.Result.Manifest.Payload : string.Empty;
                        var paths = ev.Result.PublishPaths ?? new List<string>();
                        var textB64 = string.Empty;
                        if (string.Equals(payload, FileTransferProtocol.PayloadText, StringComparison.Ordinal) &&
                            paths.Count > 0 && File.Exists(paths[0]))
                        {
                            textB64 = B64(File.ReadAllText(paths[0], Encoding.UTF8));
                        }
                        Console.WriteLine("OK found=true payload=" + payload +
                            " count=" + paths.Count +
                            " paths=" + B64(string.Join("|", paths.ToArray())) +
                            " text=" + textB64);
                    }
                    break;
                }
                case "TRUST_INFO":
                {
                    var list = trust.Snapshot();
                    if (list.Count == 0)
                    {
                        Console.WriteLine("OK count=0");
                    }
                    else
                    {
                        var d = list[0];
                        Console.WriteLine("OK count=" + list.Count +
                            " deviceId=" + d.DeviceId +
                            " name=" + B64(d.Name) +
                            " pin=" + d.CertificatePin +
                            " address=" + d.Address +
                            " port=" + d.Port);
                    }
                    break;
                }
                default:
                    Console.WriteLine("ERR message=" + B64("Unknown command: " + cmd));
                    break;
            }
        }

        private static void Cleanup()
        {
            try { if (liveDiscovery != null) { liveDiscovery.Stop(); liveDiscovery.Dispose(); } } catch { }
            try { if (endpoint != null) endpoint.Dispose(); } catch { }
            try { if (identity != null) identity.Dispose(); } catch { }
        }

        private static string B64(string s)
        {
            return Convert.ToBase64String(Encoding.UTF8.GetBytes(s ?? string.Empty));
        }

        private static string UnB64(string s)
        {
            return Encoding.UTF8.GetString(Convert.FromBase64String(s));
        }
    }
}
