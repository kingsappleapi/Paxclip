using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Sending side of ADR-003. A quote has to walk the whole selection before it can name a size,
    /// so the row table cannot stay a list of live objects once a folder holds hundreds of thousands
    /// of them. Small selections keep their rows in memory (that is the cheap case and it leaves no
    /// temp files behind); the first row past the threshold moves the table to a temp directory and
    /// every later row is appended there. The absolute source path travels with the row, which is why
    /// the sender no longer needs a parallel dictionary keyed by entry index.
    /// </summary>
    internal sealed class FileTransferEntryStore : IDisposable
    {
        /// <summary>Well below the 200,000 ceiling, so a big folder starts spilling early.</summary>
        public const int DefaultSpillThreshold = 4096;

        /// <summary>A crash leaves its table behind; a week is long past any real transfer.</summary>
        private const int AbandonedAfterDays = 7;

        private readonly string spillRoot;
        private readonly int threshold;
        private FileTransferEntryTable table;
        private string spillDirectory;
        private bool disposed;

        public FileTransferEntryStore()
            : this(null, DefaultSpillThreshold)
        {
        }

        public FileTransferEntryStore(string spillRoot, int threshold)
        {
            this.spillRoot = spillRoot;
            this.threshold = Math.Max(1, threshold);
            table = new MemoryFileTransferEntryTable();
        }

        public int Count
        {
            get { return table.Count; }
        }

        /// <summary>True once the rows live on disk instead of in memory.</summary>
        public bool Spilled
        {
            get { return spillDirectory != null; }
        }

        /// <summary>Where the rows went, or null while they are still in memory.</summary>
        public string SpillDirectory
        {
            get { return spillDirectory; }
        }

        /// <summary>The row table itself; the digest helper reads it without copying anything.</summary>
        public FileTransferEntryTable Table
        {
            get { return table; }
        }

        public int Add(FileTransferStreamEntry entry, string sourcePath)
        {
            if (disposed) throw new ObjectDisposedException("FileTransferEntryStore");
            if (entry == null) throw new ArgumentNullException("entry");
            if (spillDirectory == null && table.Count + 1 > threshold) Spill();
            table.Add(entry, sourcePath);
            return table.Count - 1;
        }

        public FileTransferStreamEntry Get(int index)
        {
            return table.Get(index);
        }

        public bool Contains(string relativePath)
        {
            return table.Contains(relativePath);
        }

        public string SourceOf(int index)
        {
            return table.SourceOf(index);
        }

        public void ForEach(Action<FileTransferStreamEntry> action)
        {
            table.ForEach(action);
        }

        /// <summary>Copies what is already in memory into a disk table, then drops the memory table.</summary>
        private void Spill()
        {
            var name = "paxclip-sender-" + Guid.NewGuid().ToString("N");
            string directory;
            if (string.IsNullOrEmpty(spillRoot))
            {
                SweepAbandoned(Path.Combine(Path.GetTempPath(), "paxclip-sender"));
                directory = Path.Combine(Path.GetTempPath(), "paxclip-sender", name);
            }
            else
            {
                directory = Path.Combine(spillRoot, name);
            }
            var disk = new DiskFileTransferEntryTable(directory);
            try
            {
                var previous = table;
                for (var index = 0; index < previous.Count; index++)
                {
                    var entry = previous.Get(index);
                    if (entry == null) continue;
                    disk.Add(entry, previous.SourceOf(index));
                }
                previous.Dispose();
                table = disk;
                spillDirectory = directory;
            }
            catch
            {
                disk.Dispose();
                throw;
            }
        }

        /// <summary>
        /// A send that was killed leaves its table in the temp directory, because nothing ran the
        /// dispose. Old siblings are removed the next time a plan spills; a live transfer keeps its
        /// rows fresh, and a week is far past any transfer that is still running.
        /// </summary>
        private static void SweepAbandoned(string parent)
        {
            try
            {
                if (!Directory.Exists(parent)) return;
                var cutoff = DateTime.UtcNow.AddDays(-AbandonedAfterDays);
                var children = Directory.GetDirectories(parent);
                for (var index = 0; index < children.Length; index++)
                {
                    try
                    {
                        if (Directory.GetLastWriteTimeUtc(children[index]) > cutoff) continue;
                        Directory.Delete(children[index], true);
                    }
                    catch (IOException)
                    {
                    }
                    catch (UnauthorizedAccessException)
                    {
                    }
                }
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }

        public void Dispose()
        {
            if (disposed) return;
            disposed = true;
            table.Dispose();
        }
    }

    /// <summary>
    /// Read-only view over the plan's rows. Callers index it exactly like the list it replaced, but
    /// every read goes to whichever table currently backs the plan, so a spilled table never has to
    /// be materialised into one big array.
    /// </summary>
    internal sealed class FileTransferStreamEntryView
    {
        private readonly FileTransferEntryStore store;

        public FileTransferStreamEntryView(FileTransferEntryStore store)
        {
            if (store == null) throw new ArgumentNullException("store");
            this.store = store;
        }

        public int Count
        {
            get { return store.Count; }
        }

        public FileTransferStreamEntry this[int index]
        {
            get { return store.Get(index); }
        }
    }

    /// <summary>
    /// Splits the entry table into windows of at most 512 entries and 1 MiB of JSON (ADR-013), one
    /// window at a time. The sender used to build every window up front, which multiplied the memory
    /// the entry table already cost; this reader holds one window and nothing else.
    /// </summary>
    internal sealed class FileTransferStreamWindowReader
    {
        /// <summary>Keeps the finished window comfortably inside the 1 MiB control-frame ceiling.</summary>
        private const int WindowBudgetBytes = FileTransferProtocol.ManifestWindowMaximumBytes - 4096;

        private readonly int count;
        private readonly Func<int, FileTransferStreamEntry> read;
        private int position;
        private int windowNumber;

        public FileTransferStreamWindowReader(int count, Func<int, FileTransferStreamEntry> read)
        {
            if (read == null) throw new ArgumentNullException("read");
            this.count = Math.Max(0, count);
            this.read = read;
        }

        /// <summary>
        /// Fills the next window in table order. The split rule matches the original one: a window
        /// closes when the next entry would push it past 512 entries or past the byte budget, and a
        /// single oversized entry still gets a window of its own.
        /// </summary>
        public bool TryNext(out FileTransferManifestWindow window)
        {
            window = null;
            if (position >= count) return false;

            var current = new FileTransferManifestWindow();
            current.Window = windowNumber;
            var entryBytes = 0L;
            while (position < count)
            {
                var entry = read(position);
                if (entry == null)
                {
                    throw new InvalidDataException("The manifest rows could not be read back.");
                }
                var size = (long)Encoding.UTF8.GetByteCount(FileTransferJson.Write(entry.ToJson()));
                var projected = WrapperBytes(current.Window, current.Entries.Count + 1) + entryBytes + size;
                if (current.Entries.Count > 0 &&
                    (current.Entries.Count + 1 > FileTransferProtocol.ManifestWindowMaximumEntries ||
                     projected > WindowBudgetBytes))
                {
                    break;
                }
                current.Entries.Add(entry);
                entryBytes += size;
                position++;
            }

            if (current.Entries.Count == 0) return false;
            windowNumber++;
            window = current;
            return true;
        }

        /// <summary>Exact size of everything around the entries in this window's JSON text.</summary>
        private static long WrapperBytes(int windowNumber, int entryCount)
        {
            var digits = 1;
            for (var value = windowNumber; value >= 10; value /= 10) digits++;
            return 10 + digits + 12 + (entryCount > 1 ? entryCount - 1 : 0) + 2;
        }
    }

    /// <summary>
    /// manifest-digest/2 (ADR §3.5) over an entry table, streamed line by line so both sides can hash
    /// a 200,000 row table without building one 200,000 line string first.
    /// </summary>
    internal static class FileTransferManifestDigest
    {
        public static string Compute(FileTransferEntryTable table)
        {
            if (table == null) throw new ArgumentNullException("table");
            var position = 0;
            var newline = new byte[] { (byte)'\n' };
            using (var sha = SHA256.Create())
            {
                table.ForEach(delegate(FileTransferStreamEntry entry)
                {
                    if (position > 0) sha.TransformBlock(newline, 0, newline.Length, null, 0);
                    var line = Encoding.UTF8.GetBytes(Line(entry, position));
                    position++;
                    sha.TransformBlock(line, 0, line.Length, null, 0);
                });
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return FileTransferProtocol.Hex(sha.Hash);
            }
        }

        public static string Line(FileTransferStreamEntry entry, int index)
        {
            var builder = new StringBuilder();
            builder.Append(index.ToString(System.Globalization.CultureInfo.InvariantCulture)).Append('\u001f');
            builder.Append(entry.RelativePath ?? string.Empty).Append('\u001f');
            builder.Append(entry.Type ?? string.Empty).Append('\u001f');
            builder.Append((entry.IsDirectory ? 0L : entry.Size).ToString(System.Globalization.CultureInfo.InvariantCulture)).Append('\u001f');
            if (!entry.IsDirectory) builder.Append(entry.ModifiedUnix.ToString(System.Globalization.CultureInfo.InvariantCulture));
            return builder.ToString();
        }
    }
}