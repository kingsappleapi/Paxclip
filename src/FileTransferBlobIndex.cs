using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;

namespace Clipman
{
    /// <summary>
    /// Content-addressed storage for received files (ADR §3.6). One verified copy of a digest lives in
    /// <c>blobs/&lt;sha256&gt;</c>; every clip entry that contains the same bytes is a hard link to it.
    /// A link is a real file, so Explorer can paste it and deleting one clip never removes another
    /// clip's copy; the blob itself is only deleted once no clip refers to it.
    /// </summary>
    internal sealed class FileTransferBlobIndex
    {
        private const string IndexFileName = "blob-index.json";
        private const string BlobFolderName = "blobs";
        private const int CurrentVersion = 1;

        private sealed class BlobRecord
        {
            public string Sha;
            public long Size;
            public List<string> Refs;

            public BlobRecord()
            {
                Sha = string.Empty;
                Refs = new List<string>();
            }
        }

        private readonly object sync = new object();
        private readonly string root;
        private readonly string blobFolder;
        private readonly string indexPath;
        private readonly Dictionary<string, BlobRecord> blobs =
            new Dictionary<string, BlobRecord>(StringComparer.OrdinalIgnoreCase);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CreateHardLinkW(string newFileName, string existingFileName, IntPtr securityAttributes);

        public FileTransferBlobIndex(string cacheRoot)
        {
            if (string.IsNullOrWhiteSpace(cacheRoot)) throw new ArgumentException("A cache root is required.", "cacheRoot");
            root = Path.GetFullPath(cacheRoot);
            blobFolder = Path.Combine(root, BlobFolderName);
            indexPath = Path.Combine(root, IndexFileName);
            Load();
        }

        public string BlobFolder
        {
            get { return blobFolder; }
        }

        public void Load()
        {
            lock (sync)
            {
                blobs.Clear();
                if (!File.Exists(indexPath)) return;
                try
                {
                    var doc = FileTransferJson.ParseObject(File.ReadAllText(indexPath, Encoding.UTF8));
                    var items = FileTransferJson.GetArray(doc, "blobs");
                    for (var index = 0; index < items.Count; index++)
                    {
                        var item = items[index] as IDictionary<string, object>;
                        if (item == null) continue;
                        var record = new BlobRecord();
                        record.Sha = FileTransferJson.GetString(item, "sha256", string.Empty);
                        record.Size = FileTransferJson.GetLong(item, "size", 0);
                        var refs = FileTransferJson.GetArray(item, "refs");
                        for (var refIndex = 0; refIndex < refs.Count; refIndex++)
                        {
                            var value = refs[refIndex] as string;
                            if (!string.IsNullOrEmpty(value)) record.Refs.Add(value);
                        }
                        if (FileTransferProtocol.IsSha256Hex(record.Sha)) blobs[record.Sha] = record;
                    }
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is InvalidDataException)) throw;
                    blobs.Clear();
                }
            }
        }

        public void Save()
        {
            lock (sync)
            {
                var list = new List<object>();
                foreach (var record in Ordered())
                {
                    var item = FileTransferJson.NewObject();
                    item["sha256"] = record.Sha;
                    item["size"] = record.Size;
                    var refs = new List<object>();
                    for (var index = 0; index < record.Refs.Count; index++) refs.Add(record.Refs[index]);
                    item["refs"] = refs;
                    list.Add(item);
                }
                var doc = FileTransferJson.NewObject();
                doc["version"] = CurrentVersion;
                doc["blobs"] = list;
                Directory.CreateDirectory(root);
                var temp = indexPath + ".tmp";
                File.WriteAllText(temp, FileTransferJson.Write(doc), new UTF8Encoding(false));
                if (File.Exists(indexPath)) File.Delete(indexPath);
                File.Move(temp, indexPath);
            }
        }

        private IEnumerable<BlobRecord> Ordered()
        {
            var items = blobs.Values.ToList();
            items.Sort(delegate(BlobRecord left, BlobRecord right)
            {
                return string.Compare(left.Sha, right.Sha, StringComparison.Ordinal);
            });
            return items;
        }

        public string BlobPathFor(string sha256Hex)
        {
            return Path.Combine(blobFolder, (sha256Hex ?? string.Empty).ToLowerInvariant());
        }

        /// <summary>
        /// Places a verified file in the cache. The first copy for a digest becomes the blob; every
        /// later copy with the same digest is a hard link to it, so only one physical copy exists.
        /// Returns the path the caller should keep and publish.
        /// </summary>
        public bool TryAdopt(string sha256Hex, long size, string verifiedPath, string clipId,
            out string adoptedPath, out string reason)
        {
            adoptedPath = verifiedPath;
            reason = string.Empty;
            if (!FileTransferProtocol.IsSha256Hex(sha256Hex))
            {
                reason = "blob_digest_invalid";
                return false;
            }
            if (string.IsNullOrEmpty(clipId)) clipId = "unattributed";
            lock (sync)
            {
                try
                {
                    Directory.CreateDirectory(blobFolder);
                    var blobPath = BlobPathFor(sha256Hex);
                    BlobRecord record;
                    var known = blobs.TryGetValue(sha256Hex, out record) && File.Exists(blobPath);
                    if (known && new FileInfo(blobPath).Length != size)
                    {
                        // The index disagrees with the file on disk: trust the verified copy and start over.
                        blobs.Remove(sha256Hex);
                        TryDelete(blobPath);
                        known = false;
                    }
                    if (!known)
                    {
                        if (string.Equals(Path.GetFullPath(verifiedPath), Path.GetFullPath(blobPath),
                                StringComparison.OrdinalIgnoreCase))
                        {
                            record = new BlobRecord { Sha = sha256Hex, Size = size };
                            blobs[sha256Hex] = record;
                        }
                        else
                        {
                            TryDelete(blobPath);
                            File.Move(verifiedPath, blobPath);
                            record = new BlobRecord { Sha = sha256Hex, Size = size };
                            blobs[sha256Hex] = record;
                            if (!TryLink(blobPath, verifiedPath))
                            {
                                // Hard links are unavailable on this volume; keep a plain copy so the
                                // entry still works, but do not promise deduplication for it.
                                File.Copy(blobPath, verifiedPath, true);
                            }
                        }
                    }
                    else
                    {
                        var target = verifiedPath;
                        if (File.Exists(target)) File.Delete(target);
                        if (!TryLink(blobPath, target))
                        {
                            File.Copy(blobPath, target, true);
                        }
                    }
                    if (!record.Refs.Contains(clipId)) record.Refs.Add(clipId);
                    adoptedPath = verifiedPath;
                    return true;
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException || ex is PathTooLongException ||
                          ex is NotSupportedException || ex is System.Security.SecurityException))
                    {
                        throw;
                    }
                    reason = "blob_failed";
                    adoptedPath = verifiedPath;
                    return false;
                }
            }
        }

        /// <summary>Drops a clip from every blob's reference list; the bytes stay until a sweep runs.</summary>
        public void ReleaseClip(string clipId)
        {
            if (string.IsNullOrEmpty(clipId)) return;
            lock (sync)
            {
                var changed = false;
                foreach (var record in blobs.Values)
                {
                    if (record.Refs.Remove(clipId)) changed = true;
                }
                if (!changed) return;
                try
                {
                    Save();
                }
                catch (Exception ex)
                {
                    if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                }
            }
        }

        /// <summary>
        /// Repairs the index: forgets blobs whose file vanished, and deletes blobs nothing refers to.
        /// Returns the number of blobs removed.
        /// </summary>
        public int CollectOrphans()
        {
            lock (sync)
            {
                var removed = 0;
                foreach (var record in blobs.Values.ToList())
                {
                    var blobPath = BlobPathFor(record.Sha);
                    if (!File.Exists(blobPath))
                    {
                        blobs.Remove(record.Sha);
                        continue;
                    }
                    if (record.Refs.Count > 0) continue;
                    TryDelete(blobPath);
                    blobs.Remove(record.Sha);
                    removed++;
                }
                if (removed > 0)
                {
                    try
                    {
                        Save();
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
                return removed;
            }
        }

        /// <summary>
        /// Startup/periodic consistency check. Entries pointing at a missing blob are dropped, and a
        /// blob with an unusable length is deleted so the next transfer recreates it.
        /// </summary>
        public int Verify()
        {
            lock (sync)
            {
                var repaired = 0;
                foreach (var record in blobs.Values.ToList())
                {
                    var blobPath = BlobPathFor(record.Sha);
                    if (!File.Exists(blobPath))
                    {
                        blobs.Remove(record.Sha);
                        repaired++;
                        continue;
                    }
                    if (new FileInfo(blobPath).Length != record.Size)
                    {
                        TryDelete(blobPath);
                        blobs.Remove(record.Sha);
                        repaired++;
                    }
                }
                if (repaired > 0)
                {
                    try
                    {
                        Save();
                    }
                    catch (Exception ex)
                    {
                        if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
                    }
                }
                return repaired;
            }
        }

        /// <summary>Total physical bytes in the blob folder; tests and the quota display use it.</summary>
        public long PhysicalBytes()
        {
            return FileTransferCache.MeasureBytes(blobFolder);
        }

        public int Count
        {
            get { lock (sync) { return blobs.Count; } }
        }

        public int RefCountFor(string sha256Hex)
        {
            lock (sync)
            {
                BlobRecord record;
                return blobs.TryGetValue(sha256Hex ?? string.Empty, out record) ? record.Refs.Count : 0;
            }
        }

        private static bool TryLink(string source, string destination)
        {
            try
            {
                return CreateHardLinkW(destination, source, IntPtr.Zero);
            }
            catch (Exception ex)
            {
                if (!(ex is DllNotFoundException || ex is EntryPointNotFoundException)) throw;
                return false;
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

        public static string DescribeBytes(long bytes)
        {
            return bytes.ToString(CultureInfo.InvariantCulture);
        }
    }
}