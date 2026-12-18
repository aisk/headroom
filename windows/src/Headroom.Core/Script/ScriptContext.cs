using System.Globalization;
using System.Text.RegularExpressions;

namespace Headroom.Core.Script;

/// <summary>The implementation of a built-in or host function.</summary>
public delegate object? ScriptImplementation(ScriptCall call);

/// <summary>
/// The context of one call from the host (SPEC §6.3): clock, local time zone, log, the implementations of
/// effectful host functions and cancellation.
/// </summary>
public sealed class ScriptContext
{
    public IReadOnlyDictionary<string, ScriptImplementation> Functions { get; init; } = new Dictionary<string, ScriptImplementation>();

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;

    public TimeZoneInfo TimeZone { get; init; } = TimeZoneInfo.Local;

    public Action<string>? Log { get; init; }

    public CancellationToken CancellationToken { get; init; }
}

/// <summary>
/// Timestamps in the <c>YYYY-MM-DDTHH:MM:SSZ</c> form of SPEC §5.5, in the proleptic Gregorian calendar, as
/// seconds since the Unix epoch.
/// </summary>
public static partial class ScriptTime
{
    /// <summary>0001-01-01T00:00:00Z and 9999-12-31T23:59:59Z: the times <see cref="Format(double)"/> can write.</summary>
    private const double Earliest = -62_135_596_800;
    private const double Latest = 253_402_300_799;

    [GeneratedRegex(@"^([0-9]{4})-([0-9]{2})-([0-9]{2})(?:[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(Z|z|[+-][0-9]{2}:?[0-9]{2})?)?\z")]
    private static partial Regex IsoPattern();

    /// <summary>Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's days_from_civil).</summary>
    public static long Days(long year, int month, int day)
    {
        var y = month <= 2 ? year - 1 : year;
        var era = (y >= 0 ? y : y - 399) / 400;
        var yoe = y - era * 400;
        var doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
        var doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146_097 + doe - 719_468;
    }

    /// <summary>The proleptic Gregorian date of a day since 1970-01-01 (civil_from_days).</summary>
    public static (long Year, int Month, int Day) Civil(long days)
    {
        var z = days + 719_468;
        var era = (z >= 0 ? z : z - 146_096) / 146_097;
        var doe = z - era * 146_097;
        var yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365;
        var doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        var mp = (5 * doy + 2) / 153;
        var day = (int)(doy - (153 * mp + 2) / 5 + 1);
        var month = (int)(mp < 10 ? mp + 3 : mp - 9);
        return (yoe + era * 400 + (month <= 2 ? 1 : 0), month, day);
    }

    private static int DaysInMonth(long year, int month) => month switch
    {
        2 => year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) ? 29 : 28,
        4 or 6 or 9 or 11 => 30,
        _ => 31,
    };

    public static string Format(DateTimeOffset time) => Format(time.ToUnixTimeMilliseconds() / 1000.0);

    /// <summary><c>YYYY-MM-DDTHH:MM:SSZ</c>, truncated to whole seconds.</summary>
    public static string Format(double secondsSinceEpoch)
    {
        var seconds = (long)Math.Floor(secondsSinceEpoch);
        var dayNumber = seconds >= 0 ? seconds / 86_400 : -((-seconds + 86_399) / 86_400);
        var time = seconds - dayNumber * 86_400;
        var (year, month, day) = Civil(dayNumber);
        return string.Create(CultureInfo.InvariantCulture,
            $"{year:0000}-{month:00}-{day:00}T{time / 3600:00}:{time / 60 % 60:00}:{time % 60:00}Z");
    }

    /// <summary>Reads <c>YYYY-MM-DDTHH:MM:SSZ</c> strings produced by <see cref="Format(double)"/>.</summary>
    public static DateTimeOffset? ParseFormatted(string text) =>
        ParseTime(text) is { } seconds ? DateTimeOffset.UnixEpoch.AddSeconds(Math.Floor(seconds)) : null;

    /// <summary><c>parse-time</c> (SPEC §5.5): seconds since the epoch, or null.</summary>
    public static double? ParseTime(object? value)
    {
        if (ReadTime(value) is not { } seconds || !double.IsFinite(seconds))
        {
            return null;
        }

        var whole = Math.Floor(seconds);
        return whole is >= Earliest and <= Latest ? seconds : null;
    }

    private static double? ReadTime(object? value)
    {
        switch (value)
        {
            case double seconds:
                return seconds;
            case string raw:
                var text = ScriptText.Trim(raw);
                if (ScriptNumber.Parse(text) is { } number)
                {
                    return number;
                }

                var match = IsoPattern().Match(text);
                if (!match.Success)
                {
                    return null;
                }

                int Group(int index, int fallback = 0) =>
                    match.Groups[index].Success ? int.Parse(match.Groups[index].Value, CultureInfo.InvariantCulture) : fallback;

                int year = Group(1), month = Group(2), day = Group(3);
                int hour = Group(4), minute = Group(5), second = Group(6);
                if (year < 1 || month is < 1 or > 12 || day < 1 || day > DaysInMonth(year, month) ||
                    hour >= 24 || minute >= 60 || second >= 60)
                {
                    return null;
                }

                long offset = 0;
                if (match.Groups[8].Success && match.Groups[8].Value is not ("Z" or "z"))
                {
                    var zone = match.Groups[8].Value;
                    var digits = zone[1..].Replace(":", string.Empty, StringComparison.Ordinal);
                    var hours = int.Parse(digits[..2], CultureInfo.InvariantCulture);
                    var minutes = int.Parse(digits[^2..], CultureInfo.InvariantCulture);
                    offset = (hours * 3600 + minutes * 60) * (zone[0] == '-' ? -1 : 1);
                }

                var local = Days(year, month, day) * 86_400 + hour * 3600 + minute * 60 + second;
                return local - offset;
            default:
                return null;
        }
    }
}
