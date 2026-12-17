using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Security;
using System.Text;

namespace Clipman
{
    /// <summary>Outcome of announcing a clip's metadata to one device.</summary>
    internal sealed class FileTransferAnnounceResult
    {
        public bool Succeeded { get; set; }
        public bool AlreadyCached { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public string PeerName { get; set; }

        public FileTransferAnnounceResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            PeerName = string.Empty;
        }
    }

    /// <summary>Outcome of pulling one announced clip from the device that offered it.</summary>
    internal sealed class FileTransferPullResult
    {
        public bool Succeeded { get; set; }
        public bool Cancelled { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public long BytesReceived { get; set; }
        public List<string> CachedPaths { get; set; }
        public string PeerName { get; set; }
        public string TaskFolder { get; set; }

        public FileTransferPullResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            CachedPaths = new List<string>();
            PeerName = string.Empty;
            TaskFolder = string.Empty;
        }
    }

    /// <summary>
    /// The metadata-first half of file-transfer/3. The sending device announces names, sizes and
    /// optional digests, the receiving device answers once, and nothing else happens until the user
    /// asks for the bytes (ADR §3.4). A folder or a secret-looking file never gets here: the filter
    /// refused it before the announcement was built.
    /// </summary>
    internal static class FileTransferClipAnnouncer
    {
        public const string ModeClipMeta = "clip_meta";

        public static FileTransferAnnounceResult Announce(FileTransferIdentity identity, FileTransferPairedDevice peer,
            FileTransferClipMeta meta, Action<string, Exception> log)
        {
            return Announce(identity, peer, meta, 0, log);
        }

        /// <summary>
        /// <paramref name="listenPort"/> is this device's listening port, so the receiving side can call
        /// back for a download without waiting for discovery.
        /// </summary>
        public static FileTransferAnnounceResult Announce(FileTransferIdentity identity, FileTransferPairedDevice peer,
            FileTransferClipMeta meta, int listenPort, Action<string, Exception> log)
        {
            var result = new FileTransferAnnounceResult();
            if (identity == null || peer == null || string.IsNullOrEmpty(peer.Address) || peer.Port <= 0)
            {
                result.Reason = "peer_unavailable";
                result.Message = Localization.T("No paired device was reachable to announce this clip.");
                return result;
            }
            result.PeerName = peer.Name;
            System.Net.Sockets.TcpClient client = null;
            SslStream ssl = null;
            try
            {
                client = FileTransferSession.Connect(peer.Address, peer.Port, FileTransferSession.DefaultTimeoutMilliseconds);
                string observedPin;
                ssl = FileTransferSession.OpenTlsCapturing(client, identity, peer.CertificatePin, out observedPin);

                var hello = new FileTransferHello
                {
                    Protocol = FileTransferProtocol.ProtocolIdV3,
                    Mode = ModeClipMeta,
                    DeviceId = identity.DeviceId,
                    DeviceName = identity.Name,
                    TransferId = meta.ClipId,
                    ListenPort = listenPort
                };
                hello.Capabilities.AddRange(FileTransferProtocol.CapabilitiesV3());
                FileTransferFrames.WriteJson(ssl, FileTransferFrames.Hello, hello.ToJson());

                var scratch = new FileTransferSessionResult();
                var ack = FileTransferSession.ReadControl(ssl, FileTransferFrames.HelloAck, scratch);
                if (ack == null)
                {
                    result.Reason = string.IsNullOrEmpty(scratch.Reason) ? "peer_closed" : scratch.Reason;
                    result.Message = "The other device closed the connection before answering.";
                    return result;
                }
                if (!FileTransferJson.GetBool(ack, "ok", false))
                {
                    result.Reason = FileTransferJson.GetString(ack, "reason", "hello_rejected");
                    result.Message = FileTransferJson.GetString(ack, "message", Localization.T("The other device refused the announcement."));
                    return result;
                }

                FileTransferFrames.WriteJson(ssl, FileTransferFrames.FileClipMeta, meta.ToJson());
                var answerScratch = new FileTransferSessionResult();
                var answer = FileTransferSession.ReadControl(ssl, FileTransferFrames.FileClipMetaAck, answerScratch);
                if (answer == null)
                {
                    result.Reason = string.IsNullOrEmpty(answerScratch.Reason) ? "peer_closed" : answerScratch.Reason;
                    result.Message = Localization.T("The other device did not confirm the clip.");
                    return result;
                }
                if (!FileTransferJson.GetBool(answer, "accepted", false))
                {
                    result.Reason = FileTransferJson.GetString(answer, "reason", "meta_rejected");
                    result.Message = FileTransferJson.GetString(answer, "message", Localization.T("The other device refused this clip."));
                    return result;
                }
                result.AlreadyCached = FileTransferJson.GetBool(answer, "already_cached", false);
                result.Succeeded = true;
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is System.Net.Sockets.SocketException || ex is EndOfStreamException ||
                      ex is System.Security.Authentication.AuthenticationException ||
                      ex is System.Security.Cryptography.CryptographicException || ex is InvalidDataException ||
                      ex is UnauthorizedAccessException || ex is ObjectDisposedException || ex is ArgumentException))
                {
                    throw;
                }
                result.Reason = "connection_failed";
                result.Message = Localization.T("The clip could not be announced: ") + ex.Message;
                if (log != null) log("Paxclip could not announce a cross-device clip.", ex);
                return result;
            }
            finally
            {
                if (ssl != null) try { ssl.Dispose(); } catch { }
                if (client != null) try { client.Close(); } catch { }
            }
        }
    }
}