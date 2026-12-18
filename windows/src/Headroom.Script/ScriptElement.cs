using System.Text;

namespace Headroom.Script;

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
