"""The Headroom profile `headroom/1` (core/PROFILE.md): host functions, provider modules and results."""

from __future__ import annotations

import re
import time
from dataclasses import dataclass, field
from typing import AbstractSet, Callable, List, Optional

from . import resets
from .script import Call, Cancelled, Context, Engine, Module, ScriptError, ScriptFunction, ScriptMap, timefmt, type_name, Value

PROFILE = "headroom/1"
FETCH_DEADLINE = 180.0

PROBE_NAMES = (
    "grok-version", "grok-usage", "agy-version", "agy-usage",
    "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
)  # fmt: skip


def _parse_reset(call: Call) -> Value:
    context = call.interpreter.context
    now = context.now() if context is not None else time.time()
    zone = context.zone if context is not None else timefmt.local_zone()
    seconds = resets.parse_reset(call.string(0), now, zone)
    return None if seconds is None else timefmt.format_time(seconds)


def create_engine(read: Callable[[str], bytes]) -> Engine:
    """An engine with the profile's host functions and prelude; `read` gives a file of core."""
    engine = Engine(PROFILE)
    engine.register("parse-reset", 1, 1, _parse_reset)
    for name in PROBE_NAMES:
        # Each fetch supplies the probes through its context.
        engine.register(name, 0, 0, effectful=True)
    engine.load_prelude(read("prelude.xml"), "prelude.xml")
    return engine


# MARK: - Provider modules (PROFILE.md §2)


@dataclass
class Provider:
    id: str
    name: str
    binary: str
    override_env: Optional[str]
    pause_when_signed_out: bool
    module: Module


def load_provider(engine: Engine, data: bytes, file: str) -> Provider:
    module = engine.load(data, file)

    def fail(message: str) -> ScriptError:
        return ScriptError.script(f"{file}: {message}")

    if not module.has("provider") or not module.has("fetch"):
        raise fail("a provider module binds provider and fetch")
    metadata = module.get("provider")
    if not isinstance(metadata, dict):
        raise fail("provider must be a map")
    unknown = [key for key in metadata if key not in ("id", "name", "binary", "override-env", "pause-when-signed-out")]
    if unknown:
        raise fail(f"unknown provider key {unknown[0]}")
    for key in ("id", "name", "binary"):
        if not isinstance(metadata.get(key), str):
            raise fail(f"provider needs a string {key}")
    override_env = metadata.get("override-env")
    if override_env is not None and not isinstance(override_env, str):
        raise fail("override-env must be a string")
    pause = metadata.get("pause-when-signed-out")
    if pause is not None and not isinstance(pause, bool):
        raise fail("pause-when-signed-out must be a bool")
    fetch = module.get("fetch")
    if not isinstance(fetch, ScriptFunction) or fetch.builtin is not None or fetch.params:
        raise fail("fetch must be a function without parameters")
    return Provider(
        id=str(metadata["id"]),
        name=str(metadata["name"]),
        binary=str(metadata["binary"]),
        override_env=override_env,
        pause_when_signed_out=pause is True,
        module=module,
    )


# MARK: - Results (PROFILE.md §3)


MAX_TEXT = 500
_SPACING = re.compile("[\t\n\r]")
# Other control characters (C0, DEL, C1) and bidirectional overrides could drive a terminal or reorder text.
_UNSAFE = re.compile("[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]")


def display_text(text: str) -> str:
    """Text from a CLI made safe to show: tabs and line breaks become spaces, other control characters
    become `?`, and it is cut to MAX_TEXT characters (PROFILE.md §3)."""
    text = _UNSAFE.sub("?", _SPACING.sub(" ", text))
    return text if len(text) <= MAX_TEXT else text[: MAX_TEXT - 1] + "…"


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
        message = display_text(message)
        super().__init__(message)
        self.message = message
        self.sign_in = sign_in


def _check_keys(entries: ScriptMap, allowed: AbstractSet[str], what: str) -> None:
    for key in entries:
        if key not in allowed:
            raise ScriptError.script(f"unknown {what} key {key}")


def _optional_string(entries: ScriptMap, key: str) -> Optional[str]:
    value = entries.get(key)
    if value is None:
        return None
    if isinstance(value, str):
        return display_text(value)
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
        label=display_text(label),
        used=min(max(used, 0.0), 100.0),
        group=_optional_string(entries, "group"),
        resets_at=resets_at,
        reset_text=_optional_string(entries, "reset-text"),
    )


def snapshot(value: Value, fetched_at: float) -> Snapshot:
    """Checks and converts the value `fetch` returned."""
    if not isinstance(value, dict):
        raise ScriptError.script(f"fetch must return a map, not {type_name(value)}")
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


def deadline_message(name: str) -> str:
    """The failure of a provider whose fetch outlived the deadline (PROFILE.md §8)."""
    return f"{name} did not finish its usage check within {int(FETCH_DEADLINE)}s."


def fetch_snapshot(provider: Provider, context: Context) -> Snapshot:
    """Calls the provider's fetch with the fetch deadline and converts the result."""
    if context.deadline is None:
        context.deadline = time.monotonic() + FETCH_DEADLINE
    try:
        value = provider.module.call("fetch", [], context)
        return snapshot(value, context.now())
    except ScriptError as error:
        if error.kind == "script" and context.log is not None:
            context.log(error.message)
        raise UsageError(error.message, sign_in=error.kind == "sign-in") from None
    except Cancelled:
        raise UsageError(deadline_message(provider.name)) from None
