"""The probes (PROFILE.md §5) for macOS and Linux. One session serves one fetch: it locates binaries and caches versions."""

from __future__ import annotations

import os
import shutil
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
import re
from typing import Callable, Dict, List, Optional, Tuple

from ..script.context import Context
from ..script.interpreter import Call, Implementation
from ..script.values import ScriptError, ScriptMap, Value
from . import process

Version = Tuple[int, int, int]
_VERSION = re.compile(r"([0-9]+)\.([0-9]+)(?:\.([0-9]+))?")


def parse_version(text: Optional[str]) -> Optional[Version]:
    """The first `major.minor[.patch]` in the first 200 characters of `text`; the patch defaults to 0."""
    match = _VERSION.search(text[:200]) if text is not None else None
    if match is None:
        return None
    return int(match.group(1)), int(match.group(2)), int(match.group(3) or 0)


def version_text(version: Version) -> str:
    return ".".join(str(part) for part in version)


@dataclass(frozen=True)
class Cli:
    binary: str
    name: str
    override_variable: Optional[str] = None
    minimum: Optional[Version] = None
    version_timeout: float = 15


GROK = Cli("grok", "Grok CLI", minimum=(2, 0, 0), version_timeout=15)
AGY = Cli("agy", "agy CLI", override_variable="ANTIGRAVITY_CLI_PATH", minimum=(1, 1, 11), version_timeout=10)
CLAUDE = Cli("claude", "Claude Code", minimum=(2, 0, 0), version_timeout=15)
CODEX = Cli("codex", "Codex CLI")

CLAUDE_PROBE_DIRECTORY = "ClaudeProbe"
_CLAUDE_PROBE_SETTINGS = '{"remoteControlAtStartup":false,"disableAllHooks":true}'


def data_directory() -> Path:
    """Headroom's data directory, shared with the macOS app."""
    if sys.platform == "darwin":
        return Path.home() / "Library" / "Application Support" / "Headroom"
    base = os.environ.get("XDG_DATA_HOME", "").strip()
    return (Path(base) if base.startswith("/") else Path.home() / ".local" / "share") / "Headroom"


def search_directories() -> List[str]:
    """The inherited PATH followed by common install directories; only absolute entries, without repeats."""
    home = str(Path.home())
    common = [
        f"{home}/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", f"{home}/.npm-global/bin",
        f"{home}/.bun/bin", f"{home}/.volta/bin", f"{home}/Library/pnpm", "/usr/bin", "/bin",
    ]  # fmt: skip
    directories: List[str] = []
    for raw in os.environ.get("PATH", "").split(":") + common:
        directory = os.path.expanduser(raw.strip())
        # Relative PATH entries would resolve against the working directory; ignore them.
        if directory.startswith("/") and directory not in directories:
            directories.append(directory)
    return directories


def search_path() -> str:
    return ":".join(search_directories())


def _is_executable(path: str) -> bool:
    return os.path.isfile(path) and os.access(path, os.X_OK)


def locate(binary: str, override_variable: Optional[str] = None) -> Optional[str]:
    if override_variable:
        explicit = os.environ.get(override_variable, "").strip()
        if explicit:
            # An explicit override is authoritative; never fall back to discovery.
            return explicit if _is_executable(explicit) else None
    for directory in search_directories():
        candidate = os.path.join(directory, binary)
        if _is_executable(candidate):
            return candidate
    return None


def claude_project_name(directory: str) -> str:
    """Claude Code names a project folder after its path with every non-alphanumeric character replaced by "-"."""
    return "".join(char if char.isascii() and char.isalnum() else "-" for char in os.path.abspath(directory))


def cleanup_claude_transcripts(directory: str) -> None:
    config = os.environ.get("CLAUDE_CONFIG_DIR", "").strip() or str(Path.home() / ".claude")
    name = claude_project_name(directory)
    # Only ever delete the folder that belongs to our own probe directory.
    if not name.endswith("-Headroom-" + CLAUDE_PROBE_DIRECTORY):
        return
    shutil.rmtree(os.path.join(config, "projects", name), ignore_errors=True)


@dataclass
class _Context:
    cwd: Optional[str] = None
    environment: Dict[str, Optional[str]] = field(default_factory=dict)


class ProbeSession:
    def __init__(self, context: Context) -> None:
        self.context = context
        self._located: Dict[str, str] = {}
        self._versions: Dict[str, Optional[str]] = {}
        self._agy_directory: Optional[str] = None
        self._claude_ran = False
        self._search_path = search_path()

    def functions(self) -> Dict[str, Implementation]:
        """The probes, as implementations of the profile's effectful host functions."""
        probes: Dict[str, Callable[[], Value]] = {
            "grok-version": lambda: self._version(GROK),
            "grok-usage": self._grok_usage,
            "agy-version": lambda: self._version(AGY),
            "agy-usage": self._agy_usage,
            "claude-version": lambda: self._version(CLAUDE),
            "claude-auth-status": self._claude_auth_status,
            "claude-usage": self._claude_usage,
            "codex-usage": self._codex_usage,
        }
        return {name: _ignoring_arguments(probe) for name, probe in probes.items()}

    def close(self) -> None:
        """Removes what the fetch left behind: the agy temp directory and Claude's probe transcripts."""
        if self._agy_directory is not None:
            shutil.rmtree(self._agy_directory, ignore_errors=True)
        if self._claude_ran:
            cleanup_claude_transcripts(self._claude_directory())

    # MARK: - Common

    def _locate(self, cli: Cli) -> str:
        if cli.binary not in self._located:
            path = locate(cli.binary, cli.override_variable)
            if path is None:
                raise ScriptError("not-found", f"{cli.name} not found.")
            self._located[cli.binary] = path
        return self._located[cli.binary]

    def _context(self, cli: Cli) -> _Context:
        if cli is AGY:
            directory = self._agy_probe_directory()
            return _Context(directory, self._agy_environment(directory))
        if cli is CLAUDE:
            self._claude_ran = True
            return _Context(self._claude_directory())
        # Like the app, which runs with "/" as its working directory.
        return _Context("/")

    def _run(self, cli: Cli, arguments: List[str], context: _Context, timeout: float) -> Value:
        executable = self._locate(cli)
        environment = process.child_environment(context.environment, self._search_path)
        return process.run(executable, arguments, self.context, cwd=context.cwd, environment=environment, timeout=timeout)

    def _version(self, cli: Cli) -> Value:
        if cli.binary not in self._versions:
            result = self._run(cli, ["--version"], self._context(cli), cli.version_timeout)
            stdout = result.get("stdout") if isinstance(result, dict) else None
            found = parse_version(stdout if isinstance(stdout, str) else None)
            self._versions[cli.binary] = version_text(found) if found is not None else None
        return self._versions[cli.binary]

    def _require_version(self, cli: Cli, probe: str) -> None:
        """The host-side version gate: never run a main command on an unknown or old CLI."""
        if cli.minimum is None:
            return
        text = self._version(cli)
        found = parse_version(text if isinstance(text, str) else None)
        if found is None or found < cli.minimum:
            shown = version_text(found) if found is not None else "an unknown version"
            raise ScriptError.script(
                f"{probe} needs {cli.name} {version_text(cli.minimum)} or later (found {shown}); "
                "check the version first"
            )

    # MARK: - Grok

    def _grok_usage(self) -> Value:
        self._require_version(GROK, "grok-usage")
        return self._run(GROK, ["usage", "--json"], self._context(GROK), 30)

    # MARK: - Antigravity

    def _agy_probe_directory(self) -> str:
        if self._agy_directory is None:
            self._agy_directory = tempfile.mkdtemp(prefix="headroom-agy-")
        return self._agy_directory

    def _agy_environment(self, directory: str) -> Dict[str, Optional[str]]:
        # A launcher that always fails keeps a background probe from opening browser sign-in tabs.
        # Besides $BROWSER, tools usually run `open` or `xdg-open` from PATH, so shadow those as well.
        launchers = os.path.join(directory, "bin")
        os.makedirs(launchers, exist_ok=True)
        for name in ("no-browser", "open", "xdg-open"):
            path = os.path.join(launchers, name)
            if not os.path.exists(path):
                with open(path, "w", encoding="utf-8") as file:
                    file.write("#!/bin/sh\nexit 1\n")
                os.chmod(path, 0o755)
        return {
            # Passive probes must never trigger a CLI self-update. agy only accepts the literal "true".
            "AGY_CLI_DISABLE_AUTO_UPDATE": "true",
            "BROWSER": os.path.join(launchers, "no-browser"),
            "NO_COLOR": "1",
            "PATH": launchers + ":" + self._search_path,
        }

    def _agy_usage(self) -> Value:
        self._require_version(AGY, "agy-usage")
        return self._run(AGY, ["-p", "/usage", "--output-format", "json"], self._context(AGY), 90)

    # MARK: - Claude Code

    def _claude_directory(self) -> str:
        directory = data_directory() / CLAUDE_PROBE_DIRECTORY
        directory.mkdir(parents=True, exist_ok=True)
        return str(directory)

    def _claude_auth_status(self) -> Value:
        self._require_version(CLAUDE, "claude-auth-status")
        return self._run(CLAUDE, ["auth", "status", "--json"], self._context(CLAUDE), 15)

    def _claude_usage(self) -> Value:
        self._require_version(CLAUDE, "claude-usage")
        context = self._context(CLAUDE)
        settings = os.path.join(self._claude_directory(), "probe-settings.json")
        try:
            with open(settings, "w", encoding="utf-8") as file:
                file.write(_CLAUDE_PROBE_SETTINGS)
        except OSError:
            pass
        context.environment["NO_COLOR"] = "1"
        # --strict-mcp-config skips the user's MCP servers; the settings disable hooks and remote control
        # for this process only, leaving saved settings untouched.
        return self._run(CLAUDE, ["--strict-mcp-config", "--settings", settings, "/usage"], context, 60)

    # MARK: - Codex

    def _codex_usage(self) -> Value:
        executable = self._locate(CODEX)
        environment = process.child_environment({}, self._search_path)
        # Read-only sandbox and no approvals: the server is only used for account queries.
        rpc = process.RpcClient(
            executable, ["-s", "read-only", "-a", "never", "app-server"], "codex app-server", self.context, environment
        )
        try:
            rpc.request("initialize", {"clientInfo": {"name": "headroom", "version": "0.1.0"}}, 30)
            rpc.notify("initialized")
            account, account_error = _capture(lambda: rpc.request("account/read", {}, 20))
            limits, limits_error = _capture(lambda: rpc.request("account/rateLimits/read", None, 20))
        finally:
            rpc.close()
        result: ScriptMap = {
            "account": account,
            "account-error": account_error,
            "rate-limits": limits,
            "rate-limits-error": limits_error,
        }
        return result


def _ignoring_arguments(probe: Callable[[], Value]) -> Implementation:
    def run(call: Call) -> Value:
        return probe()

    return run


def _capture(body: Callable[[], Value]) -> Tuple[Value, Value]:
    """Runs a request and returns its result or its failure as `{kind, message}`."""
    try:
        return body(), None
    except ScriptError as error:
        if error.kind == "script":
            raise
        return None, error.as_value()
