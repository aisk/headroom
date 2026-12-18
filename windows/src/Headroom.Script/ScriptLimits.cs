namespace Headroom.Script;

/// <summary>The limits of SPEC §7.</summary>
internal static class ScriptLimits
{
    public const int MaxDepth = 256;
    public const int MaxSteps = 1_000_000;
    public const int MaxItems = 1_000_000;
    public const int MaxScalars = 8_388_608;

    /// <summary>Checks a list's length before it is built.</summary>
    public static void CheckItems(long count)
    {
        if (count > MaxItems)
        {
            throw ScriptError.Script($"a list has more than {MaxItems} items");
        }
    }

    /// <summary>Checks a string's length before it is built.</summary>
    public static void CheckScalars(long count)
    {
        if (count > MaxScalars)
        {
            throw ScriptError.Script($"a string has more than {MaxScalars} characters");
        }
    }

    /// <summary>Joins strings after checking the length of the result.</summary>
    public static string Joined(IReadOnlyList<string> parts, string separator = "")
    {
        var separators = (long)separator.Length * Math.Max(parts.Count - 1, 0);
        var length = parts.Aggregate(separators, (total, part) => total + part.Length);
        if (length > MaxScalars)
        {
            // UTF-16 counts surrogate pairs twice; count scalars only when it matters.
            CheckScalars(parts.Aggregate((long)ScriptText.ScalarCount(separator) * Math.Max(parts.Count - 1, 0),
                (total, part) => total + ScriptText.ScalarCount(part)));
        }

        return string.Join(separator, parts);
    }

    /// <summary>Rejects function results over the collection and string limits.</summary>
    public static object? Check(object? value)
    {
        switch (value)
        {
            case IReadOnlyList<object?> list when list.Count > MaxItems:
                throw ScriptError.Script($"a list has more than {MaxItems} items");
            case ScriptMap map when map.Count > MaxItems:
                throw ScriptError.Script($"a map has more than {MaxItems} items");
            case string text when text.Length > MaxScalars && ScriptText.ScalarCount(text) > MaxScalars:
                throw ScriptError.Script($"a string has more than {MaxScalars} characters");
            default:
                return value;
        }
    }
}
