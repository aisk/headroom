namespace Headroom.Script;

/// <summary>A built-in or host function (SPEC §6.1).</summary>
/// <param name="MaxArgs">null means any number.</param>
/// <param name="Effectful">Effectful functions are unavailable while modules load; each call may supply their implementation.</param>
public sealed record ScriptBuiltin(
    string Name, int MinArgs, int? MaxArgs, IReadOnlyCollection<string> Attributes, bool Effectful, ScriptImplementation? Run);
