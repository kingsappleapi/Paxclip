using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    internal sealed partial class FileTransferManifest
    {
        /// <summary>
        /// Validates the manifest against its own counters and the configured limits. Messages are
        /// user-facing; reasons are stable for logging and tests.
        /// </summary>
        public bool TryValidate(FileTransferLimits limits, bool allowExpired, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            limits = limits ?? FileTransferLimits.Default();

            if (!string.Equals(Operation, FileTransferProtocol.OperationCopy, StringComparison.Ordinal))
            {
                reason = "operation_not_supported";
                message = Localization.T("Only copying is supported between devices. Cut stays on this computer.");
                return false;
            }
            if (!string.Equals(Layout, FileTransferProtocol.LayoutFlat, StringComparison.Ordinal) &&
                !string.Equals(Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal))
            {
                reason = "layout_not_supported";
                message = Localization.T("The sending device used a folder layout this version does not understand.");
                return false;
            }
            if (ChunkSize < FileTransferProtocol.MinimumChunkSize || ChunkSize > FileTransferProtocol.MaximumChunkSize)
            {
                reason = "chunk_size_out_of_range";
                message = Localization.T("The sending device proposed an unsupported chunk size.");
                return false;
            }
            if (TotalFiles < 0 || TotalDirectories < 0 || TotalBytes < 0)
            {
                reason = "counters_invalid";
                message = Localization.T("The file list was incomplete.");
                return false;
            }
            if (Entries.Count == 0)
            {
                reason = "empty_manifest";
                message = Localization.T("There was nothing to copy.");
                return false;
            }
            if (Entries.Count > limits.MaximumEntries)
            {
                reason = "too_many_entries";
                message = Localization.T("This selection has more items than Paxclip can transfer at once.");
                return false;
            }
            if (TotalFiles > limits.MaximumFiles)
            {
                reason = "too_many_files";
                message = Localization.T("This selection has more files than Paxclip can transfer at once.");
                return false;
            }
            if (TotalBytes > limits.MaximumTransferBytes)
            {
                reason = "transfer_too_large";
                message = Localization.T("This selection is larger than the configured transfer limit.");
                return false;
            }
            if (!allowExpired && ExpiresUnixMs > 0 && FileTransferProtocol.NowUnixMs() > ExpiresUnixMs)
            {
                reason = "expired";
                message = Localization.T("This transfer expired before it finished.");
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRootName(RootName, limits, out reason))
            {
                message = Localization.T("The sending device used an unusable top-level name.");
                return false;
            }

            var seenPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var files = 0;
            var directories = 0;
            var bytes = 0L;
            for (var index = 0; index < Entries.Count; index++)
            {
                var entry = Entries[index];
                if (entry == null)
                {
                    reason = "entry_missing";
                    message = Localization.T("The file list contained an empty item.");
                    return false;
                }
                if (!FileTransferPathPolicy.TryValidateRelativePath(entry.RelativePath, limits, out reason))
                {
                    message = Localization.T("The sending device proposed a file name Paxclip will not create.");
                    return false;
                }
                if (!seenPaths.Add(entry.RelativePath))
                {
                    reason = "duplicate_path";
                    message = Localization.T("The file list repeated the same name.");
                    return false;
                }
                if (entry.IsDirectory)
                {
                    directories++;
                    if (entry.Size != 0)
                    {
                        reason = "directory_has_size";
                        message = Localization.T("The file list described a folder as a file.");
                        return false;
                    }
                }
                else
                {
                    files++;
                    if (entry.Size < 0 || entry.Size > limits.MaximumFileBytes)
                    {
                        reason = "file_too_large";
                        message = Localization.T("A file in this selection is larger than the configured limit.");
                        return false;
                    }
                    if (!FileTransferProtocol.IsSha256Hex(entry.Sha256))
                    {
                        reason = "entry_hash_invalid";
                        message = Localization.T("The file list did not include a usable checksum.");
                        return false;
                    }
                    bytes += entry.Size;
                }
            }

            if (files != TotalFiles || directories != TotalDirectories)
            {
                reason = "counters_mismatch";
                message = Localization.T("The file list did not match its own item counts.");
                return false;
            }
            if (bytes != TotalBytes)
            {
                reason = "byte_count_mismatch";
                message = Localization.T("The file list did not match its own size.");
                return false;
            }

            // Every parent folder must be listed, so empty folders survive the round trip.
            for (var index = 0; index < Entries.Count; index++)
            {
                var entry = Entries[index];
                var slash = entry.RelativePath.LastIndexOf('/');
                if (slash < 0) continue;
                var parent = entry.RelativePath.Substring(0, slash);
                if (!seenPaths.Contains(parent))
                {
                    reason = "parent_directory_missing";
                    message = Localization.T("The file list skipped a required folder.");
                    return false;
                }
            }
            return true;
        }

        public bool HasAnyFile()
        {
            for (var index = 0; index < Entries.Count; index++)
            {
                if (!Entries[index].IsDirectory && Entries[index].Size >= 0) return true;
            }
            return false;
        }

        /// <summary>
        /// Resolves the on-disk path for an entry. Flat layouts write the listed top-level names
        /// directly; single-root layouts nest everything inside the root folder.
        /// </summary>
        public bool TryResolveDestination(string destinationRoot, FileTransferEntry entry, out string path, out string reason)
        {
            path = null;
            reason = string.Empty;
            if (entry == null)
            {
                reason = "entry_missing";
                return false;
            }
            var relative = entry.RelativePath;
            if (string.Equals(Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal))
            {
                relative = RelativeInsideRoot(relative);
                if (relative.Length == 0)
                {
                    reason = "entry_is_root";
                    return false;
                }
            }
            return FileTransferPathPolicy.TryCombine(destinationRoot, relative, out path, out reason);
        }

        public string RelativeInsideRoot(string relativePath)
        {
            var prefix = RootName + "/";
            if (relativePath.StartsWith(prefix, StringComparison.Ordinal))
            {
                return relativePath.Substring(prefix.Length);
            }
            if (string.Equals(relativePath, RootName, StringComparison.Ordinal))
            {
                return string.Empty;
            }
            return relativePath;
        }

        /// <summary>
        /// The folder a received selection lands in: the cache task folder, plus the root folder
        /// name when the sender copied a single folder.
        /// </summary>
        public string DestinationFor(string taskRoot)
        {
            if (string.Equals(Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal))
            {
                return Path.Combine(taskRoot, RootName);
            }
            return taskRoot;
        }

        public string DescribeSummary()
        {
            var builder = new StringBuilder();
            builder.Append(RootName);
            builder.Append(TotalFiles == 1 ? " (1 file" : " (" + TotalFiles.ToString() + " files");
            if (TotalDirectories > 0)
            {
                builder.Append(", " + TotalDirectories.ToString() + " folders");
            }
            builder.Append(", ").Append(FormatBytes(TotalBytes)).Append(')');
            return builder.ToString();
        }

        public static string FormatBytes(long bytes)
        {
            if (bytes < 1024) return bytes.ToString() + " B";
            var units = new[] { "KB", "MB", "GB", "TB" };
            var value = (double)bytes;
            var unit = -1;
            while (value >= 1024 && unit < units.Length - 1)
            {
                value /= 1024;
                unit++;
            }
            return value.ToString(value >= 100 ? "0" : "0.0") + " " + units[unit];
        }
    }
}