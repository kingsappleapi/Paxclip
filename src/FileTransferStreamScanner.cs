using System;
using System.Collections.Generic;
using System.IO;

namespace Clipman
{
    /// <summary>
    /// What a quote costs: the offer, the stat snapshot behind it, and the source paths. The rows may
    /// live in memory or on disk (ADR-003); nothing outside this class has to care which.
    /// </summary>
    internal sealed class FileTransferStreamPlan : IDisposable
    {
        public FileTransferOffer Offer;

        private readonly FileTransferEntryStore store;
        private readonly FileTransferStreamEntryView view;
        private int files;
        private long bytes;

        public FileTransferStreamPlan()
            : this(null, FileTransferEntryStore.DefaultSpillThreshold)
        {
        }

        /// <summary>The spill knobs exist so tests can force a small plan onto disk.</summary>
        public FileTransferStreamPlan(string spillRoot, int spillThreshold)
        {
            store = new FileTransferEntryStore(spillRoot, spillThreshold);
            view = new FileTransferStreamEntryView(store);
        }

        /// <summary>The entry table, indexable in table order.</summary>
        public FileTransferStreamEntryView Entries
        {
            get { return view; }
        }

        public int Count
        {
            get { return store.Count; }
        }

        /// <summary>True when the rows were moved to a temp directory instead of staying in memory.</summary>
        public bool Spilled
        {
            get { return store.Spilled; }
        }

        public string SpillDirectory
        {
            get { return store.SpillDirectory; }
        }

        /// <summary>Appends one row; the entry's index is always its position in the table.</summary>
        public void Add(FileTransferStreamEntry entry, string sourcePath)
        {
            if (entry == null) throw new ArgumentNullException("entry");
            entry.Index = store.Count;
            store.Add(entry, sourcePath);
            if (!entry.IsDirectory)
            {
                files++;
                bytes += entry.Size;
            }
        }

        /// <summary>Whether this relative path is already declared (case-insensitive, like both tables).</summary>
        public bool Contains(string relativePath)
        {
            return store.Contains(relativePath);
        }

        /// <summary>Absolute source path of a file entry, or an empty string when there is none.</summary>
        public string SourceOf(int index)
        {
            return store.SourceOf(index) ?? string.Empty;
        }

        public long TotalBytes()
        {
            return bytes;
        }

        public int FileCount()
        {
            return files;
        }

        public int DirectoryCount()
        {
            return store.Count - files;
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

        /// <summary>
        /// The windows of the table, produced one at a time. A 200,000 entry quote therefore costs one
        /// window of memory at a time instead of the whole split (ADR-003).
        /// </summary>
        public IEnumerable<FileTransferManifestWindow> Windows()
        {
            var reader = new FileTransferStreamWindowReader(store.Count,
                delegate(int index) { return store.Get(index); });
            FileTransferManifestWindow window;
            while (reader.TryNext(out window)) yield return window;
        }

        public FileTransferManifestEnd BuildEnd(int windows)
        {
            var end = new FileTransferManifestEnd();
            end.TotalFiles = FileCount();
            end.TotalDirectories = DirectoryCount();
            end.TotalBytes = TotalBytes();
            end.Windows = windows;
            end.ManifestDigest = FileTransferManifestDigest.Compute(store.Table);
            return end;
        }

        /// <summary>Removes the spill directory, if the rows ever left memory.</summary>
        public void Dispose()
        {
            store.Dispose();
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
            return Plan(paths, limits, chunkSize, nowUnixMs, null, FileTransferEntryStore.DefaultSpillThreshold,
                out reason, out message);
        }

        /// <summary>
        /// The spill root and threshold are only ever set by tests; production uses the default
        /// threshold and the temp directory.
        /// </summary>
        public static FileTransferStreamPlan Plan(IList<string> paths, FileTransferLimits limits, int chunkSize,
            long nowUnixMs, string spillRoot, int spillThreshold, out string reason, out string message)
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
                message = Localization.T("There was nothing to send.");
                return null;
            }

            var singleRoot = cleaned.Count == 1 && Directory.Exists(cleaned[0]);
            var plan = new FileTransferStreamPlan(spillRoot, spillThreshold);
            try
            {
                var bytesKnown = true;
                for (var index = 0; index < cleaned.Count; index++)
                {
                    var full = cleaned[index];
                    var name = Path.GetFileName(full);
                    if (string.IsNullOrEmpty(name)) name = full;
                    if (Directory.Exists(full))
                    {
                        var relative = name;
                        if (!AppendDirectory(plan, relative, full, limits, out reason, out message))
                        {
                            return Abandon(plan);
                        }
                        if (!Walk(plan, relative, full, limits, ref bytesKnown, out reason, out message))
                        {
                            return Abandon(plan);
                        }
                    }
                    else
                    {
                        if (!AppendFile(plan, name, full, limits, ref bytesKnown, out reason, out message))
                        {
                            return Abandon(plan);
                        }
                    }
                }

                if (plan.Count == 0)
                {
                    reason = "no_selection";
                    message = Localization.T("There was nothing to send.");
                    return Abandon(plan);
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
                offer.EntriesEstimate = plan.Count;
                offer.BytesEstimate = bytesKnown ? plan.TotalBytes() : (long?)null;
                offer.ChunkSize = chunkSize > 0 ? chunkSize : FileTransferProtocol.DefaultChunkSize;
                offer.CreatedUnixMs = nowUnixMs;
                offer.ExpiresUnixMs = nowUnixMs + FileTransferProtocol.OfferTtlMilliseconds;
                plan.Offer = offer;
                return plan;
            }
            catch
            {
                plan.Dispose();
                throw;
            }
        }

        private static FileTransferStreamPlan Abandon(FileTransferStreamPlan plan)
        {
            plan.Dispose();
            return null;
        }

        private static bool Walk(FileTransferStreamPlan plan, string relative,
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
                if (!AppendDirectory(plan, childRelative, child, limits, out reason, out message))
                {
                    return false;
                }
                if (!Walk(plan, childRelative, child, limits, ref bytesKnown, out reason, out message))
                {
                    return false;
                }
            }
            for (var index = 0; index < files.Length; index++)
            {
                var child = files[index];
                if (IsLink(child)) continue;
                var childRelative = relative + "/" + Path.GetFileName(child);
                if (!AppendFile(plan, childRelative, child, limits, ref bytesKnown, out reason, out message))
                {
                    return false;
                }
            }
            return true;
        }

        private static bool AppendDirectory(FileTransferStreamPlan plan, string relative,
            string path, FileTransferLimits limits, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (plan.Contains(relative))
            {
                reason = "duplicate_path";
                message = Localization.T("The same folder appears twice in this selection.");
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRelativePath(relative, limits, out reason))
            {
                message = Localization.T("Paxclip cannot create this folder name on every platform.");
                return false;
            }
            var entry = new FileTransferStreamEntry();
            entry.EntryId = EntryIdFor(relative);
            entry.RelativePath = relative;
            entry.Type = FileTransferProtocol.EntryDirectory;
            plan.Add(entry, null);
            return CheckCount(plan, limits, out reason, out message);
        }

        private static bool AppendFile(FileTransferStreamPlan plan, string relative,
            string path, FileTransferLimits limits, ref bool bytesKnown, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (plan.Contains(relative))
            {
                reason = "duplicate_path";
                message = Localization.T("The same file appears twice in this selection.");
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRelativePath(relative, limits, out reason))
            {
                message = Localization.T("Paxclip cannot create this file name on every platform.");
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
            plan.Add(entry, path);
            return CheckCount(plan, limits, out reason, out message);
        }

        private static bool CheckCount(FileTransferStreamPlan plan, FileTransferLimits limits, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (plan.Count > limits.MaximumEntries)
            {
                reason = "too_many_entries";
                message = Localization.T("This selection has more items than one direct send can index. Compress it into one archive first, or send it per subfolder.");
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
        /// Splits an already materialised entry list into windows. The sender itself streams them one
        /// at a time through <see cref="FileTransferStreamPlan.Windows"/>; this stays for tests and for
        /// callers that legitimately hold a short list.
        /// </summary>
        public static List<FileTransferManifestWindow> BuildWindows(IList<FileTransferStreamEntry> entries)
        {
            if (entries == null) return new List<FileTransferManifestWindow>();
            return BuildWindows(entries.Count, delegate(int index) { return entries[index]; });
        }

        public static List<FileTransferManifestWindow> BuildWindows(int count,
            Func<int, FileTransferStreamEntry> read)
        {
            var windows = new List<FileTransferManifestWindow>();
            var reader = new FileTransferStreamWindowReader(count, read);
            FileTransferManifestWindow window;
            while (reader.TryNext(out window)) windows.Add(window);
            return windows;
        }
    }
}
