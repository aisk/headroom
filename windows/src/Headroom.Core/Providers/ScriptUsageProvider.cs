using System.Diagnostics;
using Headroom.Core.Cli;
using Headroom.Core.Probes;
using Headroom.Core.Profile;
using Headroom.Core.Usage;
using Headroom.Script;

namespace Headroom.Core.Providers;

/// <summary>A usage provider implemented by a provider script and the Windows probes.</summary>
public sealed class ScriptUsageProvider(ProviderModule document) : IUsageProvider
{
    /// <summary>
    /// After the deadline, how long a cancelled script gets to stop (its probes kill their processes and clean
    /// up) before the fetch fails anyway. Waiting keeps the next refresh from running next to it; a probe stuck
    /// where it cannot notice is left behind once this passes.
    /// </summary>
    internal static readonly TimeSpan StopGrace = TimeSpan.FromSeconds(10);

    public ProviderModule Document { get; } = document;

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

            try
            {
                await work.WaitAsync(StopGrace, cancellationToken).ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is not OperationCanceledException || !cancellationToken.IsCancellationRequested)
            {
                // Stopped by the cancellation, failed, or still running after the grace period.
            }

            throw new UsageProviderException(HeadroomProfile.DeadlineMessage(DisplayName));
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
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            // A bug in the interpreter or a probe; its message may carry CLI output, so it is not shown.
            Debug.WriteLine($"[{Id}] {ex}");
            throw new UsageProviderException($"{DisplayName} failed unexpectedly: {ex.GetType().Name}.");
        }

        try
        {
            return FetchResult.Snapshot(value, context.Now());
        }
        catch (ScriptError error)
        {
            Debug.WriteLine($"[script] {Document.Module.File}: {error.Message}");
            throw new UsageProviderException(HeadroomProfile.DisplayText(error.Message));
        }
    }
}
