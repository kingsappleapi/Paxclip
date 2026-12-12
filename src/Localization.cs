using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using System.Windows.Forms;

namespace Clipman
{
    /// <summary>
    /// User-interface translation. The English sentence is the key, so existing code keeps working
    /// untranslated: anything missing from a language pack is shown in English rather than blank.
    /// Control text goes through <see cref="Text"/>, <see cref="Name"/> and
    /// <see cref="Description"/> so the F1 context help can still match on the English original.
    /// </summary>
    internal static class Localization
    {
        public const string AutoLanguage = "auto";
        public const string English = "en";
        public const string SimplifiedChinese = "zh-CN";

        private const int MaximumLanguageFileBytes = 4 * 1024 * 1024;

        private static readonly object SyncRoot = new object();
        private static readonly Dictionary<string, string> Table = new Dictionary<string, string>(StringComparer.Ordinal);
        private static string currentLanguage = English;
        private static string localesDirectory = string.Empty;
        private static string lastError = string.Empty;

        public static event EventHandler Changed;

        public static string CurrentLanguage
        {
            get { lock (SyncRoot) { return currentLanguage; } }
        }

        public static string LastError
        {
            get { lock (SyncRoot) { return lastError; } }
        }

        public static bool HasTranslations
        {
            get { lock (SyncRoot) { return Table.Count > 0; } }
        }

        /// <summary>Human names for the language choices offered in Preferences.</summary>
        public static List<KeyValuePair<string, string>> LanguageChoices()
        {
            var choices = new List<KeyValuePair<string, string>>();
            choices.Add(new KeyValuePair<string, string>(AutoLanguage, T("Same as Windows")));
            choices.Add(new KeyValuePair<string, string>(English, "English"));
            choices.Add(new KeyValuePair<string, string>(SimplifiedChinese, "简体中文"));
            return choices;
        }

        /// <summary>
        /// Turns a stored preference value into a concrete language. Unknown or unavailable
        /// languages fall back to English so the application always starts.
        /// </summary>
        public static string ResolveLanguage(string setting)
        {
            var value = (setting ?? string.Empty).Trim();
            if (value.Length == 0 || string.Equals(value, AutoLanguage, StringComparison.OrdinalIgnoreCase))
            {
                return FromSystemCulture();
            }
            if (string.Equals(value, English, StringComparison.OrdinalIgnoreCase)) return English;
            if (string.Equals(value, SimplifiedChinese, StringComparison.OrdinalIgnoreCase)) return SimplifiedChinese;
            return English;
        }

        private static string FromSystemCulture()
        {
            try
            {
                var culture = CultureInfo.CurrentUICulture;
                if (culture != null && culture.TwoLetterISOLanguageName == "zh")
                {
                    // Both zh-Hans and zh-CN should land on Simplified Chinese.
                    var name = culture.Name ?? string.Empty;
                    if (name.IndexOf("Hant", StringComparison.OrdinalIgnoreCase) >= 0) return English;
                    return SimplifiedChinese;
                }
            }
            catch
            {
            }
            return English;
        }

        public static void Initialize(string languageSetting, string baseDirectory)
        {
            localesDirectory = Path.Combine(baseDirectory ?? AppDomain.CurrentDomain.BaseDirectory, "locales");
            SetLanguage(ResolveLanguage(languageSetting));
        }

        public static void SetLanguage(string languageCode)
        {
            var resolved = ResolveLanguage(languageCode);
            List<string> warnings = new List<string>();
            var loaded = new Dictionary<string, string>(StringComparer.Ordinal);
            if (!string.Equals(resolved, English, StringComparison.OrdinalIgnoreCase))
            {
                LoadInto(loaded, resolved, warnings);
            }

            lock (SyncRoot)
            {
                Table.Clear();
                foreach (var pair in loaded) Table[pair.Key] = pair.Value;
                currentLanguage = resolved;
                lastError = warnings.Count == 0 ? string.Empty : string.Join(" ", warnings.ToArray());
            }

            var handler = Changed;
            if (handler != null) handler(null, EventArgs.Empty);
        }

        private static void LoadInto(Dictionary<string, string> target, string languageCode, List<string> warnings)
        {
            var path = Path.Combine(localesDirectory, languageCode + ".json");
            if (!File.Exists(path))
            {
                warnings.Add("No language file was found for " + languageCode + ".");
                return;
            }

            try
            {
                var info = new FileInfo(path);
                if (info.Length > MaximumLanguageFileBytes)
                {
                    warnings.Add("The language file " + languageCode + ".json is too large and was ignored.");
                    return;
                }

                var json = File.ReadAllText(path, Encoding.UTF8);
                var parsed = JsonUtil.Deserialize<Dictionary<string, string>>(json);
                if (parsed == null) return;
                var accepted = 0;
                var rejected = 0;
                foreach (var pair in parsed)
                {
                    if (string.IsNullOrEmpty(pair.Key))
                    {
                        rejected++;
                        continue;
                    }
                    if (pair.Value == null)
                    {
                        rejected++;
                        continue;
                    }
                    target[pair.Key] = pair.Value;
                    accepted++;
                }
                if (rejected > 0)
                {
                    warnings.Add(rejected + " entries in " + languageCode + ".json had no translation and were skipped.");
                }
                if (accepted == 0)
                {
                    warnings.Add("The language file " + languageCode + ".json contained no usable translations.");
                }
            }
            catch (Exception ex)
            {
                warnings.Add("The language file " + languageCode + ".json could not be read: " + ex.Message);
            }
        }

        /// <summary>Translates one English sentence. Missing keys return the English text.</summary>
        public static string T(string english)
        {
            if (string.IsNullOrEmpty(english)) return string.Empty;
            lock (SyncRoot)
            {
                if (Table.Count == 0) return english;
                string translated;
                return Table.TryGetValue(english, out translated) && !string.IsNullOrEmpty(translated) ? translated : english;
            }
        }

        /// <summary>Translates then formats, keeping the English text if the placeholders disagree.</summary>
        public static string T(string english, params object[] args)
        {
            var text = T(english);
            if (args == null || args.Length == 0) return text;
            try
            {
                return string.Format(CultureInfo.CurrentCulture, text, args);
            }
            catch (FormatException)
            {
                return T(english);
            }
        }

        /// <summary>
        /// Translates one control's visible strings in place. Text boxes and combo boxes are skipped
        /// because their Text is user data or an option list the code compares against; only their
        /// accessible names are translated. Safe to call repeatedly: an English string with no
        /// translation is left untouched.
        /// </summary>
        internal static void ApplyToControl(Control control)
        {
            if (control == null) return;

            var skipText = control is TextBoxBase || control is ComboBox || control is ListView || control is TreeView;
            if (!skipText && !string.IsNullOrEmpty(control.Text))
            {
                var english = control.Text;
                var translated = T(english);
                if (!string.Equals(translated, english, StringComparison.Ordinal))
                {
                    control.Text = translated;
                    ContextHelp.RememberEnglish(control, CleanAccelerator(english));
                }
            }

            if (!string.IsNullOrEmpty(control.AccessibleName))
            {
                var english = control.AccessibleName;
                var translated = T(english);
                if (!string.Equals(translated, english, StringComparison.Ordinal))
                {
                    control.AccessibleName = translated;
                    ContextHelp.RememberEnglish(control, CleanAccelerator(english));
                }
            }

            if (!string.IsNullOrEmpty(control.AccessibleDescription))
            {
                var english = control.AccessibleDescription;
                var translated = T(english);
                if (!string.Equals(translated, english, StringComparison.Ordinal)) control.AccessibleDescription = translated;
            }

            var view = control as ListView;
            if (view != null)
            {
                foreach (ColumnHeader column in view.Columns)
                {
                    if (column == null || string.IsNullOrEmpty(column.Text)) continue;
                    var english = column.Text;
                    var translated = T(english);
                    if (!string.Equals(translated, english, StringComparison.Ordinal)) column.Text = translated;
                }
            }

            var strip = control as ToolStrip;
            if (strip != null) ApplyToToolStripItems(strip.Items);
        }

        /// <summary>Translates menu and tool-strip items, which live outside the control tree.</summary>
        internal static void ApplyToToolStripItems(ToolStripItemCollection items)
        {
            if (items == null) return;
            foreach (ToolStripItem item in items)
            {
                if (item == null) continue;
                var english = item.Text;
                if (!string.IsNullOrEmpty(english))
                {
                    var translated = T(english);
                    if (!string.Equals(translated, english, StringComparison.Ordinal)) item.Text = translated;
                }
                var owner = item as ToolStripDropDownItem;
                if (owner != null && owner.HasDropDownItems) ApplyToToolStripItems(owner.DropDownItems);
            }
        }

        /// <summary>Translates a whole form, including its menu strip and every child control.</summary>
        public static void ApplyToForm(Form form)
        {
            if (form == null) return;
            ApplyToControl(form);
        }

        /// <summary>Sets a control's text and remembers the English original for context help.</summary>
        public static string Text(Control control, string english)
        {
            var translated = T(english);
            if (control != null)
            {
                control.Text = translated;
                ContextHelp.RememberEnglish(control, CleanAccelerator(english));
            }
            return translated;
        }

        /// <summary>Sets the accessible name used by screen readers and context help.</summary>
        public static string Name(Control control, string english)
        {
            var translated = T(english);
            if (control != null)
            {
                control.AccessibleName = translated;
                ContextHelp.RememberEnglish(control, CleanAccelerator(english));
            }
            return translated;
        }

        /// <summary>Sets the accessible description, which becomes the F1 help text.</summary>
        public static string Description(Control control, string english)
        {
            var translated = T(english);
            if (control != null)
            {
                control.AccessibleDescription = translated;
            }
            return translated;
        }

        /// <summary>
        /// The context help dictionary is keyed by label text with accelerators and trailing
        /// punctuation removed; remember that exact form so localization cannot break the match.
        /// </summary>
        internal static string CleanAccelerator(string text)
        {
            if (text == null) return string.Empty;
            return text.Replace("&", string.Empty).Trim().TrimEnd('.', ':');
        }
    }
}