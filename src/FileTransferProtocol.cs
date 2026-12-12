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
        public const int DefaultChunkSize = 4 * 1024 * 1024;
        public const int MinimumChunkSize = 64 * 1024;
        public const int MaximumChunkSize = 4 * 1024 * 1024;
        public const int MaximumControlBytes = 1024 * 1024;
        public const int MaximumFrameBytes = MaximumChunkSize + 64 * 1024;
        public const string OperationCopy = "copy";
        public const string LayoutSingleRoot = "single_root";
        public const string LayoutFlat = "flat";
        public const string EntryFile = "file";
        public const string EntryDirectory = "directory";
        /// <summary>Marks a one-file manifest whose content is clipboard text, not a file to keep.</summary>
        public const string PayloadText = "text";
        public const string PayloadFiles = "files";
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
    }
}