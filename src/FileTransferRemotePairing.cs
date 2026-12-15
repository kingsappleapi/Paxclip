using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Clipman
{
    /// <summary>What one side publishes so the other can pair without a shared network.</summary>
    internal sealed class FileTransferPairingPayload
    {
        public const int Version = 1;
        public const string UriScheme = "paxclip-pair";
        public int VersionValue { get; set; }
        public string ServerHint { get; set; }
        public string DeviceId { get; set; }
        public string DeviceName { get; set; }
        public string PublicKeyB64 { get; set; }
        public string CertificatePin { get; set; }
        public string PairToken { get; set; }
        public long ExpiresUnixMs { get; set; }

        public FileTransferPairingPayload()
        {
            VersionValue = Version;
            ServerHint = string.Empty;
            DeviceId = string.Empty;
            DeviceName = string.Empty;
            PublicKeyB64 = string.Empty;
            CertificatePin = string.Empty;
            PairToken = string.Empty;
        }
    }

    /// <summary>A completed remote pairing, as reported by the server and checked here.</summary>
    internal sealed class FileTransferRemotePairingResult
    {
        public bool Succeeded { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public string DeviceId { get; set; }
        public string DeviceName { get; set; }
        public string CertificatePin { get; set; }
        public string PublicKeyB64 { get; set; }
        public string PairToken { get; set; }

        public FileTransferRemotePairingResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            DeviceId = string.Empty;
            DeviceName = string.Empty;
            CertificatePin = string.Empty;
            PublicKeyB64 = string.Empty;
            PairToken = string.Empty;
        }
    }

    /// <summary>
    /// Cross-network pairing (M1.3): the owner shows a QR code or a token, the other device claims it
    /// through the relay, and the owner only trusts the claim after the code's proof verifies against
    /// the device's own certificate key. The server is a dumb mailbox here too.
    /// </summary>
    internal static class FileTransferRemotePairing
    {
        private const string ProofPrefix = "paxclip-pair-v1|";

        public static FileTransferPairingPayload CreatePayload(FileTransferIdentity identity, string serverHint,
            string pairToken, long expiresUnixMs)
        {
            if (identity == null) throw new ArgumentNullException("identity");
            return new FileTransferPairingPayload
            {
                VersionValue = FileTransferPairingPayload.Version,
                ServerHint = serverHint ?? string.Empty,
                DeviceId = identity.DeviceId,
                DeviceName = identity.Name,
                PublicKeyB64 = identity.PublicKeyB64,
                CertificatePin = identity.CertificatePin,
                PairToken = pairToken ?? string.Empty,
                ExpiresUnixMs = expiresUnixMs
            };
        }

        public static string ToJson(FileTransferPairingPayload payload)
        {
            if (payload == null) throw new ArgumentNullException("payload");
            var map = FileTransferJson.NewObject();
            map["version"] = payload.VersionValue;
            map["server_hint"] = payload.ServerHint ?? string.Empty;
            map["device_id"] = payload.DeviceId ?? string.Empty;
            map["device_name"] = payload.DeviceName ?? string.Empty;
            map["public_key_b64"] = payload.PublicKeyB64 ?? string.Empty;
            map["cert_pin"] = payload.CertificatePin ?? string.Empty;
            map["pair_token"] = payload.PairToken ?? string.Empty;
            map["expires_unix_ms"] = payload.ExpiresUnixMs;
            return FileTransferJson.Write(map);
        }

        public static FileTransferPairingPayload FromJson(string json, out string error)
        {
            error = string.Empty;
            IDictionary<string, object> map;
            try
            {
                map = FileTransferJson.ParseObject(json);
            }
            catch (InvalidDataException)
            {
                error = "The pairing code is not JSON.";
                return null;
            }
            var payload = new FileTransferPairingPayload
            {
                VersionValue = FileTransferJson.GetInt(map, "version", 0),
                ServerHint = FileTransferJson.GetString(map, "server_hint", string.Empty),
                DeviceId = FileTransferJson.GetString(map, "device_id", string.Empty),
                DeviceName = FileTransferJson.GetString(map, "device_name", string.Empty),
                PublicKeyB64 = FileTransferJson.GetString(map, "public_key_b64", string.Empty),
                CertificatePin = FileTransferJson.GetString(map, "cert_pin", string.Empty),
                PairToken = FileTransferJson.GetString(map, "pair_token", string.Empty),
                ExpiresUnixMs = FileTransferJson.GetLong(map, "expires_unix_ms", 0)
            };
            if (payload.VersionValue != FileTransferPairingPayload.Version)
            {
                error = "The pairing code was made by a different Paxclip version.";
                return null;
            }
            if (payload.CertificatePin.Length != 64 || payload.PairToken.Length < 32)
            {
                error = "The pairing code is missing its certificate pin or token.";
                return null;
            }
            return payload;
        }

        /// <summary>The text a QR code carries. It stays a plain URI so any scanner can show it.</summary>
        public static string ToUri(FileTransferPairingPayload payload)
        {
            var json = Encoding.UTF8.GetBytes(ToJson(payload));
            return FileTransferPairingPayload.UriScheme + "://" + FileTransferPairingPayload.Version.ToString(
                CultureInfo.InvariantCulture) + "/" + FileTransferEscape(json);
        }

        public static FileTransferPairingPayload FromUri(string uri, out string error)
        {
            error = string.Empty;
            if (string.IsNullOrWhiteSpace(uri))
            {
                error = "The pairing code is empty.";
                return null;
            }
            var text = uri.Trim();
            var prefix = FileTransferPairingPayload.UriScheme + "://";
            if (!text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            {
                error = "This is not a Paxclip pairing code.";
                return null;
            }
            var rest = text.Substring(prefix.Length);
            var slash = rest.IndexOf('/');
            if (slash < 0)
            {
                error = "The pairing code has no version marker.";
                return null;
            }
            var encoded = rest.Substring(slash + 1);
            byte[] json;
            if (!TryUnescape(encoded, out json))
            {
                error = "The pairing code payload is not readable.";
                return null;
            }
            return FromJson(Encoding.UTF8.GetString(json), out error);
        }

        /// <summary>
        /// Signs the claim with the claiming device's certificate key. The owner verifies it with the
        /// public point in the claim, so a code copied by a third party cannot pair silently.
        /// </summary>
        public static string SignClaim(FileTransferEcKey relayKey, string pairToken, string ownerPin,
            string deviceId)
        {
            if (relayKey == null || !relayKey.HasPrivate) return string.Empty;
            try
            {
                using (var ecdsa = ECDsa.Create(new ECParameters
                {
                    Curve = ECCurve.NamedCurves.nistP256,
                    D = relayKey.D,
                    Q = new ECPoint { X = relayKey.X, Y = relayKey.Y }
                }))
                {
                    return Convert.ToBase64String(ecdsa.SignData(ProofInput(pairToken, ownerPin, deviceId),
                        HashAlgorithmName.SHA256));
                }
            }
            catch (CryptographicException)
            {
                return string.Empty;
            }
        }

        public static bool VerifyClaim(string claimPublicKeyB64, string proofBase64, string pairToken,
            string ownerPin, string deviceId)
        {
            var key = FileTransferEcKey.FromPublicBase64(claimPublicKeyB64);
            if (key == null || key.HasPoint == false || string.IsNullOrEmpty(proofBase64)) return false;
            byte[] signature;
            try
            {
                signature = Convert.FromBase64String(proofBase64);
            }
            catch (FormatException)
            {
                return false;
            }
            try
            {
                using (var ecdsa = ECDsa.Create(new ECParameters
                {
                    Curve = ECCurve.NamedCurves.nistP256,
                    Q = new ECPoint { X = key.X, Y = key.Y }
                }))
                {
                    return ecdsa.VerifyData(ProofInput(pairToken, ownerPin, deviceId), signature,
                        HashAlgorithmName.SHA256);
                }
            }
            catch (CryptographicException)
            {
                return false;
            }
        }

        private static byte[] ProofInput(string pairToken, string ownerPin, string deviceId)
        {
            return Encoding.UTF8.GetBytes(ProofPrefix + (pairToken ?? string.Empty) + "|" +
                (ownerPin ?? string.Empty) + "|" + (deviceId ?? string.Empty));
        }

        /// <summary>Asks the server for a token, then returns the payload to show as a code.</summary>
        public static FileTransferRemotePairingResult Publish(FileTransferRelayClient client,
            FileTransferIdentity identity, string serverHint, int lifetimeMinutes, out FileTransferPairingPayload payload)
        {
            payload = null;
            var result = new FileTransferRemotePairingResult();
            if (client == null)
            {
                result.Reason = "relay_disabled";
                result.Message = "The Paxclip Server relay is switched off, so a pairing code cannot be created.";
                return result;
            }
            var body = FileTransferJson.NewObject();
            body["device_id"] = identity.DeviceId;
            body["device_name"] = identity.Name;
            body["cert_pin"] = identity.CertificatePin;
            body["public_key_b64"] = identity.PublicKeyB64;
            body["ttl_minutes"] = Math.Max(1, Math.Min(lifetimeMinutes, 60));
            var response = client.CreatePairingToken(FileTransferJson.Write(body));
            if (!response.Succeeded)
            {
                result.Reason = response.Reason;
                result.Message = response.Message;
                return result;
            }
            IDictionary<string, object> map;
            try
            {
                map = FileTransferJson.ParseObject(response.Body);
            }
            catch (InvalidDataException)
            {
                result.Reason = "pairing_invalid";
                result.Message = "Paxclip Server returned an unreadable pairing token.";
                return result;
            }
            var token = FileTransferJson.GetString(map, "PairToken", string.Empty);
            var expires = FileTransferJson.GetLong(map, "ExpiresUnixMs", 0);
            if (token.Length < 32)
            {
                result.Reason = "pairing_invalid";
                result.Message = "Paxclip Server did not return a pairing token.";
                return result;
            }
            payload = CreatePayload(identity, serverHint, token, expires);
            result.Succeeded = true;
            result.PairToken = token;
            result.DeviceId = identity.DeviceId;
            result.DeviceName = identity.Name;
            result.CertificatePin = identity.CertificatePin;
            result.PublicKeyB64 = identity.PublicKeyB64;
            return result;
        }

        /// <summary>Claims somebody else's code from this device.</summary>
        public static FileTransferRemotePairingResult Claim(FileTransferRelayClient client,
            FileTransferIdentity identity, FileTransferPairingPayload shown)
        {
            var result = new FileTransferRemotePairingResult();
            if (client == null)
            {
                result.Reason = "relay_disabled";
                result.Message = "The Paxclip Server relay is switched off, so this code cannot be claimed.";
                return result;
            }
            if (shown == null || shown.PairToken.Length < 32)
            {
                result.Reason = "pairing_invalid";
                result.Message = "That pairing code is incomplete.";
                return result;
            }
            if (shown.ExpiresUnixMs > 0 && shown.ExpiresUnixMs <= FileTransferProtocol.NowUnixMs())
            {
                result.Reason = "pairing_expired";
                result.Message = "That pairing code has expired. Ask for a new one.";
                return result;
            }
            var proof = SignClaim(identity.Relay == null ? null : identity.Relay.Key, shown.PairToken,
                shown.CertificatePin, identity.DeviceId);
            var body = FileTransferJson.NewObject();
            body["device_id"] = identity.DeviceId;
            body["device_name"] = identity.Name;
            body["cert_pin"] = identity.CertificatePin;
            body["public_key_b64"] = identity.PublicKeyB64;
            body["proof"] = proof;
            var response = client.ClaimPairingToken(shown.PairToken, FileTransferJson.Write(body));
            if (!response.Succeeded)
            {
                result.Reason = response.Reason;
                result.Message = response.Message;
                return result;
            }
            result.Succeeded = true;
            result.PairToken = shown.PairToken;
            result.DeviceId = shown.DeviceId;
            result.DeviceName = shown.DeviceName;
            result.CertificatePin = shown.CertificatePin;
            result.PublicKeyB64 = shown.PublicKeyB64;
            return result;
        }

        /// <summary>
        /// Reads the claim the other device made and verifies its proof. Only a verified claim may be
        /// written to the trust store.
        /// </summary>
        public static FileTransferRemotePairingResult ReadClaim(FileTransferRelayClient client, string pairToken,
            string ownerPin)
        {
            var result = new FileTransferRemotePairingResult();
            if (client == null)
            {
                result.Reason = "relay_disabled";
                result.Message = "The Paxclip Server relay is switched off.";
                return result;
            }
            var response = client.ReadPairingToken(pairToken);
            if (!response.Succeeded)
            {
                result.Reason = response.Reason;
                result.Message = response.Message;
                return result;
            }
            IDictionary<string, object> map;
            try
            {
                map = FileTransferJson.ParseObject(response.Body);
            }
            catch (InvalidDataException)
            {
                result.Reason = "pairing_invalid";
                result.Message = "Paxclip Server returned an unreadable pairing record.";
                return result;
            }
            if (!FileTransferJson.GetBool(map, "Claimed", false))
            {
                result.Reason = "pairing_pending";
                result.Message = "No device has claimed this code yet.";
                return result;
            }
            var claim = map["Claim"] as IDictionary<string, object>;
            if (claim == null)
            {
                result.Reason = "pairing_invalid";
                result.Message = "The claimed record has no device details.";
                return result;
            }
            var deviceId = FileTransferJson.GetString(claim, "device_id", string.Empty);
            var pin = FileTransferJson.GetString(claim, "cert_pin", string.Empty);
            var publicKey = FileTransferJson.GetString(claim, "public_key_b64", string.Empty);
            var proof = FileTransferJson.GetString(claim, "proof", string.Empty);
            if (!VerifyClaim(publicKey, proof, pairToken, ownerPin, deviceId))
            {
                result.Reason = "pairing_proof_invalid";
                result.Message = "The claim's signature does not match its certificate.";
                return result;
            }
            result.Succeeded = true;
            result.DeviceId = deviceId;
            result.DeviceName = FileTransferJson.GetString(claim, "device_name", string.Empty);
            result.CertificatePin = pin;
            result.PublicKeyB64 = publicKey;
            result.PairToken = pairToken;
            return result;
        }

        /// <summary>
        /// The only honest check for a cross-network pairing: both screens must show the same short
        /// fingerprint before either side stores the other.
        /// </summary>
        public static string ShortFingerprint(string certificatePin)
        {
            var pin = (certificatePin ?? string.Empty).Trim().ToLowerInvariant();
            if (pin.Length < 16) return string.Empty;
            var builder = new StringBuilder(9);
            for (var index = 0; index < 8 && index < pin.Length; index++)
            {
                if (index > 0 && index % 4 == 0) builder.Append('-');
                builder.Append(pin[index]);
            }
            return builder.ToString().ToUpperInvariant();
        }

        private static string FileTransferEscape(byte[] data)
        {
            return FileTransferCrypto.Base64Url(data);
        }

        private static bool TryUnescape(string text, out byte[] data)
        {
            return FileTransferCrypto.TryFromBase64Url(text, out data) && data != null && data.Length > 0;
        }
    }}
