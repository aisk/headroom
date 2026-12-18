"""Running CLI processes for probes (PROFILE.md §5.2), on macOS and Linux."""

from __future__ import annotations

import os
import queue
import select
import signal
import subprocess
import threading
import time
from dataclasses import dataclass
from typing import IO, Callable, Dict, List, Mapping, Optional

from ..script import Cancelled, Context, first_line, jsonvalue, ScriptError, ScriptMap, Value


@dataclass(frozen=True)
class Completed:
    """A finished process: its exit code and its decoded, bounded output."""

    code: int
    stdout: str
    stderr: str

MAX_OUTPUT = 1024 * 1024
MAX_LINE = 16 * 1024 * 1024
_POLL = 0.1
# How long readers keep draining after the process tree is killed.
DRAIN_TIME = 2.0


def child_environment(
    overrides: Mapping[str, Optional[str]], search_path: str, inherited: Mapping[str, str] = os.environ
) -> Dict[str, str]:
    """The inherited environment with `overrides` applied (None removes a variable) and the CLI search PATH."""
    environment = dict(inherited)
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


class _PipeReader:
    """Reads a pipe on a daemon thread until its end, then closes it. Once `stop` is called, it gives up after
    DRAIN_TIME even if a helper that left the process group still holds the pipe open or keeps writing."""

    def __init__(self, stream: IO[bytes], on_chunk: Callable[[bytes], None], on_end: Callable[[], None] = lambda: None):
        self._stream = stream
        self._on_chunk = on_chunk
        self._on_end = on_end
        self._give_up_at: Optional[float] = None
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self) -> "_PipeReader":
        self._thread.start()
        return self

    def should_stop(self) -> bool:
        give_up_at = self._give_up_at
        return give_up_at is not None and time.monotonic() >= give_up_at

    def _run(self) -> None:
        try:
            fd = self._stream.fileno()
            while not self.should_stop():
                ready, _, _ = select.select([fd], [], [], _POLL)
                if not ready:
                    continue
                chunk = os.read(fd, 65536)
                if not chunk:
                    break
                self._on_chunk(chunk)
        except (OSError, ValueError):
            pass
        finally:
            # The reading thread owns the pipe, so it closes it however long it ran.
            self._stream.close()
        self._on_end()

    def join(self, timeout: float) -> None:
        self._thread.join(timeout)

    def stop(self) -> None:
        if self._give_up_at is None:
            self._give_up_at = time.monotonic() + DRAIN_TIME

    def finish(self) -> None:
        """Stops and waits for the thread, which closes the pipe."""
        self.stop()
        self._thread.join(DRAIN_TIME + 1)


def _keeper(keep: List[bytes]) -> Callable[[bytes], None]:
    """Keeps the first MAX_OUTPUT bytes and drops the rest, so the pipe never fills."""
    size = [0]

    def on_chunk(chunk: bytes) -> None:
        if size[0] < MAX_OUTPUT:
            keep.append(chunk[: MAX_OUTPUT - size[0]])
            size[0] += len(chunk)

    return on_chunk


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
) -> Completed:
    """Runs a command with stdin closed. A non-zero exit is not an error."""
    process = _start(
        executable, arguments, cwd=cwd, env=environment,
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
    )  # fmt: skip
    assert process.stdout is not None and process.stderr is not None
    out: List[bytes] = []
    err: List[bytes] = []
    readers = [_PipeReader(process.stdout, _keeper(out)).start(), _PipeReader(process.stderr, _keeper(err)).start()]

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
            reader.stop()
        for reader in readers:
            reader.finish()

    return Completed(
        process.returncode,
        b"".join(out).decode("utf-8", "replace"),
        b"".join(err).decode("utf-8", "replace"),
    )


class RpcClient:
    """A newline-delimited JSON-RPC 2.0 client whose results keep JSON object order (PROFILE.md §5.6)."""

    def __init__(
        self, executable: str, arguments: List[str], label: str, context: Context, environment: Dict[str, str]
    ) -> None:
        self.label = label
        self.context = context
        self.next_id = 0
        # Bounded, so a server that floods its output cannot fill the memory.
        self.lines: "queue.Queue[Optional[str]]" = queue.Queue(maxsize=1000)
        self.stderr: List[str] = []
        self.stderr_size = 0
        self._pending = bytearray()
        self._stderr_pending = bytearray()
        self.process = _start(
            executable, arguments, cwd="/", env=environment,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )  # fmt: skip
        assert self.process.stdout is not None and self.process.stderr is not None
        self.readers = [
            _PipeReader(self.process.stdout, self._read_stdout, self._end_stdout),
            _PipeReader(self.process.stderr, self._read_stderr, self._end_stderr),
        ]
        # Started only now: their callbacks use self.readers.
        for reader in self.readers:
            reader.start()

    def _put(self, line: Optional[str]) -> None:
        while not self.readers[0].should_stop():
            try:
                self.lines.put(line, timeout=_POLL)
                return
            except queue.Full:
                continue

    def _read_stdout(self, chunk: bytes) -> None:
        self._pending += chunk
        while True:
            newline = self._pending.find(b"\n")
            if newline < 0:
                break
            raw = bytes(self._pending[:newline])
            del self._pending[: newline + 1]
            self._put(raw.decode("utf-8", "replace").rstrip("\r"))
        if len(self._pending) > MAX_LINE:
            # A runaway line without a newline is no JSON-RPC message.
            self._pending.clear()

    def _end_stdout(self) -> None:
        if self._pending:
            self._put(self._pending.decode("utf-8", "replace").rstrip("\r"))
            self._pending.clear()
        self._put(None)

    def _read_stderr(self, chunk: bytes) -> None:
        if self.stderr_size >= 16 * 1024:
            return
        self.stderr_size += len(chunk)
        self._stderr_pending += chunk
        *complete, rest = self._stderr_pending.split(b"\n")
        self._stderr_pending = bytearray(rest)
        self.stderr.extend(raw.decode("utf-8", "replace").rstrip("\r") for raw in complete)

    def _end_stderr(self) -> None:
        if self._stderr_pending:
            self.stderr.append(self._stderr_pending.decode("utf-8", "replace").rstrip("\r"))
            self._stderr_pending.clear()

    def _write(self, message: ScriptMap) -> None:
        assert self.process.stdin is not None
        try:
            self.process.stdin.write((jsonvalue.encode(message) + "\n").encode("utf-8"))
            self.process.stdin.flush()
        except (OSError, ValueError) as error:
            # A server that exited before reading says why on standard error; that beats "broken pipe".
            if self._has_exited():
                raise self._exited_error() from None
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
                self._put(None)  # later requests see the end too
                self._has_exited()
                raise self._exited_error()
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

    def _has_exited(self) -> bool:
        """Gives the server a moment to exit, so its last standard error lines are read; whether it did."""
        try:
            self.process.wait(1)
        except subprocess.TimeoutExpired:
            return False
        # Standard error reaches its end soon after the exit.
        self.readers[1].join(1)
        return True

    def _exited_error(self) -> ScriptError:
        detail = first_line(self._last_stderr_line())
        return ScriptError("general", f"{self.label} exited: {detail}" if detail else f"{self.label} exited unexpectedly.")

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
            reader.stop()
        for reader in self.readers:
            reader.finish()
