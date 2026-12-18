using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>One file announced by FILE_CLIP_META (frame 26) in file-transfer/3.</summary>
    internal sealed class FileTransferClipFile
    {
        public int EntryIndex { get; set; }
        public string RelativeName { get; set; }
        public string Extension { get; set; }
        public string MimeType { get; set; }
        public long Size { get; set; }
        public long ModifiedUnixMs { get; set; }
        /// <summary>Filled in for a small file; empty when the size policy deferred the read (ADR-0004).</summary>
        public string Sha256 { get; set; }

        public FileTransferClipFile()
        {
            RelativeName = string.Empty;
            Extension = string.Empty;
            MimeType = string.Empty;
            Sha256 = string.Empty;
        }

        public bool HasHash
        {
            get { return !string.IsNullOrEmpty(Sha256); }
        }

        public IDictionary<string, object> ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["entry_index"] = EntryIndex;
            map["relative_name"] = RelativeName;
            map["extension"] = Extension;
            map["mime_type"] = MimeType;
            map["size"] = Size;
            map["modified_unix_ms"] = ModifiedUnixMs;
            map["sha256"] = Sha256 ?? string.Empty;
            return map;
        }

        public static FileTransferClipFile FromJson(IDictionary<string, object> source, out string error)
        {
            error = string.Empty;
            try
            {
                var file = new FileTransferClipFile();
                file.EntryIndex = FileTransferJson.GetInt(source, "entry_index", -1);
                file.RelativeName = FileTransferJson.RequireString(source, "relative_name", 1024);
                file.Extension = FileTransferJson.GetString(source, "extension", string.Empty);
                file.MimeType = FileTransferJson.GetString(source, "mime_type", string.Empty);
                file.Size = FileTransferJson.GetLong(source, "size", -1);
                file.ModifiedUnixMs = FileTransferJson.GetLong(source, "modified_unix_ms", 0);
                file.Sha256 = FileTransferJson.GetString(source, "sha256", string.Empty);
                return file;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }
    }

    /// <summary>
    /// The metadata-first announcement of a cross-device file clip (file-transfer/3, frame 26). It
    /// carries names and sizes only, never a local absolute path, and it is what the receiving side
    /// stores while a large clip waits for an explicit download. The rules below are the frozen
    /// contract in docs/file-transfer/12-file-transfer-3-contract-freeze.md.
    /// </summary>
    internal sealed class FileTransferClipMeta
    {
        public const string ModeAutoCache = "auto_cache";
        public const string ModeOnDemand = "on_demand";
        public const string ModeManual = "manual";
        public const int MaximumEntries = 20000;
        public const int MaximumNameLength = 1024;
        public const int MaximumExtensionLength = 32;
        public const int MaximumMimeTypeLength = 128;

        public string Protocol { get; set; }
        public string ClipId { get; set; }
        public string SourceDeviceId { get; set; }
        public long CreatedUnixMs { get; set; }
        public long ExpiresUnixMs { get; set; }
        public string TransferMode { get; set; }
        /// <summary>Optional since v3.1: "copy" (default when absent) or "cut" (ADR-0009).</summary>
        public string Operation { get; set; }
        public int TotalFiles { get; set; }
        public long TotalBytes { get; set; }
        public int ChunkSize { get; set; }
        public List<FileTransferClipFile> Files { get; set; }

        public FileTransferClipMeta()
        {
            Protocol = FileTransferProtocol.ProtocolIdV3;
            ClipId = string.Empty;
            SourceDeviceId = string.Empty;
            TransferMode = ModeOnDemand;
            Operation = FileTransferProtocol.OperationCopy;
            Files = new List<FileTransferClipFile>();
            ChunkSize = FileTransferProtocol.DefaultChunkSize;
        }

        public static bool IsKnownMode(string mode)
        {
            return string.Equals(mode, ModeAutoCache, StringComparison.Ordinal) ||
                   string.Equals(mode, ModeOnDemand, StringComparison.Ordinal) ||
                   string.Equals(mode, ModeManual, StringComparison.Ordinal);
        }

        public static bool IsKnownOperation(string operation)
        {
            return string.Equals(operation, FileTransferProtocol.OperationCopy, StringComparison.Ordinal) ||
                   string.Equals(operation, FileTransferProtocol.OperationCut, StringComparison.Ordinal);
        }

        public bool IsCut
        {
            get { return string.Equals(Operation, FileTransferProtocol.OperationCut, StringComparison.Ordinal); }
        }

        public bool IsExpired(long nowUnixMs)
        {
            return ExpiresUnixMs > 0 && nowUnixMs >= ExpiresUnixMs;
        }

        /// <summary>
        /// Canonical digest over the announced files. The receiver compares it with the value in the
        /// frame, so a modified table is rejected before any bytes move.
        /// </summary>
        public string ComputeDigest()
        {
            var builder = new StringBuilder();
            for (var index = 0; index < Files.Count; index++)
            {
                var file = Files[index];
                if (index > 0) builder.Append('\n');
                builder.Append(index.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(file.RelativeName ?? string.Empty).Append('\u001f');
                builder.Append(file.Extension ?? string.Empty).Append('\u001f');
                builder.Append(file.MimeType ?? string.Empty).Append('\u001f');
                builder.Append(file.Size.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(file.ModifiedUnixMs.ToString(CultureInfo.InvariantCulture)).Append('\u001f');
                builder.Append(file.Sha256 ?? string.Empty);
            }
            return FileTransferProtocol.Hex(FileTransferHashing.HashText(builder.ToString()));
        }

        public string ToJson()
        {
            var map = FileTransferJson.NewObject();
            map["protocol"] = Protocol;
            map["clip_id"] = ClipId;
            map["source_device_id"] = SourceDeviceId;
            map["created_unix_ms"] = CreatedUnixMs;
            map["expires_unix_ms"] = ExpiresUnixMs;
            map["transfer_mode"] = TransferMode;
            if (!string.Equals(Operation, FileTransferProtocol.OperationCopy, StringComparison.Ordinal))
            {
                map["operation"] = Operation;
            }
            map["total_files"] = TotalFiles;
            map["total_bytes"] = TotalBytes;
            map["chunk_size"] = ChunkSize;
            var files = new List<object>(Files.Count);
            for (var index = 0; index < Files.Count; index++)
            {
                files.Add(Files[index].ToJson());
            }
            map["files"] = files;
            map["meta_digest"] = ComputeDigest();
            return FileTransferJson.Write(map);
        }

        public static FileTransferClipMeta FromJson(string json, out string error)
        {
            error = string.Empty;
            try
            {
                var source = FileTransferJson.ParseObject(json);
                var meta = new FileTransferClipMeta();
                meta.Protocol = FileTransferJson.RequireString(source, "protocol", 32);
                if (!string.Equals(meta.Protocol, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal))
                {
                    error = "unsupported_protocol";
                    return null;
                }
                meta.ClipId = FileTransferJson.RequireString(source, "clip_id", 64);
                meta.SourceDeviceId = FileTransferJson.RequireString(source, "source_device_id", 200);
                meta.CreatedUnixMs = FileTransferJson.GetLong(source, "created_unix_ms", 0);
                meta.ExpiresUnixMs = FileTransferJson.GetLong(source, "expires_unix_ms", 0);
                meta.TransferMode = FileTransferJson.GetString(source, "transfer_mode", string.Empty);
                meta.Operation = FileTransferJson.GetString(source, "operation", FileTransferProtocol.OperationCopy);
                meta.TotalFiles = FileTransferJson.GetInt(source, "total_files", -1);
                meta.TotalBytes = FileTransferJson.GetLong(source, "total_bytes", -1);
                meta.ChunkSize = FileTransferJson.GetInt(source, "chunk_size", FileTransferProtocol.DefaultChunkSize);
                var files = FileTransferJson.GetArray(source, "files");
                for (var index = 0; index < files.Count; index++)
                {
                    var item = files[index] as IDictionary<string, object>;
                    if (item == null)
                    {
                        error = "file_not_an_object";
                        return null;
                    }
                    string itemError;
                    var file = FileTransferClipFile.FromJson(item, out itemError);
                    if (file == null)
                    {
                        error = "file_invalid: " + itemError;
                        return null;
                    }
                    meta.Files.Add(file);
                }
                var expected = FileTransferJson.GetString(source, "meta_digest", string.Empty);
                if (!string.IsNullOrEmpty(expected) &&
                    !string.Equals(expected, meta.ComputeDigest(), StringComparison.Ordinal))
                {
                    error = "meta_digest_mismatch";
                    return null;
                }
                return meta;
            }
            catch (InvalidDataException ex)
            {
                error = ex.Message;
                return null;
            }
        }

        /// <summary>
        /// Validates a received announcement. <paramref name="limits"/> bounds the entry count and the
        /// declared size; <paramref name="nowUnixMs"/> rejects an expired clip before it is stored.
        /// </summary>
        public bool TryValidate(FileTransferLimits limits, long nowUnixMs, out string reason, out string message)
        {
            reason = string.Empty;
            message = string.Empty;
            limits = limits ?? FileTransferLimits.Default();

            if (!string.Equals(Protocol, FileTransferProtocol.ProtocolIdV3, StringComparison.Ordinal))
            {
                reason = "wrong_protocol";
                message = Localization.T("This file list was not sent with the cross-device file clipboard protocol.");
                return false;
            }
            if (!IsClipId(ClipId))
            {
                reason = "clip_id_invalid";
                message = Localization.T("The clip identifier is not in the expected form.");
                return false;
            }
            if (!IsKnownMode(TransferMode))
            {
                reason = "mode_unknown";
                message = Localization.T("The sending device used a transfer mode this version does not know.");
                return false;
            }
            if (!IsKnownOperation(Operation))
            {
                reason = "operation_not_supported";
                message = Localization.T("The sending device used a file operation this version does not know.");
                return false;
            }
            if (ExpiresUnixMs > 0 && nowUnixMs >= ExpiresUnixMs)
            {
                reason = "clip_expired";
                message = Localization.T("This clip is past its lifetime and was not accepted.");
                return false;
            }
            if (Files.Count == 0)
            {
                reason = "files_empty";
                message = Localization.T("The clip did not announce any files.");
                return false;
            }
            if (Files.Count > Math.Min(MaximumEntries, limits.MaximumEntries))
            {
                reason = "too_many_files";
                message = Localization.T("This clip announces more files than Paxclip accepts at once.");
                return false;
            }
            if (TotalFiles != Files.Count)
            {
                reason = "files_mismatch";
                message = Localization.T("The announced file count does not match the file list.");
                return false;
            }
            if (TotalBytes < 0)
            {
                reason = "bytes_invalid";
                message = Localization.T("The announced clip size is not usable.");
                return false;
            }
            if (ChunkSize < FileTransferProtocol.MinimumChunkSize || ChunkSize > FileTransferProtocol.MaximumChunkSize)
            {
                reason = "chunk_size_invalid";
                message = Localization.T("The announced chunk size is outside the range this version accepts.");
                return false;
            }
            if (limits.MaximumTransferBytes > 0 && TotalBytes > limits.MaximumTransferBytes)
            {
                reason = "clip_too_large";
                message = Localization.T("This clip is larger than Paxclip can prepare at once.");
                return false;
            }

            var sum = 0L;
            for (var index = 0; index < Files.Count; index++)
            {
                var file = Files[index];
                if (file.EntryIndex != index)
                {
                    reason = "duplicate_entry_index";
                    message = Localization.T("The announced file indexes are not in ascending order.");
                    return false;
                }
                if (!TryValidateName(file.RelativeName, limits, out reason))
                {
                    message = Localization.T("A file name in the list is not safe to store.");
                    return false;
                }
                var expectedExtension = FileTransferFilter.ExtensionOf(file.RelativeName);
                if (!string.Equals(file.Extension ?? string.Empty, expectedExtension, StringComparison.Ordinal))
                {
                    reason = "extension_mismatch";
                    message = Localization.T("A declared extension does not match its file name.");
                    return false;
                }
                if (file.Extension != null && file.Extension.Length > MaximumExtensionLength)
                {
                    reason = "extension_invalid";
                    message = Localization.T("A declared extension is longer than Paxclip accepts.");
                    return false;
                }
                if (!string.IsNullOrEmpty(file.MimeType) &&
                    (file.MimeType.Length > MaximumMimeTypeLength || file.MimeType.IndexOf('/') <= 0))
                {
                    reason = "mime_invalid";
                    message = Localization.T("A declared file type is not usable.");
                    return false;
                }
                if (file.Size < 0)
                {
                    reason = "size_invalid";
                    message = Localization.T("A file in the list has an unusable size.");
                    return false;
                }
                if (limits.MaximumFileBytes > 0 && file.Size > limits.MaximumFileBytes)
                {
                    reason = "file_too_large";
                    message = Localization.T("A file in the list is larger than Paxclip accepts at once.");
                    return false;
                }
                if (file.HasHash && !FileTransferProtocol.IsSha256Hex(file.Sha256))
                {
                    reason = "sha_invalid";
                    message = Localization.T("A file digest in the list is not a SHA-256 value.");
                    return false;
                }
                // Auto cache promises a verified push, so every file must carry its digest.
                if (string.Equals(TransferMode, ModeAutoCache, StringComparison.Ordinal) && !file.HasHash)
                {
                    reason = "sha_missing";
                    message = Localization.T("An auto-cache clip must carry a digest for every file.");
                    return false;
                }
                sum += file.Size;
            }
            if (sum != TotalBytes)
            {
                reason = "bytes_mismatch";
                message = Localization.T("The announced clip size does not match the file list.");
                return false;
            }
            return true;
        }

        private static bool TryValidateName(string name, FileTransferLimits limits, out string reason)
        {
            reason = string.Empty;
            if (string.IsNullOrWhiteSpace(name) || name.Length > MaximumNameLength)
            {
                reason = "name_invalid";
                return false;
            }
            // A v3 announcement never carries a folder or a path: folders travel through Direct send.
            if (name.IndexOf('/') >= 0 || name.IndexOf('\\') >= 0 || name.IndexOf(':') >= 0)
            {
                reason = "name_not_flat";
                return false;
            }
            if (!FileTransferPathPolicy.TryValidateRelativePath(name, limits, out reason))
            {
                return false;
            }
            var trimmed = name.Trim();
            if (!string.Equals(trimmed, name, StringComparison.Ordinal))
            {
                reason = "name_not_trimmed";
                return false;
            }
            return true;
        }

        private static bool IsClipId(string value)
        {
            if (value == null || value.Length != 32) return false;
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

        /// <summary>Builds the announcement for a selection the policy classified as on-demand.</summary>
        public static FileTransferClipMeta FromSelection(string clipId, string sourceDeviceId, string mode,
            IList<FileTransferClipFile> files, int chunkSize, long createdUnixMs, long expiresUnixMs,
            string operation = FileTransferProtocol.OperationCopy)
        {
            var meta = new FileTransferClipMeta();
            meta.ClipId = clipId ?? string.Empty;
            meta.SourceDeviceId = sourceDeviceId ?? string.Empty;
            meta.TransferMode = IsKnownMode(mode) ? mode : ModeOnDemand;
            meta.Operation = string.Equals(operation, FileTransferProtocol.OperationCut, StringComparison.Ordinal)
                ? FileTransferProtocol.OperationCut
                : FileTransferProtocol.OperationCopy;
            meta.ChunkSize = chunkSize <= 0 ? FileTransferProtocol.DefaultChunkSize : chunkSize;
            meta.CreatedUnixMs = createdUnixMs;
            meta.ExpiresUnixMs = expiresUnixMs;
            var total = 0L;
            for (var index = 0; index < (files ?? new List<FileTransferClipFile>()).Count; index++)
            {
                var file = files[index];
                file.EntryIndex = index;
                meta.Files.Add(file);
                total += file.Size;
            }
            meta.TotalFiles = meta.Files.Count;
            meta.TotalBytes = total;
            return meta;
        }
    }
}