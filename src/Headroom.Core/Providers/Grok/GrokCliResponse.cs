using System.Text.Json;
using System.Text.Json.Nodes;
using Headroom.Core.Cli;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Grok;

/// <summary>Chooses the Grok CLI protocol and interprets modern usage responses.</summary>
public static class GrokCliResponse
{
    public static bool IsModern(CliResult result)
    {
        var version = result.ExitCode == 0 ? CliProcess.ParseVersion(result.StandardOutput) : null;
        if (version is null)
            throw new UsageProviderException("Could not determine the Grok CLI version; " +
                (CliProcess.FirstLine(result.StandardError) ?? "check that `grok --version` works."));
        return version.Major >= 2;
    }

    public static UsageSnapshot ParseUsage(CliResult result, DateTimeOffset now)
    {
        var output = result.StandardOutput.Trim();
        var error = result.StandardError.Trim();
        if (GrokUsageProvider.IsAuthenticationFailure(output) || GrokUsageProvider.IsAuthenticationFailure(error))
            throw new UsageProviderException("Not signed in to Grok. Run `grok login`.", UsageErrorKind.SignInRequired);
        if (result.ExitCode != 0)
            throw new UsageProviderException("Grok usage failed: " +
                (CliProcess.FirstLine(error) ?? CliProcess.FirstLine(output) ?? $"exit code {result.ExitCode}."));

        try
        {
            if (JsonNode.Parse(output) is JsonObject usage && usage["status"] is JsonValue)
                return GrokUsageJsonParser.Parse(usage, now);
        }
        catch (JsonException) { }

        if (output.Contains("team", StringComparison.OrdinalIgnoreCase) &&
            output.Contains("manag", StringComparison.OrdinalIgnoreCase))
            return new UsageSnapshot([], now, Note: CliProcess.FirstLine(output));

        throw new UsageProviderException("Grok returned an unrecognized usage response: " +
            (CliProcess.FirstLine(output) ?? CliProcess.FirstLine(error) ?? "empty output."));
    }
}
