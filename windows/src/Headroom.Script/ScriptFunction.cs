namespace Headroom.Script;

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

    /// <summary>How many arguments a closure takes; null for a built-in function.</summary>
    public int? ParameterCount => Parameters?.Length;

    internal IReadOnlyList<object>? Body { get; }

    internal ScriptEnv? Env { get; }
}
