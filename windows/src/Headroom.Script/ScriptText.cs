using System.Text;

namespace Headroom.Script;

/// <summary>
/// String helpers that work on Unicode scalar values (SPEC §2). .NET strings are UTF-16; scripts only see
/// valid ones, so code-unit operations that never split a surrogate pair agree with scalar ones. Hosts use them
/// to read text the way scripts do.
/// </summary>
public static class ScriptText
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
