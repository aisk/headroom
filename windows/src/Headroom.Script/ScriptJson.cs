using System.Globalization;
using System.Text;

namespace Headroom.Script;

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
