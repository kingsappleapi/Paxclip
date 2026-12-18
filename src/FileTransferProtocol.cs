using System;
using System.Globalization;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Wire contract for the LAN file clipboard. Every platform implements these rules; the JSON
    /// names used by the other file-transfer files are the only spellings allowed on the wire.
    /// </summary>
    internal static class FileTransferProtocol
    {
        public const string ProtocolId = "file-transfer/1";
        /// <summary>
        /// Direct send. v1 keeps its own identifier and its own behaviour; only the frames in
        /// <see cref="FileTransferFrames"/> 21-25 belong to this protocol (ADR-013).
        /// </summary>
        public const string ProtocolIdV2 = "file-transfer/2";
        /// <summary>
        /// Cross-device file clipboard. v3 only carries the metadata-first announcement and the
        /// on-demand pull session; the plain push path keeps its v1 wire shape until every client
        /// speaks v3 (docs/file-transfer/12-file-transfer-3-contract-freeze.md).
        /// </summary>
        public const string ProtocolIdV3 = "file-transfer/3";
        public const string CapabilityMetadataFirst = "metadata-first";
        public const string CapabilityOnDemandPull = "on-demand-pull";
        public const string CapabilityMultiFileClip = "multi-file-clip";
        public const string CapabilityRollingDigest = "rolling-digest";
        /// <summary>Most chunks one CHUNK_REQUEST may ask for, so a reply stays inside a sane buffer.</summary>
        public const int PullRequestMaximumChunks = 64;
        public const int DefaultChunkSize = 4 * 1024 * 1024;
        public const int MinimumChunkSize = 64 * 1024;
        public const int MaximumChunkSize = 4 * 1024 * 1024;
        public const int MaximumControlBytes = 1024 * 1024;
        public const int MaximumFrameBytes = MaximumChunkSize + 64 * 1024;
        public const string OperationCopy = "copy";
        public const string OperationCut = "cut";
        public const string LayoutSingleRoot = "single_root";
        public const string LayoutFlat = "flat";
        public const string EntryFile = "file";
        public const string EntryDirectory = "directory";
        /// <summary>Marks a one-file manifest whose content is clipboard text, not a file to keep.</summary>
        public const string PayloadText = "text";
        public const string PayloadFiles = "files";

        // ---- file-transfer/2 (direct send) -------------------------------------------------
        // ADR-013 pinned the frame numbers, the window size and the pending-part suffix; do not
        // "improve" any of these three without changing the contract branch and the vectors.

        public const string ModeTransfer = "transfer";
        public const string ModeOffer = "offer";
        public const string CapabilityOffer = "offer";
        public const string CapabilityDirectSave = "direct-save";
        public const string CapabilityStreamManifest = "stream-manifest";
        /// <summary>Memory index ceiling for the entry table (ADR-003, ADR §3.8).</summary>
        public const int MaximumEntriesV2 = 200000;
        /// <summary>A manifest window never exceeds 512 entries (ADR-003).</summary>
        public const int ManifestWindowMaximumEntries = 512;
        /// <summary>
        /// A manifest window also never exceeds the 1 MiB control-frame ceiling; ADR-013 refused a
        /// larger exception so the v1 read path keeps its constant.
        /// </summary>
        public const int ManifestWindowMaximumBytes = MaximumControlBytes;
        /// <summary>Offers older than this are refused as offer_expired (ADR-009).</summary>
        public const int OfferTtlMilliseconds = 60000;
        /// <summary>The sender gives the receiver this long to answer an offer (ADR-009).</summary>
        public const int OfferWaitMilliseconds = 120000;
        /// <summary>How long the receiver keeps the decision dialog alive between PINGs (ADR-009).</summary>
        public const int OfferKeepAliveMilliseconds = 15000;
        public const int OfferPendingLimit = 2;
        public const int OfferRateLimitCount = 3;
        public const int OfferRateLimitWindowMilliseconds = 60000;
        /// <summary>Free space kept in reserve on the destination volume (ADR-005).</summary>
        public const long DiskHeadroomBytes = 256L * 1024L * 1024L;
        /// <summary>How often the free-space check repeats during a direct transfer (ADR-005).</summary>
        public const long DiskRecheckBytes = 64L * 1024L * 1024L;
        /// <summary>
        /// Pending-part suffix. ADR-013 keeps the v1 spelling so half-received files stay resumable.
        /// </summary>
        public const string PartSuffix = ".clipvault-part";

        public static string[] Capabilities()
        {
            return new[] { CapabilityOffer, CapabilityDirectSave, CapabilityStreamManifest };
        }

        /// <summary>Capabilities a v3 greeting announces, in the frozen order.</summary>
        public static string[] CapabilitiesV3()
        {
            return new[]
            {
                CapabilityMetadataFirst, CapabilityOnDemandPull, CapabilityMultiFileClip,
                CapabilityRollingDigest
            };
        }

        public const string ServiceType = "_clipman-file._tcp";
        public const string ServiceDomain = "local";
        /// <summary>Standard mDNS multicast group and port. Responders only answer on 5353, so the
        /// discovery socket must listen there even though it may fall back to an ephemeral port.</summary>
        public const int MdnsPort = 5353;
        /// <summary>
        /// Fallback discovery port. Windows' own resolver and other mDNS apps (browsers, chat clients)
        /// hold 5353 on many machines, and a device that cannot bind the port receives no
        /// announcements at all. Paxclip binds this one instead, and always sends to both.
        /// </summary>
        public const int DiscoveryFallbackPort = 5399;
        public const string MdnsGroupAddress = "224.0.0.251";
        public const int DefaultPort = 0;

        public static long NowUnixMs()
        {
            return TimeUtil.NowUnixMs();
        }

        public static string Hex(byte[] value)
        {
            if (value == null) return string.Empty;
            var builder = new StringBuilder(value.Length * 2);
            for (var index = 0; index < value.Length; index++)
            {
                builder.Append(value[index].ToString("x2", CultureInfo.InvariantCulture));
            }
            return builder.ToString();
        }

        public static bool IsSha256Hex(string value)
        {
            if (value == null || value.Length != 64) return false;
            for (var index = 0; index < value.Length; index++)
            {
                var character = value[index];
                if (!((character >= '0' && character <= '9') || (character >= 'a' && character <= 'f')))
                {
                    return false;
                }
            }
            return true;
        }
    }

    /// <summary>Limits are configurable; these are the defaults the protocol document lists.</summary>
    internal sealed class FileTransferLimits
    {
        public int MaximumFiles = 10000;
        public int MaximumEntries = 20000;
        public long MaximumFileBytes = 20L * 1024L * 1024L * 1024L;
        public long MaximumTransferBytes = 50L * 1024L * 1024L * 1024L;
        public int MaximumPathDepth = 64;
        public int MaximumPathLength = 4096;
        public int MaximumSegmentBytes = 255;
        public int ChunkSize = FileTransferProtocol.DefaultChunkSize;

        public FileTransferLimits Clone()
        {
            var copy = new FileTransferLimits();
            copy.MaximumFiles = MaximumFiles;
            copy.MaximumEntries = MaximumEntries;
            copy.MaximumFileBytes = MaximumFileBytes;
            copy.MaximumTransferBytes = MaximumTransferBytes;
            copy.MaximumPathDepth = MaximumPathDepth;
            copy.MaximumPathLength = MaximumPathLength;
            copy.MaximumSegmentBytes = MaximumSegmentBytes;
            copy.ChunkSize = ChunkSize;
            return copy;
        }

        public static FileTransferLimits Default()
        {
            return new FileTransferLimits();
        }

        /// <summary>
        /// Limits for the direct-send path. Byte and file-count ceilings are deliberately absent: a
        /// direct transfer is bounded by the destination volume, not by a Paxclip constant (ADR-005).
        /// The entry ceiling is the in-memory index limit (ADR-003).
        /// </summary>
        public static FileTransferLimits V2()
        {
            var limits = new FileTransferLimits();
            limits.MaximumEntries = FileTransferProtocol.MaximumEntriesV2;
            limits.MaximumFiles = FileTransferProtocol.MaximumEntriesV2;
            limits.MaximumFileBytes = long.MaxValue;
            limits.MaximumTransferBytes = long.MaxValue;
            return limits;
        }
    }
}