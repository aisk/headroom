using Headroom.Core.Cli;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Grok;

/// <summary>
/// Reads Grok usage through the official non-interactive report: <c>grok usage --json</c>.
/// The report is a local subcommand, so no session is created and no prompt is sent.
/// </summary>
public sealed class GrokUsageProvider : IUsageProvider
{
    // `grok usage` ships with the 2.0 CLI. Older builds might treat "usage" as a prompt, so they are not supported.
    private static readonly Version MinimumVersion = new(2, 0, 0);

    public string Id => "grok";

    public string DisplayName => "Grok";

    public bool IsInstalled() => CliLocator.Find("grok") is not null;

    public async Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken)
    {
        var executable = CliLocator.Find("grok")
            ?? throw new UsageProviderException("Grok CLI not found. Install Grok Build and run `grok login`.");

        var versionResult = await CliProcess.RunAsync(
            CliProcess.CreateStartInfo(executable, ["--version"]),
            TimeSpan.FromSeconds(15),
            cancellationToken).ConfigureAwait(false);
        var version = CliProcess.ParseVersion(versionResult.StandardOutput);
        if (version is null)
        {
            throw new UsageProviderException("Could not determine the Grok CLI version; skipping the usage report.");
        }

        if (version < MinimumVersion)
        {
            throw new UsageProviderException(
                $"Grok CLI {version} is too old for usage reports; run `grok update` to get {MinimumVersion} or later.");
        }

        var result = await CliProcess.RunAsync(
            CliProcess.CreateStartInfo(executable, ["usage", "--json"]),
            TimeSpan.FromSeconds(30),
            cancellationToken).ConfigureAwait(false);
        return GrokUsageParser.Parse(result.StandardOutput, DateTimeOffset.Now, result.ExitCode, result.StandardError);
    }
}
