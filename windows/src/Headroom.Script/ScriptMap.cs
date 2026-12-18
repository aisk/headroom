namespace Headroom.Script;

/// <summary>An insertion-ordered map with string keys. Maps handed to scripts are never changed.</summary>
public sealed class ScriptMap
{
    private readonly List<string> _keys;
    private readonly Dictionary<string, object?> _values;

    public ScriptMap()
    {
        _keys = [];
        _values = new Dictionary<string, object?>(StringComparer.Ordinal);
    }

    public ScriptMap(IEnumerable<KeyValuePair<string, object?>> entries)
        : this()
    {
        foreach (var (key, value) in entries)
        {
            Set(key, value);
        }
    }

    private ScriptMap(ScriptMap other)
    {
        _keys = [.. other._keys];
        _values = new Dictionary<string, object?>(other._values, StringComparer.Ordinal);
    }

    public int Count => _keys.Count;

    public IReadOnlyList<string> Keys => _keys;

    public IEnumerable<KeyValuePair<string, object?>> Entries => _keys.Select(key => KeyValuePair.Create(key, _values[key]));

    /// <summary>The value of <paramref name="key"/>, or null when it is missing.</summary>
    public object? this[string key] => _values.GetValueOrDefault(key);

    public bool ContainsKey(string key) => _values.ContainsKey(key);

    public bool TryGetValue(string key, out object? value) => _values.TryGetValue(key, out value);

    /// <summary>A copy with <paramref name="key"/> set; an existing key keeps its position.</summary>
    public ScriptMap With(string key, object? value)
    {
        var copy = new ScriptMap(this);
        copy.Set(key, value);
        return copy;
    }

    /// <summary>A copy without <paramref name="key"/>.</summary>
    public ScriptMap Without(string key)
    {
        var copy = new ScriptMap(this);
        if (copy._values.Remove(key))
        {
            copy._keys.Remove(key);
        }

        return copy;
    }

    /// <summary>Only for maps that are still being built.</summary>
    internal void Set(string key, object? value)
    {
        if (!_values.ContainsKey(key))
        {
            _keys.Add(key);
        }

        _values[key] = value;
    }
}
