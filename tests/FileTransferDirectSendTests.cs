using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Clipman;

namespace Clipman.Tests
{
    /// <summary>
    /// Phase 2 tests: file-transfer/2 direct send. The wire contract itself is covered by the shared
    /// vectors in tools/file-transfer-vectors; the write path is covered here against a real folder.
    /// </summary>
    internal static class FileTransferDirectSendTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("direct send frames stay out of the v1 pairing range", FramesStayOutOfTheV1Range);
            run("direct send adds OFFERED and DECLINED plus a delivery dimension", StatesCarryDelivery);
            run("offer vectors agree with the contract", OfferVectorsAgree);
            run("stream manifest vectors agree with the contract", StreamManifestVectorsAgree);
            run("the disk entry table matches the in-memory one", DiskIndexKeepsTheSameTable);
            run("manifest windows stay within 512 entries and 1 MiB", WindowsStayBounded);
            run("the scanner plans a stat-only quote with a stable digest", ScannerPlansWithoutReading);
            run("the sender moves a large entry table to disk", SenderSpillsToDisk);
            run("a spilled sender table sends the same files as an in-memory one", SpilledPlanSends);
            run("the direct writer renames a part file only after the digest matches", WriterRenamesAfterDigest);
            run("the direct writer resumes from an aligned prefix and re-hashes it", WriterResumesPrefix);
            run("a file digest mismatch deletes the part file", WriterDeletesOnMismatch);
            run("the offer queue enforces pending and rate limits", QueueEnforcesLimits);
            run("session grants live in memory and expire", GrantsExpire);
            run("direct send writes files only after the offer is accepted", TransferEndToEnd);
            run("declining an offer leaves the destination untouched", DeclineTouchesNothing);
            run("the too-many-entries message offers both detours", TooManyEntriesMessage);
            run("the direct send entry stays inert without a service", EntryRefusesMissingService);
            run("the send target dialog cannot start without a paired device", TargetDialogNeedsADevice);
            run("the queued-offer message names the device and the item count", QueuedMessageNamesTarget);
            run("unfinished parts are recorded, reloaded and removed", PendingPartsRoundTrip);
            run("the pending sweep only removes parts past retention", PendingPartsSweep);
            run("the writer reports the parts an interrupted send left behind", WriterReportsParts);
            run("the same folder resumes and another folder starts over", LandingFollowsTheFolder);
            run("an expired pending record no longer offers a resume", ExpiredRecordStopsTheResume);
        }

        private static void LandingFollowsTheFolder()
        {
            var root = NewTempDirectory("landing");
            try
            {
                var offer = new FileTransferOffer();
                offer.TransferId = "transfer-landing";
                offer.RootName = "资料";
                offer.ChunkSize = FileTransferProtocol.DefaultChunkSize;

                var previous = new FileTransferPendingPartRecord();
                previous.TransferId = offer.TransferId;
                previous.RootPath = Path.Combine(root, "资料 (2)");
                previous.Parts.Add(Path.Combine(root, "资料 (2)", "报告.txt" + FileTransferProtocol.PartSuffix));
                previous.CreatedAtUnixMs = FileTransferProtocol.NowUnixMs();

                FileTransferTests.Assert(
                    string.Equals(FileTransferOfferReceiver.ResolveLanding(offer, root, previous), previous.RootPath, StringComparison.OrdinalIgnoreCase),
                    "The recorded folder is reused so the parts already on disk can resume.");

                var elsewhere = NewTempDirectory("landing-other");
                try
                {
                    var landing = FileTransferOfferReceiver.ResolveLanding(offer, elsewhere, previous);
                    FileTransferTests.Assert(!string.Equals(landing, previous.RootPath, StringComparison.OrdinalIgnoreCase),
                        "Another folder never reuses the old landing.");
                    FileTransferTests.Assert(
                        string.Equals(Path.GetDirectoryName(landing), Path.GetFullPath(elsewhere).TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase),
                        "The new landing sits in the folder the user picked.");
                }
                finally
                {
                    TryDeleteDirectory(elsewhere);
                }

                FileTransferTests.Assert(FileTransferOfferReceiver.SameDirectory(previous.RootPath, root),
                    "A landing directly inside the chosen folder counts as the same place.");
                FileTransferTests.Assert(!FileTransferOfferReceiver.SameDirectory(previous.RootPath, elsewhere),
                    "A different folder is not the same place.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void ExpiredRecordStopsTheResume()
        {
            var root = NewTempDirectory("landing-expired");
            try
            {
                var ledger = Path.Combine(root, "file-transfer-pending.json");
                var part = Path.Combine(root, "甲.txt" + FileTransferProtocol.PartSuffix);
                File.WriteAllText(part, "abc");
                var now = FileTransferProtocol.NowUnixMs();
                var retention = 24L * 3600000L;

                var store = new FileTransferPendingPartsStore(ledger);
                store.RetentionMilliseconds = retention;
                store.Load();
                store.Add("transfer-expired", root, new[] { part }, now - retention - 5000);
                store.Add("transfer-fresh", root, new[] { part }, now);

                FileTransferTests.Assert(store.Find("transfer-expired", now) == null,
                    "A record past the window no longer offers a resume.");
                var fresh = store.Find("transfer-fresh", now);
                FileTransferTests.Assert(fresh != null && fresh.Parts.Count == 1,
                    "A record inside the window is offered for a resume.");
                FileTransferTests.Assert(store.Find("unknown-transfer", now) == null,
                    "An unknown transfer has nothing to resume.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void PendingPartsRoundTrip()
        {
            var root = NewTempDirectory("pending");
            try
            {
                var first = Path.Combine(root, "甲.txt" + FileTransferProtocol.PartSuffix);
                var second = Path.Combine(root, "乙.txt" + FileTransferProtocol.PartSuffix);
                File.WriteAllText(first, "abc");
                File.WriteAllText(second, "de");
                var ledger = Path.Combine(root, "file-transfer-pending.json");
                var now = FileTransferProtocol.NowUnixMs();

                var store = new FileTransferPendingPartsStore(ledger);
                store.Load();
                store.Add("transfer-1", root, new[] { first, second }, now);
                store.Add("transfer-1", root, new[] { first, second }, now);
                FileTransferTests.Assert(store.Count == 1, "A repeated transfer id replaces its record.");
                FileTransferTests.Assert(store.FileCount == 2, "Both parts are tracked.");

                var reloaded = new FileTransferPendingPartsStore(ledger);
                reloaded.Load();
                FileTransferTests.Assert(reloaded.Count == 1, "The ledger survives a reload.");
                var record = reloaded.Records()[0];
                FileTransferTests.Assert(record.TransferId == "transfer-1", "The transfer id is preserved.");
                FileTransferTests.Assert(record.Parts.Count == 2, "Both part paths are preserved.");

                var removed = reloaded.Remove("transfer-1");
                FileTransferTests.Assert(removed == 2, "Removing the record deletes its parts.");
                FileTransferTests.Assert(!File.Exists(first) && !File.Exists(second), "The part files are gone.");
                FileTransferTests.Assert(reloaded.Count == 0, "The ledger is empty afterwards.");

                var after = new FileTransferPendingPartsStore(ledger);
                after.Load();
                FileTransferTests.Assert(after.Count == 0, "The removal is durable.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void PendingPartsSweep()
        {
            var root = NewTempDirectory("pending-sweep");
            try
            {
                var old = Path.Combine(root, "old.txt" + FileTransferProtocol.PartSuffix);
                var fresh = Path.Combine(root, "fresh.txt" + FileTransferProtocol.PartSuffix);
                File.WriteAllText(old, "old");
                File.WriteAllText(fresh, "fresh");
                var ledger = Path.Combine(root, "file-transfer-pending.json");
                var now = FileTransferProtocol.NowUnixMs();
                var retention = 24L * 3600000L;

                var store = new FileTransferPendingPartsStore(ledger);
                store.Load();
                store.Add("old-transfer", root, new[] { old }, now - retention - 1000);
                store.Add("fresh-transfer", root, new[] { fresh }, now);

                var expired = store.Sweep(retention, now);
                FileTransferTests.Assert(expired.Count == 1, "Only the expired record is swept.");
                FileTransferTests.Assert(!File.Exists(old), "Expired parts are deleted.");
                FileTransferTests.Assert(File.Exists(fresh), "Parts inside the window are kept for a resume.");
                FileTransferTests.Assert(store.Count == 1, "The fresh record stays in the ledger.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void WriterReportsParts()
        {
            var root = NewTempDirectory("writer-parts");
            try
            {
                var content = Encoding.UTF8.GetBytes("abcdefgh");
                var entry = new FileTransferStreamEntry();
                entry.EntryId = "e0";
                entry.RelativePath = "报告.txt";
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = content.Length;
                entry.ModifiedUnix = 1765000000;
                entry.Index = 0;

                using (var writer = new FileTransferDirectWriter(root, "报告.txt", false, 4))
                {
                    string reason;
                    string message;
                    long resume;
                    FileTransferTests.Assert(writer.TryPrepare(entry, out reason, out message), "Prepare must succeed: " + reason);
                    FileTransferTests.Assert(writer.TryOpen(entry, out resume, out reason, out message), "Open must succeed: " + reason);

                    var chunk = new byte[4];
                    Array.Copy(content, chunk, 4);
                    var digest = FileTransferHashing.HashBytes(chunk, 0, chunk.Length);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 0, digest, chunk, chunk.Length, out reason, out message),
                        "The first chunk must be written: " + reason);

                    var parts = writer.PartsOnDisk();
                    FileTransferTests.Assert(parts.Count == 1, "An unfinished file leaves exactly one part.");
                    FileTransferTests.Assert(File.Exists(parts[0]), "The reported part exists on disk.");
                    FileTransferTests.Assert(IsPartFile(parts[0]), "The reported path is a part file.");

                    var second = new byte[4];
                    Array.Copy(content, 4, second, 0, 4);
                    var secondDigest = FileTransferHashing.HashBytes(second, 0, second.Length);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 1, secondDigest, second, second.Length, out reason, out message),
                        "The second chunk must be written: " + reason);
                    var finalDigest = FileTransferHashing.HashBytes(content, 0, content.Length);
                    FileTransferTests.Assert(writer.TryComplete(entry, FileTransferProtocol.Hex(finalDigest), content.Length, 1765000000,
                        out reason, out message), "Complete must succeed: " + reason);
                    FileTransferTests.Assert(writer.PartsOnDisk().Count == 0, "A completed file leaves no part behind.");
                }
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static bool IsPartFile(string path)
        {
            return path.EndsWith(FileTransferProtocol.PartSuffix, StringComparison.OrdinalIgnoreCase);
        }

        private static void TryDeleteDirectory(string path)
        {
            try
            {
                if (Directory.Exists(path)) Directory.Delete(path, true);
            }
            catch (Exception ex)
            {
                if (!(ex is IOException || ex is UnauthorizedAccessException)) throw;
            }
        }

        private static void EntryRefusesMissingService()
        {
            FileTransferTests.Assert(
                FileTransferSendPrompt.Send(null, null, new[] { Path.Combine(Path.GetTempPath(), "never-sent.txt") }, "device-a") == null,
                "Without a service nothing is queued.");
        }

        private static void TargetDialogNeedsADevice()
        {
            using (var dialog = new FileTransferSendTargetForm(null, new[] { Path.Combine(Path.GetTempPath(), "never-sent.txt") }, string.Empty))
            {
                FileTransferTests.Assert(dialog.SelectedDeviceId == string.Empty, "No device is selected up front.");
                var send = AllControls(dialog).OfType<Button>()
                    .FirstOrDefault(button => button.Text.Replace("&", string.Empty).IndexOf("here", StringComparison.OrdinalIgnoreCase) >= 0);
                FileTransferTests.Assert(send != null, "The dialog offers a send button.");
                FileTransferTests.Assert(!send.Enabled, "The send button stays disabled while no device is paired.");
            }
        }

        private static void QueuedMessageNamesTarget()
        {
            var activity = new FileTransferActivity();
            activity.PeerName = "MAC-MINI";
            activity.TotalEntries = 3;
            var message = FileTransferSendPrompt.QueuedMessage(activity);
            FileTransferTests.Assert(message.Contains("MAC-MINI"), "The message names the target device.");
            FileTransferTests.Assert(message.Contains("3"), "The message reports how many items were offered.");
            FileTransferTests.Assert(message.Contains("Save"), "The message states that the other device must press Save.");
        }

        private static IEnumerable<Control> AllControls(Control root)
        {
            foreach (Control child in root.Controls)
            {
                yield return child;
                foreach (var nested in AllControls(child)) yield return nested;
            }
        }

        private static string VectorRoot()
        {
            var root = Environment.GetEnvironmentVariable("CLIPMAN_REPO_ROOT");
            if (string.IsNullOrEmpty(root))
            {
                throw new InvalidOperationException("CLIPMAN_REPO_ROOT must point at the repository root.");
            }
            return Path.Combine(root, "tools", "file-transfer-vectors");
        }

        private static void FramesStayOutOfTheV1Range()
        {
            FileTransferTests.Assert(FileTransferFrames.PairAccepted == 16, "v1 pairing keeps frame 16.");
            FileTransferTests.Assert(FileTransferFrames.Offer == 21, "OFFER is frame 21 (ADR-013).");
            FileTransferTests.Assert(FileTransferFrames.OfferResult == 22, "OFFER_RESULT is frame 22.");
            FileTransferTests.Assert(FileTransferFrames.ManifestPart == 23, "MANIFEST_PART is frame 23.");
            FileTransferTests.Assert(FileTransferFrames.ManifestWindowAck == 24, "MANIFEST_WINDOW_ACK is frame 24.");
            FileTransferTests.Assert(FileTransferFrames.ManifestEnd == 25, "MANIFEST_END is frame 25.");
            FileTransferTests.Assert(FileTransferProtocol.ProtocolIdV2 == "file-transfer/2", "The v2 protocol id is stable.");
            FileTransferTests.Assert(FileTransferProtocol.PartSuffix == ".clipvault-part", "The part suffix stays .clipvault-part.");
            FileTransferTests.Assert(FileTransferProtocol.ManifestWindowMaximumEntries == 512, "A window holds at most 512 entries.");
        }

        private static void StatesCarryDelivery()
        {
            FileTransferTests.Assert(FileTransferStates.ToWire(FileTransferTaskState.Offered) == "OFFERED", "OFFERED is on the wire.");
            FileTransferTests.Assert(FileTransferStates.ToWire(FileTransferTaskState.Declined) == "DECLINED", "DECLINED is on the wire.");

            FileTransferTaskState parsed;
            FileTransferTests.Assert(FileTransferStates.TryParse("OFFERED", out parsed) && parsed == FileTransferTaskState.Offered, "OFFERED parses back.");
            FileTransferTests.Assert(FileTransferStates.TryParse("DECLINED", out parsed) && parsed == FileTransferTaskState.Declined, "DECLINED parses back.");

            FileTransferTests.Assert(
                FileTransferStates.CanTransition(FileTransferTaskState.Created, FileTransferTaskState.Offered),
                "A direct send goes Created -> Offered.");
            FileTransferTests.Assert(
                FileTransferStates.CanTransition(FileTransferTaskState.Offered, FileTransferTaskState.Accepted),
                "Offered -> Accepted must be allowed.");
            FileTransferTests.Assert(
                FileTransferStates.CanTransition(FileTransferTaskState.Offered, FileTransferTaskState.Declined),
                "Offered -> Declined must be allowed.");
            FileTransferTests.Assert(
                FileTransferStates.CanTransition(FileTransferTaskState.Offered, FileTransferTaskState.Expired),
                "An unanswered offer may expire.");
            FileTransferTests.Assert(
                !FileTransferStates.CanTransition(FileTransferTaskState.Declined, FileTransferTaskState.Transferring),
                "Declined is a dead end; nothing is ever transferred.");

            FileTransferTests.Assert(
                FileTransferStates.IsTerminal(FileTransferTaskState.Completed, FileTransferDelivery.Direct),
                "A direct transfer ends at COMPLETED.");
            FileTransferTests.Assert(
                !FileTransferStates.IsTerminal(FileTransferTaskState.Completed, FileTransferDelivery.Clipboard),
                "A clipboard transfer still needs CLIPBOARD_READY.");
            FileTransferTests.Assert(
                FileTransferStates.IsTerminal(FileTransferTaskState.Declined, FileTransferDelivery.Direct),
                "Declined is terminal for a direct send.");
            FileTransferTests.Assert(
                !FileTransferStates.IsTerminal(FileTransferTaskState.Completed),
                "The public entry point keeps the clipboard meaning.");
        }

        private static void OfferVectorsAgree()
        {
            var path = Path.Combine(VectorRoot(), "offer-cases.json");
            FileTransferTests.Assert(File.Exists(path), "offer-cases.json is required.");
            var json = File.ReadAllText(path, Encoding.UTF8);
            var doc = FileTransferJson.ParseObject(json);
            var cases = FileTransferJson.GetArray(doc, "cases");
            FileTransferTests.Assert(cases.Count == 15, "The offer vector keeps 15 cases.");
            var failures = new List<string>();
            var seen = 0;
            for (var index = 0; index < cases.Count; index++)
            {
                var item = cases[index] as IDictionary<string, object>;
                if (item == null) continue;
                var name = FileTransferJson.GetString(item, "name", "#" + index);
                var offerMap = item["offer"] as IDictionary<string, object>;
                FileTransferTests.Assert(offerMap != null, "Every offer case carries an offer object.");
                var expect = item["expect"] as IDictionary<string, object>;
                var expectedOk = FileTransferJson.GetBool(expect, "ok", false);
                var expectedReason = FileTransferJson.GetString(expect, "reason", string.Empty);

                string error;
                var offer = FileTransferOffer.FromJson(FileTransferJson.Write(offerMap), out error);
                if (offer == null)
                {
                    failures.Add(name + ": unparsable offer: " + error);
                    continue;
                }
                string reason;
                string message;
                var ok = offer.TryValidate(FileTransferLimits.V2(), FileTransferProtocol.NowUnixMs(), null, out reason, out message);
                seen++;
                if (ok != expectedOk)
                {
                    failures.Add(name + ": expected ok=" + expectedOk + " but got " + ok + " (" + reason + ")");
                    continue;
                }
                if (!expectedOk && !string.Equals(reason, expectedReason, StringComparison.Ordinal))
                {
                    failures.Add(name + ": expected reason " + expectedReason + " but got " + reason);
                }
            }
            FileTransferTests.Assert(seen == cases.Count, "Every offer case must be exercised.");
            FileTransferTests.Assert(failures.Count == 0, "Offer vectors disagree: " + string.Join("; ", failures.ToArray()));

            // The free-space rule is not in the vectors because it needs a destination volume.
            var full = new FileTransferOffer();
            full.TransferId = "0123456789abcdef0123456789abcdef";
            full.RootName = "资料";
            full.TopLevel.Add("资料");
            full.EntriesEstimate = 1;
            full.BytesEstimate = 10L * 1024 * 1024 * 1024;
            full.CreatedUnixMs = FileTransferProtocol.NowUnixMs();
            full.ExpiresUnixMs = FileTransferProtocol.NowUnixMs() + FileTransferProtocol.OfferTtlMilliseconds;
            string tightReason;
            string tightMessage;
            FileTransferTests.Assert(
                !full.TryValidate(FileTransferLimits.V2(), FileTransferProtocol.NowUnixMs(), 1024L, out tightReason, out tightMessage) &&
                tightReason == "no_disk_space",
                "A full destination must be refused with no_disk_space.");
            FileTransferTests.Assert(
                full.TryValidate(FileTransferLimits.V2(), FileTransferProtocol.NowUnixMs(), long.MaxValue, out tightReason, out tightMessage),
                "An unknown estimate never blocks on free space.");
        }

        private static void StreamManifestVectorsAgree()
        {
            var path = Path.Combine(VectorRoot(), "stream-manifest-cases.json");
            FileTransferTests.Assert(File.Exists(path), "stream-manifest-cases.json is required.");
            var doc = FileTransferJson.ParseObject(File.ReadAllText(path, Encoding.UTF8));
            var cases = FileTransferJson.GetArray(doc, "cases");
            FileTransferTests.Assert(cases.Count == 9, "The stream manifest vector keeps 9 cases.");
            var failures = new List<string>();
            for (var index = 0; index < cases.Count; index++)
            {
                var item = cases[index] as IDictionary<string, object>;
                if (item == null) continue;
                var name = FileTransferJson.GetString(item, "name", "#" + index);
                var expect = item["expect"] as IDictionary<string, object>;
                var expectedOk = FileTransferJson.GetBool(expect, "ok", false);
                var expectedReason = FileTransferJson.GetString(expect, "reason", string.Empty);
                var endMap = item["end"] as IDictionary<string, object>;

                var table = new FileTransferStreamIndex(FileTransferLimits.V2());
                string reason = string.Empty;
                string message = string.Empty;
                var failed = false;
                var windows = FileTransferJson.GetArray(item, "windows");
                for (var w = 0; w < windows.Count && !failed; w++)
                {
                    var windowMap = windows[w] as IDictionary<string, object>;
                    var window = FileTransferManifestWindow.FromJson(FileTransferJson.Write(windowMap), out message);
                    if (window == null)
                    {
                        failures.Add(name + ": unparsable window: " + message);
                        failed = true;
                        break;
                    }
                    int firstIndex;
                    if (!table.AppendWindow(window, out firstIndex, out reason, out message))
                    {
                        failed = true;
                    }
                }

                var ok = false;
                if (!failed)
                {
                    var end = FileTransferManifestEnd.FromJson(FileTransferJson.Write(endMap), out message);
                    ok = end != null && table.TryFinish(end, out reason, out message);
                }
                if (ok != expectedOk)
                {
                    failures.Add(name + ": expected ok=" + expectedOk + " but got " + ok + " (" + reason + ")");
                    continue;
                }
                if (!expectedOk)
                {
                    if (!string.Equals(reason, expectedReason, StringComparison.Ordinal))
                    {
                        failures.Add(name + ": expected reason " + expectedReason + " but got " + reason);
                    }
                    continue;
                }
                var expectedDigest = FileTransferJson.GetString(endMap, "manifest_digest", string.Empty);
                if (!string.Equals(table.ComputeDigest(), expectedDigest, StringComparison.Ordinal))
                {
                    failures.Add(name + ": digest mismatch, got " + table.ComputeDigest());
                }
            }
            FileTransferTests.Assert(failures.Count == 0, "Stream manifest vectors disagree: " + string.Join("; ", failures.ToArray()));
        }

        /// <summary>
        /// ADR-003 keeps the receiver's table on disk. The two tables must be indistinguishable from
        /// the protocol layer's point of view: same order, same counters, same digest, same refusals.
        /// </summary>
        private static void DiskIndexKeepsTheSameTable()
        {
            var root = NewTempDirectory("index");
            var spill = Path.Combine(root, "spill");
            try
            {
                var entries = new List<FileTransferStreamEntry>();
                var folder = new FileTransferStreamEntry();
                folder.EntryId = "d0";
                folder.RelativePath = "资料";
                folder.Type = FileTransferProtocol.EntryDirectory;
                entries.Add(folder);
                for (var index = 0; index < 1200; index++)
                {
                    var entry = new FileTransferStreamEntry();
                    entry.EntryId = "e" + index;
                    entry.RelativePath = "资料/文件-" + index.ToString("D4") + ".txt";
                    entry.Type = FileTransferProtocol.EntryFile;
                    entry.Size = index % 7 == 0 ? 0 : 1024 + index;
                    entry.ModifiedUnix = 1765000000 + index;
                    entries.Add(entry);
                }
                var windows = FileTransferStreamScanner.BuildWindows(entries);
                FileTransferTests.Assert(windows.Count == 3, "1201 entries need three windows, got " + windows.Count);

                var memory = new FileTransferStreamIndex(FileTransferLimits.V2());
                var disk = new FileTransferStreamIndex(FileTransferLimits.V2(), spill);
                try
                {
                    string reason;
                    string message;
                    for (var index = 0; index < windows.Count; index++)
                    {
                        int memoryFirst;
                        int diskFirst;
                        FileTransferTests.Assert(memory.AppendWindow(windows[index], out memoryFirst, out reason, out message),
                            "The memory table must accept window " + index + ": " + reason);
                        FileTransferTests.Assert(disk.AppendWindow(windows[index], out diskFirst, out reason, out message),
                            "The disk table must accept window " + index + ": " + reason);
                        FileTransferTests.Assert(memoryFirst == diskFirst, "Both tables number the first entry the same way.");
                    }
                    FileTransferTests.Assert(disk.Count == memory.Count, "Both tables hold the same number of entries.");
                    FileTransferTests.Assert(disk.ComputeDigest() == memory.ComputeDigest(), "Both tables hash to the same digest.");
                    FileTransferTests.Assert(disk.TotalBytes() == memory.TotalBytes(), "Both tables add up the same bytes.");
                    FileTransferTests.Assert(disk.FileCount() == memory.FileCount(), "Both tables count the same files.");
                    FileTransferTests.Assert(disk.DirectoryCount() == memory.DirectoryCount(), "Both tables count the same folders.");

                    for (var index = 0; index < memory.Count; index++)
                    {
                        var left = memory.Get(index);
                        var right = disk.Get(index);
                        FileTransferTests.Assert(right != null, "The disk table must return entry " + index + ".");
                        FileTransferTests.Assert(left.RelativePath == right.RelativePath &&
                            left.Type == right.Type && left.IsDirectory == right.IsDirectory &&
                            left.Size == right.Size && left.ModifiedUnix == right.ModifiedUnix &&
                            left.Index == right.Index,
                            "The disk table must round-trip entry " + index + " unchanged.");
                    }
                    FileTransferTests.Assert(disk.Get(-1) == null && disk.Get(disk.Count) == null, "Out of range reads return nothing.");

                    var duplicate = new FileTransferManifestWindow();
                    duplicate.Window = windows.Count;
                    var repeated = new FileTransferStreamEntry();
                    repeated.EntryId = "x0";
                    repeated.RelativePath = "资料/文件-0007.txt";
                    repeated.Type = FileTransferProtocol.EntryFile;
                    repeated.Size = 1;
                    duplicate.Entries.Add(repeated);
                    int ignored;
                    FileTransferTests.Assert(!disk.AppendWindow(duplicate, out ignored, out reason, out message) && reason == "duplicate_path",
                        "The disk table still refuses a repeated name, got " + reason);
                    FileTransferTests.Assert(disk.Count == memory.Count, "A refused window leaves the table alone.");

                    var orphan = new FileTransferManifestWindow();
                    orphan.Window = windows.Count;
                    var child = new FileTransferStreamEntry();
                    child.EntryId = "x1";
                    child.RelativePath = "缺失/子项.txt";
                    child.Type = FileTransferProtocol.EntryFile;
                    child.Size = 1;
                    orphan.Entries.Add(child);
                    FileTransferTests.Assert(!disk.AppendWindow(orphan, out ignored, out reason, out message) && reason == "parent_directory_missing",
                        "The disk table still refuses a child without its folder, got " + reason);

                    var end = memory.BuildEnd();
                    FileTransferTests.Assert(disk.TryFinish(end, out reason, out message), "The disk table accepts the end this side built: " + reason);
                }
                finally
                {
                    disk.Dispose();
                    memory.Dispose();
                }
                FileTransferTests.Assert(!Directory.Exists(spill), "Disposing the disk table removes its spill directory.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void WindowsStayBounded()
        {
            var entries = new List<FileTransferStreamEntry>();
            for (var index = 0; index < 1200; index++)
            {
                var entry = new FileTransferStreamEntry();
                entry.EntryId = "e" + index;
                entry.RelativePath = "资料/文件-" + index.ToString("D5") + ".txt";
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = 1024;
                entry.ModifiedUnix = 1765000000;
                entry.Index = index;
                entries.Add(entry);
            }
            var windows = FileTransferStreamScanner.BuildWindows(entries);
            FileTransferTests.Assert(windows.Count == 3, "1200 entries need three windows, got " + windows.Count);
            var total = 0;
            for (var index = 0; index < windows.Count; index++)
            {
                total += windows[index].Entries.Count;
                FileTransferTests.Assert(windows[index].Entries.Count <= 512, "A window never exceeds 512 entries.");
                FileTransferTests.Assert(windows[index].Window == index, "Windows are numbered in order.");
                var bytes = Encoding.UTF8.GetByteCount(windows[index].ToJson());
                FileTransferTests.Assert(bytes <= FileTransferProtocol.ManifestWindowMaximumBytes,
                    "A window never exceeds the 1 MiB control-frame ceiling, got " + bytes);
            }
            FileTransferTests.Assert(total == entries.Count, "Every entry must land in exactly one window.");
        }

        private static void ScannerPlansWithoutReading()
        {
            var root = NewTempDirectory("plan");
            try
            {
                var tree = Path.Combine(root, "资料");
                Directory.CreateDirectory(Path.Combine(tree, "空目录"));
                File.WriteAllText(Path.Combine(tree, "alpha.txt"), "abc");
                File.WriteAllText(Path.Combine(tree, "中文 名称.txt"), string.Empty);

                string reason;
                string message;
                var plan = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    FileTransferProtocol.DefaultChunkSize, FileTransferProtocol.NowUnixMs(), out reason, out message);
                FileTransferTests.Assert(plan != null, "The plan must exist: " + reason + " " + message);
                FileTransferTests.Assert(plan.Entries.Count == 4, "Two folders and two files, got " + plan.Entries.Count);
                FileTransferTests.Assert(plan.Offer.Layout == "single_root", "One folder is a single-root send.");
                FileTransferTests.Assert(plan.Offer.RootName == "资料", "The root name is the folder name.");
                FileTransferTests.Assert(plan.Offer.EntriesEstimate == 4, "The quote counts every entry.");
                FileTransferTests.Assert(plan.Offer.BytesEstimate == 3, "The quote adds up the file sizes.");
                FileTransferTests.Assert(plan.Entries[0].RelativePath == "资料", "The root folder is declared first.");
                FileTransferTests.Assert(plan.Entries[0].IsDirectory, "The root folder is a directory entry.");

                var index = new FileTransferStreamIndex(FileTransferLimits.V2());
                int firstIndex;
                var window = new FileTransferManifestWindow();
                for (var position = 0; position < plan.Entries.Count; position++) window.Entries.Add(plan.Entries[position]);
                FileTransferTests.Assert(index.AppendWindow(window, out firstIndex, out reason, out message),
                    "The plan must be a valid manifest: " + reason);
                FileTransferTests.Assert(index.ComputeDigest() == plan.BuildEnd(1).ManifestDigest,
                    "Both sides must agree on the digest.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        /// <summary>
        /// ADR-003: past the threshold the sending side keeps its rows on disk. What the other side
        /// sees must not change: same rows, same windows, same digest, same source paths.
        /// </summary>
        private static void SenderSpillsToDisk()
        {
            var root = NewTempDirectory("spill-plan");
            try
            {
                var tree = Path.Combine(root, "资料");
                Directory.CreateDirectory(Path.Combine(tree, "空目录"));
                for (var index = 0; index < 40; index++)
                {
                    File.WriteAllText(Path.Combine(tree, "文件-" + index.ToString("D2") + ".txt"),
                        new string('x', index * 3));
                }
                var spillRoot = Path.Combine(root, "spill");
                string reason;
                string message;

                var spilled = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    FileTransferProtocol.DefaultChunkSize, FileTransferProtocol.NowUnixMs(), spillRoot, 8,
                    out reason, out message);
                FileTransferTests.Assert(spilled != null, "The spilled plan must exist: " + reason + " " + message);
                try
                {
                    FileTransferTests.Assert(spilled.Spilled, "42 entries over a threshold of 8 must live on disk.");
                    FileTransferTests.Assert(Directory.Exists(spilled.SpillDirectory), "The spill directory exists while the quote is live.");
                    FileTransferTests.Assert(spilled.Count == 42, "Two folders and forty files, got " + spilled.Count);

                    var memory = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                        FileTransferProtocol.DefaultChunkSize, FileTransferProtocol.NowUnixMs(), spillRoot, int.MaxValue,
                        out reason, out message);
                    FileTransferTests.Assert(memory != null, "The in-memory plan must exist: " + reason);
                    try
                    {
                        FileTransferTests.Assert(!memory.Spilled, "A threshold that is never reached keeps the rows in memory.");
                        FileTransferTests.Assert(memory.Count == spilled.Count, "Both plans index the same number of rows.");
                        FileTransferTests.Assert(memory.FileCount() == spilled.FileCount(), "Both plans count the same files.");
                        FileTransferTests.Assert(memory.TotalBytes() == spilled.TotalBytes(), "Both plans add up the same bytes.");

                        for (var index = 0; index < memory.Count; index++)
                        {
                            var left = memory.Entries[index];
                            var right = spilled.Entries[index];
                            FileTransferTests.Assert(right != null, "The spilled plan must return entry " + index + ".");
                            FileTransferTests.Assert(left.RelativePath == right.RelativePath &&
                                left.Type == right.Type && left.Size == right.Size &&
                                left.ModifiedUnix == right.ModifiedUnix && left.Index == right.Index,
                                "The spilled table must round-trip entry " + index + " unchanged.");
                            FileTransferTests.Assert(memory.SourceOf(index) == spilled.SourceOf(index),
                                "The source path of entry " + index + " must survive the spill.");
                        }

                        var spilledWindows = FileTransferStreamScanner.BuildWindows(spilled.Count,
                            delegate(int index) { return spilled.Entries[index]; });
                        var memoryWindows = FileTransferStreamScanner.BuildWindows(memory.Entries.Count,
                            delegate(int index) { return memory.Entries[index]; });
                        FileTransferTests.Assert(spilledWindows.Count == memoryWindows.Count,
                            "Where the rows live must not change the window split.");
                        for (var index = 0; index < memoryWindows.Count; index++)
                        {
                            FileTransferTests.Assert(memoryWindows[index].ToJson() == spilledWindows[index].ToJson(),
                                "Window " + index + " must be identical on both tables.");
                        }
                        FileTransferTests.Assert(memory.BuildEnd(memoryWindows.Count).ManifestDigest ==
                            spilled.BuildEnd(spilledWindows.Count).ManifestDigest,
                            "The digest must not depend on where the rows live.");
                    }
                    finally
                    {
                        memory.Dispose();
                    }
                }
                finally
                {
                    spilled.Dispose();
                }
                FileTransferTests.Assert(!Directory.Exists(spillRoot) || Directory.GetDirectories(spillRoot).Length == 0,
                    "Disposing a plan removes its spill directory.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        /// <summary>
        /// The whole point of spilling: a quote whose rows never sit in memory still transfers, and
        /// the receiving side accepts it, which means every window and the final digest agreed.
        /// </summary>
        private static void SpilledPlanSends()
        {
            var source = NewTempDirectory("spilled-source");
            var destination = NewTempDirectory("spilled-destination");
            FileTransferIdentity sender = null;
            FileTransferIdentity receiver = null;
            try
            {
                var tree = Path.Combine(source, "资料");
                Directory.CreateDirectory(Path.Combine(tree, "甲"));
                Directory.CreateDirectory(Path.Combine(tree, "乙"));
                Directory.CreateDirectory(Path.Combine(tree, "空目录"));
                const int count = 520;
                for (var index = 0; index < count; index++)
                {
                    var folder = index % 2 == 0 ? "甲" : "乙";
                    File.WriteAllText(Path.Combine(tree, folder, "文件-" + index.ToString("D4") + ".txt"),
                        index % 5 == 0 ? string.Empty : new string((char)('a' + index % 26), index % 900));
                }

                string reason;
                string message;
                var plan = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    64 * 1024, FileTransferProtocol.NowUnixMs(), Path.Combine(source, "spill"), 16,
                    out reason, out message);
                FileTransferTests.Assert(plan != null, "The plan must exist: " + reason + " " + message);
                try
                {
                    FileTransferTests.Assert(plan.Spilled, "524 entries over a threshold of 16 must live on disk.");
                    var windows = FileTransferStreamScanner.BuildWindows(plan.Count,
                        delegate(int index) { return plan.Entries[index]; });
                    FileTransferTests.Assert(windows.Count > 1,
                        "Five hundred and twenty four entries must need more than one window, got " + windows.Count);

                    sender = FileTransferIdentity.LoadOrCreate(NewTempDirectory("spilled-idsender"), "Sender");
                    receiver = FileTransferIdentity.LoadOrCreate(NewTempDirectory("spilled-idreceiver"), "Receiver");

                    var pipe = new DuplexPipe();
                    FileTransferSessionResult received = null;
                    Exception receiverFailure = null;
                    var approver = new FixedApprover(destination);
                    var thread = new Thread(delegate()
                    {
                        try
                        {
                            var helloFrame = FileTransferFrames.Read(pipe.Receiver);
                            FileTransferHello hello = null;
                            string helloError = string.Empty;
                            FileTransferTests.Assert(helloFrame != null &&
                                FileTransferHello.TryParse(helloFrame.PayloadText, true, out hello, out helloError),
                                "The greeting must parse as v2: " + helloError);
                            received = FileTransferOfferReceiver.Receive(pipe.Receiver, hello, receiver, approver, null,
                                FileTransferLimits.V2(), sender.CertificatePin, "127.0.0.1", false, null, null);
                        }
                        catch (Exception ex)
                        {
                            receiverFailure = ex;
                        }
                    });
                    thread.IsBackground = true;
                    thread.Start();

                    var sent = FileTransferOfferSender.Send(pipe.Sender, sender, plan, receiver.DeviceId, null,
                        "127.0.0.1", null, null);
                    FileTransferTests.Assert(thread.Join(60000), "The receiving side must finish.");
                    if (receiverFailure != null) throw new InvalidOperationException("Receiver failed: " + receiverFailure.Message, receiverFailure);
                    FileTransferTests.Assert(sent.State == FileTransferTaskState.Completed,
                        "The sender must finish COMPLETED, got " + sent.State + " / " + sent.Reason + " " + sent.Message);
                    FileTransferTests.Assert(received.State == FileTransferTaskState.Completed,
                        "A spilled manifest must satisfy the receiver, got " + received.State + " / " + received.Reason + " " + received.Message);

                    var landed = Path.Combine(destination, "资料");
                    var landedFiles = Directory.GetFiles(landed, "*", SearchOption.AllDirectories);
                    FileTransferTests.Assert(landedFiles.Length == count,
                        "Every file must land, got " + landedFiles.Length + " of " + count);
                    FileTransferTests.Assert(Directory.Exists(Path.Combine(landed, "空目录")), "The empty folder is recreated.");
                    FileTransferTests.Assert(File.ReadAllText(Path.Combine(landed, "甲", "文件-0000.txt")) == string.Empty,
                        "An empty file keeps its zero length.");
                    var sample = File.ReadAllText(Path.Combine(landed, "乙", "文件-0519.txt"));
                    FileTransferTests.Assert(sample.Length == 519 % 900,
                        "A sample file keeps its exact length, got " + sample.Length);
                }
                finally
                {
                    var spill = plan.SpillDirectory;
                    plan.Dispose();
                    FileTransferTests.Assert(spill == null || !Directory.Exists(spill),
                        "The spilled table is removed once the plan is disposed.");
                }
            }
            finally
            {
                if (sender != null) sender.Dispose();
                if (receiver != null) receiver.Dispose();
                FileTransferTests.TryDeleteDirectory(source);
                FileTransferTests.TryDeleteDirectory(destination);
            }
        }

        private static void WriterRenamesAfterDigest()
        {
            var root = NewTempDirectory("writer");
            try
            {
                var content = Encoding.UTF8.GetBytes("abcdefgh");
                var entry = new FileTransferStreamEntry();
                entry.EntryId = "e0";
                entry.RelativePath = "资料.txt";
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = content.Length;
                entry.ModifiedUnix = 1765000000;
                entry.Index = 0;

                using (var writer = new FileTransferDirectWriter(root, "资料.txt", false, 4))
                {
                    string reason;
                    string message;
                    FileTransferTests.Assert(writer.TryPrepare(entry, out reason, out message), "Prepare must succeed: " + reason);
                    long resume;
                    FileTransferTests.Assert(writer.TryOpen(entry, out resume, out reason, out message), "Open must succeed: " + reason);
                    FileTransferTests.Assert(resume == 0, "A fresh file starts at zero.");

                    var chunk = new byte[Math.Min(content.Length, 4)];
                    Array.Copy(content, chunk, chunk.Length);
                    var digest = FileTransferHashing.HashBytes(chunk, 0, chunk.Length);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 0, digest, chunk, chunk.Length, out reason, out message),
                        "The first chunk must be written: " + reason);

                    var second = new byte[content.Length - chunk.Length];
                    Array.Copy(content, chunk.Length, second, 0, second.Length);
                    var secondDigest = FileTransferHashing.HashBytes(second, 0, second.Length);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 1, secondDigest, second, second.Length, out reason, out message),
                        "The second chunk must be written: " + reason);

                    var partPath = Path.Combine(root, "资料.txt" + FileTransferProtocol.PartSuffix);
                    FileTransferTests.Assert(File.Exists(partPath), "Data lives in the part file first.");
                    FileTransferTests.Assert(!File.Exists(Path.Combine(root, "资料.txt")), "The final name stays free until the end.");

                    var finalDigest = FileTransferHashing.HashBytes(content, 0, content.Length);
                    FileTransferTests.Assert(writer.TryComplete(entry, FileTransferProtocol.Hex(finalDigest), content.Length, 1765000000,
                        out reason, out message), "Complete must succeed: " + reason);
                    FileTransferTests.Assert(!File.Exists(partPath), "The part file is renamed away.");
                    FileTransferTests.Assert(File.ReadAllText(Path.Combine(root, "资料.txt")) == "abcdefgh",
                        "The file content survives the round trip.");

                    var wrong = FileTransferHashing.HashBytes(Encoding.UTF8.GetBytes("other"), 0, 5);
                    var secondEntry = new FileTransferStreamEntry();
                    secondEntry.EntryId = "e1";
                    secondEntry.RelativePath = "again.txt";
                    secondEntry.Type = FileTransferProtocol.EntryFile;
                    secondEntry.Size = 5;
                    secondEntry.Index = 1;
                    FileTransferTests.Assert(writer.TryPrepare(secondEntry, out reason, out message), "Prepare the second file: " + reason);
                    FileTransferTests.Assert(writer.TryOpen(secondEntry, out resume, out reason, out message), "Open the second file: " + reason);
                    FileTransferTests.Assert(writer.TryWriteChunk(secondEntry, 0, wrong, Encoding.UTF8.GetBytes("other"), 5, out reason, out message),
                        "The chunk itself matches its own digest.");
                    FileTransferTests.Assert(!writer.TryComplete(secondEntry, FileTransferProtocol.Hex(finalDigest), 5, 1765000000, out reason, out message),
                        "A wrong digest must fail the file.");
                    FileTransferTests.Assert(reason == "file_digest_mismatch" || reason == "source_changed",
                        "A mismatch reports a stable reason, got " + reason);
                }
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void WriterResumesPrefix()
        {
            var root = NewTempDirectory("resume");
            try
            {
                var content = new byte[1024];
                for (var index = 0; index < content.Length; index++) content[index] = (byte)(index % 251);
                var entry = new FileTransferStreamEntry();
                entry.EntryId = "e0";
                entry.RelativePath = "big.bin";
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = content.Length;
                entry.Index = 0;

                var partPath = Path.Combine(root, "big.bin" + FileTransferProtocol.PartSuffix);
                var prefix = new byte[600];
                Array.Copy(content, prefix, 600);
                File.WriteAllBytes(partPath, prefix); // 600 bytes, chunk size 512 -> aligned to 512

                using (var writer = new FileTransferDirectWriter(root, "big.bin", false, 512))
                {
                    string reason;
                    string message;
                    FileTransferTests.Assert(writer.TryPrepare(entry, out reason, out message), "Prepare must succeed: " + reason);
                    long resume;
                    FileTransferTests.Assert(writer.TryOpen(entry, out resume, out reason, out message), "Open must succeed: " + reason);
                    FileTransferTests.Assert(resume == 512, "A misaligned tail is cut back to a chunk boundary, got " + resume);
                    FileTransferTests.Assert(writer.WasResumed(0), "The writer must report that it resumed.");

                    var second = new byte[512];
                    Array.Copy(content, 512, second, 0, 512);
                    var digest = FileTransferHashing.HashBytes(second, 0, 512);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 1, digest, second, 512, out reason, out message),
                        "The remaining chunk must be written: " + reason);
                    var full = FileTransferHashing.HashBytes(content, 0, content.Length);
                    FileTransferTests.Assert(writer.TryComplete(entry, FileTransferProtocol.Hex(full), content.Length, 0, out reason, out message),
                        "Complete must succeed after a resume: " + reason);
                    FileTransferTests.Assert(Directory.GetFiles(root, "big.bin").Length == 1, "The finished file exists once.");
                }
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void WriterDeletesOnMismatch()
        {
            var root = NewTempDirectory("mismatch");
            try
            {
                var entry = new FileTransferStreamEntry();
                entry.EntryId = "e0";
                entry.RelativePath = "bad.bin";
                entry.Type = FileTransferProtocol.EntryFile;
                entry.Size = 4;
                entry.Index = 0;
                using (var writer = new FileTransferDirectWriter(root, "bad.bin", false, 4096))
                {
                    string reason;
                    string message;
                    FileTransferTests.Assert(writer.TryPrepare(entry, out reason, out message), "Prepare: " + reason);
                    long resume;
                    FileTransferTests.Assert(writer.TryOpen(entry, out resume, out reason, out message), "Open: " + reason);
                    var data = new byte[] { 1, 2, 3, 4 };
                    var digest = FileTransferHashing.HashBytes(data, 0, 4);
                    FileTransferTests.Assert(writer.TryWriteChunk(entry, 0, digest, data, 4, out reason, out message), "Write: " + reason);
                    var wrong = FileTransferHashing.HashBytes(new byte[] { 9 }, 0, 1);
                    FileTransferTests.Assert(!writer.TryComplete(entry, FileTransferProtocol.Hex(wrong), 4, 1, out reason, out message),
                        "A bad digest must not finish the file.");
                    FileTransferTests.Assert(reason == "file_digest_mismatch", "The reason is file_digest_mismatch, got " + reason);
                    FileTransferTests.Assert(!File.Exists(Path.Combine(root, "bad.bin" + FileTransferProtocol.PartSuffix)),
                        "A rejected file leaves no part behind for a resume.");
                }
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void QueueEnforcesLimits()
        {
            var queue = new FileTransferOfferQueue();
            var now = FileTransferProtocol.NowUnixMs();
            string reason;
            string message;
            FileTransferTests.Assert(queue.TryBegin("device-a", now, out reason, out message), "The first offer is accepted.");
            FileTransferTests.Assert(queue.TryBegin("device-b", now, out reason, out message), "The second offer is accepted.");
            FileTransferTests.Assert(!queue.TryBegin("device-c", now, out reason, out message), "A third pending offer is refused.");
            FileTransferTests.Assert(reason == "busy", "The third pending offer reports busy.");
            queue.End();
            queue.End();

            FileTransferTests.Assert(queue.TryBegin("device-d", now, out reason, out message), "Slots are reusable.");
            queue.End();
            FileTransferTests.Assert(queue.TryBegin("device-d", now + 10, out reason, out message), "Second offer from one device.");
            queue.End();
            FileTransferTests.Assert(queue.TryBegin("device-d", now + 20, out reason, out message), "Third offer from one device.");
            queue.End();
            FileTransferTests.Assert(!queue.TryBegin("device-d", now + 30, out reason, out message), "A fourth offer in a minute is refused.");
            FileTransferTests.Assert(reason == "too_many_offers", "The rate limit reports too_many_offers.");
            FileTransferTests.Assert(queue.TryBegin("device-d", now + FileTransferProtocol.OfferRateLimitWindowMilliseconds + 100, out reason, out message),
                "The rate limit window slides.");
            queue.End();
        }

        private static void GrantsExpire()
        {
            var grants = new FileTransferSessionGrant();
            var now = FileTransferProtocol.NowUnixMs();
            grants.Grant("pin-a", now, 60000);
            FileTransferTests.Assert(grants.IsGranted("pin-a", now + 1000), "A fresh grant is valid.");
            FileTransferTests.Assert(!grants.IsGranted("pin-a", now + 61000), "An expired grant is refused.");
            FileTransferTests.Assert(!grants.IsGranted("pin-b", now + 1000), "An unknown pin is refused.");
            grants.Revoke("pin-a");
            FileTransferTests.Assert(grants.Count == 0, "Revoking removes the grant.");
        }

        private static void TransferEndToEnd()
        {
            var source = NewTempDirectory("source");
            var destination = NewTempDirectory("destination");
            FileTransferIdentity sender = null;
            FileTransferIdentity receiver = null;
            try
            {
                var tree = Path.Combine(source, "资料");
                Directory.CreateDirectory(Path.Combine(tree, "空目录"));
                File.WriteAllText(Path.Combine(tree, "alpha.txt"), "abc");
                File.WriteAllText(Path.Combine(tree, "中文 名称.txt"), string.Empty);

                string reason;
                string message;
                var plan = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    64 * 1024, FileTransferProtocol.NowUnixMs(), out reason, out message);
                FileTransferTests.Assert(plan != null, "The plan must exist: " + reason);

                sender = FileTransferIdentity.LoadOrCreate(NewTempDirectory("idsender"), "Sender");
                receiver = FileTransferIdentity.LoadOrCreate(NewTempDirectory("idreceiver"), "Receiver");

                var pipe = new DuplexPipe();
                FileTransferSessionResult received = null;
                Exception receiverFailure = null;
                var approver = new FixedApprover(destination);
                var thread = new Thread(delegate()
                {
                    try
                    {
                        var helloFrame = FileTransferFrames.Read(pipe.Receiver);
                        FileTransferHello hello = null;
                        string helloError = string.Empty;
                        FileTransferTests.Assert(helloFrame != null &&
                            FileTransferHello.TryParse(helloFrame.PayloadText, true, out hello, out helloError),
                            "The greeting must parse as v2: " + helloError);
                        FileTransferTests.Assert(hello.Protocol == "file-transfer/2", "The greeting names the v2 protocol.");
                        FileTransferTests.Assert(hello.Mode == "offer", "The greeting names offer mode.");
                        received = FileTransferOfferReceiver.Receive(pipe.Receiver, hello, receiver, approver, null,
                            FileTransferLimits.V2(), sender.CertificatePin, "127.0.0.1", false, null, null);
                    }
                    catch (Exception ex)
                    {
                        receiverFailure = ex;
                    }
                });
                thread.IsBackground = true;
                thread.Start();

                var sent = FileTransferOfferSender.Send(pipe.Sender, sender, plan, receiver.DeviceId, null, "127.0.0.1", null, null);
                FileTransferTests.Assert(thread.Join(30000), "The receiving side must finish.");
                if (receiverFailure != null) throw new InvalidOperationException("Receiver failed: " + receiverFailure.Message, receiverFailure);
                FileTransferTests.Assert(received != null, "The receiver must produce a result.");
                FileTransferTests.Assert(sent.State == FileTransferTaskState.Completed,
                    "The sender must finish COMPLETED, got " + sent.State + " / " + sent.Reason + " " + sent.Message);
                FileTransferTests.Assert(received.State == FileTransferTaskState.Completed,
                    "The receiver must finish COMPLETED, got " + received.State + " / " + received.Reason + " " + received.Message);

                var landed = Path.Combine(destination, "资料");
                FileTransferTests.Assert(File.Exists(Path.Combine(landed, "alpha.txt")), "The first file must land.");
                FileTransferTests.Assert(File.ReadAllText(Path.Combine(landed, "alpha.txt")) == "abc", "The content must match.");
                FileTransferTests.Assert(File.Exists(Path.Combine(landed, "中文 名称.txt")), "The empty file must land too.");
                FileTransferTests.Assert(Directory.Exists(Path.Combine(landed, "空目录")), "Empty folders are recreated.");
                FileTransferTests.Assert(Directory.GetFiles(destination, "*" + FileTransferProtocol.PartSuffix, SearchOption.AllDirectories).Length == 0,
                    "No part file survives a completed transfer.");

                var retry = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    64 * 1024, FileTransferProtocol.NowUnixMs(), out reason, out message);
                FileTransferTests.Assert(retry != null, "The second plan must exist.");
                var sameDigestWindows = FileTransferStreamScanner.BuildWindows(retry.Count,
                    delegate(int index) { return retry.Entries[index]; });
                FileTransferTests.Assert(sameDigestWindows.Count == FileTransferStreamScanner.BuildWindows(plan.Count,
                        delegate(int index) { return plan.Entries[index]; }).Count,
                    "An unchanged tree keeps the same window split.");
                FileTransferTests.Assert(retry.BuildEnd(sameDigestWindows.Count).ManifestDigest == plan.BuildEnd(sameDigestWindows.Count).ManifestDigest,
                    "A repeated quote over an unchanged tree yields the same digest.");
            }
            finally
            {
                if (sender != null) sender.Dispose();
                if (receiver != null) receiver.Dispose();
                FileTransferTests.TryDeleteDirectory(source);
                FileTransferTests.TryDeleteDirectory(destination);
            }
        }

        private static void DeclineTouchesNothing()
        {
            var source = NewTempDirectory("decline-source");
            var destination = NewTempDirectory("decline-destination");
            FileTransferIdentity sender = null;
            FileTransferIdentity receiver = null;
            try
            {
                var tree = Path.Combine(source, "资料");
                Directory.CreateDirectory(tree);
                File.WriteAllText(Path.Combine(tree, "alpha.txt"), "abc");

                string reason;
                string message;
                var plan = FileTransferStreamScanner.Plan(new[] { tree }, FileTransferLimits.V2(),
                    64 * 1024, FileTransferProtocol.NowUnixMs(), out reason, out message);
                FileTransferTests.Assert(plan != null, "The plan must exist: " + reason);
                var before = Directory.GetFileSystemEntries(destination, "*", SearchOption.AllDirectories).Length;

                sender = FileTransferIdentity.LoadOrCreate(NewTempDirectory("decline-idsender"), "Sender");
                receiver = FileTransferIdentity.LoadOrCreate(NewTempDirectory("decline-idreceiver"), "Receiver");

                var pipe = new DuplexPipe();
                FileTransferSessionResult received = null;
                Exception receiverFailure = null;
                var approver = new FixedApprover(null); // declining
                var thread = new Thread(delegate()
                {
                    try
                    {
                        var helloFrame = FileTransferFrames.Read(pipe.Receiver);
                        FileTransferHello hello = null;
                        string helloError = string.Empty;
                        FileTransferHello.TryParse(helloFrame.PayloadText, true, out hello, out helloError);
                        received = FileTransferOfferReceiver.Receive(pipe.Receiver, hello, receiver, approver, null,
                            FileTransferLimits.V2(), sender.CertificatePin, "127.0.0.1", false, null, null);
                    }
                    catch (Exception ex)
                    {
                        receiverFailure = ex;
                    }
                });
                thread.IsBackground = true;
                thread.Start();

                var sent = FileTransferOfferSender.Send(pipe.Sender, sender, plan, receiver.DeviceId, null, "127.0.0.1", null, null);
                FileTransferTests.Assert(thread.Join(30000), "The receiving side must finish.");
                if (receiverFailure != null) throw new InvalidOperationException("Receiver failed: " + receiverFailure.Message, receiverFailure);
                FileTransferTests.Assert(sent.State == FileTransferTaskState.Declined,
                    "The sender must end DECLINED, got " + sent.State + " / " + sent.Reason);
                FileTransferTests.Assert(received.State == FileTransferTaskState.Declined, "The receiver must report DECLINED.");
                var after = Directory.GetFileSystemEntries(destination, "*", SearchOption.AllDirectories).Length;
                FileTransferTests.Assert(before == after, "A declined offer creates nothing on disk.");
            }
            finally
            {
                if (sender != null) sender.Dispose();
                if (receiver != null) receiver.Dispose();
                FileTransferTests.TryDeleteDirectory(source);
                FileTransferTests.TryDeleteDirectory(destination);
            }
        }

        /// <summary>
        /// ADR §4.10: the refusal must name both detours and must never say the files are "too large".
        /// </summary>
        private static void TooManyEntriesMessage()
        {
            var offer = new FileTransferOffer();
            offer.TransferId = "0123456789abcdef0123456789abcdef";
            offer.RootName = "资料";
            offer.TopLevel.Add("资料");
            offer.EntriesEstimate = FileTransferProtocol.MaximumEntriesV2 + 1;
            offer.CreatedUnixMs = FileTransferProtocol.NowUnixMs();
            offer.ExpiresUnixMs = FileTransferProtocol.NowUnixMs() + FileTransferProtocol.OfferTtlMilliseconds;
            string reason;
            string message;
            FileTransferTests.Assert(!offer.TryValidate(FileTransferLimits.V2(), FileTransferProtocol.NowUnixMs(), null, out reason, out message),
                "An oversized selection must be refused.");
            FileTransferTests.Assert(reason == "too_many_entries", "The reason is too_many_entries, got " + reason);
            var lower = message.ToLowerInvariant();
            FileTransferTests.Assert(lower.Contains("archive") || lower.Contains("compress"),
                "The message must suggest compressing into one archive: " + message);
            FileTransferTests.Assert(lower.Contains("subfolder") || lower.Contains("split"),
                "The message must suggest sending per subfolder: " + message);
            FileTransferTests.Assert(!lower.Contains("too large") && !lower.Contains("larger"),
                "The message must not claim the files are too large: " + message);
        }

        private static string NewTempDirectory(string tag)
        {
            var path = Path.Combine(Path.GetTempPath(), "clipman-direct-" + tag + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(path);
            return path;
        }

        private sealed class FixedApprover : IFileTransferOfferApprover
        {
            private readonly string destination;

            public FixedApprover(string destination)
            {
                this.destination = destination;
            }

            public FileTransferOfferDecision Ask(FileTransferOffer offer, FileTransferPeerInfo peer, FileTransferPendingPartRecord previous)
            {
                var decision = new FileTransferOfferDecision();
                if (string.IsNullOrEmpty(destination))
                {
                    decision.Accepted = false;
                    decision.Reason = "user_declined";
                    decision.Message = "The other person declined this transfer.";
                    return decision;
                }
                decision.Accepted = true;
                decision.OpenFolder = false;
                decision.DestinationDirectory = destination;
                return decision;
            }
        }

        /// <summary>Two connected in-memory streams, so the v2 sessions can be tested without TLS.</summary>
        private sealed class DuplexPipe
        {
            private readonly PipeEnd sender;
            private readonly PipeEnd receiver;

            public DuplexPipe()
            {
                sender = new PipeEnd();
                receiver = new PipeEnd();
                sender.Peer = receiver;
                receiver.Peer = sender;
            }

            public Stream Sender
            {
                get { return sender; }
            }

            public Stream Receiver
            {
                get { return receiver; }
            }
        }

        private sealed class PipeEnd : Stream
        {
            private readonly Queue<byte[]> incoming = new Queue<byte[]>();
            private byte[] current;
            private int offset;

            public PipeEnd Peer;

            public override int Read(byte[] buffer, int offset, int count)
            {
                if (current == null || this.offset >= current.Length)
                {
                    lock (incoming)
                    {
                        while (incoming.Count == 0) Monitor.Wait(incoming);
                        current = incoming.Dequeue();
                    }
                    this.offset = 0;
                }
                var available = current.Length - this.offset;
                var copied = Math.Min(count, available);
                Buffer.BlockCopy(current, this.offset, buffer, offset, copied);
                this.offset += copied;
                return copied;
            }

            public override void Write(byte[] buffer, int offset, int count)
            {
                if (count <= 0) return;
                var copy = new byte[count];
                Buffer.BlockCopy(buffer, offset, copy, 0, count);
                lock (Peer.incoming)
                {
                    Peer.incoming.Enqueue(copy);
                    Monitor.PulseAll(Peer.incoming);
                }
            }

            public override bool CanRead { get { return true; } }
            public override bool CanSeek { get { return false; } }
            public override bool CanWrite { get { return true; } }
            public override long Length { get { throw new NotSupportedException(); } }
            public override long Position
            {
                get { throw new NotSupportedException(); }
                set { throw new NotSupportedException(); }
            }
            public override void Flush() { }
            public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
            public override void SetLength(long value) { throw new NotSupportedException(); }
        }
    }
}
