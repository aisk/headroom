using Headroom.Core.Providers.Antigravity;
using Headroom.Core.Providers.Claude;
using Headroom.Core.Providers.Codex;
using Headroom.Core.Providers.Grok;
using Headroom.Core.Providers.Scripted;
using Headroom.Core.Settings;
using Headroom.Core.Usage;
using Headroom.Flyout;
using Headroom.Settings;
using Headroom.Tray;
using Headroom.ViewModels;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;

namespace Headroom;

/// <summary>
/// A windowless tray app: the only UI is the notification-area icon and its flyout.
/// </summary>
public partial class App : Application
{
    private const uint MenuOpen = 1;
    private const uint MenuRefresh = 2;
    private const uint MenuSettings = 3;
    private const uint MenuQuit = 4;

    private readonly SettingsStore _settingsStore = new(SettingsStore.DefaultPath);
    private AppSettings _settings = new();

    private Mutex? _singleInstance;
    private UsageMonitor? _monitor;
    private MainViewModel? _viewModel;
    private FlyoutWindow? _flyout;
    private SettingsWindow? _settingsWindow;
    private TrayIcon? _tray;

    public App()
    {
        InitializeComponent();
        // There is no main window; keep running until the user quits from the tray menu.
        DispatcherShutdownMode = DispatcherShutdownMode.OnExplicitShutdown;
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        _singleInstance = new Mutex(initiallyOwned: true, @"Local\Headroom.SingleInstance", out var createdNew);
        if (!createdNew)
        {
            // Opening the app again (e.g. from a desktop shortcut) shows the running instance's panel.
            SignalRunningInstance();
            Exit();
            return;
        }

        _settings = _settingsStore.Load();
        _monitor = new UsageMonitor((IUsageProvider[])
        [
            ScriptProvider("antigravity", () => new AntigravityUsageProvider()),
            ScriptProvider("claude", () => new ClaudeUsageProvider()),
            ScriptProvider("codex", () => new CodexUsageProvider()),
            ScriptProvider("grok", () => new GrokUsageProvider()),
        ]);
        _viewModel = new MainViewModel(_monitor, DispatcherQueue.GetForCurrentThread());
        ApplySettings();

        _tray = new TrayIcon();
        _tray.Invoked += (_, _) => GetFlyout().Toggle(_tray.GetIconRect());
        _tray.ShowRequested += (_, _) => GetFlyout().ShowAt(_tray.GetIconRect());
        _tray.ContextMenuRequested += (_, anchor) => ShowContextMenu(anchor);
        _tray.AppearanceChanged += (_, _) => UpdateTray();
        _viewModel.Changed += (_, _) => UpdateTray();
        UpdateTray();

        if (_settings.RefreshInterval is null)
        {
            // Automatic refresh is off; still load the data once at startup.
            _ = _monitor.RefreshAllAsync();
        }

        // A launch by the user shows the panel right away; a startup launch stays in the tray.
        if (!AutoStart.IsStartupLaunch())
        {
            DispatcherQueue.GetForCurrentThread().TryEnqueue(DispatcherQueuePriority.Low, () => GetFlyout().ShowAt(_tray.GetIconRect()));
        }
    }

    /// <summary>A provider implemented by a bundled script (<c>core/providers/&lt;id&gt;.xml</c>).</summary>
    private static IUsageProvider ScriptProvider(string id, Func<IUsageProvider> fallback)
    {
        try
        {
            return ScriptCatalog.LoadBundled(id);
        }
        catch (Exception ex)
        {
            // A broken bundle is a build bug; fall back to the native provider so the app keeps working.
            System.Diagnostics.Debug.WriteLine($"Headroom: could not load the {id} script: {ex}");
            return fallback();
        }
    }

    /// <summary>
    /// Creates the flyout on first use: a startup launch that stays in the tray never loads its
    /// visual tree. Once created it is hidden, not closed.
    /// </summary>
    // TODO: Close the flyout when it is dismissed, and recreate it on the next open, once WinUI
    // releases a closed window's memory. Measured with Windows App SDK 2.6.4: closing the window
    // returns none of the ~57 MB the first show allocates, and each close/recreate cycle leaks
    // another ~2.5 MB of native memory (forcing a GC or removing the acrylic backdrop doesn't help),
    // so for now hiding is cheaper. See https://github.com/microsoft/microsoft-ui-xaml/issues/9063.
    private FlyoutWindow GetFlyout() => _flyout ??= new FlyoutWindow(_viewModel!);

    private static void SignalRunningInstance()
    {
        var hwnd = Interop.NativeMethods.FindWindowW(TrayIcon.WindowClassName, null);
        if (hwnd == IntPtr.Zero)
        {
            return;
        }

        // This process was started by the user and may hand its foreground right to the running instance.
        Interop.NativeMethods.GetWindowThreadProcessId(hwnd, out var processId);
        Interop.NativeMethods.AllowSetForegroundWindow(processId);
        Interop.NativeMethods.PostMessageW(hwnd, TrayIcon.ShowRequestMessage, IntPtr.Zero, IntPtr.Zero);
    }

    /// <summary>Applies the current settings to the monitor and the panel.</summary>
    private void ApplySettings()
    {
        if (_monitor is null || _viewModel is null)
        {
            return;
        }

        foreach (var state in _monitor.Providers)
        {
            _ = _monitor.SetEnabled(state, _settings.IsProviderEnabled(state.Provider.Id));
        }

        if (_monitor.Interval != _settings.RefreshInterval)
        {
            _monitor.SetInterval(_settings.RefreshInterval);
        }

        _viewModel.RefreshOnOpen = _settings.RefreshOnOpen;
    }

    private void ShowSettings()
    {
        if (_monitor is null)
        {
            return;
        }

        _flyout?.Hide();
        if (_settingsWindow is null)
        {
            _settingsWindow = new SettingsWindow(_settings, _monitor.Providers);
            _settingsWindow.SettingsChanged += (_, _) =>
            {
                ApplySettings();
                _settingsStore.Save(_settings);
            };
            _settingsWindow.Closed += (_, _) => _settingsWindow = null;
        }

        _settingsWindow.BringToFront();
    }

    private void UpdateTray()
    {
        if (_tray is null || _viewModel is null)
        {
            return;
        }

        _tray.Update(TrayIconRenderer.Render(_viewModel.TrayBars()), _viewModel.TrayTooltip());
    }

    private void ShowContextMenu(Interop.NativeMethods.POINT anchor)
    {
        if (_tray is null)
        {
            return;
        }

        var command = _tray.ShowMenu(
        [
            new TrayMenuItem(MenuOpen, "Show usage"),
            new TrayMenuItem(MenuRefresh, "Refresh now"),
            TrayMenuItem.Separator,
            new TrayMenuItem(MenuSettings, "Settings…"),
            TrayMenuItem.Separator,
            new TrayMenuItem(MenuQuit, "Quit Headroom"),
        ], anchor);

        switch (command)
        {
            case MenuOpen:
                GetFlyout().ShowAt(_tray.GetIconRect());
                break;
            case MenuRefresh:
                _ = _viewModel?.RefreshAsync(manual: true);
                break;
            case MenuSettings:
                ShowSettings();
                break;
            case MenuQuit:
                Quit();
                break;
        }
    }

    private void Quit()
    {
        _monitor?.Dispose();
        _settingsWindow?.Close();
        _tray?.Dispose();
        _tray = null;
        _flyout?.CloseForExit();
        _singleInstance?.ReleaseMutex();
        _singleInstance?.Dispose();
        Exit();
    }
}
