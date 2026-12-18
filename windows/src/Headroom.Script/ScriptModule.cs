namespace Headroom.Script;

/// <summary>A loaded module: its top-level bindings, readable and callable by name.</summary>
public sealed class ScriptModule
{
    private readonly IReadOnlyDictionary<string, ScriptElement> _lets;
    private readonly ScriptEnv _env;

    internal ScriptModule(string file, IReadOnlyDictionary<string, ScriptElement> lets, ScriptEnv env)
    {
        File = file;
        _lets = lets;
        _env = env;
    }

    public string File { get; }

    public bool Has(string name) => _lets.ContainsKey(name);

    public object? Value(string name) => _lets.ContainsKey(name) && _env.TryLookup(name, out var value) ? value : null;

    /// <summary>
    /// Calls a top-level function on a thread of its own. Errors are <see cref="ScriptError"/>s; cancellation
    /// through the context is an <see cref="OperationCanceledException"/>.
    /// </summary>
    public Task<object?> CallAsync(string name, IReadOnlyList<object?> args, ScriptContext context)
    {
        if (!_lets.TryGetValue(name, out var at) || Value(name) is not ScriptFunction function)
        {
            return Task.FromException<object?>(ScriptError.Script($"{File}: {name} is not a function"));
        }

        var element = new ScriptElement(name, new Dictionary<string, string>(), at.File, at.Line);
        return ScriptThread.RunAsync(() => new ScriptInterpreter(context).Apply(function, args, element));
    }

    public object? Call(string name, IReadOnlyList<object?> args, ScriptContext context) =>
        CallAsync(name, args, context).GetAwaiter().GetResult();
}
