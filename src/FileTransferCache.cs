using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Owns the on-disk receive area. Files only ever appear here, never in a user folder, and the
    /// clipboard is pointed at this area after verification. Retention, quota and clipboard-reference
    /// protection all live here so one place decides when bytes may be deleted.
    /// </summary>
    internal sealed class FileTransferCache
    {
        private const string StateFileName = "transfer-state.json";
        private const string IncomingFolderName = "incoming";
        private readonly object sync = new object();
        private readonly Dictionary<string, DateTime> references = new Dictionary<string, DateTime>(StringComparer.OrdinalIgnoreCase);
        private FileTransferBlobIndex blobs;

        public string RootDirectory { get; private set; }

        /// <summary>
        /// The content-addressed blob pool. It lives inside this cache, so one verified copy of a
        /// digest serves every clip that contains those bytes.
        /// </summary>
        public FileTransferBlobIndex Blobs
        {
            get
            {
                lock (sync)
                {
                    if (blobs == null) blobs = new FileTransferBlobIndex(RootDirectory);
                    return blobs;
                }
            }
        }
        public long MaximumBytes { get; set; }
        public TimeSpan Retention { get; set; }

        public FileTransferCache(string rootDirectory, long maximumBytes, TimeSpan retention)
        {
            if (string.IsNullOrWhiteSpace(rootDirectory))
            {
                throw new ArgumentException("A transfer cache folder is required.", "rootDirectory");
            }
            RootDirectory = Path.GetFullPath(rootDirectory);
            MaximumBytes = maximumBytes > 0 ? maximumBytes : 5L * 1024L * 1024L * 1024L;
            Retention = retention > TimeSpan.Zero ? retention : TimeSpan.FromHours(24);
        }

        public string IncomingRoot
        {
            get { return Path.Combine(RootDirectory, IncomingFolderName); }
        }

        public string TaskFolder(string transferId)
        {
            var safe = SafeTransferId(transferId);
            return Path.Combine(IncomingRoot, safe);
        }

        public string StatePath(string transferId)
        {
            return Path.Combine(TaskFolder(transferId), StateFileName);
        }

        public static string SafeTransferId(string transferId)
        {
            if (string.IsNullOrWhiteSpace(transferId)) throw new ArgumentException("A transfer id is required.", "transferId");
            var builder = new StringBuilder(transferId.Length);
            for (var index = 0; index < transferId.Length; index++)
            {
                var character = transferId[index];
                var allowed = (character >= 'a' && character <= 'z') ||
                              (character >= 'A' && character <= 'Z') ||
                              (character >= '0' && character <= '9') ||
                              character == '-';
                builder.Append(allowed ? character : '_');
            }
            var value = builder.ToString();
            if (value.Length > 64) value = value.Substring(0, 64);
            if (value.Trim('_', '-').Length == 0) throw new ArgumentException("A transfer id must contain usable characters.", "transferId");
            return value;
        }

        /// <summary>Creates the task folder and refuses to reuse an existing one.</summary>
        public string CreateTaskFolder(string transferId)
        {
            var folder = TaskFolder(transferId);
            lock (sync)
            {
                Directory.CreateDirectory(IncomingRoot);
                if (Directory.Exists(folder))
                {
                    throw new IOException("A transfer with this id already exists in the cache.");
                }
                Directory.CreateDirectory(folder);
            }
            return folder;
        }

        public bool TaskExists(string transferId)
        {
            try
            {
                return Directory.Exists(TaskFolder(transferId));
            }
            catch (ArgumentException)
            {
                return false;
            }
        }

        public long AvailableFreeBytes(string path)
        {
            try
            {
                var full = Path.GetFullPath(path);
                var root = Path.GetPathRoot(full);
                if (string.IsNullOrEmpty(root)) return long.MaxValue;
                return new DriveInfo(root).AvailableFreeSpace;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ArgumentException || ex is UnauthorizedAccessException ||
                      ex is NotSupportedException))
                {
                    throw;
                }
                return long.MaxValue;
            }
        }

        /// <summary>
        /// Refuses a transfer that cannot fit. A small reserve keeps room for the state file and for
        /// the file manager operations that follow a paste.
        /// </summary>
        public bool HasSpaceFor(long bytesNeeded, out string message)
        {
            message = string.Empty;
            var reserve = 64L * 1024L * 1024L;
            var free = AvailableFreeBytes(IncomingRoot);
            if (free == long.MaxValue) return true;
            if (bytesNeeded + reserve > free)
            {
                message = Localization.T("There is not enough free disk space to receive this selection. Free some space and try again.");
                return false;
            }
            return true;
        }

        public void Protect(string path, DateTime untilUtc)
        {
            if (string.IsNullOrWhiteSpace(path)) return;
            lock (sync)
            {
                references[Path.GetFullPath(path)] = untilUtc;
            }
        }

        public void ProtectAll(IEnumerable<string> paths, DateTime untilUtc)
        {
            foreach (var path in paths ?? Enumerable.Empty<string>())
            {
                Protect(path, untilUtc);
            }
        }

        public bool IsProtected(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            string full;
            try
            {
                full = Path.GetFullPath(path);
            }
            catch (Exception ex)
            {
                if (!(ex is ArgumentException || ex is NotSupportedException || ex is IOException)) throw;
                return false;
            }
            lock (sync)
            {
                var now = DateTime.UtcNow;
                var expired = references.Where(pair => pair.Value <= now).Select(pair => pair.Key).ToList();
                for (var index = 0; index < expired.Count; index++)
                {
                    references.Remove(expired[index]);
                }
                foreach (var pair in references)
                {
                    if (string.Equals(pair.Key, full, StringComparison.OrdinalIgnoreCase)) return true;
                    if (full.StartsWith(pair.Key + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
            return false;
        }

        /// <summary>
        /// Deletes finished task folders that are older than the retention window and are not
        /// referenced by the clipboard or a running task.
        /// </summary>
        public int CleanupExpired(ISet<string> activeTransferIds)
        {
            var removed = 0;
            var cutoff = DateTime.UtcNow - Retention;
            List<string> folders;
            try
            {
                if (!Directory.Exists(IncomingRoot)) return 0;
                folders = Directory.GetDirectories(IncomingRoot).ToList();
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
                return 0;
            }

            foreach (var folder in folders)
            {
                try
                {
                    var name = Path.GetFileName(folder);
                    if (activeTransferIds != null && activeTransferIds.Contains(name)) continue;
                    var state = FileTransferTaskStore.Load(folder);
                    var last = state == null ? Directory.GetLastWriteTimeUtc(folder) : state.UpdatedUtc;
                    var finished = state == null || state.IsFinished;
                    if (!finished || last > cutoff) continue;
                    if (IsProtected(folder)) continue;
                    var top = TopLevelPathsOf(folder);
                    var referenced = false;
                    foreach (var path in top)
                    {
                        if (IsProtected(path))
                        {
                            referenced = true;
                            break;
                        }
                    }
                    if (referenced) continue;
                    Directory.Delete(folder, true);
                    removed++;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
                }
            }
            return removed;
        }

        /// <summary>Total bytes under a folder; used by the quota display and tests.</summary>
        public static long MeasureBytes(string folder)
        {
            if (string.IsNullOrWhiteSpace(folder) || !Directory.Exists(folder)) return 0;
            long total = 0;
            try
            {
                foreach (var file in Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories))
                {
                    try
                    {
                        total += new FileInfo(file).Length;
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
            }
            return total;
        }

        public long TotalBytes()
        {
            return MeasureBytes(RootDirectory);
        }

        /// <summary>
        /// Enforces the cache cap by deleting the least recently finished, unprotected task folders
        /// first. Returns the number of folders removed.
        /// </summary>
        public int EnforceQuota(ISet<string> activeTransferIds)
        {
            if (!Directory.Exists(IncomingRoot)) return 0;
            var total = TotalBytes();
            if (total <= MaximumBytes) return 0;

            var candidates = new List<KeyValuePair<string, DateTime>>();
            foreach (var folder in Directory.GetDirectories(IncomingRoot))
            {
                var name = Path.GetFileName(folder);
                if (activeTransferIds != null && activeTransferIds.Contains(name)) continue;
                if (IsProtected(folder)) continue;
                var state = FileTransferTaskStore.Load(folder);
                if (state != null && !state.IsFinished) continue;
                candidates.Add(new KeyValuePair<string, DateTime>(folder,
                    state == null ? Directory.GetLastWriteTimeUtc(folder) : state.UpdatedUtc));
            }
            candidates.Sort(delegate(KeyValuePair<string, DateTime> left, KeyValuePair<string, DateTime> right)
            {
                return left.Value.CompareTo(right.Value);
            });

            var removed = 0;
            foreach (var candidate in candidates)
            {
                if (total <= MaximumBytes) break;
                try
                {
                    var bytes = MeasureBytes(candidate.Key);
                    Directory.Delete(candidate.Key, true);
                    total -= bytes;
                    removed++;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
                }
            }
            return removed;
        }

        /// <summary>The paths to place on the clipboard for a finished task.</summary>
        public List<string> TopLevelPathsOf(string taskFolder)
        {
            var result = new List<string>();
            if (string.IsNullOrWhiteSpace(taskFolder) || !Directory.Exists(taskFolder)) return result;
            var state = FileTransferTaskStore.Load(taskFolder);
            if (state != null && state.PublishPaths.Count > 0)
            {
                foreach (var path in state.PublishPaths)
                {
                    if (Directory.Exists(path) || File.Exists(path)) result.Add(path);
                }
                return result;
            }
            try
            {
                result.AddRange(Directory.GetFileSystemEntries(taskFolder).Where(path =>
                    !string.Equals(Path.GetFileName(path), StateFileName, StringComparison.OrdinalIgnoreCase)));
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
            }
            return result;
        }

        /// <summary>
        /// Removes every finished, unprotected transfer. Used by the explicit "Clear cache" command;
        /// running transfers and paths still on the clipboard are kept.
        /// </summary>
        public int ClearFinished(ISet<string> activeTransferIds)
        {
            var removed = 0;
            if (!Directory.Exists(IncomingRoot)) return 0;
            foreach (var folder in Directory.GetDirectories(IncomingRoot).ToList())
            {
                var name = Path.GetFileName(folder);
                if (activeTransferIds != null && activeTransferIds.Contains(name)) continue;
                var state = FileTransferTaskStore.Load(folder);
                if (state != null && !state.IsFinished) continue;
                if (IsProtected(folder) || IsProtectedByTopLevel(folder)) continue;
                try
                {
                    Directory.Delete(folder, true);
                    removed++;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
                }
            }
            return removed;
        }

        public int Clear()
        {
            var removed = 0;
            if (!Directory.Exists(IncomingRoot)) return 0;
            foreach (var folder in Directory.GetDirectories(IncomingRoot).ToList())
            {
                if (IsProtected(folder) || IsProtectedByTopLevel(folder)) continue;
                try
                {
                    Directory.Delete(folder, true);
                    removed++;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is DirectoryNotFoundException)) throw;
                }
            }
            return removed;
        }

        private bool IsProtectedByTopLevel(string folder)
        {
            var top = TopLevelPathsOf(folder);
            foreach (var path in top)
            {
                if (IsProtected(path)) return true;
            }
            return false;
        }
    }
}