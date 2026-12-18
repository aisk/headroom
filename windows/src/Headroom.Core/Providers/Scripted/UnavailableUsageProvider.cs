using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Scripted;

/// <summary>Stands in for a provider whose script could not be loaded, so the panel shows why instead of hiding it.</summary>
public sealed class UnavailableUsageProvider(string id, string displayName, string message) : IUsageProvider
{
    public string Id => id;

    public string DisplayName => displayName;

    public bool IsInstalled() => true;

    public Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken) =>
        Task.FromException<UsageSnapshot>(new UsageProviderException(message));
}
