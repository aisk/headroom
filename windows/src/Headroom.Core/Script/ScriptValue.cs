using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Headroom.Core.Script;

/// <summary>An error raised while running a script (SPEC §3.5).</summary>
public sealed class ScriptError(string kind, string message) : Exception(message)
{
    private string _message = message;

    public string Kind { get; } = kind;

    public override string Message => _message;

    /// <summary>Whether <see cref="Message"/> already carries a <c>file:line:</c> prefix.</summary>
    internal bool Located { get; private set; }

    internal static ScriptError Script(string message) => new("script", message);

    internal void Locate(string location)
    {
        _message = $"{location}: {_message}";
        Located = true;
    }

    public override string ToString() => $"{Kind}: {Message}";
}

/// <summary>An insertion-ordered map with string keys. Maps handed to scripts are never changed.</summary>
public sealed class ScriptMap
{
    private readonly List<string> _keys;
    private readonly Dictionary<string, object?> _values;

    public ScriptMap()
    {
        _keys = [];
        _values = new Dictionary<string, object?>(StringComparer.Ordinal);
    }

    public ScriptMap(IEnumerable<KeyValuePair<string, object?>> entries)
        : this()
    {
        foreach (var (key, value) in entries)
        {
            Set(key, value);
        }
    }

    private ScriptMap(ScriptMap other)
    {
        _keys = [.. other._keys];
        _values = new Dictionary<string, object?>(other._values, StringComparer.Ordinal);
    }

    public int Count => _keys.Count;

    public IReadOnlyList<string> Keys => _keys;

    public IEnumerable<KeyValuePair<string, object?>> Entries => _keys.Select(key => KeyValuePair.Create(key, _values[key]));

    /// <summary>The value of <paramref name="key"/>, or null when it is missing.</summary>
    public object? this[string key] => _values.GetValueOrDefault(key);

    public bool ContainsKey(string key) => _values.ContainsKey(key);

    public bool TryGetValue(string key, out object? value) => _values.TryGetValue(key, out value);

    /// <summary>A copy with <paramref name="key"/> set; an existing key keeps its position.</summary>
    public ScriptMap With(string key, object? value)
    {
        var copy = new ScriptMap(this);
        copy.Set(key, value);
        return copy;
    }

    /// <summary>A copy without <paramref name="key"/>.</summary>
    public ScriptMap Without(string key)
    {
        var copy = new ScriptMap(this);
        if (copy._values.Remove(key))
        {
            copy._keys.Remove(key);
        }

        return copy;
    }

    /// <summary>Only for maps that are still being built.</summary>
    internal void Set(string key, object? value)
    {
        if (!_values.ContainsKey(key))
        {
            _keys.Add(key);
        }

        _values[key] = value;
    }
}

/// <summary>A closure or a built-in function. Functions compare by identity.</summary>
public sealed class ScriptFunction
{
    internal ScriptFunction(string name, ScriptBuiltin builtin)
    {
        Name = name;
        Builtin = builtin;
    }

    internal ScriptFunction(string name, string[] parameters, IReadOnlyList<object> body, ScriptEnv env)
    {
        Name = name;
        Parameters = parameters;
        Body = body;
        Env = env;
    }

    public string Name { get; }

    internal ScriptBuiltin? Builtin { get; }

    internal string[]? Parameters { get; }

    internal IReadOnlyList<object>? Body { get; }

    internal ScriptEnv? Env { get; }
}

/// <summary>
/// Script values are plain .NET objects: null, <see cref="bool"/>, <see cref="double"/>, <see cref="string"/>,
/// <see cref="IReadOnlyList{T}"/> of values, <see cref="ScriptMap"/> and <see cref="ScriptFunction"/> (SPEC §2).
/// </summary>
public static class ScriptValue
{
    public static string TypeName(object? value) => value switch
    {
        null => "null",
        bool => "bool",
        double => "number",
        string => "string",
        IReadOnlyList<object?> => "list",
        ScriptMap => "map",
        ScriptFunction => "fn",
        _ => value.GetType().Name,
    };

    public static bool IsTruthy(object? value) => value is not (null or false);

    /// <summary>A number result; NaN and infinities never escape (SPEC §2).</summary>
    internal static object CheckedNumber(double value)
    {
        if (!double.IsFinite(value))
        {
            throw ScriptError.Script("arithmetic produced a non-finite number");
        }

        return value == 0 ? 0.0 : value;
    }

    /// <summary>Equality as defined in SPEC §2.</summary>
    public static bool AreEqual(object? a, object? b)
    {
        switch (a, b)
        {
            case (null, null):
                return true;
            case (bool x, bool y):
                return x == y;
            case (double x, double y):
                return x == y;
            case (string x, string y):
                return string.Equals(x, y, StringComparison.Ordinal);
            case (IReadOnlyList<object?> x, IReadOnlyList<object?> y):
                if (x.Count != y.Count)
                {
                    return false;
                }

                for (var i = 0; i < x.Count; i++)
                {
                    if (!AreEqual(x[i], y[i]))
                    {
                        return false;
                    }
                }

                return true;
            case (ScriptMap x, ScriptMap y):
                return x.Count == y.Count && x.Entries.All(entry => y.TryGetValue(entry.Key, out var other) && AreEqual(entry.Value, other));
            case (ScriptFunction x, ScriptFunction y):
                return ReferenceEquals(x, y);
            default:
                return false;
        }
    }

    /// <summary>The text form used by <c>str</c>, <c>join</c>, <c>fail</c> and <c>log</c> (SPEC §2).</summary>
    public static string TextForm(object? value) => value switch
    {
        null => string.Empty,
        bool b => b ? "true" : "false",
        double d => ScriptNumber.Format(d),
        string s => s,
        _ => throw ScriptError.Script($"a {TypeName(value)} has no text form; use to-json"),
    };
}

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

/// <summary>
/// String helpers that work on Unicode scalar values (SPEC §2). .NET strings are UTF-16; scripts only see
/// valid ones, so code-unit operations that never split a surrogate pair agree with scalar ones.
/// </summary>
internal static class ScriptText
{
    /// <summary>.NET's white space is exactly Unicode's White_Space property.</summary>
    public static bool IsWhitespace(char c) => char.IsWhiteSpace(c);

    public static string Trim(string text, bool leading = true, bool trailing = true)
    {
        var start = 0;
        var end = text.Length;
        if (leading)
        {
            while (start < end && IsWhitespace(text[start]))
            {
                start++;
            }
        }

        if (trailing)
        {
            while (end > start && IsWhitespace(text[end - 1]))
            {
                end--;
            }
        }

        return text[start..end];
    }

    /// <summary>The number of scalars in the first <paramref name="utf16Length"/> code units of <paramref name="text"/>.</summary>
    public static int ScalarCount(string text, int utf16Length = -1)
    {
        var end = utf16Length < 0 ? text.Length : utf16Length;
        var count = 0;
        for (var i = 0; i < end; i++)
        {
            if (char.IsHighSurrogate(text[i]) && i + 1 < text.Length && char.IsLowSurrogate(text[i + 1]))
            {
                i++;
            }

            count++;
        }

        return count;
    }

    public static int[] Scalars(string text)
    {
        var scalars = new List<int>(text.Length);
        foreach (var rune in text.EnumerateRunes())
        {
            scalars.Add(rune.Value);
        }

        return [.. scalars];
    }

    public static string FromScalars(ReadOnlySpan<int> scalars)
    {
        var builder = new StringBuilder(scalars.Length);
        foreach (var scalar in scalars)
        {
            builder.Append(new Rune(scalar).ToString());
        }

        return builder.ToString();
    }

    /// <summary>Compares by scalar values (UTF-16 code unit order differs above U+E000).</summary>
    public static int CompareScalars(string a, string b)
    {
        var length = Math.Min(a.Length, b.Length);
        for (var i = 0; i < length; i++)
        {
            if (a[i] != b[i])
            {
                return Fixup(a[i]).CompareTo(Fixup(b[i]));
            }
        }

        return a.Length.CompareTo(b.Length);

        static int Fixup(char c) => c >= 0xD800 ? (c >= 0xE000 ? c - 0x800 : c + 0x2000) : c;
    }

    public static char AsciiLower(char c) => c is >= 'A' and <= 'Z' ? (char)(c + 32) : c;

    public static char AsciiUpper(char c) => c is >= 'a' and <= 'z' ? (char)(c - 32) : c;

    public static string AsciiLower(string text) => string.Create(text.Length, text, (span, source) =>
    {
        for (var i = 0; i < source.Length; i++)
        {
            span[i] = AsciiLower(source[i]);
        }
    });

    public static string AsciiUpper(string text) => string.Create(text.Length, text, (span, source) =>
    {
        for (var i = 0; i < source.Length; i++)
        {
            span[i] = AsciiUpper(source[i]);
        }
    });

    /// <summary>
    /// The UTF-16 index of the first occurrence of <paramref name="needle"/> at or after <paramref name="start"/>,
    /// or -1. Knuth–Morris–Pratt, so the time is linear in both lengths.
    /// </summary>
    public static int IndexOf(string haystack, string needle, int start = 0, bool ignoreCase = false)
    {
        if (needle.Length == 0)
        {
            return start <= haystack.Length ? start : -1;
        }

        var pattern = ignoreCase ? AsciiLower(needle) : needle;
        var failure = new int[pattern.Length];
        var k = 0;
        for (var i = 1; i < pattern.Length; i++)
        {
            while (k > 0 && pattern[i] != pattern[k])
            {
                k = failure[k - 1];
            }

            if (pattern[i] == pattern[k])
            {
                k++;
            }

            failure[i] = k;
        }

        k = 0;
        for (var i = Math.Max(start, 0); i < haystack.Length; i++)
        {
            var c = ignoreCase ? AsciiLower(haystack[i]) : haystack[i];
            while (k > 0 && c != pattern[k])
            {
                k = failure[k - 1];
            }

            if (c == pattern[k])
            {
                k++;
                if (k == pattern.Length)
                {
                    return i - k + 1;
                }
            }
        }

        return -1;
    }

    /// <summary>The UTF-16 index of the last occurrence of <paramref name="needle"/>, or -1.</summary>
    public static int LastIndexOf(string haystack, string needle)
    {
        if (needle.Length > haystack.Length)
        {
            return -1;
        }

        var index = IndexOf(Reverse(haystack), Reverse(needle));
        return index < 0 ? -1 : haystack.Length - needle.Length - index;

        static string Reverse(string text)
        {
            var chars = text.ToCharArray();
            Array.Reverse(chars);
            return new string(chars);
        }
    }
}
