using System;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// A P-256 key used for the relay envelope. Public keys travel as SEC1 uncompressed points
    /// (0x04 || X || Y) so Swift, Kotlin, Go and Python can read the same bytes; the private scalar
    /// is only present on the side that owns the key.
    /// </summary>
    internal sealed class FileTransferEcKey
    {
        public const int CoordinateBytes = 32;
        /// <summary>SEC1 uncompressed point: 0x04 followed by X and Y.</summary>
        public const int PointBytes = 65;

        public byte[] X { get; private set; }
        public byte[] Y { get; private set; }
        public byte[] D { get; private set; }

        private FileTransferEcKey(byte[] x, byte[] y, byte[] d)
        {
            X = x;
            Y = y;
            D = d;
        }

        public bool HasPrivate
        {
            get { return D != null && D.Length == CoordinateBytes; }
        }

        /// <summary>True when both coordinates are present, which is all a peer key needs.</summary>
        public bool HasPoint
        {
            get
            {
                return X != null && X.Length == CoordinateBytes &&
                    Y != null && Y.Length == CoordinateBytes;
            }
        }

        /// <summary>A fresh ephemeral P-256 key, used once per transfer and then discarded.</summary>
        public static FileTransferEcKey Create()
        {
            using (var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256))
            {
                var parameters = ecdsa.ExportParameters(true);
                return new FileTransferEcKey(TrimLeadingZeros(parameters.Q.X, CoordinateBytes),
                    TrimLeadingZeros(parameters.Q.Y, CoordinateBytes),
                    TrimLeadingZeros(parameters.D, CoordinateBytes));
            }
        }

        public static FileTransferEcKey FromHex(string x, string y, string d)
        {
            var xb = FileTransferCrypto.ParseHex32(x);
            var yb = FileTransferCrypto.ParseHex32(y);
            var db = string.IsNullOrEmpty(d) ? null : FileTransferCrypto.ParseHex32(d);
            if (xb == null || yb == null || (!string.IsNullOrEmpty(d) && db == null))
            {
                throw new InvalidDataException("A P-256 key was not written as 64 hexadecimal characters per coordinate.");
            }
            return new FileTransferEcKey(xb, yb, db);
        }

        /// <summary>
        /// Reads the identity certificate's P-256 key as curve coordinates, so a relay envelope can be
        /// opened with the very key the device paired with.
        /// </summary>
        public static FileTransferEcKey FromCertificate(X509Certificate2 certificate, bool includePrivate)
        {
            if (certificate == null) return null;
            try
            {
                if (includePrivate)
                {
                    using (var privateKey = certificate.GetECDsaPrivateKey())
                    {
                        if (privateKey == null) return null;
                        // A PFX-imported key refuses ExportParameters(true) here, but its CNG blob
                        // still exports the scalar. Both routes end in the same X/Y/d triple.
                        var cng = privateKey as ECDsaCng;
                        if (cng != null)
                        {
                            var blob = cng.Key.Export(CngKeyBlobFormat.EccPrivateBlob);
                            var fromBlob = FromCngPrivateBlob(blob);
                            if (fromBlob != null) return fromBlob;
                        }
                        var parameters = privateKey.ExportParameters(true);
                        var d = TrimLeadingZeros(parameters.D, CoordinateBytes);
                        if (d == null) return null;
                        return new FileTransferEcKey(TrimLeadingZeros(parameters.Q.X, CoordinateBytes),
                            TrimLeadingZeros(parameters.Q.Y, CoordinateBytes), d);
                    }
                }
                using (var publicKey = certificate.GetECDsaPublicKey())
                {
                    if (publicKey == null) return null;
                    var parameters = publicKey.ExportParameters(false);
                    return new FileTransferEcKey(TrimLeadingZeros(parameters.Q.X, CoordinateBytes),
                        TrimLeadingZeros(parameters.Q.Y, CoordinateBytes), null);
                }
            }
            catch (CryptographicException)
            {
                return null;
            }
        }

        /// <summary>
        /// SEC1 uncompressed point as base64; the only public-key spelling the relay accepts.
        /// </summary>
        public string PublicKeyBase64()
        {
            var point = new byte[PointBytes];
            point[0] = 0x04;
            Buffer.BlockCopy(X, 0, point, 1, CoordinateBytes);
            Buffer.BlockCopy(Y, 0, point, 1 + CoordinateBytes, CoordinateBytes);
            return Convert.ToBase64String(point);
        }

        public static FileTransferEcKey FromPublicBase64(string value)
        {
            if (string.IsNullOrEmpty(value)) return null;
            byte[] point;
            try
            {
                point = Convert.FromBase64String(value);
            }
            catch (FormatException)
            {
                return null;
            }
            return point.Length == PointBytes ? FromPublicPoint(point) : null;
        }

        /// <summary>
        /// Parses a CNG ECC private blob: 4-byte magic, 4-byte key size, then X, Y and the scalar.
        /// </summary>
        private static FileTransferEcKey FromCngPrivateBlob(byte[] blob)
        {
            if (blob == null || blob.Length < 8 + 3 * CoordinateBytes) return null;
            var size = BitConverter.ToInt32(blob, 4);
            if (size != CoordinateBytes) return null;
            var x = new byte[CoordinateBytes];
            var y = new byte[CoordinateBytes];
            var d = new byte[CoordinateBytes];
            Buffer.BlockCopy(blob, 8, x, 0, CoordinateBytes);
            Buffer.BlockCopy(blob, 8 + CoordinateBytes, y, 0, CoordinateBytes);
            Buffer.BlockCopy(blob, 8 + 2 * CoordinateBytes, d, 0, CoordinateBytes);
            return new FileTransferEcKey(x, y, d);
        }

        private static byte[] TrimLeadingZeros(byte[] value, int length)
        {
            if (value == null) return null;
            if (value.Length == length) return value;
            if (value.Length > length) return null;
            var padded = new byte[length];
            Buffer.BlockCopy(value, 0, padded, length - value.Length, value.Length);
            return padded;
        }

        public static FileTransferEcKey FromPublicPoint(byte[] point)
        {
            if (point == null || point.Length != 1 + CoordinateBytes * 2 || point[0] != 0x04)
            {
                throw new InvalidDataException("A P-256 public key must be a 65-byte uncompressed SEC1 point.");
            }
            var x = new byte[CoordinateBytes];
            var y = new byte[CoordinateBytes];
            Buffer.BlockCopy(point, 1, x, 0, CoordinateBytes);
            Buffer.BlockCopy(point, 1 + CoordinateBytes, y, 0, CoordinateBytes);
            return new FileTransferEcKey(x, y, null);
        }

        public byte[] PublicPoint()
        {
            var point = new byte[1 + CoordinateBytes * 2];
            point[0] = 0x04;
            Buffer.BlockCopy(X, 0, point, 1, CoordinateBytes);
            Buffer.BlockCopy(Y, 0, point, 1 + CoordinateBytes, CoordinateBytes);
            return point;
        }

        public string PublicPointBase64Url()
        {
            return FileTransferCrypto.Base64Url(PublicPoint());
        }
    }

    /// <summary>
    /// Relay envelope cryptography (ADR-0005). Windows has no HKDF or AES-GCM in the .NET Framework,
    /// so the frozen profile is HKDF-SHA256 over SHA-256 of the raw ECDH secret, then AES-256-CBC
    /// with HMAC-SHA256 (encrypt then MAC). Every constant here is part of the frozen contract in
    /// docs/file-transfer/12-file-transfer-3-contract-freeze.md and must match the other clients.
    /// </summary>
    internal static class FileTransferCrypto
    {
        public const int KeyBytes = 32;
        public const int IvBytes = 16;
        public const int TagBytes = 32;

        /// <summary>Salt for every derivation in the relay profile.</summary>
        public const string RelaySalt = "paxclip-relay-v1";
        public const string KekInfo = "paxclip-relay-kek-v1";
        public const string MetaKeyInfo = "paxclip-relay-meta-enc-v1";
        public const string MetaMacInfo = "paxclip-relay-meta-mac-v1";
        public const string ChunkKeyInfo = "paxclip-relay-chunk-enc-v1";
        public const string ChunkMacInfo = "paxclip-relay-chunk-mac-v1";

        /// <summary>
        /// SHA-256 of the raw ECDH x-coordinate. Both sides must derive the same 32 bytes before
        /// HKDF runs, and the published vector pins the value so a wrong KDF is caught immediately.
        /// </summary>
        public static byte[] Agree(FileTransferEcKey own, FileTransferEcKey peer)
        {
            if (own == null || !own.HasPrivate)
            {
                throw new ArgumentException("The local P-256 key must include its private scalar.", "own");
            }
            if (peer == null)
            {
                throw new ArgumentNullException("peer");
            }
            var mine = new ECParameters
            {
                Curve = ECCurve.NamedCurves.nistP256,
                D = own.D,
                Q = new ECPoint { X = own.X, Y = own.Y }
            };
            var theirs = new ECParameters
            {
                Curve = ECCurve.NamedCurves.nistP256,
                Q = new ECPoint { X = peer.X, Y = peer.Y }
            };
            using (var exchange = ECDiffieHellman.Create(mine))
            using (var other = ECDiffieHellman.Create(theirs))
            {
                // The hash KDF with no prepend or append is SHA-256 of the raw ECDH value, which is
                // what the Swift, Kotlin and Go clients compute before running the same HKDF.
                return exchange.DeriveKeyFromHash(other.PublicKey, HashAlgorithmName.SHA256);
            }
        }

        /// <summary>RFC 5869 HKDF with SHA-256. Salt and info are UTF-8 strings from the frozen list.</summary>
        public static byte[] HkdfSha256(byte[] ikm, string salt, string info, int length)
        {
            return HkdfSha256(ikm, Encoding.UTF8.GetBytes(salt ?? string.Empty),
                Encoding.UTF8.GetBytes(info ?? string.Empty), length);
        }

        /// <summary>The same HKDF over raw bytes, so the published RFC 5869 cases can be checked.</summary>
        public static byte[] HkdfSha256(byte[] ikm, byte[] saltBytes, byte[] infoBytes, int length)
        {
            if (ikm == null) throw new ArgumentNullException("ikm");
            if (length <= 0 || length > 255 * KeyBytes)
            {
                throw new ArgumentOutOfRangeException("length", "HKDF output must be between 1 and 8160 bytes.");
            }
            saltBytes = saltBytes ?? new byte[0];
            infoBytes = infoBytes ?? new byte[0];
            byte[] pseudoRandomKey;
            using (var extract = new HMACSHA256(saltBytes.Length == 0 ? new byte[KeyBytes] : saltBytes))
            {
                pseudoRandomKey = extract.ComputeHash(ikm);
            }
            var output = new byte[length];
            var block = new byte[0];
            var offset = 0;
            byte counter = 1;
            using (var expand = new HMACSHA256(pseudoRandomKey))
            {
                while (offset < length)
                {
                    var input = new byte[block.Length + infoBytes.Length + 1];
                    Buffer.BlockCopy(block, 0, input, 0, block.Length);
                    Buffer.BlockCopy(infoBytes, 0, input, block.Length, infoBytes.Length);
                    input[input.Length - 1] = counter;
                    block = expand.ComputeHash(input);
                    var take = Math.Min(block.Length, length - offset);
                    Buffer.BlockCopy(block, 0, output, offset, take);
                    offset += take;
                    counter++;
                }
            }
            return output;
        }

        public static byte[] Kek(byte[] sharedSecret)
        {
            return HkdfSha256(sharedSecret, RelaySalt, KekInfo, KeyBytes);
        }

        public static byte[] MetaKey(byte[] cek)
        {
            return HkdfSha256(cek, RelaySalt, MetaKeyInfo, KeyBytes);
        }

        public static byte[] MetaMacKey(byte[] cek)
        {
            return HkdfSha256(cek, RelaySalt, MetaMacInfo, KeyBytes);
        }

        public static byte[] ChunkKey(byte[] cek)
        {
            return HkdfSha256(cek, RelaySalt, ChunkKeyInfo, KeyBytes);
        }

        public static byte[] ChunkMacKey(byte[] cek)
        {
            return HkdfSha256(cek, RelaySalt, ChunkMacInfo, KeyBytes);
        }

        /// <summary>
        /// Wraps the per-transfer content key with a key-encryption key. The CEK is exactly two AES
        /// blocks, so the zero IV wrap needs no padding and is byte-for-byte reproducible.
        /// </summary>
        public static byte[] WrapCek(byte[] sharedSecret, byte[] cek)
        {
            if (cek == null || cek.Length != KeyBytes)
            {
                throw new ArgumentException("A content key must be 32 bytes.", "cek");
            }
            return AesCbc(Kek(sharedSecret), new byte[IvBytes], cek, PaddingMode.None);
        }

        public static byte[] UnwrapCek(byte[] sharedSecret, byte[] wrapped)
        {
            if (wrapped == null || wrapped.Length != KeyBytes)
            {
                throw new ArgumentException("A wrapped content key must be 32 bytes.", "wrapped");
            }
            return AesCbcDecrypt(Kek(sharedSecret), new byte[IvBytes], wrapped, PaddingMode.None);
        }

        /// <summary>
        /// The associated data a relay chunk is bound to. The server stores the index but never checks
        /// it; binding it into the MAC is what stops a chunk from being moved to another slot
        /// (docs/file-transfer/13-relay-contract.md).
        /// </summary>
        public static string ChunkAad(string transferId, int entryIndex, int chunkIndex)
        {
            return "paxclip-relay-chunk-v1|" + (transferId ?? string.Empty) + "|" +
                entryIndex.ToString(CultureInfo.InvariantCulture) + "|" +
                chunkIndex.ToString(CultureInfo.InvariantCulture);
        }

        /// <summary>Seals one chunk: AES-256-CBC with a per-chunk IV, HMAC over AAD, IV and ciphertext.</summary>
        public static byte[] SealChunk(byte[] cek, byte[] iv, string aad, byte[] plaintext)
        {
            if (iv == null || iv.Length != IvBytes) throw new ArgumentException("A 16-byte IV is required.", "iv");
            var ciphertext = AesCbc(ChunkKey(cek), iv, plaintext ?? new byte[0], PaddingMode.PKCS7);
            var blob = new byte[iv.Length + ciphertext.Length];
            Buffer.BlockCopy(iv, 0, blob, 0, iv.Length);
            Buffer.BlockCopy(ciphertext, 0, blob, iv.Length, ciphertext.Length);
            var tag = ChunkTag(cek, aad, iv, ciphertext);
            var sealed_ = new byte[blob.Length + tag.Length];
            Buffer.BlockCopy(blob, 0, sealed_, 0, blob.Length);
            Buffer.BlockCopy(tag, 0, sealed_, blob.Length, tag.Length);
            return sealed_;
        }

        public static byte[] ChunkTag(byte[] cek, string aad, byte[] iv, byte[] ciphertext)
        {
            var aadBytes = Encoding.UTF8.GetBytes(aad ?? string.Empty);
            var input = new byte[aadBytes.Length + iv.Length + ciphertext.Length];
            Buffer.BlockCopy(aadBytes, 0, input, 0, aadBytes.Length);
            Buffer.BlockCopy(iv, 0, input, aadBytes.Length, iv.Length);
            Buffer.BlockCopy(ciphertext, 0, input, aadBytes.Length + iv.Length, ciphertext.Length);
            using (var mac = new HMACSHA256(ChunkMacKey(cek)))
            {
                return mac.ComputeHash(input);
            }
        }

        /// <summary>Opens a sealed chunk. A wrong AAD, a moved chunk or a bad key all fail the same check.</summary>
        public static bool TryOpenChunk(byte[] cek, string aad, byte[] sealedBytes, out byte[] plaintext)
        {
            plaintext = null;
            if (cek == null || cek.Length != KeyBytes) return false;
            if (sealedBytes == null || sealedBytes.Length <= IvBytes + TagBytes) return false;
            var ciphertextLength = sealedBytes.Length - IvBytes - TagBytes;
            if (ciphertextLength <= 0 || ciphertextLength % 16 != 0) return false;
            var iv = new byte[IvBytes];
            var ciphertext = new byte[ciphertextLength];
            var tag = new byte[TagBytes];
            Buffer.BlockCopy(sealedBytes, 0, iv, 0, IvBytes);
            Buffer.BlockCopy(sealedBytes, IvBytes, ciphertext, 0, ciphertextLength);
            Buffer.BlockCopy(sealedBytes, IvBytes + ciphertextLength, tag, 0, TagBytes);
            var expected = ChunkTag(cek, aad, iv, ciphertext);
            if (!FileTransferHashing.ConstantTimeEquals(expected, tag)) return false;
            try
            {
                plaintext = AesCbcDecrypt(ChunkKey(cek), iv, ciphertext, PaddingMode.PKCS7);
                return true;
            }
            catch (CryptographicException)
            {
                return false;
            }
        }

        public static byte[] AesCbc(byte[] key, byte[] iv, byte[] data, PaddingMode padding)
        {
            if (key == null || key.Length != KeyBytes) throw new ArgumentException("An AES-256 key is required.", "key");
            if (iv == null || iv.Length != IvBytes) throw new ArgumentException("A 16-byte IV is required.", "iv");
            if (data == null) throw new ArgumentNullException("data");
            using (var aes = new AesCryptoServiceProvider())
            {
                aes.Key = key;
                aes.IV = iv;
                aes.Mode = CipherMode.CBC;
                aes.Padding = padding;
                using (var encryptor = aes.CreateEncryptor())
                {
                    return encryptor.TransformFinalBlock(data, 0, data.Length);
                }
            }
        }

        public static byte[] AesCbcDecrypt(byte[] key, byte[] iv, byte[] data, PaddingMode padding)
        {
            if (key == null || key.Length != KeyBytes) throw new ArgumentException("An AES-256 key is required.", "key");
            if (iv == null || iv.Length != IvBytes) throw new ArgumentException("A 16-byte IV is required.", "iv");
            if (data == null) throw new ArgumentNullException("data");
            using (var aes = new AesCryptoServiceProvider())
            {
                aes.Key = key;
                aes.IV = iv;
                aes.Mode = CipherMode.CBC;
                aes.Padding = padding;
                using (var decryptor = aes.CreateDecryptor())
                {
                    return decryptor.TransformFinalBlock(data, 0, data.Length);
                }
            }
        }

        /// <summary>
        /// Encrypts the clip metadata. The tag covers the IV and the ciphertext, so a modified IV
        /// fails the same check as modified content.
        /// </summary>
        public static void MetaEncrypt(byte[] cek, byte[] iv, byte[] plaintext, out byte[] ciphertext, out byte[] tag)
        {
            ciphertext = AesCbc(MetaKey(cek), iv, plaintext, PaddingMode.PKCS7);
            tag = MetaTag(cek, iv, ciphertext);
        }

        public static byte[] MetaTag(byte[] cek, byte[] iv, byte[] ciphertext)
        {
            var input = new byte[iv.Length + ciphertext.Length];
            Buffer.BlockCopy(iv, 0, input, 0, iv.Length);
            Buffer.BlockCopy(ciphertext, 0, input, iv.Length, ciphertext.Length);
            using (var mac = new HMACSHA256(MetaMacKey(cek)))
            {
                return mac.ComputeHash(input);
            }
        }

        public static bool TryMetaDecrypt(byte[] cek, byte[] iv, byte[] ciphertext, byte[] tag, out byte[] plaintext)
        {
            plaintext = null;
            if (cek == null || cek.Length != KeyBytes || iv == null || iv.Length != IvBytes) return false;
            if (ciphertext == null || tag == null || tag.Length != TagBytes) return false;
            if (ciphertext.Length == 0 || ciphertext.Length % 16 != 0) return false;
            var expected = MetaTag(cek, iv, ciphertext);
            if (!FileTransferHashing.ConstantTimeEquals(expected, tag)) return false;
            try
            {
                plaintext = AesCbcDecrypt(MetaKey(cek), iv, ciphertext, PaddingMode.PKCS7);
                return true;
            }
            catch (CryptographicException)
            {
                return false;
            }
        }

        public static byte[] Sha256(byte[] data)
        {
            using (var sha = SHA256.Create())
            {
                return sha.ComputeHash(data ?? new byte[0]);
            }
        }

        public static byte[] ParseHex32(string value)
        {
            if (value == null || value.Length != FileTransferEcKey.CoordinateBytes * 2) return null;
            var bytes = new byte[FileTransferEcKey.CoordinateBytes];
            for (var index = 0; index < bytes.Length; index++)
            {
                var high = HexValue(value[index * 2]);
                var low = HexValue(value[index * 2 + 1]);
                if (high < 0 || low < 0) return null;
                bytes[index] = (byte)((high << 4) | low);
            }
            return bytes;
        }

        private static int HexValue(char character)
        {
            if (character >= '0' && character <= '9') return character - '0';
            if (character >= 'a' && character <= 'f') return character - 'a' + 10;
            if (character >= 'A' && character <= 'F') return character - 'A' + 10;
            return -1;
        }

        public static string Base64Url(byte[] value)
        {
            if (value == null) return string.Empty;
            return Convert.ToBase64String(value).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }

        public static bool TryFromBase64Url(string value, out byte[] bytes)
        {
            bytes = null;
            if (value == null) return false;
            var padded = value.Replace('-', '+').Replace('_', '/');
            switch (padded.Length % 4)
            {
                case 2: padded += "=="; break;
                case 3: padded += "="; break;
                case 1: return false;
            }
            try
            {
                bytes = Convert.FromBase64String(padded);
                return true;
            }
            catch (FormatException)
            {
                return false;
            }
        }

        /// <summary>Decodes a base64url value, or returns null when it is not usable.</summary>
        public static byte[] FromBase64UrlOrNull(string value)
        {
            byte[] bytes;
            return TryFromBase64Url(value, out bytes) ? bytes : null;
        }

        public static string Hex(byte[] value)
        {
            return FileTransferProtocol.Hex(value);
        }

        /// <summary>Lower-case hex with no separators, as the wire uses for digests.</summary>
        public static string ToHex(byte[] value)
        {
            if (value == null) return string.Empty;
            var builder = new StringBuilder(value.Length * 2);
            for (var index = 0; index < value.Length; index++)
            {
                builder.Append(value[index].ToString("x2", CultureInfo.InvariantCulture));
            }
            return builder.ToString();
        }
    }
}