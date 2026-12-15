using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferPairedDevice
    {
        public string DeviceId { get; set; }
        public string Name { get; set; }
        public string CertificatePin { get; set; }
        public string Address { get; set; }
        public int Port { get; set; }
        public DateTime PairedUtc { get; set; }
        public DateTime LastSeenUtc { get; set; }
        public bool Preferred { get; set; }
        /// <summary>
        /// The peer's P-256 public point (SEC1 0x04 || X || Y, base64), captured from its certificate
        /// when pairing. The relay wraps the content key for this point, so it must be the device's
        /// own key and never a name or an id (ADR-0005).
        /// </summary>
        public string PublicKeyB64 { get; set; }
        /// <summary>Whether clips may still be relayed to this device; revoked devices are skipped.</summary>
        public bool ReceiveAllowed { get; set; }

        public FileTransferPairedDevice()
        {
            DeviceId = string.Empty;
            Name = string.Empty;
            CertificatePin = string.Empty;
            Address = string.Empty;
            PublicKeyB64 = string.Empty;
            ReceiveAllowed = true;
        }

        public FileTransferPairedDevice Clone()
        {
            return new FileTransferPairedDevice
            {
                DeviceId = DeviceId,
                Name = Name,
                CertificatePin = CertificatePin,
                Address = Address,
                Port = Port,
                PairedUtc = PairedUtc,
                LastSeenUtc = LastSeenUtc,
                Preferred = Preferred,
                PublicKeyB64 = PublicKeyB64,
                ReceiveAllowed = ReceiveAllowed
            };
        }
    }

    /// <summary>
    /// The local device identity: one self-signed ECDSA P-256 certificate whose private key never
    /// leaves this machine. The device id is derived from the certificate bytes, so pairing pins the
    /// exact certificate rather than a name a user could retype. History passwords are never used.
    /// </summary>
    internal sealed class FileTransferIdentity : IDisposable
    {
        private const string IdentityFileName = "identity.bin";
        private const string MetadataFileName = "identity.json";
        private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Clipman.FileTransfer.Identity.v1");

        private X509Certificate2 certificate;
        private FileTransferRelayIdentity relay;

        public string DeviceId { get; private set; }
        public string CertificatePin { get; private set; }
        public string Directory { get; private set; }
        public string Name { get; set; }

        private FileTransferIdentity()
        {
            DeviceId = string.Empty;
            CertificatePin = string.Empty;
            Directory = string.Empty;
            Name = string.Empty;
        }

        public X509Certificate2 Certificate
        {
            get { return certificate; }
        }

        public static FileTransferIdentity LoadOrCreate(string directory, string deviceName)
        {
            if (string.IsNullOrWhiteSpace(directory))
            {
                throw new ArgumentException("An identity folder is required.", "directory");
            }
            var identity = new FileTransferIdentity();
            identity.Directory = System.IO.Path.GetFullPath(directory);
            System.IO.Directory.CreateDirectory(identity.Directory);

            var keyPath = System.IO.Path.Combine(identity.Directory, IdentityFileName);
            var metaPath = System.IO.Path.Combine(identity.Directory, MetadataFileName);

            if (File.Exists(keyPath) && File.Exists(metaPath))
            {
                try
                {
                    identity.LoadExisting(keyPath, metaPath);
                    return identity;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is CryptographicException ||
                          ex is InvalidDataException))
                    {
                        throw;
                    }
                    // A damaged identity is replaced; pairings must then be made again.
                    identity.Dispose();
                }
            }

            identity.CreateNew(keyPath, metaPath, deviceName);
            return identity;
        }

        private void LoadExisting(string keyPath, string metaPath)
        {
            var metadata = FileTransferJson.ParseObject(File.ReadAllText(metaPath, Encoding.UTF8));
            var protectedBytes = File.ReadAllBytes(keyPath);
            var pfx = ProtectedData.Unprotect(protectedBytes, Entropy, DataProtectionScope.CurrentUser);
            certificate = new X509Certificate2(pfx, string.Empty,
                X509KeyStorageFlags.Exportable | X509KeyStorageFlags.UserKeySet);
            if (!certificate.HasPrivateKey)
            {
                throw new InvalidDataException("The stored file-transfer identity has no private key.");
            }
            CertificatePin = PinOf(certificate);
            DeviceId = DeviceIdFor(CertificatePin);
            Name = FileTransferJson.GetString(metadata, "name", Environment.MachineName ?? "Paxclip");
        }

        private void CreateNew(string keyPath, string metaPath, string deviceName)
        {
            using (var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256))
            {
                var safeName = string.IsNullOrWhiteSpace(deviceName) ? "Paxclip" : deviceName.Trim();
                var subject = "CN=" + SafeCommonName(safeName);
                var request = new CertificateRequest(subject, ecdsa, HashAlgorithmName.SHA256);
                request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, false));
                request.CertificateExtensions.Add(new X509KeyUsageExtension(
                    X509KeyUsageFlags.DigitalSignature | X509KeyUsageFlags.KeyEncipherment, true));
                var usages = new OidCollection();
                usages.Add(new Oid("1.3.6.1.5.5.7.3.2"));
                usages.Add(new Oid("1.3.6.1.5.5.7.3.1"));
                request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(usages, false));
                certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1),
                    DateTimeOffset.UtcNow.AddYears(10));
            }
            if (!certificate.HasPrivateKey)
            {
                throw new InvalidOperationException("Paxclip could not create a file-transfer identity key.");
            }

            CertificatePin = PinOf(certificate);
            DeviceId = DeviceIdFor(CertificatePin);
            Name = string.IsNullOrWhiteSpace(deviceName) ? (Environment.MachineName ?? "Paxclip") : deviceName.Trim();

            var pfx = certificate.Export(X509ContentType.Pfx, string.Empty);
            var protectedBytes = ProtectedData.Protect(pfx, Entropy, DataProtectionScope.CurrentUser);
            WriteAtomic(keyPath, protectedBytes);

            var metadata = FileTransferJson.NewObject();
            metadata["version"] = 1;
            metadata["name"] = Name;
            metadata["device_id"] = DeviceId;
            metadata["certificate_pin"] = CertificatePin;
            metadata["created_unix_ms"] = FileTransferProtocol.NowUnixMs();
            WriteAtomic(metaPath, Encoding.UTF8.GetBytes(FileTransferJson.Write(metadata)));

            // A certificate created in memory carries an ephemeral CNG key that Schannel cannot use
            // for a TLS server. Re-import the stored PFX so the key lives in a key container.
            var fresh = certificate;
            certificate = null;
            fresh.Dispose();
            LoadExisting(keyPath, metaPath);
        }

        public void UpdateName(string name)
        {
            if (string.IsNullOrWhiteSpace(name)) return;
            Name = name.Trim();
            var metaPath = System.IO.Path.Combine(Directory, MetadataFileName);
            if (!File.Exists(metaPath)) return;
            try
            {
                var metadata = FileTransferJson.ParseObject(File.ReadAllText(metaPath, Encoding.UTF8));
                metadata["name"] = Name;
                WriteAtomic(metaPath, Encoding.UTF8.GetBytes(FileTransferJson.Write(metadata)));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
            }
        }

        /// <summary>
        /// This device's relay key. It is separate from the TLS certificate key: the certificate says
        /// who the device is, this key unwraps relayed content keys (ADR-0005).
        /// </summary>
        public FileTransferRelayIdentity Relay
        {
            get
            {
                if (relay == null) relay = FileTransferRelayIdentity.Open(Directory);
                return relay;
            }
        }

        /// <summary>The public point a peer wraps a relay content key for.</summary>
        public string PublicKeyB64
        {
            get
            {
                var local = Relay;
                return local == null ? string.Empty : local.PublicKeyB64;
            }
        }

        /// <summary>
        /// Reads the P-256 point out of a device certificate. The point is the same curve point the
        /// certificate signs with, so ECDH against it produces the key the peer derives itself.
        /// </summary>
        public static string PublicKeyOf(X509Certificate2 certificate)
        {
            if (certificate == null) return string.Empty;
            try
            {
                using (var publicKey = certificate.GetECDsaPublicKey())
                {
                    if (publicKey == null) return string.Empty;
                    var parameters = publicKey.ExportParameters(false);
                    if (parameters.Q.X == null || parameters.Q.X.Length != FileTransferEcKey.CoordinateBytes) return string.Empty;
                    if (parameters.Q.Y == null || parameters.Q.Y.Length != FileTransferEcKey.CoordinateBytes) return string.Empty;
                    var point = new byte[FileTransferEcKey.PointBytes];
                    point[0] = 0x04;
                    Buffer.BlockCopy(parameters.Q.X, 0, point, 1, FileTransferEcKey.CoordinateBytes);
                    Buffer.BlockCopy(parameters.Q.Y, 0, point, 1 + FileTransferEcKey.CoordinateBytes, FileTransferEcKey.CoordinateBytes);
                    return Convert.ToBase64String(point);
                }
            }
            catch (CryptographicException)
            {
                return string.Empty;
            }
        }

        /// <summary>SHA-256 of the whole certificate; used for pairing pins and the device id.</summary>
        public static string PinOf(X509Certificate2 certificate)
        {
            if (certificate == null) return string.Empty;
            using (var sha = SHA256.Create())
            {
                return FileTransferProtocol.Hex(sha.ComputeHash(certificate.RawData));
            }
        }

        public static string DeviceIdFor(string certificatePin)
        {
            if (string.IsNullOrEmpty(certificatePin)) return string.Empty;
            var shortPin = certificatePin.Length > 32 ? certificatePin.Substring(0, 32) : certificatePin;
            return "did:clipman:cert:" + shortPin;
        }

        private static string SafeCommonName(string name)
        {
            var builder = new StringBuilder();
            foreach (var character in name)
            {
                if (character == ',' || character == '=' || character == '+' || character == ';' ||
                    character == '<' || character == '>' || character == '"' || character == '#')
                {
                    builder.Append(' ');
                }
                else
                {
                    builder.Append(character);
                }
            }
            var value = builder.ToString().Trim();
            if (value.Length == 0) value = "Paxclip";
            if (value.Length > 48) value = value.Substring(0, 48);
            return value;
        }

        private static void WriteAtomic(string path, byte[] bytes)
        {
            var temp = path + ".tmp";
            using (var stream = new FileStream(temp, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes, 0, bytes.Length);
                stream.Flush();
            }
            if (File.Exists(path))
            {
                try
                {
                    File.Replace(temp, path, null, true);
                    return;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PlatformNotSupportedException)) throw;
                }
                File.Delete(path);
            }
            File.Move(temp, path);
        }

        public void Dispose()
        {
            if (certificate != null)
            {
                certificate.Dispose();
                certificate = null;
            }
            if (relay != null)
            {
                relay.Dispose();
                relay = null;
            }
        }
    }

    /// <summary>
    /// The list of devices this machine will exchange files with. Only a device whose certificate
    /// is pinned here is ever trusted; an unknown device is refused before it can send a manifest.
    /// </summary>
    internal sealed class FileTransferTrustStore
    {
        private const string FileName = "paired-devices.json";
        private readonly object sync = new object();
        private readonly string path;
        private List<FileTransferPairedDevice> devices = new List<FileTransferPairedDevice>();

        public string Path
        {
            get { return path; }
        }

        public FileTransferTrustStore(string directory)
        {
            if (string.IsNullOrWhiteSpace(directory)) throw new ArgumentException("A trust folder is required.", "directory");
            path = System.IO.Path.Combine(directory, FileName);
            Load();
        }

        public void Load()
        {
            lock (sync)
            {
                devices = new List<FileTransferPairedDevice>();
                if (!File.Exists(path)) return;
                try
                {
                    var source = FileTransferJson.ParseObject(File.ReadAllText(path, Encoding.UTF8));
                    var items = FileTransferJson.GetArray(source, "devices");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var device = new FileTransferPairedDevice();
                        device.DeviceId = FileTransferJson.GetString(item, "device_id", string.Empty);
                        device.Name = FileTransferJson.GetString(item, "name", string.Empty);
                        device.CertificatePin = FileTransferJson.GetString(item, "certificate_pin", string.Empty);
                        device.Address = FileTransferJson.GetString(item, "address", string.Empty);
                        device.Port = FileTransferJson.GetInt(item, "port", 0);
                        device.PairedUtc = FromUnixMs(FileTransferJson.GetLong(item, "paired_unix_ms", 0));
                        device.LastSeenUtc = FromUnixMs(FileTransferJson.GetLong(item, "last_seen_unix_ms", 0));
                        device.Preferred = FileTransferJson.GetBool(item, "preferred", false);
                        device.PublicKeyB64 = FileTransferJson.GetString(item, "public_key_b64", string.Empty);
                        device.ReceiveAllowed = FileTransferJson.GetBool(item, "receive_allowed", true);
                        if (device.CertificatePin.Length != 64 || device.DeviceId.Length == 0) continue;
                        devices.Add(device);
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                    devices = new List<FileTransferPairedDevice>();
                }
            }
        }

        public List<FileTransferPairedDevice> Snapshot()
        {
            lock (sync)
            {
                return devices.Select(device => device.Clone()).ToList();
            }
        }

        public FileTransferPairedDevice FindByPin(string certificatePin)
        {
            if (string.IsNullOrEmpty(certificatePin)) return null;
            lock (sync)
            {
                return devices.FirstOrDefault(device =>
                    string.Equals(device.CertificatePin, certificatePin, StringComparison.OrdinalIgnoreCase));
            }
        }

        public FileTransferPairedDevice FindById(string deviceId)
        {
            if (string.IsNullOrEmpty(deviceId)) return null;
            lock (sync)
            {
                return devices.FirstOrDefault(device =>
                    string.Equals(device.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase));
            }
        }

        public bool IsTrusted(string certificatePin)
        {
            return FindByPin(certificatePin) != null;
        }

        public FileTransferPairedDevice Upsert(string certificatePin, string deviceId, string name, string address, int port)
        {
            return Upsert(certificatePin, deviceId, name, address, port, null);
        }

        /// <summary>
        /// Records a pairing. <paramref name="publicKeyB64"/> is the peer's relay public point; the
        /// relay cannot wrap a content key without it, so pairing captures it once and keeps it.
        /// </summary>
        public FileTransferPairedDevice Upsert(string certificatePin, string deviceId, string name, string address, int port,
            string publicKeyB64)
        {
            if (string.IsNullOrEmpty(certificatePin)) throw new ArgumentException("A certificate pin is required.", "certificatePin");
            lock (sync)
            {
                var existing = devices.FirstOrDefault(device =>
                    string.Equals(device.CertificatePin, certificatePin, StringComparison.OrdinalIgnoreCase));
                if (existing == null)
                {
                    existing = new FileTransferPairedDevice
                    {
                        CertificatePin = certificatePin,
                        DeviceId = string.IsNullOrEmpty(deviceId) ? FileTransferIdentity.DeviceIdFor(certificatePin) : deviceId,
                        Name = string.IsNullOrEmpty(name) ? "Paxclip device" : name,
                        PairedUtc = DateTime.UtcNow,
                        Preferred = devices.Count == 0
                    };
                    devices.Add(existing);
                }
                else
                {
                    if (!string.IsNullOrEmpty(name)) existing.Name = name;
                    if (!string.IsNullOrEmpty(deviceId)) existing.DeviceId = deviceId;
                }
                if (!string.IsNullOrEmpty(address))
                {
                    existing.Address = address;
                    existing.Port = port;
                }
                if (!string.IsNullOrEmpty(publicKeyB64) &&
                    !string.Equals(existing.PublicKeyB64, publicKeyB64, StringComparison.Ordinal))
                {
                    existing.PublicKeyB64 = publicKeyB64;
                }
                existing.LastSeenUtc = DateTime.UtcNow;
                SaveLocked();
                return existing.Clone();
            }
        }

        public bool Remove(string deviceId)
        {
            lock (sync)
            {
                var removed = devices.RemoveAll(device =>
                    string.Equals(device.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase));
                if (removed > 0)
                {
                    if (!devices.Any(device => device.Preferred) && devices.Count > 0) devices[0].Preferred = true;
                    SaveLocked();
                }
                return removed > 0;
            }
        }

        public void SetPreferred(string deviceId)
        {
            lock (sync)
            {
                foreach (var device in devices)
                {
                    device.Preferred = string.Equals(device.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase);
                }
                SaveLocked();
            }
        }

        /// <summary>Devices the relay may still wrap a content key for.</summary>
        public List<FileTransferPairedDevice> RelayTargets()
        {
            lock (sync)
            {
                return devices
                    .Where(device => device.ReceiveAllowed && !string.IsNullOrEmpty(device.PublicKeyB64))
                    .Select(device => device.Clone())
                    .ToList();
            }
        }

        public bool SetReceiveAllowed(string deviceId, bool allowed)
        {
            lock (sync)
            {
                var device = devices.FirstOrDefault(item =>
                    string.Equals(item.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase));
                if (device == null) return false;
                device.ReceiveAllowed = allowed;
                SaveLocked();
                return true;
            }
        }

        public FileTransferPairedDevice PreferredDevice()
        {
            lock (sync)
            {
                return devices.FirstOrDefault(device => device.Preferred) ?? devices.FirstOrDefault();
            }
        }

        public void NoteAddress(string deviceId, string address, int port)
        {
            if (string.IsNullOrEmpty(deviceId)) return;
            lock (sync)
            {
                var device = devices.FirstOrDefault(item =>
                    string.Equals(item.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase));
                if (device == null) return;
                if (!string.IsNullOrEmpty(address))
                {
                    device.Address = address;
                    device.Port = port;
                }
                device.LastSeenUtc = DateTime.UtcNow;
                SaveLocked();
            }
        }

        private void SaveLocked()
        {
            var items = new List<object>(devices.Count);
            foreach (var device in devices)
            {
                var map = FileTransferJson.NewObject();
                map["device_id"] = device.DeviceId;
                map["name"] = device.Name;
                map["certificate_pin"] = device.CertificatePin;
                map["address"] = device.Address;
                map["port"] = device.Port;
                map["paired_unix_ms"] = ToUnixMs(device.PairedUtc);
                map["last_seen_unix_ms"] = ToUnixMs(device.LastSeenUtc);
                map["preferred"] = device.Preferred;
                map["public_key_b64"] = device.PublicKeyB64 ?? string.Empty;
                map["receive_allowed"] = device.ReceiveAllowed;
                items.Add(map);
            }
            var root = FileTransferJson.NewObject();
            root["version"] = 1;
            root["devices"] = items;

            var directory = System.IO.Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(directory)) System.IO.Directory.CreateDirectory(directory);
            var temp = path + ".tmp";
            File.WriteAllText(temp, FileTransferJson.Write(root), new UTF8Encoding(false));
            if (File.Exists(path))
            {
                try
                {
                    File.Replace(temp, path, null, true);
                    return;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PlatformNotSupportedException)) throw;
                }
                File.Delete(path);
            }
            File.Move(temp, path);
        }

        private static long ToUnixMs(DateTime value)
        {
            if (value == default(DateTime)) return 0;
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return (long)(value.ToUniversalTime() - epoch).TotalMilliseconds;
        }

        private static DateTime FromUnixMs(long value)
        {
            if (value <= 0) return default(DateTime);
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            return epoch.AddMilliseconds(value).ToLocalTime();
        }
    }

    /// <summary>
    /// Pairing math shared by both sides. The six-digit code never crosses the wire; it keys a proof
    /// bound to both certificates and to a fresh ephemeral ECDH secret, so a relayed or replayed
    /// pairing attempt cannot succeed.
    /// </summary>
    internal static class FileTransferPairing
    {
        public const string ClientRole = "c2s";
        public const string ServerRole = "s2c";

        public static string DeriveProof(string role, string code, string clientPin, string serverPin, byte[] sharedSecret)
        {
            using (var sha = SHA256.Create())
            {
                var tag = Encoding.UTF8.GetBytes("clipman-pair/1");
                var keyMaterial = new byte[sharedSecret.Length + tag.Length];
                Buffer.BlockCopy(sharedSecret, 0, keyMaterial, 0, sharedSecret.Length);
                Buffer.BlockCopy(tag, 0, keyMaterial, sharedSecret.Length, tag.Length);
                var key = sha.ComputeHash(keyMaterial);
                return DeriveProofFromKey(role, code, clientPin, serverPin, key);
            }
        }

        public static string DeriveProofFromKey(string role, string code, string clientPin, string serverPin, byte[] pairingKey)
        {
            var binding = "clipman-pair/1|" + role + "|" + (code ?? string.Empty) + "|" +
                          clientPin + "|" + serverPin;
            using (var hmac = new HMACSHA256(pairingKey))
            {
                return Convert.ToBase64String(hmac.ComputeHash(Encoding.UTF8.GetBytes(binding)));
            }
        }

        public static bool VerifyProof(string expected, string supplied)
        {
            if (string.IsNullOrEmpty(expected) || string.IsNullOrEmpty(supplied)) return false;
            byte[] left;
            byte[] right;
            try
            {
                left = Convert.FromBase64String(expected);
                right = Convert.FromBase64String(supplied);
            }
            catch (FormatException)
            {
                return false;
            }
            return FileTransferHashing.ConstantTimeEquals(left, right);
        }

        public static string NewCode()
        {
            var value = BitConverter.ToUInt32(RandomBytes(4), 0) % 1000000u;
            return value.ToString("000000", CultureInfo.InvariantCulture);
        }

        private static byte[] RandomBytes(int count)
        {
            var bytes = new byte[count];
            using (var random = RandomNumberGenerator.Create())
            {
                random.GetBytes(bytes);
            }
            return bytes;
        }
    }
}