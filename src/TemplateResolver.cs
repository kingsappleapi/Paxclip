using System;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

namespace Clipman
{
    internal static class TemplateResolver
    {
        private static readonly Regex VariablePattern = new Regex(@"\{\{([A-Za-z0-9_]+)\}\}", RegexOptions.Compiled);

        public sealed class TemplateItem
        {
            public string Name { get; private set; }
            public string Text { get; private set; }

            public TemplateItem(string name, string text)
            {
                Name = name ?? string.Empty;
                Text = text ?? string.Empty;
            }

            public override string ToString()
            {
                return Name;
            }
        }

        public static readonly TemplateItem[] Presets =
        {
            new TemplateItem(Localization.T("Date, year/month/day"), "{{year_full}}/{{month_num_padded}}/{{day_of_month_padded}}"),
            new TemplateItem(Localization.T("Date, day short-month year"), "{{day_of_month_padded}} {{month_name_short}} {{year_full}}"),
            new TemplateItem(Localization.T("Date, short-month day, year"), "{{month_name_short}} {{day_of_month_padded}}, {{year_full}}"),
            new TemplateItem(Localization.T("Today sentence"), Localization.T("Today is {{day_name_full}}, {{month_name_full}} {{day_of_month}}, {{year_full}}")),
            new TemplateItem(Localization.T("Operating system version"), Localization.T("{{os_name}} version {{os_version}}"))
        };

        public static readonly TemplateItem[] Variables =
        {
            new TemplateItem(Localization.T("Year, four digits"), "{{year_full}}"),
            new TemplateItem(Localization.T("Year, two digits"), "{{year_short}}"),
            new TemplateItem(Localization.T("Month name"), "{{month_name_full}}"),
            new TemplateItem(Localization.T("Month name, short"), "{{month_name_short}}"),
            new TemplateItem(Localization.T("Month number"), "{{month_num}}"),
            new TemplateItem(Localization.T("Month number, two digits"), "{{month_num_padded}}"),
            new TemplateItem(Localization.T("Day of month"), "{{day_of_month}}"),
            new TemplateItem(Localization.T("Day of month, two digits"), "{{day_of_month_padded}}"),
            new TemplateItem(Localization.T("Day name"), "{{day_name_full}}"),
            new TemplateItem(Localization.T("Day name, short"), "{{day_name_short}}"),
            new TemplateItem(Localization.T("Hour, 24-hour clock"), "{{hour_24}}"),
            new TemplateItem(Localization.T("Hour, 24-hour clock, two digits"), "{{hour_24_padded}}"),
            new TemplateItem(Localization.T("Hour, 12-hour clock"), "{{hour_12}}"),
            new TemplateItem(Localization.T("Hour, 12-hour clock, two digits"), "{{hour_12_padded}}"),
            new TemplateItem(Localization.T("Minute"), "{{minute}}"),
            new TemplateItem(Localization.T("Minute, two digits"), "{{minute_padded}}"),
            new TemplateItem(Localization.T("Second"), "{{second}}"),
            new TemplateItem(Localization.T("Second, two digits"), "{{second_padded}}"),
            new TemplateItem(Localization.T("UTC offset"), "{{utc_offset}}"),
            new TemplateItem(Localization.T("Time zone"), "{{time_zone}}"),
            new TemplateItem(Localization.T("Time zone, short"), "{{time_zone_short}}"),
            new TemplateItem(Localization.T("Operating system name"), "{{os_name}}"),
            new TemplateItem(Localization.T("Operating system version"), "{{os_version}}"),
            new TemplateItem(Localization.T("User name"), "{{username}}")
        };

        public static readonly string VariableReferenceText =
            Localization.T("Template variables are resolved only when the entry is copied or pasted.\r\n\r\n") +
            Localization.T("Presets:\r\n") +
            string.Join("\r\n", Presets.Select(p => p.Name + " - " + p.Text).ToArray()) +
            "\r\n\r\n" +
            Localization.T("Date and time:\r\n") +
            Localization.T("{{year_full}} - four-digit year\r\n") +
            Localization.T("{{year_short}} - two-digit year\r\n") +
            Localization.T("{{month_name}} - full month name\r\n") +
            Localization.T("{{month_name_full}} - full month name\r\n") +
            Localization.T("{{month_name_short}} - short month name\r\n") +
            Localization.T("{{month_num}} - month number\r\n") +
            Localization.T("{{month_num_padded}} - two-digit month number\r\n") +
            Localization.T("{{day_of_month}} - day of month\r\n") +
            Localization.T("{{day_of_month_padded}} - two-digit day of month\r\n") +
            Localization.T("{{day_name_full}} - full day name\r\n") +
            Localization.T("{{day_name_short}} - short day name\r\n") +
            Localization.T("{{hour_24}} - 24-hour clock hour\r\n") +
            Localization.T("{{hour_24_padded}} - two-digit 24-hour clock hour\r\n") +
            Localization.T("{{hour_12}} - 12-hour clock hour\r\n") +
            Localization.T("{{hour_12_padded}} - two-digit 12-hour clock hour\r\n") +
            Localization.T("{{minute}} - minute\r\n") +
            Localization.T("{{minute_padded}} - two-digit minute\r\n") +
            Localization.T("{{second}} - second\r\n") +
            Localization.T("{{second_padded}} - two-digit second\r\n") +
            Localization.T("{{utc_offset}} - local UTC offset\r\n") +
            Localization.T("{{time_zone}} - local time zone name\r\n") +
            Localization.T("{{time_zone_short}} - local time zone abbreviation\r\n\r\n") +
            Localization.T("System:\r\n") +
            Localization.T("{{os_name}} - operating system name\r\n") +
            Localization.T("{{os_version}} - operating system version\r\n") +
            Localization.T("{{username}} - current user name\r\n\r\n") +
            Localization.T("Examples:\r\n") +
            "{{year_full}}-{{month_num_padded}}-{{day_of_month_padded}}\r\n" +
            Localization.T("Today is {{day_name_full}}, {{month_name_full}} {{day_of_month}}, {{year_full}}\r\n") +
            Localization.T("{{os_name}} version {{os_version}}");

        public static string Resolve(string text)
        {
            if (string.IsNullOrEmpty(text)) return string.Empty;
            var now = DateTime.Now;
            var culture = CultureInfo.CurrentCulture;
            return VariablePattern.Replace(text, match =>
            {
                var name = match.Groups[1].Value;
                var value = ResolveVariable(name, now, culture);
                return value == null ? match.Value : value;
            });
        }

        private static string ResolveVariable(string name, DateTime now, CultureInfo culture)
        {
            switch ((name ?? string.Empty).Trim().ToLowerInvariant())
            {
                case "year_full": return now.ToString("yyyy", culture);
                case "year_short": return now.ToString("yy", culture);
                case "month_name":
                case "month_name_full": return culture.DateTimeFormat.GetMonthName(now.Month);
                case "month_name_short": return culture.DateTimeFormat.GetAbbreviatedMonthName(now.Month);
                case "month_num": return now.Month.ToString(culture);
                case "month_num_padded": return now.Month.ToString("00", culture);
                case "day_of_month": return now.Day.ToString(culture);
                case "day_of_month_padded": return now.Day.ToString("00", culture);
                case "day_name_full": return culture.DateTimeFormat.GetDayName(now.DayOfWeek);
                case "day_name_short": return culture.DateTimeFormat.GetAbbreviatedDayName(now.DayOfWeek);
                case "hour_24": return now.Hour.ToString(culture);
                case "hour_24_padded": return now.Hour.ToString("00", culture);
                case "hour_12": return ToTwelveHour(now.Hour).ToString(culture);
                case "hour_12_padded": return ToTwelveHour(now.Hour).ToString("00", culture);
                case "minute": return now.Minute.ToString(culture);
                case "minute_padded": return now.Minute.ToString("00", culture);
                case "second": return now.Second.ToString(culture);
                case "second_padded": return now.Second.ToString("00", culture);
                case "utc_offset": return UtcOffsetText(TimeZoneInfo.Local.GetUtcOffset(now));
                case "time_zone": return TimeZoneName(now);
                case "time_zone_short": return TimeZoneShortName(TimeZoneName(now));
                case "os_name": return "Windows";
                case "os_version": return Environment.OSVersion.VersionString;
                case "username": return Environment.UserName;
                default: return null;
            }
        }

        private static int ToTwelveHour(int hour)
        {
            var value = hour % 12;
            return value == 0 ? 12 : value;
        }

        private static string UtcOffsetText(TimeSpan offset)
        {
            var sign = offset < TimeSpan.Zero ? "-" : "+";
            offset = offset.Duration();
            return sign + ((int)offset.TotalHours).ToString(CultureInfo.InvariantCulture) + ":" + offset.Minutes.ToString("00", CultureInfo.InvariantCulture);
        }

        private static string TimeZoneName(DateTime now)
        {
            return TimeZoneInfo.Local.IsDaylightSavingTime(now)
                ? TimeZoneInfo.Local.DaylightName
                : TimeZoneInfo.Local.StandardName;
        }

        private static string TimeZoneShortName(string name)
        {
            if (string.IsNullOrWhiteSpace(name)) return string.Empty;
            var letters = name
                .Split(new[] { ' ', '-', '_' }, StringSplitOptions.RemoveEmptyEntries)
                .Where(part => part.Length > 0)
                .Select(part => char.ToUpperInvariant(part[0]))
                .ToArray();
            return letters.Length == 0 ? name : new string(letters);
        }
    }
}
