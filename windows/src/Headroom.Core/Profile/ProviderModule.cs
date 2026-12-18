using Headroom.Script;

namespace Headroom.Core.Profile;

/// <summary>A loaded provider module (PROFILE.md §2).</summary>
public sealed class ProviderModule
{
    private static readonly string[] AllowedKeys = ["id", "name", "binary", "override-env", "pause-when-signed-out"];

    public ProviderModule(ScriptModule module)
    {
        ScriptError Fail(string message) => ScriptError.Script($"{module.File}: {message}");

        if (!module.Has("provider") || !module.Has("fetch"))
        {
            throw Fail("a provider module binds provider and fetch");
        }

        if (module.Value("provider") is not ScriptMap metadata)
        {
            throw Fail("provider must be a map");
        }

        if (metadata.Keys.FirstOrDefault(key => !AllowedKeys.Contains(key)) is { } unknown)
        {
            throw Fail($"unknown provider key {unknown}");
        }

        if (metadata["id"] is not string id || metadata["name"] is not string name || metadata["binary"] is not string binary)
        {
            throw Fail("provider needs string id, name and binary");
        }

        OverrideEnvironmentVariable = metadata["override-env"] switch
        {
            null => null,
            string variable => variable,
            _ => throw Fail("override-env must be a string"),
        };
        PauseWhenSignedOut = metadata["pause-when-signed-out"] switch
        {
            null => false,
            bool pause => pause,
            _ => throw Fail("pause-when-signed-out must be a bool"),
        };
        if (module.Value("fetch") is not ScriptFunction { ParameterCount: 0 })
        {
            throw Fail("fetch must be a function without parameters");
        }

        Id = id;
        Name = name;
        Binary = binary;
        Module = module;
    }

    public string Id { get; }

    public string Name { get; }

    public string Binary { get; }

    public string? OverrideEnvironmentVariable { get; }

    public bool PauseWhenSignedOut { get; }

    public ScriptModule Module { get; }

    /// <summary>Calls <c>fetch</c> and returns its raw value.</summary>
    public Task<object?> EvaluateAsync(ScriptContext context) => Module.CallAsync("fetch", [], context);
}
