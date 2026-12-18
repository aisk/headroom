using Headroom.Core.Usage;

namespace Headroom.Core.Tests;

public class UsageFormattingTests
{
    [Theory]
    [InlineData(-5, "<1m")]
    [InlineData(30, "<1m")]
    [InlineData(5 * 60, "5m")]
    [InlineData(2 * 3600, "2h")]
    [InlineData(2 * 3600 + 15 * 60, "2h 15m")]
    [InlineData(3 * 86400, "3d")]
    [InlineData(3 * 86400 + 4 * 3600 + 59, "3d 4h")]
    public void RelativeTimes(int seconds, string expected) =>
        Assert.Equal(expected, UsageFormatting.Relative(TimeSpan.FromSeconds(seconds)));

    [Fact]
    public void ResetTextFallsBackToTheDescription()
    {
        var now = DateTimeOffset.Now;
        Assert.Equal("resets soon", UsageFormatting.ResetText(null, "resets soon", now));
        Assert.Equal(string.Empty, UsageFormatting.ResetText(null, null, now));
        Assert.StartsWith("Resets in 2h · ", UsageFormatting.ResetText(now.AddHours(2), "ignored", now));
        Assert.StartsWith("Reset due · ", UsageFormatting.ResetText(now.AddMinutes(-1), null, now));
    }

    [Fact]
    public void UpdatedSaysJustNowForFreshData()
    {
        var now = DateTimeOffset.Now;
        Assert.Equal("Updated just now", UsageFormatting.Updated(now.AddSeconds(-10), now));
        Assert.Equal("Updated 5m ago", UsageFormatting.Updated(now.AddMinutes(-5), now));
        Assert.Equal("Not updated yet", UsageFormatting.Updated(null, now));
    }
}
