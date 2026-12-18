using Headroom.Core.Usage;

namespace Headroom.Core.Tests;

public class UsageMonitorEnabledTests
{
    private sealed class CountingProvider : IUsageProvider
    {
        public int Calls { get; private set; }

        public string Id => "test";

        public string DisplayName => "Test";

        public bool IsInstalled() => true;

        public Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken)
        {
            Calls++;
            return Task.FromResult(new UsageSnapshot([], DateTimeOffset.Now));
        }
    }

    [Fact]
    public async Task DisabledProviderIsNeverPolled()
    {
        var provider = new CountingProvider();
        using var monitor = new UsageMonitor([provider]);
        await monitor.SetEnabled(monitor.Providers[0], false);

        await monitor.RefreshAllAsync();
        await monitor.RefreshAllAsync(manual: true);
        Assert.Equal(0, provider.Calls);

        await monitor.SetEnabled(monitor.Providers[0], true);
        Assert.Equal(1, provider.Calls);
    }
}
