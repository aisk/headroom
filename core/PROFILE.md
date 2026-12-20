# Headroom profile `headroom/1`

Headroom embeds [Headroom Script](../lang/SPEC.md) to describe **providers**: the code that asks an AI CLI for its usage and turns the answer into a usage snapshot. Each frontend (C# on Windows, Swift on macOS, JavaScript in GNOME Shell, Python for the CLI) runs the same scripts with its own interpreter and its own implementation of the host functions below.

Scripts cannot start processes, read the environment or touch files. Everything that talks to a CLI is a **probe**: an effectful host function, compiled into each frontend, that runs fixed commands with fixed arguments and settings and returns their raw output (§5). Scripts only decide what that output means. Changing a script can therefore make Headroom show wrong numbers, but never run a different command, send a prompt, or change the user's settings.

## 1. Loading

Release builds load the prelude and the providers **only from inside the shipped program**: the signed bundle's resources on macOS (`Contents/Resources/core`), resources embedded in the assembly on Windows, the extension's own folder (`core/`) in GNOME Shell, the files inside the zipapp archive for the CLI. They never read scripts from the working directory, the data directory, or a path given by an environment variable. Debug builds (for the CLI: running from a source checkout) may additionally honour `HEADROOM_CORE_DIR`, a folder laid out like this one (`prelude.xml`, `providers/*.xml`). Tests load from the repository.

The engine is created with the profile `headroom/1`, the host functions of §5 are registered, and `prelude.xml` is loaded as the only prelude.

## 2. Provider modules

A provider is a module in `providers/`, named after its id, that binds `provider` and `fetch`:

```xml
<module lang="1" profile="headroom/1">
  <let name="provider">
    <map><id>grok</id><name>Grok</name><binary>grok</binary></map>
  </let>
  <let name="helper">…</let>
  <let name="fetch">
    <fn params="">…</fn>
  </let>
</module>
```

`provider` is a map:

| Key | Type | Meaning |
| --- | --- | --- |
| `id` | string, required | Stable identifier, used in settings (`claude`, `codex`, …). |
| `name` | string, required | Display name. |
| `binary` | string, required | CLI whose presence makes the provider count as installed. |
| `override-env` | string, optional | Environment variable that may hold an explicit path to the binary. |
| `pause-when-signed-out` | bool, optional | `true`: after a `sign-in` failure, automatic refreshes stop until the user refreshes manually. Default `false`. |

Other keys, wrong types, or a `fetch` that is not a function without parameters reject the module when it is loaded. `fetch` is called on every refresh, with probes available; its value is the result (§3).

## 3. Results

`fetch` must return a map:

| Key | Type | Meaning |
| --- | --- | --- |
| `windows` | list, optional (default empty) | Quota windows. |
| `account` | string or null | Account shown in the panel. |
| `plan` | string or null | Plan name. |
| `note` | string or null | A message shown in place of, or below, the windows. |

Each window is a map with `label` (string, required), `used` (number, required; the host clamps it to 0–100), `group` (string or null), `resets-at` (`YYYY-MM-DDTHH:MM:SSZ` or null) and `reset-text` (string or null: raw text, shown when there is no `resets-at`). Unknown keys and wrong types are a `script` error. The host stamps the fetch time.

An error leaving `fetch` becomes the provider's failure: kind `sign-in` means sign-in required; every other kind is a general failure with the error's message. A `script` error is also written to the debug log with its location.

Every string shown (`account`, `plan`, `note`, `label`, `group`, `reset-text` and error messages) can carry text a CLI printed, so the host makes it safe before showing it: tabs and line breaks become spaces; other control characters (U+0000–U+001F, U+007F–U+009F) and the bidirectional controls U+061C, U+200E, U+200F, U+202A–U+202E and U+2066–U+2069 become `?`; and text longer than 500 characters is cut to 499 followed by `…`.

## 4. Error kinds

Besides the language's `general` and `script`:

| Kind | Raised for |
| --- | --- |
| `sign-in` | The CLI needs the user to sign in. |
| `timeout` | A process or request outlived its timeout. |
| `rpc` | A JSON-RPC error response. |
| `not-found` | A probe could not find its CLI. |

## 5. Host functions

### 5.1 `parse-reset s` (pure)

A human reset description read as in §6, as `YYYY-MM-DDTHH:MM:SSZ`, or `null`. It uses the context's clock and local time zone.

### 5.2 Probes (effectful)

Probes take no arguments and are the only way a script reaches a CLI. Each one is implemented by the host and runs exactly the commands described here.

| Probes | Return |
| --- | --- |
| `grok-version`, `agy-version`, `claude-version` | A version string or `null`. |
| `grok-usage`, `agy-usage`, `claude-auth-status`, `claude-usage` | `{code, stdout, stderr}` |
| `codex-usage` | See §5.6. |

**Common behaviour**

- The provider's binary (with its `override-env`) is located once per fetch; every process of the fetch uses that absolute path. When it is missing, the probe raises `not-found` with `{name} not found.`, where `{name}` is the probe's CLI name below; scripts usually catch it to add install instructions.
- Processes run with standard input closed, standard output and standard error decoded as UTF-8 (invalid bytes become U+FFFD) and kept up to 1 MiB each, and `PATH` set to the host's CLI search path (so `#!/usr/bin/env node` shims work). When a process exits or times out, its whole process tree is killed. On Windows, `.cmd` and `.bat` files run through `%SystemRoot%\System32\cmd.exe /d /s /c`.
- **Versions.** `grok-version`, `agy-version` and `claude-version` run the binary with `--version`, with the same working directory and environment as that CLI's other probes, and return the first `major.minor[.patch]` in the first 200 characters of its standard output as `x.y.z`, or `null`. The result is cached for the rest of the fetch. Scripts compare it with the minimum themselves (`version-compare`) and write their own messages.
- **Version gate.** Old CLIs may treat `/usage` as a prompt, so the host does not rely on scripts for this: before the main command of a probe with a minimum version, the host takes the version (running the version probe if the script has not) and, when it is unknown or lower than the minimum, raises a `script` error instead of running anything. A correct script checks first and never hits this.
- Main commands return `{code, stdout, stderr}`. A non-zero exit is not an error.
- Failures the probe raises itself (`{bin}` is the binary's file name without extension, `{n}` a timeout in whole seconds; `{reason}` is the platform's own text and not part of the conformance tests):

  | Situation | Kind | Message |
  | --- | --- | --- |
  | Start failed | `general` | `Failed to start {file name}: {reason}` |
  | Process timed out | `timeout` | `{bin} timed out after {n}s.` |
  | RPC error response | `rpc` | `{method}: {error message}` |
  | RPC request timed out | `timeout` | `{label} did not answer {method} within {n}s.` |
  | RPC server exited | `general` | `{label} exited: {line}`, where `{line}` is the last standard error line containing `ERROR`, else the last non-empty one, as `first-line` gives it; or `{label} exited unexpectedly.` |
  | RPC write failed | `general` | `{label} connection failed: {reason}`; when the server exits within 1 s, the RPC server exited message instead |

### 5.3 Grok

`grok-version` and `grok-usage`. CLI name `Grok CLI`. Minimum version `2.0.0`, version timeout 15 s. Main command `grok usage --json`, timeout 30 s, in the app's working directory (the CLI uses `/`, like an app started from the macOS Finder).

### 5.4 Antigravity

`agy-version` and `agy-usage`. CLI name `agy CLI`. Minimum version `1.1.11`, version timeout 10 s. Main command `agy -p /usage --output-format json`, timeout 90 s. Both commands run in a new temporary directory (`headroom-agy-…`) that is deleted afterwards, with `AGY_CLI_DISABLE_AUTO_UPDATE=true`, `NO_COLOR=1`, and a browser launcher that always fails: `BROWSER` points to it, and except on Windows, its directory (which also holds failing `open` and `xdg-open`) comes first in `PATH`. This keeps a signed-out CLI from opening sign-in pages.

### 5.5 Claude Code

`claude-version`, `claude-auth-status` and `claude-usage`. CLI name `Claude Code`. Minimum version `2.0.0` (gating both main commands), version timeout 15 s. All run in the probe directory `ClaudeProbe` inside Headroom's data directory (`%LOCALAPPDATA%\Headroom` on Windows, `~/Library/Application Support/Headroom` on macOS, `$XDG_DATA_HOME/Headroom` or `~/.local/share/Headroom` on Linux).

- `claude-auth-status`: `claude auth status --json`, timeout 15 s.
- `claude-usage`: writes `probe-settings.json` (`{"remoteControlAtStartup":false,"disableAllHooks":true}`) into the probe directory, then runs `claude --strict-mcp-config --settings <that file> /usage` with `NO_COLOR=1`, timeout 60 s. Afterwards it deletes the transcript folder Claude Code created for the probe directory: `<config>/projects/<name>`, where `<config>` is `CLAUDE_CONFIG_DIR` or `~/.claude` and `<name>` is the probe directory's full path with every character that is not an ASCII letter or digit replaced by `-`; only when `<name>` ends with `-Headroom-ClaudeProbe`.

### 5.6 Codex

`codex-usage`. CLI name `Codex CLI`. No version gate. Starts `codex -s read-only -a never app-server` as a JSON-RPC 2.0 server (newline-delimited JSON on stdin/stdout, label `codex app-server`) and:

1. requests `initialize` with `{"clientInfo":{"name":"headroom","version":"0.1.0"}}` (timeout 30 s), then sends the notification `initialized`; failures are raised;
2. requests `account/read` with `{}` (timeout 20 s);
3. requests `account/rateLimits/read` without params (timeout 20 s);
4. stops the server: closes its standard input, waits up to 2 s, kills its process tree.

It returns `{account, account-error, rate-limits, rate-limits-error}`: each request's `result` (`null` when absent or failed) and its failure as `{kind, message}` (`null` when it succeeded). The client ignores notifications and requests from the server and responses whose `id` does not match, and keeps draining standard error.

### 5.7 Logging

`log` output goes to the debug log in debug builds (the CLI: with `--debug`) and nowhere in release builds. Scripts never log raw CLI output: it contains account details.

## 6. Reset descriptions

`parse-reset` reads descriptions such as `resets Nov 5, 7pm (Asia/Tokyo)`, `Resets 11:30pm (Europe/Paris)`, `resets Nov 5 at 7:30pm` or `resets 3am`:

1. Trim; remove a leading `reset` or `resets` (any case) and the whitespace after it.
2. If the text ends in `(Zone)` where `Zone` matches `[A-Za-z_]+(/[A-Za-z0-9_+-]+)*`, remove it; it is an IANA time zone. An unknown zone, or none, means the local zone.
3. Replace ` at ` (any case, surrounded by whitespace) and `,` with a space; collapse runs of whitespace; trim. Empty text gives `null`.
4. Try, in order, with English month names (`MMM` = `Jan`, `MMMM` = `January`, any case) and `am`/`pm` in any case directly after the number or after a space:
   - time only: `h:mm am`, `h am`, `H:mm` (24-hour). The result is today at that time in the zone; if that is not after now, tomorrow.
   - date and time: `MMM d h:mm am`, `MMM d h am`, `MMM d yyyy h:mm am`, `MMM d yyyy h am`, `MMMM d h:mm am`, `MMMM d h am`, `MMM d`, `MMMM d`, `MMM d yyyy` (a date alone is midnight). Without a year, the year is the current year in the zone, plus one when the result would be more than a day before now.
5. Anything else gives `null`.

## 7. Prelude

`prelude.xml` is written in Headroom Script and binds, in this order:

| Binding | Value |
| --- | --- |
| `as-string x`, `as-number x`, `as-map x` | `x` when it has that type, else `null`. |
| `as-list x` | `x` when it is a list, else an empty list. |
| `has-marker text markers` | Whether `text` contains any of the strings in `markers`, ignoring ASCII case. |
| `extract-json-object text` | The outermost `{…}` of output that may have log lines around a JSON object, or `null`. |
| `first-line s` | The first line (split on `\n`) that is not empty after trimming, trimmed, cut to 200 scalars plus `…` when longer; `null` when there is none or `s` is `null`. |
| `version s` | The first `major.minor[.patch]` in the first 200 characters of `s` as `x.y.z` (patch defaults to `0`), or `null` (also for `null`). |
| `version-compare a b` | `-1`, `0` or `1`, comparing two version strings numerically; a `general` error when either is not one. |
| `is-at-least found minimum` | Whether the version `found` is known and at least `minimum`. |

## 8. Limits

A fetch has a deadline of 180 seconds; when it passes the call is cancelled (language §3.5) and the provider fails with `{name} did not finish its usage check within 180s.`

## 9. Future third-party scripts

Today every script ships inside the app, and the host trusts it. A third-party script would be untrusted, and today nothing would stop it from doing the following:

- **It can read other CLIs.** Any module can call every probe, so a "grok" script could run `claude-auth-status` or `codex-usage` and show another vendor's account or plan as its own.
- **It can call probes repeatedly.** A main command is not cached, so a script could run it in a loop until the fetch deadline, spawning processes and calling the vendor's usage endpoint with the user's credentials.
- **Its metadata reaches the host.** `binary` and `override-env` decide which file the host looks for, so a script could probe whether arbitrary executables exist.
- **It can exhaust the interpreter.** §7 of the language bounds steps, sizes and call depth, but a built-in can still take time or memory out of proportion to one step (comparing or encoding values that share structure, for example), and the depth of values is not bounded.

Before scripts from users are allowed, the host must at least: load them from a separate directory, off by default and enabled per file with the approval tied to the file's hash; take the binary and override variable of a provider from its own table instead of the script; let each module declare the probes it uses and refuse the others; run each main command at most once per fetch; check regex patterns against the subset of language §5.4; refuse built-in provider ids; and bound the depth of values and the work of each built-in. Their text is shown as plain text, without links, made safe as in §3.

## 10. Conformance

`conformance/` holds this profile's tests: `profile.xml` (prelude and host functions) and one file per provider. See its README.
