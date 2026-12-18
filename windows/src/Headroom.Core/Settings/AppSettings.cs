using System.Text.Json;
using System.Text.Json.Serialization;

namespace Headroom.Core.Settings;

/// <summary>
/// User preferences, stored as JSON under %LOCALAPPDATA%\Headroom.
/// </summary>
public sealed class AppSettings
{
    public const int DefaultRefreshIntervalMinutes = 5;

    /// <summary>Choices offered for automatic refresh; 0 means manual refresh only.</summary>
    public static IReadOnlyList<int> RefreshIntervalChoices { get; } = [0, 1, 2, 5, 10, 15, 30, 60];

    /// <summary>Ids of providers the user turned off; they are hidden and never polled.</summary>
    public List<string> DisabledProviders { get; set; } = [];

    /// <summary>Minutes between automatic refreshes; 0 turns automatic refresh off.</summary>
    public int RefreshIntervalMinutes { get; set; } = DefaultRefreshIntervalMinutes;

    /// <summary>Refresh data older than two minutes when the panel is opened.</summary>
    public bool RefreshOnOpen { get; set; } = true;

    [JsonIgnore]
    public TimeSpan? RefreshInterval => RefreshIntervalMinutes > 0 ? TimeSpan.FromMinutes(RefreshIntervalMinutes) : null;

    public bool IsProviderEnabled(string id) => !DisabledProviders.Contains(id, StringComparer.OrdinalIgnoreCase);

    public void SetProviderEnabled(string id, bool enabled)
    {
        DisabledProviders.RemoveAll(p => string.Equals(p, id, StringComparison.OrdinalIgnoreCase));
        if (!enabled)
        {
            DisabledProviders.Add(id);
        }
    }

    public static AppSettings Parse(string json)
    {
        var settings = JsonSerializer.Deserialize(json, AppSettingsJsonContext.Default.AppSettings) ?? new AppSettings();
        settings.DisabledProviders ??= [];
        if (settings.RefreshIntervalMinutes < 0)
        {
            settings.RefreshIntervalMinutes = DefaultRefreshIntervalMinutes;
        }

        return settings;
    }

    public string ToJson() => JsonSerializer.Serialize(this, AppSettingsJsonContext.Default.AppSettings);
}
