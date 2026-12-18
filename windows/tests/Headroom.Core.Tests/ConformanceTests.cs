using Headroom.Core.Providers.Scripted;
using Headroom.Core.Script;

namespace Headroom.Core.Tests;

/// <summary>Runs the shared conformance tests in <c>lang/conformance</c> and <c>core/conformance</c> (see their READMEs).</summary>
public class ConformanceTests
{
    private static readonly string Repository = FindRepository();

    private static string FindRepository()
    {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent)
        {
            if (Directory.Exists(Path.Combine(directory.FullName, "lang", "conformance")))
            {
                return directory.FullName;
            }
        }

        throw new DirectoryNotFoundException("The repository root (with lang/conformance) was not found.");
    }

    private static IEnumerable<string> Files(string folder) =>
        Directory.GetFiles(folder, "*.xml").Order(StringComparer.Ordinal);

    private static ScriptElement ParseFile(string path) => ScriptDocumentParser.Parse(File.ReadAllBytes(path), Path.GetFileName(path));

    [Fact]
    public void Language()
    {
        var engine = new ScriptEngine();
        engine.Register("effect", 0, 0, effectful: true);
        var failures = new List<string>();
        var count = 0;
        foreach (var file in Files(Path.Combine(Repository, "lang", "conformance")))
        {
            var root = ParseFile(file);
            Assert.Equal("tests", root.Name);
            count += RunTests(root, engine, failures);
        }

        Assert.True(count > 0);
        Assert.True(failures.Count == 0, string.Join("\n", failures));
    }

    [Fact]
    public async Task HeadroomProfile()
    {
        var core = Path.Combine(Repository, "core");
        var engine = Providers.Scripted.HeadroomProfile.CreateEngine(File.ReadAllBytes(Path.Combine(core, "prelude.xml")));
        var failures = new List<string>();
        var count = 0;
        foreach (var file in Files(Path.Combine(core, "conformance")))
        {
            var root = ParseFile(file);
            if (root.Name == "tests")
            {
                count += RunTests(root, engine, failures);
                continue;
            }

            Assert.Equal("module-tests", root.Name);
            Assert.Equal("fetch", root.Attribute("entry"));
            var scriptFile = $"{root.Attribute("module")}.xml";
            var module = engine.Load(File.ReadAllBytes(Path.Combine(core, "providers", scriptFile)), scriptFile);
            var document = new ScriptProviderDocument(module);

            foreach (var test in root.ElementChildren)
            {
                count++;
                var stubs = new Dictionary<string, ScriptImplementation>();
                foreach (var stub in test.ElementChildren.Where(element => element.Name == "stub"))
                {
                    var parameters = (stub.Attribute("params") ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries);
                    var function = new ScriptFunction(stub.Attribute("name")!, parameters, stub.Children, engine.GlobalEnv);
                    stubs[stub.Attribute("name")!] = call => new ScriptInterpreter(null).Apply(function, call.Args, call.Element);
                }

                var context = MakeContext(test, stubs);
                Outcome outcome;
                try
                {
                    var value = await document.EvaluateAsync(context);
                    ScriptResult.Snapshot(value, context.Now());
                    outcome = new Outcome(value, null);
                }
                catch (ScriptError error)
                {
                    outcome = new Outcome(null, error);
                }

                Check(test, outcome, engine, failures);
            }
        }

        Assert.True(count > 0);
        Assert.True(failures.Count == 0, string.Join("\n", failures));
    }

    private sealed record Outcome(object? Value, ScriptError? Error);

    private static int RunTests(ScriptElement root, ScriptEngine engine, List<string> failures)
    {
        foreach (var test in root.ElementChildren)
        {
            var run = test.ElementChildren.First(element => element.Name == "run");
            Check(test, Evaluate(run.Children, engine, MakeContext(test, [])), engine, failures);
        }

        return root.ElementChildren.Count();
    }

    private static ScriptContext MakeContext(ScriptElement test, Dictionary<string, ScriptImplementation> functions)
    {
        var now = ScriptTime.ParseFormatted(test.Attribute("now") ?? "2026-01-01T00:00:00Z")!.Value;
        var zone = TimeZoneInfo.FindSystemTimeZoneById(test.Attribute("zone") ?? "UTC");
        return new ScriptContext { Functions = functions, Now = () => now, TimeZone = zone };
    }

    private static Outcome Evaluate(IReadOnlyList<object> block, ScriptEngine engine, ScriptContext context)
    {
        try
        {
            return new Outcome(engine.Evaluate(block, context), null);
        }
        catch (ScriptError error)
        {
            return new Outcome(null, error);
        }
        catch (Exception ex)
        {
            return new Outcome(null, new ScriptError("unexpected", ex.ToString()));
        }
    }

    private static void Check(ScriptElement test, Outcome outcome, ScriptEngine engine, List<string> failures)
    {
        var label = $"{test.Location} {test.Attribute("name")}";
        if (test.ElementChildren.FirstOrDefault(element => element.Name == "expect") is { } expect)
        {
            if (outcome.Error is { } error)
            {
                failures.Add($"{label}: unexpected error {error}");
                return;
            }

            var expected = Evaluate(expect.Children, engine, new ScriptContext());
            if (expected.Error is not null)
            {
                failures.Add($"{label}: <expect> failed: {expected.Error}");
                return;
            }

            var a = WithoutNulls(outcome.Value);
            var e = WithoutNulls(expected.Value);
            if (!ScriptValue.AreEqual(a, e))
            {
                failures.Add($"{label}: expected {Describe(e)}, got {Describe(a)}");
            }
        }
        else if (test.ElementChildren.FirstOrDefault(element => element.Name == "error") is { } expectedError)
        {
            if (outcome.Error is not { } error)
            {
                failures.Add($"{label}: expected an error, got {Describe(outcome.Value)}");
                return;
            }

            if (expectedError.Attribute("kind") is { } kind && kind != error.Kind)
            {
                failures.Add($"{label}: expected kind {kind}, got {error}");
            }

            if (expectedError.Attribute("message") is { } message && message != error.Message)
            {
                failures.Add($"{label}: expected message {message}, got {error.Message}");
            }

            if (expectedError.Attribute("contains") is { } fragment && !error.Message.Contains(fragment, StringComparison.Ordinal))
            {
                failures.Add($"{label}: expected message containing {fragment}, got {error.Message}");
            }
        }
        else
        {
            failures.Add($"{label}: needs <expect> or <error>");
        }
    }

    /// <summary>Map entries whose value is null are dropped before comparing, so expectations can omit them.</summary>
    private static object? WithoutNulls(object? value) => value switch
    {
        IReadOnlyList<object?> items => items.Select(WithoutNulls).ToArray(),
        ScriptMap map => new ScriptMap(map.Entries.Where(entry => entry.Value is not null)
            .Select(entry => KeyValuePair.Create(entry.Key, WithoutNulls(entry.Value)))),
        _ => value,
    };

    private static string Describe(object? value)
    {
        try
        {
            return ScriptJson.Encode(value);
        }
        catch (ScriptError)
        {
            return ScriptValue.TypeName(value);
        }
    }
}
