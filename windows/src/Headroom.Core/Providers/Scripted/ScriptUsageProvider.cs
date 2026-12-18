using System.Diagnostics;
using Headroom.Core.Cli;
using Headroom.Core.Script;
using Headroom.Core.Usage;

namespace Headroom.Core.Providers.Scripted;

/// <summary>A usage provider implemented by a provider script and the Windows probes.</summary>
public sealed class ScriptUsageProvider(ScriptProviderDocument document) : IUsageProvider
{
    public ScriptProviderDocument Document { get; } = document;

    public string Id => Document.Id;

    public string DisplayName => Document.Name;

    public bool PauseAutoRefreshWhenSignedOut => Document.PauseWhenSignedOut;

    public bool IsInstalled() => CliLocator.Find(Document.Binary, Document.OverrideEnvironmentVariable) is not null;

    public async Task<UsageSnapshot> FetchAsync(CancellationToken cancellationToken)
    {
        // Disposed with the session once the script has really stopped, which may be after the deadline.
        var stop = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        var session = new WindowsProbeSession(stop.Token);
        var context = new ScriptContext
        {
            Functions = session.Functions(),
            CancellationToken = stop.Token,
#if DEBUG
            Log = message => Debug.WriteLine($"[{Id}] {message}"),
#endif
        };

        var work = Document.EvaluateAsync(context);
        _ = work.ContinueWith(_ =>
        {
            session.Close();
            stop.Dispose();
        }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);

        object? value;
        try
        {
            // Do not wait for the script to notice the cancellation: a probe that ignores it cannot hold the fetch.
            value = await work.WaitAsync(HeadroomProfile.FetchDeadline, cancellationToken).ConfigureAwait(false);
        }
        catch (TimeoutException)
        {
            try
            {
                stop.Cancel();
            }
            catch (ObjectDisposedException)
            {
                // The script finished just now and its session is already closed.
            }

            throw new UsageProviderException(
                $"{DisplayName} did not finish its usage check within {HeadroomProfile.FetchDeadline.TotalSeconds:0}s.");
        }
        catch (ScriptError error)
        {
            if (error.Kind == "script")
            {
                Debug.WriteLine($"[script] {error.Message}");
            }

            throw new UsageProviderException(
                HeadroomProfile.DisplayText(error.Message),
                error.Kind == "sign-in" ? UsageErrorKind.SignInRequired : UsageErrorKind.General);
        }

        try
        {
            return ScriptResult.Snapshot(value, context.Now());
        }
        catch (ScriptError error)
        {
            Debug.WriteLine($"[script] {Document.Module.File}: {error.Message}");
            throw new UsageProviderException(HeadroomProfile.DisplayText(error.Message));
        }
    }
}

/// <summary>Finds and loads the bundled scripts (PROFILE.md §1).</summary>
public static class ScriptCatalog
{
    private const string ResourcePrefix = "core/";

    /// <summary>
    /// Reads a core file (<c>prelude.xml</c>, <c>providers/grok.xml</c>). Release builds read only the resources
    /// embedded in this assembly; debug builds honour <c>HEADROOM_CORE_DIR</c> first.
    /// </summary>
    public static byte[] ReadBundled(string path)
    {
#if DEBUG
        var directory = Environment.GetEnvironmentVariable("HEADROOM_CORE_DIR");
        if (!string.IsNullOrEmpty(directory))
        {
            return File.ReadAllBytes(Path.Combine(directory, path));
        }
#endif
        using var stream = typeof(ScriptCatalog).Assembly.GetManifestResourceStream(ResourcePrefix + path)
            ?? throw new FileNotFoundException($"The script {path} is missing from the app.");
        using var buffer = new MemoryStream();
        stream.CopyTo(buffer);
        return buffer.ToArray();
    }

    /// <summary>Loads the prelude and the named provider scripts with <paramref name="read"/>.</summary>
    public static IReadOnlyList<ScriptUsageProvider> LoadProviders(IEnumerable<string> ids, Func<string, byte[]> read)
    {
        var engine = HeadroomProfile.CreateEngine(read("prelude.xml"));
        return ids.Select(id =>
        {
            var file = $"{id}.xml";
            var module = engine.Load(read($"providers/{file}"), file);
            return new ScriptUsageProvider(new ScriptProviderDocument(module));
        }).ToList();
    }

    /// <summary>
    /// A provider implemented by a bundled script. Loading only parses the scripts and evaluates their module
    /// scopes (no processes), so this takes milliseconds.
    /// </summary>
    public static ScriptUsageProvider LoadBundled(string id) => LoadProviders([id], ReadBundled)[0];
}
