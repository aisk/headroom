using System.Text;
using System.Text.RegularExpressions;
using System.Xml;

namespace Headroom.Core.Script;

/// <summary>
/// An element of a script's syntax tree. Its children are <see cref="ScriptElement"/>s and text literals
/// (<see cref="string"/>s) after text normalization (SPEC §3.1).
/// </summary>
public sealed class ScriptElement(string name, IReadOnlyDictionary<string, string> attributes, string file, int line)
{
    private readonly List<object> _children = [];
    private readonly StringBuilder _rawText = new();

    public string Name { get; } = name;

    public IReadOnlyDictionary<string, string> Attributes { get; } = attributes;

    public string File { get; } = file;

    public int Line { get; } = line;

    public IReadOnlyList<object> Children => _children;

    /// <summary>All character data directly inside the element, unnormalized (used by <c>&lt;s&gt;</c> and <c>&lt;num&gt;</c>).</summary>
    public string RawText => _rawText.ToString();

    public IEnumerable<ScriptElement> ElementChildren => _children.OfType<ScriptElement>();

    public string Location => $"{File}:{Line}";

    public string? Attribute(string name) => Attributes.GetValueOrDefault(name);

    internal ScriptError Error(string message)
    {
        var error = ScriptError.Script(message);
        error.Locate(Location);
        return error;
    }

    internal void AddChild(object child) => _children.Add(child);

    internal void AddRawText(string text) => _rawText.Append(text);
}

/// <summary>Parses script documents (SPEC §1.1).</summary>
public static partial class ScriptDocumentParser
{
    public const int MaxNesting = 64;

    private static readonly UTF8Encoding StrictUtf8 = new(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true);

    [GeneratedRegex("""^<\?xml[^>]*?\sencoding\s*=\s*["']([^"']*)["']""")]
    private static partial Regex EncodingDeclaration();

    public static ScriptElement Parse(byte[] data, string file)
    {
        // Documents are UTF-8 (SPEC §1.1); checking that first also keeps the DOCTYPE check below honest.
        string text;
        try
        {
            text = StrictUtf8.GetString(data);
        }
        catch (DecoderFallbackException)
        {
            throw ScriptError.Script($"{file}: documents must be UTF-8");
        }

        if (text.StartsWith('\uFEFF'))
        {
            text = text[1..];
        }

        var declared = EncodingDeclaration().Match(text);
        if (declared.Success &&
            !declared.Groups[1].Value.Equals("utf-8", StringComparison.OrdinalIgnoreCase) &&
            !declared.Groups[1].Value.Equals("utf8", StringComparison.OrdinalIgnoreCase))
        {
            throw ScriptError.Script($"{file}: documents must be UTF-8");
        }

        if (text.Contains("<!DOCTYPE", StringComparison.OrdinalIgnoreCase))
        {
            throw ScriptError.Script($"{file}: DOCTYPE declarations are not allowed");
        }

        var settings = new XmlReaderSettings
        {
            DtdProcessing = DtdProcessing.Prohibit,
            XmlResolver = null,
            IgnoreComments = true,
            IgnoreProcessingInstructions = true,
            IgnoreWhitespace = false,
            CheckCharacters = true,
        };

        var builder = new Builder(file);
        using var reader = XmlReader.Create(new StringReader(text), settings);
        var lineInfo = (IXmlLineInfo)reader;
        try
        {
            while (reader.Read())
            {
                switch (reader.NodeType)
                {
                    case XmlNodeType.Element:
                        var name = reader.Name;
                        var line = lineInfo.LineNumber;
                        var empty = reader.IsEmptyElement;
                        var attributes = new Dictionary<string, string>(StringComparer.Ordinal);
                        while (reader.MoveToNextAttribute())
                        {
                            attributes[reader.Name] = reader.Value;
                        }

                        builder.Start(name, attributes, line);
                        if (empty)
                        {
                            builder.End();
                        }

                        break;
                    case XmlNodeType.EndElement:
                        builder.End();
                        break;
                    case XmlNodeType.Text:
                    case XmlNodeType.Whitespace:
                    case XmlNodeType.SignificantWhitespace:
                        builder.AppendText(reader.Value, cdata: false);
                        break;
                    case XmlNodeType.CDATA:
                        builder.AppendText(reader.Value, cdata: true);
                        break;
                }
            }
        }
        catch (XmlException ex)
        {
            throw ScriptError.Script($"{file}:{ex.LineNumber}: {ex.Message}");
        }

        return builder.Root ?? throw ScriptError.Script($"{file}: the document has no root element");
    }

    /// <summary>Normalizes one run of character data into a text literal, or null when it is dropped.</summary>
    internal static string? Normalize(string text, bool hasCData)
    {
        if (hasCData)
        {
            return text;
        }

        var first = 0;
        while (first < text.Length && ScriptText.IsWhitespace(text[first]))
        {
            first++;
        }

        if (first == text.Length)
        {
            return null;
        }

        var last = text.Length - 1;
        while (ScriptText.IsWhitespace(text[last]))
        {
            last--;
        }

        var start = text.AsSpan(0, first).Contains('\n') ? first : 0;
        var end = text.AsSpan(last + 1).Contains('\n') ? last + 1 : text.Length;
        return text[start..end];
    }

    private sealed class Builder(string file)
    {
        private readonly Stack<ScriptElement> _stack = new();
        private readonly StringBuilder _pending = new();
        private bool _pendingHasData;
        private bool _pendingHasCData;

        public ScriptElement? Root { get; private set; }

        public void Start(string name, Dictionary<string, string> attributes, int line)
        {
            if (_stack.Count >= MaxNesting)
            {
                throw ScriptError.Script($"{file}:{line}: elements nest more than {MaxNesting} deep");
            }

            Flush();
            _stack.Push(new ScriptElement(name, attributes, file, line));
        }

        public void End()
        {
            Flush();
            var element = _stack.Pop();
            if (_stack.TryPeek(out var parent))
            {
                parent.AddChild(element);
            }
            else
            {
                Root = element;
            }
        }

        public void AppendText(string text, bool cdata)
        {
            _pending.Append(text);
            _pendingHasData = true;
            _pendingHasCData |= cdata;
            if (_stack.TryPeek(out var current))
            {
                current.AddRawText(text);
            }
        }

        /// <summary>Turns the character data collected since the last element boundary into one text literal.</summary>
        private void Flush()
        {
            if (_pendingHasData && _stack.TryPeek(out var parent) &&
                Normalize(_pending.ToString(), _pendingHasCData) is { } literal)
            {
                parent.AddChild(literal);
            }

            _pending.Clear();
            _pendingHasData = false;
            _pendingHasCData = false;
        }
    }
}

/// <summary>Static checks made when a document is loaded (SPEC §1.1, §3.3).</summary>
internal static class ScriptValidator
{
    /// <summary>Allowed attributes of each special form (required ones are checked where the form is evaluated).</summary>
    public static readonly IReadOnlyDictionary<string, string[]> SpecialForms = new Dictionary<string, string[]>
    {
        ["s"] = [], ["num"] = [], ["true"] = [], ["false"] = [], ["null"] = [], ["list"] = [], ["map"] = [],
        ["get"] = ["name", "path"], ["let"] = ["name"], ["do"] = [], ["fn"] = ["params"], ["call"] = [],
        ["if"] = [], ["when"] = [], ["cond"] = [], ["and"] = [], ["or"] = [], ["for"] = ["name", "index"],
        ["fail"] = ["kind"], ["raise"] = [], ["try"] = [],
    };

    private static readonly string[] Misplaced = ["case", "else", "catch", "finally"];

    public static void Validate(IEnumerable<object> block, IReadOnlySet<string> reserved, IReadOnlyDictionary<string, ScriptBuiltin> builtins)
    {
        foreach (var node in block)
        {
            if (node is ScriptElement element)
            {
                Validate(element, reserved, builtins);
            }
        }
    }

    private static void Validate(ScriptElement element, IReadOnlySet<string> reserved, IReadOnlyDictionary<string, ScriptBuiltin> builtins)
    {
        var name = element.Name;
        if (SpecialForms.TryGetValue(name, out var allowed))
        {
            CheckAttributes(allowed, element);
        }
        else if (builtins.TryGetValue(name, out var builtin))
        {
            CheckAttributes(builtin.Attributes, element);
        }
        else if (Misplaced.Contains(name))
        {
            throw element.Error($"<{name}> is not allowed here");
        }
        else
        {
            CheckAttributes([], element);
        }

        switch (name)
        {
            case "s":
            case "num":
                if (element.ElementChildren.Any())
                {
                    throw element.Error($"<{name}> may only contain text");
                }

                break;
            case "let":
                CheckName(element.Attribute("name"), element);
                Children(element);
                break;
            case "fn":
                foreach (var parameter in (element.Attribute("params") ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))
                {
                    CheckName(parameter, element);
                }

                Children(element);
                break;
            case "for":
                CheckName(element.Attribute("name"), element);
                CheckName(element.Attribute("index"), element);
                Children(element);
                break;
            case "fail":
                if (element.Attribute("kind") == "script")
                {
                    throw element.Error("a script cannot raise kind script");
                }

                Children(element);
                break;
            case "map":
                foreach (var child in element.Children)
                {
                    if (child is not ScriptElement entry)
                    {
                        throw element.Error("<map> may only contain key elements");
                    }

                    CheckAttributes([], entry);
                    Children(entry);
                }

                break;
            case "cond":
                foreach (var child in element.Children)
                {
                    if (child is not ScriptElement { Name: "case" or "else" } branch)
                    {
                        throw element.Error("<cond> may only contain <case> and <else>");
                    }

                    CheckAttributes([], branch);
                    Children(branch);
                }

                break;
            case "try":
                foreach (var child in element.Children)
                {
                    if (child is ScriptElement { Name: "catch" or "finally" } part)
                    {
                        CheckAttributes(part.Name == "catch" ? ["name", "kinds"] : [], part);
                        if (part.Name == "catch")
                        {
                            CheckName(part.Attribute("name"), part);
                        }

                        Children(part);
                    }
                    else if (child is ScriptElement expression)
                    {
                        Validate(expression, reserved, builtins);
                    }
                }

                break;
            default:
                Children(element);
                break;
        }

        void Children(ScriptElement target) => Validate(target.Children, reserved, builtins);

        void CheckName(string? bound, ScriptElement target)
        {
            if (bound is not null && reserved.Contains(bound))
            {
                throw target.Error($"{bound} is a reserved name");
            }
        }
    }

    private static void CheckAttributes(IReadOnlyCollection<string> allowed, ScriptElement target)
    {
        var unknown = target.Attributes.Keys.Where(key => !allowed.Contains(key)).Order(StringComparer.Ordinal).FirstOrDefault();
        if (unknown is not null)
        {
            throw target.Error($"unknown attribute {unknown} on <{target.Name}>");
        }
    }
}
