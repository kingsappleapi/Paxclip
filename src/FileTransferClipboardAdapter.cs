using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// Turns received cache paths into a clipboard payload Explorer can paste with Ctrl+V. Only real
    /// local paths are used, so this is the CF_HDROP form of the "first stage" the design document
    /// describes; virtual file rendering stays a later phase.
    /// </summary>
    internal static class FileTransferClipboardAdapter
    {
        internal const string PreferredDropEffectFormat = "Preferred DropEffect";
        internal const int DropEffectCopy = 1;

        /// <summary>
        /// Builds the native file drop. Only CF_HDROP and the copy drop effect are written: a plain
        /// text copy of the paths made some applications paste a path instead of the file, so it is
        /// deliberately absent (ADR-0006).
        /// </summary>
        public static DataObject BuildCopyDataObject(IEnumerable<string> paths)
        {
            var files = CleanPaths(paths);
            if (files.Count == 0) return null;
            var fileList = new StringCollection();
            fileList.AddRange(files.ToArray());
            var data = new DataObject();
            data.SetFileDropList(fileList);
            data.SetData(PreferredDropEffectFormat, false,
                new MemoryStream(BitConverter.GetBytes(DropEffectCopy)));
            return data;
        }

        public static List<string> CleanPaths(IEnumerable<string> paths)
        {
            var result = new List<string>();
            foreach (var path in paths ?? Enumerable.Empty<string>())
            {
                if (string.IsNullOrWhiteSpace(path)) continue;
                var trimmed = path.Trim();
                if (result.Contains(trimmed, StringComparer.OrdinalIgnoreCase)) continue;
                result.Add(trimmed);
            }
            return result;
        }

        /// <summary>True when two clipboard file lists describe the same selection.</summary>
        public static bool SameSelection(IList<string> left, IList<string> right)
        {
            if (left == null || right == null || left.Count != right.Count || left.Count == 0) return false;
            var expected = new HashSet<string>(left.Select(path => (path ?? string.Empty).Trim()),
                StringComparer.OrdinalIgnoreCase);
            foreach (var path in right)
            {
                if (!expected.Contains((path ?? string.Empty).Trim())) return false;
            }
            return true;
        }
    }
}