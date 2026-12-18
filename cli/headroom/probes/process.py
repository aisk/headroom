"""Running CLI processes for probes (SPEC §8.1), on macOS and Linux."""

from __future__ import annotations

import os
import queue
import signal
import subprocess
import threading
import time
from typing import IO, Dict, List, Mapping, Optional

from ..script.context import Context
from ..script import jsonvalue
from ..script.values import Cancelled, ScriptError, ScriptMap, Value, first_line

MAX_OUTPUT = 1024 * 1024
_POLL = 0.1


def child_environment(overrides: Mapping[str, Optional[str]], search_path: str) -> Dict[str, str]:
    """The inherited environment with `overrides` applied (None removes a variable) and the CLI search PATH."""
    environment = dict(os.environ)
    if "PATH" not in overrides:
        environment["PATH"] = search_path
    for name, value in overrides.items():
        if value is None:
            environment.pop(name, None)
        else:
            environment[name] = value
    return environment


def kill_tree(process: "subprocess.Popen[bytes]") -> None:
    """Kills the process group the child leads, which holds the processes it started."""
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def _drain(stream: IO[bytes], keep: List[bytes]) -> None:
    """Reads a pipe to its end, keeping the first MAX_OUTPUT bytes."""
    size = 0
    try:
        while True:
            chunk = stream.read1(65536) if hasattr(stream, "read1") else stream.read(65536)
            if not chunk:
                break
            if size < MAX_OUTPUT:
                keep.append(chunk[: MAX_OUTPUT - size])
                size += len(chunk)
    except (OSError, ValueError):
        pass


def _start(executable: str, arguments: List[str], **options: object) -> "subprocess.Popen[bytes]":
    try:
        return subprocess.Popen([executable, *arguments], start_new_session=True, **options)  # type: ignore[call-overload,no-any-return]
    except OSError as error:
        raise ScriptError("general", f"Failed to start {os.path.basename(executable)}: {error.strerror or error}") from None


def run(
    executable: str,
    arguments: List[str],
    context: Context,
    *,
    cwd: Optional[str],
    environment: Dict[str, str],
    timeout: float,
) -> Value:
    """Runs a command with stdin closed and returns `{code, stdout, stderr}`. A non-zero exit is not an error."""
    process = _start(
        executable, arguments, cwd=cwd, env=environment,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )  # fmt: skip
    assert process.stdout is not None and process.stderr is not None
    out: List[bytes] = []
    err: List[bytes] = []
    readers = [
        threading.Thread(target=_drain, args=(process.stdout, out), daemon=True),
        threading.Thread(target=_drain, args=(process.stderr, err), daemon=True),
    ]
    for reader in readers:
        reader.start()

    try:
        deadline = time.monotonic() + timeout
        while process.poll() is None:
            if context.is_cancelled():
                raise Cancelled()
            if time.monotonic() >= deadline:
                name = os.path.splitext(os.path.basename(executable))[0]
                raise ScriptError("timeout", f"{name} timed out after {int(timeout)}s.")
            try:
                process.wait(_POLL)
            except subprocess.TimeoutExpired:
                pass
    finally:
        # Helpers left behind by the CLI may keep the pipes open; they are not needed any more.
        kill_tree(process)
        process.wait()
        for reader in readers:
            reader.join(2)
        process.stdout.close()
        process.stderr.close()

    result: ScriptMap = {
        "code": float(process.returncode),
        "stdout": b"".join(out).decode("utf-8", "replace"),
        "stderr": b"".join(err).decode("utf-8", "replace"),
    }
    return result


class RpcClient:
    """A newline-delimited JSON-RPC 2.0 client whose results keep JSON object order (SPEC §8.5)."""

    def __init__(
        self, executable: str, arguments: List[str], label: str, context: Context, environment: Dict[str, str]
    ) -> None:
        self.label = label
        self.context = context
        self.next_id = 0
        self.lines: "queue.Queue[Optional[str]]" = queue.Queue()
        self.stderr: List[str] = []
        self.stderr_size = 0
        self.process = _start(
            executable, arguments, cwd="/", env=environment,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )  # fmt: skip
        self.readers = [
            threading.Thread(target=self._read_stdout, daemon=True),
            threading.Thread(target=self._read_stderr, daemon=True),
        ]
        for reader in self.readers:
            reader.start()

    def _read_stdout(self) -> None:
        assert self.process.stdout is not None
        try:
            for raw in self.process.stdout:
                self.lines.put(raw.decode("utf-8", "replace").rstrip("\r\n"))
        except (OSError, ValueError):
            pass
        self.lines.put(None)

    def _read_stderr(self) -> None:
        assert self.process.stderr is not None
        try:
            for raw in self.process.stderr:
                if self.stderr_size < 16 * 1024:
                    line = raw.decode("utf-8", "replace").rstrip("\r\n")
                    self.stderr.append(line)
                    self.stderr_size += len(raw)
        except (OSError, ValueError):
            pass

    def _write(self, message: ScriptMap) -> None:
        assert self.process.stdin is not None
        try:
            self.process.stdin.write((jsonvalue.encode(message) + "\n").encode("utf-8"))
            self.process.stdin.flush()
        except (OSError, ValueError) as error:
            raise ScriptError("general", f"{self.label} connection failed: {error}") from None

    def notify(self, method: str) -> None:
        self._write({"jsonrpc": "2.0", "method": method})

    def request(self, method: str, params: Optional[Value], timeout: float) -> Value:
        self.next_id += 1
        request_id = float(self.next_id)
        message: ScriptMap = {"jsonrpc": "2.0", "id": request_id, "method": method}
        if params is not None:
            message["params"] = params
        self._write(message)

        deadline = time.monotonic() + timeout
        while True:
            if self.context.is_cancelled():
                raise Cancelled()
            left = deadline - time.monotonic()
            if left <= 0:
                raise ScriptError("timeout", f"{self.label} did not answer {method} within {int(timeout)}s.")
            try:
                line = self.lines.get(timeout=min(left, _POLL * 2))
            except queue.Empty:
                continue
            if line is None:
                self.lines.put(None)  # later requests see the end too
                self._wait_for_stderr()
                detail = first_line(self._last_stderr_line())
                raise ScriptError(
                    "general", f"{self.label} exited: {detail}" if detail else f"{self.label} exited unexpectedly."
                )
            # Skip non-JSON output, notifications, server-initiated requests and responses to other requests.
            try:
                response = jsonvalue.parse(line)
            except ScriptError:
                continue
            if not isinstance(response, dict) or "method" in response:
                continue
            if not isinstance(response.get("id"), float) or response["id"] != request_id:
                continue
            error = response.get("error")
            if isinstance(error, dict):
                reason = error.get("message")
                text = reason if isinstance(reason, str) else jsonvalue.encode(error)
                raise ScriptError("rpc", f"{method}: {text}")
            return response.get("result")

    def _wait_for_stderr(self) -> None:
        """Gives the server a moment to exit so its last standard error lines are read."""
        try:
            self.process.wait(1)
        except subprocess.TimeoutExpired:
            pass
        time.sleep(0.05)

    def _last_stderr_line(self) -> str:
        lines = [line.strip() for line in self.stderr if line.strip()]
        # The most recent ERROR line is usually the most useful one.
        return next((line for line in reversed(lines) if "ERROR" in line), lines[-1] if lines else "")

    def close(self) -> None:
        """Closing stdin asks the server to shut down; give it a moment before killing it."""
        try:
            if self.process.stdin is not None:
                self.process.stdin.close()
        except OSError:
            pass
        try:
            self.process.wait(2)
        except subprocess.TimeoutExpired:
            pass
        kill_tree(self.process)
        self.process.wait()
        for reader in self.readers:
            reader.join(2)
        for stream in (self.process.stdout, self.process.stderr):
            if stream is not None:
                stream.close()
