using Headroom.Core.Usage;

namespace Headroom.Core.Tests;

public class UsageMonitorSignInTests
{
    private sealed class SignedOutProvider(bool pause) : IUsageProvider
    {
        public int Calls { get; private set; }

        public string Id => "test";

        public string DisplayName => "Test";

        public bool PauseAutoRefreshWhenSignedOut => pause;

        public bool IsInstalled() => true;

        public Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken)
        {
            Calls++;
            throw new UsageProviderException("signed out", UsageErrorKind.SignInRequired);
        }
    }

    [Fact]
    public async Task SignInFailureClearsSnapshotAndPausesOnlyWhenRequested()
    {
        var paused = new SignedOutProvider(pause: true);
        var polled = new SignedOutProvider(pause: false);
        using var monitor = new UsageMonitor([paused, polled]);

        await monitor.RefreshAllAsync();
        await monitor.RefreshAllAsync();
        Assert.Equal(1, paused.Calls);
        Assert.Equal(2, polled.Calls);
        Assert.True(monitor.Providers[0].IsAutoRefreshPaused);
        Assert.Null(monitor.Providers[0].Snapshot);

        await monitor.RefreshAllAsync(manual: true);
        Assert.Equal(2, paused.Calls);
    }
}
