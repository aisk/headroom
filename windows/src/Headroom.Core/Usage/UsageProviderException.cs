namespace Headroom.Core.Usage;

/// <summary>
/// A user-presentable failure while reading usage from a CLI. Its message is already safe to show.
/// </summary>
public sealed class UsageProviderException(string message, UsageErrorKind kind = UsageErrorKind.General) : Exception(message)
{
    public UsageErrorKind Kind { get; } = kind;
}
