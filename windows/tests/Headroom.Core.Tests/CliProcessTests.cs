using System.Diagnostics;
using Headroom.Core.Cli;
using Headroom.Core.Probes;
using Headroom.Script;

namespace Headroom.Core.Tests;

/// <summary>Runs real processes: batch files stand in for the npm shims most CLIs install on Windows.</summary>
public sealed class CliProcessTests : IDisposable
{
    private readonly string _directory = Directory.CreateTempSubdirectory("headroom-cli-test-").FullName;

    public void Dispose() => Directory.Delete(_directory, recursive: true);

    private string Batch(string name, string body)
    {
        var path = Path.Combine(_directory, name + ".cmd");
        File.WriteAllText(path, "@echo off\r\n" + body.ReplaceLineEndings("\r\n"));
        return path;
    }

    private static Task<CliResult> Run(string executable, IReadOnlyList<string> arguments, TimeSpan timeout) =>
        CliProcess.RunAsync(CliProcess.CreateStartInfo(executable, arguments), timeout, CancellationToken.None);

    [Fact]
    public async Task ReturnsTheExitCodeAndBothStreams()
    {
        var result = await Run(Batch("both", "echo out\necho err 1>&2\nexit /b 3"), [], TimeSpan.FromSeconds(10));

        Assert.Equal(new CliResult(3, "out\r\n", "err \r\n"), result);
    }

    [Fact]
    public async Task QuotesArgumentsForBatchFiles()
    {
        // cmd.exe would otherwise split "a b" and run "d" as a second command.
        var result = await Run(Batch("echo args", "echo [%1] [%2] [%3]"), ["a b", "c&d", "plain"], TimeSpan.FromSeconds(10));

        Assert.Equal("[\"a b\"] [\"c&d\"] [plain]\r\n", result.StandardOutput);
    }

    [Fact]
    public async Task KillsTheProcessTreeOnTimeout()
    {
        var started = Stopwatch.StartNew();
        var error = await Assert.ThrowsAsync<CliTimeoutException>(
            () => Run(Batch("slow", "ping -n 30 127.0.0.1 >nul"), [], TimeSpan.FromSeconds(1)));

        Assert.Equal(TimeSpan.FromSeconds(1), error.Timeout);
        // The child ping holds the output pipes; returning at all means the tree was killed.
        Assert.True(started.Elapsed < TimeSpan.FromSeconds(10), $"took {started.Elapsed}");
    }

    [Fact]
    public async Task ReportsAProgramThatCannotStart()
    {
        var error = await Assert.ThrowsAsync<CliStartException>(
            () => Run(Path.Combine(_directory, "missing.exe"), [], TimeSpan.FromSeconds(10)));

        Assert.Equal("missing.exe", error.FileName);
    }

    [Fact]
    public void RpcServerThatExitsReportsItsError()
    {
        var server = Batch("server", "echo ERROR bad config 1>&2\nexit /b 1");
        var rpc = JsonRpcClient.Start(server, [], "codex app-server", new Dictionary<string, string?>());
        try
        {
            var error = Assert.Throws<ScriptError>(
                () => rpc.Request("initialize", new ScriptMap(), TimeSpan.FromSeconds(10), CancellationToken.None));

            Assert.Equal(("general", "codex app-server exited: ERROR bad config"), (error.Kind, error.Message));
        }
        finally
        {
            rpc.Close();
        }
    }
}
