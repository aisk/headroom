"""Loading the prelude and provider scripts, running `<fetch>` and reading its result (SPEC §1, §7, §9)."""

from __future__ import annotations

import sys
import threading
import time
from dataclasses import dataclass, field
from typing import AbstractSet, Callable, Dict, List, Optional, TypeVar

from . import timefmt
from .builtins import all_builtins
from .document import SPECIAL_FORMS, Element, parse_document, validate_block
from .host import Host
from .interpreter import Builtin, Env, Interpreter
from .values import Cancelled, ScriptError, ScriptFunction, ScriptMap, Value, type_name

FETCH_DEADLINE = 180.0

# Calls nest 256 deep and each one is several Python frames, so scripts run on a thread with a big stack.
_STACK_SIZE = 256 * 1024 * 1024
_RECURSION_LIMIT = 30_000

T = TypeVar("T")


def run_deep(body: Callable[[], T]) -> T:
    """Runs `body` on a thread whose stack fits the deepest script, and returns its result or raises its error."""
    if sys.getrecursionlimit() < _RECURSION_LIMIT:
        sys.setrecursionlimit(_RECURSION_LIMIT)
    outcome: Dict[str, object] = {}

    def target() -> None:
        try:
            outcome["value"] = body()
        except BaseException as error:  # noqa: B036 - handed to the calling thread
            outcome["error"] = error

    previous = threading.stack_size()
    threading.stack_size(_STACK_SIZE)
    try:
        thread = threading.Thread(target=target, name="headroom-script", daemon=True)
        thread.start()
    finally:
        threading.stack_size(previous)
    thread.join()
    if "error" in outcome:
        raise outcome["error"]  # type: ignore[misc]
    return outcome["value"]  # type: ignore[return-value]


def _let_children(root: Element) -> List[Element]:
    lets: List[Element] = []
    for node in root.children:
        if not isinstance(node, Element) or node.name != "let":
            raise root.error(f"<{root.name}> may only contain <let> elements here")
        if "name" not in node.attributes:
            raise node.error("<let> needs a name")
        lets.append(node)
    return lets


class Library:
    """The built-ins and the prelude, shared by every provider script."""

    def __init__(self, builtins: Dict[str, Builtin], global_env: Env, reserved: AbstractSet[str]) -> None:
        self.builtins = builtins
        self.global_env = global_env
        self.reserved = reserved

    @staticmethod
    def load(prelude: bytes, file: str = "prelude.xml") -> Library:
        builtins = all_builtins()
        builtin_env = Env(None, {name: ScriptFunction(name, builtin=b) for name, b in builtins.items()})
        base_reserved = set(SPECIAL_FORMS) | set(builtins)

        root = parse_document(prelude, file)
        if root.name != "module":
            raise root.error("the prelude's root must be <module>")
        lets = _let_children(root)
        validate_block(root.children, base_reserved, builtins)

        prelude_env = run_deep(lambda: Interpreter(None).eval_bindings(lets, Env(builtin_env)))
        # Flatten the prelude's bindings into one table: the global scope.
        table: Dict[str, Value] = {}
        for element in lets:
            name = element.attributes["name"]
            table[name] = prelude_env.lookup(name)[1]
        return Library(builtins, Env(builtin_env, table), frozenset(base_reserved | set(table)))

    def load_provider(self, data: bytes, file: str) -> ProviderDocument:
        root = parse_document(data, file)
        if root.name != "provider":
            raise root.error("the root must be <provider>")
        allowed = {"id", "name", "binary", "override-env", "pause-when-signed-out"}
        unknown = sorted(name for name in root.attributes if name not in allowed)
        if unknown:
            raise root.error(f"unknown attribute {unknown[0]} on <provider>")
        attributes = root.attributes
        if "id" not in attributes or "name" not in attributes or "binary" not in attributes:
            raise root.error("<provider> needs id, name and binary")
        pause_text = attributes.get("pause-when-signed-out", "false")
        if pause_text not in ("true", "false"):
            raise root.error(f"pause-when-signed-out must be true or false, not {pause_text}")

        fetch = root.children[-1] if root.children else None
        if not isinstance(fetch, Element) or fetch.name != "fetch":
            raise root.error("<provider> must end with <fetch>")
        if fetch.attributes:
            raise fetch.error("<fetch> takes no attributes")
        lets: List[Element] = []
        for node in root.children[:-1]:
            if not isinstance(node, Element) or node.name != "let" or "name" not in node.attributes:
                raise root.error("<provider> may only contain <let> elements before <fetch>")
            lets.append(node)
        validate_block(root.children[:-1], self.reserved, self.builtins)
        validate_block(fetch.children, self.reserved, self.builtins)

        module_env = run_deep(lambda: Interpreter(None).eval_bindings(lets, Env(self.global_env)))
        return ProviderDocument(
            id=attributes["id"],
            name=attributes["name"],
            binary=attributes["binary"],
            override_env=attributes.get("override-env"),
            pause_when_signed_out=pause_text == "true",
            fetch=fetch,
            module_env=module_env,
        )


@dataclass
class Window:
    label: str
    used: float
    group: Optional[str] = None
    resets_at: Optional[float] = None
    reset_text: Optional[str] = None


@dataclass
class Snapshot:
    fetched_at: float
    windows: List[Window] = field(default_factory=list)
    account: Optional[str] = None
    plan: Optional[str] = None
    note: Optional[str] = None


class UsageError(Exception):
    """A provider's failure as the frontend shows it."""

    def __init__(self, message: str, sign_in: bool = False) -> None:
        super().__init__(message)
        self.message = message
        self.sign_in = sign_in


@dataclass
class ProviderDocument:
    id: str
    name: str
    binary: str
    override_env: Optional[str]
    pause_when_signed_out: bool
    fetch: Element
    module_env: Env

    def evaluate(self, host: Host) -> Value:
        """Evaluates `<fetch>` and returns its raw value."""
        return run_deep(lambda: Interpreter(host).eval_block(self.fetch.children, Env(self.module_env)))

    def fetch_snapshot(self, host: Host) -> Snapshot:
        """Runs `<fetch>` with the fetch deadline and converts the result."""
        if host.deadline is None:
            host.deadline = time.monotonic() + FETCH_DEADLINE
        try:
            value = self.evaluate(host)
        except ScriptError as error:
            if error.kind == "script" and host.log is not None:
                host.log(error.message)
            raise UsageError(error.message, sign_in=error.kind == "sign-in") from None
        except Cancelled:
            raise UsageError(f"{self.name} did not finish its usage check within {int(FETCH_DEADLINE)}s.") from None
        try:
            return snapshot(value, host.now())
        except ScriptError as error:
            if host.log is not None:
                host.log(f"{self.fetch.file}: {error.message}")
            raise UsageError(error.message) from None


# MARK: - Results (SPEC §7)


def _check_keys(entries: ScriptMap, allowed: AbstractSet[str], what: str) -> None:
    for key in entries:
        if key not in allowed:
            raise ScriptError.script(f"unknown {what} key {key}")


def _optional_string(entries: ScriptMap, key: str) -> Optional[str]:
    value = entries.get(key)
    if value is None or isinstance(value, str):
        return value
    raise ScriptError.script(f"{key} must be a string or null, not {type_name(value)}")


def _window(entries: ScriptMap) -> Window:
    _check_keys(entries, {"label", "used", "group", "resets-at", "reset-text"}, "window")
    label, used = entries.get("label"), entries.get("used")
    if not isinstance(label, str):
        raise ScriptError.script("a window needs a string label")
    if not isinstance(used, float) or isinstance(used, bool):
        raise ScriptError.script("a window needs a number used")
    resets_at: Optional[float] = None
    text = _optional_string(entries, "resets-at")
    if text is not None:
        resets_at = timefmt.parse_formatted(text)
        if resets_at is None:
            raise ScriptError.script(f"resets-at must be YYYY-MM-DDTHH:MM:SSZ, not {text}")
    return Window(
        label=label,
        used=min(max(used, 0.0), 100.0),
        group=_optional_string(entries, "group"),
        resets_at=resets_at,
        reset_text=_optional_string(entries, "reset-text"),
    )


def snapshot(value: Value, fetched_at: float) -> Snapshot:
    if not isinstance(value, dict):
        raise ScriptError.script(f"<fetch> must return a map, not {type_name(value)}")
    _check_keys(value, {"windows", "account", "plan", "note"}, "result")
    windows: List[Window] = []
    items = value.get("windows")
    if isinstance(items, list):
        for item in items:
            if not isinstance(item, dict):
                raise ScriptError.script("a window must be a map")
            windows.append(_window(item))
    elif items is not None:
        raise ScriptError.script("windows must be a list")
    return Snapshot(
        fetched_at=fetched_at,
        windows=windows,
        account=_optional_string(value, "account"),
        plan=_optional_string(value, "plan"),
        note=_optional_string(value, "note"),
    )
