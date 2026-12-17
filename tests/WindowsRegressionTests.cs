using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace Clipman.Tests
{
    internal static class WindowsRegressionTests
    {
        private static int failures;

        [STAThread]
        private static int Main()
        {
            Run("multi-copy marks selected entries with one save", MultiCopyMarksEntriesWithOneSave);
            Run("clearing shared history prevents a stale device from bringing it back", ClearHistorySurvivesStaleDevice);
            Run("merge timing retains the original clipboard notification time", MergeTimingRetainsNotificationTime);
            Run("native queued copies retain merge timing through a stalled UI", NativeQueuedCopiesRetainMergeTiming);
            Run("local-cache startup requests an unremembered password", LocalCacheStartupRequestsPassword);
            Run("startup unlock preserves the remember-password choice", StartupUnlockPreservesRememberChoice);
            Run("startup unlock cancellation preserves settings and history", StartupUnlockCancellationPreservesData);
            Run("startup unlock retries without saving an incorrect password", StartupUnlockRetriesIncorrectPassword);
            Run("startup unlock covers imported and auxiliary histories", StartupUnlockCoversSeedAndAuxiliaryHistory);
            Run("an existing cache takes precedence over an unused seed", StartupUnlockIgnoresUnusedSeed);
            Run("quoted data paths and remembered passwords survive restart", QuotedDataPathSurvivesRestart);
            Run("selecting the current custom folder does not switch to portable storage", CustomFolderIsNotPortableDefault);
            Run("unavailable custom settings do not get replaced by defaults", MissingCustomSettingsDoNotResetPreferences);
            Run("plain F1 is never captured as a global hotkey", PlainF1IsNeverCaptured);
            Run("context help preserves explanations without private values", ContextHelpPreservesExplanations);
            Run("desktop dialog controls have tailored context help", PreferencesHaveContextHelp);
            Run("Quick Clip restores one existing draft", QuickClipRestoresOneExistingDraft);
            Run("Quick Clip saves and cancels its modeless draft", QuickClipSavesAndCancelsDraft);
            Run("database container caps are aligned", DatabaseContainerCapsAreAligned);
            Run("storage retries contain network failures", StorageRetriesContainNetworkFailures);
            Run("storage recovery publishes availability transitions", StorageRecoveryPublishesAvailabilityTransitions);
            Run("existing instances have a dedicated recovery signal", ExistingInstancesHaveRecoverySignal);
            Run("paste input keeps Control active through V", PasteInputKeepsControlActiveThroughV);
            Run("bounded exact reads handle partial streams", BoundedExactReadsHandlePartialStreams);
            Run("encrypted database round trip", EncryptedDatabaseRoundTrip);
            Run("URL length is bounded before presentation or fetch", UrlLengthIsBounded);
            Run("Open Link accepts only standalone web links", OpenLinkAcceptsOnlyStandaloneWebLinks);
            Run("F4 accepts keyboard actions on selected preview text", EntryPreviewHandlesSelectionShortcuts);
            Run("clipboard text fields leave word navigation to Windows", ClipboardTextFieldsUseNativeWordNavigation);
            Run("URL-only clipboard items are imported as links", UrlOnlyClipboardItemsAreImportedAsLinks);
            Run("URL labels accept characters that are illegal in Windows paths", UrlLabelsAcceptWindowsPathCharacters);
            Run("download links provide a persistent fallback name", DownloadLinksProvidePersistentFallbackName);
            Run("link labels remove unsafe Unicode categories", LinkLabelsRemoveUnsafeUnicode);
            Run("runtime logs rotate with a bounded generation count", RuntimeLogsRotateWithBoundedGenerations);
            Run("the updater selects the Windows package when a release has several ZIP assets", UpdaterSelectsWindowsPackageFromMixedReleaseAssets);
            Run("the updater skips newer releases without a Windows package", UpdaterSkipsReleasesWithoutWindowsPackage);
            Run("Windows update signatures bind the package bytes and version", WindowsUpdateSignaturesBindPackageAndVersion);
            Run("the Windows updater restores old resources after replacement fails", WindowsUpdateRestoresPreviousFiles);
            Run("image preview is keyboard focusable and accessible", ImagePreviewIsKeyboardFocusable);
            Run("image viewers preserve bytes, dates and history", ImageViewerFilesPreserveHistory);
            Run("embedded image clipboard includes an Explorer file drop", EmbeddedImageClipboardIncludesExplorerFileDrop);
            Run("embedded image properties preserve image content", EmbeddedImagePropertiesPreserveImageContent);
            Run("embedded image file-drop cache cleanup is bounded", EmbeddedImageFileDropCacheCleanupIsBounded);
            Run("copied image files use the bounded Rich Text image path", CopiedImageFilesUseBoundedRichTextPath);
            Run("Quick Paste snapshots avoid opaque OLE clipboard formats", QuickPasteSnapshotAvoidsOpaqueOleFormats);
            Run("single-modifier hotkey warning preference defaults and round trips", SingleModifierHotkeyWarningPreferenceDefaultsAndRoundTrips);
            Run("Quick Clip settings and manual entries round trip", QuickClipSettingsAndManualEntriesRoundTrip);
            Run("startup capture preserves existing clip ownership", StartupCapturePreservesExistingClipOwnership);
            Run("filtered pinned links move within the visible section", FilteredPinnedLinksMoveWithinVisibleSection);
            Run("entry editors reserve Enter for multiline text", EntryEditorsReserveEnterForMultilineText);
            Run("history window constructs before an entry is selected", HistoryWindowConstructsWithoutSelection);
            Run("history explanations are reserved for F1 help", HistoryExplanationsAreReservedForHelp);
            Run("unchanged history reloads keep native rows stable", UnchangedHistoryReloadsKeepNativeRowsStable);
            Run("name and content copy formatting is deterministic", NameAndContentCopyFormattingIsDeterministic);
            Run("multiple-entry separators are configurable", MultipleEntrySeparatorsAreConfigurable);
            Run("bursts of Windows clipboard notifications settle on the newest sequence", ClipboardNotificationsSettleOnNewestSequence);
            Run("duplicate Windows clipboard notifications are processed once", ClipboardNotificationStateRejectsDuplicateWindowsNotifications);
            Run("internal clipboard suppression cannot swallow a later external copy", InternalClipboardSuppressionDoesNotLeak);
            Run("application-specific clipboard compatibility is centralised", ClipboardApplicationCompatibilityIsCentralised);
            Run("clipboard flood protection is source-specific and recovers", ClipboardFloodProtectionIsSourceSpecificAndRecovers);
            Run("ClipMerge requires a deliberate matching second clipboard event", ClipMergeRequiresMatchingSecondEvent);
            Run("ClipMerge coalesces duplicates and rejects stale cut sources", ClipMergeCoalescesDuplicatesAndRejectsStaleCuts);
            Run("ClipMerge rejects mixed and mismatched file operations", ClipMergeRejectsUnsafeCombinations);
            Run("ClipMerge settings are conservative", ClipMergeSettingsAreConservative);
            Run("ClipMerge replaces partial entries without modifying pins", ClipMergePreservesPinnedEntriesAndRemovesPartials);
            Run("ClipMerge combines file events without retaining a partial", ClipMergeCombinesFileEvents);
            Run("shared executable updates require install-local settings", SharedExecutableUpdatesRequireInstallLocalSettings);
            Run("command-line history operations use the active storage database", CommandLineHistoryOperationsUseActiveStorageDatabase);
            Run("Send To accepts known extensionless text files", SendToAcceptsKnownExtensionlessTextFiles);
            Run("running history reloads explicit external changes", RunningHistoryReloadsExplicitExternalChanges);
            Run("command-line entries retain the configured device identity", CommandLineEntriesRetainConfiguredDeviceIdentity);
            Run("command-line clipboard handoff is exact, consumable, and bounded", CommandLineClipboardHandoffIsBounded);
            Run("newer entries survive stale relocation markers", NewerEntriesSurviveStaleRelocationMarkers);
            Run("duplicate text converges on one stable identity", DuplicateTextConvergesOnStableIdentity);
            Run("local network policy enforces private boundary", LocalNetworkPolicyEnforcesPrivateBoundary);
            Run("legacy server settings fall back to local and migrate cache", LegacyServerSettingsFallBackToLocalAndMigrateCache);
            Run("legacy paired-devices json ignores relay fields", LegacyPairedDevicesJsonIgnoresRelayFields);
            Run("updater defaults to manual and targets Paxclip repo", UpdaterDefaultsToManualAndTargetsPaxclipRepo);
            FileTransferTests.RunAll(delegate(string name, Action test) { Run(name, test); });
            FileTransferCacheTests.RunAll(delegate(string name, Action test) { Run(name, test); });
            FileTransferTransportTests.RunAll(delegate(string name, Action test) { Run(name, test); });
            FileTransferDnsTests.RunAll(delegate(string name, Action test) { Run(name, test); });
            LocalizationTests.RunAll(delegate(string name, Action test) { Run(name, test); });

            Console.WriteLine(failures == 0 ? "All Windows regression tests passed." : failures + " Windows regression test(s) failed.");
            return failures == 0 ? 0 : 1;
        }

        private static void MultiCopyMarksEntriesWithOneSave()
        {
            const string password = "synthetic multi-copy password";
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipMultiCopy-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var seed = new ClipDatabase();
                for (var index = 0; index < 4; index++)
                    seed.Entries.Add(new ClipEntry { Text = "Synthetic selection " + index, LastUsedUnixMs = 1 });
                var path = Path.Combine(directory, "history.clipdb");
                ClipDatabaseFile.SaveAtomic(path, seed, password);
                var beforeUpdated = ClipDatabaseFile.Load(path, password).UpdatedUnixMs;
                Thread.Sleep(25);
                using (var store = new ClipStore(path, password, "Synthetic device"))
                {
                    var timer = System.Diagnostics.Stopwatch.StartNew();
                    var ids = seed.Entries.Select(entry => entry.Id).ToArray();
                    store.MarkUsedMany(ids.Concat(new[] { ids[0], "missing", null }));
                    timer.Stop();
                    Console.WriteLine("Multi-copy fixture: 1 save, " + timer.ElapsedMilliseconds + " ms.");
                    var saved = ClipDatabaseFile.Load(path, password);
                    Assert(saved.UpdatedUnixMs > beforeUpdated, "MarkUsedMany did not persist the updated database.");
                    Assert(saved.Entries.All(entry => entry.LastUsedUnixMs > 1), "Some selected timestamps were not persisted.");
                    Assert(saved.Entries.Select(entry => entry.LastUsedUnixMs).Distinct().Count() == 1, "One selection received inconsistent timestamps.");
                    Thread.Sleep(25);
                    store.MarkUsedMany(new[] { "missing", (string)null });
                    var afterMissing = ClipDatabaseFile.Load(path, password);
                    Assert(afterMissing.UpdatedUnixMs == saved.UpdatedUnixMs, "Missing IDs caused an unnecessary save.");
                }
            }
            finally { Directory.Delete(directory, true); }
        }

        private static void MergeTimingRetainsNotificationTime()
        {
            var observe = typeof(ClipboardNotificationState).GetMethod("Observe", new[] { typeof(uint), typeof(long?) });
            var take = typeof(ClipboardNotificationState).GetMethod("TakePending", new[] { typeof(long?).MakeByRefType() });
            Assert(observe != null && take != null, "Clipboard notifications discard their original timing before capture.");
            var state = new ClipboardNotificationState();
            var detector = new ClipMergeDetector();
            var first = Observation(ClipMergeKind.Text, "test 1", "notepad2", "", "base");
            first.ChangeIdentifier = 1;
            detector.Observe(first, 1000, true, 500, false);
            for (var index = 0; index < 2; index++)
            {
                observe.Invoke(state, new object[] { (uint)(index + 2), (long?)(2000 + index * 150) });
                observe.Invoke(state, new object[] { (uint)(index + 2), (long?)(2100 + index * 150) });
                var args = new object[] { null };
                var sequence = (uint)take.Invoke(state, args);
                Assert((long?)args[0] == 2000 + index * 150, "Duplicate notifications moved the original timestamp.");
                var incoming = Observation(ClipMergeKind.Text, "test 2", "notepad2", "", "next");
                incoming.ChangeIdentifier = sequence;
                var result = detector.Observe(incoming, (long)args[0], true, 500, false);
                Assert(result.ShouldMerge == (index == 1), "Delayed processing changed the deliberate double-copy decision.");
            }
            var empty = new object[] { null };
            Assert((uint)take.Invoke(state, empty) == 0 && empty[0] == null, "A consumed timestamp was replayed.");
            observe.Invoke(state, new object[] { (uint)9, (long?)3000 });
            observe.Invoke(state, new object[] { (uint)10, (long?)3100 });
            var newest = new object[] { null };
            Assert((uint)take.Invoke(state, newest) == 10 && (long?)newest[0] == 3100, "New clipboard content inherited an older event time.");
            Assert(ClipboardNotificationState.MessageObservedMilliseconds(unchecked((int)0xfffffff0), 0x20, 1000) == 952,
                "The notification timestamp failed across native tick wraparound.");
            Assert(ClipboardNotificationState.MessageObservedMilliseconds(int.MaxValue - 10, int.MinValue + 9, 1000) == 980,
                "The notification timestamp failed across the signed native tick boundary.");
        }

        private static void NativeQueuedCopiesRetainMergeTiming()
        {
            using (var window = new QueuedCopyTimingWindow())
            {
                var sender = new Thread(() =>
                {
                    if (!window.FirstReceived.WaitOne(3000)) return;
                    Thread.Sleep(100);
                    QueuedCopyTimingWindow.PostMessage(window.Handle, QueuedCopyTimingWindow.CopyMessage, new IntPtr(3), IntPtr.Zero);
                }) { IsBackground = true };
                sender.Start();
                try
                {
                    Assert(QueuedCopyTimingWindow.PostMessage(window.Handle, QueuedCopyTimingWindow.CopyMessage, new IntPtr(2), IntPtr.Zero), "Could not post the test copy notification.");
                    Assert(WaitUntil(() => { Application.DoEvents(); return window.Complete; }, 5000), "The queued second copy was not dispatched.");
                    Assert(window.Merged, "A timely second copy missed the merge window because the first save blocked the UI.");
                    Assert(!window.MergedUsingProcessingClock, "The fixture did not reproduce the old processing-time failure.");
                    Assert(window.ProcessingDelay >= 600, "The fixture did not actually delay the second copy.");
                }
                finally
                {
                    window.FirstReceived.Set();
                    Assert(sender.Join(4000), "The notification fixture thread did not exit.");
                }
            }
        }

        private sealed class QueuedCopyTimingWindow : NativeWindow, IDisposable
        {
            public const int CopyMessage = 0x8001;
            public readonly ManualResetEvent FirstReceived = new ManualResetEvent(false);
            private readonly ClipMergeDetector detector = new ClipMergeDetector();
            private readonly ClipMergeDetector processingClockDetector = new ClipMergeDetector();
            public bool Complete;
            public bool Merged;
            public bool MergedUsingProcessingClock;
            public long ProcessingDelay;

            public QueuedCopyTimingWindow()
            {
                CreateHandle(new CreateParams { Parent = new IntPtr(-3) });
                var first = Observation(ClipMergeKind.Text, "test 1", "notepad2", "", "base");
                first.ChangeIdentifier = 1;
                var now = ClipboardFloodGuard.MonotonicMilliseconds();
                detector.Observe(first, now, true, 500, false);
                processingClockDetector.Observe(first, now, true, 500, false);
            }

            [System.Runtime.InteropServices.DllImport("user32.dll")]
            public static extern bool PostMessage(IntPtr window, int message, IntPtr wParam, IntPtr lParam);

            protected override void WndProc(ref Message message)
            {
                if (message.Msg != CopyMessage) { base.WndProc(ref message); return; }
                var now = ClipboardFloodGuard.MonotonicMilliseconds();
                var observed = ClipboardNotificationState.MessageObservedMilliseconds(NativeMethods.GetMessageTime(), Environment.TickCount, now);
                var incoming = Observation(ClipMergeKind.Text, "test 2", "notepad2", "", "next");
                incoming.ChangeIdentifier = (uint)message.WParam.ToInt32();
                var decision = detector.Observe(incoming, observed, true, 500, false);
                var oldDecision = processingClockDetector.Observe(incoming, now, true, 500, false);
                if (incoming.ChangeIdentifier == 2)
                {
                    FirstReceived.Set();
                    Thread.Sleep(800);
                }
                else
                {
                    ProcessingDelay = now - observed;
                    Merged = decision.ShouldMerge;
                    MergedUsingProcessingClock = oldDecision.ShouldMerge;
                    Complete = true;
                }
            }

            public void Dispose() { DestroyHandle(); FirstReceived.Dispose(); }
        }

        private static void ClearHistorySurvivesStaleDevice()
        {
            WithCustomDataFolder((settings, folder) =>
            {
                var path = Path.Combine(folder, "clipvault-history.clipdb");
                var password = StartupUnlockFixture.Password;
                var now = TimeUtil.NowUnixMs();
                var removedEarlier = new DeletedClipEntry { Id = "previously-deleted", DeletedUnixMs = now };
                var stale = new ClipDatabase
                {
                    Entries = Enumerable.Range(0, 2736).Select(i => new ClipEntry
                    {
                        Id = "clip-" + i,
                        Text = "Fixture " + i,
                        CreatedUnixMs = now - 1000,
                        LastUsedUnixMs = now - 1000,
                        Pinned = i == 0,
                        Name = i == 1 ? "Named fixture" : string.Empty
                    }).ToList(),
                    DeletedEntries = new List<DeletedClipEntry> { removedEarlier }
                };
                ClipDatabaseFile.SaveAtomic(path, stale, password);
                var backup = Path.Combine(folder, "clipvault-history.before-clear-history-fixture.clipdb");
                File.Copy(path, backup);
                using (var store = new ClipStore(path, password, "Desktop fixture"))
                {
                    Assert(store.ClearHistory(), "Clear could not save the encrypted fixture.");
                    Assert(store.ClearHistory(), "Clearing an already empty history failed.");
                }

                var cleared = ClipDatabaseFile.Load(path, password);
                Assert(cleared.Entries.Count == 0, "Clear did not remove all entries, including pinned and named clips.");
                Assert(cleared.DeletedEntries.Count == 2737 && cleared.DeletedEntries.Any(d => d.Id == removedEarlier.Id),
                    "Clear did not persist deletion records for the old clips and retain earlier deletions.");
                SyncConflictResolver.MergeInto(stale, cleared);
                Assert(stale.Entries.Count == 0, "A stale peer retained entries after merging the clear.");
                var offlineSnapshot = ClipDatabaseFile.Load(backup, password);
                var newCopy = new ClipEntry { Id = "new-copy", Text = "Fixture 0", CreatedUnixMs = TimeUtil.NowUnixMs() + 1000 };
                offlineSnapshot.Entries.Add(newCopy);
                SyncConflictResolver.MergeInto(cleared, offlineSnapshot);
                Assert(cleared.Entries.Count == 1 && cleared.Entries[0].Id == newCopy.Id,
                    "The stale snapshot restored cleared entries or the clear blocked a genuinely new copy.");

                var conflict = Path.Combine(folder, "clipvault-history (Phone conflicted copy).clipdb");
                File.Copy(backup, conflict);
                using (var reopened = new ClipStore(path, password, "Desktop fixture"))
                    Assert(reopened.GetEntries().Count == 0, "A stale provider conflict file restored cleared entries.");
                Assert(!File.Exists(conflict) && File.Exists(backup), "Conflict recovery did not preserve the separate backup.");
            });
        }

        private static void LocalCacheStartupRequestsPassword()
        {
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.CachePath);
                fixture.Resolve(message => { fixture.Prompts++; return StartupUnlockFixture.Password; });
                Assert(fixture.Prompts == 1, "Encrypted server cache did not request its password.");
                Assert(fixture.SessionPassword == StartupUnlockFixture.Password, "Server cache remained locked.");
                Assert(!fixture.Settings.RememberDatabasePassword && string.IsNullOrEmpty(fixture.Settings.ProtectedDatabasePassword),
                    "Session-only unlock unexpectedly saved the password.");
                Assert(fixture.Settings.DatabaseEncryptionEnabled, "Encrypted cache was treated as unencrypted.");
                using (var store = new ClipStore(fixture.CachePath, fixture.SessionPassword, "fixture"))
                    Assert(store.GetEntries().Single().Text == "retained fixture", "Cache contents changed during unlock.");
            }
        }

        private static void StartupUnlockPreservesRememberChoice()
        {
            foreach (var saved in new[] { "", "invalid-protected-password", DatabasePasswordProtector.Protect(StartupUnlockFixture.Password) })
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.CachePath);
                fixture.Settings.RememberDatabasePassword = true;
                fixture.Settings.DatabaseEncryptionEnabled = true;
                fixture.Settings.ProtectedDatabasePassword = saved;
                fixture.Store.Save(fixture.Settings);
                fixture.Resolve(message => { fixture.Prompts++; return StartupUnlockFixture.Password; });
                Assert(fixture.Settings.RememberDatabasePassword, "Startup cleared the remembered-password preference.");
                Assert(fixture.Store.DatabasePassword(fixture.Settings) == StartupUnlockFixture.Password, "Remembered password did not round trip.");
                Assert(fixture.Prompts == (saved == "" || saved == "invalid-protected-password" ? 1 : 0), "Unexpected password prompt count.");
                var reloaded = fixture.Store.Load();
                Assert(reloaded.RememberDatabasePassword && fixture.Store.DatabasePassword(reloaded) == StartupUnlockFixture.Password,
                    "Remembered password was not retained after reloading settings.");
            }
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.CachePath);
                fixture.SessionPassword = StartupUnlockFixture.Password;
                fixture.Resolve(message => { throw new InvalidOperationException("Existing session password should not prompt."); });
                Assert(!fixture.Settings.RememberDatabasePassword, "Existing session password changed the remember choice.");
            }
        }

        private static void StartupUnlockCancellationPreservesData()
        {
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.CachePath);
                fixture.Settings.RememberDatabasePassword = true;
                fixture.Settings.DatabaseEncryptionEnabled = true;
                fixture.Settings.ProtectedDatabasePassword = "invalid-protected-password";
                fixture.Store.Save(fixture.Settings);
                var settingsBefore = File.ReadAllBytes(fixture.Store.SettingsPath);
                var cacheBefore = File.ReadAllBytes(fixture.CachePath);
                Expect<OperationCanceledException>(() => fixture.Resolve(message => null));
                Assert(settingsBefore.SequenceEqual(File.ReadAllBytes(fixture.Store.SettingsPath)), "Cancellation rewrote settings.");
                Assert(cacheBefore.SequenceEqual(File.ReadAllBytes(fixture.CachePath)), "Cancellation rewrote encrypted history.");
                Assert(fixture.Settings.RememberDatabasePassword && fixture.Settings.ProtectedDatabasePassword == "invalid-protected-password",
                    "Cancellation changed password preferences in memory.");
            }
        }

        private static void StartupUnlockRetriesIncorrectPassword()
        {
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.CachePath);
                fixture.Settings.RememberDatabasePassword = true;
                fixture.Settings.DatabaseEncryptionEnabled = true;
                fixture.Store.Save(fixture.Settings);
                var before = File.ReadAllBytes(fixture.Store.SettingsPath);
                var cacheBefore = File.ReadAllBytes(fixture.CachePath);
                fixture.Resolve(message =>
                {
                    Assert(before.SequenceEqual(File.ReadAllBytes(fixture.Store.SettingsPath)), "Invalid password was saved before validation.");
                    using (var dialog = new PasswordPromptForm("History password", message))
                    {
                        var label = dialog.Controls.OfType<Label>().Single();
                        var size = TextRenderer.MeasureText(message, label.Font, new Size(label.Width, int.MaxValue), TextFormatFlags.WordBreak);
                        Assert(size.Height <= label.Height, "Unlock prompt message is clipped.");
                        Assert(dialog.AcceptButton != null && dialog.CancelButton != null, "Unlock prompt lost Enter/Escape actions.");
                    }
                    return ++fixture.Prompts == 1 ? "wrong fixture password" : StartupUnlockFixture.Password;
                });
                Assert(fixture.Prompts == 2, "Incorrect password was not retried.");
                Assert(fixture.Store.DatabasePassword(fixture.Settings) == StartupUnlockFixture.Password, "Wrong password was remembered.");
                Assert(cacheBefore.SequenceEqual(File.ReadAllBytes(fixture.CachePath)), "Unlock modified the encrypted cache.");
            }
        }

        private static void StartupUnlockCoversSeedAndAuxiliaryHistory()
        {
            foreach (var location in new[] { "seed", "files", "secrets" })
            using (var fixture = new StartupUnlockFixture())
            {
                var path = location == "seed" ? fixture.Settings.DatabasePath
                    : location == "files" ? fixture.Store.DefaultFileHistoryDatabasePath() : fixture.Store.DefaultSecretsDatabasePath();
                fixture.Encrypt(path);
                fixture.Resolve(message => { fixture.Prompts++; return StartupUnlockFixture.Password; });
                Assert(fixture.Prompts == 1 && fixture.SessionPassword == StartupUnlockFixture.Password,
                    "Encrypted " + location + " history did not request an unlock password.");
                Assert(ClipDatabaseFile.IsEncryptedFile(path), "Startup removed encryption from " + location + " history.");
            }
        }

        private static void StartupUnlockIgnoresUnusedSeed()
        {
            using (var fixture = new StartupUnlockFixture())
            {
                fixture.Encrypt(fixture.Settings.DatabasePath);
                ClipDatabaseFile.SaveAtomic(fixture.CachePath, new ClipDatabase());
                fixture.Resolve(message => { throw new InvalidOperationException("An unused encrypted seed must not lock a plaintext active cache."); });
                Assert(string.IsNullOrEmpty(fixture.SessionPassword), "Unused seed changed the active cache password.");
            }
        }

        private static void QuotedDataPathSurvivesRestart()
        {
            WithCustomDataFolder((store, folder) =>
            {
                var parser = typeof(PreferencesForm).GetMethod("DatabasePathFromFolderOrFile", BindingFlags.NonPublic | BindingFlags.Static);
                Func<string, string> parse = value => (string)parser.Invoke(null, new object[] { value });
                var database = Path.Combine(folder, "clipvault-history.clipdb");
                Assert(parse(" \"" + folder + "\\\" ") == database, "Quoted folder with a trailing separator did not resolve.");
                var explicitFile = Path.Combine(folder, "named history.clipdb");
                Assert(parse("\"" + explicitFile + "\"") == explicitFile, "Quoted explicit file did not resolve.");
                var driveRoot = Path.GetPathRoot(folder);
                Assert(parse("\"" + driveRoot + "\"") == Path.Combine(driveRoot, "clipvault-history.clipdb"), "Quoted drive root became drive-relative.");
                Assert(parse("\"" + folder) == string.Empty, "An unmatched quote was accepted as a path.");
                var settings = new AppSettings
                {
                    DatabasePath = parse("\"" + folder + "\""),
                    UseDefaultDatabasePath = false,
                    RememberDatabasePassword = true,
                    ProtectedDatabasePassword = DatabasePasswordProtector.Protect(StartupUnlockFixture.Password)
                };
                store.Save(settings);
                var restart = new SettingsStore(store.AppDirectory);
                var loaded = restart.Load();
                Assert(loaded.DatabasePath == database && restart.SettingsDirectory == folder, "Restart lost the selected folder.");
                Assert(loaded.RememberDatabasePassword && restart.DatabasePassword(loaded) == StartupUnlockFixture.Password,
                    "Restart lost the protected password.");
            });
        }

        private static void CustomFolderIsNotPortableDefault()
        {
            WithCustomDataFolder((store, folder) =>
            {
                var database = Path.Combine(folder, "clipvault-history.clipdb");
                store.Save(new AppSettings { DatabasePath = database, UseDefaultDatabasePath = false });
                Assert(!store.IsCurrentDefaultDatabasePath(database), "Startup recovery would mark the selected custom folder as portable.");
                Assert(store.IsCurrentDefaultDatabasePath(Path.Combine(store.AppSettingsDirectory, "clipvault-history.clipdb")),
                    "Startup recovery did not recognize the actual portable default.");
            });
        }

        private static void MissingCustomSettingsDoNotResetPreferences()
        {
            WithCustomDataFolder((store, folder) =>
            {
                var database = Path.Combine(folder, "clipvault-history.clipdb");
                ClipDatabaseFile.SaveAtomic(database, new ClipDatabase(), StartupUnlockFixture.Password);
                store.Save(new AppSettings
                {
                    DatabasePath = database,
                    UseDefaultDatabasePath = false,
                    RememberDatabasePassword = true,
                    ProtectedDatabasePassword = DatabasePasswordProtector.Protect(StartupUnlockFixture.Password)
                });
                var settingsPath = store.SettingsPath;
                var pointerPath = Path.Combine(store.AppSettingsDirectory, "settings-location.json");
                var pointerBefore = File.ReadAllBytes(pointerPath);
                var historyBefore = File.ReadAllBytes(database);
                var hidden = settingsPath + ".unavailable";
                File.Move(settingsPath, hidden);
                var blocked = false;
                try { new SettingsStore(store.AppDirectory).Load(); }
                catch (IOException) { blocked = true; }
                Assert(blocked && !File.Exists(settingsPath), "Startup recreated the unavailable machine settings as defaults.");
                Assert(pointerBefore.SequenceEqual(File.ReadAllBytes(pointerPath)), "Startup changed the remembered folder.");
                Assert(historyBefore.SequenceEqual(File.ReadAllBytes(database)), "Startup changed encrypted history.");
                File.WriteAllText(settingsPath, "null");
                blocked = false;
                try { new SettingsStore(store.AppDirectory).Load(); }
                catch (IOException) { blocked = true; }
                Assert(blocked && File.ReadAllText(settingsPath) == "null", "Startup overwrote an incomplete settings file.");
                File.Delete(settingsPath);
                File.Move(hidden, settingsPath);
                var restart = new SettingsStore(store.AppDirectory);
                var loaded = restart.Load();
                Assert(loaded.RememberDatabasePassword && restart.DatabasePassword(loaded) == StartupUnlockFixture.Password,
                    "Restoring the settings file did not restore the protected password.");
            });
        }

        private static void WithCustomDataFolder(Action<SettingsStore, string> action)
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipCustomSettings-" + Guid.NewGuid().ToString("N"));
            var folder = Path.Combine(root, "Shared data", "Settings");
            Directory.CreateDirectory(folder);
            try { action(new SettingsStore(Path.Combine(root, "Portable")), folder); }
            finally { Directory.Delete(root, true); }
        }

        private sealed class StartupUnlockFixture : IDisposable
        {
            internal const string Password = "fixture history password";
            private readonly string root;
            private readonly ClipmanApplicationContext context;
            private const BindingFlags PrivateInstance = BindingFlags.Instance | BindingFlags.NonPublic;
            internal readonly SettingsStore Store;
            internal readonly AppSettings Settings;
            internal readonly string CachePath;
            internal int Prompts;

            internal StartupUnlockFixture()
            {
                root = Path.Combine(Path.GetTempPath(), "PaxclipStartupUnlock-" + Guid.NewGuid().ToString("N"));
                Directory.CreateDirectory(root);
                Store = new SettingsStore(root);
                Settings = new AppSettings { DatabasePath = Store.DefaultDatabasePath(), UseDefaultDatabasePath = true };
                Store.Save(Settings);
                CachePath = Path.Combine(root, "cache.clipdb");
                // Bypass application startup: never register real hotkeys or touch the real cache.
                context = (ClipmanApplicationContext)System.Runtime.Serialization.FormatterServices.GetUninitializedObject(typeof(ClipmanApplicationContext));
                typeof(ClipmanApplicationContext).GetField("settingsStore", PrivateInstance).SetValue(context, Store);
                typeof(ClipmanApplicationContext).GetField("settings", PrivateInstance).SetValue(context, Settings);
                SessionPassword = "";
            }

            internal string SessionPassword
            {
                get { return (string)typeof(ClipmanApplicationContext).GetField("databasePassword", PrivateInstance).GetValue(context); }
                set { typeof(ClipmanApplicationContext).GetField("databasePassword", PrivateInstance).SetValue(context, value); }
            }

            internal void Encrypt(string path)
            {
                var database = new ClipDatabase();
                database.Entries.Add(new ClipEntry { Text = "retained fixture" });
                ClipDatabaseFile.SaveAtomic(path, database, Password);
            }

            internal void Resolve(Func<string, string> prompt)
            {
                try
                {
                    typeof(ClipmanApplicationContext).GetMethod("ResolveDatabasePassword", PrivateInstance, null,
                        new[] { typeof(string), typeof(Func<string, string>) }, null).Invoke(context, new object[] { CachePath, prompt });
                }
                catch (TargetInvocationException ex) { throw ex.InnerException; }
            }

            public void Dispose() { Directory.Delete(root, true); }
        }

        private static void PlainF1IsNeverCaptured()
        {
            var method = typeof(PreferencesForm).GetMethod("HotkeyBoxKeyDown", BindingFlags.NonPublic | BindingFlags.Static);
            using (var field = new TextBox { Text = "Control+Alt+H" })
            {
                var key = new KeyEventArgs(Keys.F1);
                method.Invoke(null, new object[] { field, key });
                Assert(!key.Handled && !key.SuppressKeyPress && field.Text == "Control+Alt+H",
                    "Plain F1 must pass to help, not beep or replace a shortcut.");
                using (var entry = new EntryPropertiesForm(new ClipEntry { Text = "test" }, false, "", QuickPasteModes.CopyOnly, false))
                using (var secret = new SecretEditorForm(new SecretEntry(), true))
                {
                    foreach (var editor in new Form[] { entry, secret })
                    {
                        var handlerName = editor is EntryPropertiesForm ? "QuickCopyHotkeyBoxKeyDown" : "HotkeyBoxKeyDown";
                        var handler = editor.GetType().GetMethod(handlerName, BindingFlags.NonPublic | BindingFlags.Instance);
                        key = new KeyEventArgs(Keys.F1);
                        handler.Invoke(editor, new object[] { field, key });
                        Assert(!key.Handled && !key.SuppressKeyPress && field.Text == "Control+Alt+H",
                            "Plain F1 must not replace an entry or secret shortcut.");
                    }
                }
            }
        }

        private static void ImageViewerFilesPreserveHistory()
        {
            var directory = NewRegressionDirectory();
            try
            {
                var png = Convert.FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=");
                var payload = new RichTextPayload { HtmlFragment = RichImageData.BuildHtml(png, "image/png", "camera.png", ""), PreferredFormat = "Html" };
                var entry = new ClipEntry { Text = "original image label", RichText = payload, CreatedUnixMs = 1700000000000L, SourceMachine = "Test device" };
                var path = RichImageData.CreateViewerFile(entry, directory);
                Assert(File.ReadAllBytes(path).SequenceEqual(png), "Opening an image re-encoded its bytes.");
                Assert(File.GetLastWriteTimeUtc(path) == TimeUtil.FromUnixMs(entry.CreatedUnixMs).ToUniversalTime(), "Opening an image changed its captured date.");
                Assert(entry.Text == "original image label" && ReferenceEquals(entry.RichText, payload), "Opening changed the saved entry.");
                Assert(RichImageData.CreateViewerFile(new ClipEntry { Text = "not an image" }, directory) == null, "Non-image content became a viewer file.");
                Assert(RichImageData.SourceImageFileName("Firefox", "image/png") == "Clipboard image - Firefox.png", "Image names lost their capture source.");
                Assert(RichImageData.SourceImageFileName("../Bad:App\u202e", "image/jpeg") == "Clipboard image - ..BadApp.jpg", "Image source names were not sanitized.");
                Assert(RichImageData.SourceImageFileName("", "image/png") == "Clipboard image.png", "Unknown sources should retain the generic name.");
            }
            finally { Directory.Delete(directory, true); }
        }

        private static void ContextHelpPreservesExplanations()
        {
            using (var form = new Form())
            using (var field = new TextBox { AccessibleName = "History password", AccessibleDescription = "Unlock the encrypted history.", Text = "private-password", UseSystemPasswordChar = true })
            {
                form.Controls.Add(field);
                ContextHelp.Prepare(form, true);
                Assert(field.AccessibleDescription == string.Empty, "Preferences hints should not repeat automatically.");
                Assert(ContextHelp.Description(field) == "Unlock the encrypted history.", "F1 must retain the existing explanation.");
                ContextHelp.SetDescription(field, "Updated unlock help.");
                Assert(field.AccessibleDescription == string.Empty && ContextHelp.Description(field) == "Updated unlock help.",
                    "Dynamic help must update without returning to automatic speech.");
                Assert(!ContextHelp.Description(field).Contains(field.Text), "Help must never read a private field value.");
                using (var dialog = new ContextHelpDialog(ContextHelp.ControlName(field), ContextHelp.Description(field)))
                {
                    var viewer = dialog.Controls.OfType<TextBox>().Single();
                    Assert(viewer.ReadOnly && viewer.Multiline && !viewer.AcceptsTab, "Help must be selectable and allow Tab to leave.");
                    Assert(dialog.CancelButton != null, "Escape must close help.");
                }
            }
        }

        private static void PreferencesHaveContextHelp()
        {
            var forms = new Form[] {
                new PreferencesForm(new AppSettings(), _ => {}, _ => {}),
                new EntryPropertiesForm(new ClipEntry { Text = "test" }, false, "", QuickPasteModes.CopyOnly, false),
                new EntryPropertiesForm(new ClipEntry { Text = "test" }, false, "", QuickPasteModes.CopyOnly, false, true),
                new SecretEditorForm(new SecretEntry(), true),
                new SecretsForm(null, () => {}, _ => {}),
                new GroupPromptForm("", new[] { "Test" }),
                new RunningProcessPickerForm(),
                new PasswordPromptForm("Unlock", "Enter the history password."),
                new TextViewerForm("test"),
                new FileTransferClipCenterForm(null),
                (Form)Activator.CreateInstance(typeof(ExportPasswordForm), BindingFlags.NonPublic | BindingFlags.Instance, null, new object[] { false, new Func<string, bool>(_ => false) }, null)
            };
            try
            {
                var missing = new List<string>();
                Action<Control> inspect = null;
                inspect = parent =>
                {
                    foreach (Control control in parent.Controls)
                    {
                        if (control is TextBoxBase || control is NumericUpDown || control is ComboBox || control is ButtonBase || control is ListBox || control is TabControl)
                        {
                            Assert(string.IsNullOrEmpty(control.AccessibleDescription),
                                "Explanations belong in F1, not automatic speech: " + ContextHelp.ControlName(control));
                            var help = ContextHelp.Description(control);
                            if (help.StartsWith("Enter or review") || help.StartsWith("Type a number") || help.StartsWith("Choose an option") || help.StartsWith("Space changes") || help.StartsWith("Activate this command") || help.StartsWith("Navigate items"))
                                missing.Add(ContextHelp.ControlName(control));
                        }
                        inspect(control);
                    }
                };
                foreach (var form in forms) inspect(form);
                Assert(missing.Count == 0, "Missing help: " + string.Join("; ", missing.Distinct().ToArray()));
            }
            finally { foreach (var form in forms) form.Dispose(); }
        }

        private static void QuickClipRestoresOneExistingDraft()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb")))
                using (var history = CreateTestHistoryForm(store, () => new List<ClipboardEventSummary>()))
                using (var timer = new System.Windows.Forms.Timer { Interval = 50 })
                using (var loop = new ApplicationContext())
                {
                    var phase = 0;
                    var retained = false;
                    var toggled = false;
                    EntryPropertiesForm original = null;
                    Exception failure = null;
                    var ticks = 0;
                    var toggle = typeof(HistoryForm).GetMethod("ToggleQuickClip", BindingFlags.Instance | BindingFlags.NonPublic,
                        null, new[] { typeof(bool) }, null);
                    timer.Tick += (sender, args) =>
                    {
                        try
                        {
                            Assert(++ticks < 40, "Quick Clip draft test timed out.");
                            if (phase == 0)
                            {
                                original = Application.OpenForms.OfType<EntryPropertiesForm>().SingleOrDefault();
                                if (original == null) return;
                                original.Controls.OfType<TextBox>().Single(control => control.Multiline).Text = "Keep this unfinished draft";
                                toggle.Invoke(history, new object[] { true });
                                Assert(!history.Visible, "Quick Clip did not hide its history owner.");
                                phase = 1;
                                return;
                            }
                            Assert(!original.IsDisposed, "Hiding Quick Clip disposed its unfinished draft after the message loop resumed.");
                            if (phase == 1)
                            {
                                Assert(!history.Visible && !original.Visible, "Hiding Quick Clip revealed History after the message loop resumed.");
                                toggle.Invoke(history, new object[] { false });
                                toggled = history.Visible && original.Visible;
                                history.HideWithQuickClip();
                                phase = 2;
                                return;
                            }
                            if (phase == 2)
                            {
                                history.Show();
                                history.ShowQuickClip();
                                phase = 3;
                                return;
                            }
                            Assert(Application.OpenForms.OfType<EntryPropertiesForm>().Count() == 1,
                                "Repeated Quick Clip opened another editor instead of restoring the draft.");
                            retained = original.Visible && original.Controls.OfType<TextBox>().Single(control => control.Multiline).Text == "Keep this unfinished draft";
                        }
                        catch (Exception ex) { failure = ex; }
                        timer.Stop();
                        foreach (var editor in Application.OpenForms.OfType<EntryPropertiesForm>().ToArray())
                        {
                            editor.DialogResult = DialogResult.Cancel;
                            editor.Close();
                        }
                        loop.ExitThread();
                    };
                    history.Show();
                    history.BeginInvoke(new Action(history.ShowQuickClip));
                    timer.Start();
                    Application.Run(loop);
                    if (failure != null) throw failure;
                    Assert(retained, "Restoring Quick Clip lost or left the original draft hidden.");
                    Assert(toggled, "The Quick Clip hotkey must hide and restore the same draft.");
                    Assert(store.GetEntries().Count == 0, "Cancelling the restored draft unexpectedly saved it.");
                }
            }
            finally { Directory.Delete(directory, true); }
        }

        private static void QuickClipSavesAndCancelsDraft()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb")))
                using (var history = CreateTestHistoryForm(store, () => new List<ClipboardEventSummary>()))
                {
                    history.Show();
                    var completed = 0;
                    history.ShowQuickClip(() => completed++);
                    var cancelled = Application.OpenForms.OfType<EntryPropertiesForm>().Single();
                    cancelled.Controls.OfType<TextBox>().Single(control => control.Multiline).Text = "Discard this draft";
                    cancelled.CancelButton.PerformClick();
                    Assert(cancelled.IsDisposed && completed == 1, "Cancel did not end the draft exactly once.");
                    Assert(store.GetEntries().Count == 0, "Cancel saved the unfinished draft.");
                    history.ShowQuickClip(() => completed++);
                    var saved = Application.OpenForms.OfType<EntryPropertiesForm>().Single();
                    saved.Controls.OfType<TextBox>().Single(control => control.Multiline).Text = "Save this draft";
                    saved.AcceptButton.PerformClick();
                    Assert(saved.IsDisposed && completed == 2, "Save did not end the draft exactly once.");
                    Assert(store.GetEntries().Single().Text == "Save this draft", "Save did not persist exactly the submitted draft.");
                    Assert(!history.RestoreQuickClip(), "A completed draft remained available for restoration.");
                }
            }
            finally { Directory.Delete(directory, true); }
        }

        private static void UrlOnlyClipboardItemsAreImportedAsLinks()
        {
            const string url = "https://example.com/article?from=browser";
            var data = new DataObject();
            data.SetData("UniformResourceLocatorW", false,
                new MemoryStream(Encoding.Unicode.GetBytes(url + "\0")));
            Assert(!data.GetDataPresent(DataFormats.UnicodeText, false),
                "A URL-only clipboard item should not masquerade as Unicode text.");
            Assert(ClipboardUrlData.TryRead(data) == url,
                "The URL-only clipboard representation should produce its web address.");
            var snapshot = ClipmanApplicationContext.SnapshotClipboardData(data);
            Assert(snapshot != null && (string)snapshot.GetData(DataFormats.UnicodeText, false) == url,
                "Quick Paste must be able to restore a URL-only clipboard item.");

            var legacy = new DataObject();
            legacy.SetData("UniformResourceLocator", false,
                new MemoryStream(Encoding.ASCII.GetBytes(url + "\0")));
            Assert(ClipboardUrlData.TryRead(legacy) == url,
                "Legacy URL-only clipboard items should also be readable.");

            var file = new DataObject();
            file.SetData("UniformResourceLocatorW", false,
                new MemoryStream(Encoding.Unicode.GetBytes("file:///C:/private.txt\0")));
            Assert(ClipboardUrlData.TryRead(file) == null,
                "Local file URLs must not bypass file-history handling.");
        }

        private static void DatabaseContainerCapsAreAligned()
        {
            Assert(ClipDatabaseFile.MaximumLocalDatabaseFileBytes == 272L * 1024L * 1024L,
                "Local database container limit should be 272 MiB.");
            Assert(ClipDatabaseFile.MaximumLocalDatabaseFileBytes > ClipDatabaseFile.MaximumDecompressedDatabaseBytes,
                "The local container limit must allow bounded encryption and compression overhead.");
            ClipDatabaseFile.ValidateLocalDatabaseFileLength(ClipDatabaseFile.MaximumLocalDatabaseFileBytes);
            Expect<InvalidDataException>(() => ClipDatabaseFile.ValidateLocalDatabaseFileLength(ClipDatabaseFile.MaximumLocalDatabaseFileBytes + 1));
        }

        private static void BoundedExactReadsHandlePartialStreams()
        {
            var expected = Enumerable.Range(0, 41).Select(value => (byte)value).ToArray();
            using (var stream = new PartialReadStream(expected, 3))
            {
                var actual = ClipDatabaseFile.ReadExact(stream, expected.Length);
                Assert(expected.SequenceEqual(actual), "ReadExact did not preserve data returned in partial reads.");
            }
            using (var stream = new PartialReadStream(new byte[] { 1, 2, 3 }, 1))
            {
                Expect<EndOfStreamException>(() => ClipDatabaseFile.ReadExact(stream, 4));
            }
            Expect<ArgumentOutOfRangeException>(() => ClipDatabaseFile.ReadExact(new MemoryStream(), -1));
        }

        private static void EncryptedDatabaseRoundTrip()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var path = Path.Combine(directory, "history.clipdb");
                var database = new ClipDatabase();
                database.Entries.Add(new ClipEntry { Text = "Encrypted round trip", Name = "Test entry" });
                ClipDatabaseFile.SaveAtomic(path, database, "correct horse battery staple");
                var restored = ClipDatabaseFile.Load(path, "correct horse battery staple");
                Assert(restored.Entries.Count == 1 && restored.Entries[0].Text == "Encrypted round trip",
                    "The encrypted database did not round trip through the bounded reader.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void UrlLengthIsBounded()
        {
            const string prefix = "https://example.com/";
            var maximum = prefix + new string('a', LinkPresentation.MaximumUrlCharacters - prefix.Length);
            var overlong = maximum + "a";
            Uri uri;
            Assert(maximum.Length == 8192 && LinkPresentation.TryGetUri(maximum, out uri), "An URL at the documented boundary should remain valid.");
            Assert(!LinkPresentation.TryGetUri(overlong, out uri), "An overlong URL reached URI presentation parsing.");

            var parsedOverlong = new Uri(overlong, UriKind.Absolute);
            Assert(LinkPresentation.Destination(parsedOverlong).Length == 0, "An overlong URL reached destination unescaping.");
            Assert(LinkPresentation.OfflineLabel(parsedOverlong).Length == 0, "An overlong URL reached offline-label parsing.");
        }

        private static void OpenLinkAcceptsOnlyStandaloneWebLinks()
        {
            Uri uri;
            Assert(LinkPresentation.TryGetWebUri(new ClipEntry { Text = "https://example.com/article" }, out uri),
                "A standalone HTTPS entry should be openable.");
            Assert(LinkPresentation.TryGetWebUri(new ClipEntry { Text = "https://example.com/article  link" }, out uri),
                "A standalone URL with a screen-reader role suffix should be openable.");
            Assert(!LinkPresentation.TryGetWebUri(new ClipEntry { Text = "Read https://example.com/article" }, out uri),
                "Ordinary prose containing an URL must not be opened as a link.");
            Assert(!LinkPresentation.TryGetWebUri(new ClipEntry { Text = "clipman://example.com/setup" }, out uri),
                "Paxclip configuration links must not be opened by the browser shortcut.");
        }

        private static void EntryPreviewHandlesSelectionShortcuts()
        {
            const string first = "https://example.com/a(b)";
            const string second = "http://example.org/q?part=2";
            const string post = "Read (" + first + ").\r\nThen " + second + " or clipman://example.net.";
            var start = post.IndexOf(first, StringComparison.Ordinal);
            var secondStart = post.IndexOf(second, StringComparison.Ordinal);
            Assert(LinkPresentation.WebUriAtSelection(post, start + first.Length, 0).AbsoluteUri == first,
                "F4 included wrapping prose punctuation or lost a URL parenthesis.");
            Assert(LinkPresentation.WebUriAtSelection(post, secondStart + 2, 5).AbsoluteUri == second,
                "Selecting part of a link did not resolve its full URL.");
            Assert(LinkPresentation.WebUriAtSelection(post, 0, post.Length) == null &&
                   LinkPresentation.WebUriAtSelection(post, 0, 4) == null &&
                   LinkPresentation.WebUriAtSelection(post, post.IndexOf("clipman:", StringComparison.Ordinal), 0) == null,
                "F4 accepted an ambiguous selection, ordinary text, or a private configuration link.");

            string copied = null;
            Uri opened = null;
            var details = new[] { new KeyValuePair<string, string>("Name", "Private post name"),
                new KeyValuePair<string, string>("Device", "Private device name") };
            using (var form = new TextViewerForm("Entry preview", post + "\r\n" + first, "Clipboard entry text", "", false, details, null,
                selection => { copied = selection; return true; }, uri => opened = uri))
            {
                form.ShowInTaskbar = false;
                form.StartPosition = FormStartPosition.Manual;
                form.Location = new Point(-32000, -32000);
                Exception failure = null;
                form.Shown += (sender, args) => form.BeginInvoke(new Action(() =>
                {
                    try
                    {
                            var field = form.Controls.OfType<TableLayoutPanel>().Single().Controls.OfType<TextBoxBase>().Single();
                            Assert(field.Focused, "F4 did not focus the preview text.");
                            var processKey = typeof(TextViewerForm).GetMethod("ProcessCmdKey", BindingFlags.Instance | BindingFlags.NonPublic);
                            Func<Keys, bool> press = keys => (bool)processKey.Invoke(form, new object[] { new Message(), keys });
                            PressPreviewKey(field, Keys.Enter);
                            Assert(copied == null && form.Visible, "An empty Enter selection copied something or dismissed F4.");
                            field.Select(0, 4);
                            PressPreviewKey(field, Keys.Enter);
                            Assert(copied == "Read" && form.Visible, "Enter did not copy just the selection and keep F4 open.");
                            field.Select(secondStart + 2, 0);
                            Assert(press(Keys.Alt | Keys.Enter) && opened != null && opened.AbsoluteUri == second && form.Visible,
                                "Alt+Enter did not open the link at the cursor and keep F4 open.");
                            var lists = form.Controls.OfType<TableLayoutPanel>().Single().Controls.OfType<ListView>().ToArray();
                            var links = lists.Single(list => list.AccessibleName == "Links");
                            Assert(links.AccessibilityObject.Name == "Links" && links.View == View.Details && links.Items.Count == 2 &&
                                   links.Items[0].Text == first && links.Items[1].Text == second,
                                "The Links list did not expose unique web addresses in reading order.");
                            PressPreviewKey(field, Keys.Tab);
                            Assert(links.Focused && links.SelectedIndices[0] == 0, "Tab did not reach the Links list with the first link selected.");
                            PressPreviewKey(links, Keys.Down);
                            Assert(links.SelectedIndices[0] == 1, "Down did not select the next link.");
                            Assert(press(Keys.Control | Keys.C) && copied == second, "Ctrl+C did not copy the exact selected URL.");
                            opened = null;
                            PressPreviewKey(links, Keys.Enter);
                            Assert(opened != null && opened.AbsoluteUri == second && form.Visible, "Enter did not open the selected link and keep F4 open.");
                            PressPreviewKey(links, Keys.Apps);
                            var menu = links.ContextMenuStrip;
                            Assert(menu.Visible && menu.Items.Count == 2 && menu.Items[0].Text.StartsWith("&Copy Link") && menu.Items[1].Text.StartsWith("&Open Link"),
                                "The Application key did not expose the link commands.");
                            copied = null;
                            menu.Items[0].PerformClick();
                            Assert(copied == second, "The link context menu did not act on the selected row.");
                            menu.Close();
                            links.Focus();
                            PressPreviewKey(links, Keys.Tab);
                            var metadata = lists.Single(list => list.AccessibleName == "Entry details");
                            Assert(metadata.Focused && ContextHelp.ControlName(metadata) == "Name" &&
                                   ContextHelp.Description(metadata).Contains("label assigned"), "The first detail did not expose its own F1 help.");
                            PressPreviewKey(metadata, Keys.Down);
                            Assert(ContextHelp.ControlName(metadata) == "Device" && ContextHelp.Description(metadata).Contains("device that recorded") &&
                                   !ContextHelp.Description(metadata).Contains("Private"), "Details help did not follow the selected property or exposed its value.");
                    }
                    catch (Exception error)
                    {
                        failure = error;
                    }
                    finally
                    {
                        form.Close();
                    }
                }));
                form.ShowDialog();
                if (failure != null) System.Runtime.ExceptionServices.ExceptionDispatchInfo.Capture(failure).Throw();
            }
        }

        private static void PressPreviewKey(Control control, Keys key)
        {
            Assert(QueuedCopyTimingWindow.PostMessage(control.Handle, 0x0100, (IntPtr)key, IntPtr.Zero), "Could not post the key down message.");
            Assert(QueuedCopyTimingWindow.PostMessage(control.Handle, 0x0101, (IntPtr)key, IntPtr.Zero), "Could not post the key up message.");
            Application.DoEvents();
        }

        private static void ClipboardTextFieldsUseNativeWordNavigation()
        {
            const string text = "First word https://example.org/article";
            var richText = new RichTextPayload
            {
                Version = 1,
                RtfBase64 = Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes(@"{\rtf1 First word https://example.org/article}")),
                PreferredFormat = "Rtf"
            };
            using (var preview = new TextViewerForm(text))
            using (var richPreview = new TextViewerForm("Paxclip Entry Text", text, "Clipboard entry text", "", false, null, richText))
            using (var properties = new EntryPropertiesForm(new ClipEntry { Text = text }, false, null, null, false))
            {
                var plainField = preview.Controls.OfType<TableLayoutPanel>().Single().Controls.OfType<TextBox>().Single();
                var richField = richPreview.Controls.OfType<TableLayoutPanel>().Single().Controls.OfType<RichTextBox>().Single();
                var editor = properties.Controls.OfType<TextBox>().Single(control => control.AccessibleName == "Clipboard text");
                var onKeyDown = typeof(Control).GetMethod("OnKeyDown", BindingFlags.Instance | BindingFlags.NonPublic);
                foreach (var field in new TextBoxBase[] { plainField, richField, editor })
                {
                    foreach (var chord in new[] { Keys.Control | Keys.Left, Keys.Control | Keys.Right,
                        Keys.Control | Keys.Shift | Keys.Left, Keys.Control | Keys.Shift | Keys.Right })
                    {
                        var key = new KeyEventArgs(chord);
                        onKeyDown.Invoke(field, new object[] { key });
                        Assert(!key.Handled && !key.SuppressKeyPress,
                            field.AccessibleName + " intercepted native Windows word navigation for " + chord + ".");
                    }
                }
            }
        }

        private static void LinkLabelsRemoveUnsafeUnicode()
        {
            var unsafeText = "Alpha\u200BBeta\uD800\uFFFD\u0000Gamma\u2028Delta\u2029Epsilon \uD83D\uDE00";
            const string expected = "AlphaBeta Gamma Delta Epsilon \uD83D\uDE00";
            var offline = LinkPresentation.SanitizeLabel(unsafeText, 200);
            Assert(offline == expected, "Offline label sanitization produced an unexpected value: " + offline);
            Assert(!ContainsForbiddenLabelCharacter(offline), "Offline label retained a prohibited Unicode category.");
        }

        private static void DownloadLinksProvidePersistentFallbackName()
        {
            var uri = new Uri("https://example.org/files/Inside%20No.%209.7z");
            Assert(LinkPresentation.OfflineLabel(uri) == "Inside No. 9.7z",
                "The filename-derived fallback name was not preserved exactly.");
        }

        private static void ImagePreviewIsKeyboardFocusable()
        {
            using (var image = new Bitmap(12, 34))
            using (var form = new Form())
            using (var preview = new FocusableImagePreview(image, "Image preview, receipt.png, 12 by 34 pixels", "image/png."))
            {
                form.ShowInTaskbar = false;
                form.StartPosition = FormStartPosition.Manual;
                form.Location = new Point(-32000, -32000);
                form.Controls.Add(preview);
                preview.Dock = DockStyle.Fill;
                form.Show();
                Application.DoEvents();
                preview.Select();
                Application.DoEvents();
                Assert(preview.TabStop && preview.CanSelect && preview.Focused, "The image preview cannot receive keyboard focus.");
                Assert(preview.AccessibilityObject.Role == AccessibleRole.Graphic, "The image preview does not expose a graphic role.");
                Assert(preview.AccessibilityObject.Name == "Image preview, receipt.png, 12 by 34 pixels",
                    "The image preview accessible name does not expose its name and dimensions.");
                form.Close();
            }
        }

        private static void EmbeddedImageClipboardIncludesExplorerFileDrop()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var capturedUtc = new DateTime(2026, 8, 2, 13, 5, 6, DateTimeKind.Utc);
            byte[] png;
            using (var image = new Bitmap(2, 3))
            using (var stream = new MemoryStream())
            {
                image.Save(stream, System.Drawing.Imaging.ImageFormat.Png);
                png = stream.ToArray();
            }
            var payload = new RichTextPayload
            {
                Version = 1,
                HtmlFragment = RichImageData.BuildHtml(png, "image/png", "Clipboard image.png", "Image: Clipboard image.png"),
                PreferredFormat = "Html"
            };
            var entry = new ClipEntry
            {
                Text = RichImageData.FallbackText("Clipboard image.png", png),
                SourceMachine = "Studio/PC:*?",
                CreatedUnixMs = TimeUtil.ToUnixMs(capturedUtc),
                RichText = payload
            };
            var data = new DataObject();
            try
            {
                RichTextData.AddToDataObject(data, payload, entry, directory, new DateTime(2026, 8, 2, 14, 5, 6, DateTimeKind.Utc));

                Assert(data.GetDataPresent(DataFormats.Bitmap, false), "The ordinary image clipboard representation was lost.");
                Assert(data.GetDataPresent(DataFormats.Html, false), "The rich HTML clipboard representation was lost.");
                Assert(data.GetDataPresent(DataFormats.FileDrop, false), "The Explorer file-drop representation is missing.");
                var files = data.GetFileDropList();
                Assert(files.Count == 1, "CF_HDROP did not expose exactly one managed image path.");
                var path = files[0];
                Assert(File.ReadAllBytes(path).SequenceEqual(png), "The Explorer file representation did not preserve the stored PNG bytes.");
                Assert(Path.GetFileName(path) == "Paxclip image 2026-08-02 14-05-06 - StudioPC.png",
                    "The Explorer filename was not stable and sanitized: " + Path.GetFileName(path));
                Assert(Math.Abs((File.GetLastWriteTimeUtc(path) - capturedUtc).TotalSeconds) < 2,
                    "The Explorer file representation did not preserve the clip's original date.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void EmbeddedImageFileDropCacheCleanupIsBounded()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(root);
            var now = new DateTime(2026, 8, 2, 14, 5, 6, DateTimeKind.Utc);
            try
            {
                var stale = Path.Combine(root, "stale");
                Directory.CreateDirectory(stale);
                File.WriteAllBytes(Path.Combine(stale, "old.png"), new byte[] { 1 });
                Directory.SetLastWriteTimeUtc(stale, now - RichImageFileDropData.MaximumAge - TimeSpan.FromMinutes(1));

                var contents = new byte[RichImageData.MaximumStoredImageBytes];
                for (var index = 0; index < RichImageFileDropData.MaximumRetainedDirectories + 1; index++)
                {
                    RichImageFileDropData.CreateManagedFile(contents, "image-" + index + ".png", root, now);
                }

                var retained = Directory.GetDirectories(root);
                Assert(!Directory.Exists(stale), "Expired clipboard image files were not removed.");
                Assert(retained.Length <= RichImageFileDropData.MaximumRetainedDirectories,
                    "The clipboard image cache retained too many directories: " + retained.Length);
                var retainedBytes = retained.SelectMany(Directory.GetFiles).Sum(path => new FileInfo(path).Length);
                Assert(retainedBytes <= RichImageFileDropData.MaximumRetainedBytes,
                    "The clipboard image cache exceeded its byte limit: " + retainedBytes);
                Expect<ArgumentException>(() => RichImageFileDropData.CreateManagedFile(
                    new byte[RichImageData.MaximumStoredImageBytes + 1], "oversized.png", root, now));
            }
            finally
            {
                Directory.Delete(root, true);
            }
        }

        private static void CopiedImageFilesUseBoundedRichTextPath()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            var pngPath = Path.Combine(directory, "Holiday photo.png");
            var mismatchedPath = Path.Combine(directory, "not-really-jpeg.jpg");
            try
            {
                byte[] png;
                using (var image = new Bitmap(4, 5))
                using (var stream = new MemoryStream())
                {
                    image.Save(stream, System.Drawing.Imaging.ImageFormat.Png);
                    png = stream.ToArray();
                }
                File.WriteAllBytes(pngPath, png);
                File.WriteAllBytes(mismatchedPath, png);

                var capture = RichImageData.CaptureFromFile(pngPath);
                Assert(capture != null, "A valid copied PNG file was not accepted.");
                RichImageInfo decoded;
                Assert(RichImageData.TryDescribe(capture.RichText, out decoded), "The copied PNG did not produce a valid embedded image.");
                using (decoded)
                {
                    Assert(decoded.FileName == "Holiday photo.png", "The copied image filename was not preserved.");
                    Assert(decoded.Data.SequenceEqual(png), "An already-compliant copied PNG was needlessly rewritten.");
                }
                Assert(RichImageData.CaptureFromFile(mismatchedPath) == null, "A mismatched image extension and payload was accepted.");
                Assert(!new AppSettings().AutoAddImageFilesToRichText, "Automatic copied-image duplication must default to off.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void StorageRetriesContainNetworkFailures()
        {
            var fileReloaded = false;
            var result = StorageRetryOperation.Execute(
                delegate { throw new WebException("The operation has timed out", WebExceptionStatus.Timeout); },
                delegate { fileReloaded = true; });

            Assert(!result.Succeeded, "A timed-out server reload was reported as successful.");
            Assert(fileReloaded, "A text/server timeout prevented the independent file-history retry.");
            Assert(result.Error != null && result.Error.Message.IndexOf("timed out", StringComparison.OrdinalIgnoreCase) >= 0,
                "The retry result did not retain a useful timeout explanation.");
        }

        private static void StorageRecoveryPublishesAvailabilityTransitions()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipStorageState-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb"), string.Empty, "Test device"))
                {
                    var transitions = new List<StorageStateChangedEventArgs>();
                    store.StorageStateChanged += delegate(object sender, StorageStateChangedEventArgs args)
                    {
                        transitions.Add(args);
                    };

                    store.RecordStorageRetryFailure(new IOException("Temporary storage failure"));
                    Assert(transitions.Count == 1 && transitions[0].Unavailable,
                        "Entering unavailable storage did not publish a state transition.");
                    Assert(transitions[0].Error.IndexOf("Temporary storage failure", StringComparison.OrdinalIgnoreCase) >= 0,
                        "The unavailable transition did not retain its diagnostic reason.");

                    store.Reload();
                    Assert(transitions.Count == 2 && !transitions[1].Unavailable,
                        "Successful storage recovery did not publish an available transition.");
                    Assert(string.IsNullOrWhiteSpace(store.LastStorageError),
                        "Successful storage recovery retained the old storage error.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void ExistingInstancesHaveRecoverySignal()
        {
            Assert(!string.IsNullOrWhiteSpace(Program.RecoverEventName),
                "Existing-instance recovery does not have a named signal.");
            Assert(!string.Equals(Program.RecoverEventName, Program.ShowEventName, StringComparison.Ordinal),
                "Recovery was collapsed into the ordinary show-history signal.");
        }

        private static void PasteInputKeepsControlActiveThroughV()
        {
            var inputs = KeyboardInput.BuildControlVPasteInputs();
            var expectedInputSize = IntPtr.Size == 8 ? 40 : 28;
            Assert(System.Runtime.InteropServices.Marshal.SizeOf(typeof(NativeMethods.Input)) == expectedInputSize,
                "The Windows INPUT structure does not include the full native union layout.");
            Assert(inputs.Length == 4, "The paste chord was not emitted as one four-event input batch.");
            Assert(inputs[0].Keyboard.VirtualKey == NativeMethods.VK_CONTROL && inputs[0].Keyboard.Flags == 0,
                "Control was not pressed first.");
            Assert(inputs[1].Keyboard.VirtualKey == NativeMethods.VK_V && inputs[1].Keyboard.Flags == 0,
                "V was not pressed while Control remained down.");
            Assert(inputs[2].Keyboard.VirtualKey == NativeMethods.VK_V && inputs[2].Keyboard.Flags == NativeMethods.KEYEVENTF_KEYUP,
                "V was not released before Control.");
            Assert(inputs[3].Keyboard.VirtualKey == NativeMethods.VK_CONTROL && inputs[3].Keyboard.Flags == NativeMethods.KEYEVENTF_KEYUP,
                "Control was not released last.");
        }

        private static void CommandLineHistoryOperationsUseActiveStorageDatabase()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var settingsStore = new SettingsStore(directory);
                var configuredPath = Path.Combine(directory, "configured-history.clipdb");
                var settings = new AppSettings { DatabasePath = configuredPath };
                Assert(settingsStore.EffectiveTextHistoryDatabasePath(settings) == configuredPath,
                    "File storage did not retain the configured history database path.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void SendToAcceptsKnownExtensionlessTextFiles()
        {
            Assert(Program.IsSupportedTextFile("README"), "An extensionless README should be accepted by Send To.");
            Assert(Program.IsSupportedTextFile("license"), "An extensionless LICENSE should be accepted by Send To.");
            Assert(Program.IsSupportedTextFile("notes.txt"), "A .txt file should be accepted by Send To.");
            Assert(!Program.IsSupportedTextFile("unknown-extensionless-file"),
                "An arbitrary extensionless file should not be assumed to contain text.");

            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var databasePath = Path.Combine(directory, "history.clipdb");
                var files = new Dictionary<string, string>
                {
                    { "README", "Extensionless readme content" },
                    { "notes.txt", "Plain text content" },
                    { "notes.md", "Markdown content" }
                };
                var import = typeof(Program).GetMethod("ImportFile", BindingFlags.Static | BindingFlags.NonPublic);
                Assert(import != null, "The Send To import entry point could not be found.");
                var settings = new AppSettings { DuplicateMode = "MoveToTop", MaxHistoryEntries = 100, MaxHistoryDays = 0 };
                using (var store = new ClipStore(databasePath, string.Empty))
                {
                    foreach (var pair in files)
                    {
                        var path = Path.Combine(directory, pair.Key);
                        File.WriteAllText(path, pair.Value);
                        var imported = (ClipEntry)import.Invoke(null, new object[] { store, path, settings });
                        Assert(imported != null, "Send To rejected " + pair.Key + ".");
                    }

                    var importedText = new HashSet<string>(store.GetEntries().Select(entry => entry.Text), StringComparer.Ordinal);
                    foreach (var expected in files.Values)
                    {
                        Assert(importedText.Contains(expected), "Send To did not persist expected text: " + expected);
                    }
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void RunningHistoryReloadsExplicitExternalChanges()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var databasePath = Path.Combine(directory, "history.clipdb");
                using (var runningStore = new ClipStore(databasePath, string.Empty))
                {
                    using (var commandStore = new ClipStore(databasePath, string.Empty))
                    {
                        commandStore.AddText("Explicit external import", "MoveToTop", 100, 0);
                    }

                    runningStore.ReloadExternalChange();
                    Assert(runningStore.GetEntries().Any(entry => entry.Text == "Explicit external import"),
                        "The running store did not ingest a command-line history change.");
                    Assert(!runningStore.LastChangeWasExternal,
                        "A same-device command-line addition was incorrectly reported as a remote change.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void CommandLineEntriesRetainConfiguredDeviceIdentity()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var databasePath = Path.Combine(directory, "history.clipdb");
                using (var store = new ClipStore(databasePath, string.Empty, "Configured device"))
                {
                    var local = store.AddText("Command-line device identity", "MoveToTop", 100, 0);
                    Assert(local != null &&
                        local.Text == "Command-line device identity" &&
                        local.SourceMachine == "Configured device",
                        "A command-line entry was not attributed to the configured device.");
                    Assert(store.GetNewestRemoteEntry("Configured device") == null,
                        "A command-line entry from this device was incorrectly classified as remote.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void CommandLineClipboardHandoffIsBounded()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var path = Path.Combine(directory, "pending-command-entry.json");
                InstanceStateStore.PublishPendingCommandEntry(path, "exact-entry-id");
                Assert(InstanceStateStore.TakePendingCommandEntry(path, 60000) == "exact-entry-id",
                    "The command handoff did not return the exact imported entry ID.");
                Assert(!File.Exists(path), "The command handoff was not consumed after being read.");
                Assert(InstanceStateStore.TakePendingCommandEntry(path, 60000) == string.Empty,
                    "A consumed command handoff was returned more than once.");

                JsonUtil.SaveAtomic(path, new PendingCommandEntry
                {
                    EntryId = "stale-entry-id",
                    CreatedAtUtcMs = TimeUtil.NowUnixMs() - 60001
                });
                Assert(InstanceStateStore.TakePendingCommandEntry(path, 60000) == string.Empty,
                    "An expired command handoff was accepted.");
                Assert(!File.Exists(path), "An expired command handoff was not cleaned up.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }


        private static ClipDatabase SingleEntryDatabase(string id, string text, string group)
        {
            var now = TimeUtil.NowUnixMs();
            var database = new ClipDatabase();
            database.Entries.Add(new ClipEntry
            {
                Id = id,
                Text = text,
                Group = group,
                CreatedUnixMs = now,
                LastUsedUnixMs = now,
                ModifiedUnixMs = now
            });
            return database;
        }

        private static void UrlLabelsAcceptWindowsPathCharacters()
        {
            var encodedCharacters = new[] { "%22", "%3C", "%3E", "%7C" };
            foreach (var encodedCharacter in encodedCharacters)
            {
                var uri = new Uri("https://example.org/report" + encodedCharacter + "draft.html", UriKind.Absolute);
                var label = LinkPresentation.OfflineLabel(uri);
                Assert(label.Length > 0, "An encoded URL path character prevented an offline label from being generated.");
                Assert(label.IndexOf(".html", StringComparison.OrdinalIgnoreCase) < 0,
                    "A known document extension remained in an offline URL label.");
            }
        }

        private static void RuntimeLogsRotateWithBoundedGenerations()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipLogRotation-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var path = Path.Combine(directory, "Runtime.log");
                File.WriteAllText(path, "current");
                File.WriteAllText(Path.Combine(directory, "Runtime.1.log"), "first");
                File.WriteAllText(Path.Combine(directory, "Runtime.2.log"), "second");
                File.WriteAllText(Path.Combine(directory, "Runtime.3.log"), "oldest");

                Program.RotateLogFiles(path, 1, 3);

                Assert(!File.Exists(path), "The full active log was not rotated.");
                Assert(File.ReadAllText(Path.Combine(directory, "Runtime.1.log")) == "current",
                    "The active log did not become the newest retained generation.");
                Assert(File.ReadAllText(Path.Combine(directory, "Runtime.2.log")) == "first",
                    "The first retained log generation was not advanced.");
                Assert(File.ReadAllText(Path.Combine(directory, "Runtime.3.log")) == "second",
                    "The oldest retained generation was not bounded correctly.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void EmbeddedImagePropertiesPreserveImageContent()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                byte[] png;
                using (var image = new Bitmap(2, 3))
                using (var stream = new MemoryStream())
                {
                    image.Save(stream, System.Drawing.Imaging.ImageFormat.Png);
                    png = stream.ToArray();
                }
                var originalText = RichImageData.FallbackText("Clipboard image.png", png);
                var payload = new RichTextPayload
                {
                    Version = 1,
                    HtmlFragment = RichImageData.BuildHtml(png, "image/png", "Clipboard image.png", "Image: Clipboard image.png"),
                    PreferredFormat = "Html"
                };
                var databasePath = Path.Combine(directory, "history.clipdb");
                var database = new ClipDatabase();
                database.Entries.Add(new ClipEntry
                {
                    Id = "image-entry",
                    Text = originalText,
                    RichText = payload,
                    RichTextUpdatedUnixMs = 123
                });
                ClipDatabaseFile.SaveAtomic(databasePath, database, string.Empty);

                using (var form = new EntryPropertiesForm(database.Entries[0], false, string.Empty, string.Empty, false))
                {
                    var content = form.Controls.OfType<TextBox>().First(control => control.AccessibleName == "Image content");
                    Assert(content.ReadOnly, "The image identity field remained editable.");
                    Assert(string.IsNullOrEmpty(content.AccessibleDescription) &&
                        ContextHelp.Description(content).IndexOf("cannot be edited", StringComparison.OrdinalIgnoreCase) >= 0,
                        "The image editor must retain its read-only explanation under F1 without repeating it on focus.");
                }

                using (var store = new ClipStore(databasePath, string.Empty))
                {
                    store.SetNameAndText("image-entry", "Renamed image", originalText + " altered");
                    store.SetTemplate("image-entry", true);
                    var updated = store.GetEntries().Single(entry => entry.Id == "image-entry");
                    Assert(updated.Name == "Renamed image", "Renaming an image entry was blocked.");
                    Assert(updated.Text == originalText, "Editing image properties changed its stable identity text.");
                    Assert(updated.RichText != null && updated.RichText.HtmlFragment == payload.HtmlFragment,
                        "Editing image properties discarded its embedded image payload.");
                    Assert(!updated.IsTemplate, "An image entry was converted into a template.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void UpdaterSelectsWindowsPackageFromMixedReleaseAssets()
        {
            var serviceType = typeof(UpdateService);
            var releaseType = serviceType.GetNestedType("GitHubReleaseInfo", BindingFlags.NonPublic);
            var assetType = serviceType.GetNestedType("GitHubReleaseAsset", BindingFlags.NonPublic);
            var selector = serviceType.GetMethod("FindPortableZipAsset", BindingFlags.Static | BindingFlags.NonPublic);
            Assert(releaseType != null && assetType != null && selector != null,
                "The updater release model or package selector could not be located.");

            var release = Activator.CreateInstance(releaseType);
            releaseType.GetProperty("TagName").SetValue(release, "v3.1.15", null);
            var assets = (System.Collections.IList)Activator.CreateInstance(typeof(List<>).MakeGenericType(assetType));
            foreach (var name in new[]
            {
                "Paxclip-3.1.15-Source.zip",
                "Paxclip-3.1.15.zip", "Paxclip-Windows-x64-3.1.15.zip", "Paxclip-Windows-x64-3.1.15.zip.sig",
                "Paxclip-macOS-3.1.15.zip"
            })
            {
                var asset = Activator.CreateInstance(assetType);
                assetType.GetProperty("Name").SetValue(asset, name, null);
                assetType.GetProperty("BrowserDownloadUrl").SetValue(asset, UpdateService.ProjectUrl + "/releases/download/" + releaseType.GetProperty("TagName").GetValue(release, null) + "/" + name, null);
                assets.Add(asset);
            }
            releaseType.GetProperty("Assets").SetValue(release, assets, null);

            var selected = selector.Invoke(null, new[] { release });
            var selectedName = selected == null ? string.Empty : (string)assetType.GetProperty("Name").GetValue(selected, null);
            Assert(selectedName == "Paxclip-Windows-x64-3.1.15.zip",
                "The updater selected '" + selectedName + "' instead of the Windows program ZIP.");
        }

        private static void UpdaterSkipsReleasesWithoutWindowsPackage()
        {
            var serviceType = typeof(UpdateService);
            var releaseType = serviceType.GetNestedType("GitHubReleaseInfo", BindingFlags.NonPublic);
            var assetType = serviceType.GetNestedType("GitHubReleaseAsset", BindingFlags.NonPublic);
            var selector = serviceType.GetMethod("LatestWindowsRelease", BindingFlags.Static | BindingFlags.NonPublic);
            Assert(releaseType != null && assetType != null && selector != null,
                "The compatible Windows release selector could not be located.");

            var releases = (System.Collections.IList)Activator.CreateInstance(typeof(List<>).MakeGenericType(releaseType));
            foreach (var fixture in new[]
            {
                new { Tag = "v3.1.17", Assets = new[] { "Paxclip-Windows-x64-3.1.17.zip" } },
                new { Tag = "v3.1.16", Assets = new[] { "Paxclip-3.1.16.zip", "Paxclip-Android-3.1.16.apk" } },
                new { Tag = "v3.1.15", Assets = new[] { "Paxclip-Windows-x64-3.1.15.zip", "Paxclip-Windows-x64-3.1.15.zip.sig" } }
            })
            {
                var release = Activator.CreateInstance(releaseType);
                releaseType.GetProperty("TagName").SetValue(release, fixture.Tag, null);
                var assets = (System.Collections.IList)Activator.CreateInstance(typeof(List<>).MakeGenericType(assetType));
                foreach (var name in fixture.Assets)
                {
                    var asset = Activator.CreateInstance(assetType);
                    assetType.GetProperty("Name").SetValue(asset, name, null);
                    assetType.GetProperty("BrowserDownloadUrl").SetValue(asset, UpdateService.ProjectUrl + "/releases/download/" + releaseType.GetProperty("TagName").GetValue(release, null) + "/" + name, null);
                    assets.Add(asset);
                }
                releaseType.GetProperty("Assets").SetValue(release, assets, null);
                releases.Add(release);
            }

            var selected = selector.Invoke(null, new object[] { releases });
            var selectedTag = selected == null ? string.Empty : (string)releaseType.GetProperty("TagName").GetValue(selected, null);
            Assert(selectedTag == "v3.1.15",
                "The updater selected '" + selectedTag + "' instead of the newest release with a Windows package.");
        }

        private static void WindowsUpdateSignaturesBindPackageAndVersion()
        {
            var package = Encoding.ASCII.GetBytes("exact package bytes");
            var version = new Version(3, 1, 15);
            var url = UpdateService.ProjectUrl + "/releases/download/v3.1.15/Paxclip-Windows-x64-3.1.15.zip";
            Assert(WindowsUpdateSignature.DownloadVersion(url) == version, "A current Windows release must resolve to its exact version.");
            foreach (var badUrl in new[]
            {
                url.Replace("https:", "http:"), url.Replace("github.com", "example.invalid"),
                url.Replace("x64", "arm64"), url.Replace("v3.1.15", "v3.1.16"), url + "?download"
            })
            {
                Assert(WindowsUpdateSignature.DownloadVersion(badUrl) == null, "An unexpected update URL was accepted.");
            }
            using (var rsa = new RSACryptoServiceProvider(3072, new CspParameters(24) { Flags = CspProviderFlags.CreateEphemeralKey }))
            using (var hash = SHA256.Create())
            {
                var algorithm = CryptoConfig.MapNameToOID("SHA256");
                var digest = BitConverter.ToString(hash.ComputeHash(package)).Replace("-", "").ToLowerInvariant();
                var message = Encoding.ASCII.GetBytes("Paxclip Windows x64 ZIP\n3.1.15\n" + digest + "\n");
                var signature = rsa.SignData(message, algorithm);
                var publicKey = rsa.ToXmlString(false);
                using (var input = new MemoryStream(package))
                {
                    WindowsUpdateSignature.Verify(input, signature, version, publicKey);
                }
                AssertWindowsUpdateRejected(package, null, version, publicKey);
                AssertWindowsUpdateRejected(package, signature.Take(signature.Length - 1).ToArray(), version, publicKey);
                AssertWindowsUpdateRejected(package, signature.Concat(new byte[] { 0 }).ToArray(), version, publicKey);
                AssertWindowsUpdateRejected(package, new byte[signature.Length], version, publicKey);
                AssertWindowsUpdateRejected(package, signature, new Version(3, 1, 16), publicKey);
                package[0] ^= 1;
                AssertWindowsUpdateRejected(package, signature, version, publicKey);
            }
        }

        private static void AssertWindowsUpdateRejected(byte[] package, byte[] signature, Version version, string publicKey)
        {
            using (var input = new MemoryStream(package))
            {
                try
                {
                    WindowsUpdateSignature.Verify(input, signature, version, publicKey);
                }
                catch (InvalidDataException)
                {
                    return;
                }
                throw new InvalidOperationException("An invalid Windows update signature was accepted.");
            }
        }

        private static void WindowsUpdateRestoresPreviousFiles()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipUpdateTest-" + Guid.NewGuid().ToString("N"));
            var target = Path.Combine(root, "install");
            var stage = Path.Combine(root, "stage");
            try
            {
                Directory.CreateDirectory(Path.Combine(target, "Settings"));
                Directory.CreateDirectory(Path.Combine(stage, "sounds"));
                var original = Path.Combine(target, "clipvault.exe");
                File.Copy(typeof(Program).Assembly.Location, original);
                File.Copy(original, Path.Combine(stage, "clipvault.exe"));
                File.WriteAllText(Path.Combine(target, "Manual.html"), "old manual");
                File.WriteAllText(Path.Combine(target, "Settings", "sentinel"), "existing settings and history");
                File.WriteAllText(Path.Combine(stage, "Manual.html"), "new manual");
                File.WriteAllText(Path.Combine(stage, "LICENSE.txt"), "new license");
                File.WriteAllText(Path.Combine(stage, "sqlite3.dll"), "new library");
                File.WriteAllText(Path.Combine(stage, "sounds", "copy.wav"), "new sound");
                var version = typeof(Program).Assembly.GetName().Version;
                var current = new Version(version.Major, version.Minor, version.Build);
                bool rejected = false;
                using (File.Open(original, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    try { Program.InstallWindowsUpdate(stage, target, current); }
                    catch (IOException) { rejected = true; }
                }
                Assert(rejected, "The open executable should prevent installation.");
                Assert(File.ReadAllText(Path.Combine(target, "Manual.html")) == "old manual", "The existing manual was not restored.");
                Assert(!File.Exists(Path.Combine(target, "LICENSE.txt")) && !Directory.Exists(Path.Combine(target, "sounds")), "Rollback left staged files behind.");
                Assert(!Directory.GetFileSystemEntries(target, ".clipvault-update*").Any(), "Rollback left a temporary file behind.");
                Program.InstallWindowsUpdate(stage, target, current);
                Assert(File.ReadAllText(Path.Combine(target, "Manual.html")) == "new manual", "The verified update did not replace the manual.");
                Assert(File.ReadAllText(Path.Combine(target, "Settings", "sentinel")) == "existing settings and history", "The update changed live data.");
                Assert(!Directory.GetFileSystemEntries(target, ".clipvault-update*").Any(), "Successful replacement left a temporary file behind.");
            }
            finally
            {
                Directory.Delete(root, true);
            }
        }

        private static void SingleModifierHotkeyWarningPreferenceDefaultsAndRoundTrips()
        {
            Assert(new AppSettings().ConfirmSingleModifierHotkeys,
                "New settings must warn before saving a single-modifier global hotkey.");
            Assert(JsonUtil.Deserialize<AppSettings>("{}").ConfirmSingleModifierHotkeys,
                "Settings created before the preference existed must retain the warning by default.");

            var settings = new AppSettings { ConfirmSingleModifierHotkeys = false };
            var restored = JsonUtil.Deserialize<AppSettings>(JsonUtil.SerializePretty(settings));
            Assert(!restored.ConfirmSingleModifierHotkeys,
                "Suppressing the single-modifier warning did not survive settings serialization.");
        }

        private static void QuickClipSettingsAndManualEntriesRoundTrip()
        {
            Assert(string.IsNullOrEmpty(new AppSettings().QuickClipHotkey),
                "Quick Clip's global hotkey must be unset by default.");
            var settings = new AppSettings { QuickClipHotkey = "Ctrl+Shift+N" };
            var restored = JsonUtil.Deserialize<AppSettings>(JsonUtil.SerializePretty(settings));
            Assert(restored.QuickClipHotkey == "Ctrl+Shift+N",
                "The Quick Clip global hotkey did not survive settings serialization.");

            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb"), string.Empty, "Quick Clip device"))
                {
                    store.AddManualEntry("Earlier", string.Empty, "GitHub", false, false, "MoveToTop", 100, 0);
                    var saved = store.AddManualEntry("Quick note", "Release note", "github", true, true, "MoveToTop", 100, 0);
                    var entries = store.GetEntries();
                    Assert(saved != null && saved.Text == "Quick note" && saved.Name == "Release note",
                        "Quick Clip did not preserve its text and optional name.");
                    Assert(saved.Group == "GitHub" && saved.SourceMachine == "Quick Clip device",
                        "Quick Clip did not canonicalize its group or retain the configured device name.");
                    Assert(saved.Pinned && saved.IsTemplate && entries.Count == 2,
                        "Quick Clip did not preserve its entry options or created an unexpected duplicate.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void EntryEditorsReserveEnterForMultilineText()
        {
            var existing = new ClipEntry { Text = "First line" };
            using (var properties = new EntryPropertiesForm(existing, false, string.Empty, QuickPasteModes.PasteRestore, false))
            using (var quickClip = new EntryPropertiesForm(null, false, string.Empty, QuickPasteModes.PasteRestore, false, true))
            {
                AssertEntryEditorUsesExplicitSave(properties, "Entry Properties");
                AssertEntryEditorUsesExplicitSave(quickClip, "Quick Clip");
            }
        }

        private static void StartupCapturePreservesExistingClipOwnership()
        {
            Assert(ClipmanApplicationContext.DuplicateModeForCapture(true, "MoveToTop") == "Ignore",
                "Startup capture must not retouch an existing clip.");
            Assert(ClipmanApplicationContext.DuplicateModeForCapture(false, "MoveToTop") == "MoveToTop",
                "Ordinary clipboard capture must retain the configured duplicate behavior.");
        }

        private static void FilteredPinnedLinksMoveWithinVisibleSection()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb"), string.Empty, "Test device"))
                {
                    var firstLink = store.AddManualEntry("https://example.com/first", string.Empty, string.Empty, true, false, "Keep", 100, 0);
                    store.AddManualEntry("Hidden pinned text", string.Empty, string.Empty, true, false, "Keep", 100, 0);
                    var secondLink = store.AddManualEntry("https://example.com/second", string.Empty, string.Empty, true, false, "Keep", 100, 0);

                    store.MoveEntries(
                        new[] { secondLink.Id },
                        -1,
                        new[] { firstLink.Id, secondLink.Id });

                    var visibleLinks = store.GetEntries("Manual", "All", false)
                        .Where(entry => entry.Pinned && LinkClassifier.IsLinkOnlyText(entry.Text))
                        .Select(entry => entry.Id)
                        .ToList();
                    Assert(visibleLinks.SequenceEqual(new[] { secondLink.Id, firstLink.Id }),
                        "Moving a pinned link acted on a hidden Text entry instead of the adjacent visible link.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void AssertEntryEditorUsesExplicitSave(EntryPropertiesForm form, string description)
        {
            var editor = form.Controls.OfType<TextBox>().Single(control => control.AccessibleName == "Clipboard text");
            var save = form.Controls.OfType<Button>().Single(control => control.DialogResult == DialogResult.OK);
            Assert(editor.Multiline && editor.AcceptsReturn,
                description + " must insert a new line when Enter is pressed in Clipboard text.");
            Assert(save.Text == "&Save" && ReferenceEquals(form.AcceptButton, save),
                description + " must expose an explicit Alt+S Save action.");
            Assert(EntryPropertiesForm.IsSaveShortcut(Keys.Control | Keys.Enter),
                description + " must save with Ctrl+Enter.");
            Assert(!EntryPropertiesForm.IsSaveShortcut(Keys.Enter) &&
                   !EntryPropertiesForm.IsSaveShortcut(Keys.Control | Keys.Shift | Keys.Enter),
                description + " must reserve plain Enter for multiline text and require the exact save shortcut.");
        }

        private static void NewerEntriesSurviveStaleRelocationMarkers()
        {
            var movedAt = TimeUtil.NowUnixMs() - 1000;
            var target = new ClipDatabase();
            target.DeletedEntries.Add(new DeletedClipEntry
            {
                Id = "movedid",
                TextHash = string.Empty,
                DeletedUnixMs = movedAt,
                SourceMachine = "Other"
            });
            var source = SingleEntryDatabase("movedid", "Restored", "Work");
            source.Entries[0].CreatedUnixMs = movedAt + 1;
            source.Entries[0].LastUsedUnixMs = movedAt + 1;
            source.Entries[0].ModifiedUnixMs = movedAt + 1;

            SyncConflictResolver.MergeInto(target, source);

            Assert(target.Entries.Any(entry => entry.Id == "movedid"),
                "A stale relocation marker deleted a newer entry with the same identity.");
            Assert(!target.DeletedEntries.Any(marker => marker.Id == "movedid"),
                "A superseded relocation marker remained after the newer entry won.");
        }

        private static void DuplicateTextConvergesOnStableIdentity()
        {
            var first = SingleEntryDatabase("b-id", "Same text", string.Empty);
            var second = SingleEntryDatabase("a-id", "Same text", string.Empty);
            first.Entries[0].CreatedUnixMs = second.Entries[0].CreatedUnixMs = 100;
            first.Entries[0].LastUsedUnixMs = second.Entries[0].LastUsedUnixMs = 200;
            first.Entries[0].ModifiedUnixMs = second.Entries[0].ModifiedUnixMs = 300;

            var leftFirst = SingleEntryDatabase("b-id", "Same text", string.Empty);
            leftFirst.Entries[0].CreatedUnixMs = 100;
            leftFirst.Entries[0].LastUsedUnixMs = 200;
            leftFirst.Entries[0].ModifiedUnixMs = 300;
            SyncConflictResolver.MergeInto(leftFirst, second);

            var rightFirst = SingleEntryDatabase("a-id", "Same text", string.Empty);
            rightFirst.Entries[0].CreatedUnixMs = 100;
            rightFirst.Entries[0].LastUsedUnixMs = 200;
            rightFirst.Entries[0].ModifiedUnixMs = 300;
            SyncConflictResolver.MergeInto(rightFirst, first);

            Assert(leftFirst.Entries.Count == 1 && rightFirst.Entries.Count == 1,
                "Merging duplicate text retained more than one entry.");
            Assert(leftFirst.Entries[0].Id == "a-id" && rightFirst.Entries[0].Id == "a-id",
                "Duplicate text selected different identities for opposite merge directions.");
        }

        private static void HistoryWindowConstructsWithoutSelection()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb")))
                using (var form = CreateTestHistoryForm(store, () => new List<ClipboardEventSummary>()))
                {
                    Assert(form.MainMenuStrip != null, "The history window did not finish constructing its menu.");
                    var helpMenu = form.MainMenuStrip.Items.OfType<ToolStripMenuItem>()
                        .Single(item => item.Text.Replace("&", "") == "Help");
                    var helpMnemonics = new HashSet<char>();
                    foreach (var item in helpMenu.DropDownItems.OfType<ToolStripMenuItem>())
                    {
                        for (var index = 0; index + 1 < item.Text.Length; index++)
                        {
                            if (item.Text[index] != '&') continue;
                            if (item.Text[index + 1] == '&') { index++; continue; }
                            Assert(helpMnemonics.Add(char.ToUpperInvariant(item.Text[index + 1])),
                                "The Help menu has a duplicate mnemonic: " + item.Text);
                            break;
                        }
                    }
                    var textList = (ListView)typeof(HistoryForm)
                        .GetField("list", BindingFlags.Instance | BindingFlags.NonPublic)
                        .GetValue(form);
                    var fileList = (ListView)typeof(HistoryForm)
                        .GetField("fileEventsList", BindingFlags.Instance | BindingFlags.NonPublic)
                        .GetValue(form);
                    Assert(textList.AccessibleName == "Text history",
                        "The text history list did not expose its current section name.");
                    Assert(string.IsNullOrEmpty(textList.AccessibleDescription),
                        "The text history list exposed stale keyboard instructions to screen readers.");
                    Assert(fileList.AccessibleName == "File history",
                        "The file history list did not expose its current section name.");
                    Assert(string.IsNullOrEmpty(fileList.AccessibleDescription),
                        "The file history list exposed verbose keyboard instructions to screen readers.");
                    var filterPanel = (FlowLayoutPanel)typeof(HistoryForm)
                        .GetField("filterPanel", BindingFlags.Instance | BindingFlags.NonPublic)
                        .GetValue(form);
                    var filterLabel = filterPanel.Controls.OfType<Label>().Single();
                    Assert(filterLabel.Text == "Filter (&G):",
                        "The History filter mnemonic did not agree with its Alt+G command.");
                    var statusText = (ToolStripStatusLabel)typeof(HistoryForm)
                        .GetField("statusText", BindingFlags.Instance | BindingFlags.NonPublic)
                        .GetValue(form);
                    Assert(statusText.Text == "0 clipboard entries. Ready. Using local or shared-folder history.",
                        "The history status did not put the active section count before storage state.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void HistoryExplanationsAreReservedForHelp()
        {
            var directory = NewRegressionDirectory();
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb")))
                using (var form = CreateTestHistoryForm(store, () => new List<ClipboardEventSummary>()))
                {
                    var controls = new List<Control>();
                    Action<Control> collect = null;
                    collect = parent =>
                    {
                        foreach (Control child in parent.Controls)
                        {
                            controls.Add(child);
                            collect(child);
                        }
                    };
                    collect(form);
                    var filter = controls.Single(control => control.AccessibleName == "History filter");
                    Assert(string.IsNullOrEmpty(filter.AccessibleDescription),
                        "The history filter still reads its F1 explanation automatically.");
                    Assert(ContextHelp.Description(filter) == "Choose a clipboard group or device to show.",
                        "F1 lost the history filter explanation.");
                    var buttons = controls.OfType<ShortcutButton>().ToList();
                    Assert(buttons.Count == 4, "Expected both Close buttons and both file-history actions.");
                    Assert(controls.Any(control => control.AccessibleName == "Cross-device files"),
                        "The file-history actions must offer the cross-device list.");
                    foreach (var button in buttons)
                    {
                        Assert(string.IsNullOrEmpty(button.AccessibleDescription),
                            button.AccessibleName + " still reads its F1 explanation automatically.");
                        Assert(!string.IsNullOrEmpty(ContextHelp.Description(button)),
                            button.AccessibleName + " lost its F1 help.");
                        Assert(button.AccessibilityObject.KeyboardShortcut == button.ShortcutText,
                            button.AccessibleName + " lost its native shortcut announcement.");
                        if (button.AccessibleName == "Close")
                        {
                            Assert(ContextHelp.Description(button) == "Closes the history window. Shortcut Escape.",
                                "F1 lost the history-specific Close explanation.");
                            Assert(button.ShortcutKeys == Keys.Escape, "Close lost its Escape shortcut.");
                        }
                    }
                }
            }
            finally { Directory.Delete(directory, true); }
        }

        private static void UnchangedHistoryReloadsKeepNativeRowsStable()
        {
            var directory = NewRegressionDirectory();
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb")))
                {
                    store.AddManualEntry("Stable history row", string.Empty, string.Empty, false, false, string.Empty, 100, 0);
                    var fileEvents = new List<ClipboardEventSummary>
                    {
                        new ClipboardEventSummary
                        {
                            Id = "stable-file-row",
                            CapturedAt = new DateTime(2026, 9, 8, 18, 0, 0),
                            Source = "Explorer",
                            Operation = "Copy",
                            FileCount = 1,
                            Files = new List<string> { @"C:\stable.txt" }
                        }
                    };
                    using (var form = CreateTestHistoryForm(store, () => fileEvents))
                    {
                        var textList = (ListView)typeof(HistoryForm)
                            .GetField("list", BindingFlags.Instance | BindingFlags.NonPublic)
                            .GetValue(form);
                        var fileList = (ListView)typeof(HistoryForm)
                            .GetField("fileEventsList", BindingFlags.Instance | BindingFlags.NonPublic)
                            .GetValue(form);
                        var originalTextRow = textList.Items.Cast<ListViewItem>().Single(item => item.Tag is ClipEntry);
                        var originalFileRow = fileList.Items.Cast<ListViewItem>().Single(item => item.Tag is ClipboardEventSummary);

                        form.Reload();

                        Assert(ReferenceEquals(originalTextRow, textList.Items.Cast<ListViewItem>().Single(item => item.Tag is ClipEntry)),
                            "An unchanged history reload replaced the focused text row control.");
                        Assert(ReferenceEquals(originalFileRow, fileList.Items.Cast<ListViewItem>().Single(item => item.Tag is ClipboardEventSummary)),
                            "An unchanged history reload replaced the focused file row control.");
                    }
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static HistoryForm CreateTestHistoryForm(
            ClipStore store,
            Func<List<ClipboardEventSummary>> recentClipboardEvents)
        {
            return new HistoryForm(
                store,
                new AppSettings(),
                () => { },
                () => { },
                entry => { },
                entries => { },
                (text, entries) => true,
                () => { },
                () => { },
                recentClipboardEvents,
                ids => 0,
                () => 0,
                () => 0,
                id => false,
                (ids, offset) => { },
                () => true,
                () => { },
                () => { },
                () => { },
                () => { },
                () => { },
                () => string.Empty,
                () => "Ready. Using local or shared-folder history.",
                null);
        }

        private static void NameAndContentCopyFormattingIsDeterministic()
        {
            var entries = new[]
            {
                new ClipEntry { Name = " Release notes ", Text = "https://example.com/release" },
                new ClipEntry { Text = "Unnamed text" }
            };
            Assert(
                HistoryForm.BuildNameAndContentText(entries) == "Release notes\r\nhttps://example.com/release\r\n\r\nUnnamed text",
                "Name and content copy did not place the name before its content or separate entries with one blank line.");

            var template = new ClipEntry { Name = "Year", Text = "{{year_full}}", IsTemplate = true };
            Assert(
                HistoryForm.BuildNameAndContentText(new[] { template }) == "Year\r\n" + DateTime.Now.Year.ToString(CultureInfo.InvariantCulture),
                "Name and content copy did not resolve template text at use time.");
            Assert(
                HistoryForm.BuildNameAndContentText(entries, "\r\n") == "Release notes\r\nhttps://example.com/release\r\nUnnamed text",
                "Name and content copy did not honour the selected separator.");
        }

        private static void MultipleEntrySeparatorsAreConfigurable()
        {
            Assert(new AppSettings().MultipleEntrySeparatorMode == "BlankLine",
                "Multiple-entry copy must retain its conservative blank-line default.");
            Assert(JsonUtil.Deserialize<AppSettings>("{}").MultipleEntrySeparatorMode == "BlankLine",
                "Settings created before the separator preference did not retain the default.");
            Assert(MultipleEntrySeparator.Resolve("None", "ignored") == string.Empty,
                "No separator inserted unexpected text.");
            Assert(MultipleEntrySeparator.Resolve("NewLine", "") == Environment.NewLine,
                "New-line separation was not available.");
            Assert(MultipleEntrySeparator.Resolve("BlankLine", "") == Environment.NewLine + Environment.NewLine,
                "Blank-line separation was not available.");
            Assert(MultipleEntrySeparator.Resolve("Custom", "\\n--\\t") == "\n--\t",
                "Custom multiple-entry separator escapes were not decoded.");
        }

        private static void ClipMergeRequiresMatchingSecondEvent()
        {
            var detector = new ClipMergeDetector();
            var first = Observation(ClipMergeKind.Text, "Paragraph A", "Writer", "", "a");
            Assert(!detector.Observe(first, 1000, true, 500, false).ShouldMerge, "The first observed clipboard item merged without a base.");
            detector.SetCurrentHistoryId("a");
            var secondSelection = Observation(ClipMergeKind.Text, "Paragraph B", "Writer", "", "b");
            Assert(!detector.Observe(secondSelection, 5000, true, 500, false).ShouldMerge, "The first tap on a new selection merged.");
            detector.SetCurrentHistoryId("b");
            var decision = detector.Observe(Observation(ClipMergeKind.Text, "Paragraph B", "Writer", "", ""), 5450, true, 500, false);
            Assert(decision.ShouldMerge, "A matching second tap inside the window did not merge.");
            Assert(decision.Base.HistoryId == "a" && decision.FirstTap.HistoryId == "b", "ClipMerge lost the base or partial history identity.");

            detector.Reset();
            detector.Observe(Observation(ClipMergeKind.Text, "A", "Writer", "", ""), 1000, true, 500, false);
            detector.Observe(Observation(ClipMergeKind.Text, "B", "Writer", "", ""), 2000, true, 500, false);
            Assert(!detector.Observe(Observation(ClipMergeKind.Text, "B", "Browser", "", ""), 2200, true, 500, false).ShouldMerge,
                "Matching text from a different application merged.");
            Assert(!detector.Observe(Observation(ClipMergeKind.Text, "B", "Writer", "", ""), 5000, true, 500, false).ShouldMerge,
                "A clipboard repeat outside the merge window merged.");
        }

        private static void ClipboardNotificationStateRejectsDuplicateWindowsNotifications()
        {
            var state = new ClipboardNotificationState();
            Assert(state.ShouldProcess(1940, false), "The first clipboard sequence was rejected.");
            Assert(!state.ShouldProcess(1940, false),
                "A repeated Windows notification for the same clipboard sequence was processed twice.");
            Assert(state.ShouldProcess(1949, false), "A genuinely new clipboard sequence was rejected.");
            Assert(state.ShouldProcess(1949, true),
                "Flood recovery could not replay the latest suppressed clipboard sequence.");
            Assert(!state.ShouldProcess(1949, false),
                "A notification repeated after flood recovery was processed again.");
            Assert(state.ShouldProcess(0, false),
                "A clipboard event without an available sequence identifier was rejected.");
        }

        private static void ClipboardNotificationsSettleOnNewestSequence()
        {
            var state = new ClipboardNotificationState();
            state.Observe(1941);
            state.Observe(1947);
            state.Observe(1949);
            Assert(state.TakePending() == 1949,
                "A burst of notifications did not settle on its newest clipboard sequence.");
            Assert(state.TakePending() == 0,
                "A settled clipboard notification remained pending for a second capture.");
        }

        private static void InternalClipboardSuppressionDoesNotLeak()
        {
            var state = new ClipboardNotificationState();
            state.Ignore(2100);
            Assert(!state.ShouldProcess(2100, false),
                "Paxclip's own clipboard sequence was not suppressed.");

            state.Ignore(2110);
            Assert(state.ShouldProcess(2111, false),
                "A later external clipboard sequence was swallowed by stale internal suppression.");
            Assert(state.ShouldProcess(2112, false),
                "Internal clipboard suppression remained active after an external copy.");
        }

        private static void ClipboardApplicationCompatibilityIsCentralised()
        {
            Assert(ClipboardApplicationCompatibility.ForProcess("writer").DuplicateNotificationMilliseconds == 60,
                "An ordinary application did not use the conservative duplicate-notification window.");
            Assert(ClipboardApplicationCompatibility.ForProcess("firefox").DuplicateNotificationMilliseconds == 500,
                "Firefox did not receive its known delayed-notification compatibility window.");
            Assert(ClipboardApplicationCompatibility.ForProcess("THUNDERBIRD").DuplicateNotificationMilliseconds == 500,
                "Thunderbird compatibility matching was case-sensitive.");
            Assert(ClipboardApplicationCompatibility.ForProcess("firefox").AcceptChangingSequenceIdentifiers,
                "Firefox did not retain its changing-sequence compatibility rule.");
            Assert(!ClipboardApplicationCompatibility.ForProcess("writer").AcceptChangingSequenceIdentifiers,
                "An ordinary application was allowed to combine different clipboard sequences.");
        }

        private static void ClipboardFloodProtectionIsSourceSpecificAndRecovers()
        {
            var guards = new ClipboardFloodGuardRegistry(4, 2, 100, 50);
            Assert(guards.Observe("noisy", 0) == ClipboardFloodDecision.Allow,
                "A source was suppressed before reaching the configured limit.");
            Assert(guards.Observe("noisy", 10) == ClipboardFloodDecision.Allow,
                "A source was suppressed at the configured limit rather than above it.");
            Assert(guards.Observe("noisy", 20) == ClipboardFloodDecision.SuppressStarted,
                "A rapid third event did not start source-specific suppression.");
            Assert(guards.Observe("quiet", 25) == ClipboardFloodDecision.Allow,
                "One noisy application suppressed an unrelated application.");
            Assert(guards.Observe("noisy", 30) == ClipboardFloodDecision.SuppressContinued,
                "Continued noise was allowed during the quiet period.");
            Assert(guards.ActiveSources(30).SequenceEqual(new[] { "noisy" }),
                "Diagnostics did not report the suppressed source.");
            Assert(guards.ActiveSources(80).Count == 0,
                "A source remained marked as suppressed after the quiet period.");
            Assert(guards.Observe("noisy", 80) == ClipboardFloodDecision.Allow,
                "A source did not recover after its quiet period.");
            Assert(guards.SuppressionCount == 1 && guards.SuppressedEventCount == 2,
                "Registry-level flood diagnostics did not count suppression accurately.");
        }

        private static void ClipMergeRejectsUnsafeCombinations()
        {
            var detector = new ClipMergeDetector();
            detector.Observe(Observation(ClipMergeKind.Text, "A", "Writer", "", ""), 1000, true, 500, false);
            detector.Observe(Observation(ClipMergeKind.Files, "one", "Explorer", "Copy", ""), 2000, true, 500, false);
            Assert(!detector.Observe(Observation(ClipMergeKind.Files, "one", "Explorer", "Copy", ""), 2200, true, 500, false).ShouldMerge,
                "A file selection merged onto text.");

            detector.Reset();
            detector.Observe(Observation(ClipMergeKind.Files, "base", "Explorer", "Move", ""), 1000, true, 500, false);
            detector.Observe(Observation(ClipMergeKind.Files, "next", "Explorer", "Copy", ""), 2000, true, 500, false);
            Assert(!detector.Observe(Observation(ClipMergeKind.Files, "next", "Explorer", "Copy", ""), 2200, true, 500, false).ShouldMerge,
                "Copy files merged onto a cut clipboard.");

            detector.Reset();
            detector.Observe(Observation(ClipMergeKind.Text, "A", "Writer", "", ""), 1000, true, 500, false);
            detector.Observe(Observation(ClipMergeKind.Text, "B", "Writer", "", ""), 2000, true, 500, false);
            Assert(!detector.Observe(Observation(ClipMergeKind.Text, "B", "Writer", "", ""), 2200, true, 500, true).ShouldMerge,
                "A deliberate one-shot save activated ClipMerge.");
        }

        private static void ClipMergeCoalescesDuplicatesAndRejectsStaleCuts()
        {
            var detector = new ClipMergeDetector();
            detector.Observe(Observation(ClipMergeKind.Text, "A", "Writer", "", "a"), 1000, true, 500, false);
            detector.SetCurrentHistoryId("a");
            var firstCopy = Observation(ClipMergeKind.Text, "B", "Writer", "", "b");
            firstCopy.ChangeIdentifier = 20;
            detector.Observe(firstCopy, 2000, true, 500, false);
            detector.SetCurrentHistoryId("b");
            var repeatedNotification = Observation(ClipMergeKind.Text, "B", "Writer", "", "");
            repeatedNotification.ChangeIdentifier = 20;
            var duplicate = detector.Observe(repeatedNotification, 2040, true, 500, false);
            Assert(duplicate.SuppressDuplicate && !duplicate.ShouldMerge,
                "One copy command reported twice was treated as a deliberate ClipMerge gesture.");
            var secondCopy = Observation(ClipMergeKind.Text, "B", "Writer", "", "");
            secondCopy.ChangeIdentifier = 21;
            var deliberateSecondCopy = detector.Observe(secondCopy, 2050, true, 500, false);
            Assert(deliberateSecondCopy.ShouldMerge,
                "A new clipboard sequence was suppressed merely because the deliberate second copy arrived quickly.");

            detector.Reset();
            detector.Observe(Observation(ClipMergeKind.Text, "A", "Thunderbird", "", "a"), 1000, true, 1000, false);
            detector.SetCurrentHistoryId("a");
            var mozillaFirst = Observation(ClipMergeKind.Text, "B", "Thunderbird", "", "b");
            mozillaFirst.ChangeIdentifier = 30;
            detector.Observe(mozillaFirst, 2000, true, 1000, false);
            detector.SetCurrentHistoryId("b");
            var mozillaAutomaticRepeat = Observation(ClipMergeKind.Text, "B", "Thunderbird", "", "");
            mozillaAutomaticRepeat.ChangeIdentifier = 31;
            Assert(detector.Observe(mozillaAutomaticRepeat, 2250, true, 1000, false).SuppressDuplicate,
                "Thunderbird's delayed second clipboard write was treated as a deliberate merge gesture.");
            var mozillaDeliberateRepeat = Observation(ClipMergeKind.Text, "B", "Thunderbird", "", "");
            mozillaDeliberateRepeat.ChangeIdentifier = 32;
            Assert(detector.Observe(mozillaDeliberateRepeat, 2800, true, 1000, false).ShouldMerge,
                "A later deliberate Mozilla copy remained blocked after the fixed duplicate guard expired.");

            var directory = Path.Combine(Path.GetTempPath(), "PaxclipCutMerge-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var oldPath = Path.Combine(directory, "old.txt");
                var newPath = Path.Combine(directory, "new.txt");
                File.WriteAllText(oldPath, "old");
                File.WriteAllText(newPath, "new");

                detector.Reset();
                var firstCut = Observation(ClipMergeKind.Files, "old", "Explorer", "Move", "old");
                firstCut.ChangeIdentifier = 30;
                detector.Observe(firstCut, 3000, true, 500, false);
                var repeatedCutObservation = Observation(ClipMergeKind.Files, "old", "Explorer", "Move", "");
                repeatedCutObservation.ChangeIdentifier = 30;
                var repeatedCut = detector.Observe(repeatedCutObservation, 3100, true, 500, false);
                Assert(!repeatedCut.ShouldMerge && repeatedCut.SuppressDuplicate,
                    "A duplicate cut notification was not coalesced.");
                var nextCut = Observation(ClipMergeKind.Files, "new", "Explorer", "Move", "new");
                nextCut.ChangeIdentifier = 40;
                detector.Observe(nextCut, 4000, true, 500, false);
                var repeatedNextCut = Observation(ClipMergeKind.Files, "new", "Explorer", "Move", "");
                repeatedNextCut.ChangeIdentifier = 41;
                var liveCutMerge = detector.Observe(repeatedNextCut, 4010, true, 500, false);
                Assert(liveCutMerge.ShouldMerge, "Two live cut selections could not enter ClipMerge.");
                Assert(ClipMergeFilePolicy.AreSourcesAvailable(new[] { oldPath, newPath }), "Existing cut sources were rejected.");
                File.Delete(oldPath);
                Assert(!ClipMergeFilePolicy.AreSourcesAvailable(new[] { oldPath, newPath }), "A moved cut source was still considered mergeable.");
                detector.RetainFirstTap(liveCutMerge.FirstTap);
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void ClipMergeSettingsAreConservative()
        {
            var settings = new AppSettings();
            Assert(!settings.ClipMergeEnabled, "ClipMerge must default to off.");
            Assert(settings.ClipMergeWindowMilliseconds == 500, "ClipMerge must default to a 500 millisecond window.");
            Assert(ClipMergeDetector.NormalizeWindow(1) == 200 && ClipMergeDetector.NormalizeWindow(9999) == 2000,
                "ClipMerge window bounds are not enforced.");
            Assert(ClipMergeDetector.ResolveSeparator("NewLine", "") == Environment.NewLine, "The default separator is not one new line.");
            Assert(ClipMergeDetector.ResolveSeparator("Custom", "\\n--\\t") == "\n--\t", "Custom separator escapes were not decoded.");
        }

        private static void SharedExecutableUpdatesRequireInstallLocalSettings()
        {
            var root = Path.Combine(Path.GetTempPath(), "PaxclipSharedUpdate-" + Guid.NewGuid().ToString("N"));
            var appDirectory = Path.Combine(root, "Paxclip");
            var executablePath = Path.Combine(appDirectory, "clipvault.exe");
            var localSettings = Path.Combine(appDirectory, "Settings");
            var externalSettings = Path.Combine(root, "Syncthing", "Paxclip");
            Directory.CreateDirectory(appDirectory);
            Directory.CreateDirectory(localSettings);
            Directory.CreateDirectory(externalSettings);
            File.WriteAllText(executablePath, "test executable");
            try
            {
                Assert(SharedUpdateStateStore.CanCoordinateExecutable(localSettings, executablePath),
                    "Install-local Settings was not allowed to coordinate its executable.");
                Assert(!SharedUpdateStateStore.CanCoordinateExecutable(externalSettings, executablePath),
                    "A separately synchronized data folder was allowed to coordinate a local executable.");

                SharedUpdateStateStore.PublishCurrentBuild(externalSettings, executablePath);
                Assert(!File.Exists(SharedUpdateStateStore.StatePath(externalSettings)),
                    "A separately synchronized data folder received executable update state.");

                JsonUtil.SaveAtomic(SharedUpdateStateStore.StatePath(externalSettings), new SharedUpdateState
                {
                    BuildStampUtcMs = BuildInfo.BuildStampUtcMs + 1000,
                    ExeSha256 = "a newer executable hash",
                    UpdatedByMachine = "Other machine"
                });
                SharedUpdateState ignoredState;
                string ignoredReason;
                Assert(!SharedUpdateStateStore.ShouldRestartForState(externalSettings, executablePath, out ignoredState, out ignoredReason) && ignoredState == null,
                    "Newer state in a separate data folder could still stop the local client.");

                SharedUpdateStateStore.PublishCurrentBuild(localSettings, executablePath);
                var localState = SharedUpdateStateStore.Load(localSettings);
                Assert(localState.BuildStampUtcMs == BuildInfo.BuildStampUtcMs && !string.IsNullOrWhiteSpace(localState.ExeSha256),
                    "Install-local executable state did not publish normally.");

                JsonUtil.SaveAtomic(SharedUpdateStateStore.StatePath(localSettings), new SharedUpdateState
                {
                    BuildStampUtcMs = BuildInfo.BuildStampUtcMs + 1000,
                    UpdatedByMachine = "Other machine"
                });
                SharedUpdateState newerState;
                string newerReason;
                Assert(SharedUpdateStateStore.ShouldRestartForState(localSettings, executablePath, out newerState, out newerReason),
                    "Install-local newer state no longer requests a restart.");

                var syncthingConflict = Path.Combine(localSettings, "clipvault-shared-state.sync-conflict-20260806-120000-OTHER.json");
                JsonUtil.SaveAtomic(syncthingConflict, new SharedUpdateState
                {
                    BuildStampUtcMs = BuildInfo.BuildStampUtcMs + 2000,
                    UpdatedAtUtcMs = TimeUtil.NowUnixMs() + 1000,
                    UpdatedByMachine = "Other machine"
                });
                var mergedState = SharedUpdateStateStore.Load(localSettings);
                Assert(mergedState.BuildStampUtcMs == BuildInfo.BuildStampUtcMs + 2000 && !File.Exists(syncthingConflict),
                    "A Syncthing shared-state conflict was not normalized.");

                File.WriteAllText(SharedUpdateStateStore.StatePath(localSettings), "{ incomplete json", Encoding.UTF8);
                var malformed = SharedUpdateStateStore.Load(localSettings);
                Assert(malformed != null && malformed.BuildStampUtcMs == 0,
                    "Malformed shared update state was not ignored safely.");
            }
            finally
            {
                Directory.Delete(root, true);
            }
        }

        private static void ClipMergePreservesPinnedEntriesAndRemovesPartials()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                using (var store = new ClipStore(Path.Combine(directory, "history.clipdb"), string.Empty, "Test device"))
                {
                    var pinnedBase = store.AddText("First", "KeepBoth", 100, 0);
                    store.SetPinned(pinnedBase.Id, true);
                    var partial = store.AddText("Second", "KeepBoth", 100, 0);
                    var saved = store.MergeCapturedText(pinnedBase.Id, partial.Id, "First\r\nSecond", 100, 0, "Writer");
                    var entries = store.GetEntries();
                    Assert(saved != null && saved.Id == partial.Id, "A pinned base was modified instead of using the unpinned partial entry.");
                    Assert(entries.Count == 2, "The pinned base or merged entry was lost.");
                    Assert(entries.Any(item => item.Id == pinnedBase.Id && item.Pinned && item.Text == "First"), "The pinned base changed during merge.");
                    Assert(entries.Any(item => item.Id == partial.Id && !item.Pinned && item.Text == "First\r\nSecond"), "The partial entry was not replaced by merged text.");
                }
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void ClipMergeCombinesFileEvents()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                var store = new FileClipboardEventStore(Path.Combine(directory, "file-history.json"), () => string.Empty);
                var first = store.Add(FileEvent("C:\\one.txt"));
                var partial = store.Add(FileEvent("C:\\two.txt"));
                var merged = FileEvent("C:\\one.txt", "C:\\two.txt");
                var saved = store.MergeCapturedEvents(first.Id, partial.Id, merged);
                var events = store.GetEvents();
                Assert(saved != null && saved.Id == first.Id, "The existing unpinned file event was not reused.");
                Assert(events.Count == 1, "The partial file event remained after merge.");
                Assert(events[0].Files.Count == 2 && events[0].Files.Contains("C:\\one.txt") && events[0].Files.Contains("C:\\two.txt"),
                    "The merged file event did not retain both unique paths.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static ClipboardEventSummary FileEvent(params string[] paths)
        {
            return new ClipboardEventSummary
            {
                CapturedAt = DateTime.Now,
                Source = "Explorer",
                Operation = "Copy",
                SourceMachine = "Test device",
                ContainsText = true,
                FileCount = paths.Length,
                Files = paths.ToList(),
                Formats = new List<string> { "FileDrop" }
            };
        }

        private static void QuickPasteSnapshotAvoidsOpaqueOleFormats()
        {
            var source = new GuardedClipboardDataObject();
            var snapshot = ClipmanApplicationContext.SnapshotClipboardData(source);

            Assert(snapshot != null, "The safe clipboard formats were not captured.");
            Assert((string)snapshot.GetData(DataFormats.UnicodeText, false) == "safe text",
                "Unicode text was not preserved by the Quick Paste snapshot.");
            Assert((string)snapshot.GetData(DataFormats.Rtf, false) == @"{\rtf1 safe}",
                "Rich Text was not preserved by the Quick Paste snapshot.");
            Assert(!source.UnsafeFormatRead,
                "Quick Paste attempted to materialize an opaque OLE clipboard format.");
            Assert(!source.FormatsEnumerated,
                "Quick Paste enumerated application-owned clipboard formats.");
        }

        private static ClipMergeObservation Observation(ClipMergeKind kind, string signature, string source, string operation, string historyId)
        {
            return new ClipMergeObservation
            {
                Kind = kind,
                Signature = signature,
                SourceApplication = source,
                Operation = operation,
                HistoryId = historyId,
                Payload = signature
            };
        }

        private static bool ContainsForbiddenLabelCharacter(string value)
        {
            for (var index = 0; index < value.Length; index++)
            {
                var character = value[index];
                if (char.IsHighSurrogate(character) && index + 1 < value.Length && char.IsLowSurrogate(value[index + 1]))
                {
                    index++;
                    continue;
                }
                if (character == '\uFFFD' || char.IsSurrogate(character)) return true;
                var category = char.GetUnicodeCategory(character);
                if (category == UnicodeCategory.Format || category == UnicodeCategory.Control ||
                    category == UnicodeCategory.LineSeparator || category == UnicodeCategory.ParagraphSeparator) return true;
            }
            return false;
        }

        private static void Run(string name, Action test)
        {
            try
            {
                test();
                Console.WriteLine("PASS: " + name);
            }
            catch (Exception ex)
            {
                failures++;
                Console.WriteLine("FAIL: " + name + ": " + ex.Message);
            }
        }

        private static void Assert(bool condition, string message)
        {
            if (!condition) throw new InvalidOperationException(message);
        }

        private static void Expect<TException>(Action action) where TException : Exception
        {
            try
            {
                action();
            }
            catch (TException)
            {
                return;
            }
            throw new InvalidOperationException("Expected " + typeof(TException).Name + ".");
        }

        private static void LocalNetworkPolicyEnforcesPrivateBoundary()
        {
            var allowed = new[]
            {
                "127.0.0.1", "::1", "10.0.0.1", "172.16.0.1", "172.31.255.254",
                "192.168.1.5", "169.254.1.1", "fe80::1", "fd12::1",
                "100.64.0.1", "100.127.255.254", "::ffff:192.168.1.5"
            };
            foreach (var raw in allowed)
            {
                IPAddress ip;
                string err;
                Assert(LocalNetworkPolicy.IsAllowedAddress(IPAddress.Parse(raw)), "Expected allowed IP: " + raw);
                Assert(LocalNetworkPolicy.TryResolveAllowedHost(raw, out ip, out err),
                    "Expected TryResolveAllowedHost to allow " + raw + ": " + err);
            }

            var blocked = new[]
            {
                "8.8.8.8", "1.1.1.1", "100.63.255.255", "100.128.0.1",
                "172.15.255.255", "172.32.0.1", "0.0.0.0", "224.0.0.251",
                "2606:4700::1", "::ffff:8.8.8.8"
            };
            foreach (var raw in blocked)
            {
                IPAddress ip;
                string err;
                Assert(!LocalNetworkPolicy.IsAllowedAddress(IPAddress.Parse(raw)), "Expected blocked IP: " + raw);
                Assert(!LocalNetworkPolicy.TryResolveAllowedHost(raw, out ip, out err), "Expected blocked host literal: " + raw);
            }

            IPAddress resolved;
            string error;
            Assert(LocalNetworkPolicy.TryResolveAllowedHost("nas.local", out resolved, out error,
                host => new[] { IPAddress.Parse("192.168.1.50") }) && resolved.ToString() == "192.168.1.50",
                "Local DNS resolution should allow private IP results.");
            Assert(!LocalNetworkPolicy.TryResolveAllowedHost("public.example", out resolved, out error,
                host => new[] { IPAddress.Parse("93.184.216.34") }),
                "Public DNS results must be rejected.");
            Assert(!LocalNetworkPolicy.TryResolveAllowedHost("split.example", out resolved, out error,
                host => new[] { IPAddress.Parse("192.168.1.50"), IPAddress.Parse("8.8.8.8") }),
                "Mixed private+public DNS results must be rejected.");

            Expect<InvalidOperationException>(() => FileTransferSession.Connect("8.8.8.8", 40000, 500));
        }

        private static void LegacyServerSettingsFallBackToLocalAndMigrateCache()
        {
            var directory = NewRegressionDirectory();
            try
            {
                var store = new SettingsStore(directory);
                var settingsDir = store.SettingsDirectory;
                Directory.CreateDirectory(settingsDir);
                var configuredDb = Path.Combine(settingsDir, "clipvault-history.clipdb");
                var legacyJson = "{" +
                    "\"DatabasePath\":" + new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(configuredDb) + "," +
                    "\"UseDefaultDatabasePath\":true," +
                    "\"StorageMode\":\"Server\"," +
                    "\"ServerUrl\":\"https://example.com\"," +
                    "\"ServerToken\":\"legacy-token\"," +
                    "\"FileTransferRelayEnabled\":true" +
                    "}";
                File.WriteAllText(store.SettingsPath, legacyJson, Encoding.UTF8);

                var loaded = store.Load();
                Assert(loaded.MigratedFromServerStorage, "Legacy Server StorageMode must flag migration.");
                Assert(string.Equals(store.EffectiveTextHistoryDatabasePath(loaded), configuredDb, StringComparison.OrdinalIgnoreCase),
                    "Effective database path must fall back to local database.");

                var legacyCache = Path.Combine(directory, "legacy-server-cache.clipdb");
                var cacheDb = SingleEntryDatabase("cached-1", "Legacy cached entry", "Work");
                ClipDatabaseFile.SaveAtomic(legacyCache, cacheDb, string.Empty);

                Assert(ClipmanApplicationContext.MergeLegacyServerCache(legacyCache, configuredDb, string.Empty),
                    "Legacy server cache merge should succeed.");
                Assert(!File.Exists(legacyCache), "Legacy server cache file should be renamed after migration.");
                var merged = ClipDatabaseFile.Load(configuredDb, string.Empty);
                Assert(merged.Entries.Any(e => e.Id == "cached-1" && e.Text == "Legacy cached entry"),
                    "Migrated local database must contain legacy server cache entries.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void LegacyPairedDevicesJsonIgnoresRelayFields()
        {
            var directory = NewRegressionDirectory();
            try
            {
                var pin = new string('a', 64);
                var deviceId = FileTransferIdentity.DeviceIdFor(pin);
                var json = "{\"version\":1,\"devices\":[{\"device_id\":\"" + deviceId + "\",\"name\":\"Phone\"," +
                    "\"certificate_pin\":\"" + pin + "\",\"address\":\"192.168.1.20\",\"port\":40123," +
                    "\"paired_unix_ms\":1700000000000,\"last_seen_unix_ms\":1700000000000,\"preferred\":true," +
                    "\"public_key_b64\":\"legacyRelayKey==\",\"receive_allowed\":false}]}";
                File.WriteAllText(Path.Combine(directory, "paired-devices.json"), json, Encoding.UTF8);

                var trust = new FileTransferTrustStore(directory);
                var snapshot = trust.Snapshot();
                Assert(snapshot.Count == 1 && snapshot[0].DeviceId == deviceId && trust.IsTrusted(pin),
                    "Legacy paired-devices.json with relay fields must load and stay trusted.");
            }
            finally
            {
                Directory.Delete(directory, true);
            }
        }

        private static void UpdaterDefaultsToManualAndTargetsPaxclipRepo()
        {
            var settings = new AppSettings();
            Assert(string.Equals(settings.UpdateCheckFrequency, "Never", StringComparison.OrdinalIgnoreCase),
                "UpdateCheckFrequency must default to Never (manual-only).");
            Assert(string.Equals(UpdateService.ProjectUrl, "https://github.com/kingscodesforyou/Paxclip", StringComparison.Ordinal),
                "UpdateService.ProjectUrl must target kingscodesforyou/Paxclip.");
        }

        private static bool WaitUntil(Func<bool> condition, int timeoutMilliseconds)
        {
            var deadline = DateTime.UtcNow.AddMilliseconds(timeoutMilliseconds);
            while (DateTime.UtcNow < deadline)
            {
                if (condition()) return true;
                Thread.Sleep(25);
            }
            return condition();
        }

        private static string NewRegressionDirectory()
        {
            var directory = Path.Combine(Path.GetTempPath(), "PaxclipWindowsRegression-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            return directory;
        }

        private sealed class PartialReadStream : MemoryStream
        {
            private readonly int maximumRead;

            public PartialReadStream(byte[] value, int maximumRead)
                : base(value)
            {
                this.maximumRead = maximumRead;
            }

            public override int Read(byte[] buffer, int offset, int count)
            {
                return base.Read(buffer, offset, Math.Min(count, maximumRead));
            }
        }

        private sealed class GuardedClipboardDataObject : IDataObject
        {
            public bool UnsafeFormatRead { get; private set; }
            public bool FormatsEnumerated { get; private set; }

            public object GetData(string format, bool autoConvert)
            {
                if (string.Equals(format, DataFormats.EnhancedMetafile, StringComparison.OrdinalIgnoreCase))
                {
                    UnsafeFormatRead = true;
                    throw new InvalidOperationException("Opaque OLE data must not be materialized.");
                }
                if (string.Equals(format, DataFormats.UnicodeText, StringComparison.OrdinalIgnoreCase)) return "safe text";
                if (string.Equals(format, DataFormats.Rtf, StringComparison.OrdinalIgnoreCase)) return @"{\rtf1 safe}";
                return null;
            }

            public object GetData(string format) { return GetData(format, true); }
            public object GetData(Type format) { return null; }

            public bool GetDataPresent(string format, bool autoConvert)
            {
                return string.Equals(format, DataFormats.UnicodeText, StringComparison.OrdinalIgnoreCase) ||
                       string.Equals(format, DataFormats.Rtf, StringComparison.OrdinalIgnoreCase) ||
                       string.Equals(format, DataFormats.EnhancedMetafile, StringComparison.OrdinalIgnoreCase);
            }

            public bool GetDataPresent(string format) { return GetDataPresent(format, true); }
            public bool GetDataPresent(Type format) { return false; }

            public string[] GetFormats(bool autoConvert)
            {
                FormatsEnumerated = true;
                return new[] { DataFormats.UnicodeText, DataFormats.Rtf, DataFormats.EnhancedMetafile };
            }

            public string[] GetFormats() { return GetFormats(true); }
            public void SetData(string format, bool autoConvert, object data) { throw new NotSupportedException(); }
            public void SetData(string format, object data) { throw new NotSupportedException(); }
            public void SetData(Type format, object data) { throw new NotSupportedException(); }
            public void SetData(object data) { throw new NotSupportedException(); }
        }
    }
}
