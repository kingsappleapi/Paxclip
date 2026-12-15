using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace Clipman
{
    /// <summary>
    /// How a selection is handled. "auto_cache" pushes the bytes now; "on_demand" announces metadata
    /// and waits for the receiver to ask for a file (ADR-0004, ADR §3.6).
    /// </summary>
    internal static class FileTransferModes
    {
        public const string Off = "off";
        public const string Small = "small";
        public const string Types = "types";

        public static string Normalize(string mode)
        {
            var value = (mode ?? string.Empty).Trim().ToLowerInvariant();
            if (value == Off) return Off;
            if (value == Types) return Types;
            return Small;
        }
    }

    internal static class FileTransferKinds
    {
        public const string Document = "document";
        public const string Image = "image";
        public const string Audio = "audio";
        public const string Video = "video";
        public const string Archive = "archive";
        public const string Code = "code";
        public const string Other = "other";

        private static readonly Dictionary<string, string> ByExtension = BuildTable();

        private static Dictionary<string, string> BuildTable()
        {
            var table = new Dictionary<string, string>(StringComparer.Ordinal);
            Add(table, Document, ".pdf", ".doc", ".docx", ".xls", ".xlsx", ".ppt", ".pptx", ".txt",
                ".md", ".rtf", ".odt", ".ods", ".odp", ".csv", ".epub", ".pages", ".numbers", ".keynote");
            Add(table, Image, ".png", ".jpg", ".jpeg", ".gif", ".bmp", ".webp", ".tif", ".tiff", ".heic", ".svg");
            Add(table, Audio, ".mp3", ".wav", ".flac", ".m4a", ".aac", ".ogg", ".opus", ".wma");
            Add(table, Video, ".mp4", ".mov", ".mkv", ".avi", ".webm", ".m4v", ".wmv");
            Add(table, Archive, ".zip", ".7z", ".rar", ".tar", ".gz", ".bz2", ".xz", ".tgz", ".iso");
            Add(table, Code, ".json", ".xml", ".yaml", ".yml", ".cs", ".js", ".ts", ".kt", ".py", ".go",
                ".swift", ".java", ".c", ".h", ".cpp", ".sh", ".ps1", ".html", ".css", ".sql", ".ini", ".toml");
            return table;
        }

        private static void Add(Dictionary<string, string> table, string kind, params string[] extensions)
        {
            for (var index = 0; index < extensions.Length; index++)
            {
                table[extensions[index]] = kind;
            }
        }

        public static string Of(string extension)
        {
            string kind;
            return ByExtension.TryGetValue((extension ?? string.Empty).ToLowerInvariant(), out kind) ? kind : Other;
        }
    }

    /// <summary>
    /// A conservative extension-to-MIME table for the announcement. Unknown types are declared as
    /// application/octet-stream rather than guessed, because the receiving side only shows it.
    /// </summary>
    internal static class FileTransferMime
    {
        public const string Fallback = "application/octet-stream";

        private static readonly Dictionary<string, string> Table = Build();

        private static Dictionary<string, string> Build()
        {
            var table = new Dictionary<string, string>(StringComparer.Ordinal);
            table[".pdf"] = "application/pdf";
            table[".txt"] = "text/plain";
            table[".md"] = "text/markdown";
            table[".csv"] = "text/csv";
            table[".json"] = "application/json";
            table[".xml"] = "application/xml";
            table[".html"] = "text/html";
            table[".png"] = "image/png";
            table[".jpg"] = "image/jpeg";
            table[".jpeg"] = "image/jpeg";
            table[".gif"] = "image/gif";
            table[".bmp"] = "image/bmp";
            table[".webp"] = "image/webp";
            table[".svg"] = "image/svg+xml";
            table[".mp3"] = "audio/mpeg";
            table[".wav"] = "audio/wav";
            table[".m4a"] = "audio/mp4";
            table[".mp4"] = "video/mp4";
            table[".mov"] = "video/quicktime";
            table[".mkv"] = "video/x-matroska";
            table[".webm"] = "video/webm";
            table[".zip"] = "application/zip";
            table[".7z"] = "application/x-7z-compressed";
            table[".tar"] = "application/x-tar";
            table[".gz"] = "application/gzip";
            table[".doc"] = "application/msword";
            table[".docx"] = "application/vnd.openxmlformats-officedocument.wordprocessingml.document";
            table[".xls"] = "application/vnd.ms-excel";
            table[".xlsx"] = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet";
            table[".ppt"] = "application/vnd.ms-powerpoint";
            table[".pptx"] = "application/vnd.openxmlformats-officedocument.presentationml.presentation";
            return table;
        }

        public static string TypeOf(string extension)
        {
            string type;
            if (!string.IsNullOrEmpty(extension) && Table.TryGetValue(extension.ToLowerInvariant(), out type)) return type;
            return Fallback;
        }
    }

    /// <summary>A single artefact the policy has to classify before anything is sent.</summary>
    internal sealed class FileTransferFilterRequest
    {
        public string Path { get; set; }
        public string SourceApplication { get; set; }
        public bool IsDirectory { get; set; }
        public bool IsReparsePoint { get; set; }
        public bool IsDevice { get; set; }
        public bool IsHidden { get; set; }
        public bool IsSystem { get; set; }
        public long Size { get; set; }

        public FileTransferFilterRequest()
        {
            Path = string.Empty;
            SourceApplication = string.Empty;
        }

        public string Name
        {
            get
            {
                if (string.IsNullOrEmpty(Path)) return string.Empty;
                try
                {
                    return System.IO.Path.GetFileName(Path.TrimEnd('/', '\\'));
                }
                catch (ArgumentException)
                {
                    return string.Empty;
                }
            }
        }

        public string Extension
        {
            get { return FileTransferFilter.ExtensionOf(Name); }
        }
    }

    internal sealed class FileTransferPolicyDecision
    {
        public bool Skipped { get; private set; }
        public string Mode { get; private set; }
        public string Reason { get; private set; }

        private FileTransferPolicyDecision(bool skipped, string mode, string reason)
        {
            Skipped = skipped;
            Mode = mode;
            Reason = reason;
        }

        public static FileTransferPolicyDecision Skip(string reason)
        {
            return new FileTransferPolicyDecision(true, string.Empty, reason);
        }

        public static FileTransferPolicyDecision Allow(string mode, string reason)
        {
            return new FileTransferPolicyDecision(false, mode, reason);
        }
    }

    /// <summary>
    /// The pre-transfer filter and size policy (ADR §3.6, frozen in
    /// docs/file-transfer/12-file-transfer-3-contract-freeze.md). The order of the checks is part of
    /// the contract: a folder or a link is refused before its attributes are examined, and a hidden
    /// or excluded file is refused before its extension or size can make it eligible.
    /// </summary>
    internal static class FileTransferFilter
    {
        public const string ReasonFolder = "skip_folder";
        public const string ReasonReparse = "skip_reparse";
        public const string ReasonSpecial = "skip_special";
        public const string ReasonHidden = "skip_hidden";
        public const string ReasonSystem = "skip_system";
        public const string ReasonExcludedDirectory = "skip_excluded_directory";
        public const string ReasonExtension = "skip_extension";
        public const string ReasonSourceApplication = "skip_source_app";
        public const string ReasonAutoCacheSmall = "auto_cache_small";
        public const string ReasonAutoCacheType = "auto_cache_type";
        public const string ReasonOnDemandLarge = "on_demand_large";
        public const string ReasonAutoCacheOff = "on_demand_policy_off";
        public const string ReasonOnDemandType = "on_demand_type";

        public static string[] DefaultBlacklist()
        {
            return new[]
            {
                ".key", ".pem", ".p12", ".pfx", ".kdbx", ".env", ".ppk", ".ovpn", ".tmp"
            };
        }

        public static FileTransferFilterRules DefaultRules()
        {
            return FileTransferFilterRules.Default();
        }

        /// <summary>Lower-case extension including the dot, or an empty string when there is none.</summary>
        public static string ExtensionOf(string name)
        {
            if (string.IsNullOrEmpty(name)) return string.Empty;
            var trimmed = name.TrimEnd(' ', '.');
            var dot = trimmed.LastIndexOf('.');
            if (dot < 0 || dot == trimmed.Length - 1) return string.Empty;
            return trimmed.Substring(dot).ToLowerInvariant();
        }

        public static FileTransferPolicyDecision Evaluate(FileTransferFilterRequest request, FileTransferFilterRules rules)
        {
            if (request == null) throw new ArgumentNullException("request");
            rules = rules ?? FileTransferFilterRules.Default();

            // 1. A folder, a link, or a special file never travels through the automatic clip.
            if (request.IsDirectory) return FileTransferPolicyDecision.Skip(ReasonFolder);
            if (request.IsReparsePoint) return FileTransferPolicyDecision.Skip(ReasonReparse);
            if (request.IsDevice) return FileTransferPolicyDecision.Skip(ReasonSpecial);

            // 2. Hidden and system artefacts are skipped by default.
            if (rules.SkipHidden && request.IsHidden) return FileTransferPolicyDecision.Skip(ReasonHidden);
            if (rules.SkipSystem && request.IsSystem) return FileTransferPolicyDecision.Skip(ReasonSystem);

            // 3. A folder the user excluded, or a file inside one of them.
            if (rules.IsInExcludedDirectory(request.Path)) return FileTransferPolicyDecision.Skip(ReasonExcludedDirectory);

            // 4. Apps the user asked Pacclip to ignore keep their copies on this machine.
            if (rules.IsExcludedApplication(request.SourceApplication)) return FileTransferPolicyDecision.Skip(ReasonSourceApplication);

            // 5. Known secret and key material never leaves the device automatically.
            if (rules.IsBlacklistedExtension(request.Extension)) return FileTransferPolicyDecision.Skip(ReasonExtension);

            // 6. Size and type decide whether the bytes move now or wait for a request.
            var mode = FileTransferModes.Normalize(rules.AutoCacheMode);
            if (mode == FileTransferModes.Off) return FileTransferPolicyDecision.Allow(FileTransferClipMeta.ModeOnDemand, ReasonAutoCacheOff);
            var size = request.Size < 0 ? 0 : request.Size;
            if (rules.AutoCacheMaxBytes > 0 && size > rules.AutoCacheMaxBytes)
            {
                return FileTransferPolicyDecision.Allow(FileTransferClipMeta.ModeOnDemand, ReasonOnDemandLarge);
            }
            if (mode == FileTransferModes.Types)
            {
                var kind = FileTransferKinds.Of(request.Extension);
                if (!rules.IsAutoCacheKind(kind))
                {
                    return FileTransferPolicyDecision.Allow(FileTransferClipMeta.ModeOnDemand, ReasonOnDemandType);
                }
                return FileTransferPolicyDecision.Allow(FileTransferClipMeta.ModeAutoCache, ReasonAutoCacheType);
            }
            return FileTransferPolicyDecision.Allow(FileTransferClipMeta.ModeAutoCache, ReasonAutoCacheSmall);
        }

        /// <summary>
        /// Classifies a whole selection: one oversized file makes the batch wait for requests, because
        /// the batch limit is the same number as the single-file limit (ADR §3.6).
        /// </summary>
        public static string ModeForSelection(IList<FileTransferFilterRequest> requests, FileTransferFilterRules rules)
        {
            rules = rules ?? FileTransferFilterRules.Default();
            var mode = FileTransferModes.Normalize(rules.AutoCacheMode);
            if (mode == FileTransferModes.Off) return FileTransferClipMeta.ModeOnDemand;
            var total = 0L;
            var anyOnDemand = false;
            foreach (var request in requests ?? new List<FileTransferFilterRequest>())
            {
                total += Math.Max(0, request.Size);
                var decision = Evaluate(request, rules);
                if (decision.Skipped) continue;
                if (string.Equals(decision.Mode, FileTransferClipMeta.ModeOnDemand, StringComparison.Ordinal))
                {
                    anyOnDemand = true;
                }
            }
            if (anyOnDemand) return FileTransferClipMeta.ModeOnDemand;
            if (rules.AutoCacheMaxBytes > 0 && total > rules.AutoCacheMaxBytes)
            {
                return FileTransferClipMeta.ModeOnDemand;
            }
            return FileTransferClipMeta.ModeAutoCache;
        }
    }

    /// <summary>The user-editable part of the filter. It is persisted in the settings file.</summary>
    internal sealed class FileTransferFilterRules
    {
        public const long DefaultAutoCacheMaxBytes = 20L * 1024L * 1024L;

        public string AutoCacheMode { get; set; }
        public long AutoCacheMaxBytes { get; set; }
        public bool SkipHidden { get; set; }
        public bool SkipSystem { get; set; }
        public List<string> ExtensionBlacklist { get; set; }
        public List<string> ExcludedDirectories { get; set; }
        public List<string> ExcludedApplications { get; set; }
        public List<string> AutoCacheKinds { get; set; }

        public FileTransferFilterRules()
        {
            AutoCacheMode = FileTransferModes.Small;
            AutoCacheMaxBytes = DefaultAutoCacheMaxBytes;
            SkipHidden = true;
            SkipSystem = true;
            ExtensionBlacklist = new List<string>(FileTransferFilter.DefaultBlacklist());
            ExcludedDirectories = new List<string>();
            ExcludedApplications = new List<string>();
            AutoCacheKinds = new List<string>
            {
                FileTransferKinds.Document, FileTransferKinds.Image, FileTransferKinds.Audio
            };
        }

        public static FileTransferFilterRules Default()
        {
            return new FileTransferFilterRules();
        }

        public bool IsBlacklistedExtension(string extension)
        {
            if (string.IsNullOrEmpty(extension) || ExtensionBlacklist == null) return false;
            var value = extension.ToLowerInvariant();
            for (var index = 0; index < ExtensionBlacklist.Count; index++)
            {
                var candidate = NormalizeExtension(ExtensionBlacklist[index]);
                if (candidate.Length > 0 && string.Equals(candidate, value, StringComparison.Ordinal)) return true;
            }
            return false;
        }

        public bool IsInExcludedDirectory(string path)
        {
            if (string.IsNullOrEmpty(path) || ExcludedDirectories == null || ExcludedDirectories.Count == 0) return false;
            string full;
            try
            {
                full = Path.GetFullPath(path);
            }
            catch (Exception ex)
            {
                if (!(ex is ArgumentException || ex is IOException || ex is NotSupportedException)) throw;
                full = path;
            }
            for (var index = 0; index < ExcludedDirectories.Count; index++)
            {
                var folder = (ExcludedDirectories[index] ?? string.Empty).Trim();
                if (folder.Length == 0) continue;
                var normalized = folder.TrimEnd('/', '\\');
                if (normalized.Length == 0) continue;
                if (string.Equals(full, normalized, StringComparison.OrdinalIgnoreCase)) return true;
                if (full.StartsWith(normalized + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
                    full.StartsWith(normalized + "/", StringComparison.OrdinalIgnoreCase) ||
                    full.StartsWith(normalized + "\\", StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        public bool IsExcludedApplication(string application)
        {
            if (string.IsNullOrWhiteSpace(application) || ExcludedApplications == null) return false;
            var name = application.Trim();
            if (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
            {
                name = name.Substring(0, name.Length - 4);
            }
            for (var index = 0; index < ExcludedApplications.Count; index++)
            {
                var candidate = (ExcludedApplications[index] ?? string.Empty).Trim();
                if (candidate.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
                {
                    candidate = candidate.Substring(0, candidate.Length - 4);
                }
                if (candidate.Length > 0 && string.Equals(candidate, name, StringComparison.OrdinalIgnoreCase)) return true;
            }
            return false;
        }

        public bool IsAutoCacheKind(string kind)
        {
            if (AutoCacheKinds == null) return false;
            for (var index = 0; index < AutoCacheKinds.Count; index++)
            {
                if (string.Equals((AutoCacheKinds[index] ?? string.Empty).Trim(), kind, StringComparison.OrdinalIgnoreCase))
                {
                    return true;
                }
            }
            return false;
        }

        private static string NormalizeExtension(string value)
        {
            var candidate = (value ?? string.Empty).Trim().ToLowerInvariant();
            if (candidate.Length == 0) return string.Empty;
            return candidate[0] == '.' ? candidate : "." + candidate;
        }

        public FileTransferFilterRules Clone()
        {
            var copy = new FileTransferFilterRules();
            copy.AutoCacheMode = FileTransferModes.Normalize(AutoCacheMode);
            copy.AutoCacheMaxBytes = AutoCacheMaxBytes;
            copy.SkipHidden = SkipHidden;
            copy.SkipSystem = SkipSystem;
            copy.ExtensionBlacklist = new List<string>(ExtensionBlacklist ?? new List<string>());
            copy.ExcludedDirectories = new List<string>(ExcludedDirectories ?? new List<string>());
            copy.ExcludedApplications = new List<string>(ExcludedApplications ?? new List<string>());
            copy.AutoCacheKinds = new List<string>(AutoCacheKinds ?? new List<string>());
            return copy;
        }

        public static FileTransferFilterRules FromSettings(AppSettings settings)
        {
            var rules = Default();
            if (settings == null) return rules;
            rules.AutoCacheMode = FileTransferModes.Normalize(settings.FileTransferAutoCacheMode);
            if (settings.FileTransferAutoCacheMaxBytes > 0)
            {
                rules.AutoCacheMaxBytes = settings.FileTransferAutoCacheMaxBytes;
            }
            rules.SkipHidden = settings.FileTransferSkipHiddenFiles;
            rules.SkipSystem = settings.FileTransferSkipSystemFiles;
            if (settings.FileTransferBlockedExtensions != null && settings.FileTransferBlockedExtensions.Count > 0)
            {
                rules.ExtensionBlacklist = new List<string>(settings.FileTransferBlockedExtensions);
            }
            if (settings.FileTransferExcludedDirectories != null)
            {
                rules.ExcludedDirectories = new List<string>(settings.FileTransferExcludedDirectories);
            }
            if (settings.IgnoredProcesses != null && settings.IgnoredProcesses.Count > 0)
            {
                rules.ExcludedApplications = new List<string>(settings.IgnoredProcesses);
            }
            return rules;
        }
    }
}