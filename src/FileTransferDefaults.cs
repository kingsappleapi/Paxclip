using System;
using System.Collections.Generic;

namespace Clipman
{
    /// <summary>
    /// Defaults for the cross-device file clipboard. They are versioned because the size policy in
    /// this release changed three numbers: an existing user's own cache quota must never be
    /// overwritten, while a settings file that never mentioned file transfer may take the new ones.
    /// </summary>
    internal static class FileTransferDefaults
    {
        public const int CurrentVersion = 1;

        /// <summary>New-install cache ceiling (ADR §3.6).</summary>
        public const long CacheMaxBytes = 1L * 1024L * 1024L * 1024L;
        /// <summary>New-install retention window: seven days.</summary>
        public const int RetentionHours = 168;
        /// <summary>A clip at or below this size is cached instead of announced.</summary>
        public const long AutoCacheMaxBytes = 20L * 1024L * 1024L;

        /// <summary>Values this release replaced; they identify a settings file nobody customised.</summary>
        public const long LegacyCacheMaxBytes = 5L * 1024L * 1024L * 1024L;
        public const int LegacyRetentionHours = 24;

        /// <summary>
        /// Moves a settings file written before the size policy existed onto the new defaults, but
        /// only where the stored numbers are exactly the old defaults. Any other value was chosen by
        /// the user and stays untouched.
        /// </summary>
        public static void UpgradeFromLegacyDefaults(AppSettings settings)
        {
            if (settings == null) return;
            if (settings.FileTransferCacheMaxBytes == LegacyCacheMaxBytes)
            {
                settings.FileTransferCacheMaxBytes = CacheMaxBytes;
            }
            if (settings.FileTransferRetentionHours == LegacyRetentionHours)
            {
                settings.FileTransferRetentionHours = RetentionHours;
            }
            if (settings.FileTransferAutoCacheMaxBytes <= 0)
            {
                settings.FileTransferAutoCacheMaxBytes = AutoCacheMaxBytes;
            }
            if (string.IsNullOrWhiteSpace(settings.FileTransferAutoCacheMode))
            {
                settings.FileTransferAutoCacheMode = FileTransferModes.Small;
            }
            if (settings.FileTransferBlockedExtensions == null || settings.FileTransferBlockedExtensions.Count == 0)
            {
                settings.FileTransferBlockedExtensions = DefaultBlockedExtensionList();
            }
        }

        public static string[] DefaultBlockedExtensions()
        {
            return FileTransferFilter.DefaultBlacklist();
        }

        public static List<string> DefaultBlockedExtensionList()
        {
            return new List<string>(FileTransferFilter.DefaultBlacklist());
        }
    }
}