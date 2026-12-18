namespace Headroom.Script;

/// <summary>An error raised while running a script (SPEC §3.5).</summary>
public sealed class ScriptError(string kind, string message) : Exception(message)
{
    private string _message = message;

    public string Kind { get; } = kind;

    public override string Message => _message;

    /// <summary>Whether <see cref="Message"/> already carries a <c>file:line:</c> prefix.</summary>
    internal bool Located { get; private set; }

    /// <summary>A <c>script</c> error: a bug in a script, or a value a host function or the host cannot accept.</summary>
    public static ScriptError Script(string message) => new("script", message);

    internal void Locate(string location)
    {
        _message = $"{location}: {_message}";
        Located = true;
    }

    public override string ToString() => $"{Kind}: {Message}";
}
