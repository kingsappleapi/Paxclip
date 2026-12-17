using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;

namespace Clipman
{
    /// <summary>
    /// The offer of a direct send (frame 21). It carries only names, a layout, estimates and an
    /// expiry: no entry table, no digests, no file bytes. Validated on the receiving side in the
    /// order ADR §3.3 pins down, because the first failing check owns the reason the sender sees.
    /// </summary>
    internal sealed class FileTransferOffer
    {
        public string TransferId { get; set; }
        /// <summary>Always "copy"; direct send never moves or deletes the source.</summary>
        public string Operation { get; set; }
        public string Payload { get; set; }
        public string Layout { get; set; }
        public string RootName { get; set; }
        public List<string> TopLevel { get; set; }
        /// <summary>Null when the sender could not count the selection; the UI then says "unknown".</summary>
        public long? EntriesEstimate { get; set; }
        /// <summary>Null when the sender could not size the selection (permissions, slow shares).</summary>
        public long? BytesEstimate { get; set; }
        public int ChunkSize { get; set; }
        public long CreatedUnixMs { get; set; }
        public long ExpiresUnixMs { get; set; }

        public FileTransferOffer()
        {
            TransferId = string.Empty;
            Operation = FileTransferProtocol.OperationCopy;
            Payload = FileTransferProtocol.PayloadFiles;
            Layout = FileTransferProtocol.LayoutFlat;
            RootName = string.Empty;
            TopLevel = new List<string>();
            ChunkSize = FileTransferProtocol.DefaultChunkSize;
        }

        public bool IsSingleRoot
        {
            get { return string.Equals(Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal); }
        }

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["transfer_id"] = TransferId;
            map["operation"] = Operation;
            map["payload"] = string.IsNullOrEmpty(Payload) ? FileTransferProtocol.PayloadFiles : Payload;
            map["layout"] = Layout;
            map["root_name"] = RootName;
            var top = new List<object>(TopLevel == null ? 0 : TopLevel.Count);
            if (TopLevel != null)
            {
                for (var index = 0; index < TopLevel.Count; index++) top.Add(TopLevel[index]);
            }
            map["top_level"] = top;
            map["entries_estimate"] = EntriesEstimate.HasValue ? (object)EntriesEstimate.Value : null;
            map["bytes_estimate"] = BytesEstimate.HasValue ? (object)BytesEstimate.Value : null;
            map["chunk_size"] = ChunkSize;
            map["created_unix_ms"] = CreatedUnixMs;
            map["expires_unix_ms"] = ExpiresUnixMs;
            return FileTransferJson.Write(map);
        }

        /// <summary>Parses an offer. Returns null with a stable reason when the JSON is unusable.</summary>
        public static FileTransferOffer FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var offer = new FileTransferOffer();
                offer.TransferId = FileTransferJson.GetString(source, "transfer_id", string.Empty);
                offer.Operation = FileTransferJson.GetString(source, "operation", FileTransferProtocol.OperationCopy);
                offer.Payload = FileTransferJson.GetString(source, "payload", FileTransferProtocol.PayloadFiles);
                offer.Layout = FileTransferJson.GetString(source, "layout", FileTransferProtocol.LayoutFlat);
                offer.RootName = FileTransferJson.GetString(source, "root_name", string.Empty);
                var top = FileTransferJson.GetArray(source, "top_level");
                for (var index = 0; index < top.Count; index++)
                {
                    var name = top[index] as string;
                    if (name != null) offer.TopLevel.Add(name);
                }
                offer.EntriesEstimate = ReadOptionalLong(source, "entries_estimate");
                offer.BytesEstimate = ReadOptionalLong(source, "bytes_estimate");
                offer.ChunkSize = FileTransferJson.GetInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize);
                offer.CreatedUnixMs = FileTransferJson.GetLong(source, "created_unix_ms", 0);
                offer.ExpiresUnixMs = FileTransferJson.GetLong(source, "expires_unix_ms", 0);
                if (string.IsNullOrEmpty(offer.TransferId))
                {
                    error = "offer_invalid";
                    return null;
                }
                return offer;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }

        private static long? ReadOptionalLong(IDictionary<string, object> source, string name)
        {
            object value;
            if (source == null || !source.TryGetValue(name, out value) || value == null) return null;
            if (value is long) return (long)value;
            if (value is double) return (long)(double)value;
            throw new InvalidDataException("The \"" + name + "\" field must be a number or null.");
        }

        /// <summary>
        /// Validation order is the contract (ADR §3.3): payload, layout, root name, chunk size,
        /// entry estimate, expiry, free space. <paramref name="availableBytes"/> may be null when the
        /// destination is not known yet or the volume refused to answer.
        /// </summary>
        public bool TryValidate(FileTransferLimits limits, long nowUnixMs, long? availableBytes,
            out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            limits = limits ?? FileTransferLimits.V2();

            var payload = string.IsNullOrEmpty(Payload) ? FileTransferProtocol.PayloadFiles : Payload;
            if (!string.Equals(payload, FileTransferProtocol.PayloadFiles, StringComparison.Ordinal))
            {
                reason = "payload_not_supported";
                message = Localization.T("Direct send only carries files. Copy text and it goes through the ordinary clipboard sync.");
                return false;
            }

            if (!string.Equals(Layout, FileTransferProtocol.LayoutFlat, StringComparison.Ordinal) &&
                !string.Equals(Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal))
            {
                reason = "layout_not_supported";
                message = Localization.T("The sending device used a folder layout this version does not understand.");
                return false;
            }

            if (!TryValidateRootName(RootName, limits, out reason))
            {
                message = Localization.T("The sending device offered a top-level name Paxclip will not create.");
                return false;
            }
            if (TopLevel == null || TopLevel.Count == 0)
            {
                reason = "empty_selection";
                message = Localization.T("The sending device did not name anything to send.");
                return false;
            }
            for (var index = 0; index < TopLevel.Count; index++)
            {
                if (!TryValidateRootName(TopLevel[index], limits, out reason))
                {
                    message = Localization.T("The sending device offered a top-level name Paxclip will not create.");
                    return false;
                }
            }

            if (ChunkSize < FileTransferProtocol.MinimumChunkSize ||
                ChunkSize > FileTransferProtocol.MaximumChunkSize)
            {
                reason = "chunk_size_out_of_range";
                message = Localization.T("The sending device proposed an unsupported chunk size.");
                return false;
            }

            if (EntriesEstimate.HasValue && EntriesEstimate.Value > FileTransferProtocol.MaximumEntriesV2)
            {
                reason = "too_many_entries";
                message = Localization.T("This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder.");
                return false;
            }

            if (ExpiresUnixMs > 0 && nowUnixMs > ExpiresUnixMs)
            {
                // Direct send says offer_expired; v1 says expired and keeps saying it (ADR §4).
                reason = "offer_expired";
                message = Localization.T("This offer expired before it was answered.");
                return false;
            }

            if (availableBytes.HasValue && BytesEstimate.HasValue && BytesEstimate.Value > 0)
            {
                var needed = BytesEstimate.Value + FileTransferProtocol.DiskHeadroomBytes;
                if (availableBytes.Value < needed)
                {
                    reason = "no_disk_space";
                    message = Localization.T("The destination does not have enough free space for this selection.");
                    return false;
                }
            }
            return true;
        }

        /// <summary>
        /// A top-level name is not a path, so it is checked as one segment. Traversal is reported
        /// before the separator rule: "../etc" is a traversal attempt, not a naming mistake.
        /// </summary>
        public static bool TryValidateRootName(string name, FileTransferLimits limits, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrEmpty(name))
            {
                reason = FileTransferPathPolicy.ReasonBlank;
                return false;
            }
            if (name.IndexOf('/') >= 0 || name.IndexOf('\\') >= 0)
            {
                var segments = name.Split('/', '\\');
                for (var index = 0; index < segments.Length; index++)
                {
                    if (segments[index] == "..") 
                    {
                        reason = FileTransferPathPolicy.ReasonTraversal;
                        return false;
                    }
                }
            }
            return FileTransferPathPolicy.TryValidateRootName(name, limits, out reason);
        }

        public string DescribeSize()
        {
            if (!BytesEstimate.HasValue) return "unknown";
            return FileTransferManifest.FormatBytes(BytesEstimate.Value);
        }

        public string DescribeCount()
        {
            if (!EntriesEstimate.HasValue) return "unknown";
            return EntriesEstimate.Value.ToString(CultureInfo.InvariantCulture);
        }
    }
}
