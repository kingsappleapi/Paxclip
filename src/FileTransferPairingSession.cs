using System;
using System.IO;
using System.Collections.Generic;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;

namespace Clipman
{
    internal sealed class FileTransferPairingResult
    {
        public bool Succeeded;
        /// <summary>True when the other device was already trusted and no approval was needed.</summary>
        public bool AlreadyPaired;
        public string Reason;
        public string Message;
        public string DeviceId;
        public string DeviceName;
        public string CertificatePin;
        /// <summary>The other device's listening port, when it published one during pairing.</summary>
        public int PeerPort;
        /// <summary>
        /// The other device's relay public point, read from the certificate it presented. The trust
        /// store keeps it so a later relay can wrap a content key without asking again.
        /// </summary>
        public string PeerPublicKeyB64;

        public FileTransferPairingResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            DeviceId = string.Empty;
            DeviceName = string.Empty;
            CertificatePin = string.Empty;
            PeerPublicKeyB64 = string.Empty;
        }
    }

    /// <summary>
    /// Pairing over the same listener as transfers, in two forms. Normally one device asks and the
    /// other person only approves a prompt; the code path is kept for older builds. Both end with a
    /// proof keyed by a fresh ephemeral ECDH secret and bound to both certificates, so neither a
    /// relay nor an offline guess can succeed.
    /// </summary>
    internal static class FileTransferPairingSession
    {
        /// <summary>Reads the relay point a pairing answer carries, ignoring anything malformed.</summary>
        internal static string RelayKeyFrom(IDictionary<string, object> answer)
        {
            if (answer == null) return string.Empty;
            return RelayPointOf(FileTransferJson.GetString(answer, "relay_pub", string.Empty));
        }

        /// <summary>Keeps only a well-formed P-256 point, so a broken peer cannot poison the trust store.</summary>
        internal static string RelayPointOf(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;
            var key = FileTransferEcKey.FromPublicBase64(value.Trim());
            return key == null || !key.HasPoint ? string.Empty : value.Trim();
        }

        public const int PairingWindowSeconds = 60;
        public const int MaximumAttempts = 5;
        /// <summary>How long the other person has to answer a pairing request.</summary>
        public const int DecisionSeconds = 45;
        /// <summary>Read timeout while waiting for that answer, with room for the transport to settle.</summary>
        public const int DecisionTimeoutMilliseconds = (DecisionSeconds + 20) * 1000;

        private const string OlderDeviceMessage =
            "The other device runs an older Paxclip that cannot show pairing requests. Update Paxclip there, then try again.";

        public static FileTransferPairingResult Initiate(FileTransferIdentity identity, string address, int port,
            string code, Action<string, Exception> log)
        {
            var result = new FileTransferPairingResult();
            if (identity == null) throw new ArgumentNullException("identity");
            if (string.IsNullOrEmpty(code) || code.Length < 4)
            {
                result.Reason = "code_required";
                result.Message = "Enter the pairing code shown on the other device.";
                return result;
            }

            TcpClient client = null;
            SslStream ssl = null;
            try
            {
                client = FileTransferSession.Connect(address, port, FileTransferSession.DefaultTimeoutMilliseconds);
                var serverPin = string.Empty;
                ssl = new SslStream(client.GetStream(), false, delegate(object sender, X509Certificate certificate,
                    X509Chain chain, SslPolicyErrors errors)
                {
                    if (certificate == null) return false;
                    serverPin = FileTransferIdentity.PinOf(new X509Certificate2(certificate));
                    return serverPin.Length == 64;
                });
                var certificates = new X509CertificateCollection();
                certificates.Add(identity.Certificate);
                ssl.AuthenticateAsClient(address, certificates, FileTransferTls.Protocols(), false);
                if (serverPin.Length != 64)
                {
                    result.Reason = "server_certificate_missing";
                    result.Message = "The other device did not present a usable certificate.";
                    return result;
                }


                using (var local = FileTransferKeyAgreement.Create())
                {
                    var localPoint = local.ExportPublicPoint();
                    var hello = new FileTransferHello
                    {
                        Mode = "pair",
                        DeviceId = identity.DeviceId,
                        DeviceName = identity.Name,
                        EphemeralKey = Convert.ToBase64String(localPoint),
                        RelayPublicKey = identity.PublicKeyB64
                    };
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.Hello, hello.ToJson());

                    var frame = FileTransferFrames.Read(ssl);
                    if (frame == null || frame.Type != FileTransferFrames.HelloAck)
                    {
                        result.Reason = "pairing_refused";
                        result.Message = "The other device is not accepting pairing right now.";
                        return result;
                    }
                    var ack = FileTransferJson.ParseObject(frame.PayloadText);
                    if (!FileTransferJson.GetBool(ack, "ok", false))
                    {
                        result.Reason = FileTransferJson.GetString(ack, "reason", "pairing_refused");
                        result.Message = FileTransferJson.GetString(ack, "message",
                            "The other device refused pairing. Start pairing there first to see its code.");
                        return result;
                    }
                    result.PeerPublicKeyB64 = RelayKeyFrom(ack);
                    var peerPointText = FileTransferJson.GetString(ack, "eph", string.Empty);
                    byte[] peerPoint;
                    try
                    {
                        peerPoint = Convert.FromBase64String(peerPointText);
                    }
                    catch (FormatException)
                    {
                        result.Reason = "pairing_key_invalid";
                        result.Message = "The other device sent an unusable pairing key.";
                        return result;
                    }

                    var pairingKey = local.DerivePairingKey(peerPoint);
                    var clientProof = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ClientRole, code,
                        identity.CertificatePin, serverPin, pairingKey);
                    var proof = FileTransferJson.NewObject();
                    proof["proof"] = clientProof;
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.PairProof, FileTransferJson.Write(proof));

                    var serverProofFrame = FileTransferFrames.Read(ssl);
                    if (serverProofFrame == null || serverProofFrame.Type != FileTransferFrames.PairProof)
                    {
                        result.Reason = "pairing_failed";
                        result.Message = "Pairing did not complete. Check that the code matches.";
                        return result;
                    }
                    var serverProof = FileTransferJson.ParseObject(serverProofFrame.PayloadText);
                    var expected = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ServerRole, code,
                        identity.CertificatePin, serverPin, pairingKey);
                    if (!FileTransferPairing.VerifyProof(expected, FileTransferJson.GetString(serverProof, "proof", string.Empty)))
                    {
                        result.Reason = "pairing_code_mismatch";
                        result.Message = "The pairing code did not match the other device.";
                        return result;
                    }

                    var finalFrame = FileTransferFrames.Read(ssl);
                    if (finalFrame != null && finalFrame.Type == FileTransferFrames.PairResult)
                    {
                        var final = FileTransferJson.ParseObject(finalFrame.PayloadText);
                        if (!FileTransferJson.GetBool(final, "ok", false))
                        {
                            result.Reason = FileTransferJson.GetString(final, "reason", "pairing_failed");
                            result.Message = FileTransferJson.GetString(final, "message", "Pairing did not complete.");
                            return result;
                        }
                    }

                    result.Succeeded = true;
                    result.CertificatePin = serverPin;
                    result.DeviceId = FileTransferIdentity.DeviceIdFor(serverPin);
                    result.DeviceName = FileTransferJson.GetString(ack, "device_name", "Paxclip device");
                    return result;
                }
            }
            catch (Exception ex)
            {
                if (!(ex is System.IO.IOException || ex is SocketException ||
                      ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException ||
                      ex is InvalidDataException || ex is ArgumentException))
                {
                    throw;
                }
                if (log != null) log("File transfer pairing failed.", ex);
                result.Reason = "pairing_connection_failed";
                result.Message = "Paxclip could not reach the other device: " + ex.Message;
                return result;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
            }
        }

        /// <summary>
        /// Asks the other device to pair. Nothing is typed here: the request reaches the other person
        /// as a prompt, and the connection only completes after they approve it. The proof still binds
        /// both certificates to a fresh ECDH secret, so the consent cannot be replayed or relayed by a
        /// device that does not hold the certificate the user approved.
        /// </summary>
        public static FileTransferPairingResult Request(FileTransferIdentity identity, string address, int port,
            string expectedDeviceId, string expectedCertificatePin, int listenPort, Action<string> status,
            Action<string, Exception> log)
        {
            var result = new FileTransferPairingResult();
            if (identity == null) throw new ArgumentNullException("identity");

            TcpClient client = null;
            SslStream ssl = null;
            try
            {
                client = FileTransferSession.Connect(address, port, FileTransferSession.DefaultTimeoutMilliseconds);
                var serverPin = string.Empty;
                var pinToMatch = (expectedCertificatePin ?? string.Empty).Trim();
                ssl = new SslStream(client.GetStream(), false, delegate(object sender, X509Certificate certificate,
                    X509Chain chain, SslPolicyErrors errors)
                {
                    if (certificate == null) return false;
                    serverPin = FileTransferIdentity.PinOf(new X509Certificate2(certificate));
                    if (serverPin.Length != 64) return false;
                    return pinToMatch.Length == 0 ||
                           string.Equals(serverPin, pinToMatch, StringComparison.OrdinalIgnoreCase);
                });
                var certificates = new X509CertificateCollection();
                certificates.Add(identity.Certificate);
                ssl.AuthenticateAsClient(address, certificates, FileTransferTls.Protocols(), false);
                if (serverPin.Length != 64)
                {
                    result.Reason = "server_certificate_missing";
                    result.Message = "The other device did not present a usable certificate.";
                    return result;
                }


                using (var local = FileTransferKeyAgreement.Create())
                {
                    var hello = new FileTransferHello
                    {
                        Mode = "pair_request",
                        DeviceId = identity.DeviceId,
                        DeviceName = identity.Name,
                        EphemeralKey = Convert.ToBase64String(local.ExportPublicPoint()),
                        RelayPublicKey = identity.PublicKeyB64,
                        ListenPort = listenPort
                    };
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.Hello, hello.ToJson());

                    var frame = FileTransferFrames.Read(ssl);
                    if (frame == null || frame.Type != FileTransferFrames.HelloAck)
                    {
                        result.Reason = "pairing_refused";
                        result.Message = "The other device did not accept the pairing request.";
                        return result;
                    }
                    var ack = FileTransferJson.ParseObject(frame.PayloadText);
                    if (!FileTransferJson.GetBool(ack, "ok", false))
                    {
                        result.Reason = FileTransferJson.GetString(ack, "reason", "pairing_refused");
                        result.Message = FileTransferJson.GetString(ack, "message",
                            "The other device refused the pairing request.");
                        if (string.Equals(result.Reason, "pair_required", StringComparison.Ordinal) ||
                            string.Equals(result.Reason, "unsupported_mode", StringComparison.Ordinal))
                        {
                            result.Message = OlderDeviceMessage;
                        }
                        return result;
                    }
                    if (!string.Equals(FileTransferJson.GetString(ack, "mode", string.Empty), "pair_request",
                        StringComparison.Ordinal))
                    {
                        // A build that predates the prompt answers the greeting as a transfer.
                        result.Reason = "pairing_unsupported";
                        result.Message = OlderDeviceMessage;
                        return result;
                    }
                    var ackId = FileTransferJson.GetString(ack, "device_id", string.Empty);
                    var derivedId = FileTransferIdentity.DeviceIdFor(serverPin);
                    if (ackId.Length == 0)
                    {
                        ackId = derivedId;
                    }
                    else if (!string.Equals(ackId, derivedId, StringComparison.OrdinalIgnoreCase))
                    {
                        result.Reason = "device_mismatch";
                        result.Message = "The other device claimed an identity that does not match its certificate.";
                        return result;
                    }
                    if (!string.IsNullOrEmpty(expectedDeviceId) &&
                        !string.Equals(ackId, expectedDeviceId, StringComparison.OrdinalIgnoreCase))
                    {
                        result.Reason = "device_mismatch";
                        result.Message = "The device that answered is not the one you selected. Look for it again and retry.";
                        return result;
                    }
                    result.DeviceName = FileTransferJson.GetString(ack, "device_name", "Paxclip device");
                    result.DeviceId = ackId;
                    result.CertificatePin = serverPin;
                    result.PeerPublicKeyB64 = RelayKeyFrom(ack);

                    if (FileTransferJson.GetBool(ack, "already_paired", false))
                    {
                        result.Succeeded = true;
                        result.AlreadyPaired = true;
                        return result;
                    }

                    byte[] peerPoint;
                    try
                    {
                        peerPoint = Convert.FromBase64String(FileTransferJson.GetString(ack, "eph", string.Empty));
                    }
                    catch (FormatException)
                    {
                        result.Reason = "pairing_key_invalid";
                        result.Message = "The other device sent an unusable pairing key.";
                        return result;
                    }

                    // The other person may take a while to walk over and answer the prompt.
                    try { if (client != null) client.ReceiveTimeout = DecisionTimeoutMilliseconds; }
                    catch (ObjectDisposedException) { }
                    if (status != null)
                    {
                        try { status("prompting"); }
                        catch { }
                    }

                    // Nothing is sent until the other side says its user approved, so a decline is
                    // always read as a decision rather than as a broken connection.
                    var decision = FileTransferFrames.Read(ssl);
                    if (decision == null)
                    {
                        result.Reason = "pairing_cancelled";
                        result.Message = "The other device closed the pairing request.";
                        return result;
                    }
                    if (decision.Type == FileTransferFrames.PairResult)
                    {
                        var refused = FileTransferJson.ParseObject(decision.PayloadText);
                        result.Reason = FileTransferJson.GetString(refused, "reason", "pairing_declined");
                        result.Message = FileTransferJson.GetString(refused, "message",
                            "The other device did not approve the pairing request.");
                        return result;
                    }
                    if (decision.Type != FileTransferFrames.PairAccepted)
                    {
                        result.Reason = "pairing_failed";
                        result.Message = "Pairing did not complete.";
                        return result;
                    }

                    var pairingKey = local.DerivePairingKey(peerPoint);
                    var clientProof = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ClientRole, string.Empty,
                        identity.CertificatePin, serverPin, pairingKey);
                    var proof = FileTransferJson.NewObject();
                    proof["proof"] = clientProof;
                    FileTransferFrames.WriteJson(ssl, FileTransferFrames.PairProof, FileTransferJson.Write(proof));

                    var answer = FileTransferFrames.Read(ssl);
                    if (answer == null)
                    {
                        result.Reason = "pairing_cancelled";
                        result.Message = "The other device closed the pairing request.";
                        return result;
                    }
                    if (answer.Type == FileTransferFrames.PairResult)
                    {
                        var refused = FileTransferJson.ParseObject(answer.PayloadText);
                        result.Reason = FileTransferJson.GetString(refused, "reason", "pairing_failed");
                        result.Message = FileTransferJson.GetString(refused, "message", "Pairing did not complete.");
                        return result;
                    }
                    if (answer.Type != FileTransferFrames.PairProof)
                    {
                        result.Reason = "pairing_failed";
                        result.Message = "Pairing did not complete.";
                        return result;
                    }
                    var serverProof = FileTransferJson.ParseObject(answer.PayloadText);
                    var expected = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ServerRole, string.Empty,
                        identity.CertificatePin, serverPin, pairingKey);
                    if (!FileTransferPairing.VerifyProof(expected,
                        FileTransferJson.GetString(serverProof, "proof", string.Empty)))
                    {
                        result.Reason = "pairing_proof_mismatch";
                        result.Message = "The other device could not prove it holds its certificate. Try again.";
                        return result;
                    }

                    var finalFrame = FileTransferFrames.Read(ssl);
                    if (finalFrame != null && finalFrame.Type == FileTransferFrames.PairResult)
                    {
                        var final = FileTransferJson.ParseObject(finalFrame.PayloadText);
                        if (!FileTransferJson.GetBool(final, "ok", false))
                        {
                            result.Reason = FileTransferJson.GetString(final, "reason", "pairing_failed");
                            result.Message = FileTransferJson.GetString(final, "message", "Pairing did not complete.");
                            return result;
                        }
                    }

                    result.Succeeded = true;
                    return result;
                }
            }
            catch (System.Security.Authentication.AuthenticationException ex)
            {
                if (log != null) log("Paxclip's pairing request was refused before the greeting.", ex);
                result.Reason = "pairing_tls_refused";
                result.Message = "The other device refused the secure connection. Check that Paxclip is running there, " +
                                 "that both devices are on the same network, and that both run the same version of Paxclip.";
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is System.IO.IOException || ex is SocketException ||
                      ex is System.Security.Cryptography.CryptographicException ||
                      ex is InvalidDataException || ex is ArgumentException || ex is ObjectDisposedException))
                {
                    throw;
                }
                if (log != null) log("Paxclip's pairing request did not reach the other device.", ex);
                result.Reason = "pairing_connection_failed";
                result.Message = "Paxclip could not reach the other device. Check the address and that both devices are " +
                                 "on the same network.";
                return result;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
            }
        }

        /// <summary>
        /// Server side of a pairing request. The other person is asked first; only an explicit yes
        /// lets the key confirmation run and the device be trusted.
        /// </summary>
        public static FileTransferPairingResult AcceptRequest(SslStream stream, FileTransferHello hello,
            FileTransferIdentity identity, X509Certificate2 peerCertificate, string peerAddress,
            Func<FileTransferPairRequest, bool> approve)
        {
            var result = new FileTransferPairingResult();
            if (hello == null || !string.Equals(hello.Mode, "pair_request", StringComparison.Ordinal))
            {
                result.Reason = "not_pairing";
                result.Message = "This device is not accepting pairing requests.";
                return result;
            }
            if (peerCertificate == null || identity == null)
            {
                result.Reason = "client_certificate_missing";
                result.Message = "The other device did not present a usable certificate.";
                return result;
            }

            var serverPin = identity.CertificatePin;
            var clientPin = FileTransferIdentity.PinOf(peerCertificate);
            if (clientPin.Length != 64)
            {
                result.Reason = "client_certificate_missing";
                result.Message = "The other device did not present a usable certificate.";
                return result;
            }

            var deviceId = FileTransferIdentity.DeviceIdFor(clientPin);
            if (!string.IsNullOrEmpty(hello.DeviceId) &&
                !string.Equals(hello.DeviceId, deviceId, StringComparison.OrdinalIgnoreCase))
            {
                result.Reason = "device_mismatch";
                result.Message = "The device identified itself with an identity that does not match its certificate.";
                return result;
            }
            var deviceName = CertificateName(peerCertificate);
            if (string.IsNullOrEmpty(deviceName))
            {
                deviceName = string.IsNullOrEmpty(hello.DeviceName) ? "Paxclip device" : hello.DeviceName.Trim();
            }
            if (deviceName.Length > 64) deviceName = deviceName.Substring(0, 64);

            using (var local = FileTransferKeyAgreement.Create())
            {
                var localPoint = local.ExportPublicPoint();
                var ack = FileTransferJson.NewObject();
                ack["protocol"] = FileTransferProtocol.ProtocolId;
                ack["mode"] = "pair_request";
                ack["ok"] = true;
                ack["state"] = "prompting";
                ack["device_id"] = identity.DeviceId;
                ack["device_name"] = identity.Name;
                ack["eph"] = Convert.ToBase64String(localPoint);
                ack["relay_pub"] = identity.PublicKeyB64;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.HelloAck, FileTransferJson.Write(ack));

                var request = new FileTransferPairRequest
                {
                    DeviceId = deviceId,
                    DeviceName = deviceName,
                    Address = peerAddress ?? string.Empty,
                    CertificatePin = clientPin
                };
                var approved = approve != null && approve(request);
                if (!approved)
                {
                    result.Reason = "pairing_declined";
                    result.Message = "The other device did not approve the pairing request.";
                    WriteResult(stream, false, result.Reason, result.Message);
                    return result;
                }

                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairAccepted, "{}");

                byte[] peerPoint;
                try
                {
                    peerPoint = Convert.FromBase64String(hello.EphemeralKey ?? string.Empty);
                }
                catch (FormatException)
                {
                    result.Reason = "pairing_key_invalid";
                    result.Message = "The other device sent an unusable pairing key.";
                    WriteResult(stream, false, result.Reason, result.Message);
                    return result;
                }

                var pairingKey = local.DerivePairingKey(peerPoint);
                var proofFrame = FileTransferFrames.Read(stream);
                if (proofFrame == null || proofFrame.Type != FileTransferFrames.PairProof)
                {
                    result.Reason = "pairing_failed";
                    result.Message = "The other device did not complete the pairing proof.";
                    return result;
                }
                var supplied = FileTransferJson.ParseObject(proofFrame.PayloadText);
                var expectedClient = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ClientRole, string.Empty,
                    clientPin, serverPin, pairingKey);
                if (!FileTransferPairing.VerifyProof(expectedClient,
                    FileTransferJson.GetString(supplied, "proof", string.Empty)))
                {
                    result.Reason = "pairing_proof_mismatch";
                    result.Message = "The other device could not prove it holds its certificate.";
                    WriteResult(stream, false, result.Reason, result.Message);
                    return result;
                }

                var serverProof = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ServerRole, string.Empty,
                    clientPin, serverPin, pairingKey);
                var proof = FileTransferJson.NewObject();
                proof["proof"] = serverProof;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairProof, FileTransferJson.Write(proof));

                var final = FileTransferJson.NewObject();
                final["ok"] = true;
                final["device_id"] = identity.DeviceId;
                final["device_name"] = identity.Name;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairResult, FileTransferJson.Write(final));

                result.Succeeded = true;
                result.CertificatePin = clientPin;
                result.DeviceId = deviceId;
                result.DeviceName = deviceName;
                result.PeerPort = hello.ListenPort;
                result.PeerPublicKeyB64 = RelayPointOf(hello.RelayPublicKey);
                return result;
            }
        }

        private static void WriteResult(SslStream stream, bool ok, string reason, string message)
        {
            var final = FileTransferJson.NewObject();
            final["ok"] = ok;
            if (!string.IsNullOrEmpty(reason)) final["reason"] = reason;
            if (!string.IsNullOrEmpty(message)) final["message"] = message;
            try
            {
                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairResult, FileTransferJson.Write(final));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ObjectDisposedException)) throw;
            }
        }

        /// <summary>The certificate subject carries the device name it was created with.</summary>
        private static string CertificateName(X509Certificate2 certificate)
        {
            if (certificate == null) return string.Empty;
            try
            {
                return (certificate.GetNameInfo(X509NameType.SimpleName, false) ?? string.Empty).Trim();
            }
            catch (Exception ex)
            {
                if (!(ex is System.Security.Cryptography.CryptographicException || ex is InvalidOperationException)) throw;
                return string.Empty;
            }
        }

        /// <summary>Server side of pairing, called by the endpoint while its pairing window is open.</summary>
        public static FileTransferPairingResult Accept(SslStream stream, FileTransferHello hello,
            FileTransferIdentity identity, string expectedCode, X509Certificate2 peerCertificate)
        {
            var result = new FileTransferPairingResult();
            if (hello == null || !string.Equals(hello.Mode, "pair", StringComparison.Ordinal))
            {
                result.Reason = "not_pairing";
                result.Message = "This device is not pairing.";
                return result;
            }
            if (string.IsNullOrEmpty(expectedCode) || peerCertificate == null)
            {
                result.Reason = "pairing_closed";
                result.Message = "The pairing window on this device has closed.";
                return result;
            }

            var serverPin = identity.CertificatePin;
            var clientPin = FileTransferIdentity.PinOf(peerCertificate);
            if (clientPin.Length != 64)
            {
                result.Reason = "client_certificate_missing";
                result.Message = "The other device did not present a usable certificate.";
                return result;
            }

            using (var local = FileTransferKeyAgreement.Create())
            {
                var localPoint = local.ExportPublicPoint();
                var ack = FileTransferJson.NewObject();
                ack["protocol"] = FileTransferProtocol.ProtocolId;
                ack["mode"] = "pair";
                ack["ok"] = true;
                ack["device_id"] = identity.DeviceId;
                ack["device_name"] = identity.Name;
                ack["eph"] = Convert.ToBase64String(localPoint);
                ack["relay_pub"] = identity.PublicKeyB64;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.HelloAck, FileTransferJson.Write(ack));

                byte[] peerPoint;
                try
                {
                    peerPoint = Convert.FromBase64String(hello.EphemeralKey ?? string.Empty);
                }
                catch (FormatException)
                {
                    result.Reason = "pairing_key_invalid";
                    result.Message = "The other device sent an unusable pairing key.";
                    return result;
                }

                var pairingKey = local.DerivePairingKey(peerPoint);
                var proofFrame = FileTransferFrames.Read(stream);
                if (proofFrame == null || proofFrame.Type != FileTransferFrames.PairProof)
                {
                    result.Reason = "pairing_failed";
                    result.Message = "The other device did not prove the pairing code.";
                    return result;
                }
                var supplied = FileTransferJson.ParseObject(proofFrame.PayloadText);
                var expectedClient = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ClientRole, expectedCode,
                    clientPin, serverPin, pairingKey);
                if (!FileTransferPairing.VerifyProof(expectedClient, FileTransferJson.GetString(supplied, "proof", string.Empty)))
                {
                    result.Reason = "pairing_code_mismatch";
                    result.Message = "The pairing code the other device entered is wrong.";
                    return result;
                }

                var serverProof = FileTransferPairing.DeriveProofFromKey(FileTransferPairing.ServerRole, expectedCode,
                    clientPin, serverPin, pairingKey);
                var proof = FileTransferJson.NewObject();
                proof["proof"] = serverProof;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairProof, FileTransferJson.Write(proof));

                var final = FileTransferJson.NewObject();
                final["ok"] = true;
                final["device_id"] = identity.DeviceId;
                final["device_name"] = identity.Name;
                FileTransferFrames.WriteJson(stream, FileTransferFrames.PairResult, FileTransferJson.Write(final));

                result.Succeeded = true;
                result.CertificatePin = clientPin;
                result.DeviceId = FileTransferIdentity.DeviceIdFor(clientPin);
                result.DeviceName = string.IsNullOrEmpty(hello.DeviceName) ? "Paxclip device" : hello.DeviceName;
                result.PeerPort = hello.ListenPort;
                result.PeerPublicKeyB64 = RelayPointOf(hello.RelayPublicKey);
                return result;
            }
        }
    }
}