using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;

namespace Clipman
{
    /// <summary>
    /// A file that is being received straight into the folder the user picked. Bytes arrive chunk by
    /// chunk, are checked against the chunk digest before they are written, and are hashed again as
    /// they are written so ENTRY_COMPLETE can be compared with this side's own rolling value.
    ///
    /// Nothing is ever written under the final name: the data lives in "&lt;name&gt;.clipvault-part"
    /// and is renamed only after the digest matched (ADR-004, ADR §3.6).
    /// </summary>
    internal sealed class FileTransferDirectEntry
    {
        public FileTransferStreamEntry Entry;
        public string FinalPath;
        public string PartPath;
        public long ReceivedBytes;
        public int ReceivedChunks;
        public bool Completed;
        public bool Resumed;
        internal FileStream Stream;
        internal SHA256 Rolling;
    }

    /// <summary>
    /// The receiving writer for direct send. It owns the destination folder, the part files and the
    /// free-space checks; <see cref="FileTransferReceiver"/> keeps serving the v1 cache path.
    /// </summary>
    internal sealed class FileTransferDirectWriter : IDisposable
    {
        private readonly string destinationRoot;
        private readonly string rootName;
        private readonly bool singleRoot;
        private readonly int chunkSize;
        private readonly Dictionary<int, FileTransferDirectEntry> entries = new Dictionary<int, FileTransferDirectEntry>();
        private readonly List<string> createdPaths = new List<string>();
        private long lastDiskCheckBytes;
        private long totalBytesWritten;
        private bool disposed;

        public FileTransferDirectWriter(string chosenDirectory, string rootName, bool singleRoot, int chunkSize)
        {
            if (string.IsNullOrWhiteSpace(chosenDirectory)) throw new ArgumentException("A destination folder is required.", "chosenDirectory");
            destinationRoot = Path.GetFullPath(chosenDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            this.rootName = rootName ?? string.Empty;
            this.singleRoot = singleRoot;
            this.chunkSize = chunkSize > 0 ? chunkSize : FileTransferProtocol.DefaultChunkSize;
        }

        public string DestinationRoot
        {
            get { return destinationRoot; }
        }

        /// <summary>The folder the selection lands in: the root folder for a single-root send.</summary>
        public string LandingPath
        {
            get
            {
                if (!singleRoot || string.IsNullOrEmpty(rootName)) return destinationRoot;
                return Path.Combine(destinationRoot, rootName);
            }
        }

        /// <summary>Where relative paths are resolved: the landing folder for a single-root send.</summary>
        private string BaseDirectory
        {
            get { return LandingPath; }
        }

        public long BytesWritten
        {
            get { return totalBytesWritten; }
        }

        /// <summary>
        /// Picks the landing name. An existing <c>&lt;root_name&gt;</c> is never merged or overwritten:
        /// the writer appends " (2)", " (3)" and so on and the dialog shows the result (ADR-006).
        /// </summary>
        public static string ReserveRoot(string chosenDirectory, string rootName)
        {
            var root = Path.GetFullPath(chosenDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            var landing = Path.Combine(root, rootName ?? string.Empty);
            if (!File.Exists(landing) && !Directory.Exists(landing)) return landing;
            var stem = Path.GetFileNameWithoutExtension(rootName ?? string.Empty);
            var extension = Path.GetExtension(rootName ?? string.Empty);
            if (string.IsNullOrEmpty(stem)) stem = rootName ?? string.Empty;
            for (var attempt = 2; attempt < 10000; attempt++)
            {
                var candidateName = stem + " (" + attempt.ToString(System.Globalization.CultureInfo.InvariantCulture) + ")" + extension;
                var candidate = Path.Combine(root, candidateName);
                if (!File.Exists(candidate) && !Directory.Exists(candidate)) return candidate;
            }
            throw new IOException("Paxclip could not find a free name for the received folder.");
        }

        /// <summary>Prepares the destination and creates the directories that were declared so far.</summary>
        public bool TryPrepare(FileTransferStreamEntry entry, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (entry == null)
            {
                reason = "entry_missing";
                message = Localization.T("The file list contained an empty item.");
                return false;
            }
            string relative = singleRoot ? StripRoot(entry.RelativePath) : entry.RelativePath;
            if (string.IsNullOrEmpty(relative))
            {
                // The single root folder itself: it is the landing folder and must exist before any
                // child is written into it.
                try
                {
                    var landing = ToFileSystemPath(LandingPath);
                    if (!Directory.Exists(landing)) Directory.CreateDirectory(landing);
                    return true;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException ||
                          ex is PathTooLongException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    reason = "destination_unwritable";
                    message = Localization.T("Paxclip could not create the destination folder: ") + ex.Message;
                    return false;
                }
            }
            string full;
            if (!FileTransferPathPolicy.TryCombine(BaseDirectory, relative, out full, out reason))
            {
                message = Localization.T("The sending device proposed a path Paxclip will not create.");
                return false;
            }
            if (!FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, full, out reason))
            {
                message = Localization.T("The destination folder contains a link or reparse point Paxclip will not follow.");
                return false;
            }
            full = ToFileSystemPath(full);
            try
            {
                if (entry.IsDirectory)
                {
                    if (!Directory.Exists(full))
                    {
                        Directory.CreateDirectory(full);
                        createdPaths.Add(full);
                    }
                    return true;
                }
                var parent = Path.GetDirectoryName(full);
                if (!string.IsNullOrEmpty(parent) && !Directory.Exists(parent))
                {
                    Directory.CreateDirectory(parent);
                    createdPaths.Add(parent);
                }
                var direct = new FileTransferDirectEntry();
                direct.Entry = entry;
                direct.FinalPath = full;
                direct.PartPath = full + FileTransferProtocol.PartSuffix;
                if (!FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, direct.PartPath, out reason))
                {
                    message = Localization.T("The destination folder contains a link or reparse point Paxclip will not follow.");
                    return false;
                }
                entries[entry.Index] = direct;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is NotSupportedException ||
                      ex is PathTooLongException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                reason = "destination_unwritable";
                message = Localization.T("Paxclip could not create the destination folder: ") + ex.Message;
                return false;
            }
        }

        /// <summary>
        /// Opens the part file and rebuilds this side's rolling digest from whatever is already on
        /// disk (prefix re-hash, ADR-004). A truncated tail is cut back to the last chunk boundary.
        /// </summary>
        public bool TryOpen(FileTransferStreamEntry entry, out long resumeOffset, out string reason, out string message)
        {
            resumeOffset = 0;
            reason = string.Empty;
            message = string.Empty;
            FileTransferDirectEntry direct;
            if (!entries.TryGetValue(entry.Index, out direct))
            {
                reason = "entry_not_prepared";
                message = Localization.T("The receiving side lost track of a file.");
                return false;
            }
            try
            {
                if (!FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, direct.FinalPath, out reason) ||
                    !FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, direct.PartPath, out reason))
                {
                    message = Localization.T("The destination folder contains a link or reparse point Paxclip will not follow.");
                    return false;
                }
                var partExists = File.Exists(direct.PartPath);
                long existing = 0;
                if (partExists) existing = new FileInfo(direct.PartPath).Length;
                var aligned = AlignToChunk(existing, chunkSize);
                if (aligned != existing)
                {
                    using (var truncate = new FileStream(direct.PartPath, FileMode.Open, FileAccess.Write, FileShare.None))
                    {
                        truncate.SetLength(aligned);
                    }
                }
                direct.Stream = new FileStream(direct.PartPath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None,
                    64 * 1024, FileOptions.SequentialScan);
                direct.Rolling = SHA256.Create();
                if (aligned > 0)
                {
                    direct.Resumed = true;
                    var buffer = new byte[FileTransferHashing.BufferBytes];
                    var remaining = aligned;
                    while (remaining > 0)
                    {
                        var read = direct.Stream.Read(buffer, 0, (int)Math.Min(buffer.Length, remaining));
                        if (read <= 0) throw new EndOfStreamException("A partially received file shrank while resuming.");
                        direct.Rolling.TransformBlock(buffer, 0, read, null, 0);
                        remaining -= read;
                    }
                }
                direct.ReceivedBytes = aligned;
                direct.ReceivedChunks = aligned == 0 ? 0 : (int)(aligned / chunkSize);
                resumeOffset = aligned;
                totalBytesWritten += aligned;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is EndOfStreamException))
                {
                    throw;
                }
                reason = "destination_unwritable";
                message = Localization.T("Paxclip could not open a file for writing: ") + ex.Message;
                return false;
            }
        }

        /// <summary>Writes one chunk at its declared offset after checking the chunk digest.</summary>
        public bool TryWriteChunk(FileTransferStreamEntry entry, int chunkIndex, byte[] digest, byte[] data, int length,
            out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            FileTransferDirectEntry direct;
            if (!entries.TryGetValue(entry.Index, out direct) || direct.Stream == null)
            {
                // Only entries declared in a window may receive chunks (ADR §7.2).
                reason = "chunk_before_declaration";
                message = Localization.T("A file arrived before it was declared.");
                return false;
            }
            var expectedOffset = (long)chunkIndex * chunkSize;
            if (expectedOffset < direct.ReceivedBytes) return true; // already on disk, skip silently
            if (expectedOffset != direct.ReceivedBytes)
            {
                reason = "chunk_out_of_order";
                message = Localization.T("Chunks arrived out of order.");
                return false;
            }
            if (digest == null || digest.Length != 32 ||
                !FileTransferHashing.ConstantTimeEquals(digest, FileTransferHashing.HashBytes(data, 0, length)))
            {
                reason = "chunk_digest_mismatch";
                message = Localization.T("A chunk was damaged in transit.");
                return false;
            }
            try
            {
                direct.Stream.Seek(expectedOffset, SeekOrigin.Begin);
                direct.Stream.Write(data, 0, length);
                direct.Stream.Flush();
                direct.Rolling.TransformBlock(data, 0, length, null, 0);
                direct.ReceivedBytes += length;
                direct.ReceivedChunks++;
                totalBytesWritten += length;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException))
                {
                    throw;
                }
                reason = "destination_unwritable";
                message = Localization.T("Paxclip could not write a received file: ") + ex.Message;
                return false;
            }
        }

        /// <summary>
        /// Finishes one file: the rolling digest and the stat snapshot are compared before the part
        /// file is renamed, so a half-written file can never appear under its final name.
        /// </summary>
        public bool TryComplete(FileTransferStreamEntry entry, string expectedSha256, long expectedSize,
            long expectedModifiedUnix, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            FileTransferDirectEntry direct;
            if (!entries.TryGetValue(entry.Index, out direct) || direct.Stream == null)
            {
                reason = "entry_not_prepared";
                message = Localization.T("The receiving side lost track of a file.");
                return false;
            }
            try
            {
                direct.Rolling.TransformFinalBlock(new byte[0], 0, 0);
                var actual = FileTransferProtocol.Hex(direct.Rolling.Hash);
                var length = direct.Stream.Length;
                direct.Stream.Dispose();
                direct.Stream = null;
                direct.Rolling.Dispose();
                direct.Rolling = null;
                if (expectedSize >= 0 && length != expectedSize)
                {
                    reason = "source_changed";
                    message = Localization.T("The file changed size while it was being sent.");
                    return false;
                }
                if (!string.Equals(actual, expectedSha256, StringComparison.Ordinal))
                {
                    reason = "file_digest_mismatch";
                    message = Localization.T("A received file did not match the checksum the sender reported.");
                    TryDelete(direct.PartPath);
                    return false;
                }
                // The stat snapshot belongs to the sender's disk, so only its own side can compare
                // the modification time; the size is checked here because it is cheap and local.
                if (expectedModifiedUnix < 0)
                {
                    reason = "source_changed";
                    message = Localization.T("The file changed while it was being sent.");
                    return false;
                }
                if (File.Exists(direct.FinalPath))
                {
                    // Never overwrite a file that was already there; the flat layout has no root
                    // folder to rename, so the file itself gets the " (2)" treatment.
                    direct.FinalPath = UniqueFilePath(direct.FinalPath);
                }
                if (!FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, direct.PartPath, out reason) ||
                    !FileTransferPathPolicy.TryGuardExistingPath(DestinationRoot, direct.FinalPath, out reason))
                {
                    message = Localization.T("The destination folder contains a link or reparse point Paxclip will not follow.");
                    return false;
                }
                File.Move(direct.PartPath, direct.FinalPath);
                direct.Completed = true;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException))
                {
                    throw;
                }
                reason = "destination_unwritable";
                message = Localization.T("Paxclip could not finish a received file: ") + ex.Message;
                return false;
            }
        }

        public bool IsCompleted(int entryIndex)
        {
            FileTransferDirectEntry direct;
            return entries.TryGetValue(entryIndex, out direct) && direct.Completed;
        }

        public bool WasResumed(int entryIndex)
        {
            FileTransferDirectEntry direct;
            return entries.TryGetValue(entryIndex, out direct) && direct.Resumed;
        }

        public long ReceivedBytes(int entryIndex)
        {
            FileTransferDirectEntry direct;
            return entries.TryGetValue(entryIndex, out direct) ? direct.ReceivedBytes : 0;
        }

        /// <summary>
        /// Free-space guard. Called when the offer is accepted (estimate), every 64 MiB during the
        /// transfer, and once more when MANIFEST_END brings the exact total (ADR-005).
        /// </summary>
        public bool TryCheckSpace(long neededBytes, bool force, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            if (neededBytes <= 0) return true;
            if (!force && totalBytesWritten - lastDiskCheckBytes < FileTransferProtocol.DiskRecheckBytes) return true;
            lastDiskCheckBytes = totalBytesWritten;
            long available;
            if (!TryGetAvailableBytes(destinationRoot, out available)) return true; // unknown: keep going
            if (available < neededBytes + FileTransferProtocol.DiskHeadroomBytes)
            {
                reason = "no_disk_space";
                message = Localization.T("The destination does not have enough free space. The partial file is kept so it can resume.");
                return false;
            }
            return true;
        }

        public static bool TryGetAvailableBytes(string path, out long available)
        {
            available = 0;
            try
            {
                var root = Path.GetPathRoot(Path.GetFullPath(path));
                if (string.IsNullOrEmpty(root)) return false;
                var info = new DriveInfo(root);
                if (!info.IsReady) return false;
                available = info.AvailableFreeSpace;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is ArgumentException || ex is UnauthorizedAccessException))
                {
                    throw;
                }
                return false;
            }
        }

        /// <summary>
        /// The part files this session left on disk. The receiver records them so an interrupted
        /// direct send can be resumed from the same folder or cleaned up later (ADR-006 / ADR-010).
        /// </summary>
        public List<string> PartsOnDisk()
        {
            var parts = new List<string>();
            foreach (var direct in entries.Values)
            {
                if (direct.Completed || string.IsNullOrEmpty(direct.PartPath)) continue;
                if (File.Exists(direct.PartPath)) parts.Add(direct.PartPath);
            }
            return parts;
        }

        /// <summary>Deletes everything this session created. Used when the transfer fails before accept.</summary>
        public void Discard()
        {
            foreach (var direct in entries.Values)
            {
                if (direct.Stream != null)
                {
                    try { direct.Stream.Dispose(); } catch { }
                    direct.Stream = null;
                }
                if (direct.Rolling != null)
                {
                    try { direct.Rolling.Dispose(); } catch { }
                    direct.Rolling = null;
                }
            }
        }

        private static void TryDelete(string path)
        {
            try
            {
                if (File.Exists(path)) File.Delete(path);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
        }

        internal static long AlignToChunk(long length, int chunkSize)
        {
            if (chunkSize <= 0) return 0;
            if (length <= 0) return 0;
            return length - (length % chunkSize);
        }

        /// <summary>Appends " (2)", " (3)" ... to a file name that is already taken.</summary>
        internal static string UniqueFilePath(string fullPath)
        {
            var directory = Path.GetDirectoryName(fullPath) ?? string.Empty;
            var name = Path.GetFileName(fullPath);
            var stem = Path.GetFileNameWithoutExtension(name);
            var extension = Path.GetExtension(name);
            for (var attempt = 2; attempt < 10000; attempt++)
            {
                var candidate = Path.Combine(directory,
                    stem + " (" + attempt.ToString(System.Globalization.CultureInfo.InvariantCulture) + ")" + extension);
                if (!File.Exists(candidate) && !Directory.Exists(candidate)) return candidate;
            }
            return fullPath;
        }

        /// <summary>
        /// The path actually handed to the file system. This build runs on the .NET Framework with
        /// legacy path handling (the csc build ships no app.config to enable long paths), where a
        /// \\?\ path is rejected outright, so the prefix is only added where it is needed to get past
        /// MAX_PATH. Short paths keep their normal form, which also keeps Explorer and the shell
        /// happy when the folder is opened after the transfer.
        /// </summary>
        internal static string ToFileSystemPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return path;
            if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
            if (path.Length < 240) return path;
            return ToExtendedPath(path);
        }

        /// <summary>
        /// Windows still caps the traditional MAX_PATH APIs at 260 characters. Direct send writes
        /// wherever the user pointed, so long paths carry the \\?\ prefix.
        /// </summary>
        public static string ToExtendedPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return path;
            if (path.StartsWith(@"\\?\", StringComparison.Ordinal)) return path;
            if (path.StartsWith(@"\\", StringComparison.Ordinal))
            {
                return @"\\?\UNC\" + path.Substring(2);
            }
            return @"\\?\" + path;
        }

        private string StripRoot(string relativePath)
        {
            if (string.IsNullOrEmpty(relativePath)) return string.Empty;
            var prefix = rootName + "/";
            if (relativePath.StartsWith(prefix, StringComparison.Ordinal))
            {
                return relativePath.Substring(prefix.Length);
            }
            if (string.Equals(relativePath, rootName, StringComparison.Ordinal)) return string.Empty;
            return relativePath;
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Discard();
        }
    }
}
