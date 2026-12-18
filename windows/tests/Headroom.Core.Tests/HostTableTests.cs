using System.Xml.Linq;
using Headroom.Core.Probes;
using Headroom.Core.Profile;
using Headroom.Core.Providers;
using Headroom.Script;

namespace Headroom.Core.Tests;

/// <summary>
/// Keeps the tables the host keeps on its own (PROFILE.md §5, §9) and the interpreter's names in step with the
/// profile, the provider scripts and the language's schema.
/// </summary>
public class HostTableTests
{
    [Fact]
    public void EveryProfileProbeIsImplemented() =>
        Assert.Equal(
            HeadroomProfile.ProbeNames.Order(StringComparer.Ordinal),
            new WindowsProbeSession(CancellationToken.None).Functions().Keys.Order(StringComparer.Ordinal));

    [Fact]
    public void EveryBundledProviderLoadsAndHasAHostEntry()
    {
        var inRepository = Directory.GetFiles(Path.Combine(TestRepository.Root, "core", "providers"), "*.xml")
            .Select(Path.GetFileNameWithoutExtension)
            .Order(StringComparer.Ordinal);
        Assert.Equal(inRepository, ProviderCatalog.BundledIds());
        Assert.Equal(ProviderCatalog.BundledIds(), WindowsProbeSession.Clis.Keys.Order(StringComparer.Ordinal));
        Assert.All(ProviderCatalog.LoadBundled(), provider => Assert.IsType<ScriptUsageProvider>(provider));
    }

    [Fact]
    public void ScriptsAgreeWithTheHostTable()
    {
        foreach (var provider in ProviderCatalog.LoadBundled().Cast<ScriptUsageProvider>())
        {
            var cli = WindowsProbeSession.Clis[provider.Id];
            var module = provider.Document.Module;
            Assert.Equal(cli.Binary, provider.Document.Binary);
            Assert.Equal(cli.OverrideVariable, provider.Document.OverrideEnvironmentVariable);
            // The host's version gate and the script's own check must use the same minimum.
            var scriptMinimum = module.Has("min-version") ? module.Value("min-version") : null;
            var hostMinimum = cli.Minimum is var (major, minor, patch) ? $"{major}.{minor}.{patch}" : null;
            Assert.True(Equals(hostMinimum, scriptMinimum), $"{provider.Id}: host {hostMinimum}, script {scriptMinimum}");
        }
    }

    [Fact]
    public void SchemaDeclaresEveryFormAndBuiltin()
    {
        XNamespace xs = "http://www.w3.org/2001/XMLSchema";
        var schema = XDocument.Load(Path.Combine(TestRepository.Root, "lang", "headroom-script.xsd"));
        var declared = schema.Root!.Elements(xs + "element").ToDictionary(
            element => (string)element.Attribute("name")!,
            element => Names(element.Descendants(xs + "attribute").Select(attribute => (string)attribute.Attribute("name")!)));

        var expected = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["module"] = "lang profile",
            ["catch"] = "kinds name",
            ["finally"] = string.Empty,
        };
        foreach (var (name, attributes) in ScriptValidator.SpecialForms)
        {
            expected[name] = Names(attributes);
        }

        foreach (var (name, builtin) in ScriptBuiltins.StandardLibrary())
        {
            expected[name] = Names(builtin.Attributes);
        }

        Assert.Equal(expected.OrderBy(entry => entry.Key, StringComparer.Ordinal), declared.OrderBy(entry => entry.Key, StringComparer.Ordinal));
    }

    private static string Names(IEnumerable<string> names) => string.Join(' ', names.Order(StringComparer.Ordinal));
}
