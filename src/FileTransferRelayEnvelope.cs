using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Builds and opens the end-to-end relay envelope. The server only ever stores what this class
    /// produces: a base64 content key wrapped once per trusted device, and the clip metadata sealed
    /// with a separate key. Nothing here is reversible without the recipient's private key, so a
    /// relay — or anyone who reads its disk — learns neither a file name nor a byte of content
    /// (ADR-0002, ADR-0005).
    /// </summary>
    internal static class FileTransferRelayEnvelope
    {
        public const string MediaType = "application/x-paxclip-relay-envelope";
        public const int TtlHoursDefault = 24;
        public const int TtlHoursMaximum = 168;

        /// <summary>Replaces the metadata blob in a published envelope: <c>iv || ciphertext || tag</c>.</summary>
        public static string PackMeta(byte[] iv, byte[] ciphertext, byte[] tag)
        {
            var all = new byte[iv.Length + ciphertext.Length + tag.Length];
            Buffer.BlockCopy(iv, 0, all, 0, iv.Length);
            Buffer.BlockCopy(ciphertext, 0, all, iv.Length, ciphertext.Length);
            Buffer.BlockCopy(tag, 0, all, iv.Length + ciphertext.Length, tag.Length);
            return Convert.ToBase64String(all);
        }

        public static bool TryUnpackMeta(string value, out byte[] iv, out byte[] ciphertext, out byte[] tag)
        {
            iv = null;
            ciphertext = null;
            tag = null;
            if (string.IsNullOrEmpty(value)) return false;
            byte[] all;
            try
            {
                all = Convert.FromBase64String(value);
            }
            catch (FormatException)
            {
                return false;
            }
            if (all.Length <= FileTransferCrypto.IvBytes + FileTransferCrypto.TagBytes) return false;
            var ciphertextLength = all.Length - FileTransferCrypto.IvBytes - FileTransferCrypto.TagBytes;
            if (ciphertextLength % 16 != 0) return false;
            iv = new byte[FileTransferCrypto.IvBytes];
            ciphertext = new byte[ciphertextLength];
            tag = new byte[FileTransferCrypto.TagBytes];
            Buffer.BlockCopy(all, 0, iv, 0, iv.Length);
            Buffer.BlockCopy(all, iv.Length, ciphertext, 0, ciphertextLength);
            Buffer.BlockCopy(all, iv.Length + ciphertextLength, tag, 0, tag.Length);
            return true;
        }

        /// <summary>
        /// Seals the announcement for every target device. <paramref name="contentKey"/> is per
        /// transfer; each recipient gets the same key wrapped with a key only it can derive.
        /// </summary>
        public static FileTransferRelayEnvelopeBuild Build(FileTransferClipMeta meta, byte[] contentKey,
            IEnumerable<FileTransferPairedDevice> targets, string senderDeviceId, int ttlHours)
        {
            if (meta == null) throw new ArgumentNullException("meta");
            if (contentKey == null || contentKey.Length != FileTransferCrypto.KeyBytes)
            {
                throw new ArgumentException("A relay content key must be 32 bytes.", "contentKey");
            }
            var list = (targets ?? new List<FileTransferPairedDevice>())
                .Where(device => device != null && !string.IsNullOrEmpty(device.DeviceId) && device.ReceiveAllowed)
                .ToList();
            if (list.Count == 0)
            {
                throw new InvalidOperationException("No paired device accepts relayed files, so there is nobody to wrap the key for.");
            }

            var result = new FileTransferRelayEnvelopeBuild();
            result.ContentKey = contentKey;
            var metaIv = FileTransferRelayEnvelope.RandomIv();
            result.MetaIv = metaIv;
            byte[] metaCiphertext;
            byte[] metaTag;
            var plaintext = Encoding.UTF8.GetBytes(meta.ToJson());
            FileTransferCrypto.MetaEncrypt(contentKey, metaIv, plaintext, out metaCiphertext, out metaTag);
            result.EncryptedMeta = PackMeta(metaIv, metaCiphertext, metaTag);

            var recipients = new List<object>();
            foreach (var device in list)
            {
                var peer = FileTransferEcKey.FromPublicBase64(device.PublicKeyB64);
                if (peer == null || !peer.HasPoint)
                {
                    result.SkippedDevices.Add(device.Name);
                    continue;
                }
                var ephemeral = FileTransferEcKey.Create();
                var sharedSecret = FileTransferCrypto.Agree(ephemeral, peer);
                var wrapped = FileTransferCrypto.WrapCek(sharedSecret, contentKey);
                var map = FileTransferJson.NewObject();
                map["device_id"] = device.DeviceId;
                map["wrapped_cek_b64"] = Convert.ToBase64String(wrapped);
                map["ephemeral_pub_b64"] = ephemeral.PublicKeyBase64();
                recipients.Add(map);
                result.Targets.Add(device);
            }
            if (recipients.Count == 0)
            {
                throw new InvalidOperationException(
                    "None of the selected devices has a usable relay public key; pair them again.");
            }

            var envelope = FileTransferJson.NewObject();
            envelope["transfer_id"] = meta.ClipId;
            envelope["clip_id"] = meta.ClipId;
            envelope["sender_device_id"] = senderDeviceId ?? string.Empty;
            var targetIds = new List<object>(result.Targets.Count);
            foreach (var device in result.Targets) targetIds.Add(device.DeviceId);
            envelope["target_device_ids"] = targetIds;
            envelope["recipients"] = recipients;
            envelope["encrypted_meta_b64"] = result.EncryptedMeta;
            envelope["mode"] = meta.TransferMode;
            envelope["total_bytes"] = meta.TotalBytes;
            envelope["ttl_hours"] = Math.Max(1, Math.Min(ttlHours <= 0 ? TtlHoursDefault : ttlHours, TtlHoursMaximum));
            result.Json = FileTransferJson.Write(envelope);
            return result;
        }

        /// <summary>
        /// Opens an envelope with this device's own key. A device that is not a recipient finds no
        /// wrapped key and simply cannot continue, which is how revocation takes effect instantly.
        /// </summary>
        public static bool TryOpen(string envelopeJson, FileTransferEcKey ownKey, string ownDeviceId,
            out FileTransferClipMeta meta, out byte[] contentKey, out string reason, out string message)
        {
            meta = null;
            contentKey = null;
            reason = string.Empty;
            message = string.Empty;
            if (ownKey == null || !ownKey.HasPrivate)
            {
                reason = "identity_missing";
                message = "This device has no private key to open the envelope.";
                return false;
            }
            IDictionary<string, object> envelope;
            try
            {
                envelope = FileTransferJson.ParseObject(envelopeJson);
            }
            catch (InvalidDataException)
            {
                reason = "envelope_invalid";
                message = "The relayed envelope could not be read.";
                return false;
            }

            var recipients = FileTransferJson.GetArray(envelope, "recipients");
            string wrapped = null;
            string ephemeralPoint = null;
            for (var index = 0; index < recipients.Count; index++)
            {
                var item = recipients[index] as IDictionary<string, object>;
                if (item == null) continue;
                if (!string.Equals(FileTransferJson.GetString(item, "device_id", string.Empty), ownDeviceId,
                    StringComparison.Ordinal)) continue;
                wrapped = FileTransferJson.GetString(item, "wrapped_cek_b64", string.Empty);
                ephemeralPoint = FileTransferJson.GetString(item, "ephemeral_pub_b64", string.Empty);
                break;
            }
            if (string.IsNullOrEmpty(wrapped) || string.IsNullOrEmpty(ephemeralPoint))
            {
                reason = "not_a_recipient";
                message = "This envelope was not addressed to this device.";
                return false;
            }

            byte[] wrappedBytes;
            try
            {
                wrappedBytes = Convert.FromBase64String(wrapped);
            }
            catch (FormatException)
            {
                reason = "envelope_invalid";
                message = "The wrapped content key is not valid base64.";
                return false;
            }
            var ephemeral = FileTransferEcKey.FromPublicBase64(ephemeralPoint);
            if (ephemeral == null)
            {
                reason = "envelope_invalid";
                message = "The sender's ephemeral key is not a P-256 point.";
                return false;
            }

            byte[] cek;
            byte[] iv;
            byte[] ciphertext;
            byte[] tag;
            if (!TryUnpackMeta(FileTransferJson.GetString(envelope, "encrypted_meta_b64", string.Empty),
                out iv, out ciphertext, out tag))
            {
                reason = "envelope_invalid";
                message = "The sealed metadata is not a valid blob.";
                return false;
            }

            var sharedSecret = FileTransferCrypto.Agree(ownKey, ephemeral);
            cek = FileTransferCrypto.UnwrapCek(sharedSecret, wrappedBytes);
            byte[] plaintext;
            if (!FileTransferCrypto.TryMetaDecrypt(cek, iv, ciphertext, tag, out plaintext))
            {
                reason = "envelope_rejected";
                message = "The sealed metadata failed its authentication check.";
                return false;
            }

            var parseError = string.Empty;
            var parsed = FileTransferClipMeta.FromJson(Encoding.UTF8.GetString(plaintext), out parseError);
            if (parsed == null)
            {
                reason = "meta_invalid";
                message = parseError.Length > 0 ? parseError : "The sealed metadata is not a valid clip.";
                return false;
            }
            if (!string.Equals(parsed.ClipId, FileTransferJson.GetString(envelope, "transfer_id", string.Empty),
                StringComparison.Ordinal))
            {
                reason = "transfer_mismatch";
                message = "The sealed metadata names a different transfer.";
                return false;
            }
            meta = parsed;
            contentKey = cek;
            return true;
        }

        public static byte[] RandomIv()
        {
            var iv = new byte[FileTransferCrypto.IvBytes];
            using (var random = RandomNumberGenerator.Create())
            {
                random.GetBytes(iv);
            }
            return iv;
        }

        public static byte[] RandomContentKey()
        {
            var key = new byte[FileTransferCrypto.KeyBytes];
            using (var random = RandomNumberGenerator.Create())
            {
                random.GetBytes(key);
            }
            return key;
        }

        /// <summary>Chunks carry their own IV, so the same plaintext in two slots never encrypts alike.</summary>
        public static byte[] SealChunk(byte[] contentKey, string transferId, int entryIndex, int chunkIndex,
            byte[] plaintext)
        {
            var aad = FileTransferCrypto.ChunkAad(transferId, entryIndex, chunkIndex);
            return FileTransferCrypto.SealChunk(contentKey, RandomIv(), aad, plaintext);
        }

        public static bool TryOpenChunk(byte[] contentKey, string transferId, int entryIndex, int chunkIndex,
            byte[] sealedBytes, out byte[] plaintext)
        {
            var aad = FileTransferCrypto.ChunkAad(transferId, entryIndex, chunkIndex);
            return FileTransferCrypto.TryOpenChunk(contentKey, aad, sealedBytes, out plaintext);
        }
    }

    /// <summary>The sealed envelope plus the bookkeeping the sender needs right afterwards.</summary>
    internal sealed class FileTransferRelayEnvelopeBuild
    {
        public string Json;
        public string EncryptedMeta;
        public byte[] ContentKey;
        public byte[] MetaIv;
        public List<FileTransferPairedDevice> Targets;
        public List<string> SkippedDevices;

        public FileTransferRelayEnvelopeBuild()
        {
            Json = string.Empty;
            EncryptedMeta = string.Empty;
            Targets = new List<FileTransferPairedDevice>();
            SkippedDevices = new List<string>();
        }
    }}
