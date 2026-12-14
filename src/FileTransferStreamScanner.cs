using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>What a quote costs: the offer, the stat snapshot behind it, and the source paths.</summary>
    internal sealed class FileTransferStreamPlan
    {
        public FileTransferOffer Offer;
        public List<FileTransferStreamEntry> Entries = new List<FileTransferStreamEntry>();
        /// <summary>Entry index to absolute source path. Directories have no source.</summary>
        public Dictionary<int, string> Sources = new Dictionary<int, string>();

        public long TotalBytes()
        {
            var total = 0L;
            for (var index = 0; index < Entries.Count; index++)
            {
                if (!Entries[index].IsDirectory) total += Entries[index].Size;
            }
            return total;
        }

        public int FileCount()
        {
            var count = 0;
            for (var index = 0; index < Entries.Count; index++)
            {
                if (!Entries[index].IsDirectory) count++;
            }
            return count;
        }

        public int DirectoryCount()
        {
            return Entries.Count - FileCount();
        }

        public int ChunkCount(FileTransferStreamEntry entry)
        {
            if (entry == null || entry.IsDirectory) return 0;
            var size = Offer == null || Offer.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : Offer.ChunkSize;
            if (entry.Size <= 0) return 1;
            var count = (entry.Size + size - 1) / size;
            if (count > int.MaxValue) throw new InvalidDataException("A file needs more chunks than this version supports.");
            return (int)count;
        }

        public int ChunkLength(FileTransferStreamEntry entry, int chunkIndex)
        {
            if (entry == null || entry.IsDirectory) return 0;
            var size = Offer == null || Offer.ChunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : Offer.ChunkSize;
            var start = (long)chunkIndex * size;
            var remaining = entry.Size - start;
            if (remaining <= 0) return 0;
            return (int)Math.Min(size, remaining);
        }

        public FileTransferManifestEnd BuildEnd(int windows)
        {
            var end = new FileTransferManifestEnd();
            end.TotalFiles = FileCount();
            end.TotalDirectories = DirectoryCount();
            end.TotalBytes = TotalBytes();
            end.Windows = windows;
            end.ManifestDigest = Digest(Entries);
            return end;
        }

        /// <summary>manifest-digest/2 over the flattened table.</summary>
        public static string Digest(IList<FileTransferStreamEntry> entries)
        {
            var builder = new StringBuilder();
            for (var index = 0; index < entries.Count; index++)
            {
                var entry = entries[index];
                if (index > 0) builder.Append('\n');
                builder.Append(index.ToString(System.Globalization.CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(entry.RelativePath ?? string.Empty).Append('\u001f');
                builder.Append(entry.Type ?? string.Empty).Append('\u001f');
                builder.Append((entry.IsDirectory ? 0L : entry.Size).ToString(System.Globalization.CultureInfo.InvariantCulture)).Append('\u001f');
                if (!entry.IsDirectory) builder.Append(entry.ModifiedUnix.ToString(System.Globalization.CultureInfo.InvariantCulture));
            }
            using (var sha = System.Security.Cryptography.SHA256.Create())
            {
                return FileTransferProtocol.Hex(sha.ComputeHash(Encoding.UTF8.GetBytes(builder.ToString())));
            }
        }
    }

    /// <summary>
    /// Stat-only traversal for a direct send. Nothing is read and nothing is hashed here: a quote has
    /// to be seconds away even for a huge folder (ADR-003). The same snapshot is then used for the
    /// transfer, and every file is re-checked for size and modification time as it is sent.
    /// </summary>
    internal static class FileTransferStreamScanner
    {
        public static FileTransferStreamPlan Plan(IList<string> paths, FileTransferLimits limits, int chunkSize,
            long nowUnixMs, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            limits = limits ?? FileTransferLimits.V2();

            var cleaned = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (paths != null)
            {
                for (var index = 0; index < paths.Count; index++)
                {
                    var raw = paths[index];
                    if (string.IsNullOrWhiteSpace(raw)) continue;
                    string full;
                    try
                    {
                        full = Path.GetFullPath(raw);
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is ArgumentException || ex is NotSupportedException || ex is PathTooLongException ||
                              ex is System.Security.SecurityException)) throw;
                        continue;
                    }
                    if (!seen.Add(full)) continue;
                    if (!File.Exists(full) && !Directory.Exists(full)) continue;
                    if (IsLink(full)) continue;
                    cleaned.Add(full);
                }
            }
            if (cleaned.Count == 0)
            {
                reason = "no_selection";
                message = "There was nothing to send.";
                return null;
            }

            var singleRoot = cleaned.Count == 1 && Directory.Exists(cleaned[0]);
            var plan = new FileTransferStreamPlan();
            var bytesKnown = true;
            var seenPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            for (var index = 0; index < cleaned.Count; index++)
            {
                var full = cleaned[index];
                var name = Path.GetFileName(full);
                if (string.IsNullOrEmpty(name)) name = full;
                if (Directory.Exists(full))
                {
                    var relative = singleRoot ? name : name;
                    if (!AppendDirectory(plan, seenPaths, relative, full, limits, ref bytesKnown, out reason, out message))
                    {
                        return null;
                    }
                    if (!Walk(plan, seenPaths, relative, full, limits, ref bytesKnown, out reason, out message))
                    {
                        return null;
                    }
                }
                else
                {
                    if (!AppendFile(plan, seenPaths, name, full, limits, ref bytesKnown, out reason, out message))
                    {
                        return null;
                    }
                }
            }

            if (plan.Entries.Count > limits.MaximumEntries)
            {
                reason = "too_many_entries";
                message = "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder.";
                return null;
            }
            if (plan.Entries.Count == 0)
            {
                reason = "no_selection";
                message = "There was nothing to send.";
                return null;
            }

            var offer = new FileTransferOffer();
            offer.TransferId = FileTransferManifest.NewTransferId();
            offer.Operation = FileTransferProtocol.OperationCopy;
            offer.Payload = FileTransferProtocol.PayloadFiles;
            offer.Layout = singleRoot ? FileTransferProtocol.LayoutSingleRoot : FileTransferProtocol.LayoutFlat;
            offer.RootName = singleRoot ? Path.GetFileName(cleaned[0]) : plan.Entries[0].RelativePath;
            for (var index = 0; index < cleaned.Count; index++)
            {
                var name = Path.GetFileName(cleaned[index]);
                if (singleRoot) name = Path.GetFileName(cleaned[0]);
                offer.TopLevel.Add(string.IsNullOrEmpty(name) ? cleaned[index] : name);
            }
            offer.EntriesEstimate = plan.Entries.Count;
            offer.BytesEstimate = bytesKnown ? plan.TotalBytes() : (long?)null;
            offer.ChunkSize = chunkSize > 0 ? chunkSize : FileTransferProtocol.DefaultChunkSize;
            offer.CreatedUnixMs = nowUnixMs;
            offer.ExpiresUnixMs = nowUnixMs + FileTransferProtocol.OfferTtlMilliseconds;
            plan.Offer = offer;
            return plan;
        }

        private static bool Walk(FileTransferStreamPlan plan, HashSet<string> seenPaths, string relative,
            string directory, FileTransferLimits limits, ref bool bytesKnown, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            string[] directories;
            string[] files;
            try
            {
                directories = Directory.GetDirectories(directory);
                files = Directory.GetFiles(directory);
            }
            catch (Exception ex)
            {
                if (!(ex is UnauthorizedAccessException || ex is IOException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                // A subtree Paxclip cannot read also cannot be sized, so the quote says "unknown".
                bytesKnown = false;
                return true;
            }
            Array.Sort(directories, StringComparer.Ordinal);
            Array.Sort(files, StringComparer.Ordinal);
            for (var index = 0; index < directories.Length; index++)
            {
                var child = directories[index];
                if (IsLink(child)) continue;
                var name = Path.GetFileName(child);
                var childRelative = relative + "/" + name;
                if (!AppendDirectory(plan, seenPaths, childRelative, child, limits, ref bytesKnown, out reason, out message))
                {
                    return false;
                }
                if (!Walk(plan, seenPaths, childRelative, child, limits, ref bytesKnown, out reason, out message))
                {
                    return false;
                }
            }
            for (var index = 0; index < files.Length; index++)
            {
                var child = files[index];
                if (IsLink(child)) continue;
                var childRelative = relative + "/" + Path.GetFileName(child);
                if (!AppendFile(plan, seenPaths, childRelative, child, limits, ref bytesKnown, out reason, out message))
                {
                    return false;
                }
            }
            return true;
        }

        private static bool AppendDirectory(FileTransferStreamPlan plan, HashSet<string> seenPaths, string relative,
            string path, FileTransferLimits limits, ref bool bytesKnown, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (!seenPaths.Add(relative))
            {
                reason = "duplicate_path";
                message = "The same folder appears twice in this selection.";
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRelativePath(relative, limits, out reason))
            {
                message = "Paxclip cannot create this folder name on every platform.";
                return false;
            }
            var entry = new FileTransferStreamEntry();
            entry.EntryId = EntryIdFor(relative);
            entry.RelativePath = relative;
            entry.Type = FileTransferProtocol.EntryDirectory;
            entry.Index = plan.Entries.Count;
            plan.Entries.Add(entry);
            return CheckCount(plan, limits, out reason, out message);
        }

        private static bool AppendFile(FileTransferStreamPlan plan, HashSet<string> seenPaths, string relative,
            string path, FileTransferLimits limits, ref bool bytesKnown, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (!seenPaths.Add(relative))
            {
                reason = "duplicate_path";
                message = "The same file appears twice in this selection.";
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRelativePath(relative, limits, out reason))
            {
                message = "Paxclip cannot create this file name on every platform.";
                return false;
            }
            long size;
            long modified;
            if (!TryStat(path, out size, out modified))
            {
                // Unreadable files cannot be quoted or sent; the estimate drops to "unknown".
                bytesKnown = false;
                return true;
            }
            var entry = new FileTransferStreamEntry();
            entry.EntryId = EntryIdFor(relative);
            entry.RelativePath = relative;
            entry.Type = FileTransferProtocol.EntryFile;
            entry.Size = size;
            entry.ModifiedUnix = modified;
            entry.Index = plan.Entries.Count;
            plan.Entries.Add(entry);
            plan.Sources[entry.Index] = path;
            return CheckCount(plan, limits, out reason, out message);
        }

        private static bool CheckCount(FileTransferStreamPlan plan, FileTransferLimits limits, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (plan.Entries.Count > limits.MaximumEntries)
            {
                reason = "too_many_entries";
                message = "This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder.";
                return false;
            }
            return true;
        }

        public static bool TryStat(string path, out long size, out long modifiedUnix)
        {
            size = 0;
            modifiedUnix = 0;
            try
            {
                var info = new FileInfo(path);
                if (!info.Exists) return false;
                size = info.Length;
                modifiedUnix = ToUnixSeconds(info.LastWriteTimeUtc);
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is UnauthorizedAccessException || ex is IOException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                return false;
            }
        }

        public static long ToUnixSeconds(DateTime utc)
        {
            var origin = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var seconds = (long)(utc - origin).TotalSeconds;
            return seconds < 0 ? 0 : seconds;
        }

        internal static string EntryIdFor(string relativePath)
        {
            var hash = FileTransferHashing.HashText("entry/1\u001f" + (relativePath ?? string.Empty));
            return FileTransferProtocol.Hex(hash).Substring(0, 32);
        }

        public static bool IsLink(string path)
        {
            try
            {
                var attributes = File.GetAttributes(path);
                return (attributes & FileAttributes.ReparsePoint) != 0;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException))
                {
                    throw;
                }
                return true;
            }
        }

        /// <summary>
        /// Splits the entry table into windows of at most 512 entries and 1 MiB of JSON (ADR-013).
        /// The sender alone decides the split; the receiver must never ask for a bigger window.
        /// </summary>
        public static List<FileTransferManifestWindow> BuildWindows(IList<FileTransferStreamEntry> entries)
        {
            var windows = new List<FileTransferManifestWindow>();
            var current = new FileTransferManifestWindow();
            current.Window = 0;
            for (var index = 0; index < entries.Count; index++)
            {
                current.Entries.Add(entries[index]);
                var tooMany = current.Entries.Count >= FileTransferProtocol.ManifestWindowMaximumEntries;
                var tooBig = CountingBytes(current) > FileTransferProtocol.ManifestWindowMaximumBytes;
                if (tooBig && current.Entries.Count > 1)
                {
                    current.Entries.RemoveAt(current.Entries.Count - 1);
                    windows.Add(current);
                    current = new FileTransferManifestWindow();
                    current.Window = windows.Count;
                    current.Entries.Add(entries[index]);
                }
                if (tooMany)
                {
                    windows.Add(current);
                    current = new FileTransferManifestWindow();
                    current.Window = windows.Count;
                }
            }
            if (current.Entries.Count > 0) windows.Add(current);
            return windows;
        }

        private static int CountingBytes(FileTransferManifestWindow window)
        {
            return Encoding.UTF8.GetByteCount(window.ToJson());
        }
    }
}

