using System.Collections.Concurrent;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace Headroom.Core.Script;

/// <summary>The built-in functions (SPEC §5).</summary>
internal static partial class ScriptBuiltins
{
    public static readonly TimeSpan RegexTimeLimit = TimeSpan.FromSeconds(2);

    private static readonly string[] RegexOptionNames = ["pattern", "ignore-case", "multiline", "dotall"];
    private static readonly ConcurrentDictionary<(string Pattern, RegexOptions Options), CompiledRegex> RegexCache = new();

    [GeneratedRegex(@"\x1B\[[0-?]*[ -/]*[@-~]|\x1B\][^\x07\x1B]*(?:\x07|\x1B\\)|\x1B[@-Z\\-_]")]
    private static partial Regex AnsiEscape();

    private sealed record CompiledRegex(Regex Regex, string[] Groups);

    public static Dictionary<string, ScriptBuiltin> StandardLibrary()
    {
        var table = new Dictionary<string, ScriptBuiltin>(StringComparer.Ordinal);
        Values(table);
        Collections(table);
        Strings(table);
        Regexes(table);
        Time(table);
        return table;
    }

    private static void Define(
        Dictionary<string, ScriptBuiltin> table, string name, int minArgs, int? maxArgs, ScriptImplementation run, string[]? attributes = null)
    {
        table[name] = new ScriptBuiltin(name, minArgs, maxArgs, attributes ?? [], Effectful: false, run);
    }

    // Time and logging

    private static void Time(Dictionary<string, ScriptBuiltin> t)
    {
        Define(t, "now", 0, 0, call => ScriptTime.Format(call.Context?.Now() ?? DateTimeOffset.UtcNow));
        Define(t, "parse-time", 1, 1, call => ScriptTime.ParseTime(call.Args[0]) is { } seconds ? ScriptTime.Format(seconds) : null);
        Define(t, "log", 0, null, call =>
        {
            if (call.Context?.Log is { } log)
            {
                log(string.Concat(call.Args.Select(ScriptValue.TextForm)));
            }

            return null;
        });
    }

    // Values and numbers

    private static void Values(Dictionary<string, ScriptBuiltin> t)
    {
        Define(t, "eq", 2, 2, call => ScriptValue.AreEqual(call.Args[0], call.Args[1]));
        Define(t, "ne", 2, 2, call => !ScriptValue.AreEqual(call.Args[0], call.Args[1]));
        Define(t, "lt", 2, 2, call => Compare(call) < 0);
        Define(t, "le", 2, 2, call => Compare(call) <= 0);
        Define(t, "gt", 2, 2, call => Compare(call) > 0);
        Define(t, "ge", 2, 2, call => Compare(call) >= 0);
        Define(t, "not", 1, 1, call => !ScriptValue.IsTruthy(call.Args[0]));

        Define(t, "add", 2, 2, call => ScriptValue.CheckedNumber(call.Number(0) + call.Number(1)));
        Define(t, "sub", 2, 2, call => ScriptValue.CheckedNumber(call.Number(0) - call.Number(1)));
        Define(t, "mul", 2, 2, call => ScriptValue.CheckedNumber(call.Number(0) * call.Number(1)));
        Define(t, "div", 2, 2, call =>
        {
            var divisor = call.Number(1);
            return divisor == 0 ? throw ScriptError.Script("division by zero") : ScriptValue.CheckedNumber(call.Number(0) / divisor);
        });
        Define(t, "mod", 2, 2, call =>
        {
            var divisor = call.Number(1);
            // C#'s % on doubles is fmod: the result has the sign of the dividend.
            return divisor == 0 ? throw ScriptError.Script("division by zero") : ScriptValue.CheckedNumber(call.Number(0) % divisor);
        });
        Define(t, "min", 1, null, call =>
        {
            var result = call.Number(0);
            for (var i = 1; i < call.Args.Count; i++)
            {
                result = Math.Min(result, call.Number(i));
            }

            return ScriptValue.CheckedNumber(result);
        });
        Define(t, "max", 1, null, call =>
        {
            var result = call.Number(0);
            for (var i = 1; i < call.Args.Count; i++)
            {
                result = Math.Max(result, call.Number(i));
            }

            return ScriptValue.CheckedNumber(result);
        });
        Define(t, "abs", 1, 1, call => ScriptValue.CheckedNumber(Math.Abs(call.Number(0))));
        Define(t, "floor", 1, 1, call => ScriptValue.CheckedNumber(Math.Floor(call.Number(0))));
        Define(t, "ceil", 1, 1, call => ScriptValue.CheckedNumber(Math.Ceiling(call.Number(0))));
        Define(t, "round", 1, 1, call => ScriptValue.CheckedNumber(Math.Round(call.Number(0), MidpointRounding.AwayFromZero)));
        Define(t, "clamp", 3, 3, call => ScriptValue.CheckedNumber(Math.Min(Math.Max(call.Number(0), call.Number(1)), call.Number(2))));
        Define(t, "is-integer", 1, 1, call => call.Args[0] is double value && Math.Truncate(value) == value);
        Define(t, "is-null", 1, 1, call => call.Args[0] is null);
        Define(t, "is-bool", 1, 1, call => call.Args[0] is bool);
        Define(t, "is-number", 1, 1, call => call.Args[0] is double);
        Define(t, "is-string", 1, 1, call => call.Args[0] is string);
        Define(t, "is-list", 1, 1, call => call.Args[0] is IReadOnlyList<object?>);
        Define(t, "is-map", 1, 1, call => call.Args[0] is ScriptMap);
        Define(t, "is-fn", 1, 1, call => call.Args[0] is ScriptFunction);
    }

    private static int Compare(ScriptCall call) => (call.Args[0], call.Args[1]) switch
    {
        (double a, double b) => a.CompareTo(b),
        (string a, string b) => Math.Sign(ScriptText.CompareScalars(a, b)),
        _ => throw ScriptError.Script($"<{call.Element.Name}> compares two numbers or two strings"),
    };

    // Collections

    private static void Collections(Dictionary<string, ScriptBuiltin> t)
    {
        Define(t, "len", 1, 1, call => call.Args[0] switch
        {
            string s => (double)ScriptText.ScalarCount(s),
            IReadOnlyList<object?> l => (double)l.Count,
            ScriptMap m => (double)m.Count,
            _ => throw call.TypeError(0, "string, list or map"),
        });
        Define(t, "at", 2, 2, call => (call.Args[0], call.Args[1]) switch
        {
            (ScriptMap map, string key) => map[key],
            (IReadOnlyList<object?> list, double index) when Math.Truncate(index) == index && index >= 0 && index < list.Count => list[(int)index],
            _ => null,
        });
        Define(t, "put", 3, 3, call => call.Map(0).With(call.String(1), call.Args[2]));
        Define(t, "has-key", 2, 2, call => call.Map(0).ContainsKey(call.String(1)));
        Define(t, "remove", 2, 2, call => call.Map(0).Without(call.String(1)));
        Define(t, "keys", 1, 1, call => call.Map(0).Keys.Select(key => (object?)key).ToArray());
        Define(t, "values", 1, 1, call => call.Map(0).Entries.Select(entry => entry.Value).ToArray());
        Define(t, "merge", 0, null, call =>
        {
            var result = new ScriptMap();
            for (var i = 0; i < call.Args.Count; i++)
            {
                foreach (var (key, value) in call.Map(i).Entries)
                {
                    result.Set(key, value);
                }
            }

            return result;
        });
        Define(t, "append", 2, 2, call => (object?[])[.. call.List(0), call.Args[1]]);
        // Results are measured before they are built, so a size limit is hit before the memory is spent (SPEC §7).
        Define(t, "concat", 0, null, call =>
        {
            var lists = Enumerable.Range(0, call.Args.Count).Select(call.List).ToArray();
            ScriptLimits.CheckItems(lists.Sum(list => (long)list.Count));
            return lists.SelectMany(list => list).ToArray();
        });
        Define(t, "flatten", 1, 1, call =>
        {
            var lists = call.List(0)
                .Select(item => item as IReadOnlyList<object?> ?? throw ScriptError.Script("<flatten> needs a list of lists"))
                .ToArray();
            ScriptLimits.CheckItems(lists.Sum(list => (long)list.Count));
            return lists.SelectMany(list => list).ToArray();
        });
        Define(t, "range", 1, 1, call =>
        {
            var count = call.Integer(0);
            ScriptLimits.CheckItems(count);
            return Enumerable.Range(0, Math.Max(count, 0)).Select(i => (object?)(double)i).ToArray();
        });
        Define(t, "first", 1, 1, call => call.List(0) is [var item, ..] ? item : null);
        Define(t, "last", 1, 1, call => call.List(0) is [.., var item] ? item : null);
        Define(t, "slice", 2, 3, call =>
        {
            (int Start, int End) Bounds(int count)
            {
                var start = Math.Clamp(call.Integer(1), 0, count);
                var end = call.Args.Count == 3 ? Math.Clamp(call.Integer(2), 0, count) : count;
                return (start, Math.Max(start, end));
            }

            switch (call.Args[0])
            {
                case IReadOnlyList<object?> list:
                {
                    var (start, end) = Bounds(list.Count);
                    return list.Skip(start).Take(end - start).ToArray();
                }
                case string text:
                {
                    var scalars = ScriptText.Scalars(text);
                    var (start, end) = Bounds(scalars.Length);
                    return ScriptText.FromScalars(scalars.AsSpan(start, end - start));
                }
                default:
                    throw call.TypeError(0, "list or string");
            }
        });
        Define(t, "index-of", 2, 2, call => call.Args[0] switch
        {
            IReadOnlyList<object?> list => (double)IndexWhere(list, item => ScriptValue.AreEqual(item, call.Args[1])),
            string text => ScalarIndex(text, ScriptText.IndexOf(text, call.String(1))),
            _ => throw call.TypeError(0, "list or string"),
        });
        Define(t, "last-index-of", 2, 2, call => call.Args[0] switch
        {
            IReadOnlyList<object?> list => (double)LastIndexWhere(list, item => ScriptValue.AreEqual(item, call.Args[1])),
            string text => ScalarIndex(text, ScriptText.LastIndexOf(text, call.String(1))),
            _ => throw call.TypeError(0, "list or string"),
        });
        Define(t, "sort", 1, 1, call =>
        {
            var items = call.List(0);
            return Sorted(items, items, call);
        });
        Define(t, "sort-by", 2, 2, call =>
        {
            var items = call.List(0);
            var f = call.Function(1);
            var keys = items.Select(item => call.Call(f, item)).ToArray();
            return Sorted(items, keys, call);
        });
        Define(t, "any", 2, 2, call =>
        {
            var f = call.Function(1);
            return call.List(0).Any(item => ScriptValue.IsTruthy(call.Call(f, item)));
        });
        Define(t, "all", 2, 2, call =>
        {
            var f = call.Function(1);
            return call.List(0).All(item => ScriptValue.IsTruthy(call.Call(f, item)));
        });
        Define(t, "find", 2, 2, call =>
        {
            var f = call.Function(1);
            foreach (var item in call.List(0))
            {
                if (ScriptValue.IsTruthy(call.Call(f, item)))
                {
                    return item;
                }
            }

            return null;
        });
        Define(t, "find-index", 2, 2, call =>
        {
            var f = call.Function(1);
            return (double)IndexWhere(call.List(0), item => ScriptValue.IsTruthy(call.Call(f, item)));
        });
        Define(t, "fold", 3, 3, call =>
        {
            var f = call.Function(2);
            var accumulator = call.Args[1];
            foreach (var item in call.List(0))
            {
                accumulator = call.Call(f, accumulator, item);
            }

            return accumulator;
        });
    }

    private static int IndexWhere(IReadOnlyList<object?> list, Func<object?, bool> test)
    {
        for (var i = 0; i < list.Count; i++)
        {
            if (test(list[i]))
            {
                return i;
            }
        }

        return -1;
    }

    private static int LastIndexWhere(IReadOnlyList<object?> list, Func<object?, bool> test)
    {
        for (var i = list.Count - 1; i >= 0; i--)
        {
            if (test(list[i]))
            {
                return i;
            }
        }

        return -1;
    }

    private static object ScalarIndex(string text, int utf16Index) =>
        utf16Index < 0 ? -1.0 : (double)ScriptText.ScalarCount(text, utf16Index);

    /// <summary>A stable sort by keys that are all numbers or all strings (SPEC §5.2).</summary>
    private static object?[] Sorted(IReadOnlyList<object?> items, IReadOnlyList<object?> keys, ScriptCall call)
    {
        Comparison<int> compare;
        if (keys.All(key => key is double))
        {
            compare = (a, b) => ((double)keys[a]!).CompareTo((double)keys[b]!);
        }
        else if (keys.All(key => key is string))
        {
            compare = (a, b) => ScriptText.CompareScalars((string)keys[a]!, (string)keys[b]!);
        }
        else
        {
            throw ScriptError.Script($"<{call.Element.Name}> sorts numbers or strings, not a mix");
        }

        // Ties keep their original order.
        var order = Enumerable.Range(0, items.Count).ToArray();
        Array.Sort(order, (a, b) => compare(a, b) is var result && result != 0 ? result : a.CompareTo(b));
        return order.Select(index => items[index]).ToArray();
    }

    /// <summary><paramref name="value"/> with exactly <paramref name="digits"/> decimals, rounded half away from zero on the double's exact value.</summary>
    public static string ToFixed(double value, int digits)
    {
        // .NET writes the exact decimal expansion; a double has at most 1074 fractional digits.
        var exact = Math.Abs(value).ToString("F1100", CultureInfo.InvariantCulture);
        var dot = exact.IndexOf('.');
        var integerPart = exact[..dot];
        var fraction = exact[(dot + 1)..];
        var kept = (integerPart + fraction[..digits]).ToCharArray().ToList();
        if (fraction[digits] >= '5')
        {
            var index = kept.Count - 1;
            while (index >= 0)
            {
                if (kept[index] == '9')
                {
                    kept[index] = '0';
                    index--;
                }
                else
                {
                    kept[index]++;
                    break;
                }
            }

            if (index < 0)
            {
                kept.Insert(0, '1');
            }
        }

        var integerCount = kept.Count - digits;
        var text = new string([.. kept.Take(integerCount)]);
        if (digits > 0)
        {
            text += "." + new string([.. kept.Skip(integerCount)]);
        }

        var isZero = kept.All(c => c == '0');
        return value < 0 && !isZero ? "-" + text : text;
    }

    // Strings

    private static void Strings(Dictionary<string, ScriptBuiltin> t)
    {
        string[] ignoreCase = ["ignore-case"];
        Define(t, "str", 0, null, call => ScriptLimits.Joined(call.Args.Select(ScriptValue.TextForm).ToArray()));
        Define(t, "contains", 2, 2,
            call => ScriptText.IndexOf(call.String(0), call.String(1), ignoreCase: call.Flag("ignore-case")) >= 0, ignoreCase);
        Define(t, "starts-with", 2, 2, call =>
        {
            var text = call.String(0);
            var prefix = call.String(1);
            return prefix.Length <= text.Length && ScriptText.IndexOf(text[..prefix.Length], prefix, ignoreCase: call.Flag("ignore-case")) == 0;
        }, ignoreCase);
        Define(t, "ends-with", 2, 2, call =>
        {
            var text = call.String(0);
            var suffix = call.String(1);
            return suffix.Length <= text.Length &&
                ScriptText.IndexOf(text[^suffix.Length..], suffix, ignoreCase: call.Flag("ignore-case")) == 0;
        }, ignoreCase);
        Define(t, "lower", 1, 1, call => ScriptText.AsciiLower(call.String(0)));
        Define(t, "upper", 1, 1, call => ScriptText.AsciiUpper(call.String(0)));
        Define(t, "capitalize", 1, 1, call =>
        {
            if (call.OptionalString(0) is not { } text || ScriptText.Trim(text).Length == 0)
            {
                return null;
            }

            return ScriptText.AsciiUpper(text[0]) + text[1..];
        });
        Define(t, "trim", 1, 1, call => ScriptText.Trim(call.String(0)));
        Define(t, "trim-end", 1, 1, call => ScriptText.Trim(call.String(0), leading: false));
        Define(t, "lines", 1, 1, call => SplitLines(call.String(0)).Select(line => (object?)line).ToArray());
        Define(t, "split", 2, 2, call =>
        {
            var separator = call.String(1);
            if (separator.Length == 0)
            {
                throw ScriptError.Script("<split> needs a non-empty separator");
            }

            var text = call.String(0);
            var parts = new List<object?>();
            var start = 0;
            int index;
            while ((index = ScriptText.IndexOf(text, separator, start)) >= 0)
            {
                parts.Add(text[start..index]);
                start = index + separator.Length;
            }

            parts.Add(text[start..]);
            return parts.ToArray();
        });
        Define(t, "join", 2, 2, call => ScriptLimits.Joined(call.List(0).Select(ScriptValue.TextForm).ToArray(), call.String(1)));
        Define(t, "strip-ansi", 1, 1, call => AnsiEscape().Replace(call.String(0), string.Empty));
        Define(t, "to-number", 1, 1, call => call.Args[0] is string text ? ScriptNumber.Parse(text) : null);
        Define(t, "to-fixed", 2, 2, call =>
        {
            var value = call.Number(0);
            var digits = call.Integer(1);
            if (digits is < 0 or > 20)
            {
                throw ScriptError.Script("<to-fixed> takes 0 to 20 digits");
            }

            if (Math.Abs(value) >= 1e21)
            {
                throw ScriptError.Script("<to-fixed> needs a number below 1e21 in magnitude");
            }

            return ToFixed(value, digits);
        });
        Define(t, "to-json", 1, 1, call => ScriptJson.Encode(call.Args[0]));
        Define(t, "json-parse", 1, 1, call => ScriptJson.Parse(call.String(0)));
    }

    public static List<string> SplitLines(string text)
    {
        var lines = new List<string>();
        var start = 0;
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] is '\n' or '\r')
            {
                lines.Add(text[start..i]);
                if (text[i] == '\r' && i + 1 < text.Length && text[i + 1] == '\n')
                {
                    i++;
                }

                start = i + 1;
            }
        }

        lines.Add(text[start..]);
        return lines;
    }

    // Regular expressions

    private static CompiledRegex Compile(ScriptCall call)
    {
        var pattern = call.Element.Attribute("pattern") ?? throw ScriptError.Script($"<{call.Element.Name}> needs a pattern");
        var options = RegexOptions.CultureInvariant;
        if (call.Flag("ignore-case"))
        {
            options |= RegexOptions.IgnoreCase;
        }

        if (call.Flag("multiline"))
        {
            options |= RegexOptions.Multiline;
        }

        if (call.Flag("dotall"))
        {
            options |= RegexOptions.Singleline;
        }

        return RegexCache.GetOrAdd((pattern, options), key =>
        {
            Regex regex;
            try
            {
                regex = new Regex(key.Pattern, key.Options, RegexTimeLimit);
            }
            catch (ArgumentException)
            {
                throw ScriptError.Script($"invalid pattern {key.Pattern}");
            }

            // Named groups are numbered after the unnamed ones, in the order they appear in the pattern.
            var groups = regex.GetGroupNames().Where(name => !name.All(char.IsAsciiDigit)).ToArray();
            return new CompiledRegex(regex, groups);
        });
    }

    private static ScriptMap MatchMap(Match match, CompiledRegex compiled)
    {
        var map = new ScriptMap();
        map.Set("0", match.Value);
        foreach (var name in compiled.Groups)
        {
            var group = match.Groups[name];
            map.Set(name, group.Success ? group.Value : null);
        }

        return map;
    }

    /// <summary>
    /// The matches of the pattern in <paramref name="text"/> (only the first when <paramref name="first"/>),
    /// stopping when a match takes longer than <see cref="RegexTimeLimit"/> or the call is cancelled (SPEC §5.4).
    /// </summary>
    private static List<Match> Matches(CompiledRegex compiled, string text, bool first, ScriptCall call)
    {
        var found = new List<Match>();
        try
        {
            for (var match = compiled.Regex.Match(text); match.Success; match = match.NextMatch())
            {
                found.Add(match);
                if (first)
                {
                    break;
                }

                call.Context?.CancellationToken.ThrowIfCancellationRequested();
            }
        }
        catch (RegexMatchTimeoutException)
        {
            throw ScriptError.Script($"<{call.Element.Name}> took more than {RegexTimeLimit.TotalSeconds:0} seconds");
        }

        return found;
    }

    private static void Regexes(Dictionary<string, ScriptBuiltin> t)
    {
        Define(t, "test", 1, 1, call =>
        {
            var compiled = Compile(call);
            return Matches(compiled, call.String(0), first: true, call).Count > 0;
        }, RegexOptionNames);
        Define(t, "match", 1, 1, call =>
        {
            var compiled = Compile(call);
            return Matches(compiled, call.String(0), first: true, call) is [var match, ..] ? MatchMap(match, compiled) : null;
        }, RegexOptionNames);
        Define(t, "scan", 1, 1, call =>
        {
            var compiled = Compile(call);
            var found = Matches(compiled, call.String(0), first: false, call);
            ScriptLimits.CheckItems(found.Count);
            return found.Select(match => (object?)MatchMap(match, compiled)).ToArray();
        }, RegexOptionNames);
        Define(t, "replace", 2, 2, call =>
        {
            var compiled = Compile(call);
            var text = call.String(0);
            var with = call.String(1);
            var found = Matches(compiled, text, first: false, call);
            // Check the size before building the result (SPEC §7).
            var removed = found.Sum(match => (long)ScriptText.ScalarCount(match.Value));
            ScriptLimits.CheckScalars(ScriptText.ScalarCount(text) - removed + found.Count * (long)ScriptText.ScalarCount(with));
            var result = new StringBuilder();
            var position = 0;
            foreach (var match in found)
            {
                result.Append(text, position, match.Index - position).Append(with);
                position = match.Index + match.Length;
            }

            return result.Append(text, position, text.Length - position).ToString();
        }, RegexOptionNames);
    }
}

/// <summary>JSON with insertion-ordered objects (SPEC §5.3).</summary>
public static class ScriptJson
{
    public const int MaxDepth = 64;

    public static object? Parse(string text)
    {
        var parser = new Parser(text);
        try
        {
            parser.SkipWhitespace();
            var value = parser.Value(0);
            parser.SkipWhitespace();
            return parser.AtEnd ? value : throw new InvalidJson();
        }
        catch (InvalidJson)
        {
            throw new ScriptError("general", "invalid JSON");
        }
    }

    private sealed class InvalidJson : Exception;

    private sealed class Parser(string text)
    {
        private int _index;

        public bool AtEnd => _index >= text.Length;

        public void SkipWhitespace()
        {
            while (_index < text.Length && text[_index] is ' ' or '\t' or '\n' or '\r')
            {
                _index++;
            }
        }

        private void Expect(string literal)
        {
            foreach (var c in literal)
            {
                if (_index >= text.Length || text[_index] != c)
                {
                    throw new InvalidJson();
                }

                _index++;
            }
        }

        public object? Value(int depth)
        {
            if (depth >= MaxDepth)
            {
                throw ScriptError.Script($"JSON nests deeper than {MaxDepth}");
            }

            if (_index >= text.Length)
            {
                throw new InvalidJson();
            }

            switch (text[_index])
            {
                case '{':
                {
                    _index++;
                    var map = new ScriptMap();
                    SkipWhitespace();
                    if (_index < text.Length && text[_index] == '}')
                    {
                        _index++;
                        return map;
                    }

                    while (true)
                    {
                        SkipWhitespace();
                        var key = String();
                        SkipWhitespace();
                        Expect(":");
                        SkipWhitespace();
                        map.Set(key, Value(depth + 1));
                        SkipWhitespace();
                        if (_index >= text.Length)
                        {
                            throw new InvalidJson();
                        }

                        if (text[_index] == ',')
                        {
                            _index++;
                            continue;
                        }

                        if (text[_index] == '}')
                        {
                            _index++;
                            return map;
                        }

                        throw new InvalidJson();
                    }
                }
                case '[':
                {
                    _index++;
                    var list = new List<object?>();
                    SkipWhitespace();
                    if (_index < text.Length && text[_index] == ']')
                    {
                        _index++;
                        return list.ToArray();
                    }

                    while (true)
                    {
                        SkipWhitespace();
                        list.Add(Value(depth + 1));
                        SkipWhitespace();
                        if (_index >= text.Length)
                        {
                            throw new InvalidJson();
                        }

                        if (text[_index] == ',')
                        {
                            _index++;
                            continue;
                        }

                        if (text[_index] == ']')
                        {
                            _index++;
                            return list.ToArray();
                        }

                        throw new InvalidJson();
                    }
                }
                case '"':
                    return String();
                case 't':
                    Expect("true");
                    return true;
                case 'f':
                    Expect("false");
                    return false;
                case 'n':
                    Expect("null");
                    return null;
                default:
                    return Number();
            }
        }

        private int Digits()
        {
            var begin = _index;
            while (_index < text.Length && char.IsAsciiDigit(text[_index]))
            {
                _index++;
            }

            return _index - begin;
        }

        private object Number()
        {
            var start = _index;
            if (_index < text.Length && text[_index] == '-')
            {
                _index++;
            }

            var integerStart = _index;
            if (Digits() == 0 || (text[integerStart] == '0' && _index - integerStart > 1))
            {
                throw new InvalidJson();
            }

            if (_index < text.Length && text[_index] == '.')
            {
                _index++;
                if (Digits() == 0)
                {
                    throw new InvalidJson();
                }
            }

            if (_index < text.Length && text[_index] is 'e' or 'E')
            {
                _index++;
                if (_index < text.Length && text[_index] is '+' or '-')
                {
                    _index++;
                }

                if (Digits() == 0)
                {
                    throw new InvalidJson();
                }
            }

            if (!double.TryParse(text.AsSpan(start, _index - start), NumberStyles.Float, CultureInfo.InvariantCulture, out var value) ||
                !double.IsFinite(value))
            {
                throw new InvalidJson();
            }

            return value == 0 ? 0.0 : value;
        }

        private string String()
        {
            Expect("\"");
            var result = new StringBuilder();
            while (true)
            {
                if (_index >= text.Length)
                {
                    throw new InvalidJson();
                }

                var c = text[_index++];
                switch (c)
                {
                    case '"':
                        return result.ToString();
                    case '\\':
                        if (_index >= text.Length)
                        {
                            throw new InvalidJson();
                        }

                        var escape = text[_index++];
                        switch (escape)
                        {
                            case '"': result.Append('"'); break;
                            case '\\': result.Append('\\'); break;
                            case '/': result.Append('/'); break;
                            case 'b': result.Append('\b'); break;
                            case 'f': result.Append('\f'); break;
                            case 'n': result.Append('\n'); break;
                            case 'r': result.Append('\r'); break;
                            case 't': result.Append('\t'); break;
                            case 'u':
                                var code = Hex4();
                                if (code is >= 0xD800 and <= 0xDBFF && _index + 1 < text.Length && text[_index] == '\\' && text[_index + 1] == 'u')
                                {
                                    var saved = _index;
                                    _index += 2;
                                    var low = Hex4();
                                    if (low is >= 0xDC00 and <= 0xDFFF)
                                    {
                                        result.Append((char)code).Append((char)low);
                                        break;
                                    }

                                    _index = saved;
                                }

                                // Lone surrogates are not scalar values.
                                result.Append(code is >= 0xD800 and <= 0xDFFF ? '\uFFFD' : (char)code);
                                break;
                            default:
                                throw new InvalidJson();
                        }

                        break;
                    default:
                        if (c < 0x20)
                        {
                            throw new InvalidJson();
                        }

                        result.Append(c);
                        break;
                }
            }
        }

        private int Hex4()
        {
            if (_index + 4 > text.Length ||
                !int.TryParse(text.AsSpan(_index, 4), NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture, out var value))
            {
                throw new InvalidJson();
            }

            _index += 4;
            return value;
        }
    }

    public static string Encode(object? value)
    {
        var builder = new StringBuilder();
        Write(builder, value);
        return builder.ToString();
    }

    private static void Write(StringBuilder builder, object? value)
    {
        switch (value)
        {
            case null:
                builder.Append("null");
                break;
            case bool b:
                builder.Append(b ? "true" : "false");
                break;
            case double d:
                builder.Append(ScriptNumber.Format(d));
                break;
            case string s:
                Quote(builder, s);
                break;
            case IReadOnlyList<object?> items:
                builder.Append('[');
                for (var i = 0; i < items.Count; i++)
                {
                    if (i > 0)
                    {
                        builder.Append(',');
                    }

                    Write(builder, items[i]);
                }

                builder.Append(']');
                break;
            case ScriptMap map:
                builder.Append('{');
                var firstEntry = true;
                foreach (var (key, item) in map.Entries)
                {
                    if (!firstEntry)
                    {
                        builder.Append(',');
                    }

                    firstEntry = false;
                    Quote(builder, key);
                    builder.Append(':');
                    Write(builder, item);
                }

                builder.Append('}');
                break;
            default:
                throw ScriptError.Script($"a {ScriptValue.TypeName(value)} cannot be written as JSON");
        }
    }

    private static void Quote(StringBuilder builder, string text)
    {
        builder.Append('"');
        foreach (var c in text)
        {
            switch (c)
            {
                case '"': builder.Append("\\\""); break;
                case '\\': builder.Append("\\\\"); break;
                case '\n': builder.Append("\\n"); break;
                case '\r': builder.Append("\\r"); break;
                case '\t': builder.Append("\\t"); break;
                case '\b': builder.Append("\\b"); break;
                case '\f': builder.Append("\\f"); break;
                default:
                    if (c < 0x20)
                    {
                        builder.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                    }
                    else
                    {
                        builder.Append(c);
                    }

                    break;
            }
        }

        builder.Append('"');
    }
}
