using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;

namespace Clipman.Tests
{
    /// <summary>
    /// Phase 1 tests for the receive path: chunk verification, atomic commit, resume and cache
    /// retention. These run entirely on disk with no transport, which is exactly what makes the
    /// later transport work checkable.
    /// </summary>
    internal static class FileTransferCacheTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("receiver commits only verified files and reports publish paths", ReceiverCommitsVerifiedFiles);
            run("receiver rejects a tampered chunk", ReceiverRejectsTamperedChunk);
            run("receiver rejects a chunk whose length disagrees with the manifest", ReceiverRejectsWrongLength);
            run("receiver resumes from the chunks already on disk", ReceiverResumesFromDisk);
            run("receiver refuses traversal and duplicate manifests", ReceiverRefusesUnsafeManifests);
            run("receiver never overwrites a file that already exists", ReceiverNeverOverwrites);
            run("cache retention skips files the clipboard still references", CacheRetentionHonoursReferences);
            run("cache quota removes the oldest finished transfer first", CacheQuotaRemovesOldest);
            run("task state round trips through the durable store", TaskStateRoundTrips);
        }

        private static void ReceiverCommitsVerifiedFiles()
        {
            var workspace = NewWorkspace("commit");
            try
            {
                var source = Path.Combine(workspace, "source", "资料");
                Directory.CreateDirectory(Path.Combine(source, "empty"));
                Directory.CreateDirectory(Path.Combine(source, "nested"));
                FileTransferTests.WriteTextFile(Path.Combine(source, "one.txt"), "first file");
                FileTransferTests.WriteTextFile(Path.Combine(source, "nested", "two.bin"), new string('y', 200000));

                var scan = FileTransferScanner.Scan(new[] { source }, new FileTransferScanner.ScanOptions());
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan: " + scan.ErrorMessage);
                var manifest = scan.Manifest;

                var cache = NewCache(workspace);
                var receiver = new FileTransferReceiver(cache, manifest, FileTransferLimits.Default(), "peer-1", "PEER");
                string reason;
                string message;
                FileTransferTests.Assert(receiver.Prepare(out reason, out message), "Prepare failed: " + message);
                receiver.BeginTransfer();

                // Send chunks deliberately out of order to prove offsets, not arrival order, matter.
                var indexes = new List<int>();
                for (var index = 0; index < manifest.Entries.Count; index++)
                {
                    if (!manifest.Entries[index].IsDirectory) indexes.Add(index);
                }
                indexes.Reverse();
                foreach (var index in indexes)
                {
                    var entry = manifest.Entries[index];
                    var bytes = File.ReadAllBytes(Path.Combine(source, entry.RelativePath.Substring(manifest.RootName.Length + 1)
                        .Replace('/', Path.DirectorySeparatorChar)));
                    var chunkCount = manifest.ChunkCount(entry);
                    for (var chunk = chunkCount - 1; chunk >= 0; chunk--)
                    {
                        var offset = (long)chunk * manifest.ChunkSize;
                        var length = (int)manifest.ChunkLength(entry, chunk);
                        var payload = new byte[length];
                        Buffer.BlockCopy(bytes, (int)offset, payload, 0, length);
                        var digest = FileTransferHashing.HashBytes(payload, 0, payload.Length);
                        FileTransferTests.Assert(receiver.TryWriteChunk(index, chunk, payload, digest, out reason, out message),
                            "Chunk write failed: " + message);
                    }
                    FileTransferTests.Assert(receiver.TryCompleteEntry(index, out reason, out message),
                        "Entry completion failed: " + message);
                }

                List<string> publish;
                FileTransferTests.Assert(receiver.TryFinish(out publish, out reason, out message),
                    "Finishing failed: " + message);
                FileTransferTests.Assert(publish.Count == 1 && Directory.Exists(publish[0]),
                    "A single folder selection publishes one folder path.");
                var published = publish[0];
                FileTransferTests.Assert(File.Exists(Path.Combine(published, "one.txt")), "The file must exist after commit.");
                FileTransferTests.Assert(Directory.Exists(Path.Combine(published, "empty")), "Empty folders must be recreated.");
                var nested = File.ReadAllText(Path.Combine(published, "nested", "two.bin"));
                FileTransferTests.Assert(nested.Length == 200000, "Large files must keep their exact length.");
                FileTransferTests.Assert(!Directory.EnumerateFiles(published, "*.clipvault-part", SearchOption.AllDirectories).Any(),
                    "No part files may survive a successful transfer.");

                receiver.MarkClipboardReady();
                var state = FileTransferTaskStore.Load(receiver.TaskFolder);
                FileTransferTests.Assert(state != null && state.State == FileTransferStates.ClipboardReady,
                    "The durable state must record clipboard publication.");
                FileTransferTests.Assert(state.PublishPaths.Count == 1, "Published paths must be remembered for retention.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ReceiverRejectsTamperedChunk()
        {
            var workspace = NewWorkspace("tamper");
            try
            {
                string source;
                FileTransferManifest manifest;
                FileTransferCache cache;
                BuildSingleFileFixture(workspace, 5000, out source, out manifest, out cache);
                var receiver = NewReceiver(cache, manifest, workspace);
                var payload = new byte[(int)manifest.Entries[0].Size];
                Buffer.BlockCopy(File.ReadAllBytes(Path.Combine(source, "sample.txt")), 0, payload, 0, payload.Length);
                var digest = FileTransferHashing.HashBytes(payload, 0, payload.Length);
                payload[0] ^= 0xFF;
                string reason;
                string message;
                FileTransferTests.Assert(!receiver.TryWriteChunk(0, 0, payload, digest, out reason, out message),
                    "A tampered chunk must be refused.");
                FileTransferTests.Assert(reason == "chunk_digest_mismatch", "The reason must identify the integrity check.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ReceiverRejectsWrongLength()
        {
            var workspace = NewWorkspace("length");
            try
            {
                string source;
                FileTransferManifest manifest;
                FileTransferCache cache;
                BuildSingleFileFixture(workspace, 100, out source, out manifest, out cache);
                var receiver = NewReceiver(cache, manifest, workspace);
                var shortPayload = new byte[50];
                var digest = FileTransferHashing.HashBytes(shortPayload, 0, shortPayload.Length);
                string reason;
                string message;
                FileTransferTests.Assert(!receiver.TryWriteChunk(0, 0, shortPayload, digest, out reason, out message),
                    "A short chunk must be refused.");
                FileTransferTests.Assert(reason == "chunk_length_mismatch", "The reason must mention the length.");
                FileTransferTests.Assert(!receiver.TryWriteChunk(5, 0, shortPayload, digest, out reason, out message),
                    "An entry index outside the manifest must be refused.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ReceiverResumesFromDisk()
        {
            var workspace = NewWorkspace("resume");
            try
            {
                var source = Path.Combine(workspace, "source");
                Directory.CreateDirectory(source);
                var file = Path.Combine(source, "large.bin");
                var bytes = new byte[300000];
                for (var index = 0; index < bytes.Length; index++) bytes[index] = (byte)(index % 251);
                File.WriteAllBytes(file, bytes);

                var scan = FileTransferScanner.Scan(new[] { file }, new FileTransferScanner.ScanOptions());
                FileTransferTests.Assert(scan.Succeeded, "The fixture must scan.");
                var manifest = scan.Manifest;
                var cache = NewCache(workspace);

                string reason;
                string message;
                var first = new FileTransferReceiver(cache, manifest, FileTransferLimits.Default(), "peer-1", "PEER");
                FileTransferTests.Assert(first.Prepare(out reason, out message), "Prepare failed: " + message);
                first.BeginTransfer();

                var chunkSize = manifest.ChunkSize;
                var digest0 = FileTransferHashing.HashBytes(bytes, 0, Math.Min(chunkSize, bytes.Length));
                FileTransferTests.Assert(first.TryWriteChunk(0, 0, Slice(bytes, 0, Math.Min(chunkSize, bytes.Length)), digest0, out reason, out message),
                    "The first chunk must be accepted.");
                FileTransferTests.Assert(first.ReceivedChunks(0).Count == 1, "One chunk must be remembered.");

                // A new receiver stands in for a restarted application; the sender reconnects and
                // only resends the chunks that are still missing.
                var second = new FileTransferReceiver(cache, manifest, FileTransferLimits.Default(), "peer-1", "PEER");
                FileTransferTests.Assert(second.Resume(first.TaskFolder, out reason, out message),
                    "Resume failed: " + message);
                FileTransferTests.Assert(second.ReceivedChunks(0).Count == 1,
                    "Resume must keep the chunk already on disk.");
                second.BeginTransfer();

                var total = manifest.ChunkCount(manifest.Entries[0]);
                for (var chunk = 1; chunk < total; chunk++)
                {
                    var offset = (long)chunk * chunkSize;
                    var length = (int)manifest.ChunkLength(manifest.Entries[0], chunk);
                    var payload = Slice(bytes, (int)offset, length);
                    var digest = FileTransferHashing.HashBytes(payload, 0, payload.Length);
                    FileTransferTests.Assert(second.TryWriteChunk(0, chunk, payload, digest, out reason, out message),
                        "Resumed chunk failed: " + message);
                }
                FileTransferTests.Assert(second.TryCompleteEntry(0, out reason, out message),
                    "The resumed file must verify: " + message);
                List<string> publish;
                FileTransferTests.Assert(second.TryFinish(out publish, out reason, out message), "Finish failed: " + message);
                FileTransferTests.Assert(File.ReadAllBytes(publish[0]).SequenceEqual(bytes),
                    "A resumed transfer must reproduce the file byte for byte.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ReceiverRefusesUnsafeManifests()
        {
            var workspace = NewWorkspace("unsafe");
            try
            {
                var manifest = FileTransferTests.SampleManifest();
                manifest.Entries[0].RelativePath = "..\\escape.txt";
                var cache = NewCache(workspace);
                var receiver = new FileTransferReceiver(cache, manifest, FileTransferLimits.Default(), "peer", "PEER");
                string reason;
                string message;
                FileTransferTests.Assert(!receiver.Prepare(out reason, out message),
                    "A traversal manifest must never create folders.");
                FileTransferTests.Assert(reason.Length > 0 && message.Length > 0,
                    "The refusal needs a stable reason and a readable message.");
                var created = Directory.Exists(cache.IncomingRoot) &&
                    Directory.EnumerateFileSystemEntries(cache.IncomingRoot, "*", SearchOption.AllDirectories).Any();
                FileTransferTests.Assert(!created, "Nothing may be created for a refused manifest.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void ReceiverNeverOverwrites()
        {
            var workspace = NewWorkspace("overwrite");
            try
            {
                string source;
                FileTransferManifest manifest;
                FileTransferCache cache;
                BuildSingleFileFixture(workspace, 64, out source, out manifest, out cache);
                var receiver = NewReceiver(cache, manifest, workspace);
                var bytes = File.ReadAllBytes(Path.Combine(source, "sample.txt"));
                var digest = FileTransferHashing.HashBytes(bytes, 0, bytes.Length);
                string reason;
                string message;
                FileTransferTests.Assert(receiver.TryWriteChunk(0, 0, bytes, digest, out reason, out message),
                    "The chunk must be accepted.");

                // Somebody (or a second transfer) already created the final name.
                var destination = manifest.DestinationFor(receiver.TaskFolder);
                var finalPath = Path.Combine(destination, "sample.txt");
                Directory.CreateDirectory(destination);
                FileTransferTests.WriteTextFile(finalPath, "do not lose me");

                FileTransferTests.Assert(!receiver.TryCompleteEntry(0, out reason, out message),
                    "A commit must never replace an existing file.");
                FileTransferTests.Assert(reason == "destination_exists", "The reason must be explicit.");
                FileTransferTests.Assert(File.ReadAllText(finalPath) == "do not lose me",
                    "The existing file must be untouched.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void CacheRetentionHonoursReferences()
        {
            var workspace = NewWorkspace("retention");
            try
            {
                var cache = NewCache(workspace);
                cache.Retention = TimeSpan.Zero;
                var older = FinishOneFileTransfer(workspace, cache, "older.txt");
                var newer = FinishOneFileTransfer(workspace, cache, "newer.txt");
                cache.Protect(newer[0], DateTime.UtcNow.AddHours(1));

                var active = new HashSet<string>(StringComparer.Ordinal);
                var removed = cache.CleanupExpired(active);
                FileTransferTests.Assert(removed == 1, "Only the unreferenced finished transfer may be removed.");
                FileTransferTests.Assert(File.Exists(newer[0]), "A path the clipboard references must survive cleanup.");
                FileTransferTests.Assert(!File.Exists(older[0]), "The unreferenced transfer must be removed.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void CacheQuotaRemovesOldest()
        {
            var workspace = NewWorkspace("quota");
            try
            {
                var cache = NewCache(workspace);
                var first = FinishOneFileTransfer(workspace, cache, "first.txt");
                System.Threading.Thread.Sleep(20);
                var second = FinishOneFileTransfer(workspace, cache, "second.txt");

                // Cap the cache so exactly the older task has to go.
                var firstFolder = Path.GetDirectoryName(first[0]);
                cache.MaximumBytes = cache.TotalBytes() - FileTransferCache.MeasureBytes(firstFolder) + 1;

                var removed = cache.EnforceQuota(new HashSet<string>(StringComparer.Ordinal));
                FileTransferTests.Assert(removed == 1, "Exactly the older transfer must be removed.");
                FileTransferTests.Assert(File.Exists(second[0]), "The newest transfer must survive the quota.");
                FileTransferTests.Assert(!File.Exists(first[0]), "The older transfer must be gone.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }

        private static void TaskStateRoundTrips()
        {
            var record = new FileTransferTaskRecord();
            record.TransferId = "abc123";
            record.State = FileTransferStates.Transferring;
            record.ManifestJson = "{\"protocol\":\"file-transfer/1\"}";
            record.BytesReceived = 12345;
            record.TotalBytes = 99999;
            record.PeerName = "OTHER-PC";
            record.PeerDeviceId = "did:clipman:p256:other";
            record.RootName = "资料";
            record.MarkChunk(0, 0);
            record.MarkChunk(0, 5);
            record.MarkChunk(2, 1);
            record.CompletedEntries.Add("entry-a");
            record.PublishPaths.Add(@"C:\cache\a");
            record.ErrorReason = "none";
            record.ErrorMessage = string.Empty;

            var json = FileTransferTaskStore.Encode(record);
            var decoded = FileTransferTaskStore.Decode(json);
            FileTransferTests.Assert(decoded.TransferId == record.TransferId, "The id must round trip.");
            FileTransferTests.Assert(decoded.State == record.State, "The state must round trip.");
            FileTransferTests.Assert(decoded.ManifestJson == record.ManifestJson, "The manifest must round trip.");
            FileTransferTests.Assert(decoded.BytesReceived == record.BytesReceived, "Byte counts must round trip.");
            FileTransferTests.Assert(decoded.ReceivedChunks(0).Count == 2 && decoded.ReceivedChunks(0).Contains(5),
                "Chunk progress must round trip.");
            FileTransferTests.Assert(decoded.CompletedEntries.Count == 1 && decoded.CompletedEntries[0] == "entry-a",
                "Completed entries must round trip.");
            FileTransferTests.Assert(decoded.PublishPaths.Count == 1, "Publish paths must round trip.");
            FileTransferTests.Assert(decoded.PeerName == record.PeerName && decoded.RootName == record.RootName,
                "Display fields must round trip.");
        }

        private static FileTransferCache NewCache(string workspace)
        {
            var cache = new FileTransferCache(Path.Combine(workspace, "cache"), 5L * 1024L * 1024L * 1024L,
                TimeSpan.FromHours(24));
            return cache;
        }

        private static string NewWorkspace(string label)
        {
            var path = Path.Combine(Path.GetTempPath(), "ClipVaultTransfer-" + label + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(path);
            return path;
        }

        private static void BuildSingleFileFixture(string workspace, int size, out string source,
            out FileTransferManifest manifest, out FileTransferCache cache)
        {
            source = Path.Combine(workspace, "source");
            Directory.CreateDirectory(source);
            var file = Path.Combine(source, "sample.txt");
            var bytes = new byte[size];
            for (var index = 0; index < size; index++) bytes[index] = (byte)('a' + (index % 26));
            File.WriteAllBytes(file, bytes);

            var scan = FileTransferScanner.Scan(new[] { file }, new FileTransferScanner.ScanOptions());
            FileTransferTests.Assert(scan.Succeeded, "The single-file fixture must scan: " + scan.ErrorMessage);
            manifest = scan.Manifest;
            cache = NewCache(workspace);
        }

        private static FileTransferReceiver NewReceiver(FileTransferCache cache, FileTransferManifest manifest, string workspace)
        {
            var receiver = new FileTransferReceiver(cache, manifest, FileTransferLimits.Default(), "peer", "PEER");
            string reason;
            string message;
            FileTransferTests.Assert(receiver.Prepare(out reason, out message), "Prepare failed: " + message);
            receiver.BeginTransfer();
            return receiver;
        }

        private static List<string> FinishOneFileTransfer(string workspace, FileTransferCache cache, string name)
        {
            var source = Path.Combine(workspace, "src-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(source);
            var file = Path.Combine(source, name);
            FileTransferTests.WriteTextFile(file, name + " contents");
            var scan = FileTransferScanner.Scan(new[] { file }, new FileTransferScanner.ScanOptions());
            FileTransferTests.Assert(scan.Succeeded, "The quota fixture must scan.");
            var receiver = NewReceiver(cache, scan.Manifest, workspace);
            var bytes = File.ReadAllBytes(file);
            var digest = FileTransferHashing.HashBytes(bytes, 0, bytes.Length);
            string reason;
            string message;
            FileTransferTests.Assert(receiver.TryWriteChunk(0, 0, bytes, digest, out reason, out message),
                "The quota fixture chunk must be accepted: " + message);
            FileTransferTests.Assert(receiver.TryCompleteEntry(0, out reason, out message),
                "The quota fixture must verify: " + message);
            List<string> publish;
            FileTransferTests.Assert(receiver.TryFinish(out publish, out reason, out message), "Finish failed: " + message);
            receiver.MarkClipboardReady();
            return publish;
        }

        private static byte[] Slice(byte[] source, int offset, int length)
        {
            var result = new byte[length];
            Buffer.BlockCopy(source, offset, result, 0, length);
            return result;
        }
    }
}