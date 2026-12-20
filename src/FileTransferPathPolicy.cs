using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Single place where "is this name safe to create on every platform?" is decided. The same
    /// rules are enforced on the sender and again on the receiver, so a modified manifest cannot
    /// escape the destination folder.
    /// </summary>
    internal static class FileTransferPathPolicy
    {
        internal const string ReasonBlank = "blank_name";
        internal const string ReasonSeparator = "wrong_separator";
        internal const string ReasonAbsolute = "absolute_path";
        internal const string ReasonTraversal = "path_traversal";
        internal const string ReasonEmptySegment = "empty_segment";
        internal const string ReasonTooDeep = "too_deep";
        internal const string ReasonTooLong = "too_long";
        internal const string ReasonSegmentTooLong = "segment_too_long";
        internal const string ReasonReserved = "reserved_name";
        internal const string ReasonDots = "dot_name";
        internal const string ReasonTrailingDot = "trailing_dot_or_space";
        internal const string ReasonIllegalCharacter = "illegal_character";
        internal const string ReasonStream = "alternate_data_stream";

        private static readonly HashSet<string> ReservedNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "CON", "PRN", "AUX", "NUL",
            "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
            "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
            "CONIN$", "CONOUT$"
        };

        /// <summary>
        /// Validates one forward-slash relative path. Returns false with a stable machine reason.
        /// </summary>
        public static bool TryValidateRelativePath(string path, FileTransferLimits limits, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrEmpty(path))
            {
                reason = ReasonBlank;
                return false;
            }
            limits = limits ?? FileTransferLimits.Default();
            if (path.Length > limits.MaximumPathLength)
            {
                reason = ReasonTooLong;
                return false;
            }
            if (path.IndexOf('\\') >= 0)
            {
                reason = ReasonSeparator;
                return false;
            }
            if (path[0] == '/')
            {
                reason = ReasonAbsolute;
                return false;
            }
            if (path.IndexOf(':') >= 0)
            {
                reason = ReasonStream;
                return false;
            }

            var segments = path.Split('/');
            if (segments.Length > limits.MaximumPathDepth)
            {
                reason = ReasonTooDeep;
                return false;
            }
            for (var index = 0; index < segments.Length; index++)
            {
                if (!IsSegmentValid(segments[index], limits, out reason)) return false;
            }
            return true;
        }

        public static bool TryValidateRootName(string name, FileTransferLimits limits, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrEmpty(name))
            {
                reason = ReasonBlank;
                return false;
            }
            if (name.IndexOf('/') >= 0 || name.IndexOf('\\') >= 0)
            {
                reason = ReasonSeparator;
                return false;
            }
            return IsSegmentValid(name, limits ?? FileTransferLimits.Default(), out reason);
        }

        private static bool IsSegmentValid(string segment, FileTransferLimits limits, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrEmpty(segment))
            {
                reason = ReasonEmptySegment;
                return false;
            }
            if (segment == "." || segment == "..")
            {
                reason = ReasonTraversal;
                return false;
            }
            if (Encoding.UTF8.GetByteCount(segment) > limits.MaximumSegmentBytes)
            {
                reason = ReasonSegmentTooLong;
                return false;
            }
            var last = segment[segment.Length - 1];
            if (last == '.' || last == ' ')
            {
                reason = ReasonTrailingDot;
                return false;
            }
            for (var index = 0; index < segment.Length; index++)
            {
                var character = segment[index];
                if (character < ' ' || character == '\u007f')
                {
                    reason = ReasonIllegalCharacter;
                    return false;
                }
                if (character == '<' || character == '>' || character == '"' ||
                    character == '|' || character == '?' || character == '*' ||
                    character == '\\' || character == '/')
                {
                    reason = ReasonIllegalCharacter;
                    return false;
                }
            }

            var stem = segment;
            var dot = stem.IndexOf('.');
            if (dot >= 0) stem = stem.Substring(0, dot);
            stem = stem.TrimEnd(' ');
            if (ReservedNames.Contains(stem))
            {
                reason = ReasonReserved;
                return false;
            }
            if (segment.Trim('.').Length == 0)
            {
                reason = ReasonDots;
                return false;
            }
            return true;
        }

        /// <summary>
        /// Joins a validated relative path to a destination root and proves the result stays inside
        /// it. This is the second line of defence behind manifest validation.
        /// </summary>
        public static bool TryCombine(string root, string relativePath, out string fullPath, out string reason)
        {
            fullPath = null;
            reason = string.Empty;
            if (string.IsNullOrEmpty(root))
            {
                reason = "missing_root";
                return false;
            }
            if (!TryValidateRelativePath(relativePath, null, out reason)) return false;
            try
            {
                var rootFull = Path.GetFullPath(root);
                var separator = Path.DirectorySeparatorChar;
                if (!rootFull.EndsWith(separator.ToString(), StringComparison.Ordinal))
                {
                    rootFull += separator;
                }
                var candidate = Path.GetFullPath(Path.Combine(rootFull, relativePath.Replace('/', separator)));
                if (!candidate.StartsWith(rootFull, StringComparison.OrdinalIgnoreCase))
                {
                    reason = ReasonTraversal;
                    return false;
                }
                fullPath = candidate;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is ArgumentException || ex is IOException || ex is NotSupportedException ||
                      ex is PathTooLongException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                reason = "invalid_path";
                return false;
            }
        }

        /// <summary>
        /// Refuses to walk through a link or reparse point below the destination root, so a
        /// pre-existing symlink cannot redirect a write outside the cache folder.
        /// </summary>
        public static bool TryGuardExistingPath(string destinationRoot, string fullPath, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrEmpty(destinationRoot) || string.IsNullOrEmpty(fullPath))
            {
                reason = "invalid_path";
                return false;
            }
            try
            {
                var rootClean = destinationRoot.StartsWith(@"\\?\", StringComparison.Ordinal)
                    ? destinationRoot.Substring(4)
                    : destinationRoot;
                var fullClean = fullPath.StartsWith(@"\\?\", StringComparison.Ordinal)
                    ? fullPath.Substring(4)
                    : fullPath;
                var rootTrimmed = Path.GetFullPath(rootClean).TrimEnd(Path.DirectorySeparatorChar);
                var rootCheck = ToLongPath(rootTrimmed);
                if (Directory.Exists(rootCheck) &&
                    (File.GetAttributes(rootCheck) & FileAttributes.ReparsePoint) != 0)
                {
                    reason = "reparse_point_in_path";
                    return false;
                }
                var rootFull = rootTrimmed + Path.DirectorySeparatorChar;
                var targetFull = Path.GetFullPath(fullClean);
                var directory = Path.GetDirectoryName(targetFull);
                while (!string.IsNullOrEmpty(directory) &&
                       directory.Length >= rootFull.Length &&
                       directory.StartsWith(rootFull, StringComparison.OrdinalIgnoreCase))
                {
                    var dirCheck = ToLongPath(directory);
                    if (Directory.Exists(dirCheck) &&
                        (File.GetAttributes(dirCheck) & FileAttributes.ReparsePoint) != 0)
                    {
                        reason = "reparse_point_in_path";
                        return false;
                    }
                    if (string.Equals(directory.TrimEnd(Path.DirectorySeparatorChar), rootTrimmed, StringComparison.OrdinalIgnoreCase))
                    {
                        break;
                    }
                    directory = Path.GetDirectoryName(directory);
                }
                var targetCheck = ToLongPath(targetFull);
                if (File.Exists(targetCheck) &&
                    (File.GetAttributes(targetCheck) & FileAttributes.ReparsePoint) != 0)
                {
                    reason = "reparse_point_target";
                    return false;
                }
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException))
                {
                    throw;
                }
                reason = "path_inspection_failed";
                return false;
            }
        }

        private static string ToLongPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return path;
            if (path.Length >= 240 && !path.StartsWith(@"\\?\", StringComparison.Ordinal))
            {
                return @"\\?\" + path;
            }
            return path;
        }
    }
}