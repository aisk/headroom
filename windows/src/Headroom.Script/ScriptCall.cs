namespace Headroom.Script;

/// <summary>Arguments of a built-in or host function call.</summary>
public sealed class ScriptCall
{
    internal ScriptCall(ScriptElement element, IReadOnlyList<object?> args, ScriptInterpreter interpreter)
    {
        Element = element;
        Args = args;
        Interpreter = interpreter;
    }

    public ScriptElement Element { get; }

    public IReadOnlyList<object?> Args { get; }

    internal ScriptInterpreter Interpreter { get; }

    /// <summary>The context of the running call, or null while a module loads.</summary>
    public ScriptContext? Context => Interpreter.Context;

    public bool Flag(string name) => Element.Attribute(name) switch
    {
        null or "false" => false,
        "true" => true,
        var other => throw ScriptError.Script($"{name} must be true or false, not {other}"),
    };

    public string String(int index) => Args[index] as string ?? throw TypeError(index, "string");

    public string? OptionalString(int index) => Args[index] is null ? null : String(index);

    public double Number(int index) => Args[index] is double value ? value : throw TypeError(index, "number");

    public int Integer(int index)
    {
        var value = Number(index);
        if (Math.Truncate(value) != value || Math.Abs(value) >= 1e15)
        {
            throw TypeError(index, "integer");
        }

        return (int)Math.Clamp(value, int.MinValue, int.MaxValue);
    }

    public IReadOnlyList<object?> List(int index) => Args[index] as IReadOnlyList<object?> ?? throw TypeError(index, "list");

    public ScriptMap Map(int index) => Args[index] as ScriptMap ?? throw TypeError(index, "map");

    public ScriptFunction Function(int index) => Args[index] as ScriptFunction ?? throw TypeError(index, "fn");

    public ScriptError TypeError(int index, string expected) =>
        ScriptError.Script($"<{Element.Name}> argument {index + 1} must be a {expected}, not {ScriptValue.TypeName(Args[index])}");

    public object? Call(ScriptFunction function, params object?[] arguments) => Interpreter.Apply(function, arguments, Element);
}
