using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using Headroom.Core.Script;

namespace Headroom.Core.Providers.Scripted;

/// <summary>
/// Reads human reset descriptions such as "resets Nov 5, 7pm (Asia/Tokyo)" with the clock and local time zone
/// of the script's context (PROFILE.md §6).
/// </summary>
public static partial class ScriptResetParser
{
    private static readonly string[] MonthsShort = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

    private static readonly string[] MonthsLong =
    [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ];

    private static readonly int[] DaysInMonth = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

    [GeneratedRegex(@"\((?<tz>[A-Za-z_]+(?:/[A-Za-z0-9_+\-]+)*)\)\s*\z")]
    private static partial Regex ZoneSuffix();

    [GeneratedRegex(@"^resets?\s*", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex ResetPrefix();

    [GeneratedRegex(@"\s+at\s+|,", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Separators();

    [GeneratedRegex(@"(?<=[0-9])\s*(?<meridiem>am|pm)\b", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Meridiem();

    [GeneratedRegex(@"^(?<h>[0-9]{1,2})(?::(?<m>[0-9]{2}))?(?<a>AM|PM)\z")]
    private static partial Regex Time12();

    [GeneratedRegex(@"^(?<h>[0-9]{1,2}):(?<m>[0-9]{2})\z")]
    private static partial Regex Time24();

    [GeneratedRegex(@"^(?<month>[A-Za-z]+) (?<day>[0-9]{1,2})(?: (?<year>[0-9]{4}))?(?: (?<time>\S+))?\z")]
    private static partial Regex Date();

    public static DateTimeOffset? TryParse(string text, DateTimeOffset now, TimeZoneInfo localZone)
    {
        var value = ResetPrefix().Replace(ScriptText.Trim(text), string.Empty, 1);
        var zone = localZone;
        var suffix = ZoneSuffix().Match(value);
        if (suffix.Success)
        {
            if (TimeZoneInfo.TryFindSystemTimeZoneById(suffix.Groups["tz"].Value, out var found))
            {
                zone = found;
            }

            value = value[..suffix.Index];
        }

        value = Separators().Replace(value, " ");
        // Collapse runs of whitespace into one space and trim.
        var collapsed = new StringBuilder();
        foreach (var c in value)
        {
            if (!ScriptText.IsWhitespace(c))
            {
                collapsed.Append(c);
            }
            else if (collapsed.Length > 0 && collapsed[^1] != ' ')
            {
                collapsed.Append(' ');
            }
        }

        value = collapsed.ToString().TrimEnd(' ');
        value = Meridiem().Replace(value, match => match.Groups["meridiem"].Value.ToUpperInvariant());
        if (value.Length == 0)
        {
            return null;
        }

        var today = TimeZoneInfo.ConvertTime(now, zone);
        try
        {
            // Time only: today at that time in the zone, or tomorrow when that is not after now.
            var clock = Clock12(value);
            if (clock is null && Time24().Match(value) is { Success: true } match24)
            {
                var hour24 = int.Parse(match24.Groups["h"].Value, CultureInfo.InvariantCulture);
                var minute24 = int.Parse(match24.Groups["m"].Value, CultureInfo.InvariantCulture);
                if (hour24 <= 23 && minute24 <= 59)
                {
                    clock = (hour24, minute24);
                }
            }

            if (clock is (var hour, var minute))
            {
                var candidate = WallClock(today.Year, today.Month, today.Day, hour, minute, zone);
                return candidate <= now ? WallClock(today.Year, today.Month, today.Day + 1, hour, minute, zone) : candidate;
            }

            var match = Date().Match(value);
            if (!match.Success)
            {
                return null;
            }

            var name = match.Groups["month"].Value.ToLowerInvariant();
            int month;
            bool longName;
            if (Array.IndexOf(MonthsShort, name) is var shortIndex and >= 0)
            {
                (month, longName) = (shortIndex + 1, false);
            }
            else if (Array.IndexOf(MonthsLong, name) is var longIndex and >= 0)
            {
                (month, longName) = (longIndex + 1, true);
            }
            else
            {
                return null;
            }

            var day = int.Parse(match.Groups["day"].Value, CultureInfo.InvariantCulture);
            var yearGroup = match.Groups["year"];
            // Full month names have no forms with a year (PROFILE.md §6).
            if (longName && yearGroup.Success)
            {
                return null;
            }

            int dateHour = 0, dateMinute = 0;
            if (match.Groups["time"].Success)
            {
                if (Clock12(match.Groups["time"].Value) is not (var h, var m))
                {
                    return null;
                }

                (dateHour, dateMinute) = (h, m);
            }

            var year = yearGroup.Success ? int.Parse(yearGroup.Value, CultureInfo.InvariantCulture) : today.Year;
            var leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
            var limit = month != 2 || !yearGroup.Success || leap ? DaysInMonth[month - 1] : 28;
            if (day < 1 || day > limit || year < 1)
            {
                return null;
            }

            var result = WallClock(year, month, day, dateHour, dateMinute, zone);
            if (!yearGroup.Success && result < now.AddDays(-1))
            {
                result = WallClock(year + 1, month, day, dateHour, dateMinute, zone);
            }

            return result;
        }
        catch (ArgumentOutOfRangeException)
        {
            return null;
        }
    }

    /// <summary><c>h:mma</c> or <c>ha</c> as (hour, minute).</summary>
    private static (int Hour, int Minute)? Clock12(string text)
    {
        var match = Time12().Match(text);
        if (!match.Success)
        {
            return null;
        }

        var hour = int.Parse(match.Groups["h"].Value, CultureInfo.InvariantCulture);
        var minute = match.Groups["m"].Success ? int.Parse(match.Groups["m"].Value, CultureInfo.InvariantCulture) : 0;
        if (hour is < 1 or > 12 || minute > 59)
        {
            return null;
        }

        return (hour % 12 + (match.Groups["a"].Value == "PM" ? 12 : 0), minute);
    }

    /// <summary>A wall-clock time in <paramref name="zone"/>; a day past the end of the month rolls into the next one.</summary>
    private static DateTimeOffset WallClock(int year, int month, int day, int hour, int minute, TimeZoneInfo zone)
    {
        var local = new DateTime(year, month, 1, hour, minute, 0, DateTimeKind.Unspecified).AddDays(day - 1);
        return new DateTimeOffset(local, zone.GetUtcOffset(local));
    }
}
