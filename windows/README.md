# Headroom for Windows

A tray app that shows how much quota is left in your AI coding CLIs. See the [main README](../README.md) for what it shows and how it works.

## Install

Get it from the [Microsoft Store](https://apps.microsoft.com/detail/9N2X3T516ZFW?mode=direct). Requires Windows 10 2004 or later and at least one of the supported CLIs installed and signed in.

Right-click the tray icon for **Refresh now**, **Settings**, and **Quit**. Usage refreshes every 5 minutes, when the panel is opened with data older than 2 minutes, and on demand; in Settings you can change that (including manual only), start Headroom with Windows, and turn off tools you don't want (they are then never run). Windows puts new tray icons in the overflow area (^); drag the icon next to the clock to keep it visible.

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

- `src/Headroom.Core`: CLI discovery and usage providers (no UI). `Script` is the [Headroom Script](../lang) interpreter and `Providers/Scripted` runs the provider scripts of [`core/`](../core), which are embedded in the assembly, with the Windows probes. The native providers next to it are used only if a script fails to load.
- `src/Headroom`: the WinUI 3 app: tray icon, flyout panel, view models.
- `tests/Headroom.Core.Tests`: the shared conformance tests of `lang/` and `core/`, and parser and behavior tests based on real CLI output.

## License

Headroom is licensed under the [GNU General Public License v3.0](../LICENSE).

Headroom is not affiliated with Google, Anthropic, OpenAI, or xAI. Product names are used only to identify the CLIs it works with.
