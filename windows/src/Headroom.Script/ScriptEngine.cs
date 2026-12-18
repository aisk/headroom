namespace Headroom.Script;

/// <summary>
/// The embedding interface (SPEC §6): built-ins, registered host functions and preludes, shared by every module
/// loaded with the engine. Register host functions first, then load preludes, then modules.
/// </summary>
public sealed class ScriptEngine
{
    public const string LanguageVersion = "1";

    private readonly Dictionary<string, ScriptBuiltin> _functions = ScriptBuiltins.StandardLibrary();
    private readonly ScriptEnv _builtinEnv = new(null);
    private readonly HashSet<string> _preludeNames = new(StringComparer.Ordinal);
    private bool _sealed;
    private bool _loadedModule;

    public ScriptEngine(string? profile = null)
    {
        Profile = profile;
        GlobalEnv = new ScriptEnv(_builtinEnv);
    }

    public string? Profile { get; }

    public ScriptEnv GlobalEnv { get; }

    internal IReadOnlyDictionary<string, ScriptBuiltin> Functions => _functions;

    internal IReadOnlySet<string> Reserved =>
        ScriptValidator.SpecialForms.Keys.Concat(_functions.Keys).Concat(_preludeNames).ToHashSet(StringComparer.Ordinal);

    /// <summary>Adds a host function (SPEC §6.1). Effectful ones may leave <paramref name="run"/> to each call's context.</summary>
    public void Register(
        string name, int minArgs, int? maxArgs, ScriptImplementation? run = null, bool effectful = false, IReadOnlyCollection<string>? attributes = null)
    {
        if (_sealed)
        {
            throw new InvalidOperationException("Register host functions before loading documents.");
        }

        if (ScriptValidator.SpecialForms.ContainsKey(name) || _functions.ContainsKey(name))
        {
            throw new InvalidOperationException($"{name} is already defined.");
        }

        if (run is null && !effectful)
        {
            throw new InvalidOperationException($"Pure host function {name} needs an implementation.");
        }

        _functions[name] = new ScriptBuiltin(name, minArgs, maxArgs, attributes ?? [], effectful, run);
    }

    private void Seal()
    {
        if (_sealed)
        {
            return;
        }

        _sealed = true;
        foreach (var (name, builtin) in _functions)
        {
            _builtinEnv.Set(name, new ScriptFunction(name, builtin));
        }
    }

    /// <summary>Parses a module and runs the static checks; returns its <c>&lt;let&gt;</c> elements.</summary>
    private List<ScriptElement> Parse(byte[] data, string file)
    {
        Seal();
        var root = ScriptDocumentParser.Parse(data, file);
        if (root.Name != "module")
        {
            throw root.Error("the root must be <module>");
        }

        var unknown = root.Attributes.Keys.Where(key => key is not ("lang" or "profile")).Order(StringComparer.Ordinal).FirstOrDefault();
        if (unknown is not null)
        {
            throw root.Error($"unknown attribute {unknown} on <module>");
        }

        var lang = root.Attribute("lang");
        if (lang != LanguageVersion)
        {
            throw root.Error($"lang must be {LanguageVersion}, not {lang ?? "missing"}");
        }

        var moduleProfile = root.Attribute("profile");
        if (moduleProfile != Profile)
        {
            var expected = Profile is null ? "no profile" : $"profile {Profile}";
            throw root.Error($"this host runs modules with {expected}, not {moduleProfile ?? "none"}");
        }

        var lets = new List<ScriptElement>();
        foreach (var node in root.Children)
        {
            if (node is not ScriptElement { Name: "let" } element)
            {
                throw root.Error("<module> may only contain <let> elements");
            }

            if (element.Attribute("name") is null)
            {
                throw element.Error("<let> needs a name");
            }

            lets.Add(element);
        }

        ScriptValidator.Validate(root.Children, Reserved, _functions);
        return lets;
    }

    /// <summary>Loads a module whose bindings join the global scope. Preludes come before every other module.</summary>
    public void LoadPrelude(byte[] data, string file)
    {
        if (_loadedModule)
        {
            throw new InvalidOperationException("Load preludes before modules.");
        }

        var lets = Parse(data, file);
        var scope = ScriptThread.Run(() => new ScriptInterpreter(null).EvalBindings(lets, new ScriptEnv(GlobalEnv)));
        foreach (var element in lets)
        {
            var name = element.Attribute("name")!;
            scope.TryLookup(name, out var value);
            GlobalEnv.Set(name, value);
            _preludeNames.Add(name);
        }
    }

    /// <summary>Loads a module: checks it and evaluates its bindings, with effectful functions unavailable.</summary>
    public ScriptModule Load(byte[] data, string file)
    {
        _loadedModule = true;
        var lets = Parse(data, file);
        var env = ScriptThread.Run(() => new ScriptInterpreter(null).EvalBindings(lets, new ScriptEnv(GlobalEnv)));
        var bindings = new Dictionary<string, ScriptElement>(StringComparer.Ordinal);
        foreach (var element in lets)
        {
            bindings[element.Attribute("name")!] = element;
        }

        return new ScriptModule(file, bindings, env);
    }

    /// <summary>Checks and evaluates a block in a fresh scope inside the global scope (used by tests).</summary>
    public object? Evaluate(IReadOnlyList<object> block, ScriptContext context)
    {
        Seal();
        ScriptValidator.Validate(block, Reserved, _functions);
        return ScriptThread.Run(() => new ScriptInterpreter(context).EvalBlock(block, new ScriptEnv(GlobalEnv)));
    }
}
