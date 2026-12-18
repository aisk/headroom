# Headroom

<img src="windows/docs/screenshot.png" alt="Headroom usage panel" align="right" width="287">

Headroom shows how much quota you have left in your AI coding CLIs: **Antigravity (`agy`)**, **Claude Code**, **Codex**, and **Grok**.

It does not talk to any vendor server itself and never reads your credentials. It runs the CLIs you already have installed and signed in, asks them for your usage the same way you would by hand, and shows the result.

## Will this get my account banned, or use up my tokens?

Headroom is designed to avoid both:

- **No unofficial API access.** It never reads your stored credentials, never calls private web endpoints, and never imitates a browser or a CLI. The usage data comes from the vendor's own CLI.
- **No prompts are sent.** Every query is a local command or an account query (see [How it works](#how-it-works)). None of them starts a conversation with a model, so polling uses no tokens and no message quota.
- **Old CLIs are skipped.** On an old CLI, `/usage` might be treated as an ordinary prompt, so Headroom checks the version first (agy ≥ 1.1.11, Claude Code ≥ 2.0) and refuses to run it otherwise.
- **Your setup is left alone.** Probes run with a read-only sandbox (Codex), with hooks and MCP servers disabled for that one process (Claude Code), and with self-updates disabled (agy). Your saved settings are not changed. Claude Code transcripts created by the probe are deleted afterwards.
- **Signed-out CLIs are not hammered.** Claude Code's login is checked before `/usage` runs. If agy is signed out, Headroom stops polling it until you refresh by hand, so it cannot keep trying to sign in.

The traffic is what the CLI itself sends when you check usage by hand, a few times an hour. This is not a guarantee from any vendor; check their terms if you are unsure.

<br clear="right">

## Frontends

| Folder | Platform | Status |
| --- | --- | --- |
| [`windows/`](windows) | Windows tray app (C#, WinUI 3) | [Microsoft Store](https://apps.microsoft.com/detail/9N2X3T516ZFW?mode=direct) |
| [`macos/`](macos) | macOS menu bar app (Swift, SwiftUI) | DMG releases |
| [`cli/`](cli) | Command line for macOS and Linux (Python, one-file zipapp) | Build from source |

Each folder builds on its own; see its README for installing, using and building it.

## How it works

For each tool, Headroom runs one of these commands or protocols, which the CLI provides for reading usage, and parses the output:

| Tool | What Headroom runs |
| --- | --- |
| Antigravity | `agy -p /usage --output-format json`: the CLI's built-in usage report. |
| Claude Code | `claude auth status --json` to check the login, then `claude /usage`: the same `/usage` command you can type in Claude Code. |
| Codex | `codex app-server`: the JSON-RPC server Codex provides for editor integrations, queried with `account/read` and `account/rateLimits/read`. |
| Grok | `grok usage --json`: the CLI's built-in usage report (Grok CLI 2.0 or later). |

Tools whose CLI is not installed are hidden.

## Headroom Script

Headroom also contains a small language made for embedding in applications. It works like Scheme (expressions, lexical scope, closures, immutable values), but it has no text syntax of its own: **an XML document is the syntax tree**. Each element is a special form or a function call, attributes are static options, and child elements are arguments.

```xml
<module lang="1">
  <let name="factorial">
    <fn params="n">
      <if>
        <le><get name="n"/><num>1</num></le>
        <num>1</num>
        <mul>
          <get name="n"/>
          <factorial>
            <sub><get name="n"/><num>1</num></sub>
          </factorial>
        </mul>
      </if>
    </fn>
  </let>

  <let name="main">
    <fn params="">
      <log>
        <factorial><num>5</num></factorial>
      </log>
    </fn>
  </let>
</module>
```

A function is called by writing its name as an element, so `<factorial>` is used exactly like the built-in `<mul>`. The application loads the module and calls `main`; the script prints `120` through `log`, and the application decides where that goes: a log file, standard error, or nowhere.

The language itself can only compute: lists, maps, strings, regular expressions, JSON and time. Everything else comes from the host, which registers its own functions (in Headroom: running a CLI and returning its output) and calls the functions scripts define. Evaluation is bounded in depth, steps and sizes, so a script cannot hang or exhaust the application.

Headroom uses it so that the frontends share one description of each provider instead of a parser per platform. The macOS app and the command line run the scripts today; the Windows app still has its own C# parsers until its interpreter is written.


| Folder | Contents |
| --- | --- |
| [`lang/`](lang) | The language: [specification](lang/SPEC.md), an [XML Schema](lang/headroom-script.xsd) for editors, and the conformance tests every interpreter must pass. Interpreters exist in Swift and Python; C# is to come. |
| [`core/`](core) | Headroom's use of it: the [profile](core/PROFILE.md) (host functions and results), the prelude, one script per provider, and their tests. |

## License

Headroom is licensed under the [GNU General Public License v3.0](LICENSE).

Headroom is not affiliated with Google, Anthropic, OpenAI, or xAI. Product names are used only to identify the CLIs it works with.
