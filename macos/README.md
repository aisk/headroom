# Headroom for macOS

A menu bar app that shows how much quota is left in **Antigravity**, **Claude Code**, **Codex**, and **Grok**. It runs the same provider scripts as [Headroom for Windows](../windows), the [GNOME Shell extension](../gnome) and the [command line](../cli), with its own Swift interpreter and probes.

Headroom never talks to vendor servers itself and never reads your credentials. It asks the CLIs you already have signed in for their usage, using commands that send no prompts and spend no tokens. See the [main README](../README.md#how-it-works) for the commands it runs and [why this does not use up your tokens or risk your account](../README.md#will-this-get-my-account-banned-or-use-up-my-tokens).

Usage is read by the shared [provider scripts](../core), bundled inside the app.

## Install

Requires macOS 13 or later. Download `Headroom-<version>.dmg` from [Releases](https://github.com/aisk/headroom/releases/latest) (universal: Apple silicon and Intel) and drag Headroom into Applications.

The app is not notarized by Apple, so macOS refuses to open it at first ("Headroom is damaged" or "cannot be verified"). Remove the download quarantine flag once:

```sh
xattr -dr com.apple.quarantine /Applications/Headroom.app
```

Alternatively, try to open it, then choose **Open Anyway** in **System Settings › Privacy & Security**.

## Usage

Click the menu bar icon to see your usage; right-click it for Refresh, Settings and Quit. The icon shows one bar per tool, which turns red below 10%.

Settings: launch at login, which tools to show, refresh interval, and whether to show your account email in full, partially hidden, or not at all.

## Build

Requires Xcode 16.

```sh
swift test
make app    # build/Headroom.app
make dmg    # build/Headroom-<version>.dmg (universal); VERSION=1.2.3 make dmg to set the version
```

| Path | Contents |
| --- | --- |
| `Sources/HeadroomCore/Script` | The [Headroom Script](../lang) interpreter. |
| `Sources/HeadroomCore/Profile` | The Headroom profile ([`core/PROFILE.md`](../core/PROFILE.md)): provider modules, results, reset descriptions. |
| `Sources/HeadroomCore/Probes`, `Cli` | The macOS host functions: finding CLIs, running them, the Codex JSON-RPC client. |
| `Sources/HeadroomCore/Providers` | The provider scripts of [`core/`](../core), copied into the app bundle, run with the macOS probes. |
| `Sources/HeadroomCore/Usage`, `Settings` | Refreshing, the usage model, and the user's settings. |
| `Sources/Headroom` | The menu bar app: status item, panel, settings window. |
| `Tests/HeadroomCoreTests` | The shared conformance tests of `lang/` and `core/`; checks that the host's tables agree with the profile, the scripts and the schema; and tests of processes, settings and refresh behavior. |

## License

[GPL-3.0](../LICENSE). Not affiliated with Google, Anthropic, OpenAI, or xAI.
