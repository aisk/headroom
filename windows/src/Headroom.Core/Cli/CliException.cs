namespace Headroom.Core.Cli;

/// <summary>A CLI process could not be run to its end.</summary>
public abstract class CliException(string message, Exception? inner = null) : Exception(message, inner);

/// <summary>A CLI process could not be started.</summary>
/// <param name="FileName">The file name of the program that was started.</param>
/// <param name="Reason">The platform's own explanation.</param>
public sealed class CliStartException(string fileName, string reason, Exception? inner = null)
    : CliException($"Failed to start {fileName}: {reason}", inner)
{
    public string FileName { get; } = fileName;

    public string Reason { get; } = reason;
}

/// <summary>A CLI process outlived its timeout and was killed, with what it started.</summary>
public sealed class CliTimeoutException(TimeSpan timeout) : CliException($"The process timed out after {timeout.TotalSeconds:0}s.")
{
    public TimeSpan Timeout { get; } = timeout;
}
