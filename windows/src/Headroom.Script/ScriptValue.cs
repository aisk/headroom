namespace Headroom.Script;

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
