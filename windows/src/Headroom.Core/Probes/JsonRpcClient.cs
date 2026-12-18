using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Threading.Channels;
using Headroom.Core.Cli;
using Headroom.Script;

namespace Headroom.Core.Probes;

/// <summary>A newline-delimited JSON-RPC 2.0 client whose results keep JSON object order (PROFILE.md §5.6).</summary>
internal sealed class JsonRpcClient
{
    private readonly Process _process;
    private readonly string _label;
    private readonly Channel<string> _lines = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });
    private readonly StringBuilder _stderr = new();
    private readonly TaskCompletionSource _stderrClosed = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private int _nextId;

    private JsonRpcClient(Process process, string label)
    {
        _process = process;
        _label = label;
    }

    public static JsonRpcClient Start(string executable, IReadOnlyList<string> arguments, string label, IReadOnlyDictionary<string, string?> environment)
    {
        var process = new Process { StartInfo = CliProcess.CreateStartInfo(executable, arguments, null, environment) };
        var client = new JsonRpcClient(process, label);
        process.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is null)
            {
                client._stderrClosed.TrySetResult();
                return;
            }

            lock (client._stderr)
            {
                if (client._stderr.Length < 16 * 1024)
                {
                    client._stderr.Append(e.Data).Append('\n');
                }
            }
        };

        try
        {
            process.Start();
        }
        catch (Win32Exception ex)
        {
            process.Dispose();
            throw new ScriptError("general", $"Failed to start {Path.GetFileName(executable)}: {ex.Message}");
        }

        process.BeginErrorReadLine();
        _ = Task.Run(client.PumpAsync);
        return client;
    }

    /// <summary>Reads standard output into the line channel until it ends.</summary>
    private async Task PumpAsync()
    {
        try
        {
            while (await _process.StandardOutput.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                _lines.Writer.TryWrite(line);
            }
        }
        catch (Exception)
        {
            // The process was killed or its pipe closed; either way there is no more output.
        }
        finally
        {
            _lines.Writer.TryComplete();
        }
    }

    public void Notify(string method) =>
        Write(new ScriptMap([KeyValuePair.Create<string, object?>("jsonrpc", "2.0"), KeyValuePair.Create<string, object?>("method", method)]));

    public object? Request(string method, object? parameters, TimeSpan timeout, CancellationToken cancellationToken)
    {
        var id = ++_nextId;
        var message = new ScriptMap(
        [
            KeyValuePair.Create<string, object?>("jsonrpc", "2.0"),
            KeyValuePair.Create<string, object?>("id", (double)id),
            KeyValuePair.Create<string, object?>("method", method),
        ]);
        if (parameters is not null)
        {
            message = message.With("params", parameters);
        }

        Write(message);
        using var timeoutSource = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutSource.CancelAfter(timeout);
        try
        {
            return ReadResponseAsync(id, method, timeoutSource.Token).GetAwaiter().GetResult();
        }
        catch (OperationCanceledException) when (!cancellationToken.IsCancellationRequested)
        {
            throw new ScriptError("timeout", $"{_label} did not answer {method} within {timeout.TotalSeconds:0}s.");
        }
    }

    private async Task<object?> ReadResponseAsync(int id, string method, CancellationToken cancellationToken)
    {
        while (true)
        {
            string line;
            try
            {
                line = await _lines.Reader.ReadAsync(cancellationToken).ConfigureAwait(false);
            }
            catch (ChannelClosedException)
            {
                HasExited();
                throw ExitedError();
            }

            // Skip non-JSON output, notifications, server-initiated requests and responses to other requests.
            ScriptMap? response;
            try
            {
                response = ScriptJson.Parse(line) as ScriptMap;
            }
            catch (ScriptError)
            {
                continue;
            }

            if (response is null || response["id"] is not double responseId || responseId != id || response.ContainsKey("method"))
            {
                continue;
            }

            if (response["error"] is ScriptMap details)
            {
                var detail = details["message"] as string ?? ScriptJson.Encode(details);
                throw new ScriptError("rpc", $"{method}: {detail}");
            }

            return response["result"];
        }
    }

    private void Write(ScriptMap message)
    {
        try
        {
            var input = _process.StandardInput;
            input.Write(ScriptJson.Encode(message));
            input.Write('\n');
            input.Flush();
        }
        catch (Exception ex) when (ex is IOException or ObjectDisposedException or InvalidOperationException)
        {
            // A server that exited before reading says why on standard error; that beats "the pipe has been ended".
            if (HasExited())
            {
                throw ExitedError();
            }

            throw new ScriptError("general", $"{_label} connection failed: {ex.Message}");
        }
    }

    /// <summary>Gives the server a moment to exit, so its last standard error lines are read; whether it did.</summary>
    private bool HasExited()
    {
        try
        {
            if (!_process.WaitForExit(TimeSpan.FromSeconds(1)))
            {
                return false;
            }
        }
        catch (Exception ex) when (ex is InvalidOperationException or SystemException)
        {
            return false;
        }

        // Standard error reaches its end soon after the exit, unless a child the server left behind holds it.
        _stderrClosed.Task.Wait(TimeSpan.FromSeconds(1));
        return true;
    }

    private ScriptError ExitedError()
    {
        var detail = CliProcess.FirstLine(LastStderrLine());
        return new ScriptError("general", detail is null ? $"{_label} exited unexpectedly." : $"{_label} exited: {detail}");
    }

    private string LastStderrLine()
    {
        string text;
        lock (_stderr)
        {
            text = _stderr.ToString();
        }

        // The most recent ERROR line is usually the most useful one.
        var lines = text.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return lines.LastOrDefault(l => l.Contains("ERROR", StringComparison.Ordinal)) ?? lines.LastOrDefault() ?? string.Empty;
    }

    /// <summary>Closing stdin asks the server to shut down; give it a moment before killing it.</summary>
    public void Close()
    {
        try
        {
            _process.StandardInput.Close();
            _process.WaitForExit(TimeSpan.FromSeconds(2));
        }
        catch (Exception)
        {
            // Fall through to a forced kill.
        }

        Kill();
        _process.Dispose();
    }

    public void Kill() => CliProcess.KillTree(_process);
}
