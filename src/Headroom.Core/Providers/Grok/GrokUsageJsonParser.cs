using System.Text.Json.Nodes;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Grok;

/// <summary>Parses the Grok CLI 2.x usage command, without retaining raw output.</summary>
public static class GrokUsageJsonParser
{
    public static UsageSnapshot Parse(JsonObject usage, DateTimeOffset now)
    {
        var status = usage["status"]?.ToString().Trim();
        if (string.Equals(status, "not_signed_in", StringComparison.OrdinalIgnoreCase))
            throw new UsageProviderException("Not signed in to Grok. Run `grok login`.", UsageErrorKind.SignInRequired);
        if (!string.Equals(status, "ok", StringComparison.OrdinalIgnoreCase))
            throw new UsageProviderException("Grok could not retrieve usage.");

        var reset = GrokBillingParser.ReadDate(usage["resetsAt"]);
        var milliseconds = GrokBillingParser.ReadDouble(usage["resetsAtMs"]);
        if (reset is null && milliseconds is > 0 and <= 253402300799999 && double.IsFinite(milliseconds.Value))
            reset = DateTimeOffset.FromUnixTimeMilliseconds((long)milliseconds.Value);

        var windows = new List<UsageWindow>();
        var percent = GrokBillingParser.ReadDouble(usage["usedPercent"]);
        if (percent is { } p && double.IsFinite(p))
            windows.Add(new UsageWindow(null, GrokBillingParser.PeriodLabel(usage["period"]?.ToString(), null, null), Math.Clamp(p, 0, 100), reset));

        if (usage["payAsYouGo"] is JsonObject payg)
        {
            var mode = payg["mode"]?.ToString().Trim().ToLowerInvariant();
            var used = GrokBillingParser.ReadDouble(payg["usedCents"]);
            var limit = GrokBillingParser.ReadDouble(payg["limitCents"]);
            if (!string.IsNullOrEmpty(mode) && mode is not ("disabled" or "off" or "none" or "unknown") &&
                used is { } u && limit is > 0 and var l && double.IsFinite(u) && double.IsFinite(l))
                windows.Add(new UsageWindow(null, "Pay-as-you-go", Math.Clamp(u / l * 100, 0, 100), null));
        }

        return new UsageSnapshot(windows, now, Plan: usage["plan"]?.ToString(),
            Note: windows.Count == 0 ? "Grok does not report a usage percentage for this plan." : null);
    }
}
