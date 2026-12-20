# Headroom CLI

A command line frontend that prints the same usage report as the Windows and macOS apps and the GNOME Shell extension:

```
$ headroom
Antigravity
  Gemini Models · Weekly            0%  ░░░░░░░░░░░░░░░░░░░░  resets in 7d (Dec 25 21:48)
  Claude and GPT models · Weekly   45%  █████████░░░░░░░░░░░  resets in 6d 2h (Dec 25 00:12)
Claude · Max · me@example.com
  All models · Weekly   13%  ███░░░░░░░░░░░░░░░░░  day 2 of 7 · resets Dec 24 at 7pm (Asia/Tokyo)
Grok · Free
  Usage    0%  ░░░░░░░░░░░░░░░░░░░░  resets in 29d 4h (Jan 17 02:38)
```

```
headroom [provider ...] [--json] [--debug]
```

- Without arguments it checks every provider whose CLI is installed: `antigravity`, `claude`, `codex`, `grok`.
- `--json` prints `{"providers": [...]}` with each provider's windows, or its error (`signIn` is true when the CLI needs you to sign in).
- `--debug` writes script errors and script `log` output to standard error.
- The exit status is 0 when every provider answered, 1 when one failed, 2 when the scripts could not be loaded.

It runs the same provider scripts (`core/providers/*.xml`) and the same probes as the apps, so the same rules hold: it only runs fixed commands that send no prompts and spend no tokens, and never reads your credentials. See the [main README](../README.md#how-it-works).

## Requirements

macOS or Linux with Python 3.9 or later; only the standard library is used. On macOS, `python3` comes with the Command Line Tools (`xcode-select --install`), which git needs too. Windows is not supported yet.

## Install

The CLI ships as one file, a [zipapp](https://docs.python.org/3/library/zipapp.html) that carries the provider scripts inside:

```sh
python3 cli/build.py                 # writes cli/dist/headroom (about 50 KB)
install -m 755 cli/dist/headroom ~/.local/bin/headroom
```

The zipapp reads its scripts only from inside the archive. Run from a source checkout (`python3 -m headroom` in `cli/`), it reads them from the repository's `core/`, or from `HEADROOM_CORE_DIR` when that is set, so script changes can be tried without rebuilding.

## Development

```sh
cd cli
python3 -m unittest discover -s tests -t .   # conformance, host and probe tests
uvx --from 'mypy<1.19' mypy                  # type check, configured in pyproject.toml
```

The code is fully type annotated and must keep running on Python 3.9 (`from __future__ import annotations`, `typing.Optional`/`Union` outside annotations, no `match`).

The interpreter and the conformance tests also run on Windows (with the `tzdata` package for time zones: `uv run --with tzdata python -m unittest …`); the probes are POSIX only, so `test_probes.py` needs macOS or Linux.

| Path | Contents |
| --- | --- |
| `headroom/script/` | The Headroom Script interpreter (`lang/SPEC.md`): values, XML documents, evaluator, standard library, JSON, regex, time. Knows nothing about providers. |
| `headroom/profile.py`, `headroom/resets.py` | The Headroom profile (`core/PROFILE.md`): host functions, provider modules, results, reset descriptions. |
| `headroom/probes/` | Probes: locating CLIs, running processes, the Codex JSON-RPC client. |
| `headroom/providers.py` | Loading the scripts and running fetches. |
| `headroom/__main__.py` | Arguments and output. |
| `tests/` | `test_conformance.py` runs `lang/conformance` and `core/conformance`; `test_schema.py` keeps `lang/headroom-script.xsd` in step with the interpreter; `test_host.py` keeps the probes' CLI table in step with the profile and the scripts; `test_probes.py` runs scripts against fake CLIs. |
