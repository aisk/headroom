using System.Text;
using System.Text.RegularExpressions;
using System.Xml;

namespace Headroom.Script;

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
