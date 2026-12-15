using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Windows.Forms;

namespace Clipman.Tests
{
    /// <summary>
    /// Phase 1 tests: the protocol kernel is pure logic, so it is checked without any network,
    /// clipboard or UI involvement. Every platform implements the same rules, and the shared
    /// vectors in tools/file-transfer-vectors are derived from these cases.
    /// </summary>
    internal static class FileTransferTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("transfer JSON round trips the shapes the protocol uses", JsonRoundTripsProtocolShapes);
            run("transfer JSON rejects duplicate keys, trailing content and deep nesting", JsonRejectsMalformedInput);
            run("manifest JSON uses the documented wire names", ManifestUsesDocumentedWireNames);
            run("manifest digest detects an edited entry table", ManifestDigestDetectsEdits);
            run("manifest validation refuses unsafe and inconsistent tables", ManifestValidationRefusesUnsafeTables);
            run("relative path policy blocks traversal, reserved names and streams", PathPolicyBlocksUnsafeNames);
            run("relative path policy accepts real world names", PathPolicyAcceptsRealNames);
            run("path combination cannot escape the destination root", PathCombineStaysInsideRoot);
            run("task states only move forward through verification", TaskStatesEnforceOrdering);
            run("frame codec round trips control and chunk frames", FrameCodecRoundTrips);
            run("frame codec rejects impossible lengths", FrameCodecRejectsBadLengths);
            run("scanner builds a single-root folder manifest with empty folders", ScannerBuildsSingleRootManifest);
            run("scanner builds a flat multi-file manifest", ScannerBuildsFlatManifest);
            run("scanner skips links and reports why", ScannerSkipsLinks);
            run("scanner enforces item limits before sending", ScannerEnforcesItemLimits);
            run("file transfer settings persist with safe defaults", SettingsPersistWithSafeDefaults);
            run("the file transfer settings page has useful help text", PreferencesPageHasHelp);
            run("the file drop payload matches what Explorer expects", FileDropPayloadLooksNative);
            run("shared transfer vectors agree with the other clients", SharedVectorsAgree);
            run("the transfer service starts, exposes itself and stops cleanly", ServiceLifecycle);
            run("pairing works while file transfer is switched off", PairingWorksWhileDisabled);
            run("the pair button is enabled before the feature is turned on", PairButtonEnabledWhileOff);
            run("only copy operations are forwarded between devices", CopySemanticsOnly);
            FileTransferV3VectorTests.RunAll(run);
            FileTransferBlobTests.RunAll(run);
            FileTransferRelayTests.RunAll(run);
            FileTransferPullTests.RunAll(run);
            FileTransferDirectSendTests.RunAll(run);
        }

        private static void JsonRoundTripsProtocolShapes()
        {
            var map = FileTransferJson.NewObject();
            map["text"] = "quote \" backslash \\ newline \n tab \t unicode \u00e9 \ud83d\ude00";
            map["long"] = 9007199254740993L;
            map["int"] = 42;
            map["bool"] = true;
            map["null"] = null;
            map["list"] = new List<object> { "a", 1L, false };
            map["nested"] = new Dictionary<string, object>(StringComparer.Ordinal) { { "k", "v" } };

            var text = FileTransferJson.Write(map);
            var parsed = FileTransferJson.ParseObject(text);
            Assert(string.Equals(FileTransferJson.GetString(parsed, "text", ""), (string)map["text"], StringComparison.Ordinal),
                "Strings must survive escaping unchanged.");
            Assert(FileTransferJson.GetLong(parsed, "long", 0) == 9007199254740993L,
                "64-bit values must not pass through floating point.");
            Assert(FileTransferJson.GetInt(parsed, "int", 0) == 42, "Integers must round trip.");
            Assert(FileTransferJson.GetBool(parsed, "bool", false), "Booleans must round trip.");
            var list = FileTransferJson.GetArray(parsed, "list");
            Assert(list.Count == 3 && (string)list[0] == "a", "Arrays must round trip.");
            var nested = parsed["nested"] as IDictionary<string, object>;
            Assert(nested != null && (string)nested["k"] == "v", "Nested objects must round trip.");
        }

        private static void JsonRejectsMalformedInput()
        {
            ExpectInvalid("{\"a\":1,\"a\":2}", "duplicate keys");
            ExpectInvalid("{\"a\":1} trailing", "trailing content");
            ExpectInvalid("{\"a\":", "truncated object");
            ExpectInvalid("[1,2,]", "trailing comma");
            ExpectInvalid(new string('[', 40) + new string(']', 40), "deep nesting");
            ExpectInvalid("{\"a\":\"raw\nnewline\"}", "raw control character");
            var deep = "{\"a\":" + new string('[', 40) + new string(']', 40) + "}";
            ExpectInvalid(deep, "deep nesting inside an object");
        }

        private static void ExpectInvalid(string text, string what)
        {
            try
            {
                FileTransferJson.Parse(text);
            }
            catch (InvalidDataException)
            {
                return;
            }
            throw new InvalidOperationException("JSON should have rejected " + what + ".");
        }

        private static void ManifestUsesDocumentedWireNames()
        {
            var manifest = SampleManifest();
            var json = manifest.ToJson();
            var expected = new[]
            {
                "\"protocol\":\"file-transfer/1\"", "\"transfer_id\":", "\"source_device_id\":",
                "\"source_device_name\":", "\"operation\":\"copy\"", "\"root_name\":",
                "\"layout\":", "\"total_files\":", "\"total_directories\":", "\"total_bytes\":",
                "\"chunk_size\":", "\"created_unix_ms\":", "\"expires_unix_ms\":",
                "\"manifest_digest\":", "\"entry_id\":", "\"relative_path\":", "\"type\":",
                "\"size\":", "\"sha256\":"
            };
            foreach (var fragment in expected)
            {
                Assert(json.IndexOf(fragment, StringComparison.Ordinal) >= 0,
                    "The wire contract must use the documented name " + fragment + ".");
            }

            string error;
            var parsed = FileTransferManifest.FromJson(json, out error);
            Assert(parsed != null, "A manifest produced by Paxclip must parse: " + error);
            Assert(parsed.Entries.Count == manifest.Entries.Count, "Entry count must round trip.");
            Assert(parsed.Layout == manifest.Layout && parsed.RootName == manifest.RootName, "Layout and root must round trip.");
            Assert(parsed.ChunkSize == manifest.ChunkSize, "Chunk size must round trip.");
        }

        private static void ManifestDigestDetectsEdits()
        {
            var manifest = SampleManifest();
            var json = manifest.ToJson();
            var tampered = json.Replace("\"size\":3,", "\"size\":4,");
            Assert(!string.Equals(tampered, json), "The test must actually change the manifest.");
            string error;
            Assert(FileTransferManifest.FromJson(tampered, out error) == null,
                "Changing bytes without the matching digest must fail.");

            var renamed = json.Replace("alpha.txt", "alpha2.txt");
            Assert(FileTransferManifest.FromJson(renamed, out error) == null,
                "Renaming an entry without the matching digest must fail.");

            var future = json.Replace("\"protocol\":\"file-transfer/1\"", "\"protocol\":\"file-transfer/2\"");
            Assert(FileTransferManifest.FromJson(future, out error) == null,
                "A future protocol must be refused by name.");
            Assert(error == "unsupported_protocol", "Unsupported protocols need a specific reason.");
        }

        private static void ManifestValidationRefusesUnsafeTables()
        {
            var limits = FileTransferLimits.Default();
            string reason;
            string message;

            var traversal = SampleManifest();
            traversal.Entries[1].RelativePath = "../escape.txt";
            Assert(!traversal.TryValidate(limits, false, out reason, out message) && reason == "path_traversal",
                "Traversal must be refused before any file is written (got " + reason + ").");

            var duplicate = SampleManifest();
            duplicate.Entries.Add(new FileTransferEntry
            {
                EntryId = "dup",
                RelativePath = "ALPHA.TXT",
                Type = FileTransferProtocol.EntryFile,
                Size = 3,
                Sha256 = new string('a', 64)
            });
            duplicate.TotalFiles = 3;
            duplicate.TotalBytes += 3;
            Assert(!duplicate.TryValidate(limits, false, out reason, out message) && reason == "duplicate_path",
                "Case-folded duplicates would merge on paste and must be refused (got " + reason + ").");

            var orphan = SampleManifest();
            orphan.Entries.Add(new FileTransferEntry
            {
                EntryId = "orphan",
                RelativePath = "missing/child.txt",
                Type = FileTransferProtocol.EntryFile,
                Size = 1,
                Sha256 = new string('b', 64)
            });
            orphan.TotalFiles = 3;
            orphan.TotalBytes += 1;
            Assert(!orphan.TryValidate(limits, false, out reason, out message) && reason == "parent_directory_missing",
                "A file without its parent folder entry must be refused.");

            var moving = SampleManifest();
            moving.Operation = "move";
            Assert(!moving.TryValidate(limits, false, out reason, out message) && reason == "operation_not_supported",
                "Cut semantics are not part of this version.");

            var mismatched = SampleManifest();
            mismatched.TotalFiles = 99;
            Assert(!mismatched.TryValidate(limits, false, out reason, out message) && reason == "counters_mismatch",
                "Counters must match the entry table.");

            var expired = SampleManifest();
            expired.ExpiresUnixMs = FileTransferProtocol.NowUnixMs() - 1000;
            Assert(!expired.TryValidate(limits, false, out reason, out message) && reason == "expired",
                "Expired manifests must not start a transfer.");
            Assert(expired.TryValidate(limits, true, out reason, out message),
                "An expired manifest may still be inspected for diagnostics.");
        }

        private static void PathPolicyBlocksUnsafeNames()
        {
            var cases = new Dictionary<string, string>
            {
                { "", FileTransferPathPolicy.ReasonBlank },
                { "../x", FileTransferPathPolicy.ReasonTraversal },
                { "a/../../x", FileTransferPathPolicy.ReasonTraversal },
                { "." , FileTransferPathPolicy.ReasonTraversal },
                { "..", FileTransferPathPolicy.ReasonTraversal },
                { "/absolute", FileTransferPathPolicy.ReasonAbsolute },
                { "\\absolute", FileTransferPathPolicy.ReasonSeparator },
                { "a\\b", FileTransferPathPolicy.ReasonSeparator },
                { "a//b", FileTransferPathPolicy.ReasonEmptySegment },
                { "a/b/", FileTransferPathPolicy.ReasonEmptySegment },
                { "file.txt:stream", FileTransferPathPolicy.ReasonStream },
                { "C:/x", FileTransferPathPolicy.ReasonStream },
                { "CON", FileTransferPathPolicy.ReasonReserved },
                { "nul.txt", FileTransferPathPolicy.ReasonReserved },
                { "LPT9.log", FileTransferPathPolicy.ReasonReserved },
                { "trailing.", FileTransferPathPolicy.ReasonTrailingDot },
                { "trailing ", FileTransferPathPolicy.ReasonTrailingDot },
                { "bad<name", FileTransferPathPolicy.ReasonIllegalCharacter },
                { "bad|name", FileTransferPathPolicy.ReasonIllegalCharacter },
                { "bad\u0001name", FileTransferPathPolicy.ReasonIllegalCharacter },
                { "bad?name", FileTransferPathPolicy.ReasonIllegalCharacter },
                { "...", FileTransferPathPolicy.ReasonTrailingDot }
            };
            foreach (var pair in cases)
            {
                string reason;
                Assert(!FileTransferPathPolicy.TryValidateRelativePath(pair.Key, null, out reason),
                    "Should refuse: " + pair.Key);
                Assert(reason == pair.Value, "Reason for \"" + pair.Key + "\" was " + reason + ".");
            }

            var deep = string.Join("/", Enumerable.Repeat("d", 80).ToArray());
            string deepReason;
            Assert(!FileTransferPathPolicy.TryValidateRelativePath(deep, null, out deepReason) &&
                   deepReason == FileTransferPathPolicy.ReasonTooDeep, "Deep nesting must be refused.");

            var longName = new string('x', 300);
            string longReason;
            Assert(!FileTransferPathPolicy.TryValidateRelativePath(longName, null, out longReason) &&
                   longReason == FileTransferPathPolicy.ReasonSegmentTooLong, "Overlong names must be refused.");
        }

        private static void PathPolicyAcceptsRealNames()
        {
            var valid = new[]
            {
                "alpha.txt", "folder/alpha.txt", "中文 文件名.txt", "emoji \ud83d\ude00.txt",
                "spaces and 'quotes'.md", "a-b_c(1).tar.gz", "ünïcödé/ß.txt", "COM10.txt",
                "#hash", "!bang", "percent%20.txt", "tilde~.txt"
            };
            foreach (var path in valid)
            {
                string reason;
                Assert(FileTransferPathPolicy.TryValidateRelativePath(path, null, out reason),
                    "Should accept a normal name: " + path + " (" + reason + ")");
            }
            string rootReason;
            Assert(FileTransferPathPolicy.TryValidateRootName("我的文件夹", null, out rootReason),
                "Root names accept non-ASCII text.");
        }

        private static void PathCombineStaysInsideRoot()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipPathRoot-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            try
            {
                string full;
                string reason;
                Assert(FileTransferPathPolicy.TryCombine(root, "a/b.txt", out full, out reason),
                    "A normal path must combine.");
                Assert(full.StartsWith(Path.GetFullPath(root), StringComparison.OrdinalIgnoreCase),
                    "The combined path must stay inside the root.");
                Assert(!FileTransferPathPolicy.TryCombine(root, "../escape.txt", out full, out reason) &&
                       reason == FileTransferPathPolicy.ReasonTraversal,
                    "Traversal must be refused at combination time as well.");

                var junction = Path.Combine(root, "link");
                if (TryCreateDirectoryJunction(junction, Path.GetDirectoryName(root)))
                {
                    string guardReason;
                    Assert(!FileTransferPathPolicy.TryGuardExistingPath(root, Path.Combine(junction, "x.txt"), out guardReason) &&
                           guardReason == "reparse_point_in_path",
                        "An existing link inside the cache must block a write through it.");
                }
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void TaskStatesEnforceOrdering()
        {
            Assert(FileTransferStates.CanTransition(FileTransferTaskState.ManifestSent, FileTransferTaskState.Accepted),
                "A sent manifest may be accepted.");
            Assert(!FileTransferStates.CanTransition(FileTransferTaskState.ManifestSent, FileTransferTaskState.Transferring),
                "Transferring cannot begin before acceptance.");
            Assert(FileTransferStates.CanTransition(FileTransferTaskState.Transferring, FileTransferTaskState.Verifying),
                "Verification follows transfer.");
            Assert(FileTransferStates.CanTransition(FileTransferTaskState.Verifying, FileTransferTaskState.Completed),
                "Completion follows verification.");
            Assert(!FileTransferStates.CanTransition(FileTransferTaskState.Transferring, FileTransferTaskState.Completed),
                "A task may never complete without verification.");
            Assert(!FileTransferStates.CanTransition(FileTransferTaskState.Completed, FileTransferTaskState.Transferring),
                "A completed task cannot restart silently.");
            Assert(FileTransferStates.CanTransition(FileTransferTaskState.Completed, FileTransferTaskState.ClipboardReady),
                "The clipboard is published after completion.");
            Assert(!FileTransferStates.CanTransition(FileTransferTaskState.ClipboardReady, FileTransferTaskState.Completed),
                "A published task cannot go backwards.");
            Assert(FileTransferStates.CanTransition(FileTransferTaskState.Paused, FileTransferTaskState.Transferring),
                "A paused task resumes.");
            Assert(FileTransferStates.IsTerminal(FileTransferTaskState.Expired) &&
                   FileTransferStates.IsTerminal(FileTransferTaskState.Cancelled) &&
                   !FileTransferStates.IsTerminal(FileTransferTaskState.Verifying),
                "Terminal states must be explicit.");

            FileTransferTaskState parsed;
            Assert(FileTransferStates.TryParse("clipboard_ready", out parsed) && parsed == FileTransferTaskState.ClipboardReady,
                "Wire names parse without case sensitivity.");
            Assert(!FileTransferStates.TryParse("DONE", out parsed), "Unknown states are refused.");
        }

        private static void FrameCodecRoundTrips()
        {
            using (var stream = new MemoryStream())
            {
                FileTransferFrames.WriteJson(stream, FileTransferFrames.Hello, "{\"protocol\":\"file-transfer/1\"}");
                var data = new byte[10];
                for (var index = 0; index < data.Length; index++) data[index] = (byte)index;
                var digest = FileTransferHashing.HashBytes(data, 0, data.Length);
                FileTransferFrames.WriteChunk(stream, 3, 7, digest, data, data.Length);
                stream.Position = 0;

                var hello = FileTransferFrames.Read(stream);
                Assert(hello != null && hello.Type == FileTransferFrames.Hello &&
                       hello.PayloadText.IndexOf("file-transfer/1", StringComparison.Ordinal) >= 0,
                    "A control frame must round trip.");

                var chunk = FileTransferFrames.Read(stream);
                int entryIndex;
                int chunkIndex;
                byte[] readDigest;
                byte[] readData;
                int length;
                Assert(FileTransferFrames.TryReadChunk(chunk, out entryIndex, out chunkIndex, out readDigest, out readData, out length),
                    "A chunk frame must parse.");
                Assert(entryIndex == 3 && chunkIndex == 7 && length == data.Length, "Chunk coordinates must round trip.");
                Assert(FileTransferHashing.ConstantTimeEquals(digest, readDigest), "The chunk digest must round trip.");
                Assert(readData.SequenceEqual(data), "Chunk bytes must round trip.");
                Assert(FileTransferFrames.Read(stream) == null, "A clean end of stream returns null.");
            }
        }

        private static void FrameCodecRejectsBadLengths()
        {
            var bad = new byte[] { 0x7F, 0xFF, 0xFF, 0xFF, FileTransferFrames.Ping };
            using (var stream = new MemoryStream(bad))
            {
                try
                {
                    FileTransferFrames.Read(stream);
                    throw new InvalidOperationException("An oversized frame must be refused.");
                }
                catch (InvalidDataException)
                {
                }
            }
            var zero = new byte[] { 0, 0, 0, 0 };
            using (var stream = new MemoryStream(zero))
            {
                try
                {
                    FileTransferFrames.Read(stream);
                    throw new InvalidOperationException("A zero-length frame must be refused.");
                }
                catch (InvalidDataException)
                {
                }
            }
            var truncated = new byte[] { 0, 0, 0, 9, FileTransferFrames.Ping };
            using (var stream = new MemoryStream(truncated))
            {
                try
                {
                    FileTransferFrames.Read(stream);
                    throw new InvalidOperationException("A truncated frame must be refused.");
                }
                catch (EndOfStreamException)
                {
                }
            }
        }

        private static void ScannerBuildsSingleRootManifest()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipScan-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var folder = Path.Combine(root, "我的文件夹");
            Directory.CreateDirectory(folder);
            Directory.CreateDirectory(Path.Combine(folder, "empty folder"));
            Directory.CreateDirectory(Path.Combine(folder, "nested", "deep"));
            WriteTextFile(Path.Combine(folder, "alpha.txt"), "hello world");
            WriteTextFile(Path.Combine(folder, "中文 名称.txt"), "中文内容");
            WriteTextFile(Path.Combine(folder, "nested", "deep", "small.bin"), new string('x', 5000));
            var emptyName = Path.Combine(folder, "empty.txt");
            WriteTextFile(emptyName, string.Empty);
            try
            {
                var result = FileTransferScanner.Scan(new[] { folder }, new FileTransferScanner.ScanOptions());
                Assert(result.Succeeded, "Scanning a normal folder must succeed: " + result.ErrorMessage);
                var manifest = result.Manifest;
                Assert(string.Equals(manifest.Layout, FileTransferProtocol.LayoutSingleRoot, StringComparison.Ordinal),
                    "One folder uses the single-root layout so paste creates the folder itself.");
                Assert(string.Equals(manifest.Operation, FileTransferProtocol.OperationCopy, StringComparison.Ordinal),
                    "The scanner only ever produces copy semantics.");
                Assert(manifest.Entries[0].IsDirectory &&
                       string.Equals(manifest.Entries[0].RelativePath, manifest.RootName, StringComparison.Ordinal),
                    "The root folder must be the first entry.");
                Assert(manifest.TotalDirectories == 4, "Four folders expected (root, empty, nested, deep).");
                Assert(manifest.TotalFiles == 4, "Four files expected.");

                var paths = manifest.Entries.Select(entry => entry.RelativePath).ToList();
                Assert(paths.Contains("我的文件夹/empty folder"), "Empty folders must be listed explicitly.");
                Assert(paths.Contains("我的文件夹/中文 名称.txt"), "Non-ASCII names must survive.");

                var alpha = manifest.Entries.First(entry => entry.RelativePath.EndsWith("alpha.txt", StringComparison.Ordinal));
                Assert(alpha.Size == Encoding.UTF8.GetByteCount("hello world") && FileTransferProtocol.IsSha256Hex(alpha.Sha256),
                    "File entries carry the byte length and a hex SHA-256.");

                var verify = FileTransferHashing.HashFileHex(Path.Combine(folder, "alpha.txt"));
                Assert(string.Equals(verify, alpha.Sha256, StringComparison.Ordinal), "The stored hash must match the file.");

                string reason;
                string message;
                Assert(manifest.TryValidate(FileTransferLimits.Default(), false, out reason, out message),
                    "A scanned manifest must validate.");

                var second = FileTransferScanner.Scan(new[] { folder }, new FileTransferScanner.ScanOptions());
                Assert(second.Succeeded && string.Equals(second.Manifest.ComputeDigest(), manifest.ComputeDigest(), StringComparison.Ordinal),
                    "Scanning the same tree twice must produce the same digest.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void ScannerBuildsFlatManifest()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipScanFlat-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var first = Path.Combine(root, "one.txt");
            var second = Path.Combine(root, "two.bin");
            WriteTextFile(first, "one");
            WriteTextFile(second, "two");
            try
            {
                var result = FileTransferScanner.Scan(new[] { first, second }, new FileTransferScanner.ScanOptions());
                Assert(result.Succeeded, "Scanning several files must succeed: " + result.ErrorMessage);
                Assert(string.Equals(result.Manifest.Layout, FileTransferProtocol.LayoutFlat, StringComparison.Ordinal),
                    "Several copied files use the flat layout so paste does not add a wrapper folder.");
                Assert(result.Manifest.TotalFiles == 2 && result.Manifest.TotalDirectories == 0,
                    "Both files must be listed without directories.");
                Assert(result.Manifest.Entries.All(entry => entry.RelativePath.IndexOf('/') < 0),
                    "Flat entries are top-level names.");

                // Copying a folder and a file from inside it must not duplicate the file.
                var nested = Path.Combine(root, "folder");
                Directory.CreateDirectory(nested);
                WriteTextFile(Path.Combine(nested, "inner.txt"), "inner");
                var overlap = FileTransferScanner.Scan(new[] { nested, Path.Combine(nested, "inner.txt") },
                    new FileTransferScanner.ScanOptions());
                Assert(overlap.Succeeded, "An overlapping selection must still scan.");
                Assert(overlap.Manifest.TotalFiles == 1,
                    "A file inside a copied folder must not be transferred twice.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void ScannerSkipsLinks()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipScanLink-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var folder = Path.Combine(root, "tree");
            Directory.CreateDirectory(folder);
            WriteTextFile(Path.Combine(folder, "real.txt"), "real");
            var linkPath = Path.Combine(folder, "link");
            var outside = Path.Combine(root, "outside");
            Directory.CreateDirectory(outside);
            WriteTextFile(Path.Combine(outside, "secret.txt"), "secret");
            var created = TryCreateDirectoryJunction(linkPath, outside);
            try
            {
                var result = FileTransferScanner.Scan(new[] { folder }, new FileTransferScanner.ScanOptions());
                Assert(result.Succeeded, "Scanning must still succeed with a link present: " + result.ErrorMessage);
                var manifest = result.Manifest;
                Assert(!manifest.Entries.Any(entry => entry.RelativePath.EndsWith("/link", StringComparison.Ordinal)),
                    "A link must never appear in the manifest.");
                Assert(!manifest.Entries.Any(entry => entry.RelativePath.IndexOf("secret.txt", StringComparison.Ordinal) >= 0),
                    "Nothing behind a link may be transferred.");
                if (created)
                {
                    Assert(result.Skipped.Any(item => item.Reason == FileTransferScanner.ReasonSymlink),
                        "The link must be reported as a skipped item.");
                }
                Assert(manifest.TotalFiles == 1, "Only the real file is transferred.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void ScannerEnforcesItemLimits()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipScanLimit-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            try
            {
                for (var index = 0; index < 6; index++)
                {
                    WriteTextFile(Path.Combine(root, "file" + index + ".txt"), "x");
                }
                var options = new FileTransferScanner.ScanOptions();
                options.Limits.MaximumFiles = 3;
                var result = FileTransferScanner.Scan(new[] { root }, options);
                Assert(!result.Succeeded && result.ErrorReason == FileTransferScanner.ReasonTooMany,
                    "The scanner must refuse more files than the configured limit.");
                Assert(result.ErrorMessage.Length > 0, "The refusal needs a message a person can read.");
            }
            finally
            {
                TryDeleteDirectory(root);
            }
        }

        private static void SettingsPersistWithSafeDefaults()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipTransferSettings-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var store = new SettingsStore(directory);
                var settings = store.Load();
                Assert(!settings.FileTransferEnabled, "Cross-device file clipboard must stay off until it is chosen.");
                Assert(settings.FileTransferAutoReceive, "Receiving from paired devices defaults to on once the feature is enabled.");
                Assert(settings.FileTransferCacheDirectory.Length > 0, "A default cache folder must be chosen.");
                Assert(settings.FileTransferCacheMaxBytes == FileTransferDefaults.CacheMaxBytes,
                    "A new install must use the documented 1 GB cache ceiling.");
                Assert(settings.FileTransferRetentionHours == FileTransferDefaults.RetentionHours,
                    "A new install must keep received files for the documented seven days.");
                Assert(settings.FileTransferAutoCacheMaxBytes == FileTransferDefaults.AutoCacheMaxBytes,
                    "The documented auto-cache threshold is 20 MB.");
                Assert(!settings.FileTransferPublishToClipboard,
                    "Received files must not replace the clipboard until the user turns that on.");
                Assert(settings.FileTransferAutoCacheMode == FileTransferModes.Small,
                    "Only small files are copied right away by default.");
                Assert(settings.FileTransferMaxConcurrentTransfers == 2, "The documented concurrency default is 2.");

                settings.FileTransferEnabled = true;
                settings.FileTransferCacheMaxBytes = 1;
                settings.FileTransferRetentionHours = 0;
                settings.FileTransferMaxConcurrentTransfers = 99;
                settings.FileTransferBroadcastToAll = true;
                settings.FileTransferCacheDirectory = Path.Combine(directory, "cache");
                store.Save(settings);

                var reloaded = store.Load();
                Assert(reloaded.FileTransferEnabled, "The enable choice must persist.");
                Assert(reloaded.FileTransferBroadcastToAll, "The broadcast choice must persist.");
                Assert(reloaded.FileTransferCacheMaxBytes >= 64L * 1024L * 1024L, "The cache size must be clamped up to the minimum.");
                Assert(reloaded.FileTransferRetentionHours >= 1, "Retention must be clamped to at least one hour.");
                Assert(reloaded.FileTransferMaxConcurrentTransfers <= 4, "Concurrency must be clamped to four.");
                Assert(reloaded.FileTransferCacheDirectory == settings.FileTransferCacheDirectory, "The chosen cache folder must persist.");
            }
            finally
            {
                TryDeleteDirectory(directory);
            }
        }

        private static void PreferencesPageHasHelp()
        {
            var settings = new AppSettings();
            settings.FileTransferEnabled = true;
            settings.FileTransferCacheMaxBytes = 3L * 1024L * 1024L * 1024L;
            settings.FileTransferRetentionHours = 12;
            settings.FileTransferMaxConcurrentTransfers = 3;
            settings.FileTransferBroadcastToAll = true;
            settings.FileTransferCacheDirectory = Path.Combine(Path.GetTempPath(), "PaxclipCacheFolder");
            settings.FileTransferAutoCacheMode = FileTransferModes.Types;
            settings.FileTransferAutoCacheMaxBytes = 25L * 1024L * 1024L;
            settings.FileTransferBlockedExtensions = new List<string> { ".key", ".pem" };
            settings.FileTransferExcludedDirectories = new List<string> { @"C:\Work\Private" };
            settings.FileTransferSkipSystemFiles = false;
            var page = new FileTransferPreferencesPage(settings, null);
            try
            {
                ContextHelp.Prepare(page.Page, true);
                var missing = new List<string>();
                Action<Control> inspect = null;
                inspect = delegate(Control parent)
                {
                    foreach (Control control in parent.Controls)
                    {
                        if (control is TextBoxBase || control is NumericUpDown || control is ComboBox ||
                            control is ButtonBase || control is ListBox || control is TabControl)
                        {
                            Assert(string.IsNullOrEmpty(control.AccessibleDescription),
                                "Explanations belong in F1 help, not automatic speech: " + ContextHelp.ControlName(control));
                            var help = ContextHelp.Description(control);
                            if (help.StartsWith("Enter or review") || help.StartsWith("Type a number") ||
                                help.StartsWith("Choose an option") || help.StartsWith("Space changes") ||
                                help.StartsWith("Activate this command") || help.StartsWith("Navigate items"))
                            {
                                missing.Add(ContextHelp.ControlName(control));
                            }
                        }
                        inspect(control);
                    }
                };
                inspect(page.Page);
                Assert(missing.Count == 0, "Missing file transfer help: " + string.Join("; ", missing.ToArray()));

                var applied = new AppSettings();
                page.ApplyTo(applied);
                Assert(applied.FileTransferCacheMaxBytes == 3L * 1024L * 1024L * 1024L,
                    "The page must round trip the cache size it shows.");
                Assert(applied.FileTransferPublishToClipboard == settings.FileTransferPublishToClipboard,
                    "The page must round trip the clipboard hand-off choice.");
                Assert(applied.FileTransferAutoCacheMode == settings.FileTransferAutoCacheMode,
                    "The page must round trip the automatic caching choice.");
                Assert(applied.FileTransferAutoCacheMaxBytes == settings.FileTransferAutoCacheMaxBytes,
                    "The page must round trip the automatic caching threshold.");
                Assert(applied.FileTransferSkipHiddenFiles == settings.FileTransferSkipHiddenFiles &&
                    applied.FileTransferSkipSystemFiles == settings.FileTransferSkipSystemFiles,
                    "The page must round trip the hidden and system file choices.");
                Assert(applied.FileTransferBlockedExtensions.Count == settings.FileTransferBlockedExtensions.Count &&
                    applied.FileTransferBlockedExtensions.Contains(".pem"),
                    "The page must round trip the blocked extensions.");
                Assert(applied.FileTransferExcludedDirectories.Count == settings.FileTransferExcludedDirectories.Count,
                    "The page must round trip the excluded folders.");
                Assert(applied.FileTransferRetentionHours == 12, "The page must round trip retention hours.");
                Assert(applied.FileTransferMaxConcurrentTransfers == 3, "The page must round trip concurrency.");
                Assert(applied.FileTransferBroadcastToAll, "The page must round trip the broadcast choice.");
                Assert(applied.FileTransferCacheDirectory == settings.FileTransferCacheDirectory,
                    "The page must round trip the cache folder.");
            }
            finally
            {
                page.Shutdown();
            }
        }

        private static void FileDropPayloadLooksNative()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipFileDrop-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var file = Path.Combine(directory, "receipt.txt");
            WriteTextFile(file, "payload");
            try
            {
                var data = FileTransferClipboardAdapter.BuildCopyDataObject(new[] { file, file });
                Assert(data != null, "A file list must produce clipboard data.");
                Assert(data.GetDataPresent(DataFormats.FileDrop, false), "Explorer pastes CF_HDROP, so FileDrop must be present.");
                var paths = data.GetData(DataFormats.FileDrop, false) as string[];
                Assert(paths != null && paths.Length == 1 && paths[0] == file,
                    "Duplicate paths must collapse to one entry.");
                var effect = data.GetData(FileTransferClipboardAdapter.PreferredDropEffectFormat, false) as Stream;
                Assert(effect != null && effect.Length == 4, "Explorer reads the drop effect as a four-byte stream.");
                effect.Position = 0;
                var bytes = new byte[4];
                effect.Read(bytes, 0, 4);
                Assert(BitConverter.ToInt32(bytes, 0) == FileTransferClipboardAdapter.DropEffectCopy,
                    "Received files are always offered as a copy, never a move.");
                Assert(!data.GetDataPresent(DataFormats.UnicodeText, false),
                    "A plain-text copy of the paths made some programs paste a path instead of the file.");

                Assert(FileTransferClipboardAdapter.SameSelection(new[] { file }, new[] { file }), "The same list must match.");
                Assert(!FileTransferClipboardAdapter.SameSelection(new[] { file }, new[] { directory }),
                    "A different list must not match, or received files could be re-sent by mistake.");

                if (string.Equals(Environment.GetEnvironmentVariable("CLIPMAN_LIVE_CLIPBOARD_TESTS"), "1", StringComparison.Ordinal))
                {
                    var live = FileTransferClipboardAdapter.BuildCopyDataObject(new[] { file });
                    Clipboard.SetDataObject(live, true);
                    var readBack = Clipboard.GetDataObject();
                    var roundTrip = readBack == null ? null : readBack.GetData(DataFormats.FileDrop, false) as string[];
                    Assert(roundTrip != null && roundTrip.Length == 1 && roundTrip[0] == file,
                        "Windows must hand the file drop back to the next program unchanged.");
                }
            }
            finally
            {
                TryDeleteDirectory(directory);
            }
        }

        /// <summary>
        /// The feature is off by default, so pairing must not require the user to turn it on first.
        /// The listener may start for pairing, but it must not accept files while the switch is off.
        /// </summary>
        private static void PairingWorksWhileDisabled()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipTransferService-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var settings = new AppSettings();
            settings.FileTransferEnabled = false;
            using (var service = new FileTransferService(settings, directory,
                delegate { return true; }, null, delegate { return "TEST"; }))
            {
                Assert(!service.Running, "A disabled service must not be running.");
                Assert(service.EnsureRunningForPairing(), "Pairing must be able to start the listener.");
                Assert(service.Running, "The listener must report that it is running.");
                var code = service.BeginPairing();
                Assert(code.Length == 6, "A six-digit pairing code must be produced while disabled.");
                Assert(service.Running, "The service must stay alive for the pairing window.");
            }
        }

        /// <summary>
        /// The regression that made pairing look unresponsive: the button was disabled while the
        /// feature was off, so a click did nothing at all.
        /// </summary>
        private static void PairButtonEnabledWhileOff()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipTransferService-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var settings = new AppSettings();
            settings.FileTransferEnabled = false;
            settings.FileTransferCacheDirectory = Path.Combine(directory, "cache");
            using (var service = new FileTransferService(settings, directory,
                delegate { return true; }, null, delegate { return "TEST"; }))
            {
                var page = new FileTransferPreferencesPage(settings, service);
                try
                {
                    var button = FindButton(page.Page, "&Pair a device...");
                    Assert(button != null, "The pair button must exist.");
                    Assert(button.Enabled, "The pair button must be clickable before the feature is turned on.");
                }
                finally
                {
                    page.Shutdown();
                }
            }
        }

        private static Button FindButton(Control root, string text)
        {
            foreach (Control child in root.Controls)
            {
                var button = child as Button;
                if (button != null && string.Equals(button.Text, text, StringComparison.Ordinal)) return button;
                var nested = FindButton(child, text);
                if (nested != null) return nested;
            }
            return null;
        }

        private static void ServiceLifecycle()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipTransferService-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var published = new List<string>();
            var settings = new AppSettings();
            settings.FileTransferEnabled = true;
            settings.FileTransferCacheDirectory = Path.Combine(directory, "cache");
            var service = new FileTransferService(settings, directory,
                delegate(IList<string> paths) { published.AddRange(paths); return true; }, null, delegate { return "TEST-PC"; });
            try
            {
                service.ApplySettings();
                Assert(service.Running, "Enabling the feature must start the listener.");
                Assert(service.ListenPort > 0, "The listener must have a real port.");
                Assert(service.LocalDeviceId.StartsWith("did:clipman:cert:", StringComparison.Ordinal),
                    "The device id must derive from the certificate.");
                Assert(File.Exists(Path.Combine(directory, "Identity", "identity.bin")),
                    "The identity must be stored next to the settings.");
                Assert(service.Devices().Count == 0, "A fresh install has no paired devices.");
                Assert(!service.PairingOpen, "Pairing is closed until the user asks for a code.");
                Assert(service.Activities(10).Count == 0, "Nothing is running yet.");

                var code = service.BeginPairing();
                Assert(code.Length == 6 && service.PairingOpen, "Starting pairing must open a one-minute window.");
                service.EndPairing();
                Assert(!service.PairingOpen, "Closing pairing must clear the window.");

                service.QueueClipboardCopy(new[] { Path.Combine(directory, "missing.txt") }, "Copy");
                ThreadingHelper.Sleep(300);
                Assert(service.LastError.Length > 0,
                    "A copy with no paired device must explain why nothing was sent.");

                settings.FileTransferEnabled = false;
                service.ApplySettings();
                Assert(!service.Running, "Turning the feature off must stop the listener.");
            }
            finally
            {
                service.Dispose();
                TryDeleteDirectory(directory);
            }
        }

        private sealed class ThreadingHelper
        {
            public static void Sleep(int milliseconds)
            {
                System.Threading.Thread.Sleep(milliseconds);
            }
        }

        private static void CopySemanticsOnly()
        {
            Assert(FileTransferService.IsCopyOperation("Copy"), "A plain copy must be sent.");
            Assert(FileTransferService.IsCopyOperation(string.Empty), "An unknown drop effect still means copy.");
            Assert(!FileTransferService.IsCopyOperation("Move"), "A cut must never be sent between devices.");
            Assert(!FileTransferService.IsCopyOperation("Copy or Move"),
                "When the source could mean either, Paxclip must stay on this device.");
            Assert(FileTransferService.IsCopyOperation("Copy or Link"), "A link that also copies is still a copy.");
        }

        private static void SharedVectorsAgree()
        {
            var root = Environment.GetEnvironmentVariable("CLIPMAN_REPO_ROOT");
            if (string.IsNullOrEmpty(root)) return;
            var manifestPath = Path.Combine(root, "tools", "file-transfer-vectors", "manifest-basic.json");
            var pathCasesPath = Path.Combine(root, "tools", "file-transfer-vectors", "path-cases.json");
            if (!File.Exists(manifestPath) || !File.Exists(pathCasesPath))
            {
                throw new InvalidOperationException("The shared file-transfer vectors are missing.");
            }

            string error;
            var manifest = FileTransferManifest.FromJson(File.ReadAllText(manifestPath, Encoding.UTF8), out error);
            Assert(manifest != null, "The cross-client manifest must parse: " + error);
            Assert(manifest.Entries.Count == 4, "The vector lists four entries.");
            Assert(manifest.TotalFiles == 2 && manifest.TotalDirectories == 2 && manifest.TotalBytes == 3,
                "The vector counters must round trip.");
            string reason;
            string message;
            Assert(manifest.TryValidate(FileTransferLimits.Default(), false, out reason, out message),
                "The cross-client manifest must validate: " + reason + " " + message);

            var cases = FileTransferJson.ParseObject(File.ReadAllText(pathCasesPath, Encoding.UTF8));
            var valid = FileTransferJson.GetArray(cases, "valid");
            for (var index = 0; index < valid.Count; index++)
            {
                var value = valid[index] as string;
                Assert(value != null && FileTransferPathPolicy.TryValidateRelativePath(value, null, out reason),
                    "The shared vector says this name is acceptable: " + value + " (" + reason + ")");
            }
            var invalid = FileTransferJson.GetArray(cases, "invalid");
            for (var index = 0; index < invalid.Count; index++)
            {
                var item = invalid[index] as IDictionary<string, object>;
                Assert(item != null, "An invalid path case must be an object.");
                var value = FileTransferJson.GetString(item, "path", string.Empty);
                var expected = FileTransferJson.GetString(item, "reason", string.Empty);
                var accepted = FileTransferPathPolicy.TryValidateRelativePath(value, null, out reason);
                Assert(!accepted && reason == expected,
                    "Path \"" + value + "\" should be refused as " + expected + " but was " + reason + ".");
            }
        }

        internal static FileTransferManifest SampleManifest()
        {
            var manifest = new FileTransferManifest();
            manifest.TransferId = "0123456789abcdef0123456789abcdef";
            manifest.SourceDeviceId = "did:clipman:p256:test";
            manifest.SourceDeviceName = "TEST-DEVICE";
            manifest.RootName = "alpha.txt";
            manifest.Layout = FileTransferProtocol.LayoutFlat;
            manifest.ChunkSize = FileTransferProtocol.DefaultChunkSize;
            manifest.CreatedUnixMs = FileTransferProtocol.NowUnixMs();
            manifest.ExpiresUnixMs = manifest.CreatedUnixMs + 24L * 60L * 60L * 1000L;
            manifest.Entries.Add(new FileTransferEntry
            {
                EntryId = "e1",
                RelativePath = "alpha.txt",
                Type = FileTransferProtocol.EntryFile,
                Size = 3,
                Sha256 = FileTransferProtocol.Hex(FileTransferHashing.HashText("abc")),
                ModifiedTime = manifest.CreatedUnixMs / 1000
            });
            manifest.Entries.Add(new FileTransferEntry
            {
                EntryId = "e2",
                RelativePath = "beta.txt",
                Type = FileTransferProtocol.EntryFile,
                Size = 0,
                Sha256 = FileTransferProtocol.Hex(FileTransferHashing.HashText(string.Empty))
            });
            manifest.TotalFiles = 2;
            manifest.TotalDirectories = 0;
            manifest.TotalBytes = 3;
            return manifest;
        }

        internal static void WriteTextFile(string path, string contents)
        {
            var bytes = Encoding.UTF8.GetBytes(contents ?? string.Empty);
            using (var stream = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None))
            {
                stream.Write(bytes, 0, bytes.Length);
            }
        }

        internal static bool TryCreateDirectoryJunction(string linkPath, string targetPath)
        {
            try
            {
                if (Directory.Exists(linkPath)) return true;
                var start = new System.Diagnostics.ProcessStartInfo("cmd.exe",
                    "/c mklink /J \"" + linkPath + "\" \"" + targetPath + "\"")
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true
                };
                using (var process = System.Diagnostics.Process.Start(start))
                {
                    process.StandardOutput.ReadToEnd();
                    process.StandardError.ReadToEnd();
                    process.WaitForExit(10000);
                    return process.ExitCode == 0 && Directory.Exists(linkPath);
                }
            }
            catch
            {
                return false;
            }
        }

        internal static void TryDeleteDirectory(string path)
        {
            try
            {
                if (Directory.Exists(path)) Directory.Delete(path, true);
            }
            catch
            {
            }
        }

        internal static void Assert(bool condition, string message)
        {
            if (!condition) throw new InvalidOperationException(message);
        }

        internal static void Expect<TException>(Action action, string message) where TException : Exception
        {
            try
            {
                action();
            }
            catch (TException)
            {
                return;
            }
            throw new InvalidOperationException(message);
        }
    }
}