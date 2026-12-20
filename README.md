# Headroom

Headroom shows how much quota you have left in your AI coding CLIs: **Antigravity**, **Claude Code**, **Codex**, and **Grok**.

It never talks to vendor servers itself and never reads your credentials: it asks the CLIs you have already signed in for their usage, the same way you would by hand.

![Headroom on macOS, Windows and GNOME](docs/screenshot.png)

## Frontends

| Folder | Platform | Status |
| --- | --- | --- |
| [`windows/`](windows) | Windows tray app (C#, WinUI 3) | Microsoft Store |
| [`macos/`](macos) | macOS menu bar app (Swift, SwiftUI) | DMG releases |
| [`gnome/`](gnome) | GNOME Shell extension (JavaScript) | Build from source |
| [`cli/`](cli) | Command line for macOS and Linux (Python, one-file zipapp) | Build from source |

Each folder builds on its own; see its README.

<a href="https://apps.microsoft.com/detail/9N2X3T516ZFW?mode=direct"><img src="https://get.microsoft.com/images/en-us%20dark.svg" alt="Get it from Microsoft" width="200"></a>

## How it works

| Tool | What Headroom runs |
| --- | --- |
| Antigravity | `agy -p /usage --output-format json` |
| Claude Code | `claude auth status --json`, then `claude /usage` |
| Codex | `codex app-server` (`account/read`, `account/rateLimits/read`) |
| Grok | `grok usage --json` (Grok CLI 2.0 or later) |

Tools whose CLI is not installed are hidden.

## Will this get my account banned, or use up my tokens?

Headroom is designed to avoid both:

- **No unofficial API access.** No stored credentials, private endpoints, or imitating a browser or CLI. The data comes from the vendor's own CLI.
- **No prompts are sent.** Every query above is a local command or an account query, so polling uses no tokens and no message quota.
- **Old CLIs are skipped.** On an old CLI, `/usage` might be treated as an ordinary prompt, so Headroom checks the version first (agy ≥ 1.1.11, Claude Code ≥ 2.0) and refuses to run it otherwise.
- **Your setup is left alone.** Codex runs in a read-only sandbox, Claude Code without hooks or MCP servers, agy without self-updates. Settings are not changed, and Claude Code transcripts made by the check are deleted.
- **Signed-out CLIs are not hammered.** Claude Code's login is checked first; a signed-out agy is not polled again until you refresh by hand.

The traffic is what the CLI sends when you check usage by hand, a few times an hour. This is no guarantee from any vendor; check their terms if unsure.

## Headroom Script

The usage of each CLI is read by a script in Headroom Script, a small Scheme-like language written as XML and made for embedding. The language is in [`lang/`](lang), and Headroom's scripts in [`core/`](core).

## License

Headroom is licensed under the [GNU General Public License v3.0](LICENSE).

Headroom is not affiliated with Google, Anthropic, OpenAI, or xAI. Product names are used only to identify the CLIs it works with.
