using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Clipman
{
    internal sealed class FileTransferCutOutcome
    {
        public bool Succeeded { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }
        public List<string> TrashedPaths { get; set; }

        public FileTransferCutOutcome()
        {
            Reason = string.Empty;
            Message = string.Empty;
            TrashedPaths = new List<string>();
        }
    }

    internal sealed class FileTransferCutConfirmEntry
    {
        public int EntryIndex { get; set; }
        public string Sha256 { get; set; }
        public long Size { get; set; }

        public FileTransferCutConfirmEntry()
        {
            Sha256 = string.Empty;
        }

        public IDictionary<string, object> ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["entry_index"] = EntryIndex;
            map["sha256"] = Sha256 ?? string.Empty;
            map["size"] = Size;
            return map;
        }

        public static FileTransferCutConfirmEntry FromJson(IDictionary<string, object> source)
        {
            var entry = new FileTransferCutConfirmEntry();
            entry.EntryIndex = FileTransferJson.GetInt(source, "entry_index", -1);
            entry.Sha256 = FileTransferJson.GetString(source, "sha256", string.Empty);
            entry.Size = FileTransferJson.GetLong(source, "size", -1);
            return entry;
        }
    }

    /// <summary>
    /// FILE_CLIP_CUT_CONFIRM (frame 28): the receiver's receipt that every file of a Cut clip passed
    /// its whole-file digest and sits in the cache. The sender deletes sources only after validating it.
    /// </summary>
    internal sealed class FileTransferCutConfirm
    {
        public string Protocol { get; set; }
        public string ClipId { get; set; }
        public bool Confirmed { get; set; }
        public List<FileTransferCutConfirmEntry> Entries { get; set; }
        public string Reason { get; set; }
        public string Message { get; set; }

        public FileTransferCutConfirm()
        {
            Protocol = FileTransferProtocol.ProtocolIdV3;
            ClipId = string.Empty;
            Entries = new List<FileTransferCutConfirmEntry>();
            Reason = string.Empty;
            Message = string.Empty;
        }

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["protocol"] = Protocol;
            map["clip_id"] = ClipId;
            map["confirmed"] = Confirmed;
            var entries = new List<object>(Entries.Count);
            for (var index = 0; index < Entries.Count; index++) entries.Add(Entries[index].ToJson());
            map["entries"] = entries;
            if (!string.IsNullOrEmpty(Reason)) map["reason"] = Reason;
            if (!string.IsNullOrEmpty(Message)) map["message"] = Message;
            return FileTransferJson.Write(map);
        }

        public static FileTransferCutConfirm FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var confirm = new FileTransferCutConfirm();
                confirm.Protocol = FileTransferJson.GetString(source, "protocol", string.Empty);
                confirm.ClipId = FileTransferJson.GetString(source, "clip_id", string.Empty);
                confirm.Confirmed = FileTransferJson.GetBool(source, "confirmed", false);
                confirm.Reason = FileTransferJson.GetString(source, "reason", string.Empty);
                confirm.Message = FileTransferJson.GetString(source, "message", string.Empty);
                var entries = FileTransferJson.GetArray(source, "entries");
                for (var index = 0; index < entries.Count; index++)
                {
                    var item = entries[index] as IDictionary<string, object>;
                    if (item == null)
                    {
                        error = "entries_invalid";
                        return null;
                    }
                    confirm.Entries.Add(FileTransferCutConfirmEntry.FromJson(item));
                }
                return confirm;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }

    /// <summary>
    /// Two-phase Cut semantics for file-transfer/3 on Windows (ADR-0009): after the receiver's
    /// verified receipt every source is re-checked, then moved to the Recycle Bin through a durable
    /// journal. Any failure restores the files already moved; rollback failures are journaled per file.
    /// </summary>
    internal sealed class FileTransferCutJournal
    {
        public sealed class Entry
        {
            public int EntryIndex { get; set; }
            public string OriginalPath { get; set; }
            public string TrashedPath { get; set; }
            public string Sha256 { get; set; }
            public long Size { get; set; }
            public string State { get; set; }
            public string Message { get; set; }

            public Entry()
            {
                OriginalPath = string.Empty;
                TrashedPath = string.Empty;
                Sha256 = string.Empty;
                State = "pending";
                Message = string.Empty;
            }
        }

        public sealed class Cut
        {
            public string ClipId { get; set; }
            public string State { get; set; }
            public string Reason { get; set; }
            public string Message { get; set; }
            public long CreatedUnixMs { get; set; }
            public long UpdatedUnixMs { get; set; }
            public List<Entry> Entries { get; set; }

            public Cut()
            {
                ClipId = string.Empty;
                State = "pending";
                Reason = string.Empty;
                Message = string.Empty;
                Entries = new List<Entry>();
            }
        }

        public const int MaximumRecords = 200;
        private readonly object sync = new object();
        private readonly string filePath;
        private readonly List<Cut> cuts = new List<Cut>();
        private readonly Func<string, string> trashHandler;
        private readonly Action<string, string> restoreHandler;

        public FileTransferCutJournal(string path)
            : this(path, null, null)
        {
        }

        public FileTransferCutJournal(string path, Func<string, string> trash, Action<string, string> restore)
        {
            if (string.IsNullOrWhiteSpace(path)) throw new ArgumentException("A Cut journal path is required.", "path");
            filePath = path;
            trashHandler = trash;
            restoreHandler = restore;
            Load();
            ReconcileInterrupted();
        }

        public Cut Find(string clipId)
        {
            if (string.IsNullOrEmpty(clipId)) return null;
            lock (sync)
            {
                for (var index = cuts.Count - 1; index >= 0; index--)
                {
                    if (string.Equals(cuts[index].ClipId, clipId, StringComparison.OrdinalIgnoreCase)) return cuts[index];
                }
                return null;
            }
        }

        public List<Cut> AllCuts()
        {
            lock (sync)
            {
                return new List<Cut>(cuts);
            }
        }

        /// <summary>
        /// A crash between the Recycle Bin move and the journal update leaves an entry marked
        /// "trashing". On startup it becomes "pending" or "unknown" so the person can look, never deleted.
        /// </summary>
        private void ReconcileInterrupted()
        {
            lock (sync)
            {
                var changed = false;
                for (var cutIndex = 0; cutIndex < cuts.Count; cutIndex++)
                {
                    var cut = cuts[cutIndex];
                    if (!string.Equals(cut.State, "trashing", StringComparison.Ordinal)) continue;
                    for (var entryIndex = 0; entryIndex < cut.Entries.Count; entryIndex++)
                    {
                        var entry = cut.Entries[entryIndex];
                        if (!string.Equals(entry.State, "trashing", StringComparison.Ordinal)) continue;
                        if (File.Exists(entry.OriginalPath))
                        {
                            entry.State = "pending";
                        }
                        else
                        {
                            entry.State = "unknown";
                            entry.Message = "Paxclip stopped while moving this file to the Recycle Bin; check the Recycle Bin for it.";
                        }
                        changed = true;
                    }
                    cut.State = "interrupted";
                    changed = true;
                }
                if (changed) SaveLocked();
            }
        }

        public FileTransferCutOutcome PerformCut(string clipId, FileTransferClipMeta meta,
            IDictionary<int, string> sources, FileTransferCutConfirm confirmation)
        {
            return PerformCut(clipId, meta, sources, confirmation, trashHandler, restoreHandler,
                FileTransferProtocol.NowUnixMs());
        }

        /// <summary>
        /// Validates the receiver's receipt, verifies every source file is unchanged, then moves each
        /// source into the Recycle Bin. Any failure restores the files already moved.
        /// </summary>
        public FileTransferCutOutcome PerformCut(string clipId, FileTransferClipMeta meta,
            IDictionary<int, string> sources, FileTransferCutConfirm confirmation,
            Func<string, string> trash, Action<string, string> restore, long nowUnixMs)
        {
            if (confirmation == null ||
                !string.Equals(confirmation.Protocol, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal))
            {
                return new FileTransferCutOutcome
                {
                    Succeeded = false,
                    Reason = "wrong_protocol",
                    Message = "The Cut receipt used an unknown protocol."
                };
            }
            if (!string.Equals(confirmation.ClipId, clipId, StringComparison.Ordinal) ||
                meta == null || !string.Equals(meta.ClipId, clipId, StringComparison.Ordinal))
            {
                return new FileTransferCutOutcome
                {
                    Succeeded = false,
                    Reason = "clip_mismatch",
                    Message = "The Cut receipt named a different clip."
                };
            }
            if (!meta.IsCut)
            {
                return new FileTransferCutOutcome
                {
                    Succeeded = false,
                    Reason = "cut_entries_mismatch",
                    Message = "This clip was not announced as a Cut."
                };
            }
            if (!confirmation.Confirmed)
            {
                var detail = !string.IsNullOrEmpty(confirmation.Message)
                    ? confirmation.Message
                    : (confirmation.Reason ?? string.Empty);
                return RecordImmediateFailure(clipId, meta, sources, "cut_not_confirmed",
                    detail.Length == 0
                        ? "The receiver did not confirm this Cut."
                        : "The receiver did not confirm this Cut: " + detail,
                    nowUnixMs);
            }
            if (confirmation.Entries.Count != meta.Files.Count)
            {
                return new FileTransferCutOutcome
                {
                    Succeeded = false,
                    Reason = "cut_entries_mismatch",
                    Message = "The Cut receipt did not list every file."
                };
            }

            // Phase 1: verify every source still matches what the receiver confirmed before any move.
            var verified = new List<Entry>();
            for (var index = 0; index < meta.Files.Count; index++)
            {
                var file = meta.Files[index];
                var receipt = confirmation.Entries[index];
                string path = null;
                if (sources != null) sources.TryGetValue(index, out path);
                if (receipt.EntryIndex != index ||
                    !FileTransferProtocol.IsSha256Hex(receipt.Sha256) ||
                    receipt.Size != file.Size ||
                    string.IsNullOrEmpty(path))
                {
                    return RecordImmediateFailure(clipId, meta, sources, "cut_entries_mismatch",
                        "The Cut receipt did not match the announced file list.", nowUnixMs);
                }
                try
                {
                    if (!File.Exists(path) || Directory.Exists(path))
                    {
                        return RecordImmediateFailure(clipId, meta, sources, "cut_source_changed",
                            "A source file changed or disappeared before this Cut completed. Nothing was deleted.",
                            nowUnixMs);
                    }
                    var info = new FileInfo(path);
                    long bytesRead;
                    var digest = FileTransferHashing.HashFileHex(path, out bytesRead);
                    if (info.Length != file.Size || bytesRead != file.Size)
                    {
                        return RecordImmediateFailure(clipId, meta, sources, "cut_source_changed",
                            "A source file changed or disappeared before this Cut completed. Nothing was deleted.",
                            nowUnixMs);
                    }
                    if (!string.Equals(digest, receipt.Sha256, StringComparison.Ordinal) ||
                        (file.HasHash && !string.Equals(digest, file.Sha256, StringComparison.Ordinal)))
                    {
                        return RecordImmediateFailure(clipId, meta, sources, "cut_digest_mismatch",
                            "The receiver's verified copy did not match the source file, so nothing was deleted.",
                            nowUnixMs);
                    }
                    var entry = new Entry();
                    entry.EntryIndex = index;
                    entry.OriginalPath = path;
                    entry.Sha256 = digest;
                    entry.Size = file.Size;
                    entry.State = "pending";
                    verified.Add(entry);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    return RecordImmediateFailure(clipId, meta, sources, "cut_source_changed",
                        "A source file changed or disappeared before this Cut completed. Nothing was deleted.",
                        nowUnixMs);
                }
            }

            // Phase 2: move each file to the Recycle Bin, journalling before and after every move.
            var cut = new Cut();
            cut.ClipId = clipId;
            cut.State = "trashing";
            cut.CreatedUnixMs = nowUnixMs;
            cut.UpdatedUnixMs = nowUnixMs;
            cut.Entries = verified;
            Store(cut);

            var moveToTrash = trash ?? DefaultTrash;
            var restoreFile = restore ?? DefaultRestore;
            for (var index = 0; index < cut.Entries.Count; index++)
            {
                cut.Entries[index].State = "trashing";
                cut.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                Store(cut);
                try
                {
                    var trashed = moveToTrash(cut.Entries[index].OriginalPath) ?? string.Empty;
                    cut.Entries[index].TrashedPath = trashed;
                    cut.Entries[index].State = "trashed";
                    cut.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                    Store(cut);
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException ||
                          ex is System.ComponentModel.Win32Exception || ex is InvalidOperationException))
                    {
                        throw;
                    }
                    cut.Entries[index].State = "failed";
                    cut.Entries[index].Message = ex.Message;
                    cut.Reason = "cut_trash_failed";
                    cut.Message = "Paxclip could not move a source file to the Recycle Bin.";
                    cut.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                    var rollbackFailed = RollbackLocked(cut, restoreFile);
                    if (rollbackFailed)
                    {
                        cut.Reason = "cut_rollback_failed";
                        cut.Message = "Paxclip could not move a source file to the Recycle Bin and could not restore every file it had already moved. Check the journal.";
                        cut.State = "failed";
                    }
                    else
                    {
                        cut.State = "rolled_back";
                    }
                    Store(cut);
                    return new FileTransferCutOutcome
                    {
                        Succeeded = false,
                        Reason = cut.Reason,
                        Message = cut.Message
                    };
                }
            }
            cut.State = "completed";
            cut.Reason = string.Empty;
            cut.Message = string.Empty;
            cut.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
            Store(cut);
            var outcome = new FileTransferCutOutcome { Succeeded = true };
            for (var index = 0; index < cut.Entries.Count; index++) outcome.TrashedPaths.Add(cut.Entries[index].TrashedPath);
            return outcome;
        }

        /// <summary>Restores every entry already marked "trashed" in reverse order.</summary>
        private bool RollbackLocked(Cut cut, Action<string, string> restore)
        {
            var failed = false;
            for (var index = cut.Entries.Count - 1; index >= 0; index--)
            {
                if (!string.Equals(cut.Entries[index].State, "trashed", StringComparison.Ordinal)) continue;
                try
                {
                    restore(cut.Entries[index].TrashedPath, cut.Entries[index].OriginalPath);
                    cut.Entries[index].State = "restored";
                    cut.Entries[index].Message = string.Empty;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException ||
                          ex is System.ComponentModel.Win32Exception || ex is InvalidOperationException))
                    {
                        throw;
                    }
                    cut.Entries[index].State = "rollback_failed";
                    cut.Entries[index].Message = ex.Message;
                    failed = true;
                }
                cut.UpdatedUnixMs = FileTransferProtocol.NowUnixMs();
                Store(cut);
            }
            return failed;
        }

        private FileTransferCutOutcome RecordImmediateFailure(string clipId, FileTransferClipMeta meta,
            IDictionary<int, string> sources, string reason, string message, long nowUnixMs)
        {
            var cut = new Cut();
            cut.ClipId = clipId;
            cut.State = "failed";
            cut.Reason = reason;
            cut.Message = message;
            cut.CreatedUnixMs = nowUnixMs;
            cut.UpdatedUnixMs = nowUnixMs;
            for (var index = 0; index < meta.Files.Count; index++)
            {
                var file = meta.Files[index];
                string path = null;
                if (sources != null) sources.TryGetValue(index, out path);
                var entry = new Entry();
                entry.EntryIndex = index;
                entry.OriginalPath = path ?? string.Empty;
                entry.Sha256 = file.Sha256 ?? string.Empty;
                entry.Size = file.Size;
                entry.State = "failed";
                entry.Message = message;
                cut.Entries.Add(entry);
            }
            Store(cut);
            return new FileTransferCutOutcome { Succeeded = false, Reason = reason, Message = message };
        }

        private void Store(Cut cut)
        {
            lock (sync)
            {
                for (var index = cuts.Count - 1; index >= 0; index--)
                {
                    if (string.Equals(cuts[index].ClipId, cut.ClipId, StringComparison.OrdinalIgnoreCase))
                    {
                        cuts.RemoveAt(index);
                    }
                }
                cuts.Add(cut);
                if (cuts.Count > MaximumRecords) cuts.RemoveRange(0, cuts.Count - MaximumRecords);
                SaveLocked();
            }
        }

        private void Load()
        {
            lock (sync)
            {
                cuts.Clear();
                try
                {
                    if (!File.Exists(filePath)) return;
                    var root = FileTransferJson.ParseObject(File.ReadAllText(filePath, Encoding.UTF8));
                    var items = FileTransferJson.GetArray(root, "cuts");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var cut = new Cut();
                        cut.ClipId = FileTransferJson.GetString(item, "clip_id", string.Empty);
                        cut.State = FileTransferJson.GetString(item, "state", "pending");
                        cut.Reason = FileTransferJson.GetString(item, "reason", string.Empty);
                        cut.Message = FileTransferJson.GetString(item, "message", string.Empty);
                        cut.CreatedUnixMs = FileTransferJson.GetLong(item, "created_unix_ms", 0);
                        cut.UpdatedUnixMs = FileTransferJson.GetLong(item, "updated_unix_ms", cut.CreatedUnixMs);
                        var entries = FileTransferJson.GetArray(item, "entries");
                        for (var entryIndex = 0; entryIndex < entries.Count; entryIndex++)
                        {
                            var node = entries[entryIndex] as IDictionary<string, object>;
                            if (node == null) continue;
                            var entry = new Entry();
                            entry.EntryIndex = FileTransferJson.GetInt(node, "entry_index", -1);
                            entry.OriginalPath = FileTransferJson.GetString(node, "original_path", string.Empty);
                            entry.TrashedPath = FileTransferJson.GetString(node, "trashed_path", string.Empty);
                            entry.Sha256 = FileTransferJson.GetString(node, "sha256", string.Empty);
                            entry.Size = FileTransferJson.GetLong(node, "size", 0);
                            entry.State = FileTransferJson.GetString(node, "state", "pending");
                            entry.Message = FileTransferJson.GetString(node, "message", string.Empty);
                            cut.Entries.Add(entry);
                        }
                        if (!string.IsNullOrEmpty(cut.ClipId)) cuts.Add(cut);
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                    cuts.Clear();
                }
            }
        }

        private void SaveLocked()
        {
            try
            {
                var cutList = new List<object>(cuts.Count);
                for (var index = 0; index < cuts.Count; index++)
                {
                    var cut = cuts[index];
                    var map = FileTransferJson.NewObject();
                    map["clip_id"] = cut.ClipId;
                    map["state"] = cut.State;
                    map["reason"] = cut.Reason ?? string.Empty;
                    map["message"] = cut.Message ?? string.Empty;
                    map["created_unix_ms"] = cut.CreatedUnixMs;
                    map["updated_unix_ms"] = cut.UpdatedUnixMs;
                    var entries = new List<object>(cut.Entries.Count);
                    for (var entryIndex = 0; entryIndex < cut.Entries.Count; entryIndex++)
                    {
                        var entry = cut.Entries[entryIndex];
                        var node = FileTransferJson.NewObject();
                        node["entry_index"] = entry.EntryIndex;
                        node["original_path"] = entry.OriginalPath ?? string.Empty;
                        node["trashed_path"] = entry.TrashedPath ?? string.Empty;
                        node["sha256"] = entry.Sha256 ?? string.Empty;
                        node["size"] = entry.Size;
                        node["state"] = entry.State;
                        node["message"] = entry.Message ?? string.Empty;
                        entries.Add(node);
                    }
                    map["entries"] = entries;
                    cutList.Add(map);
                }
                var root = FileTransferJson.NewObject();
                root["version"] = 1;
                root["cuts"] = cutList;
                var directory = Path.GetDirectoryName(filePath);
                if (!string.IsNullOrEmpty(directory)) Directory.CreateDirectory(directory);
                var temporary = filePath + ".tmp";
                File.WriteAllText(temporary, FileTransferJson.Write(root), new UTF8Encoding(false));
                if (File.Exists(filePath)) File.Delete(filePath);
                File.Move(temporary, filePath);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
        }

        // ---- Windows Recycle Bin ----------------------------------------------------------

        private const uint FO_DELETE = 3;
        private const ushort FOF_SILENT = 0x0004;
        private const ushort FOF_NOCONFIRMATION = 0x0010;
        private const ushort FOF_ALLOWUNDO = 0x0040;
        private const ushort FOF_NOERRORUI = 0x0400;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct SHFILEOPSTRUCT
        {
            public IntPtr hwnd;
            public uint wFunc;
            [MarshalAs(UnmanagedType.LPWStr)] public string pFrom;
            [MarshalAs(UnmanagedType.LPWStr)] public string pTo;
            public ushort fFlags;
            [MarshalAs(UnmanagedType.Bool)] public bool fAnyOperationsAborted;
            public IntPtr hNameMappings;
            [MarshalAs(UnmanagedType.LPWStr)] public string lpszProgressTitle;
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")]
        private static extern int SHFileOperation(ref SHFILEOPSTRUCT operation);

        /// <summary>Sends one file to the Recycle Bin and reports where the recycled copy landed.</summary>
        internal static string DefaultTrash(string path)
        {
            if (!File.Exists(path)) throw new IOException("The source file no longer exists.");
            var before = DateTime.UtcNow;
            var operation = new SHFILEOPSTRUCT();
            operation.wFunc = FO_DELETE;
            operation.pFrom = Path.GetFullPath(path) + "\0\0";
            operation.fFlags = (ushort)(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI);
            var code = SHFileOperation(ref operation);
            if (code != 0 || operation.fAnyOperationsAborted)
            {
                throw new IOException("Windows could not move the file to the Recycle Bin (" + code + ").");
            }
            if (File.Exists(path))
            {
                throw new IOException("Windows did not move the file to the Recycle Bin.");
            }
            return FindRecycledPath(path, before);
        }

        internal static void DefaultRestore(string trashedPath, string originalPath)
        {
            if (string.IsNullOrEmpty(trashedPath) || !File.Exists(trashedPath))
            {
                throw new IOException("The recycled copy could not be found to restore it.");
            }
            if (File.Exists(originalPath))
            {
                throw new IOException("The original location already exists.");
            }
            File.Move(trashedPath, originalPath);
            var directory = Path.GetDirectoryName(trashedPath);
            var name = Path.GetFileName(trashedPath);
            if (!string.IsNullOrEmpty(directory) && name.StartsWith("$R", StringComparison.OrdinalIgnoreCase))
            {
                var index = Path.Combine(directory, "$I" + name.Substring(2));
                try { if (File.Exists(index)) File.Delete(index); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            }
        }

        private static string FindRecycledPath(string originalPath, DateTime notBeforeUtc)
        {
            try
            {
                var root = Path.GetPathRoot(Path.GetFullPath(originalPath));
                if (string.IsNullOrEmpty(root)) return string.Empty;
                var bin = Path.Combine(root, "$Recycle.Bin");
                if (!Directory.Exists(bin)) return string.Empty;
                var full = Path.GetFullPath(originalPath);
                foreach (var sid in Directory.GetDirectories(bin))
                {
                    string[] indexes;
                    try { indexes = Directory.GetFiles(sid, "$I*"); }
                    catch (Exception ex)
                    {
                        if (ex is IOException || ex is UnauthorizedAccessException) continue;
                        throw;
                    }
                    for (var index = 0; index < indexes.Length; index++)
                    {
                        try
                        {
                            if (File.GetLastWriteTimeUtc(indexes[index]) < notBeforeUtc.AddSeconds(-5)) continue;
                            if (!IndexPointsTo(indexes[index], full)) continue;
                            var data = Path.Combine(sid, "$R" + Path.GetFileName(indexes[index]).Substring(2));
                            if (File.Exists(data)) return data;
                        }
                        catch (Exception ex)
                        {
                            if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException || ex is ArgumentException ||
                      ex is NotSupportedException || ex is System.Security.SecurityException))
                {
                    throw;
                }
            }
            return string.Empty;
        }

        private static bool IndexPointsTo(string indexPath, string originalPath)
        {
            var bytes = File.ReadAllBytes(indexPath);
            if (bytes.Length <= 24) return false;
            // The Microsoft Windows recycle index header is 24 or 28 bytes; search the UTF-16 tail.
            var needle = Encoding.Unicode.GetBytes(originalPath);
            for (var offset = 16; offset + needle.Length + 2 <= bytes.Length; offset++)
            {
                if (bytes[offset + needle.Length] != 0 || bytes[offset + needle.Length + 1] != 0) continue;
                var match = true;
                for (var index = 0; index < needle.Length; index++)
                {
                    if (bytes[offset + index] != needle[index]) { match = false; break; }
                }
                if (match) return true;
            }
            return false;
        }
    }
}
