# Headroom

<img src="docs/screenshot.png" alt="Headroom usage panel" align="right" width="287">

Headroom is a small Windows tray app that shows how much quota you have left in your AI coding CLIs: **Antigravity (`agy`)**, **Claude Code**, **Codex**, and **Grok**.

It does not talk to any vendor server itself. It runs the CLIs you already have installed and signed in, asks them for your usage the same way you would by hand, and shows the result in a panel in the taskbar notification area. See the [main README](../README.md#how-it-works) for the commands it runs and [why this does not use up your tokens or risk your account](../README.md#will-this-get-my-account-banned-or-use-up-my-tokens).

<br clear="right">

## Refreshing

By default, usage refreshes every 5 minutes, when the panel is opened with data older than 2 minutes, or on demand from the refresh button or the tray menu. All of this can be changed in Settings.

## Install

<a href="https://apps.microsoft.com/detail/9N2X3T516ZFW?mode=direct"><img src="https://get.microsoft.com/images/en-us%20dark.svg" alt="Get it from Microsoft" width="200"></a>

Requires Windows 10 2004 or later and at least one of the supported CLIs installed and signed in.

Right-click the tray icon for **Refresh now**, **Settings**, and **Quit**. In Settings you can make Headroom start with Windows, turn off tools you don't want to see (they are then never run), and choose how often usage refreshes, including manual only. Windows puts new tray icons in the overflow area (^); drag the icon next to the clock to keep it visible.

## Build

Requires the .NET 10 SDK.

```powershell
dotnet build src/Headroom -p:Platform=x64
dotnet test tests/Headroom.Core.Tests
```

The default build is unpackaged and bundles the Windows App SDK. The Microsoft Store package (x64 and ARM64) is compiled with Native AOT, which also needs the Visual Studio Build Tools with the C++ workload (MSVC and a Windows SDK). The .NET SDK's MSBuild builds it; vswhere must be on `PATH` so Native AOT can find the MSVC linker. Symbol packages need `mspdbcmf.exe`, which only ships with Visual Studio's .NET workload, so they are turned off:

```powershell
$env:PATH = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer;$env:PATH"
dotnet msbuild src/Headroom -restore -p:Configuration=Release -p:Platform=x64 -p:Packaged=true -p:GenerateAppxPackageOnBuild=true -p:UapAppxPackageBuildMode=StoreUpload -p:AppxBundle=Always "-p:AppxBundlePlatforms=x64|ARM64" -p:AppxSymbolPackageEnabled=false -p:AppxPackageDir=$PWD\artifacts\AppPackages\
```

## Project layout

- `src/Headroom.Core`: CLI discovery, usage providers, and output parsers (no UI).
- `src/Headroom`: the WinUI 3 app: tray icon, flyout panel, view models.
- `tests/Headroom.Core.Tests`: parser and behavior tests based on real CLI output.

## License

Headroom is licensed under the [GNU General Public License v3.0](../LICENSE).

Headroom is not affiliated with Google, Anthropic, OpenAI, or xAI. Product names are used only to identify the CLIs it works with.
