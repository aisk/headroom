using System.Runtime.CompilerServices;
using System.Runtime.ExceptionServices;

namespace Headroom.Core.Script;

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

/// <summary>A built-in or host function (SPEC §6.1).</summary>
/// <param name="MaxArgs">null means any number.</param>
/// <param name="Effectful">Effectful functions are unavailable while modules load; each call may supply their implementation.</param>
public sealed record ScriptBuiltin(
    string Name, int MinArgs, int? MaxArgs, IReadOnlyCollection<string> Attributes, bool Effectful, ScriptImplementation? Run);

/// <summary>The limits of SPEC §7.</summary>
internal static class ScriptLimits
{
    public const int MaxDepth = 256;
    public const int MaxSteps = 1_000_000;
    public const int MaxItems = 1_000_000;
    public const int MaxScalars = 8_388_608;

    /// <summary>Checks a list's length before it is built.</summary>
    public static void CheckItems(long count)
    {
        if (count > MaxItems)
        {
            throw ScriptError.Script($"a list has more than {MaxItems} items");
        }
    }

    /// <summary>Checks a string's length before it is built.</summary>
    public static void CheckScalars(long count)
    {
        if (count > MaxScalars)
        {
            throw ScriptError.Script($"a string has more than {MaxScalars} characters");
        }
    }

    /// <summary>Joins strings after checking the length of the result.</summary>
    public static string Joined(IReadOnlyList<string> parts, string separator = "")
    {
        var separators = (long)separator.Length * Math.Max(parts.Count - 1, 0);
        var length = parts.Aggregate(separators, (total, part) => total + part.Length);
        if (length > MaxScalars)
        {
            // UTF-16 counts surrogate pairs twice; count scalars only when it matters.
            CheckScalars(parts.Aggregate((long)ScriptText.ScalarCount(separator) * Math.Max(parts.Count - 1, 0),
                (total, part) => total + ScriptText.ScalarCount(part)));
        }

        return string.Join(separator, parts);
    }

    /// <summary>Rejects function results over the collection and string limits.</summary>
    public static object? Check(object? value)
    {
        switch (value)
        {
            case IReadOnlyList<object?> list when list.Count > MaxItems:
                throw ScriptError.Script($"a list has more than {MaxItems} items");
            case ScriptMap map when map.Count > MaxItems:
                throw ScriptError.Script($"a map has more than {MaxItems} items");
            case string text when text.Length > MaxScalars && ScriptText.ScalarCount(text) > MaxScalars:
                throw ScriptError.Script($"a string has more than {MaxScalars} characters");
            default:
                return value;
        }
    }
}

/// <summary>
/// Runs evaluations on a thread with a large stack: calls nest 256 deep and elements 64 deep in each, and the
/// interpreter recurses for both.
/// </summary>
internal static class ScriptThread
{
    private const int StackSize = 64 * 1024 * 1024;

    public static Task<T> RunAsync<T>(Func<T> body)
    {
        var completion = new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        var thread = new Thread(() =>
        {
            try
            {
                completion.SetResult(body());
            }
            catch (Exception ex)
            {
                completion.SetException(ex);
            }
        }, StackSize)
        {
            IsBackground = true,
            Name = "Headroom Script",
        };
        thread.Start();
        return completion.Task;
    }

    public static T Run<T>(Func<T> body) => RunAsync(body).GetAwaiter().GetResult();
}

/// <summary>Evaluates script syntax trees (SPEC §3–4). One interpreter runs one evaluation (a module load or a call).</summary>
public sealed class ScriptInterpreter(ScriptContext? context)
{
    private int _depth;
    private int _steps;

    /// <summary>Inside <c>&lt;finally&gt;</c>, cancellation is not checked so cleanup can finish.</summary>
    private int _finallyDepth;

    /// <summary>The call's context; null while a module loads.</summary>
    public ScriptContext? Context { get; } = context;

    internal object? EvalBlock(IReadOnlyList<object> nodes, ScriptEnv env)
    {
        object? result = null;
        foreach (var node in nodes)
        {
            if (node is ScriptElement { Name: "let" } element)
            {
                env = Bind(element, env);
                result = null;
            }
            else
            {
                result = Eval(node, env);
            }
        }

        return result;
    }

    private ScriptEnv Bind(ScriptElement element, ScriptEnv env)
    {
        var name = element.Attribute("name") ?? throw element.Error("<let> needs a name");
        // A single <fn> can see its own name, so it can call itself.
        if (element.Children is [ScriptElement { Name: "fn" } only])
        {
            var scope = new ScriptEnv(env, name, null);
            scope.Set(name, MakeClosure(only, scope, name));
            return scope;
        }

        var value = Located(element, () => EvalBlock(element.Children, env));
        return new ScriptEnv(env, name, value);
    }

    internal object? Eval(object node, ScriptEnv env) => node switch
    {
        string text => text,
        ScriptElement element => Located(element, () => EvalElement(element, env)),
        _ => throw new InvalidOperationException($"unexpected node {node.GetType().Name}"),
    };

    /// <summary>Adds the element's location to script errors raised below it that have none yet.</summary>
    private static object? Located(ScriptElement element, Func<object?> body)
    {
        try
        {
            return body();
        }
        catch (ScriptError error) when (error.Kind == "script" && !error.Located)
        {
            error.Locate(element.Location);
            throw;
        }
    }

    private void CheckLimits()
    {
        if (++_steps > ScriptLimits.MaxSteps)
        {
            throw ScriptError.Script($"the evaluation took more than {ScriptLimits.MaxSteps} steps");
        }

        if (_finallyDepth == 0)
        {
            Context?.CancellationToken.ThrowIfCancellationRequested();
        }
    }

    private object? EvalElement(ScriptElement element, ScriptEnv env)
    {
        CheckLimits();
        var children = element.Children;

        switch (element.Name)
        {
            case "s":
                return element.RawText;
            case "num":
                return ScriptNumber.Parse(element.RawText) ?? throw ScriptError.Script($"not a number: {element.RawText}");
            case "true":
                return true;
            case "false":
                return false;
            case "null":
                return null;
            case "list":
            {
                var items = new object?[children.Count];
                for (var i = 0; i < children.Count; i++)
                {
                    items[i] = Eval(children[i], env);
                }

                return items;
            }
            case "map":
            {
                var map = new ScriptMap();
                foreach (var entry in element.ElementChildren)
                {
                    if (map.ContainsKey(entry.Name))
                    {
                        throw entry.Error($"duplicate key {entry.Name}");
                    }

                    map.Set(entry.Name, Located(entry, () => EvalBlock(entry.Children, env)));
                }

                return map;
            }
            case "get":
                return Get(element, env);
            case "let":
                throw ScriptError.Script("<let> is only allowed in a block");
            case "do":
                return EvalBlock(children, env);
            case "fn":
                return MakeClosure(element, env, "fn");
            case "call":
            {
                if (children.Count == 0)
                {
                    throw ScriptError.Script("<call> needs a function");
                }

                if (Eval(children[0], env) is not ScriptFunction function)
                {
                    throw ScriptError.Script("<call> needs a function as its first child");
                }

                var args = new object?[children.Count - 1];
                for (var i = 1; i < children.Count; i++)
                {
                    args[i - 1] = Eval(children[i], env);
                }

                return Apply(function, args, element);
            }
            case "if":
                if (children.Count is not (2 or 3))
                {
                    throw ScriptError.Script("<if> needs two or three children");
                }

                if (ScriptValue.IsTruthy(Eval(children[0], env)))
                {
                    return Eval(children[1], env);
                }

                return children.Count == 3 ? Eval(children[2], env) : null;
            case "when":
                if (children.Count == 0)
                {
                    throw ScriptError.Script("<when> needs a test");
                }

                return ScriptValue.IsTruthy(Eval(children[0], env)) ? EvalBlock(children.Skip(1).ToArray(), env) : null;
            case "cond":
                foreach (var branch in element.ElementChildren)
                {
                    if (branch.Name == "else")
                    {
                        return Located(branch, () => EvalBlock(branch.Children, env));
                    }

                    if (branch.Children.Count == 0)
                    {
                        throw branch.Error("<case> needs a test");
                    }

                    if (ScriptValue.IsTruthy(Eval(branch.Children[0], env)))
                    {
                        return Located(branch, () => EvalBlock(branch.Children.Skip(1).ToArray(), env));
                    }
                }

                return null;
            case "and":
            {
                object? result = true;
                foreach (var child in children)
                {
                    result = Eval(child, env);
                    if (!ScriptValue.IsTruthy(result))
                    {
                        return result;
                    }
                }

                return result;
            }
            case "or":
            {
                object? result = null;
                foreach (var child in children)
                {
                    result = Eval(child, env);
                    if (ScriptValue.IsTruthy(result))
                    {
                        return result;
                    }
                }

                return result;
            }
            case "for":
                return EvalFor(element, env);
            case "fail":
            {
                var message = string.Concat(children.Select(child => ScriptValue.TextForm(Eval(child, env))));
                throw new ScriptError(element.Attribute("kind") ?? "general", message);
            }
            case "raise":
            {
                if (children.Count != 1 || Eval(children[0], env) is not ScriptMap error ||
                    error["kind"] is not string kind || error["message"] is not string message)
                {
                    throw ScriptError.Script("<raise> needs a map with string kind and message");
                }

                if (kind == "script")
                {
                    throw ScriptError.Script("a script cannot raise kind script");
                }

                throw new ScriptError(kind, message);
            }
            case "try":
                return EvalTry(element, env);
            default:
                return EvalCall(element, env);
        }
    }

    private static object? Get(ScriptElement element, ScriptEnv env)
    {
        var name = element.Attribute("name") ?? throw ScriptError.Script("<get> needs a name");
        if (!env.TryLookup(name, out var value))
        {
            throw ScriptError.Script($"unbound variable {name}");
        }

        if (element.Attribute("path") is not { } path)
        {
            return value;
        }

        foreach (var step in path.Split('.'))
        {
            value = Step(value, step);
        }

        return value;
    }

    /// <summary>One path step (SPEC §4 <c>&lt;get&gt;</c>): anything that does not resolve is null.</summary>
    internal static object? Step(object? value, string key)
    {
        switch (value)
        {
            case ScriptMap map:
                return map[key];
            case IReadOnlyList<object?> items:
                if (key.Length == 0 || !key.All(char.IsAsciiDigit) || !int.TryParse(key, out var index) || index >= items.Count)
                {
                    return null;
                }

                return items[index];
            default:
                return null;
        }
    }

    private static ScriptFunction MakeClosure(ScriptElement element, ScriptEnv env, string name)
    {
        var parameters = (element.Attribute("params") ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries);
        if (parameters.Distinct(StringComparer.Ordinal).Count() != parameters.Length)
        {
            throw element.Error("duplicate parameter names");
        }

        return new ScriptFunction(name, parameters, element.Children, env);
    }

    private object? EvalFor(ScriptElement element, ScriptEnv env)
    {
        var name = element.Attribute("name") ?? throw ScriptError.Script("<for> needs a name");
        if (element.Children.Count == 0)
        {
            throw ScriptError.Script("<for> needs a list");
        }

        if (Eval(element.Children[0], env) is not IReadOnlyList<object?> items)
        {
            throw ScriptError.Script("<for> needs a list as its first child");
        }

        var body = element.Children.Skip(1).ToArray();
        var indexName = element.Attribute("index");
        var results = new List<object?>();
        for (var index = 0; index < items.Count; index++)
        {
            var scope = new ScriptEnv(env, name, items[index]);
            if (indexName is not null)
            {
                scope = new ScriptEnv(scope, indexName, (double)index);
            }

            if (EvalBlock(body, scope) is { } result)
            {
                results.Add(result);
            }
        }

        return results.ToArray();
    }

    private object? EvalTry(ScriptElement element, ScriptEnv env)
    {
        var body = new List<object>();
        ScriptElement? catchElement = null;
        ScriptElement? finallyElement = null;
        foreach (var child in element.Children)
        {
            if (child is ScriptElement { Name: "catch" or "finally" } part)
            {
                if (part.Name == "catch")
                {
                    if (catchElement is not null || finallyElement is not null)
                    {
                        throw part.Error("misplaced <catch>");
                    }

                    catchElement = part;
                }
                else
                {
                    if (finallyElement is not null)
                    {
                        throw part.Error("misplaced <finally>");
                    }

                    finallyElement = part;
                }
            }
            else
            {
                if (catchElement is not null || finallyElement is not null)
                {
                    throw element.Error("<catch> and <finally> must come last");
                }

                body.Add(child);
            }
        }

        if (catchElement is null && finallyElement is null)
        {
            throw ScriptError.Script("<try> needs <catch> or <finally>");
        }

        object? result = null;
        ExceptionDispatchInfo? pending = null;
        try
        {
            result = EvalBlock(body, env);
        }
        catch (ScriptError error) when (error.Kind != "script" && Catches(catchElement, error.Kind))
        {
            var errorValue = new ScriptMap([KeyValuePair.Create<string, object?>("kind", error.Kind), KeyValuePair.Create<string, object?>("message", error.Message)]);
            var scope = catchElement!.Attribute("name") is { } errorName ? new ScriptEnv(env, errorName, errorValue) : env;
            try
            {
                result = Located(catchElement, () => EvalBlock(catchElement.Children, scope));
            }
            catch (Exception ex)
            {
                pending = ExceptionDispatchInfo.Capture(ex);
            }
        }
        catch (Exception ex)
        {
            pending = ExceptionDispatchInfo.Capture(ex);
        }

        if (finallyElement is not null)
        {
            _finallyDepth++;
            try
            {
                Located(finallyElement, () => EvalBlock(finallyElement.Children, env));
            }
            finally
            {
                _finallyDepth--;
            }
        }

        pending?.Throw();
        return result;
    }

    private static bool Catches(ScriptElement? catchElement, string kind)
    {
        if (catchElement is null)
        {
            return false;
        }

        return catchElement.Attribute("kinds") is not { } kinds ||
            kinds.Split(' ', StringSplitOptions.RemoveEmptyEntries).Contains(kind, StringComparer.Ordinal);
    }

    private object? EvalCall(ScriptElement element, ScriptEnv env)
    {
        if (!env.TryLookup(element.Name, out var bound))
        {
            throw ScriptError.Script($"unknown element <{element.Name}>");
        }

        if (bound is not ScriptFunction function)
        {
            throw ScriptError.Script($"<{element.Name}> is a {ScriptValue.TypeName(bound)}, not a function");
        }

        var children = element.Children;
        var args = new object?[children.Count];
        for (var i = 0; i < children.Count; i++)
        {
            args[i] = Eval(children[i], env);
        }

        return Apply(function, args, element);
    }

    internal object? Apply(ScriptFunction function, IReadOnlyList<object?> args, ScriptElement element)
    {
        _depth++;
        try
        {
            if (_depth > ScriptLimits.MaxDepth)
            {
                throw ScriptError.Script($"calls nest deeper than {ScriptLimits.MaxDepth}");
            }

            if (!RuntimeHelpers.TryEnsureSufficientExecutionStack())
            {
                throw ScriptError.Script("calls nest too deep for the host's stack");
            }

            if (function.Builtin is { } builtin)
            {
                if (args.Count < builtin.MinArgs || (builtin.MaxArgs is { } max && args.Count > max))
                {
                    var expected = builtin.MaxArgs == builtin.MinArgs
                        ? $"{builtin.MinArgs}"
                        : $"{builtin.MinArgs}–{builtin.MaxArgs?.ToString() ?? "any"}";
                    throw ScriptError.Script($"<{builtin.Name}> takes {expected} arguments, got {args.Count}");
                }

                var run = builtin.Run;
                if (builtin.Effectful)
                {
                    if (Context is null)
                    {
                        throw ScriptError.Script($"<{builtin.Name}> is not available while a module loads");
                    }

                    run = Context.Functions.GetValueOrDefault(builtin.Name) ?? run;
                }

                if (run is null)
                {
                    throw ScriptError.Script($"<{builtin.Name}> is not available");
                }

                return ScriptLimits.Check(run(new ScriptCall(element, args, this)));
            }

            var parameters = function.Parameters!;
            if (element.Name == function.Name && element.Attributes.Count > 0)
            {
                throw ScriptError.Script("calls of user functions take no attributes");
            }

            if (args.Count != parameters.Length)
            {
                throw ScriptError.Script($"{function.Name} takes {parameters.Length} arguments, got {args.Count}");
            }

            var scope = function.Env!;
            for (var i = 0; i < parameters.Length; i++)
            {
                scope = new ScriptEnv(scope, parameters[i], args[i]);
            }

            return EvalBlock(function.Body!, scope);
        }
        finally
        {
            _depth--;
        }
    }

    /// <summary>Evaluates <c>&lt;let&gt;</c> elements in order and returns the scope with all of them bound.</summary>
    internal ScriptEnv EvalBindings(IReadOnlyList<ScriptElement> lets, ScriptEnv env)
    {
        var scope = env;
        foreach (var element in lets)
        {
            var name = element.Attribute("name")!;
            var reader = new ScriptElement("get", new Dictionary<string, string> { ["name"] = name }, element.File, element.Line);
            var value = EvalBlock([element, reader], scope);
            scope = new ScriptEnv(scope, name, value);
        }

        return scope;
    }
}
