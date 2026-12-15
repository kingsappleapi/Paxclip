using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;

namespace Clipman.Tests
{
    /// <summary>
    /// M1.3 relay tests. The envelope and chunk rules are checked against the frozen vectors, and the
    /// HTTP client is driven against a real socket speaking HTTP/1.1, so "it compiles" is never taken
    /// for "it works".
    /// </summary>
    internal static class FileTransferRelayTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("relay chunk vectors agree with the frozen profile", RelayChunkVectors);
            run("a relay envelope opens only for the devices it was wrapped for", EnvelopeOpensOnlyForTargets);
            run("a revoked device is not wrapped into a new envelope", RevokedDeviceIsNotWrapped);
            run("a pairing code round trips through its QR text", PairingCodeRoundTrips);
            run("a tampered pairing proof is refused", PairingProofRejectsTampering);
            run("the relay client speaks HTTP/1.1 to a server", RelayClientSpeaksHttp);
            run("the relay client reports an exhausted quota", RelayClientReportsQuota);
            run("relay settings stay off until asked for", RelaySettingsDefaultOff);
        }

        private static void RelayChunkVectors()
        {
            var document = FileTransferJson.ParseObject(
                File.ReadAllText(Path.Combine(RepoRoot(), "tools", "file-transfer-vectors", "relay-chunk-cases.json"),
                    Encoding.UTF8));
            var cases = FileTransferJson.GetArray(document, "cases");
            FileTransferTests.Assert(cases.Count >= 3, "The relay chunk vectors must cover several slots.");
            for (var index = 0; index < cases.Count; index++)
            {
                var item = cases[index] as IDictionary<string, object>;
                var name = FileTransferJson.GetString(item, "name", "case " + index);
                var transferId = FileTransferJson.GetString(item, "transfer_id", string.Empty);
                var entry = FileTransferJson.GetInt(item, "entry_index", 0);
                var chunk = FileTransferJson.GetInt(item, "chunk_index", 0);
                var cek = FileTransferCrypto.ParseHex32(FileTransferJson.GetString(item, "cek_hex", string.Empty));
                var iv = FromHex(FileTransferJson.GetString(item, "iv_hex", string.Empty));
                var plaintext = Encoding.UTF8.GetBytes(FileTransferJson.GetString(item, "plaintext_utf8", string.Empty));
                var expectedAad = FileTransferJson.GetString(item, "aad", string.Empty);
                var aad = FileTransferCrypto.ChunkAad(transferId, entry, chunk);
                FileTransferTests.Assert(aad == expectedAad, name + ": the AAD spelling changed.");

                var sealedBytes = FileTransferCrypto.SealChunk(cek, iv, aad, plaintext);
                FileTransferTests.Assert(FileTransferCrypto.Hex(sealedBytes) ==
                    FileTransferJson.GetString(item, "sealed_hex", string.Empty),
                    name + ": the sealed chunk no longer matches the frozen vector.");

                byte[] opened;
                FileTransferTests.Assert(FileTransferCrypto.TryOpenChunk(cek, aad, sealedBytes, out opened),
                    name + ": the sealed chunk must open with the same key and slot.");
                FileTransferTests.Assert(Encoding.UTF8.GetString(opened) ==
                    FileTransferJson.GetString(item, "plaintext_utf8", string.Empty),
                    name + ": opening must return the original bytes.");

                var movedAad = FileTransferCrypto.ChunkAad(transferId, entry, chunk + 1);
                FileTransferTests.Assert(!FileTransferCrypto.TryOpenChunk(cek, movedAad, sealedBytes, out opened),
                    name + ": a chunk moved to another slot must be refused.");
            }
        }

        private static void EnvelopeOpensOnlyForTargets()
        {
            var workspace = NewWorkspace("envelope");
            try
            {
                using (var sender = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "sender"), "SENDER"))
                using (var phone = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "phone"), "PHONE"))
                using (var laptop = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "laptop"), "LAPTOP"))
                {
                    var meta = BuildTestMeta("0123456789abcdef0123456789abcdef", sender.DeviceId);
                    var targets = new List<FileTransferPairedDevice>
                    {
                        PairedDevice(phone.DeviceId, "PHONE", phone.PublicKeyB64),
                        PairedDevice(laptop.DeviceId, "LAPTOP", laptop.PublicKeyB64)
                    };
                    var built = FileTransferRelayEnvelope.Build(meta, FileTransferRelayEnvelope.RandomContentKey(),
                        targets, sender.DeviceId, 24);
                    FileTransferTests.Assert(built.Targets.Count == 2, "Both paired devices must be wrapped.");
                    FileTransferTests.Assert(built.Json.Contains(meta.ClipId), "The envelope must name the clip.");
                    FileTransferTests.Assert(!built.Json.Contains("test.pdf"),
                        "The envelope must not leak a file name; the metadata is sealed.");

                    FileTransferClipMeta openedMeta;
                    byte[] openedKey;
                    string reason;
                    string message;
                    var opened = FileTransferRelayEnvelope.TryOpen(built.Json, phone.Relay.Key, phone.DeviceId,
                        out openedMeta, out openedKey, out reason, out message);
                    FileTransferTests.Assert(opened,
                        "The phone must open its envelope: " + reason + " " + message);
                    // Keep the key: the next call resets its out parameters by design.
                    var phoneKey = openedKey;
                    FileTransferTests.Assert(phoneKey != null && phoneKey.Length == FileTransferCrypto.KeyBytes,
                        "Opening an envelope must hand back the 32-byte content key.");
                    FileTransferTests.Assert(openedMeta.ClipId == meta.ClipId, "The opened metadata must keep the clip id.");
                    FileTransferTests.Assert(openedMeta.Files.Count == meta.Files.Count,
                        "The opened metadata must keep the file table.");
                    FileTransferTests.Assert(openedMeta.ComputeDigest() == meta.ComputeDigest(),
                        "The metadata digest must survive the envelope.");

                    FileTransferTests.Assert(!FileTransferRelayEnvelope.TryOpen(built.Json, laptop.Relay.Key,
                        sender.DeviceId, out openedMeta, out openedKey, out reason, out message),
                        "A device id that is not a recipient must be refused even with a valid key.");
                    FileTransferTests.Assert(reason == "not_a_recipient", "The refusal must say the device is not a recipient.");

                    var sealedChunk = FileTransferRelayEnvelope.SealChunk(phoneKey, meta.ClipId, 0, 0,
                        Encoding.UTF8.GetBytes("payload"));
                    byte[] plain;
                    FileTransferTests.Assert(FileTransferRelayEnvelope.TryOpenChunk(phoneKey, meta.ClipId, 0, 0,
                        sealedChunk, out plain), "The recipient must open a sealed chunk.");
                    FileTransferTests.Assert(!FileTransferRelayEnvelope.TryOpenChunk(
                        FileTransferRelayEnvelope.RandomContentKey(), meta.ClipId, 0, 0, sealedChunk, out plain),
                        "A different content key must never open the chunk.");
                }
            }
            finally
            {
                TryDelete(workspace);
            }
        }

        private static void RevokedDeviceIsNotWrapped()
        {
            var workspace = NewWorkspace("revoke");
            try
            {
                using (var sender = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "sender"), "SENDER"))
                using (var phone = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "phone"), "PHONE"))
                {
                    var meta = BuildTestMeta("0123456789abcdef0123456789abcdef", sender.DeviceId);
                    var device = PairedDevice(phone.DeviceId, "PHONE", phone.PublicKeyB64);
                    device.ReceiveAllowed = false;
                    var revokedOnlyRefused = false;
                    try
                    {
                        FileTransferRelayEnvelope.Build(meta, FileTransferRelayEnvelope.RandomContentKey(),
                            new List<FileTransferPairedDevice> { device }, sender.DeviceId, 24);
                    }
                    catch (InvalidOperationException)
                    {
                        revokedOnlyRefused = true;
                    }
                    FileTransferTests.Assert(revokedOnlyRefused,
                        "With only a revoked device, the envelope must be refused rather than sent to nobody.");

                    var trust = new FileTransferTrustStore(Path.Combine(workspace, "trust"));
                    trust.Upsert(phone.CertificatePin, phone.DeviceId, "PHONE", "127.0.0.1", 1234,
                        phone.PublicKeyB64);
                    FileTransferTests.Assert(trust.RelayTargets().Count == 1, "A paired device with a key is a relay target.");
                    FileTransferTests.Assert(trust.SetReceiveAllowed(phone.DeviceId, false), "Revocation must be recorded.");
                    FileTransferTests.Assert(trust.RelayTargets().Count == 0, "A revoked device must leave the target list.");
                }
            }
            finally
            {
                TryDelete(workspace);
            }
        }

        private static void PairingCodeRoundTrips()
        {
            var workspace = NewWorkspace("pairing");
            try
            {
                using (var owner = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "owner"), "OWNER"))
                using (var phone = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "phone"), "PHONE"))
                {
                    var payload = FileTransferRemotePairing.CreatePayload(owner, "https://relay.example:8443",
                        "abcdefghijklmnopqrstuvwxyz0123456", FileTransferProtocol.NowUnixMs() + 600000);
                    var uri = FileTransferRemotePairing.ToUri(payload);
                    FileTransferTests.Assert(uri.StartsWith("paxclip-pair://1/", StringComparison.Ordinal),
                        "The pairing code must be a versioned URI.");

                    string error;
                    var decoded = FileTransferRemotePairing.FromUri(uri, out error);
                    FileTransferTests.Assert(decoded != null, "The QR text must decode: " + error);
                    FileTransferTests.Assert(decoded.CertificatePin == owner.CertificatePin,
                        "The code must carry the owner's certificate pin.");
                    FileTransferTests.Assert(decoded.PublicKeyB64 == owner.PublicKeyB64,
                        "The code must carry the owner's relay public key.");
                    FileTransferTests.Assert(decoded.ServerHint == "https://relay.example:8443",
                        "The code must carry the server hint.");

                    FileTransferTests.Assert(FileTransferRemotePairing.FromUri("https://example.com", out error) == null,
                        "A plain URL must not be taken for a pairing code.");

                    var proof = FileTransferRemotePairing.SignClaim(phone.Relay.Key, decoded.PairToken,
                        decoded.CertificatePin, phone.DeviceId);
                    FileTransferTests.Assert(FileTransferRemotePairing.VerifyClaim(phone.PublicKeyB64, proof,
                        decoded.PairToken, decoded.CertificatePin, phone.DeviceId),
                        "The owner must verify the claim signed by the claiming device.");
                    FileTransferTests.Assert(!FileTransferRemotePairing.VerifyClaim(owner.PublicKeyB64, proof,
                        decoded.PairToken, decoded.CertificatePin, phone.DeviceId),
                        "A proof signed by another key must not verify.");

                    var fingerprint = FileTransferRemotePairing.ShortFingerprint(phone.CertificatePin);
                    FileTransferTests.Assert(fingerprint.Length == 9 && fingerprint.Contains("-"),
                        "The spoken fingerprint must be short and grouped.");
                }
            }
            finally
            {
                TryDelete(workspace);
            }
        }

        private static void PairingProofRejectsTampering()
        {
            var workspace = NewWorkspace("proof");
            try
            {
                using (var phone = FileTransferIdentity.LoadOrCreate(Path.Combine(workspace, "phone"), "PHONE"))
                {
                    const string token = "abcdefghijklmnopqrstuvwxyz0123456";
                    const string ownerPin = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
                    var proof = FileTransferRemotePairing.SignClaim(phone.Relay.Key, token, ownerPin, phone.DeviceId);
                    FileTransferTests.Assert(phone.PublicKeyB64.Length > 0, "An identity must expose its relay key.");
                    FileTransferTests.Assert(FileTransferRemotePairing.VerifyClaim(phone.PublicKeyB64, proof, token,
                        ownerPin, phone.DeviceId), "The signature must verify against its own claim.");
                    FileTransferTests.Assert(!FileTransferRemotePairing.VerifyClaim(phone.PublicKeyB64, proof,
                        token, ownerPin, "did:clipman:cert:" + new string('0', 32)),
                        "A claim for another device id must not verify.");
                    FileTransferTests.Assert(!FileTransferRemotePairing.VerifyClaim(phone.PublicKeyB64,
                        Convert.ToBase64String(new byte[70]), token, ownerPin, phone.DeviceId),
                        "A junk signature must be refused, not thrown.");
                }
            }
            finally
            {
                TryDelete(workspace);
            }
        }

        private static void RelayClientSpeaksHttp()
        {
            var workspace = NewWorkspace("client");
            using (var server = new FakeRelayServer())
            {
                try
                {
                    var requests = new List<string>();
                    var seenDevice = string.Empty;
                    var chunk = new byte[] { 1, 2, 3, 4, 5 };
                    server.Handle("POST", "/api/v2/relay/envelopes", request =>
                    {
                        requests.Add(request.Method + " " + request.Path);
                        return FakeRelayServer.Json(200, "{\"TransferId\":\"0123456789abcdef0123456789abcdef\",\"ExpiresUnixMs\":1}");
                    });
                    server.Handle("PUT", "/api/v2/relay/transfers/0123456789abcdef0123456789abcdef/chunks/0/0", request =>
                    {
                        requests.Add(request.Method + " " + request.Path);
                        seenDevice = request.Header("X-Paxclip-Device");
                        return FakeRelayServer.Json(200, "{\"Chunk\":\"0/0\",\"Unchanged\":false}");
                    });
                    server.Handle("GET", "/api/v2/relay/transfers/0123456789abcdef0123456789abcdef/chunks/0/0", request =>
                    {
                        requests.Add(request.Method + " " + request.Path);
                        return new FakeRelayResponse
                        {
                            Status = 200,
                            ContentType = "application/octet-stream",
                            Body = chunk
                        };
                    });
                    server.Handle("GET", "/api/v2/relay/events", request =>
                        FakeRelayServer.Json(200,
                            "{\"Cursor\":7,\"Events\":[{\"Cursor\":7,\"Kind\":\"envelope\"," +
                            "\"TransferId\":\"0123456789abcdef0123456789abcdef\",\"SenderDeviceId\":\"did:clipman:cert:abc\"}]}"));
                    server.Start();

                    using (var client = FileTransferRelayClient.Create(RelaySettingsFor(server.BaseUrl), "did:clipman:cert:" + new string('a', 32)))
                    {
                        FileTransferTests.Assert(client != null, "A configured relay must produce a client.");
                        var published = client.Publish("{\"transfer_id\":\"0123456789abcdef0123456789abcdef\"}");
                        FileTransferTests.Assert(published.Succeeded, "Publishing must succeed: " + published.Message);
                        FileTransferTests.Assert(published.StatusCode == 200, "The status must be reported.");

                        var upload = client.UploadChunk("0123456789abcdef0123456789abcdef", 0, 0, new byte[] { 9, 9 });
                        FileTransferTests.Assert(upload.Succeeded, "A chunk upload must succeed: " + upload.Message);
                        FileTransferTests.Assert(seenDevice == "did:clipman:cert:" + new string('a', 32),
                            "The sending device id must travel in its own header.");

                        byte[] fetched;
                        var download = client.DownloadChunk("0123456789abcdef0123456789abcdef", 0, 0, out fetched);
                        FileTransferTests.Assert(download.Succeeded, "A chunk download must succeed: " + download.Message);
                        FileTransferTests.Assert(fetched != null && fetched.SequenceEqual(chunk),
                            "Binary chunks must survive the transfer unchanged.");

                        int cursor;
                        var events = FileTransferRelayClient.ParseEvents(
                            client.GetEvents(0, 0).Body, out cursor);
                        FileTransferTests.Assert(cursor == 7, "The poll cursor must be reported.");
                        FileTransferTests.Assert(events.Count == 1 && events[0].Kind == "envelope",
                            "The event list must be parsed.");
                    }
                    FileTransferTests.Assert(requests.Count == 3,
                        "Every call that has a route must reach the server once, got " + requests.Count + ".");
                }
                finally
                {
                    TryDelete(workspace);
                }
            }
        }

        private static void RelayClientReportsQuota()
        {
            using (var server = new FakeRelayServer())
            {
                server.Handle("POST", "/api/v2/relay/envelopes", request =>
                    FakeRelayServer.Json(507, "{\"Error\":\"The relay quota is full\"}"));
                server.Start();
                using (var client = FileTransferRelayClient.Create(RelaySettingsFor(server.BaseUrl), "did:clipman:cert:" + new string('b', 32)))
                {
                    var published = client.Publish("{}");
                    FileTransferTests.Assert(!published.Succeeded, "A full quota must not look like success.");
                    FileTransferTests.Assert(published.Reason == "relay_quota_full",
                        "A full quota must map to its own reason, got " + published.Reason + ".");
                    FileTransferTests.Assert(published.StatusCode == 507, "The HTTP status must be kept.");
                }
            }
        }

        private static void RelaySettingsDefaultOff()
        {
            var settings = new AppSettings();
            FileTransferTests.Assert(!settings.FileTransferRelayEnabled, "The relay must be off by default.");
            FileTransferTests.Assert(settings.FileTransferRelayTtlHours == 24, "The relay TTL default is 24 hours.");
            FileTransferTests.Assert(FileTransferRelayClient.Create(settings, "did:clipman:cert:" + new string('c', 32)) == null,
                "Without the switch, no relay client may exist.");

            settings.FileTransferRelayEnabled = true;
            FileTransferTests.Assert(FileTransferRelayClient.Create(settings, "did:clipman:cert:" + new string('c', 32)) == null,
                "A server address and token are still required.");

            var workspace = NewWorkspace("service");
            try
            {
                var store = new SettingsStore(workspace, delegate { });
                var loaded = store.Load();
                loaded.FileTransferRelayTtlHours = 999;
                store.Save(loaded);
                var reloaded = store.Load();
                FileTransferTests.Assert(reloaded.FileTransferRelayTtlHours == 168,
                    "An absurd relay TTL must be clamped to one week.");
            }
            finally
            {
                TryDelete(workspace);
            }
        }

        private static AppSettings RelaySettingsFor(string baseUrl)
        {
            var settings = new AppSettings();
            settings.FileTransferRelayEnabled = true;
            settings.ServerUrl = baseUrl;
            settings.ServerToken = "test-token";
            return settings;
        }

        private static FileTransferPairedDevice PairedDevice(string deviceId, string name, string publicKey)
        {
            var device = new FileTransferPairedDevice();
            device.DeviceId = deviceId;
            device.Name = name;
            device.CertificatePin = deviceId.Substring("did:clipman:cert:".Length);
            device.PublicKeyB64 = publicKey;
            device.ReceiveAllowed = true;
            return device;
        }

        private static FileTransferClipMeta BuildTestMeta(string clipId, string senderDeviceId)
        {
            var file = new FileTransferClipFile();
            file.RelativeName = "test.pdf";
            file.Extension = ".pdf";
            file.MimeType = "application/pdf";
            file.Size = 11;
            file.ModifiedUnixMs = 1765000000000;
            file.Sha256 = FileTransferProtocol.Hex(FileTransferCrypto.Sha256(Encoding.UTF8.GetBytes("relay bytes")));
            var created = FileTransferProtocol.NowUnixMs();
            return FileTransferClipMeta.FromSelection(clipId, senderDeviceId, FileTransferClipMeta.ModeAutoCache,
                new List<FileTransferClipFile> { file }, FileTransferProtocol.DefaultChunkSize, created,
                created + 24 * 3600000L);
        }

        private static byte[] FromHex(string value)
        {
            var bytes = new byte[(value ?? string.Empty).Length / 2];
            for (var index = 0; index < bytes.Length; index++)
            {
                bytes[index] = Convert.ToByte(value.Substring(index * 2, 2), 16);
            }
            return bytes;
        }

        internal static string RepoRoot()
        {
            var root = Environment.GetEnvironmentVariable("CLIPMAN_REPO_ROOT");
            if (string.IsNullOrEmpty(root))
            {
                throw new InvalidOperationException("CLIPMAN_REPO_ROOT must point at the repository root.");
            }
            return root;
        }

        internal static string NewWorkspace(string label)
        {
            var path = Path.Combine(Path.GetTempPath(), "PaxclipRelay-" + label + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(path);
            return path;
        }

        private static void TryDelete(string path)
        {
            try
            {
                if (Directory.Exists(path)) Directory.Delete(path, true);
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }
    }

    /// <summary>
    /// A minimal HTTP/1.1 server on a real socket. HttpListener needs a URL reservation on Windows,
    /// and this test must run as an ordinary user, so the few lines it takes live here.
    /// </summary>
    internal sealed class FakeRelayServer : IDisposable
    {
        private readonly TcpListener listener;
        private readonly Thread thread;
        private readonly Dictionary<string, Func<FakeRelayRequest, FakeRelayResponse>> routes =
            new Dictionary<string, Func<FakeRelayRequest, FakeRelayResponse>>(StringComparer.Ordinal);
        private volatile bool stopping;

        public string BaseUrl { get; private set; }

        public FakeRelayServer()
        {
            listener = new TcpListener(IPAddress.Loopback, 0);
            listener.Start();
            var port = ((IPEndPoint)listener.LocalEndpoint).Port;
            BaseUrl = "http://127.0.0.1:" + port + "/";
            thread = new Thread(Loop) { IsBackground = true };
        }

        public void Start()
        {
            thread.Start();
        }

        public void Handle(string method, string path, Func<FakeRelayRequest, FakeRelayResponse> handler)
        {
            routes[method + " " + path] = handler;
        }

        public void Dispose()
        {
            stopping = true;
            try { listener.Stop(); } catch (SocketException) { }
            if (thread.IsAlive) thread.Join(2000);
        }

        public static FakeRelayResponse Json(int status, string json)
        {
            return new FakeRelayResponse
            {
                Status = status,
                ContentType = "application/json; charset=utf-8",
                Body = Encoding.UTF8.GetBytes(json)
            };
        }

        private void Loop()
        {
            while (!stopping)
            {
                TcpClient client;
                try
                {
                    client = listener.AcceptTcpClient();
                }
                catch (Exception ex)
                {
                    if (!(ex is SocketException || ex is ObjectDisposedException || ex is InvalidOperationException)) throw;
                    return;
                }
                try
                {
                    using (client)
                    using (var stream = client.GetStream())
                    {
                        Serve(stream);
                    }
                }
                catch (IOException)
                {
                }
                catch (ObjectDisposedException)
                {
                }
            }
        }

        private void Serve(NetworkStream stream)
        {
            var headerBytes = new List<byte>();
            var window = new byte[4];
            while (true)
            {
                var next = stream.ReadByte();
                if (next < 0) return;
                headerBytes.Add((byte)next);
                var count = headerBytes.Count;
                if (count >= 4 &&
                    headerBytes[count - 4] == (byte)'\r' && headerBytes[count - 3] == (byte)'\n' &&
                    headerBytes[count - 2] == (byte)'\r' && headerBytes[count - 1] == (byte)'\n')
                {
                    break;
                }
                if (count > 64 * 1024) return;
            }
            window[0] = 0;
            var headText = Encoding.ASCII.GetString(headerBytes.ToArray());
            var lines = headText.Split(new[] { "\r\n" }, StringSplitOptions.None);
            var parts = lines.Length > 0 ? lines[0].Split(' ') : new string[0];
            if (parts.Length < 2) return;
            var headers = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            for (var index = 1; index < lines.Length; index++)
            {
                var line = lines[index];
                if (line.Length == 0) continue;
                var colon = line.IndexOf(':');
                if (colon <= 0) continue;
                headers[line.Substring(0, colon).Trim()] = line.Substring(colon + 1).Trim();
            }
            var length = 0;
            string rawLength;
            if (headers.TryGetValue("Content-Length", out rawLength)) int.TryParse(rawLength, out length);
            var body = new byte[length];
            var read = 0;
            while (read < length)
            {
                var count = stream.Read(body, read, length - read);
                if (count <= 0) break;
                read += count;
            }

            var path = parts[1];
            var queryIndex = path.IndexOf('?');
            var routePath = queryIndex >= 0 ? path.Substring(0, queryIndex) : path;
            var request = new FakeRelayRequest
            {
                Method = parts[0],
                Path = routePath,
                RawTarget = path,
                Headers = headers,
                Body = body
            };
            Func<FakeRelayRequest, FakeRelayResponse> handler;
            var response = routes.TryGetValue(parts[0] + " " + routePath, out handler) && handler != null
                ? handler(request)
                : new FakeRelayResponse { Status = 404, ContentType = "text/plain", Body = Encoding.UTF8.GetBytes("not found") };

            var payload = response.Body ?? new byte[0];
            var head = "HTTP/1.1 " + response.Status + " " + Reason(response.Status) + "\r\n" +
                "Content-Type: " + response.ContentType + "\r\n" +
                "Content-Length: " + payload.Length + "\r\n" +
                "Connection: close\r\n\r\n";
            var headBytes = Encoding.ASCII.GetBytes(head);
            stream.Write(headBytes, 0, headBytes.Length);
            if (payload.Length > 0) stream.Write(payload, 0, payload.Length);
            stream.Flush();
        }

        private static string Reason(int status)
        {
            switch (status)
            {
                case 200: return "OK";
                case 404: return "Not Found";
                case 507: return "Insufficient Storage";
                default: return "Status";
            }
        }
    }

    internal sealed class FakeRelayRequest
    {
        public string Method;
        public string Path;
        public string RawTarget;
        public Dictionary<string, string> Headers;
        public byte[] Body;

        public string Header(string name)
        {
            string value;
            return Headers != null && Headers.TryGetValue(name, out value) ? value : string.Empty;
        }
    }

    internal sealed class FakeRelayResponse
    {
        public int Status;
        public string ContentType;
        public byte[] Body;
    }}
