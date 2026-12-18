using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Headroom.Core.Cli;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Grok;

/// <summary>
/// Parses the report printed by <c>grok usage --json</c>.
/// </summary>
public static class GrokUsageParser
{
    private const string TeamManagedMessage = "Usage limits are managed by your team.";

    /// <param name="exitCode">Exit code of grok; a failed run is classified from its output instead of parsed.</param>
    /// <param name="stderr">Standard error of grok, used only for failed runs.</param>
    public static UsageSnapshot Parse(string output, DateTimeOffset now, int exitCode = 0, string? stderr = null)
    {
        var stdout = output.Trim();
        if (exitCode != 0)
        {
            var detail = $"{stderr}\n{stdout}";
            if (IsAuthenticationFailure(detail))
            {
                throw new UsageProviderException("Not signed in to Grok. Run `grok login`.", UsageErrorKind.SignInRequired);
            }

            throw new UsageProviderException($"Grok usage failed: {CliProcess.FirstLine(detail) ?? $"exit code {exitCode}"}");
        }

        // Team-metered deployments print a plain sentence instead of JSON.
        if (stdout.Contains(TeamManagedMessage, StringComparison.OrdinalIgnoreCase))
        {
            return new UsageSnapshot([], now, Note: TeamManagedMessage);
        }

        JsonNode? root;
        try
        {
            root = JsonNode.Parse(stdout);
        }
        catch (JsonException ex)
        {
            throw new UsageProviderException("Grok returned an unreadable usage report.", ex);
        }

        if (root is not JsonObject report)
        {
            throw new UsageProviderException("Grok returned an unreadable usage report.");
        }

        var status = ReadString(report["status"]);
        if (status != "ok")
        {
            throw new UsageProviderException($"Grok usage report failed ({status ?? "unknown status"}).");
        }

        if (ReadDouble(report["usedPercent"]) is not { } used || !double.IsFinite(used))
        {
            throw new UsageProviderException("Grok reported no usage percentage.");
        }

        var window = new UsageWindow(
            null,
            PeriodLabel(ReadString(report["period"])),
            Math.Clamp(used, 0, 100),
            ReadDate(report["resetsAt"]));
        return new UsageSnapshot([window], now, Plan: ReadString(report["plan"]), Note: PartialFailureNote(report["partialFailure"]));
    }

    internal static bool IsAuthenticationFailure(string message) =>
        new[] { "not signed in", "not logged in", "not authenticated", "unauthenticated", "authentication required", "grok login" }
            .Any(m => message.Contains(m, StringComparison.OrdinalIgnoreCase));

    private static string PeriodLabel(string? period) =>
        string.IsNullOrEmpty(period) ? "Usage" : char.ToUpperInvariant(period[0]) + period[1..];

    private static string? PartialFailureNote(JsonNode? node)
    {
        if (node is null)
        {
            return null;
        }

        // Only a plain message is shown; structured details are not meant for display.
        return ReadString(node) is { Length: > 0 } message
            ? $"Some Grok usage information could not be retrieved: {message}"
            : "Some Grok usage information could not be retrieved.";
    }

    private static string? ReadString(JsonNode? node) =>
        node is JsonValue value && value.TryGetValue<string>(out var text) ? text : null;

    private static double? ReadDouble(JsonNode? node) =>
        node is JsonValue value && value.GetValueKind() == JsonValueKind.Number ? value.GetValue<double>() : null;

    private static DateTimeOffset? ReadDate(JsonNode? node) =>
        ReadString(node) is { } text &&
        DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date)
            ? date
            : null;
}
