using System.Diagnostics;
using Headroom.Core.Profile;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers;

/// <summary>Finds and loads the bundled scripts (PROFILE.md §1).</summary>
public static class ProviderCatalog
{
    private const string ResourcePrefix = "core/";
    private const string ProvidersFolder = "providers/";

    /// <summary>
    /// Reads a core file (<c>prelude.xml</c>, <c>providers/grok.xml</c>). Release builds read only the resources
    /// embedded in this assembly; debug builds honour <c>HEADROOM_CORE_DIR</c> first.
    /// </summary>
    public static byte[] ReadBundled(string path)
    {
        if (CoreDirectoryOverride() is { } directory)
        {
            return File.ReadAllBytes(Path.Combine(directory, path));
        }

        using var stream = typeof(ProviderCatalog).Assembly.GetManifestResourceStream(ResourcePrefix + path)
            ?? throw new FileNotFoundException($"The script {path} is missing from the app.");
        using var buffer = new MemoryStream();
        stream.CopyTo(buffer);
        return buffer.ToArray();
    }

    /// <summary>The id of every bundled provider script (<c>providers/&lt;id&gt;.xml</c>), in alphabetical order.</summary>
    public static IReadOnlyList<string> BundledIds()
    {
        IEnumerable<string> files = CoreDirectoryOverride() is { } directory
            ? Directory.EnumerateFiles(Path.Combine(directory, "providers"), "*.xml").Select(Path.GetFileName).OfType<string>()
            : typeof(ProviderCatalog).Assembly.GetManifestResourceNames()
                .Where(name => name.StartsWith(ResourcePrefix + ProvidersFolder, StringComparison.Ordinal))
                .Select(name => name[(ResourcePrefix + ProvidersFolder).Length..]);
        return files
            .Where(name => name.EndsWith(".xml", StringComparison.Ordinal))
            .Select(name => name[..^".xml".Length])
            .Order(StringComparer.Ordinal)
            .ToList();
    }

    /// <summary>Loads the prelude and the named provider scripts with <paramref name="read"/>.</summary>
    public static IReadOnlyList<ScriptUsageProvider> LoadProviders(IEnumerable<string> ids, Func<string, byte[]> read)
    {
        var engine = HeadroomProfile.CreateEngine(read("prelude.xml"));
        return ids.Select(id => Load(engine, id, read)).ToList();
    }

    /// <summary>
    /// Every bundled provider. Loading only parses the scripts and evaluates their module scopes (no processes),
    /// so this takes milliseconds. A script that cannot be loaded is a build bug; its provider shows why in the
    /// panel instead of disappearing, and the other providers still load.
    /// </summary>
    public static IReadOnlyList<IUsageProvider> LoadBundled()
    {
        var ids = BundledIds();
        Headroom.Script.ScriptEngine engine;
        try
        {
            engine = HeadroomProfile.CreateEngine(ReadBundled("prelude.xml"));
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"Headroom: could not load the prelude: {ex}");
            return ids.Select(Unavailable).ToList();
        }

        return ids.Select(id =>
        {
            try
            {
                return (IUsageProvider)Load(engine, id, ReadBundled);
            }
            catch (Exception ex)
            {
                Debug.WriteLine($"Headroom: could not load the {id} script: {ex}");
                return Unavailable(id);
            }
        }).ToList();
    }

    private static ScriptUsageProvider Load(Headroom.Script.ScriptEngine engine, string id, Func<string, byte[]> read)
    {
        var file = $"{id}.xml";
        var module = engine.Load(read(ProvidersFolder + file), file);
        return new ScriptUsageProvider(new ProviderModule(module));
    }

    private static UnavailableUsageProvider Unavailable(string id)
    {
        // The script's own name is not known; the id ("claude") is close to it.
        var name = id.Length == 0 ? id : char.ToUpperInvariant(id[0]) + id[1..];
        return new UnavailableUsageProvider(id, name, $"Headroom could not load its {name} script.");
    }

    private static string? CoreDirectoryOverride()
    {
#if DEBUG
        var directory = Environment.GetEnvironmentVariable("HEADROOM_CORE_DIR");
        return string.IsNullOrEmpty(directory) ? null : directory;
#else
        return null;
#endif
    }
}
