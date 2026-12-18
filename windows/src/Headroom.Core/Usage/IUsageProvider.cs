namespace Headroom.Core.Usage;

public interface IUsageProvider
{
    string Id { get; }

    string DisplayName { get; }

    /// <summary>
    /// When signed out, stop automatic refreshes until the user refreshes manually. Used for CLIs
    /// whose usage probe may start an interactive (browser) sign-in when no login is available.
    /// </summary>
    bool PauseAutoRefreshWhenSignedOut => false;

    /// <summary>Whether the backing CLI can be found on this machine.</summary>
    bool IsInstalled();

    Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken);
}
