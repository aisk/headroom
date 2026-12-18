# Headroom

<img src="windows/docs/screenshot.png" alt="Headroom usage panel" align="right" width="287">

Headroom shows how much quota you have left in your AI coding CLIs: **Antigravity (`agy`)**, **Claude Code**, **Codex**, and **Grok**.

It does not talk to any vendor server itself and never reads your credentials. It runs the CLIs you already have installed and signed in, asks them for your usage with commands that send no prompts and spend no tokens, and shows the result. See the [Windows README](windows/README.md#will-this-get-my-account-banned-or-use-up-my-tokens) for the details.

<br clear="right">

## Frontends

| Folder | Platform | Status |
| --- | --- | --- |
| [`windows/`](windows) | Windows tray app (C#, WinUI 3) | [Microsoft Store](https://apps.microsoft.com/detail/9N2X3T516ZFW?mode=direct) |
| [`macos/`](macos) | macOS menu bar app (Swift, SwiftUI) | DMG releases |
| [`cli/`](cli) | Command line for macOS and Linux (Python, one-file zipapp) | Build from source |

Each folder builds on its own; see its README.

## License

Headroom is licensed under the [GNU General Public License v3.0](LICENSE). Privacy policy: [PRIVACY.md](PRIVACY.md).

Headroom is not affiliated with Google, Anthropic, OpenAI, or xAI. Product names are used only to identify the CLIs it works with.
