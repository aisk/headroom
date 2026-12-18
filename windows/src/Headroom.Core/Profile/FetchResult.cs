using Headroom.Script;
using Headroom.Core.Usage;

namespace Headroom.Core.Profile;

/// <summary>Converts the map returned by <c>fetch</c> into a snapshot (PROFILE.md §3).</summary>
public static class FetchResult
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
