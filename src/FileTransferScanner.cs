using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Clipman
{
    internal sealed class FileTransferSkippedItem
    {
        public string RelativePath { get; set; }
        public string Reason { get; set; }

        public FileTransferSkippedItem()
        {
            RelativePath = string.Empty;
            Reason = string.Empty;
        }
    }

    internal sealed class FileTransferScanResult
    {
        public FileTransferManifest Manifest { get; set; }
        public List<FileTransferSkippedItem> Skipped { get; set; }
        /// <summary>Absolute source path for each file entry, keyed by relative path.</summary>
        public Dictionary<string, string> SourcePaths { get; set; }
        public string ErrorReason { get; set; }
        public string ErrorMessage { get; set; }

        public FileTransferScanResult()
        {
            Skipped = new List<FileTransferSkippedItem>();
            SourcePaths = new Dictionary<string, string>(StringComparer.Ordinal);
            ErrorReason = string.Empty;
            ErrorMessage = string.Empty;
        }

        public bool Succeeded
        {
            get { return Manifest != null && string.IsNullOrEmpty(ErrorReason); }
        }
    }

    /// <summary>
    /// Builds a manifest from the paths a file manager put on the clipboard. Only copy semantics are
    /// produced. Links, reparse points and special files are skipped instead of followed, so a
    /// selection can never pull data from outside the tree the user copied.
    /// </summary>
    internal static class FileTransferScanner
    {
        public const string ReasonSymlink = "skipped_symlink";
        public const string ReasonSpecial = "skipped_special_file";
        public const string ReasonChanged = "file_changed_during_scan";
        public const string ReasonTooLarge = "file_too_large";
        public const string ReasonTooMany = "too_many_items";
        public const string ReasonMissing = "source_missing";
        public const string ReasonNameInvalid = "source_name_invalid";

        internal sealed class ScanOptions
        {
            public FileTransferLimits Limits = FileTransferLimits.Default();
            public string SourceDeviceId = string.Empty;
            public string SourceDeviceName = string.Empty;
            public long LifetimeMilliseconds = 24L * 60L * 60L * 1000L;
            public int ChunkSize = FileTransferProtocol.DefaultChunkSize;
        }

        public static FileTransferScanResult Scan(IEnumerable<string> sourcePaths, ScanOptions options)
        {
            var result = new FileTransferScanResult();
            options = options ?? new ScanOptions();
            var limits = options.Limits ?? FileTransferLimits.Default();

            var cleaned = new List<string>();
            foreach (var candidate in sourcePaths ?? Enumerable.Empty<string>())
            {
                if (string.IsNullOrWhiteSpace(candidate)) continue;
                var trimmed = candidate.Trim().Trim('"');
                if (trimmed.Length == 0) continue;
                if (!ContainsIgnoreCase(cleaned, trimmed)) cleaned.Add(trimmed);
            }
            var roots = new List<string>();
            foreach (var path in cleaned.OrderBy(p => p.Length))
            {
                var covered = false;
                foreach (var existing in roots)
                {
                    if (IsSameOrDescendant(path, existing))
                    {
                        covered = true;
                        break;
                    }
                }
                if (!covered) roots.Add(path);
            }
            if (roots.Count == 0)
            {
                result.ErrorReason = "no_selection";
                result.ErrorMessage = Localization.T("The clipboard did not contain usable file paths.");
                return result;
            }

            var manifest = new FileTransferManifest();
            manifest.TransferId = FileTransferManifest.NewTransferId();
            manifest.SourceDeviceId = options.SourceDeviceId ?? string.Empty;
            manifest.SourceDeviceName = options.SourceDeviceName ?? string.Empty;
            manifest.Operation = FileTransferProtocol.OperationCopy;
            manifest.ChunkSize = ClampChunkSize(options.ChunkSize);
            manifest.CreatedUnixMs = FileTransferProtocol.NowUnixMs();
            manifest.ExpiresUnixMs = options.LifetimeMilliseconds <= 0
                ? 0
                : manifest.CreatedUnixMs + options.LifetimeMilliseconds;

            var singleSelection = roots.Count == 1;
            var singleDirectory = singleSelection && Directory.Exists(roots[0]) && !IsLink(roots[0]);

            string rootName;
            if (singleSelection)
            {
                rootName = SafeFileName(roots[0]);
                if (rootName.Length == 0)
                {
                    result.ErrorReason = ReasonNameInvalid;
                    result.ErrorMessage = Localization.T("This selection has no usable name.");
                    return result;
                }
            }
            else
            {
                rootName = Localization.T("Paxclip selection");
            }
            string rootReason;
            if (!FileTransferPathPolicy.TryValidateRootName(rootName, limits, out rootReason))
            {
                result.ErrorReason = ReasonNameInvalid;
                result.ErrorMessage = Localization.T("This selection has a name Paxclip cannot send ({0}).", rootReason);
                return result;
            }
            manifest.RootName = rootName;
            manifest.Layout = singleDirectory
                ? FileTransferProtocol.LayoutSingleRoot
                : FileTransferProtocol.LayoutFlat;

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var bytes = 0L;
            var files = 0;
            var directories = 0;

            foreach (var root in roots)
            {
                var name = SafeFileName(root);
                if (!singleSelection && !seen.Add(name))
                {
                    // Two top-level names that differ only by case would merge on paste.
                    result.Skipped.Add(new FileTransferSkippedItem
                    {
                        RelativePath = name,
                        Reason = "duplicate_top_level_name"
                    });
                    continue;
                }

                var isDirectory = false;
                var exists = false;
                try
                {
                    if (Directory.Exists(root))
                    {
                        isDirectory = true;
                        exists = true;
                    }
                    else if (File.Exists(root))
                    {
                        exists = true;
                    }
                }
                catch (Exception ex)
                {
                    if (!IsRecoverable(ex)) throw;
                }
                if (!exists)
                {
                    result.Skipped.Add(new FileTransferSkippedItem { RelativePath = name, Reason = ReasonMissing });
                    continue;
                }

                if (isDirectory)
                {
                    var directoryError = AddDirectoryTree(root, name,
                        manifest, limits, seen, ref files, ref directories, ref bytes, result);
                    if (directoryError != null)
                    {
                        result.ErrorReason = directoryError;
                        result.ErrorMessage = directoryError == ReasonTooMany
                            ? Localization.T("This selection has more items than Paxclip can transfer at once.")
                            : Localization.T("This folder could not be read completely, so nothing was sent.");
                        return result;
                    }
                }
                else
                {
                    var relative = singleDirectory ? rootName + "/" + name : name;
                    var entry = BuildFileEntry(root, relative, limits, result);
                    if (entry == null) continue;
                    manifest.Entries.Add(entry);
                    result.SourcePaths[relative] = root;
                    files++;
                    bytes += entry.Size;
                }
            }

            if (manifest.Entries.Count == 0)
            {
                result.ErrorReason = "nothing_transferable";
                result.ErrorMessage = Localization.T("Nothing in this selection can be copied between devices.");
                return result;
            }

            manifest.TotalFiles = files;
            manifest.TotalDirectories = directories;
            manifest.TotalBytes = bytes;

            string reason;
            string message;
            if (!manifest.TryValidate(limits, true, out reason, out message))
            {
                result.ErrorReason = reason;
                result.ErrorMessage = message;
                return result;
            }

            result.Manifest = manifest;
            return result;
        }

        private static string AddDirectoryTree(string sourceRoot, string name,
            FileTransferManifest manifest, FileTransferLimits limits, HashSet<string> seen,
            ref int files, ref int directories, ref long bytes, FileTransferScanResult result)
        {
            var relativeRoot = name;
            var pending = new Stack<KeyValuePair<string, string>>();
            pending.Push(new KeyValuePair<string, string>(sourceRoot, relativeRoot));

            while (pending.Count > 0)
            {
                var current = pending.Pop();
                if (manifest.Entries.Count >= limits.MaximumEntries) return ReasonTooMany;

                if (!seen.Add(current.Value)) continue;
                manifest.Entries.Add(new FileTransferEntry
                {
                    EntryId = EntryIdFor(current.Value),
                    RelativePath = current.Value,
                    Type = FileTransferProtocol.EntryDirectory
                });
                directories++;

                List<string> children;
                try
                {
                    children = Directory.EnumerateFileSystemEntries(current.Key)
                        .OrderBy(path => Path.GetFileName(path), StringComparer.OrdinalIgnoreCase)
                        .ToList();
                }
                catch (Exception ex)
                {
                    if (!IsRecoverable(ex)) throw;
                    result.Skipped.Add(new FileTransferSkippedItem
                    {
                        RelativePath = current.Value,
                        Reason = "folder_unreadable"
                    });
                    continue;
                }

                var childDirectories = new List<KeyValuePair<string, string>>();
                foreach (var child in children)
                {
                    var childName = SafeFileName(child);
                    if (childName.Length == 0) continue;
                    var relativeChild = current.Value + "/" + childName;
                    FileAttributes attributes;
                    try
                    {
                        attributes = File.GetAttributes(child);
                    }
                    catch (Exception ex)
                    {
                        if (!IsRecoverable(ex)) throw;
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativeChild, Reason = ReasonMissing });
                        continue;
                    }

                    if ((attributes & FileAttributes.ReparsePoint) != 0)
                    {
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativeChild, Reason = ReasonSymlink });
                        continue;
                    }
                    if ((attributes & FileAttributes.Directory) != 0)
                    {
                        childDirectories.Add(new KeyValuePair<string, string>(child, relativeChild));
                        continue;
                    }
                    if ((attributes & FileAttributes.Device) != 0)
                    {
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativeChild, Reason = ReasonSpecial });
                        continue;
                    }
                    if (files >= limits.MaximumFiles) return ReasonTooMany;

                    var entry = BuildFileEntry(child, relativeChild, limits, result);
                    if (entry == null) continue;
                    manifest.Entries.Add(entry);
                    result.SourcePaths[relativeChild] = child;
                    files++;
                    bytes += entry.Size;
                }
                // Parents are listed before children; pushing in reverse keeps names in order.
                for (var index = childDirectories.Count - 1; index >= 0; index--)
                {
                    pending.Push(childDirectories[index]);
                }
            }
            return null;
        }

        private static FileTransferEntry BuildFileEntry(string path, string relativePath,
            FileTransferLimits limits, FileTransferScanResult result)
        {
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists)
                {
                    result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonMissing });
                    return null;
                }
                var before = info.Length;
                if (before > limits.MaximumFileBytes)
                {
                    result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonTooLarge });
                    return null;
                }
                long hashed;
                var hash = FileTransferHashing.HashFileHex(path, out hashed);
                var length = before;
                var modified = info.LastWriteTimeUtc;
                if (hashed != before)
                {
                    // The file changed while it was read. Try once more, then skip it so the receiver
                    // never gets a checksum that cannot match.
                    var retry = new FileInfo(path);
                    if (!retry.Exists)
                    {
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonMissing });
                        return null;
                    }
                    before = retry.Length;
                    if (before > limits.MaximumFileBytes)
                    {
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonTooLarge });
                        return null;
                    }
                    hash = FileTransferHashing.HashFileHex(path, out hashed);
                    if (hashed != before)
                    {
                        result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonChanged });
                        return null;
                    }
                    length = retry.Length;
                    modified = retry.LastWriteTimeUtc;
                }
                var entry = new FileTransferEntry();
                entry.EntryId = EntryIdFor(relativePath);
                entry.RelativePath = relativePath;
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = length;
                entry.Sha256 = hash;
                entry.ModifiedTime = ToUnixSeconds(modified);
                return entry;
            }
            catch (Exception ex)
            {
                if (!IsRecoverable(ex)) throw;
                result.Skipped.Add(new FileTransferSkippedItem { RelativePath = relativePath, Reason = ReasonSpecial });
                return null;
            }
        }

        private static bool ContainsIgnoreCase(List<string> values, string candidate)
        {
            for (var index = 0; index < values.Count; index++)
            {
                if (string.Equals(values[index], candidate, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        private static bool IsRecoverable(Exception ex)
        {
            return ex is IOException ||
                   ex is UnauthorizedAccessException ||
                   ex is PathTooLongException ||
                   ex is DirectoryNotFoundException ||
                   ex is FileNotFoundException ||
                   ex is NotSupportedException ||
                   ex is System.Security.SecurityException;
        }

        private static bool IsLink(string path)
        {
            try
            {
                var attributes = File.GetAttributes(path);
                return (attributes & FileAttributes.ReparsePoint) != 0;
            }
            catch (Exception ex)
            {
                if (!IsRecoverable(ex)) throw;
                return false;
            }
        }

        private static bool IsSameOrDescendant(string candidate, string ancestor)
        {
            var candidateFull = NormalizeForCompare(candidate);
            var ancestorFull = NormalizeForCompare(ancestor);
            if (string.Equals(candidateFull, ancestorFull, StringComparison.OrdinalIgnoreCase)) return true;
            return candidateFull.StartsWith(ancestorFull + "\\", StringComparison.OrdinalIgnoreCase) ||
                   candidateFull.StartsWith(ancestorFull + "/", StringComparison.OrdinalIgnoreCase);
        }

        private static string NormalizeForCompare(string path)
        {
            try
            {
                return Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            }
            catch (Exception ex)
            {
                if (!IsRecoverable(ex)) throw;
                return path ?? string.Empty;
            }
        }

        private static string SafeFileName(string path)
        {
            try
            {
                var trimmed = path.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
                var name = Path.GetFileName(trimmed);
                return string.IsNullOrEmpty(name) ? string.Empty : name;
            }
            catch (ArgumentException)
            {
                return string.Empty;
            }
        }

        private static string EntryIdFor(string relativePath)
        {
            var hash = FileTransferHashing.HashText("entry/1\u001f" + relativePath);
            return FileTransferProtocol.Hex(hash).Substring(0, 32);
        }

        private static long ToUnixSeconds(DateTime utc)
        {
            var epoch = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var seconds = (long)(utc - epoch).TotalSeconds;
            return seconds < 0 ? 0 : seconds;
        }

        private static int ClampChunkSize(int value)
        {
            if (value < FileTransferProtocol.MinimumChunkSize) return FileTransferProtocol.DefaultChunkSize;
            if (value > FileTransferProtocol.MaximumChunkSize) return FileTransferProtocol.MaximumChunkSize;
            return value;
        }
    }
}