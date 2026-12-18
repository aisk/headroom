"""Runs provider scripts end to end against fake CLIs, exercising the probes."""

from __future__ import annotations

import os
import shutil
import tempfile
import time
import unittest
from pathlib import Path

from headroom.probes import process
from headroom.probes.session import ProbeSession, claude_project_name
from headroom.providers import fetch, load_providers
from headroom.profile import Snapshot, UsageError
from headroom.script.context import Context
from headroom.script.values import ScriptError

FAKE_RPC_SERVER = r"""
while IFS= read -r line; do
  id=$(printf '%s' "$line" | sed -nE 's/.*"id":([0-9]+).*/\1/p')
  [ -z "$id" ] && continue
  case "$line" in
    *'"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{}}\n' "$id" ;;
    *'"account/read"'*) ACCOUNT ;;
    *'"account/rateLimits/read"'*) LIMITS ;;
  esac
done
"""


class ProbeTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = Path(tempfile.mkdtemp(prefix="headroom-probe-test-"))
        self.saved_path = os.environ.get("PATH")
        os.environ["PATH"] = f"{self.directory}:{self.saved_path or '/usr/bin:/bin'}"

    def tearDown(self) -> None:
        if self.saved_path is not None:
            os.environ["PATH"] = self.saved_path
        shutil.rmtree(self.directory, ignore_errors=True)

    def install(self, name: str, script: str) -> None:
        path = self.directory / name
        path.write_text("#!/bin/sh\n" + script, encoding="utf-8")
        path.chmod(0o755)

    def fetch(self, provider: str) -> Snapshot:
        return fetch(load_providers([provider])[0], Context())

    def codex_server(self, account: str, limits: str) -> None:
        self.install(
            "codex",
            'echo "$@" > "$0.args"\n' + FAKE_RPC_SERVER.replace("ACCOUNT", account).replace("LIMITS", limits),
        )

    def test_detached_helper_does_not_hold_the_output(self) -> None:
        script = self.directory / "cli"
        script.write_text("#!/bin/sh\nperl -MPOSIX -e 'setsid(); sleep 15' &\nsleep 1\necho hello\n")
        script.chmod(0o755)
        started = time.monotonic()
        result = process.run(str(script), [], Context(), cwd=None, environment=dict(os.environ), timeout=20)
        self.assertEqual(result, {"code": 0.0, "stdout": "hello\n", "stderr": ""})
        self.assertLess(time.monotonic() - started, 8)

    def test_codex_probe_speaks_json_rpc(self) -> None:
        self.codex_server(
            account="printf 'not json\\n{\"jsonrpc\":\"2.0\",\"method\":\"noise\"}\\n'; "
            "printf '{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":{\"account\":{\"type\":\"chatgpt\",\"email\":\"a@b.c\","
            "\"planType\":\"plus\"}}}\\n' \"$id\"",
            limits="printf '{\"jsonrpc\":\"2.0\",\"id\":%s,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":12,"
            "\"windowDurationMins\":300},\"secondary\":{\"usedPercent\":30,\"windowDurationMins\":10080}}}}\\n' \"$id\"",
        )

        snapshot = self.fetch("codex")

        self.assertEqual([w.label for w in snapshot.windows], ["5-hour", "Weekly"])
        self.assertEqual([w.used for w in snapshot.windows], [12, 30])
        self.assertEqual(snapshot.account, "a@b.c")
        self.assertEqual(snapshot.plan, "Plus")
        self.assertEqual((self.directory / "codex.args").read_text(), "-s read-only -a never app-server\n")

    def test_codex_rpc_errors_reach_the_script(self) -> None:
        self.codex_server(
            account="printf '{\"jsonrpc\":\"2.0\",\"id\":%s,\"error\":{\"code\":-32601,\"message\":\"nope\"}}\\n' \"$id\"",
            limits="printf '{\"jsonrpc\":\"2.0\",\"id\":%s,\"error\":{\"code\":1,"
            "\"message\":\"unexpected status 401 Unauthorized\"}}\\n' \"$id\"",
        )

        with self.assertRaises(UsageError) as context:
            self.fetch("codex")
        self.assertTrue(context.exception.sign_in)
        self.assertEqual(context.exception.message, "Codex login expired or is invalid. Run `codex login`.")

    def test_codex_server_exit_is_reported(self) -> None:
        self.install("codex", "echo 'ERROR bad config' >&2; exit 1\n")

        with self.assertRaises(UsageError) as context:
            self.fetch("codex")
        self.assertEqual(context.exception.message, "codex app-server exited: ERROR bad config")

    def test_version_gate_refuses_old_cli_even_if_the_script_skips_the_check(self) -> None:
        self.install("grok", 'echo "$@" >> "$0.calls"\necho "grok 1.0.0"\n')
        session = ProbeSession(Context())
        try:
            with self.assertRaises(ScriptError) as context:
                session.functions()["grok-usage"](None)  # type: ignore[arg-type]
            self.assertEqual(context.exception.kind, "script")
        finally:
            session.close()
        # Only the version was asked; `grok usage` never ran.
        self.assertEqual((self.directory / "grok.calls").read_text(), "--version\n")

    def test_grok_runs_end_to_end(self) -> None:
        self.install(
            "grok",
            'if [ "$1" = "--version" ]; then echo "grok 2.3.1"; exit 0; fi\n'
            "echo '{\"status\":\"ok\",\"period\":\"weekly\",\"usedPercent\":42,\"plan\":\"SuperGrok\"}'\n",
        )

        snapshot = self.fetch("grok")

        self.assertEqual(snapshot.windows[0].label, "Weekly")
        self.assertEqual(snapshot.windows[0].used, 42)
        self.assertEqual(snapshot.plan, "SuperGrok")

    def test_agy_runs_in_a_temporary_directory_without_a_browser(self) -> None:
        report = self.directory / "agy.env"
        self.install(
            "agy",
            'if [ "$1" = "--version" ]; then echo "agy 1.2.0"; exit 0; fi\n'
            f'{{ pwd; echo "$BROWSER"; echo "$AGY_CLI_DISABLE_AUTO_UPDATE"; command -v open; }} > "{report}"\n'
            "open https://example.com && echo opened\n"
            "echo '{\"status\":\"ok\",\"buckets\":[]}'\n",
        )

        with self.assertRaises(UsageError):
            self.fetch("antigravity")  # no buckets: the script reports that, which is fine here

        cwd, browser, no_update, open_path = report.read_text().splitlines()
        self.assertIn("headroom-agy-", cwd)
        # pwd shows the resolved path (/private/var/… on macOS).
        self.assertEqual(os.path.realpath(browser), os.path.join(cwd, "bin", "no-browser"))
        self.assertEqual(no_update, "true")
        self.assertEqual(os.path.realpath(open_path), os.path.join(cwd, "bin", "open"))
        self.assertFalse(os.path.exists(cwd), "the temporary directory is removed after the fetch")

    def test_process_timeout_kills_the_process_tree(self) -> None:
        self.install("slow", "sleep 30 & sleep 30\n")
        start = time.monotonic()
        with self.assertRaises(ScriptError) as context:
            process.run(str(self.directory / "slow"), [], Context(), cwd=None, environment=dict(os.environ), timeout=1)
        self.assertEqual((context.exception.kind, context.exception.message), ("timeout", "slow timed out after 1s."))
        self.assertLess(time.monotonic() - start, 10)

    def test_process_output(self) -> None:
        self.install("both", "echo out; echo err >&2; exit 3\n")
        result = process.run(str(self.directory / "both"), [], Context(), cwd=None, environment=dict(os.environ), timeout=10)
        self.assertEqual(result, {"code": 3.0, "stdout": "out\n", "stderr": "err\n"})

    def test_claude_project_name(self) -> None:
        self.assertEqual(
            claude_project_name("/Users/me/Library/Application Support/Headroom/ClaudeProbe"),
            "-Users-me-Library-Application-Support-Headroom-ClaudeProbe",
        )

    def test_missing_cli(self) -> None:
        os.environ["PATH"] = str(self.directory)
        session = ProbeSession(Context())
        session._search_path = str(self.directory)
        from headroom.probes import session as module

        saved = module.search_directories
        module.search_directories = lambda: [str(self.directory)]
        try:
            with self.assertRaises(ScriptError) as context:
                session.functions()["codex-usage"](None)  # type: ignore[arg-type]
        finally:
            module.search_directories = saved
        self.assertEqual((context.exception.kind, context.exception.message), ("not-found", "Codex CLI not found."))


if __name__ == "__main__":
    unittest.main()
