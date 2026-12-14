using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Where a receiving side keeps the entries a sender declared. Both tables answer the same four
    /// questions (how many, is this path already known, what is entry N, walk them in order), so the
    /// protocol layer never learns whether the rows live in memory or on disk.
    /// </summary>
    internal abstract class FileTransferEntryTable : IDisposable
    {
        public abstract int Count { get; }

        public abstract bool Contains(string relativePath);

        public abstract void Add(FileTransferStreamEntry entry);

        public abstract FileTransferStreamEntry Get(int index);

        public abstract void ForEach(Action<FileTransferStreamEntry> action);

        public virtual void Dispose()
        {
        }
    }

    /// <summary>Small selections: the rows stay in a list, which is the cheapest thing to read.</summary>
    internal sealed class MemoryFileTransferEntryTable : FileTransferEntryTable
    {
        private readonly List<FileTransferStreamEntry> entries = new List<FileTransferStreamEntry>();
        private readonly HashSet<string> seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        public override int Count
        {
            get { return entries.Count; }
        }

        public override bool Contains(string relativePath)
        {
            return relativePath != null && seen.Contains(relativePath);
        }

        public override void Add(FileTransferStreamEntry entry)
        {
            if (entry == null) throw new ArgumentNullException("entry");
            entries.Add(entry);
            seen.Add(entry.RelativePath ?? string.Empty);
        }

        public override FileTransferStreamEntry Get(int index)
        {
            if (index < 0 || index >= entries.Count) return null;
            return entries[index];
        }

        public override void ForEach(Action<FileTransferStreamEntry> action)
        {
            if (action == null) return;
            for (var index = 0; index < entries.Count; index++) action(entries[index]);
        }
    }

    /// <summary>
    /// ADR-003: the entry table goes to disk instead of growing without a bound in memory. Rows are
    /// append-only JSONL, an offset file gives O(1) random access by index, and a slot file answers
    /// "is this path already declared" without keeping a hash set of every name alive.
    /// </summary>
    internal sealed class DiskFileTransferEntryTable : FileTransferEntryTable
    {
        private const int SlotSize = 16;
        private const int OffsetSize = 8;

        /// <summary>Twice the 200,000 entry ceiling, so the load factor never exceeds 0.5.</summary>
        private const int SlotCapacity = 1 << 19;
        private const int SlotMask = SlotCapacity - 1;
        private const int LineCeiling = 16 * 1024;

        private readonly string directory;
        private readonly FileStream lines;
        private readonly FileStream offsets;
        private readonly FileStream slots;
        private readonly byte[] slotRead = new byte[SlotSize];
        private readonly byte[] slotWrite = new byte[SlotSize];
        private int count;
        private bool disposed;

        public DiskFileTransferEntryTable(string directory)
        {
            if (string.IsNullOrEmpty(directory)) throw new ArgumentNullException("directory");
            this.directory = directory;
            Directory.CreateDirectory(directory);
            lines = new FileStream(Path.Combine(directory, "entries.jsonl"), FileMode.Create, FileAccess.ReadWrite, FileShare.Read, 64 * 1024);
            offsets = new FileStream(Path.Combine(directory, "offsets.bin"), FileMode.Create, FileAccess.ReadWrite, FileShare.Read, 8 * 1024);
            slots = new FileStream(Path.Combine(directory, "slots.bin"), FileMode.Create, FileAccess.ReadWrite, FileShare.Read, 64 * 1024);
            InitializeSlots();
        }

        public override int Count
        {
            get { return count; }
        }

        /// <summary>Empty slots carry offset -1; the table is never fuller than half its capacity.</summary>
        private void InitializeSlots()
        {
            var block = new byte[SlotSize * 512];
            for (var index = 0; index < block.Length; index += SlotSize)
            {
                for (var byteIndex = 0; byteIndex < OffsetSize; byteIndex++) block[index + 8 + byteIndex] = 0xFF;
            }
            var remaining = SlotCapacity;
            while (remaining > 0)
            {
                var batch = Math.Min(remaining, 512);
                slots.Write(block, 0, batch * SlotSize);
                remaining -= batch;
            }
            slots.Flush();
        }

        public override bool Contains(string relativePath)
        {
            if (relativePath == null || count == 0) return false;
            var slot = (int)(Hash(relativePath) & (ulong)SlotMask);
            for (var probe = 0; probe < SlotCapacity; probe++)
            {
                var offset = ReadSlotOffset(slot);
                if (offset < 0) return false;
                var entry = ReadEntryAt(offset);
                if (entry != null && string.Equals(entry.RelativePath, relativePath, StringComparison.OrdinalIgnoreCase)) return true;
                slot = (slot + 1) & SlotMask;
            }
            return false;
        }

        public override void Add(FileTransferStreamEntry entry)
        {
            if (entry == null) throw new ArgumentNullException("entry");
            var payload = Encoding.UTF8.GetBytes(Serialize(entry) + "\n");
            lines.Seek(0, SeekOrigin.End);
            var offset = lines.Position;
            lines.Write(payload, 0, payload.Length);
            lines.Flush();

            var offsetBytes = BitConverter.GetBytes(offset);
            offsets.Seek(0, SeekOrigin.End);
            offsets.Write(offsetBytes, 0, OffsetSize);
            offsets.Flush();

            Insert(Hash(entry.RelativePath), offset);
            count++;
        }

        public override FileTransferStreamEntry Get(int index)
        {
            if (index < 0 || index >= count) return null;
            offsets.Seek(index * (long)OffsetSize, SeekOrigin.Begin);
            var buffer = new byte[OffsetSize];
            if (offsets.Read(buffer, 0, OffsetSize) != OffsetSize) return null;
            return ReadEntryAt(BitConverter.ToInt64(buffer, 0));
        }

        public override void ForEach(Action<FileTransferStreamEntry> action)
        {
            if (action == null) return;
            offsets.Seek(0, SeekOrigin.Begin);
            var buffer = new byte[OffsetSize];
            for (var index = 0; index < count; index++)
            {
                if (offsets.Read(buffer, 0, OffsetSize) != OffsetSize) return;
                var entry = ReadEntryAt(BitConverter.ToInt64(buffer, 0));
                if (entry == null) return;
                action(entry);
            }
        }

        public override void Dispose()
        {
            if (disposed) return;
            disposed = true;
            Close(lines);
            Close(offsets);
            Close(slots);
            try
            {
                if (Directory.Exists(directory)) Directory.Delete(directory, true);
            }
            catch (IOException)
            {
            }
            catch (UnauthorizedAccessException)
            {
            }
        }

        private static void Close(FileStream stream)
        {
            try
            {
                if (stream != null) stream.Dispose();
            }
            catch (IOException)
            {
            }
        }

        private static ulong Hash(string value)
        {
            unchecked
            {
                var hash = 1469598103934665603UL;
                var text = (value ?? string.Empty).ToUpperInvariant();
                for (var index = 0; index < text.Length; index++)
                {
                    hash ^= text[index];
                    hash *= 1099511628211UL;
                }
                return hash;
            }
        }

        private long ReadSlotOffset(int slot)
        {
            slots.Seek(slot * (long)SlotSize + OffsetSize, SeekOrigin.Begin);
            if (slots.Read(slotRead, 0, OffsetSize) != OffsetSize) return -1;
            return BitConverter.ToInt64(slotRead, 0);
        }

        private void Insert(ulong hash, long offset)
        {
            var slot = (int)(hash & (ulong)SlotMask);
            for (var probe = 0; probe < SlotCapacity; probe++)
            {
                if (ReadSlotOffset(slot) < 0)
                {
                    var hashBytes = BitConverter.GetBytes(hash);
                    Buffer.BlockCopy(hashBytes, 0, slotWrite, 0, 8);
                    var offsetBytes = BitConverter.GetBytes(offset);
                    Buffer.BlockCopy(offsetBytes, 0, slotWrite, 8, 8);
                    slots.Seek(slot * (long)SlotSize, SeekOrigin.Begin);
                    slots.Write(slotWrite, 0, SlotSize);
                    slots.Flush();
                    return;
                }
                slot = (slot + 1) & SlotMask;
            }
        }

        private static string Serialize(FileTransferStreamEntry entry)
        {
            var map = entry.ToJson();
            map["index"] = entry.Index;
            return FileTransferJson.Write(map);
        }

        private FileTransferStreamEntry ReadEntryAt(long offset)
        {
            var text = ReadLineAt(offset);
            if (text.Length == 0) return null;
            try
            {
                var map = FileTransferJson.ParseObject(text);
                string error;
                var entry = FileTransferStreamEntry.FromJson(map, out error);
                if (entry == null) return null;
                entry.Index = FileTransferJson.GetInt(map, "index", -1);
                return entry;
            }
            catch (InvalidDataException)
            {
                return null;
            }
        }

        private string ReadLineAt(long offset)
        {
            lines.Seek(offset, SeekOrigin.Begin);
            var buffer = new byte[256];
            var length = 0;
            var single = new byte[1];
            while (true)
            {
                if (length == buffer.Length)
                {
                    if (buffer.Length >= LineCeiling) break;
                    Array.Resize(ref buffer, buffer.Length * 2);
                }
                if (lines.Read(single, 0, 1) == 0) break;
                if (single[0] == (byte)'\n') break;
                buffer[length++] = single[0];
            }
            return Encoding.UTF8.GetString(buffer, 0, length);
        }
    }
}