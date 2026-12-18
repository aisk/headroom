using System.Globalization;
using System.Text.RegularExpressions;
using Headroom.Core.Cli;
using Headroom.Script;

namespace Headroom.Core.Probes;

/// <summary>
/// The Windows probes (PROFILE.md §5). One session serves one fetch: it locates binaries and caches versions.
/// Probes run on the script's thread, so they wait for their processes synchronously.
/// </summary>
public sealed partial class WindowsProbeSession(CancellationToken cancellationToken)
{
    internal sealed record Cli(string Binary, string? OverrideVariable, string Name, (long Major, long Minor, long Patch)? Minimum, TimeSpan VersionTimeout);

    private static readonly Cli Grok = new("grok", null, "Grok CLI", (2, 0, 0), TimeSpan.FromSeconds(15));
    private static readonly Cli Agy = new("agy", "ANTIGRAVITY_CLI_PATH", "agy CLI", (1, 1, 11), TimeSpan.FromSeconds(10));
    private static readonly Cli Claude = new("claude", null, "Claude Code", (2, 0, 0), TimeSpan.FromSeconds(15));
    private static readonly Cli Codex = new("codex", null, "Codex CLI", null, TimeSpan.Zero);

    /// <summary>
    /// The host's own table of what each provider runs (PROFILE.md §9): the probes take binaries from here, never
    /// from the scripts. Tests check that the scripts' metadata agrees.
    /// </summary>
    internal static readonly IReadOnlyDictionary<string, Cli> Clis = new Dictionary<string, Cli>(StringComparer.Ordinal)
    {
        ["antigravity"] = Agy,
        ["claude"] = Claude,
        ["codex"] = Codex,
        ["grok"] = Grok,
    };

    private const string ClaudeProbeDirectoryName = "ClaudeProbe";
    private const string ClaudeProbeSettings = """{"remoteControlAtStartup":false,"disableAllHooks":true}""";

    private readonly Dictionary<string, string> _located = new(StringComparer.Ordinal);
    private readonly Dictionary<string, string?> _versions = new(StringComparer.Ordinal);
    private string? _agyDirectory;
    private bool _claudeRan;

    [GeneratedRegex(@"([0-9]+)\.([0-9]+)(?:\.([0-9]+))?")]
    private static partial Regex VersionPattern();

    /// <summary>The probes, as implementations of the profile's effectful host functions.</summary>
    public IReadOnlyDictionary<string, ScriptImplementation> Functions() => new Dictionary<string, ScriptImplementation>(StringComparer.Ordinal)
    {
        ["grok-version"] = Probe(() => Version(Grok)),
        ["grok-usage"] = Probe(GrokUsage),
        ["agy-version"] = Probe(() => Version(Agy)),
        ["agy-usage"] = Probe(AgyUsage),
        ["claude-version"] = Probe(() => Version(Claude)),
        ["claude-auth-status"] = Probe(ClaudeAuthStatus),
        ["claude-usage"] = Probe(ClaudeUsage),
        ["codex-usage"] = Probe(CodexUsage),
    };

    /// <summary>
    /// A probe as a host function. Its own failures are already script errors; anything else it runs into
    /// (a file it cannot write, a directory it cannot create) becomes a <c>general</c> error, which scripts
    /// can catch, instead of escaping the language.
    /// </summary>
    private static ScriptImplementation Probe(Func<object?> body) => _ =>
    {
        try
        {
            return body();
        }
        catch (Exception ex) when (ex is not ScriptError and not OperationCanceledException)
        {
            throw new ScriptError("general", ex.Message);
        }
    };

    /// <summary>Removes what the fetch left behind: the agy temp directory and Claude's probe transcripts.</summary>
    public void Close()
    {
        if (_agyDirectory is not null)
        {
            try
            {
                Directory.Delete(_agyDirectory, recursive: true);
            }
            catch (Exception)
            {
                // Leftover temp directories are harmless; the OS cleans them up eventually.
            }
        }

        if (_claudeRan)
        {
            CleanupClaudeTranscripts(ClaudeProbeDirectory);
        }
    }

    // Common

    private string Locate(Cli cli)
    {
        if (_located.TryGetValue(cli.Binary, out var path))
        {
            return path;
        }

        path = CliLocator.Find(cli.Binary, cli.OverrideVariable) ?? throw new ScriptError("not-found", $"{cli.Name} not found.");
        _located[cli.Binary] = path;
        return path;
    }

    private (string? WorkingDirectory, Dictionary<string, string?> Environment) Context(Cli cli)
    {
        var environment = new Dictionary<string, string?>(StringComparer.OrdinalIgnoreCase)
        {
            // So npm shims find node even when the app started with a stale PATH.
            ["PATH"] = CliLocator.SearchPath,
        };
        if (ReferenceEquals(cli, Agy))
        {
            var directory = AgyProbeDirectory();
            // A launcher that always fails keeps a background probe from opening browser sign-in tabs.
            var launcher = Path.Combine(directory, "no-browser.cmd");
            if (!File.Exists(launcher))
            {
                File.WriteAllText(launcher, "@exit /b 1\r\n");
            }

            // Passive probes must never trigger a CLI self-update. agy only accepts the literal "true".
            environment["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true";
            environment["BROWSER"] = launcher;
            environment["NO_COLOR"] = "1";
            return (directory, environment);
        }

        if (ReferenceEquals(cli, Claude))
        {
            _claudeRan = true;
            return (ClaudeProbeDirectory, environment);
        }

        return (null, environment);
    }

    private ScriptMap Run(Cli cli, IReadOnlyList<string> arguments, (string? WorkingDirectory, Dictionary<string, string?> Environment) context, TimeSpan timeout)
    {
        var executable = Locate(cli);
        CliResult result;
        try
        {
            var info = CliProcess.CreateStartInfo(executable, arguments, context.WorkingDirectory, context.Environment);
            result = CliProcess.RunAsync(info, timeout, cancellationToken).GetAwaiter().GetResult();
        }
        catch (CliTimeoutException)
        {
            throw new ScriptError("timeout", $"{Path.GetFileNameWithoutExtension(executable)} timed out after {timeout.TotalSeconds:0}s.");
        }
        catch (CliStartException ex)
        {
            // The file name of what was started: cmd.exe for a batch file, which says nothing to the user.
            throw new ScriptError("general", $"Failed to start {Path.GetFileName(executable)}: {ex.Reason}");
        }

        return new ScriptMap(
        [
            KeyValuePair.Create<string, object?>("code", (double)result.ExitCode),
            KeyValuePair.Create<string, object?>("stdout", result.StandardOutput),
            KeyValuePair.Create<string, object?>("stderr", result.StandardError),
        ]);
    }

    private string? Version(Cli cli)
    {
        if (_versions.TryGetValue(cli.Binary, out var cached))
        {
            return cached;
        }

        var result = Run(cli, ["--version"], Context(cli), cli.VersionTimeout);
        var version = ParseVersion(result["stdout"] as string) is (var major, var minor, var patch) ? $"{major}.{minor}.{patch}" : null;
        _versions[cli.Binary] = version;
        return version;
    }

    /// <summary>The first <c>major.minor[.patch]</c> in the first 200 characters, as in the prelude's <c>version</c>.</summary>
    internal static (long Major, long Minor, long Patch)? ParseVersion(string? text)
    {
        if (text is null)
        {
            return null;
        }

        var match = VersionPattern().Match(text.Length > 200 ? text[..200] : text);
        if (!match.Success ||
            !long.TryParse(match.Groups[1].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var major) ||
            !long.TryParse(match.Groups[2].Value, NumberStyles.None, CultureInfo.InvariantCulture, out var minor))
        {
            return null;
        }

        long patch = 0;
        if (match.Groups[3].Success && !long.TryParse(match.Groups[3].Value, NumberStyles.None, CultureInfo.InvariantCulture, out patch))
        {
            return null;
        }

        return (major, minor, patch);
    }

    /// <summary>The host-side version gate: never run a main command on an unknown or old CLI.</summary>
    private void RequireVersion(Cli cli, string probe)
    {
        if (cli.Minimum is not (var major, var minor, var patch))
        {
            return;
        }

        var found = ParseVersion(Version(cli));
        if (found is not { } version || version.CompareTo((major, minor, patch)) < 0)
        {
            var text = found is (var a, var b, var c) ? $"{a}.{b}.{c}" : "an unknown version";
            throw ScriptError.Script(
                $"{probe} needs {cli.Name} {major}.{minor}.{patch} or later (found {text}); check the version first");
        }
    }

    // Grok

    private ScriptMap GrokUsage()
    {
        RequireVersion(Grok, "grok-usage");
        return Run(Grok, ["usage", "--json"], Context(Grok), TimeSpan.FromSeconds(30));
    }

    // Antigravity

    private string AgyProbeDirectory() => _agyDirectory ??= Directory.CreateTempSubdirectory("headroom-agy-").FullName;

    private ScriptMap AgyUsage()
    {
        RequireVersion(Agy, "agy-usage");
        return Run(Agy, ["-p", "/usage", "--output-format", "json"], Context(Agy), TimeSpan.FromSeconds(90));
    }

    // Claude Code

    /// <summary>The directory the Claude probes run in, created on first use: <c>%LOCALAPPDATA%\Headroom\ClaudeProbe</c>.</summary>
    private static string ClaudeProbeDirectory
    {
        get
        {
            var directory = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Headroom", ClaudeProbeDirectoryName);
            Directory.CreateDirectory(directory);
            return directory;
        }
    }

    /// <summary>Claude Code names a project folder after its path with every character that is not an ASCII letter or digit replaced by "-".</summary>
    internal static string ClaudeProjectName(string probeDirectory) =>
        string.Concat(Path.GetFullPath(probeDirectory).Select(c => char.IsAsciiLetterOrDigit(c) ? c : '-'));

    /// <summary>
    /// Claude Code records every run as a project transcript. Remove the ones created by the probe directory so
    /// background polling does not clutter the user's history.
    /// </summary>
    private static void CleanupClaudeTranscripts(string probeDirectory)
    {
        try
        {
            var configDirectory = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR");
            if (string.IsNullOrWhiteSpace(configDirectory))
            {
                configDirectory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".claude");
            }

            var projectName = ClaudeProjectName(probeDirectory);
            // Only ever delete the folder that belongs to our own probe directory.
            if (!projectName.EndsWith("-Headroom-" + ClaudeProbeDirectoryName, StringComparison.Ordinal))
            {
                return;
            }

            var projectDirectory = Path.Combine(configDirectory, "projects", projectName);
            if (Directory.Exists(projectDirectory))
            {
                Directory.Delete(projectDirectory, recursive: true);
            }
        }
        catch (Exception)
        {
            // Best effort; a leftover transcript is harmless.
        }
    }

    private ScriptMap ClaudeAuthStatus()
    {
        RequireVersion(Claude, "claude-auth-status");
        return Run(Claude, ["auth", "status", "--json"], Context(Claude), TimeSpan.FromSeconds(15));
    }

    private ScriptMap ClaudeUsage()
    {
        RequireVersion(Claude, "claude-usage");
        var context = Context(Claude);
        var settings = Path.Combine(ClaudeProbeDirectory, "probe-settings.json");
        File.WriteAllText(settings, ClaudeProbeSettings);
        context.Environment["NO_COLOR"] = "1";
        // --strict-mcp-config skips the user's MCP servers; the settings disable hooks and remote control
        // for this process only, leaving saved settings untouched.
        return Run(Claude, ["--strict-mcp-config", "--settings", settings, "/usage"], context, TimeSpan.FromSeconds(60));
    }

    // Codex

    private ScriptMap CodexUsage()
    {
        var executable = Locate(Codex);
        // Read-only sandbox and no approvals: the server is only used for account queries.
        var rpc = JsonRpcClient.Start(
            executable, ["-s", "read-only", "-a", "never", "app-server"], "codex app-server", Context(Codex).Environment);
        using var kill = cancellationToken.Register(rpc.Kill);
        try
        {
            var clientInfo = new ScriptMap(
            [
                KeyValuePair.Create<string, object?>("clientInfo", new ScriptMap(
                [
                    KeyValuePair.Create<string, object?>("name", "headroom"),
                    KeyValuePair.Create<string, object?>("version", "0.1.0"),
                ])),
            ]);
            rpc.Request("initialize", clientInfo, TimeSpan.FromSeconds(30), cancellationToken);
            rpc.Notify("initialized");
            var (account, accountError) = Capture(() => rpc.Request("account/read", new ScriptMap(), TimeSpan.FromSeconds(20), cancellationToken));
            var (limits, limitsError) = Capture(() => rpc.Request("account/rateLimits/read", null, TimeSpan.FromSeconds(20), cancellationToken));
            return new ScriptMap(
            [
                KeyValuePair.Create("account", account), KeyValuePair.Create("account-error", accountError),
                KeyValuePair.Create("rate-limits", limits), KeyValuePair.Create("rate-limits-error", limitsError),
            ]);
        }
        finally
        {
            rpc.Close();
        }
    }

    /// <summary>Runs a request and returns its result or its failure as <c>{kind, message}</c>.</summary>
    private static (object? Result, object? Error) Capture(Func<object?> body)
    {
        try
        {
            return (body(), null);
        }
        catch (ScriptError error) when (error.Kind != "script")
        {
            return (null, new ScriptMap(
            [
                KeyValuePair.Create<string, object?>("kind", error.Kind),
                KeyValuePair.Create<string, object?>("message", error.Message),
            ]));
        }
    }
}
