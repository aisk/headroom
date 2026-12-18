namespace Headroom.Core.Usage;

public sealed class ProviderState(IUsageProvider provider)
{
    public IUsageProvider Provider { get; } = provider;

    public UsageSnapshot? Snapshot { get; internal set; }

    public string? Error { get; internal set; }

    /// <summary>The last refresh found the CLI signed out or its credentials expired.</summary>
    public bool NeedsSignIn { get; internal set; }

    /// <summary>Automatic refreshes are suspended until the user refreshes manually.</summary>
    public bool IsAutoRefreshPaused => NeedsSignIn && Provider.PauseAutoRefreshWhenSignedOut;

    public bool IsRefreshing { get; internal set; }

    public bool IsInstalled { get; internal set; } = true;

    /// <summary>Turned off by the user: never polled and not shown.</summary>
    public bool IsEnabled { get; internal set; } = true;

    public DateTimeOffset? LastAttempt { get; internal set; }
}
