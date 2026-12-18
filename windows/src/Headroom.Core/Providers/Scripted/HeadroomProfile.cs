using System.Text;
using Headroom.Core.Script;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Scripted;

/// <summary>The Headroom profile <c>headroom/1</c> (core/PROFILE.md): host functions, provider modules and results.</summary>
public static class HeadroomProfile
{
    public const string Name = "headroom/1";
    public const int MaxText = 500;

    public static readonly TimeSpan FetchDeadline = TimeSpan.FromSeconds(180);

    public static readonly IReadOnlyList<string> ProbeNames =
    [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ];

    /// <summary>
    /// Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters and
    /// bidirectional controls become <c>?</c>, and it is cut to <see cref="MaxText"/> characters (PROFILE.md §3).
    /// </summary>
    public static string DisplayText(string text)
    {
        var builder = new StringBuilder(Math.Min(text.Length, MaxText + 1));
        var count = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            if (count == MaxText)
            {
                // The last character kept was a single UTF-16 unit or a pair; drop it whole.
                builder.Length -= builder.Length >= 2 && char.IsLowSurrogate(builder[^1]) ? 2 : 1;
                builder.Append('…');
                break;
            }

            var value = rune.Value;
            if (value is 0x09 or 0x0A or 0x0D)
            {
                builder.Append(' ');
            }
            else if (value is <= 0x1F or (>= 0x7F and <= 0x9F) or 0x061C or 0x200E or 0x200F or (>= 0x202A and <= 0x202E) or (>= 0x2066 and <= 0x2069))
            {
                builder.Append('?');
            }
            else
            {
                builder.Append(rune.ToString());
            }

            count++;
        }

        return builder.ToString();
    }

    /// <summary>An engine with the profile's host functions and its prelude.</summary>
    public static ScriptEngine CreateEngine(byte[] prelude)
    {
        var engine = new ScriptEngine(Name);
        engine.Register("parse-reset", 1, 1, call =>
        {
            var context = call.Context;
            var reset = ScriptResetParser.TryParse(
                call.String(0), context?.Now() ?? DateTimeOffset.UtcNow, context?.TimeZone ?? TimeZoneInfo.Local);
            return reset is { } time ? ScriptTime.Format(time) : null;
        });
        foreach (var probe in ProbeNames)
        {
            // Each fetch supplies the probes through its context.
            engine.Register(probe, 0, 0, effectful: true);
        }

        engine.LoadPrelude(prelude, "prelude.xml");
        return engine;
    }
}

/// <summary>A loaded provider module (PROFILE.md §2).</summary>
public sealed class ScriptProviderDocument
{
    private static readonly string[] AllowedKeys = ["id", "name", "binary", "override-env", "pause-when-signed-out"];

    public ScriptProviderDocument(ScriptModule module)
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
        if (module.Value("fetch") is not ScriptFunction { Parameters.Length: 0 })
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

/// <summary>Converts the map returned by <c>fetch</c> into a snapshot (PROFILE.md §3).</summary>
public static class ScriptResult
{
    private static readonly string[] ResultKeys = ["windows", "account", "plan", "note"];
    private static readonly string[] WindowKeys = ["label", "used", "group", "resets-at", "reset-text"];

    public static UsageSnapshot Snapshot(object? value, DateTimeOffset fetchedAt)
    {
        if (value is not ScriptMap map)
        {
            throw ScriptError.Script($"fetch must return a map, not {ScriptValue.TypeName(value)}");
        }

        CheckKeys(map, ResultKeys, "result");
        var windows = new List<UsageWindow>();
        switch (map["windows"])
        {
            case null:
                break;
            case IReadOnlyList<object?> items:
                foreach (var item in items)
                {
                    windows.Add(Window(item as ScriptMap ?? throw ScriptError.Script("a window must be a map")));
                }

                break;
            default:
                throw ScriptError.Script("windows must be a list");
        }

        return new UsageSnapshot(
            windows, fetchedAt, OptionalString(map, "account"), OptionalString(map, "plan"), OptionalString(map, "note"));
    }

    private static UsageWindow Window(ScriptMap map)
    {
        CheckKeys(map, WindowKeys, "window");
        if (map["label"] is not string label)
        {
            throw ScriptError.Script("a window needs a string label");
        }

        if (map["used"] is not double used)
        {
            throw ScriptError.Script("a window needs a number used");
        }

        DateTimeOffset? resetsAt = null;
        if (OptionalString(map, "resets-at") is { } text)
        {
            resetsAt = ScriptTime.ParseFormatted(text) ??
                throw ScriptError.Script($"resets-at must be YYYY-MM-DDTHH:MM:SSZ, not {text}");
        }

        return new UsageWindow(
            OptionalString(map, "group"), HeadroomProfile.DisplayText(label), Math.Clamp(used, 0, 100), resetsAt,
            OptionalString(map, "reset-text"));
    }

    private static void CheckKeys(ScriptMap map, string[] allowed, string what)
    {
        if (map.Keys.FirstOrDefault(key => !allowed.Contains(key)) is { } unknown)
        {
            throw ScriptError.Script($"unknown {what} key {unknown}");
        }
    }

    private static string? OptionalString(ScriptMap map, string key) => map[key] switch
    {
        null => null,
        string value => HeadroomProfile.DisplayText(value),
        var other => throw ScriptError.Script($"{key} must be a string or null, not {ScriptValue.TypeName(other)}"),
    };
}
