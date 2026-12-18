using System.Text;
using Headroom.Script;

namespace Headroom.Core.Profile;

/// <summary>The Headroom profile <c>headroom/1</c> (core/PROFILE.md): host functions, provider modules and results.</summary>
public static class HeadroomProfile
{
    public const string Name = "headroom/1";
    public const int MaxText = 500;

    public static readonly TimeSpan FetchDeadline = TimeSpan.FromSeconds(180);

    /// <summary>The failure of a provider whose fetch outlived <see cref="FetchDeadline"/> (PROFILE.md §8).</summary>
    public static string DeadlineMessage(string name) =>
        $"{name} did not finish its usage check within {FetchDeadline.TotalSeconds:0}s.";

    public static readonly IReadOnlyList<string> ProbeNames =
    [
        "grok-version", "grok-usage", "agy-version", "agy-usage",
        "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
    ];

    /// <summary>
    /// Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters and
    /// bidirectional controls become <c>?</c>, and it is cut to <see cref="MaxText"/> characters (PROFILE.md §3).
    /// </summary>
    public static string DisplayText(string text)
    {
        var builder = new StringBuilder(Math.Min(text.Length, MaxText + 1));
        var count = 0;
        foreach (var rune in text.EnumerateRunes())
        {
            if (count == MaxText)
            {
                // The last character kept was a single UTF-16 unit or a pair; drop it whole.
                builder.Length -= builder.Length >= 2 && char.IsLowSurrogate(builder[^1]) ? 2 : 1;
                builder.Append('…');
                break;
            }

            var value = rune.Value;
            if (value is 0x09 or 0x0A or 0x0D)
            {
                builder.Append(' ');
            }
            else if (value is <= 0x1F or (>= 0x7F and <= 0x9F) or 0x061C or 0x200E or 0x200F or (>= 0x202A and <= 0x202E) or (>= 0x2066 and <= 0x2069))
            {
                builder.Append('?');
            }
            else
            {
                builder.Append(rune.ToString());
            }

            count++;
        }

        return builder.ToString();
    }

    /// <summary>An engine with the profile's host functions and its prelude.</summary>
    public static ScriptEngine CreateEngine(byte[] prelude)
    {
        var engine = new ScriptEngine(Name);
        engine.Register("parse-reset", 1, 1, call =>
        {
            var context = call.Context;
            var reset = ResetParser.TryParse(
                call.String(0), context?.Now() ?? DateTimeOffset.UtcNow, context?.TimeZone ?? TimeZoneInfo.Local);
            return reset is { } time ? ScriptTime.Format(time) : null;
        });
        foreach (var probe in ProbeNames)
        {
            // Each fetch supplies the probes through its context.
            engine.Register(probe, 0, 0, effectful: true);
        }

        engine.LoadPrelude(prelude, "prelude.xml");
        return engine;
    }
}
