using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

namespace Clipman.Tests
{
    /// <summary>
    /// The content-addressed cache: identical bytes are stored once, every clip keeps a real file, and
    /// the physical copy is reclaimed only when nothing refers to it.
    /// </summary>
    internal static class FileTransferBlobTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("two clips with the same bytes share one physical copy", IdenticalContentIsStoredOnce);
            run("deleting one clip leaves the other clip's file intact", DeletingOneClipKeepsTheOther);
            run("a blob without references is reclaimed by the sweep", UnreferencedBlobIsReclaimed);
            run("the blob index survives a restart and repairs itself", IndexSurvivesAndRepairs);
        }

        private static string NewRoot()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipBlobs-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            return root;
        }

        private static string WriteVerified(string folder, string name, byte[] payload)
        {
            Directory.CreateDirectory(folder);
            var path = Path.Combine(folder, name);
            File.WriteAllBytes(path, payload);
            return path;
        }

        private static byte[] Payload(int seed)
        {
            var bytes = new byte[4096];
            for (var index = 0; index < bytes.Length; index++) bytes[index] = (byte)((index + seed) % 251);
            return bytes;
        }

        private static void IdenticalContentIsStoredOnce()
        {
            var root = NewRoot();
            try
            {
                var index = new FileTransferBlobIndex(root);
                var payload = Payload(3);
                var digest = FileTransferCrypto.ToHex(FileTransferHashing.HashBytes(payload, 0, payload.Length));
                var first = WriteVerified(Path.Combine(root, "incoming", "clip-a"), "report.pdf", payload);
                var second = WriteVerified(Path.Combine(root, "incoming", "clip-b"), "report.pdf", payload);

                string adopted;
                string reason;
                FileTransferTests.Assert(index.TryAdopt(digest, payload.Length, first, "clip-a", out adopted, out reason),
                    "The first verified copy must join the blob pool: " + reason);
                FileTransferTests.Assert(File.Exists(first), "The clip keeps a real file at its own path.");
                FileTransferTests.Assert(File.Exists(second), "The second clip keeps a real file too.");

                // The second copy is a link to the same blob, so the physical footprint stays one file.
                FileTransferTests.Assert(index.TryAdopt(digest, payload.Length, second, "clip-b", out adopted, out reason),
                    "The second verified copy must adopt the existing blob: " + reason);
                FileTransferTests.Assert(index.Count == 1, "One digest means one blob entry.");
                FileTransferTests.Assert(index.RefCountFor(digest) == 2, "Both clips must be counted as references.");
                FileTransferTests.Assert(index.PhysicalBytes() == payload.Length,
                    "Two clips of the same bytes must occupy the space of one file (" +
                    index.PhysicalBytes() + " bytes).");
                FileTransferTests.Assert(File.ReadAllBytes(first).Length == payload.Length &&
                    File.ReadAllBytes(second).Length == payload.Length,
                    "Both clip files must still read back in full.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void DeletingOneClipKeepsTheOther()
        {
            var root = NewRoot();
            try
            {
                var index = new FileTransferBlobIndex(root);
                var payload = Payload(7);
                var digest = FileTransferCrypto.ToHex(FileTransferHashing.HashBytes(payload, 0, payload.Length));
                var firstFolder = Path.Combine(root, "incoming", "clip-a");
                var secondFolder = Path.Combine(root, "incoming", "clip-b");
                var first = WriteVerified(firstFolder, "same.bin", payload);
                var second = WriteVerified(secondFolder, "same.bin", payload);
                string adopted;
                string reason;
                index.TryAdopt(digest, payload.Length, first, "clip-a", out adopted, out reason);
                index.TryAdopt(digest, payload.Length, second, "clip-b", out adopted, out reason);

                Directory.Delete(firstFolder, true);
                index.ReleaseClip("clip-a");
                index.CollectOrphans();
                FileTransferTests.Assert(File.Exists(second),
                    "Deleting one clip must not take the other clip's file with it.");
                FileTransferTests.Assert(File.ReadAllBytes(second).Length == payload.Length,
                    "The remaining clip must still contain the whole file.");
                FileTransferTests.Assert(index.RefCountFor(digest) == 1,
                    "The deleted clip must stop counting as a reference.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void UnreferencedBlobIsReclaimed()
        {
            var root = NewRoot();
            try
            {
                var index = new FileTransferBlobIndex(root);
                var payload = Payload(11);
                var digest = FileTransferCrypto.ToHex(FileTransferHashing.HashBytes(payload, 0, payload.Length));
                var path = WriteVerified(Path.Combine(root, "incoming", "clip-c"), "only.bin", payload);
                string adopted;
                string reason;
                index.TryAdopt(digest, payload.Length, path, "clip-c", out adopted, out reason);
                FileTransferTests.Assert(index.PhysicalBytes() == payload.Length, "The blob must exist first.");

                index.ReleaseClip("clip-c");
                FileTransferTests.Assert(index.CollectOrphans() == 1, "An unreferenced blob must be reclaimed.");
                FileTransferTests.Assert(index.PhysicalBytes() == 0, "No physical copy may remain.");
                FileTransferTests.Assert(index.Count == 0, "The index entry must be gone.");
                FileTransferTests.Assert(File.Exists(path),
                    "The clip's own file is a real file and must survive the blob being reclaimed.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void IndexSurvivesAndRepairs()
        {
            var root = NewRoot();
            try
            {
                var payload = Payload(17);
                var digest = FileTransferCrypto.ToHex(FileTransferHashing.HashBytes(payload, 0, payload.Length));
                var path = WriteVerified(Path.Combine(root, "incoming", "clip-d"), "kept.bin", payload);
                var index = new FileTransferBlobIndex(root);
                string adopted;
                string reason;
                index.TryAdopt(digest, payload.Length, path, "clip-d", out adopted, out reason);
                index.Save();

                var reloaded = new FileTransferBlobIndex(root);
                FileTransferTests.Assert(reloaded.Count == 1 && reloaded.RefCountFor(digest) == 1,
                    "The index must reload with its digest and references.");

                // A blob deleted behind Paxclip's back must not keep a stale entry alive.
                File.Delete(reloaded.BlobPathFor(digest));
                FileTransferTests.Assert(reloaded.Verify() == 1, "A missing blob must be repaired away.");
                FileTransferTests.Assert(reloaded.Count == 0, "The repaired index must not claim the blob.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }
    }
}