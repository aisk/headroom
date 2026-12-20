# Headroom for GNOME Shell

A GNOME Shell extension that shows how much quota is left in **Antigravity**, **Claude Code**, **Codex**, and **Grok**. It runs the same provider scripts as [Headroom for Windows](../windows), [for macOS](../macos) and the [command line](../cli), with its own JavaScript interpreter and probes.

Headroom never talks to vendor servers itself and never reads your credentials. It asks the CLIs you already have signed in for their usage, using commands that send no prompts and spend no tokens. See the [main README](../README.md#how-it-works) for the commands it runs and [why this does not use up your tokens or risk your account](../README.md#will-this-get-my-account-banned-or-use-up-my-tokens).

![Headroom in the GNOME Shell top bar](../docs/screenshots/gnome.png)

## Install

Requires GNOME Shell 47 to 51 and at least one of the supported CLIs installed and signed in. Nothing else is needed: the extension is JavaScript only.

Download `headroom@aisk.github.io.shell-extension.zip` from [Releases](https://github.com/aisk/headroom/releases/latest), then:

```sh
gnome-extensions install --force headroom@aisk.github.io.shell-extension.zip
# Log out and back in, so GNOME Shell sees the new extension, then:
gnome-extensions enable headroom@aisk.github.io
```

## Usage

Click the icon in the top bar to see your usage. The icon shows one bar per tool, which turns red at 10% or less. The buttons in the panel refresh now and open the settings.

Settings: which tools to show (tools that are turned off are never run), the refresh interval (5 minutes by default, or manual only), whether opening the panel refreshes data older than 2 minutes, and whether to show your account email in full, partially hidden, or not at all.

GNOME Shell turns extensions off while the screen is locked, so nothing is polled then; usage is read again when you unlock.

### Finding the CLIs

GNOME Shell does not see what your shell's startup files add to `PATH` (nvm, npm's global directory and so on). So Headroom looks in the session's `PATH`, in the `PATH` of your login shell (read once when the extension starts, by running `$SHELL -l -i -c` with a 5 second limit) and in common install directories such as `~/.local/bin`. The same list is the `PATH` the CLIs run with, so `#!/usr/bin/env node` shims find their runtime.

A CLI installed after you logged in, in a directory that is new to all of these, is found after the next login.

### What runs, and where

- The CLIs are started with `setsid`, and `kill` ends the whole process group when a CLI exits or runs out of time, so no helper is left behind. Both are part of util-linux; without them only the CLI itself is killed.
- The scripts are read only from the extension's own `core/` folder.
- Besides GNOME's settings, Headroom writes to `~/.local/share/Headroom/ClaudeProbe` (the folder Claude Code is asked from, with a settings file that turns its hooks off for that one process) and to a temporary folder while Antigravity is asked.
- The scripts are interpreted inside GNOME Shell, a few milliseconds at a time, and the CLIs are waited for without blocking it. Script errors, and what scripts log, are written to the journal when the session has `HEADROOM_DEBUG=1` set; raw CLI output is never logged.

## Build

Requires `make`, `python3` (for the zip) and, for the tests, `gjs`.

```sh
make test      # the conformance tests of lang/ and core/, and tests of probes and refresh behavior
make zip       # build/headroom@aisk.github.io.shell-extension.zip; VERSION=1.2.3 make zip to set the version name
make install   # installs the zip for you with gnome-extensions
```

To try a change without touching your session, run a nested shell (`dbus-run-session -- gnome-shell --devkit` on GNOME 49 and later, `--nested --wayland` before) after `make install`.

| Path | Contents |
| --- | --- |
| `script/` | The [Headroom Script](../lang) interpreter, including the XML parser it needs. Plain JavaScript, with no knowledge of providers or GNOME. |
| `profile/` | The Headroom profile ([`core/PROFILE.md`](../core/PROFILE.md)): provider modules, results, reset descriptions, and loading the scripts. |
| `probes/` | The host functions: finding CLIs, running them, the Codex JSON-RPC client. |
| `usage/` | Refreshing, and the texts the panel shows. |
| `ui/`, `extension.js`, `stylesheet.css` | The top bar icon and the panel. |
| `prefs.js`, `schemas/` | The settings window and its GSettings schema. |
| `tests/` | The shared conformance tests of `lang/` and `core/`; checks that the host's tables agree with the profile and the scripts; and tests of processes, probes, refresh behavior and texts, run with `gjs`. |

The provider scripts are not kept here: `make zip` copies them from [`core/`](../core) into the extension.

### How the interpreter runs

Probes wait for processes, so they are asynchronous; everything else in a script is not. A promise per element would be far too slow in GJS, so the evaluator is written as generators that a small driver steps through (`script/interpreter.js`). A script runs synchronously until a probe returns a promise, which the driver waits for. Every few hundred elements the driver may also give way to the main loop, and every 16 nested calls it continues on an empty native stack, so the deepest script the language allows (256 calls) cannot overflow it.

## License

[GPL-3.0](../LICENSE). Not affiliated with Google, Anthropic, OpenAI, or xAI.
