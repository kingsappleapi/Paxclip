using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace Clipman.Tests
{
    /// <summary>
    /// Translation tests. They show that a language pack is applied, that anything it does not
    /// cover stays in English, and that localising a label does not break the F1 context help,
    /// which is keyed by the English sentences.
    /// </summary>
    internal static class LocalizationTests
    {
        public static void RunAll(Action<string, Action> run)
        {
            run("a language pack translates known sentences", TranslsatesKnownSentences);
            run("unknown sentences stay in English", UnknownStaysEnglish);
            run("translated text is formatted with its arguments", FormatsArguments);
            run("language resolution follows the stored preference", ResolvesLanguage);
            run("a missing language pack falls back to English", MissingPackFallsBack);
            run("localised tabs keep their F1 help key", LocalisedTabsKeepHelpKey);
            run("the language choice is offered in Preferences", LanguageChoiceOffered);
        }

        private static string RepoRoot()
        {
            var root = Environment.GetEnvironmentVariable("CLIPMAN_REPO_ROOT");
            if (!string.IsNullOrWhiteSpace(root) && Directory.Exists(Path.Combine(root, "locales"))) return root;
            var directory = new DirectoryInfo(AppDomain.CurrentDomain.BaseDirectory);
            while (directory != null)
            {
                if (Directory.Exists(Path.Combine(directory.FullName, "locales"))) return directory.FullName;
                directory = directory.Parent;
            }
            return null;
        }

        private static void TranslsatesKnownSentences()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize(Localization.SimplifiedChinese, root);
                FileTransferTests.Assert(Localization.CurrentLanguage == Localization.SimplifiedChinese,
                    "The current language must be Simplified Chinese.");
                FileTransferTests.Assert(Localization.HasTranslations, "The language pack must load.");
                FileTransferTests.Assert(Localization.T("Cancel") == "取消", "Cancel must translate.");
                FileTransferTests.Assert(Localization.T("Copy") == "复制", "Copy must translate.");
                FileTransferTests.Assert(Localization.T("File transfer") == "文件传输", "File transfer must translate.");
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static void UnknownStaysEnglish()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize(Localization.SimplifiedChinese, root);
                const string notInPack = "A sentence that no language pack contains.";
                FileTransferTests.Assert(Localization.T(notInPack) == notInPack,
                    "Sentences without a translation must be shown unchanged.");
                FileTransferTests.Assert(Localization.T("Paxclip") == "Paxclip",
                    "Brand names are not translated.");
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static void FormatsArguments()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize(Localization.English, root);
                FileTransferTests.Assert(Localization.T("Copied {0} files to {1}", 3, "RECEIVER") == "Copied 3 files to RECEIVER",
                    "Placeholders must be filled.");
                // A translation whose placeholders disagree with the caller must not throw.
                var mismatched = Localization.T("Copied {0} files to {1}", 3);
                FileTransferTests.Assert(mismatched == "Copied {0} files to {1}",
                    "A placeholder mismatch must return the unformatted text.");
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static void ResolvesLanguage()
        {
            // An empty preference and "auto" must resolve the same way for this machine.
            var automatic = Localization.ResolveLanguage(Localization.AutoLanguage);
            FileTransferTests.Assert(Localization.ResolveLanguage("") == automatic,
                "An empty preference uses the system language.");
            FileTransferTests.Assert(automatic == Localization.English || automatic == Localization.SimplifiedChinese,
                "The system language must resolve to a supported language.");
            FileTransferTests.Assert(Localization.ResolveLanguage("en") == Localization.English, "en stays en.");
            FileTransferTests.Assert(Localization.ResolveLanguage("zh-CN") == Localization.SimplifiedChinese, "zh-CN stays zh-CN.");
            FileTransferTests.Assert(Localization.ResolveLanguage("klingon") == Localization.English,
                "Unknown languages fall back to English.");
        }

        private static void MissingPackFallsBack()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize("de-DE", root);
                FileTransferTests.Assert(Localization.CurrentLanguage == Localization.English,
                    "An unavailable language must resolve to English.");
                FileTransferTests.Assert(Localization.T("Cancel") == "Cancel",
                    "English is shown when no pack exists.");
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static void LocalisedTabsKeepHelpKey()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize(Localization.SimplifiedChinese, root);
                using (var form = new PreferencesForm(new AppSettings(), delegate { }, delegate { }, delegate { return false; }))
                {
                    TabPage general = null;
                    foreach (TabPage page in AllTabPages(form))
                    {
                        if (page.Text == "常规") general = page;
                    }
                    FileTransferTests.Assert(general != null, "The General tab must be translated.");
                    FileTransferTests.Assert(ContextHelp.ControlName(general) == "General",
                        "The English label must survive translation so context help still matches.");
                    var help = ContextHelp.Description(general);
                    FileTransferTests.Assert(!string.IsNullOrWhiteSpace(help),
                        "A translated tab must still have F1 help text.");
                    FileTransferTests.Assert(ContainsChinese(help),
                        "The F1 help text must be translated too.");
                }
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static void LanguageChoiceOffered()
        {
            var root = RepoRoot();
            if (root == null) return;
            try
            {
                Localization.Initialize(Localization.SimplifiedChinese, root);
                var settings = new AppSettings();
                settings.Language = Localization.AutoLanguage;
                using (var form = new PreferencesForm(settings, delegate { }, delegate { }, delegate { return false; }))
                {
                    ComboBox language = null;
                    foreach (var box in AllComboBoxes(form))
                    {
                        if (box.AccessibleName == "语言") language = box;
                    }
                    FileTransferTests.Assert(language != null, "The language list must be present and translated.");
                    var texts = new List<string>();
                    foreach (var item in language.Items) texts.Add(Convert.ToString(item));
                    FileTransferTests.Assert(texts.Contains("与 Windows 相同"), "The automatic choice must be shown.");
                    FileTransferTests.Assert(texts.Contains("简体中文"), "Simplified Chinese must be offered.");
                    FileTransferTests.Assert(language.SelectedItem != null && Convert.ToString(language.SelectedItem) == "与 Windows 相同",
                        "The stored automatic choice must be selected.");
                }
            }
            finally
            {
                Localization.Initialize(Localization.English, root);
            }
        }

        private static IEnumerable<ComboBox> AllComboBoxes(Control root)
        {
            foreach (Control child in root.Controls)
            {
                var box = child as ComboBox;
                if (box != null) yield return box;
                foreach (var nested in AllComboBoxes(child)) yield return nested;
            }
        }

        private static IEnumerable<TabPage> AllTabPages(Control root)
        {
            foreach (Control child in root.Controls)
            {
                var page = child as TabPage;
                if (page != null) yield return page;
                foreach (var nested in AllTabPages(child)) yield return nested;
            }
        }

        private static bool ContainsChinese(string text)
        {
            if (string.IsNullOrEmpty(text)) return false;
            foreach (var ch in text)
            {
                if (ch >= '\u4e00' && ch <= '\u9fff') return true;
            }
            return false;
        }
    }
}