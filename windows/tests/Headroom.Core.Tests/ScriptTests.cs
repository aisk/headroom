using System.Diagnostics;
using System.Text;
using Headroom.Core.Providers.Scripted;
using Headroom.Core.Script;

namespace Headroom.Core.Tests;

/// <summary>Host behaviour around SPEC §1.1, §5.4 and §7 that the shared conformance tests cannot pin down.</summary>
public class ScriptTests
{
    private static object? Evaluate(string source)
    {
        var block = ScriptDocumentParser.Parse(Encoding.UTF8.GetBytes($"<run>{source}</run>"), "test.xml").Children;
        return new ScriptEngine().Evaluate(block, new ScriptContext());
    }

    [Fact]
    public void SlowRegexIsStopped()
    {
        var spaces = new string(' ', 40_000);
        var watch = Stopwatch.StartNew();
        var error = Assert.Throws<ScriptError>(() =>
            Evaluate($"""<test pattern="^\s*(?:Current (?:session|week)[^:]*?)\s*:?\s*$"><s>Current session{spaces}x</s></test>"""));
        Assert.Equal("script", error.Kind);
        Assert.Contains("seconds", error.Message);
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(10));
    }

    [Fact]
    public void ReplaceChecksItsSizeFirst()
    {
        var error = Assert.Throws<ScriptError>(() => Evaluate(
            """<replace pattern="a"><s>aaaaaaaaaa</s><fold><range><num>20</num></range><s>b</s><fn params="acc i"><str><get name="acc"/><get name="acc"/></str></fn></fold></replace>"""));
        Assert.Contains("8388608", error.Message);
    }

    [Fact]
    public void ReplaceKeepsTheRest() => Assert.Equal("-a-b-c-", Evaluate("""<replace pattern="\s+"><s> a  b c </s><s>-</s></replace>"""));

    [Fact]
    public void SubstringSearchIsLinear()
    {
        var haystack = new string('a', 200_000) + "b";
        var needle = new string('a', 100_000) + "b";
        var watch = Stopwatch.StartNew();
        Assert.Equal(100_000, ScriptText.IndexOf(haystack, needle));
        Assert.Equal(100_000, ScriptText.LastIndexOf(haystack, needle));
        Assert.Equal(1, ScriptText.IndexOf("xab", "AB", ignoreCase: true));
        Assert.Equal(2, ScriptText.LastIndexOf("abab", "ab"));
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(2));
    }

    [Fact]
    public void StringsWorkOnScalars()
    {
        // U+1F600 is one scalar but two UTF-16 units; U+FF21 sorts below it by scalar value, above it by code unit.
        Assert.Equal(3.0, Evaluate("<len><s>a😀b</s></len>"));
        Assert.Equal("😀", Evaluate("<slice><s>a😀b</s><num>1</num><num>2</num></slice>"));
        Assert.Equal(2.0, Evaluate("<index-of><s>a😀b</s><s>b</s></index-of>"));
        Assert.Equal(true, Evaluate("<lt><s>Ａ</s><s>😀</s></lt>"));
        Assert.Equal("\uFFFD", Evaluate("""<json-parse><s>"\ud83d"</s></json-parse>"""));
    }

    [Fact]
    public void DisplayTextReplacesControlCharacters()
    {
        Assert.Equal("Pro?]0;x??[2J?abc x y?", HeadroomProfile.DisplayText("Pro\u001b]0;x\u0007\u001b[2J\u202eabc\tx\ny\u009b"));
        var cut = HeadroomProfile.DisplayText(new string('x', 600));
        Assert.Equal(500, cut.Length);
        Assert.EndsWith("…", cut);
        Assert.Equal(500, HeadroomProfile.DisplayText(new string('x', 500)).Length);
        Assert.Equal(new string('x', 499) + "…", HeadroomProfile.DisplayText(new string('x', 499) + "😀😀"));
    }

    [Fact]
    public void NestingIsLimited()
    {
        static byte[] Nested(int depth) => Encoding.UTF8.GetBytes(string.Concat(Enumerable.Repeat("<do>", depth)) + string.Concat(Enumerable.Repeat("</do>", depth)));

        ScriptDocumentParser.Parse(Nested(64), "test.xml");
        Assert.Contains("nest more than 64", Assert.Throws<ScriptError>(() => ScriptDocumentParser.Parse(Nested(65), "test.xml")).Message);
        Assert.Contains("nest more than 64", Assert.Throws<ScriptError>(() => ScriptDocumentParser.Parse(Nested(200_000), "test.xml")).Message);
    }

    [Fact]
    public void DeepestDocumentEvaluates()
    {
        var source = string.Concat(Enumerable.Repeat("<do>", 63)) + "<num>1</num>" + string.Concat(Enumerable.Repeat("</do>", 63));
        var block = ScriptDocumentParser.Parse(Encoding.UTF8.GetBytes(source), "test.xml").Children;
        Assert.Equal(1.0, new ScriptEngine().Evaluate(block, new ScriptContext()));
    }

    [Fact]
    public void DeepRecursionThroughDeepDocumentsFitsTheStack()
    {
        // Every call level re-enters the interpreter through a deeply nested body.
        var body = string.Concat(Enumerable.Repeat("<do>", 50)) +
            "<if><le><get name=\"n\"/><num>0</num></le><num>0</num><f><sub><get name=\"n\"/><num>1</num></sub></f></if>" +
            string.Concat(Enumerable.Repeat("</do>", 50));
        var source = $"<let name=\"f\"><fn params=\"n\">{body}</fn></let><f><num>250</num></f>";
        Assert.Equal(0.0, Evaluate(source));
    }

    [Fact]
    public void DocumentsAreUtf8()
    {
        ScriptDocumentParser.Parse(Encoding.UTF8.GetBytes("\uFEFF<?xml version=\"1.0\" encoding=\"UTF-8\"?><s>é</s>"), "test.xml");

        void Rejected(byte[] data, string fragment) =>
            Assert.Contains(fragment, Assert.Throws<ScriptError>(() => ScriptDocumentParser.Parse(data, "test.xml")).Message);

        Rejected(Encoding.Unicode.GetPreamble().Concat(Encoding.Unicode.GetBytes("<?xml version=\"1.0\" encoding=\"UTF-16\"?><s>a</s>")).ToArray(), "UTF-8");
        Rejected([.. Encoding.ASCII.GetBytes("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><s>"), 0xE9, .. Encoding.ASCII.GetBytes("</s>")], "UTF-8");
        Rejected(Encoding.ASCII.GetBytes("<?xml version=\"1.0\" encoding=\"latin1\"?><s>a</s>"), "UTF-8");
        Rejected(Encoding.ASCII.GetBytes("<!DOCTYPE s [<!ENTITY e \"x\">]><s>&e;</s>"), "DOCTYPE");
    }

    [Fact]
    public async Task CancellationStopsAnEvaluationButNotItsFinally()
    {
        var engine = new ScriptEngine();
        engine.Register("effect", 0, 0, effectful: true);
        var module = engine.Load(Encoding.UTF8.GetBytes("""
            <module lang="1">
              <let name="spin">
                <fn params="">
                  <try>
                    <fold><range><num>1000000</num></range><num>0</num><fn params="a i"><effect/></fn></fold>
                    <finally><effect/></finally>
                  </try>
                </fn>
              </let>
            </module>
            """), "spin.xml");
        using var cancel = new CancellationTokenSource();
        var calls = 0;
        var context = new ScriptContext
        {
            CancellationToken = cancel.Token,
            Functions = new Dictionary<string, ScriptImplementation>
            {
                ["effect"] = _ =>
                {
                    if (++calls == 10)
                    {
                        cancel.Cancel();
                    }

                    return null;
                },
            },
        };
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => module.CallAsync("spin", [], context));
        Assert.Equal(11, calls);
    }

    [Fact]
    public void ProbeVersionsMatchThePrelude()
    {
        Assert.Equal((2L, 1L, 0L), WindowsProbeSession.ParseVersion("claude 2.1 (Claude Code)"));
        Assert.Equal((7L, 2L, 3L), WindowsProbeSession.ParseVersion("v007.02.3-beta"));
        Assert.Null(WindowsProbeSession.ParseVersion(new string('x', 200) + "1.2.3"));
        Assert.Null(WindowsProbeSession.ParseVersion(null));
    }

    [Fact]
    public void ClaudeProjectNameMatchesClaudeCode() =>
        Assert.Equal("C--Users-me-AppData-Local-Headroom-ClaudeProbe",
            WindowsProbeSession.ClaudeProjectName(@"C:\Users\me\AppData\Local\Headroom\ClaudeProbe"));

    [Fact]
    public void BundledScriptsLoad()
    {
        foreach (var id in new[] { "antigravity", "claude", "codex", "grok" })
        {
            Assert.Equal(id, ScriptCatalog.LoadBundled(id).Id);
        }
    }
}
