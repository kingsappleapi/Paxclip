using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;

namespace Clipman
{
    /// <summary>
    /// Opens local files and folders in Windows Explorer without constructing shell command lines,
    /// rejects UNC/network paths (to prevent unintended SMB/NTLMv2 authentication), and flags
    /// executable extensions on received files.
    /// </summary>
    internal static class SafeShellLauncher
    {
        private static readonly HashSet<string> DangerousExtensions = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".exe", ".bat", ".cmd", ".com", ".scr", ".pif", ".lnk", ".url",
            ".msi", ".msp", ".mst", ".msix", ".msixbundle", ".appx", ".appxbundle",
            ".ps1", ".psm1", ".psd1", ".vbs", ".vbe",
            ".js", ".jse", ".wsf", ".wsh", ".hta", ".cpl", ".reg", ".msc",
            ".jar", ".jnlp", ".scf", ".iso", ".img", ".vhd", ".vhdx", ".appref-ms",
            ".inf", ".sct", ".chm", ".gadget", ".sh",
            ".docm", ".xlsm", ".pptm", ".dotm", ".xltm", ".potm", ".xll", ".xlam",
            ".settingcontent-ms", ".library-ms", ".searchConnector-ms", ".diagcab",
            ".py", ".pyw"
        };

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern IntPtr ILCreateFromPathW(string pszPath);

        [DllImport("shell32.dll", ExactSpelling = true)]
        private static extern void ILFree(IntPtr pidl);

        [DllImport("shell32.dll", ExactSpelling = true)]
        private static extern int SHOpenFolderAndSelectItems(IntPtr pidlFolder, uint cidl, IntPtr[] apidl, uint dwFlags);

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern IntPtr ShellExecuteW(IntPtr hwnd, string lpOperation, string lpFile, string lpParameters, string lpDirectory, int nShowCmd);

        internal static bool IsUncOrRemotePath(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return true;
            var trimmed = path.Trim();
            if (trimmed.StartsWith(@"\\", StringComparison.Ordinal) ||
                trimmed.StartsWith("//", StringComparison.Ordinal))
            {
                // Allow only local extended-length device paths (\\?\C:\...), never \\?\UNC\ or \\server\.
                if (trimmed.StartsWith(@"\\?\", StringComparison.Ordinal) &&
                    trimmed.Length >= 6 &&
                    !trimmed.StartsWith(@"\\?\UNC\", StringComparison.OrdinalIgnoreCase) &&
                    char.IsLetter(trimmed[4]) &&
                    trimmed[5] == ':')
                {
                    return false;
                }
                return true;
            }
            return false;
        }

        internal static bool TryNormalizeLocalPath(string path, out string normalized)
        {
            normalized = null;
            if (IsUncOrRemotePath(path)) return false;
            var candidate = path.Trim();
            if (candidate.StartsWith(@"\\?\", StringComparison.Ordinal))
            {
                candidate = candidate.Substring(4);
            }
            if (!Path.IsPathRooted(candidate)) return false;
            try
            {
                var full = Path.GetFullPath(candidate);
                if (IsUncOrRemotePath(full)) return false;
                normalized = full;
                return true;
            }
            catch (Exception ex)
            {
                if (!(ex is ArgumentException || ex is IOException || ex is NotSupportedException ||
                      ex is PathTooLongException || ex is System.Security.SecurityException))
                {
                    throw;
                }
                return false;
            }
        }

        internal static bool IsDangerousExecutablePath(string path)
        {
            if (string.IsNullOrWhiteSpace(path)) return true;
            var extension = Path.GetExtension(path.Trim());
            return !string.IsNullOrEmpty(extension) && DangerousExtensions.Contains(extension);
        }

        internal static bool RevealInExplorer(string path)
        {
            string full;
            if (!TryNormalizeLocalPath(path, out full))
            {
                throw new InvalidOperationException(Localization.T("Network or invalid paths cannot be opened automatically."));
            }

            if (File.Exists(full))
            {
                var pidl = ILCreateFromPathW(full);
                if (pidl == IntPtr.Zero)
                {
                    throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not resolve the selected file path.");
                }
                try
                {
                    var hr = SHOpenFolderAndSelectItems(pidl, 0, null, 0);
                    if (hr < 0)
                    {
                        Marshal.ThrowExceptionForHR(hr);
                    }
                    return true;
                }
                finally
                {
                    ILFree(pidl);
                }
            }

            if (Directory.Exists(full))
            {
                var result = ShellExecuteW(IntPtr.Zero, "explore", full, null, null, 1);
                if (result.ToInt64() <= 32)
                {
                    throw new Win32Exception((int)result.ToInt64(), "Could not open the selected folder.");
                }
                return true;
            }

            return false;
        }

        internal static void OpenLocalFile(string path)
        {
            string full;
            if (!TryNormalizeLocalPath(path, out full))
            {
                throw new InvalidOperationException(Localization.T("Network or invalid paths cannot be opened automatically."));
            }
            if (!File.Exists(full))
            {
                throw new FileNotFoundException("The requested file does not exist.", full);
            }
            Process.Start(new ProcessStartInfo(full) { UseShellExecute = true });
        }

        internal static void OpenWebLink(Uri uri)
        {
            if (uri == null || !uri.IsAbsoluteUri ||
                (!string.Equals(uri.Scheme, Uri.UriSchemeHttp, StringComparison.OrdinalIgnoreCase) &&
                 !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.OrdinalIgnoreCase)))
            {
                throw new InvalidOperationException(Localization.T("Only HTTP and HTTPS links can be opened."));
            }
            Process.Start(new ProcessStartInfo { FileName = uri.AbsoluteUri, UseShellExecute = true });
        }
    }
}
