using System.Globalization;
using System.Text.RegularExpressions;

namespace Headroom.Script;

internal static partial class ScriptNumber
{
    [GeneratedRegex(@"^[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?\z")]
    private static partial Regex Grammar();

    /// <summary>Writes a number the way ECMAScript's Number::toString does.</summary>
    public static string Format(double value)
    {
        if (value == 0)
        {
            return "0";
        }

        if (value < 0)
        {
            return "-" + Format(-value);
        }

        var (digits, n) = ShortestDigits(value);
        var k = digits.Length;
        if (k <= n && n <= 21)
        {
            return digits + new string('0', n - k);
        }

        if (0 < n && n <= 21)
        {
            return digits[..n] + "." + digits[n..];
        }

        if (-6 < n && n <= 0)
        {
            return "0." + new string('0', -n) + digits;
        }

        var sign = n - 1 >= 0 ? "+" : "-";
        var mantissa = k == 1 ? digits : digits[..1] + "." + digits[1..];
        return mantissa + "e" + sign + Math.Abs(n - 1).ToString(CultureInfo.InvariantCulture);
    }

    /// <summary>The significant digits d1…dk and the exponent n such that value = 0.d1…dk × 10^n.</summary>
    private static (string Digits, int Exponent) ShortestDigits(double value)
    {
        // "R" is the shortest representation that round-trips.
        var text = value.ToString("R", CultureInfo.InvariantCulture);
        var mantissa = text;
        var exponent = 0;
        var e = text.IndexOfAny(['e', 'E']);
        if (e >= 0)
        {
            mantissa = text[..e];
            exponent = int.Parse(text[(e + 1)..], NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture);
        }

        var dot = mantissa.IndexOf('.');
        var integerPart = dot >= 0 ? mantissa[..dot] : mantissa;
        var fractionPart = dot >= 0 ? mantissa[(dot + 1)..] : string.Empty;
        var digits = integerPart + fractionPart;
        var point = integerPart.Length + exponent;
        var leading = 0;
        while (leading < digits.Length - 1 && digits[leading] == '0')
        {
            leading++;
        }

        digits = digits[leading..];
        point -= leading;
        digits = digits.TrimEnd('0');
        return (digits.Length == 0 ? "0" : digits, point);
    }

    /// <summary>Parses the number grammar of SPEC §2 after trimming whitespace.</summary>
    public static double? Parse(string text)
    {
        var trimmed = ScriptText.Trim(text);
        if (!Grammar().IsMatch(trimmed) ||
            !double.TryParse(trimmed, NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ||
            !double.IsFinite(value))
        {
            return null;
        }

        return value == 0 ? 0.0 : value;
    }
}
