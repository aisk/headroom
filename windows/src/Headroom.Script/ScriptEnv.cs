namespace Headroom.Script;

/// <summary>A scope: either a table (built-ins, prelude) or a single <c>let</c> binding on top of a parent.</summary>
public sealed class ScriptEnv
{
    private readonly Dictionary<string, object?> _table;

    internal ScriptEnv(ScriptEnv? parent)
    {
        Parent = parent;
        _table = new Dictionary<string, object?>(StringComparer.Ordinal);
    }

    internal ScriptEnv(ScriptEnv parent, string name, object? value)
    {
        Parent = parent;
        _table = new Dictionary<string, object?>(1, StringComparer.Ordinal) { [name] = value };
    }

    internal ScriptEnv? Parent { get; }

    internal bool TryLookup(string name, out object? value)
    {
        for (var env = this; env is not null; env = env.Parent)
        {
            if (env._table.TryGetValue(name, out value))
            {
                return true;
            }
        }

        value = null;
        return false;
    }

    /// <summary>Used only to tie the knot of a self-recursive function and to fill tables while loading.</summary>
    internal void Set(string name, object? value) => _table[name] = value;
}
