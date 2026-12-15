using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text;

namespace Clipman
{
    /// <summary>Result of one relay call. HTTP failure and protocol refusal are kept apart.</summary>
    internal sealed class FileTransferRelayResult
    {
        public bool Succeeded { get; set; }
        public int StatusCode { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public string Body { get; set; }
        /// <summary>Raw response bytes; only chunk downloads carry a payload.</summary>
        public byte[] Payload { get; set; }

        public FileTransferRelayResult()
        {
            Reason = string.Empty;
            Message = string.Empty;
            Body = string.Empty;
        }
    }

    /// <summary>One event the server handed back (an envelope, a pull request or an acknowledgement).</summary>
    internal sealed class FileTransferRelayEvent
    {
        public int Cursor { get; set; }
        public string Kind { get; set; }
        public string TransferId { get; set; }
        public string SenderDeviceId { get; set; }
        public string DeviceId { get; set; }
        public string Status { get; set; }
        public string Reason { get; set; }
        public string EnvelopeB64 { get; set; }

        public FileTransferRelayEvent()
        {
            Kind = string.Empty;
            TransferId = string.Empty;
            SenderDeviceId = string.Empty;
            DeviceId = string.Empty;
            Status = string.Empty;
            Reason = string.Empty;
            EnvelopeB64 = string.Empty;
        }
    }

    /// <summary>
    /// The optional relay transport (file-transfer/3 over Paxclip Server). It only speaks HTTP/1.1
    /// and only ever sends blobs the server cannot read, so a plain HTTPS endpoint with the existing
    /// bearer token is enough — no WebSocket, no extra library (ADR-0007).
    /// </summary>
    internal sealed class FileTransferRelayClient : IDisposable
    {
        public const int MaximumChunkBytes = 4 * 1024 * 1024;
        public const int EventsWaitMaximumSeconds = 25;

        private readonly string baseUrl;
        private readonly string token;
        private readonly string deviceId;
        private readonly X509Certificate2 privateAuthority;

        private FileTransferRelayClient(string baseUrl, string token, string deviceId, X509Certificate2 privateAuthority)
        {
            this.baseUrl = baseUrl;
            this.token = token;
            this.deviceId = deviceId;
            this.privateAuthority = privateAuthority;
        }

        /// <summary>
        /// Builds a client from the same server settings the history sync uses. Returns null when the
        /// relay is not configured, so callers never need to guess.
        /// </summary>
        public static FileTransferRelayClient Create(AppSettings settings, string deviceId)
        {
            if (settings == null) return null;
            if (!settings.FileTransferRelayEnabled) return null;
            var url = (settings.ServerUrl ?? string.Empty).Trim();
            var authToken = (settings.ServerToken ?? string.Empty).Trim();
            if (url.Length == 0 || authToken.Length == 0) return null;
            if (!url.EndsWith("/", StringComparison.Ordinal)) url += "/";
            X509Certificate2 authority = null;
            try
            {
                authority = ServerTransportPinning.ParsePrivateAuthority(settings.ServerCaCertPem, settings.ServerCaHost, url);
            }
            catch (InvalidDataException)
            {
                return null;
            }
            return new FileTransferRelayClient(url, authToken, deviceId ?? string.Empty, authority);
        }

        public void Dispose()
        {
            if (privateAuthority != null) privateAuthority.Dispose();
        }

        /// <summary>Posts the sealed envelope. The server checks ids, quota and TTL, nothing else.</summary>
        public FileTransferRelayResult Publish(string envelopeJson)
        {
            return Send("POST", "api/v2/relay/envelopes", Encoding.UTF8.GetBytes(envelopeJson ?? string.Empty), 30);
        }

        public FileTransferRelayResult GetEvents(int since, int waitSeconds)
        {
            var wait = Math.Max(0, Math.Min(waitSeconds, EventsWaitMaximumSeconds));
            var path = "api/v2/relay/events?device_id=" + Uri.EscapeDataString(deviceId) +
                "&since=" + since.ToString(System.Globalization.CultureInfo.InvariantCulture) +
                "&wait=" + wait.ToString(System.Globalization.CultureInfo.InvariantCulture);
            return Send("GET", path, null, wait + 20);
        }

        public FileTransferRelayResult UploadChunk(string transferId, int entryIndex, int chunkIndex, byte[] data)
        {
            if (data != null && data.Length > MaximumChunkBytes)
            {
                return Failure("chunk_too_large", "A relay chunk cannot exceed " + MaximumChunkBytes + " bytes.");
            }
            var path = ChunkPath(transferId, entryIndex, chunkIndex);
            return Send("PUT", path, data ?? new byte[0], 60);
        }

        public FileTransferRelayResult DownloadChunk(string transferId, int entryIndex, int chunkIndex, out byte[] data)
        {
            data = null;
            var path = ChunkPath(transferId, entryIndex, chunkIndex) +
                "?device_id=" + Uri.EscapeDataString(deviceId);
            var result = Send("GET", path, null, 120);
            if (!result.Succeeded) return result;
            if (result.Payload == null || result.Payload.Length == 0)
            {
                return Failure("chunk_invalid", "The relay returned an empty chunk.");
            }
            data = result.Payload;
            result.Payload = null;
            return result;
        }

        public FileTransferRelayResult RequestPull(string transferId)
        {
            var body = FileTransferJson.NewObject();
            body["device_id"] = deviceId;
            return Send("POST", "api/v2/relay/transfers/" + transferId + "/pull",
                Encoding.UTF8.GetBytes(FileTransferJson.Write(body)), 30);
        }

        public FileTransferRelayResult Acknowledge(string transferId, string status)
        {
            var body = FileTransferJson.NewObject();
            body["device_id"] = deviceId;
            body["status"] = status;
            return Send("POST", "api/v2/relay/transfers/" + transferId + "/ack",
                Encoding.UTF8.GetBytes(FileTransferJson.Write(body)), 30);
        }

        public FileTransferRelayResult Cancel(string transferId)
        {
            return Send("DELETE", "api/v2/relay/transfers/" + transferId, null, 30);
        }

        public FileTransferRelayResult GetTransfer(string transferId)
        {
            return Send("GET", "api/v2/relay/transfers/" + transferId +
                "?device_id=" + Uri.EscapeDataString(deviceId), null, 30);
        }

        public FileTransferRelayResult CreatePairingToken(string payloadJson)
        {
            return Send("POST", "api/v2/relay/pairing", Encoding.UTF8.GetBytes(payloadJson ?? string.Empty), 30);
        }

        public FileTransferRelayResult ReadPairingToken(string pairToken)
        {
            return Send("GET", "api/v2/relay/pairing/" + Uri.EscapeDataString(pairToken), null, 30);
        }

        public FileTransferRelayResult ClaimPairingToken(string pairToken, string claimJson)
        {
            return Send("POST", "api/v2/relay/pairing/" + Uri.EscapeDataString(pairToken),
                Encoding.UTF8.GetBytes(claimJson ?? string.Empty), 30);
        }

        /// <summary>Lists the events in a poll body and returns the cursor to resume from.</summary>
        public static List<FileTransferRelayEvent> ParseEvents(string body, out int cursor)
        {
            cursor = 0;
            var events = new List<FileTransferRelayEvent>();
            if (string.IsNullOrEmpty(body)) return events;
            IDictionary<string, object> root;
            try
            {
                root = FileTransferJson.ParseObject(body);
            }
            catch (InvalidDataException)
            {
                return events;
            }
            cursor = FileTransferJson.GetInt(root, "Cursor", 0);
            var items = FileTransferJson.GetArray(root, "Events");
            for (var index = 0; index < items.Count; index++)
            {
                var item = items[index] as IDictionary<string, object>;
                if (item == null) continue;
                events.Add(new FileTransferRelayEvent
                {
                    Cursor = FileTransferJson.GetInt(item, "Cursor", 0),
                    Kind = FileTransferJson.GetString(item, "Kind", string.Empty),
                    TransferId = FileTransferJson.GetString(item, "TransferId", string.Empty),
                    SenderDeviceId = FileTransferJson.GetString(item, "SenderDeviceId", string.Empty),
                    DeviceId = FileTransferJson.GetString(item, "DeviceId", string.Empty),
                    Status = FileTransferJson.GetString(item, "Status", string.Empty),
                    Reason = FileTransferJson.GetString(item, "Reason", string.Empty),
                    EnvelopeB64 = FileTransferJson.GetString(item, "EnvelopeB64", string.Empty)
                });
            }
            return events;
        }

        private static string ChunkPath(string transferId, int entryIndex, int chunkIndex)
        {
            return "api/v2/relay/transfers/" + transferId + "/chunks/" +
                entryIndex.ToString(System.Globalization.CultureInfo.InvariantCulture) + "/" +
                chunkIndex.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        private static FileTransferRelayResult Failure(string reason, string message)
        {
            return new FileTransferRelayResult { Reason = reason, Message = message };
        }

        private FileTransferRelayResult Send(string method, string relativePath, byte[] body, int timeoutSeconds)
        {
            var result = new FileTransferRelayResult();
            try
            {
                NetworkSecurity.EnableModernTls();
                var request = (HttpWebRequest)WebRequest.Create(new Uri(new Uri(baseUrl), relativePath));
                request.Method = method;
                request.Timeout = timeoutSeconds * 1000;
                request.ReadWriteTimeout = timeoutSeconds * 1000;
                request.AllowAutoRedirect = false;
                request.KeepAlive = false;
                // Without this, a PUT waits for "100 Continue" from intermediaries that never send it.
                request.ServicePoint.Expect100Continue = false;
                request.Headers["Authorization"] = "Bearer " + token;
                request.UserAgent = "Paxclip-relay/1";
                request.Headers["X-Paxclip-Device"] = deviceId;
                if (privateAuthority != null)
                {
                    request.ServerCertificateValidationCallback =
                        delegate(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors)
                        {
                            return ServerTransportPinning.Validate(privateAuthority, certificate, chain, errors);
                        };
                }
                if (body != null)
                {
                    request.ContentType = "application/json; charset=utf-8";
                    request.ContentLength = body.Length;
                    using (var output = request.GetRequestStream())
                    {
                        output.Write(body, 0, body.Length);
                    }
                }
                using (var response = (HttpWebResponse)request.GetResponse())
                {
                    result.StatusCode = (int)response.StatusCode;
                    result.Succeeded = response.StatusCode == HttpStatusCode.OK;
                    ReadPayload(response, result);
                }
                return result;
            }
            catch (WebException ex)
            {
                var response = ex.Response as HttpWebResponse;
                if (response != null)
                {
                    result.StatusCode = (int)response.StatusCode;
                    ReadPayload(response, result);
                    response.Dispose();
                }
                result.Succeeded = false;
                if (result.StatusCode == 0)
                {
                    result.Reason = "relay_unreachable";
                    result.Message = "Paxclip Server could not be reached: " + ex.Status;
                    return result;
                }
                MapFailure(result);
                return result;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is InvalidOperationException || ex is NotSupportedException)) throw;
                result.Reason = "relay_unreachable";
                result.Message = "Paxclip Server could not be reached: " + ex.Message;
                return result;
            }
        }

        /// <summary>
        /// Reads the body once. JSON and error text become <see cref="FileTransferRelayResult.Body"/>;
        /// a chunk download keeps its raw bytes, which must never pass through UTF-8 decoding.
        /// </summary>
        private static void ReadPayload(HttpWebResponse response, FileTransferRelayResult result)
        {
            try
            {
                using (var stream = response.GetResponseStream())
                {
                    if (stream == null) return;
                    using (var memory = new MemoryStream())
                    {
                        var buffer = new byte[64 * 1024];
                        int count;
                        while ((count = stream.Read(buffer, 0, buffer.Length)) > 0)
                        {
                            memory.Write(buffer, 0, count);
                            if (memory.Length > 8L * 1024L * 1024L)
                            {
                                throw new InvalidDataException("The relay response is unexpectedly large.");
                            }
                        }
                        var bytes = memory.ToArray();
                        var contentType = response.ContentType ?? string.Empty;
                        if (contentType.IndexOf("json", StringComparison.OrdinalIgnoreCase) >= 0 ||
                            contentType.IndexOf("text", StringComparison.OrdinalIgnoreCase) >= 0)
                        {
                            result.Body = Encoding.UTF8.GetString(bytes);
                        }
                        else
                        {
                            result.Payload = bytes;
                        }
                    }
                }
            }
            catch (IOException)
            {
                result.Body = string.Empty;
            }
        }

        private static void MapFailure(FileTransferRelayResult result)
        {
            switch (result.StatusCode)
            {
                case 401:
                    result.Reason = "relay_unauthorized";
                    result.Message = "The Paxclip Server token is not accepted.";
                    return;
                case 403:
                    result.Reason = "relay_forbidden";
                    result.Message = "This device is not allowed to use that relay transfer.";
                    return;
                case 404:
                    result.Reason = "relay_not_found";
                    result.Message = "The relay does not have that transfer or chunk.";
                    return;
                case 409:
                    result.Reason = "relay_conflict";
                    result.Message = "The relay already holds a different transfer with that id.";
                    return;
                case 411:
                case 413:
                    result.Reason = "relay_too_large";
                    result.Message = "The relay refused the upload size.";
                    return;
                case 507:
                    result.Reason = "relay_quota_full";
                    result.Message = "The Paxclip Server relay quota is full. Raise it or wait for the retention sweep.";
                    return;
                default:
                    result.Reason = "relay_failed";
                    result.Message = "Paxclip Server returned HTTP " + result.StatusCode.ToString(
                        System.Globalization.CultureInfo.InvariantCulture) + " for the relay.";
                    return;
            }
        }
    }}
