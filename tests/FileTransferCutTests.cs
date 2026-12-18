using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Text;

namespace Clipman.Tests
{
    /// <summary>
    /// Cut semantics for file-transfer/3 (ADR-0009): the shared receipt vector, the two-phase trash
    /// transaction with journal and rollback, and the end-to-end pull where sources move only after
    /// the receiver's verified FILE_CLIP_CUT_CONFIRM (frame 28).
    /// </summary>
    internal static class FileTransferCutTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("the Cut vectors agree with the frozen contract", CutVectorsAgree);
            run("a Cut announcement carries operation only when cut", CutMetaSerialization);
            run("a confirmed Cut moves sources to the trash and journals completion", ConfirmedCutTrashes);
            run("a missing or mismatched receipt never touches sources", ReceiptRefusalKeepsSources);
            run("a trash failure rolls back already moved files", TrashFailureRollsBack);
            run("a failed rollback is journaled for manual recovery", RollbackFailureJournaled);
            run("an interrupted Cut reconciles on reopen without deleting", InterruptedReconciled);
            run("cut is only shared for the on-demand path", CutOperationPlumbing);
            run("a cut clip pulled end to end moves the sender sources after verification", PullCutEndToEnd);
            run("the real Recycle Bin move can be restored (opt-in: PAXCLIP_TEST_REAL_RECYCLE=1)", RealRecycleRoundTrip);
        }

        private static void RealRecycleRoundTrip()
        {
            if (Environment.GetEnvironmentVariable("PAXCLIP_TEST_REAL_RECYCLE") != "1") return;
            var root = NewRoot("recycle");
            try
            {
                var path = Path.Combine(root, "paxclip-recycle-probe.txt");
                File.WriteAllText(path, "recycle probe");
                var trashed = FileTransferCutJournal.DefaultTrash(path);
                FileTransferTests.Assert(!File.Exists(path), "The source must leave its original place.");
                FileTransferTests.Assert(!string.IsNullOrEmpty(trashed) && File.Exists(trashed),
                    "The recycled copy must be locatable for rollback (got \"" + trashed + "\").");
                FileTransferCutJournal.DefaultRestore(trashed, path);
                FileTransferTests.Assert(File.Exists(path) && !File.Exists(trashed),
                    "Restoring must put the file back and take it out of the Recycle Bin.");
                FileTransferTests.Assert(File.ReadAllText(path) == "recycle probe",
                    "The restored file must keep its bytes.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        // ---- fixture ---------------------------------------------------------------------

        private sealed class Fixture
        {
            public string Root;
            public FileTransferClipMeta Meta;
            public Dictionary<int, string> Sources;
            public List<string> Digests;
        }

        private sealed class FakeTrash
        {
            private readonly string folder;
            public int Moves;
            public int FailAtMove;
            public bool FailRestore;

            public FakeTrash(string root)
            {
                folder = Path.Combine(root, "trash");
                Directory.CreateDirectory(folder);
            }

            public string Move(string path)
            {
                Moves++;
                if (FailAtMove > 0 && Moves == FailAtMove) throw new IOException("trash_denied");
                var target = Path.Combine(folder, Guid.NewGuid().ToString("N") + "-" + Path.GetFileName(path));
                File.Move(path, target);
                return target;
            }

            public void Restore(string trashed, string original)
            {
                if (FailRestore) throw new IOException("restore_denied");
                if (File.Exists(original)) throw new IOException("destination_exists");
                File.Move(trashed, original);
            }
        }

        private static string NewRoot(string label)
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipCut-" + label + "-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            return root;
        }

        private static Fixture NewFixture(string root, string operation)
        {
            var fixture = new Fixture { Root = root, Sources = new Dictionary<int, string>(), Digests = new List<string>() };
            var payloads = new[] { Encoding.UTF8.GetBytes("first cut file"), Encoding.UTF8.GetBytes("second cut file") };
            var names = new[] { "alpha.txt", "beta.txt" };
            var files = new List<FileTransferClipFile>();
            for (var index = 0; index < names.Length; index++)
            {
                var path = Path.Combine(root, names[index]);
                File.WriteAllBytes(path, payloads[index]);
                fixture.Sources[index] = path;
                var digest = FileTransferProtocol.Hex(FileTransferHashing.HashBytes(payloads[index], 0, payloads[index].Length));
                fixture.Digests.Add(digest);
                var info = new FileInfo(path);
                var file = new FileTransferClipFile();
                file.RelativeName = names[index];
                file.Extension = ".txt";
                file.MimeType = "text/plain";
                file.Size = info.Length;
                file.ModifiedUnixMs = FileTransferService.ToUnixMilliseconds(info.LastWriteTimeUtc);
                file.Sha256 = string.Empty;
                files.Add(file);
            }
            var clipId = Guid.NewGuid().ToString("N");
            var created = FileTransferProtocol.NowUnixMs();
            fixture.Meta = FileTransferClipMeta.FromSelection(clipId, "did:clipman:cert:sender", FileTransferClipMeta.ModeOnDemand,
                files, FileTransferProtocol.DefaultChunkSize, created, created + 3600000,
                operation ?? FileTransferProtocol.OperationCut);
            return fixture;
        }

        private static FileTransferCutConfirm ConfirmationFor(Fixture fixture)
        {
            var confirm = new FileTransferCutConfirm();
            confirm.Protocol = FileTransferProtocol.ProtocolIdV3;
            confirm.ClipId = fixture.Meta.ClipId;
            confirm.Confirmed = true;
            for (var index = 0; index < fixture.Meta.Files.Count; index++)
            {
                var entry = new FileTransferCutConfirmEntry();
                entry.EntryIndex = index;
                entry.Sha256 = fixture.Digests[index];
                entry.Size = fixture.Meta.Files[index].Size;
                confirm.Entries.Add(entry);
            }
            return confirm;
        }

        // ---- vectors ---------------------------------------------------------------------

        private static void CutVectorsAgree()
        {
            FileTransferTests.Assert(FileTransferFrames.FileClipCutConfirm == 28,
                "FILE_CLIP_CUT_CONFIRM must stay frame 28.");
            var doc = FileTransferV3VectorTests.ReadVector("cut-confirm-cases.json");
            FileTransferTests.Assert(doc != null, "The Cut vector file must be present.");
            FileTransferTests.Assert(doc["meta_operation"] is IDictionary<string, object>,
                "The Cut vector must publish the meta operation rules.");

            var cases = FileTransferJson.GetArray(doc, "cases");
            FileTransferTests.Assert(cases.Count >= 4, "The Cut vector must cover its cases.");
            var limits = FileTransferLimits.Default();
            for (var index = 0; index < cases.Count; index++)
            {
                var item = cases[index] as IDictionary<string, object>;
                FileTransferTests.Assert(item != null, "A Cut case must be an object.");
                var name = FileTransferJson.GetString(item, "name", "case " + index);
                if (item.ContainsKey("meta"))
                {
                    var payload = FileTransferJson.Write(item["meta"]);
                    string error;
                    var meta = FileTransferClipMeta.FromJson(payload, out error);
                    FileTransferTests.Assert(meta != null, name + ": the meta must parse (" + error + ")");
                    var expect = item["expect"] as IDictionary<string, object>;
                    var expectedOk = FileTransferJson.GetBool(expect, "ok", false);
                    string reason;
                    string message;
                    var accepted = meta.TryValidate(limits, meta.CreatedUnixMs, out reason, out message);
                    FileTransferTests.Assert(accepted == expectedOk,
                        name + ": validation must agree with the vector (got " + (accepted ? "ok" : reason) + ").");
                    if (expectedOk)
                    {
                        FileTransferTests.Assert(meta.IsCut, name + ": the meta must be a Cut.");
                        FileTransferTests.Assert(meta.ComputeDigest() ==
                            FileTransferJson.GetString(expect, "digest", string.Empty),
                            name + ": the Cut meta digest must match the frozen value.");
                    }
                    else
                    {
                        FileTransferTests.Assert(reason == FileTransferJson.GetString(expect, "reason", string.Empty),
                            name + ": expected reason " + FileTransferJson.GetString(expect, "reason", string.Empty) +
                            " but got " + reason + ".");
                    }
                    continue;
                }
                if (item.ContainsKey("confirmation"))
                {
                    var confirmJson = FileTransferJson.Write(item["confirmation"]);
                    string error;
                    var confirmation = FileTransferCutConfirm.FromJson(confirmJson, out error);
                    FileTransferTests.Assert(confirmation != null, name + ": the confirmation must parse (" + error + ").");
                    var expectedConflict = FileTransferJson.GetString(item, "expected_conflict", string.Empty);
                    if (expectedConflict == "cut_not_confirmed")
                    {
                        FileTransferTests.Assert(!confirmation.Confirmed, name + ": the receipt must be unconfirmed.");
                    }
                    if (expectedConflict == "cut_entries_mismatch")
                    {
                        FileTransferTests.Assert(confirmation.Entries.Count == 1,
                            name + ": the receipt must list a partial entry table.");
                    }
                }
            }

            var vectorConfirm = doc["confirmation"] as IDictionary<string, object>;
            FileTransferTests.Assert(vectorConfirm != null, "The Cut vector must publish a sample receipt.");
            string parseError;
            var parsed = FileTransferCutConfirm.FromJson(FileTransferJson.Write(vectorConfirm), out parseError);
            FileTransferTests.Assert(parsed != null && parsed.Protocol == FileTransferProtocol.ProtocolIdV3 &&
                parsed.Confirmed && parsed.Entries.Count == 2 && parsed.Entries[0].EntryIndex == 0 &&
                parsed.Entries[0].Size == 2048 && parsed.Entries[1].Size == 4096,
                "The sample Cut receipt must round trip: " + parseError);
        }

        private static void CutMetaSerialization()
        {
            var root = NewRoot("meta");
            try
            {
                var copy = NewFixture(root, FileTransferProtocol.OperationCopy);
                Directory.CreateDirectory(Path.Combine(root, "cut"));
                var cut = NewFixture(Path.Combine(root, "cut"), FileTransferProtocol.OperationCut);
                FileTransferTests.Assert(!copy.Meta.ToJson().Contains("\"operation\""),
                    "A copy announcement must omit the operation field on the wire.");
                var cutJson = cut.Meta.ToJson();
                FileTransferTests.Assert(cutJson.Contains("\"operation\":\"cut\""),
                    "A cut announcement must write operation:\"cut\" explicitly.");
                string error;
                var reparsed = FileTransferClipMeta.FromJson(cutJson, out error);
                FileTransferTests.Assert(reparsed != null && reparsed.IsCut, "The cut flag must survive a round trip: " + error);
                FileTransferTests.Assert(reparsed.ComputeDigest() == cut.Meta.ComputeDigest(),
                    "operation must not participate in meta_digest.");

                var moved = FileTransferJson.ParseObject(cutJson.Replace("\"operation\":\"cut\"", "\"operation\":\"move\""));
                var payload = FileTransferJson.Write(moved);
                var unknown = FileTransferClipMeta.FromJson(payload, out error);
                FileTransferTests.Assert(unknown != null && !unknown.IsCut, "An unknown operation still parses for validation.");
                string reason;
                string message;
                FileTransferTests.Assert(!unknown.TryValidate(FileTransferLimits.Default(), unknown.CreatedUnixMs,
                    out reason, out message) && reason == "operation_not_supported",
                    "An unknown operation must be refused as operation_not_supported (got " + reason + ").");
                var brokenMode = FileTransferJson.ParseObject(payload);
                brokenMode["transfer_mode"] = "bogus";
                var modeMeta = FileTransferClipMeta.FromJson(FileTransferJson.Write(brokenMode), out error);
                FileTransferTests.Assert(!modeMeta.TryValidate(FileTransferLimits.Default(), modeMeta.CreatedUnixMs,
                    out reason, out message) && reason == "mode_unknown",
                    "mode_unknown must be checked before operation_not_supported.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        // ---- journal ---------------------------------------------------------------------

        private static void ConfirmedCutTrashes()
        {
            var root = NewRoot("confirmed");
            try
            {
                var fixture = NewFixture(root, FileTransferProtocol.OperationCut);
                var trash = new FakeTrash(root);
                var journal = new FileTransferCutJournal(Path.Combine(root, "journal.json"), trash.Move, trash.Restore);
                var outcome = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, ConfirmationFor(fixture));
                FileTransferTests.Assert(outcome.Succeeded, "The confirmed Cut must succeed: " + outcome.Reason + " " + outcome.Message);
                FileTransferTests.Assert(outcome.TrashedPaths.Count == 2, "Both files must move to the trash.");
                for (var index = 0; index < 2; index++)
                {
                    FileTransferTests.Assert(!File.Exists(fixture.Sources[index]), "Source " + index + " must leave its place.");
                    FileTransferTests.Assert(File.Exists(outcome.TrashedPaths[index]), "Trashed copy " + index + " must exist.");
                }
                var stored = journal.Find(fixture.Meta.ClipId);
                FileTransferTests.Assert(stored != null && stored.State == "completed" &&
                    stored.Entries.Count == 2 && stored.Entries[0].State == "trashed",
                    "The journal must record the completed Cut.");
                var reopened = new FileTransferCutJournal(Path.Combine(root, "journal.json"));
                var reopenedCut = reopened.Find(fixture.Meta.ClipId);
                FileTransferTests.Assert(reopenedCut != null && reopenedCut.State == "completed",
                    "The journal must survive a restart.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void ReceiptRefusalKeepsSources()
        {
            var root = NewRoot("refusal");
            try
            {
                var fixture = NewFixture(root, FileTransferProtocol.OperationCut);
                var trash = new FakeTrash(root);
                var journal = new FileTransferCutJournal(Path.Combine(root, "journal.json"), trash.Move, trash.Restore);

                var unconfirmed = ConfirmationFor(fixture);
                unconfirmed.Confirmed = false;
                unconfirmed.Entries.Clear();
                unconfirmed.Reason = "commit_failed";
                var refused = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, unconfirmed);
                FileTransferTests.Assert(!refused.Succeeded && refused.Reason == "cut_not_confirmed",
                    "An unconfirmed receipt must refuse the Cut (got " + refused.Reason + ").");
                FileTransferTests.Assert(File.Exists(fixture.Sources[0]) && File.Exists(fixture.Sources[1]),
                    "An unconfirmed receipt must leave every source in place.");

                var partial = ConfirmationFor(fixture);
                partial.Entries.RemoveAt(1);
                var mismatch = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, partial);
                FileTransferTests.Assert(!mismatch.Succeeded && mismatch.Reason == "cut_entries_mismatch",
                    "A partial receipt must be refused (got " + mismatch.Reason + ").");

                var tampered = ConfirmationFor(fixture);
                tampered.Entries[1].Sha256 = new string('0', 64);
                var digest = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, tampered);
                FileTransferTests.Assert(!digest.Succeeded && digest.Reason == "cut_digest_mismatch",
                    "A mismatched digest must be refused (got " + digest.Reason + ").");
                FileTransferTests.Assert(File.Exists(fixture.Sources[0]) && File.Exists(fixture.Sources[1]),
                    "A refused Cut must leave every source in place.");
                FileTransferTests.Assert(trash.Moves == 0, "No file may be trashed before every check passes.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void TrashFailureRollsBack()
        {
            var root = NewRoot("rollback");
            try
            {
                var fixture = NewFixture(root, FileTransferProtocol.OperationCut);
                var trash = new FakeTrash(root);
                trash.FailAtMove = 2;
                var journal = new FileTransferCutJournal(Path.Combine(root, "journal.json"), trash.Move, trash.Restore);
                var outcome = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, ConfirmationFor(fixture));
                FileTransferTests.Assert(!outcome.Succeeded && outcome.Reason == "cut_trash_failed",
                    "A failed trash move must report cut_trash_failed (got " + outcome.Reason + ").");
                FileTransferTests.Assert(File.Exists(fixture.Sources[0]) && File.Exists(fixture.Sources[1]),
                    "The already trashed file must be restored to its original path.");
                var stored = journal.Find(fixture.Meta.ClipId);
                FileTransferTests.Assert(stored != null && stored.State == "rolled_back" &&
                    stored.Entries[0].State == "restored" && stored.Entries[1].State == "failed",
                    "The journal must record the rollback per file.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void RollbackFailureJournaled()
        {
            var root = NewRoot("rollback-failed");
            try
            {
                var fixture = NewFixture(root, FileTransferProtocol.OperationCut);
                var trash = new FakeTrash(root);
                trash.FailAtMove = 2;
                trash.FailRestore = true;
                var journal = new FileTransferCutJournal(Path.Combine(root, "journal.json"), trash.Move, trash.Restore);
                var outcome = journal.PerformCut(fixture.Meta.ClipId, fixture.Meta, fixture.Sources, ConfirmationFor(fixture));
                FileTransferTests.Assert(!outcome.Succeeded && outcome.Reason == "cut_rollback_failed",
                    "A failed restore must report cut_rollback_failed (got " + outcome.Reason + ").");
                var stored = journal.Find(fixture.Meta.ClipId);
                FileTransferTests.Assert(stored != null && stored.State == "failed" &&
                    stored.Entries[0].State == "rollback_failed" && !string.IsNullOrEmpty(stored.Entries[0].TrashedPath),
                    "The journal must keep the exact location of a file that could not be restored.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static void InterruptedReconciled()
        {
            var root = NewRoot("interrupted");
            try
            {
                var journalPath = Path.Combine(root, "journal.json");
                var cut = new FileTransferCutJournal.Cut();
                cut.ClipId = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
                cut.State = "trashing";
                cut.CreatedUnixMs = 1;
                cut.UpdatedUnixMs = 1;
                var kept = new FileTransferCutJournal.Entry { EntryIndex = 0, OriginalPath = Path.Combine(root, "still-here.txt"), State = "trashing" };
                File.WriteAllText(kept.OriginalPath, "here");
                var gone = new FileTransferCutJournal.Entry { EntryIndex = 1, OriginalPath = Path.Combine(root, "already-gone.txt"), State = "trashing" };
                cut.Entries.Add(kept);
                cut.Entries.Add(gone);
                var document = FileTransferJson.NewObject();
                document["version"] = 1;
                var cuts = new List<object>();
                var map = FileTransferJson.NewObject();
                map["clip_id"] = cut.ClipId;
                map["state"] = cut.State;
                map["created_unix_ms"] = 1;
                map["updated_unix_ms"] = 1;
                map["entries"] = EntryMaps(cut.Entries);
                cuts.Add(map);
                document["cuts"] = cuts;
                File.WriteAllText(journalPath, FileTransferJson.Write(document), new UTF8Encoding(false));

                var journal = new FileTransferCutJournal(journalPath);
                var stored = journal.Find(cut.ClipId);
                FileTransferTests.Assert(stored != null && stored.State == "interrupted",
                    "An interrupted Cut must be marked interrupted on startup.");
                FileTransferTests.Assert(stored.Entries[0].State == "pending",
                    "An entry whose source still exists goes back to pending.");
                FileTransferTests.Assert(stored.Entries[1].State == "unknown" && !string.IsNullOrEmpty(stored.Entries[1].Message),
                    "An entry whose source vanished becomes unknown, never guessed.");
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        private static List<object> EntryMaps(List<FileTransferCutJournal.Entry> entries)
        {
            var list = new List<object>();
            for (var index = 0; index < entries.Count; index++)
            {
                var node = FileTransferJson.NewObject();
                node["entry_index"] = entries[index].EntryIndex;
                node["original_path"] = entries[index].OriginalPath;
                node["trashed_path"] = entries[index].TrashedPath;
                node["sha256"] = entries[index].Sha256;
                node["size"] = entries[index].Size;
                node["state"] = entries[index].State;
                node["message"] = entries[index].Message;
                list.Add(node);
            }
            return list;
        }

        private static void CutOperationPlumbing()
        {
            FileTransferTests.Assert(FileTransferService.IsCutOperation("Move"), "Explorer's Move drop effect is a Cut.");
            FileTransferTests.Assert(FileTransferService.IsCutOperation("Cut"), "An explicit Cut is a Cut.");
            FileTransferTests.Assert(!FileTransferService.IsCutOperation("Copy"), "Copy is not a Cut.");
            FileTransferTests.Assert(!FileTransferService.IsCutOperation("Copy or Move"),
                "An ambiguous Copy or Move stays on this device.");
            FileTransferTests.Assert(!FileTransferService.IsCutOperation(string.Empty), "An empty operation is not a Cut.");

            var root = NewRoot("build-meta");
            try
            {
                var source = Path.Combine(root, "large.bin");
                File.WriteAllBytes(source, new byte[64]);
                var rules = FileTransferFilterRules.Default();
                string error;
                var cut = FileTransferService.BuildClipMeta(Guid.NewGuid().ToString("N"), "did:clipman:cert:x",
                    new List<string> { source }, rules, 3600000, out error, FileTransferProtocol.OperationCut);
                FileTransferTests.Assert(cut != null && cut.IsCut, "BuildClipMeta must carry the cut operation: " + error);
                var copy = FileTransferService.BuildClipMeta(Guid.NewGuid().ToString("N"), "did:clipman:cert:x",
                    new List<string> { source }, rules, 3600000, out error);
                FileTransferTests.Assert(copy != null && !copy.IsCut, "The default clip meta stays a copy: " + error);
            }
            finally
            {
                FileTransferTests.TryDeleteDirectory(root);
            }
        }

        // ---- end to end ------------------------------------------------------------------

        private sealed class Peer
        {
            public FileTransferIdentity Identity;
            public FileTransferTrustStore Trust;
            public FileTransferCache Cache;
            public FileTransferEndpoint Endpoint;
            public FileTransferClipStore Store;
            public FakeTrash Trash;
        }

        private static Peer NewPeer(string workspace, string label, string name)
        {
            var root = Path.Combine(workspace, label);
            Directory.CreateDirectory(root);
            var peer = new Peer();
            peer.Identity = FileTransferIdentity.LoadOrCreate(Path.Combine(root, "identity"), name);
            peer.Trust = new FileTransferTrustStore(Path.Combine(root, "trust"));
            peer.Cache = new FileTransferCache(Path.Combine(root, "cache"), 256L * 1024L * 1024L, TimeSpan.FromHours(24));
            peer.Store = new FileTransferClipStore(Path.Combine(root, "clips.json"), true);
            peer.Trash = new FakeTrash(root);
            peer.Endpoint = new FileTransferEndpoint(peer.Identity, peer.Trust, peer.Cache, FileTransferLimits.Default(),
                delegate { return true; }, null);
            peer.Endpoint.Inbox = peer.Store;
            peer.Endpoint.Outbox = peer.Store;
            peer.Endpoint.CutJournal = new FileTransferCutJournal(Path.Combine(root, "file-cut-journal.json"),
                peer.Trash.Move, peer.Trash.Restore);
            peer.Endpoint.Start(IPAddress.Loopback, 0);
            return peer;
        }

        private static void DisposePeer(Peer peer)
        {
            if (peer == null) return;
            try { peer.Endpoint.Dispose(); } catch { }
            try { peer.Identity.Dispose(); } catch { }
        }

        private static void Pair(Peer receiver, Peer sender)
        {
            var code = receiver.Endpoint.BeginPairing();
            var result = FileTransferPairingSession.Initiate(sender.Identity, "127.0.0.1",
                receiver.Endpoint.Port, code, null);
            FileTransferTests.Assert(result.Succeeded, "The two test devices must pair: " + result.Message);
            sender.Trust.Upsert(result.CertificatePin, result.DeviceId, result.DeviceName, "127.0.0.1",
                receiver.Endpoint.Port);
            receiver.Trust.NoteAddress(sender.Identity.DeviceId, "127.0.0.1", sender.Endpoint.Port);
        }

        private static FileTransferPairedDevice DeviceOf(Peer peer)
        {
            var devices = peer.Trust.Snapshot();
            FileTransferTests.Assert(devices.Count == 1, "The device list must hold the paired endpoint.");
            return devices[0];
        }

        private static void PullCutEndToEnd()
        {
            var workspace = NewRoot("e2e");
            Peer receiver = null;
            Peer sender = null;
            try
            {
                receiver = NewPeer(workspace, "receiver", "RECEIVER");
                sender = NewPeer(workspace, "sender", "SENDER");
                Pair(receiver, sender);

                var sourceA = Path.Combine(workspace, "first.dat");
                var sourceB = Path.Combine(workspace, "second.dat");
                var payloadA = Encoding.UTF8.GetBytes("cut file one");
                var payloadB = Encoding.UTF8.GetBytes("cut file two, a bit longer");
                File.WriteAllBytes(sourceA, payloadA);
                File.WriteAllBytes(sourceB, payloadB);

                var files = new List<FileTransferClipFile>();
                var paths = new List<string> { sourceA, sourceB };
                for (var index = 0; index < paths.Count; index++)
                {
                    var info = new FileInfo(paths[index]);
                    var file = new FileTransferClipFile();
                    file.RelativeName = Path.GetFileName(paths[index]);
                    file.Extension = ".dat";
                    file.MimeType = "application/octet-stream";
                    file.Size = info.Length;
                    file.ModifiedUnixMs = FileTransferService.ToUnixMilliseconds(info.LastWriteTimeUtc);
                    file.Sha256 = string.Empty;
                    files.Add(file);
                }
                var clipId = Guid.NewGuid().ToString("N");
                var created = FileTransferProtocol.NowUnixMs();
                var meta = FileTransferClipMeta.FromSelection(clipId, sender.Identity.DeviceId,
                    FileTransferClipMeta.ModeOnDemand, files, FileTransferProtocol.DefaultChunkSize,
                    created, created + 3600000, FileTransferProtocol.OperationCut);
                var senderRecord = FileTransferClipStore.FromMeta(meta, "SENDER", FileTransferClipRecord.StateWaitingDownload);
                for (var index = 0; index < paths.Count; index++) senderRecord.SourcePaths[index] = paths[index];
                sender.Store.Upsert(senderRecord);
                sender.Store.Save();

                var announced = FileTransferClipAnnouncer.Announce(sender.Identity, DeviceOf(sender), meta,
                    sender.Endpoint.Port, null);
                FileTransferTests.Assert(announced.Succeeded, "The Cut announcement must be accepted: " +
                    announced.Reason + " " + announced.Message);
                var stored = receiver.Store.Find(clipId);
                FileTransferTests.Assert(stored != null && stored.Meta().IsCut,
                    "The receiver must keep the Cut flag in the stored announcement.");

                var pulled = FileTransferPullClient.Pull(receiver.Identity, DeviceOf(receiver), stored.Meta(),
                    receiver.Cache, FileTransferLimits.Default(), null, null);
                FileTransferTests.Assert(pulled.Succeeded, "The Cut download must finish: " + pulled.Reason + " " +
                    pulled.Message);
                FileTransferTests.Assert(pulled.CachedPaths.Count == 2, "Both files must be cached.");
                FileTransferTests.Assert(File.ReadAllBytes(pulled.CachedPaths[0]).Length == payloadA.Length &&
                    File.ReadAllBytes(pulled.CachedPaths[1]).Length == payloadB.Length,
                    "The cached copies must keep their bytes.");
                // The receiver returns as soon as its receipt is sent; the sender finishes the Cut on
                // its own connection thread, so wait briefly for the journal to settle.
                FileTransferCutJournal.Cut journal = null;
                var deadline = DateTime.UtcNow.AddSeconds(5);
                while (DateTime.UtcNow < deadline)
                {
                    journal = sender.Endpoint.CutJournal.Find(clipId);
                    if (journal != null && (journal.State == "completed" || journal.State == "failed" ||
                        journal.State == "rolled_back")) break;
                    System.Threading.Thread.Sleep(25);
                }
                FileTransferTests.Assert(journal != null && !File.Exists(sourceA) && !File.Exists(sourceB),
                    "A verified Cut receipt must move both sources out of their original place. journal=" +
                    (journal == null ? "null" : journal.State + "/" + journal.Reason + "/" + journal.Message));
                FileTransferTests.Assert(journal != null && journal.State == "completed" &&
                    journal.Entries.Count == 2 && journal.Entries[1].State == "trashed",
                    "The sender must journal the completed Cut.");
                for (var index = 0; index < journal.Entries.Count; index++)
                {
                    FileTransferTests.Assert(File.Exists(journal.Entries[index].TrashedPath),
                        "Every trashed source must still exist in the trash.");
                }
                var updated = sender.Store.Find(clipId);
                FileTransferTests.Assert(updated != null && updated.State == FileTransferClipRecord.StateCleaned,
                    "The sender's clip record must record that the Cut source is gone.");
            }
            finally
            {
                DisposePeer(sender);
                DisposePeer(receiver);
                FileTransferTests.TryDeleteDirectory(workspace);
            }
        }
    }
}
