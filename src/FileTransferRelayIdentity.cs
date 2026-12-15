using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// The long-lived key a relay envelope is wrapped for. It is deliberately not the TLS identity
    /// key: the certificate proves who the device is, this key only unwraps content keys, and keeping
    /// the two apart means a relay never depends on a certificate key being exportable (ADR-0005).
    ///
    /// The scalar is stored protected by the current user's DPAPI key, so copying the file to another
    /// account or machine does not disclose it.
    /// </summary>
    internal sealed class FileTransferRelayIdentity : IDisposable
    {
        private const string KeyFileName = "relay-key.bin";
        private const string MetaFileName = "relay-key.json";
        private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("Clipman.FileTransfer.RelayKey.v1");
        private const int SecretBytes = FileTransferEcKey.PointBytes - 1 + FileTransferEcKey.CoordinateBytes;

        private FileTransferEcKey key;

        public string Directory { get; private set; }

        /// <summary>The SEC1 public point as base64; this is what a peer wraps a content key for.</summary>
        public string PublicKeyB64
        {
            get { return key == null ? string.Empty : key.PublicKeyBase64(); }
        }

        /// <summary>The key with its scalar, for opening an envelope addressed to this device.</summary>
        public FileTransferEcKey Key
        {
            get { return key; }
        }

        public bool HasKey
        {
            get { return key != null && key.HasPrivate && key.HasPoint; }
        }

        private FileTransferRelayIdentity(string directory)
        {
            Directory = directory;
        }

        /// <summary>Loads the stored key or creates one the first time a device needs the relay.</summary>
        public static FileTransferRelayIdentity Open(string directory)
        {
            if (string.IsNullOrWhiteSpace(directory)) throw new ArgumentException("A relay key folder is required.", "directory");
            var identity = new FileTransferRelayIdentity(directory);
            if (!identity.TryLoad()) identity.CreateNew();
            return identity;
        }

        private bool TryLoad()
        {
            var keyPath = Path.Combine(Directory, KeyFileName);
            if (!File.Exists(keyPath)) return false;
            try
            {
                var protectedBytes = File.ReadAllBytes(keyPath);
                var raw = ProtectedData.Unprotect(protectedBytes, Entropy, DataProtectionScope.CurrentUser);
                if (raw == null || raw.Length != SecretBytes) return false;
                var x = new byte[FileTransferEcKey.CoordinateBytes];
                var y = new byte[FileTransferEcKey.CoordinateBytes];
                var d = new byte[FileTransferEcKey.CoordinateBytes];
                Buffer.BlockCopy(raw, 0, x, 0, x.Length);
                Buffer.BlockCopy(raw, x.Length, y, 0, y.Length);
                Buffer.BlockCopy(raw, x.Length + y.Length, d, 0, d.Length);
                key = FileTransferEcKey.FromHex(FileTransferProtocol.Hex(x), FileTransferProtocol.Hex(y),
                    FileTransferProtocol.Hex(d));
                return key != null && key.HasPoint;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is CryptographicException ||
                      ex is InvalidDataException || ex is FormatException))
                {
                    throw;
                }
                return false;
            }
        }

        private void CreateNew()
        {
            System.IO.Directory.CreateDirectory(Directory);
            key = FileTransferEcKey.Create();
            var raw = new byte[SecretBytes];
            Buffer.BlockCopy(key.X, 0, raw, 0, FileTransferEcKey.CoordinateBytes);
            Buffer.BlockCopy(key.Y, 0, raw, FileTransferEcKey.CoordinateBytes, FileTransferEcKey.CoordinateBytes);
            Buffer.BlockCopy(key.D, 0, raw, 2 * FileTransferEcKey.CoordinateBytes, FileTransferEcKey.CoordinateBytes);
            var protectedBytes = ProtectedData.Protect(raw, Entropy, DataProtectionScope.CurrentUser);
            WriteAtomic(Path.Combine(Directory, KeyFileName), protectedBytes);

            var metadata = FileTransferJson.NewObject();
            metadata["version"] = 1;
            metadata["public_key_b64"] = key.PublicKeyBase64();
            metadata["created_unix_ms"] = FileTransferProtocol.NowUnixMs();
            WriteAtomic(Path.Combine(Directory, MetaFileName),
                new UTF8Encoding(false).GetBytes(FileTransferJson.Write(metadata)));
        }

        public void Dispose()
        {
            key = null;
        }

        private static void WriteAtomic(string path, byte[] data)
        {
            var temp = path + ".tmp";
            File.WriteAllBytes(temp, data);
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
    }}
