using System;
using System.IO;
using System.Security.Authentication;
using System.Security.Cryptography;

namespace Clipman
{
    /// <summary>
    /// Ephemeral P-256 key agreement for pairing. Public keys travel as SEC1 uncompressed points
    /// (0x04 || X || Y) so Swift, Kotlin and Go can read the same bytes; Windows stores the same
    /// point inside a CNG blob, which is converted here.
    /// </summary>
    internal sealed class FileTransferKeyAgreement : IDisposable
    {
        private const int PointSize = 65;

        private ECDiffieHellmanCng exchange;
        private bool disposed;

        private FileTransferKeyAgreement(ECDiffieHellmanCng exchange)
        {
            this.exchange = exchange;
        }

        public static FileTransferKeyAgreement Create()
        {
            return new FileTransferKeyAgreement(new ECDiffieHellmanCng(ECCurve.NamedCurves.nistP256));
        }

        public byte[] ExportPublicPoint()
        {
            ThrowIfDisposed();
            var blob = exchange.PublicKey.ToByteArray();
            var keySize = BitConverter.ToInt32(blob, 4);
            if (keySize != 32 || blob.Length < 8 + keySize * 2)
            {
                throw new InvalidOperationException("Paxclip could not export its pairing key.");
            }
            var point = new byte[1 + keySize * 2];
            point[0] = 0x04;
            Buffer.BlockCopy(blob, 8, point, 1, keySize);
            Buffer.BlockCopy(blob, 8 + keySize, point, 1 + keySize, keySize);
            return point;
        }

        public byte[] DeriveSharedSecret(byte[] peerPoint)
        {
            ThrowIfDisposed();
            using (var key = ImportPeerKey(peerPoint))
            using (var peer = new ECDiffieHellmanCng(key))
            {
                return exchange.DeriveKeyMaterial(peer.PublicKey);
            }
        }

        public byte[] DerivePairingKey(byte[] peerPoint)
        {
            ThrowIfDisposed();
            using (var key = ImportPeerKey(peerPoint))
            using (var peer = new ECDiffieHellmanCng(key))
            {
                return exchange.DeriveKeyFromHash(peer.PublicKey, HashAlgorithmName.SHA256, null,
                    System.Text.Encoding.UTF8.GetBytes("clipman-pair/1"));
            }
        }

        private static CngKey ImportPeerKey(byte[] peerPoint)
        {
            if (peerPoint == null || peerPoint.Length != PointSize || peerPoint[0] != 0x04)
            {
                throw new InvalidDataException("The pairing key from the other device is not a P-256 public key.");
            }
            var keySize = (peerPoint.Length - 1) / 2;
            var blob = new byte[8 + keySize * 2];
            BitConverter.GetBytes(0x314B4345).CopyTo(blob, 0);
            BitConverter.GetBytes(keySize).CopyTo(blob, 4);
            Buffer.BlockCopy(peerPoint, 1, blob, 8, keySize);
            Buffer.BlockCopy(peerPoint, 1 + keySize, blob, 8 + keySize, keySize);
            return CngKey.Import(blob, CngKeyBlobFormat.EccPublicBlob);
        }

        private void ThrowIfDisposed()
        {
            if (disposed) throw new ObjectDisposedException("FileTransferKeyAgreement");
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            if (exchange != null)
            {
                exchange.Dispose();
                exchange = null;
            }
        }
    }

    /// <summary>
    /// TLS settings for the direct connection. TLS 1.3 is requested when the platform knows it and
    /// TLS 1.2 with AEAD suites is the documented floor; identity is carried by pinned certificates,
    /// so the version is not the security boundary (see docs/file-transfer/01-protocol.md).
    /// </summary>
    internal static class FileTransferTls
    {
        private const int Tls13Value = 12288;

        public static SslProtocols Protocols()
        {
            var protocols = SslProtocols.Tls12;
            if (Enum.IsDefined(typeof(SslProtocols), Tls13Value))
            {
                protocols |= (SslProtocols)Tls13Value;
            }
            return protocols;
        }

        public static string DescribeNegotiated(System.Net.Security.SslStream stream)
        {
            try
            {
                var value = (int)stream.SslProtocol;
                if (value == Tls13Value) return "TLS 1.3";
                if (stream.SslProtocol == SslProtocols.Tls12) return "TLS 1.2";
                return stream.SslProtocol.ToString();
            }
            catch (Exception ex)
            {
                if (!(ex is InvalidOperationException || ex is PlatformNotSupportedException)) throw;
                return "unknown";
            }
        }
    }
}