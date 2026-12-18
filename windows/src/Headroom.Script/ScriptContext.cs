namespace Headroom.Script;

/// <summary>The implementation of a built-in or host function.</summary>
public delegate object? ScriptImplementation(ScriptCall call);

/// <summary>
/// The context of one call from the host (SPEC §6.3): clock, local time zone, log, the implementations of
/// effectful host functions and cancellation.
/// </summary>
public sealed class ScriptContext
{
    public IReadOnlyDictionary<string, ScriptImplementation> Functions { get; init; } = new Dictionary<string, ScriptImplementation>();

    public Func<DateTimeOffset> Now { get; init; } = () => DateTimeOffset.UtcNow;

    public TimeZoneInfo TimeZone { get; init; } = TimeZoneInfo.Local;

    public Action<string>? Log { get; init; }

    public CancellationToken CancellationToken { get; init; }
}
