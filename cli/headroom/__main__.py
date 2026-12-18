"""`headroom`: prints how much of each AI CLI's plan quota is used."""

from __future__ import annotations

import argparse
import json
import os
import sys
import threading
import time
from dataclasses import dataclass
from datetime import datetime
from typing import Callable, Dict, List, Optional, Sequence, Union

from . import __version__
from .profile import FETCH_DEADLINE, Provider, Snapshot, UsageError, Window, deadline_message, display_text
from .providers import CoreFolder, fetch, is_installed, is_packaged, load_providers
from .script import Context, ScriptError, timefmt


@dataclass
class Outcome:
    document: Provider
    result: Union[Snapshot, UsageError]


# MARK: - Text output


class Style:
    def __init__(self, enabled: bool) -> None:
        self.enabled = enabled

    def _wrap(self, code: str, text: str) -> str:
        return f"\x1b[{code}m{text}\x1b[0m" if self.enabled else text

    def bold(self, text: str) -> str:
        return self._wrap("1", text)

    def dim(self, text: str) -> str:
        return self._wrap("2", text)

    def red(self, text: str) -> str:
        return self._wrap("31", text)

    def green(self, text: str) -> str:
        return self._wrap("32", text)

    def yellow(self, text: str) -> str:
        return self._wrap("33", text)


def _until(seconds: float) -> str:
    minutes = int(seconds // 60)
    days, minutes = divmod(minutes, 1440)
    hours, minutes = divmod(minutes, 60)
    if days:
        return f"in {days}d {hours}h" if hours else f"in {days}d"
    if hours:
        return f"in {hours}h {minutes}m" if minutes else f"in {hours}h"
    return f"in {minutes}m" if minutes else "in <1m"


def _reset(window: Window, now: float) -> str:
    if window.resets_at is not None:
        if window.resets_at <= now:
            return ""
        local = datetime.fromtimestamp(window.resets_at)
        return f"resets {_until(window.resets_at - now)} ({local:%b} {local.day} {local:%H:%M})"
    return window.reset_text or ""


def _bar(used: float, style: Style, width: int = 20) -> str:
    filled = int(round(used / 100 * width))
    bar = "█" * filled + "░" * (width - filled)
    if used >= 90:
        return style.red(bar)
    if used >= 70:
        return style.yellow(bar)
    return style.green(bar)


def _percent(used: float) -> str:
    return f"{used:.0f}%" if used >= 1 or used == 0 else "<1%"


def _window_name(window: Window) -> str:
    return f"{window.group} · {window.label}" if window.group else window.label


def render_text(outcomes: Sequence[Outcome], style: Style) -> str:
    lines: List[str] = []
    # One name column for every provider, so the bars line up across the whole report.
    width = max(
        (len(_window_name(w)) for o in outcomes if isinstance(o.result, Snapshot) for w in o.result.windows),
        default=0,
    )
    for outcome in outcomes:
        document, result = outcome.document, outcome.result
        if isinstance(result, UsageError):
            lines.append(style.bold(document.name))
            mark = style.yellow("!") if result.sign_in else style.red("✗")
            lines.append(f"  {mark} {result.message}")
            continue

        header = [style.bold(document.name)] + [part for part in (result.plan, result.account) if part]
        lines.append(style.dim(" · ").join(header))
        for window in result.windows:
            name = _window_name(window)
            reset = _reset(window, result.fetched_at)
            row = f"  {name.ljust(width)}  {_percent(window.used).rjust(4)}  {_bar(window.used, style)}"
            lines.append(f"{row}  {style.dim(reset)}" if reset else row)
        if result.note:
            lines.append(f"  {style.dim(result.note)}")
        if not result.windows and not result.note:
            lines.append(f"  {style.dim('No usage reported.')}")
    return "\n".join(lines)


# MARK: - JSON output


def render_json(outcomes: Sequence[Outcome]) -> str:
    providers: List[Dict[str, object]] = []
    for outcome in outcomes:
        document, result = outcome.document, outcome.result
        entry: Dict[str, object] = {"id": document.id, "name": document.name}
        if isinstance(result, UsageError):
            entry["ok"] = False
            entry["error"] = {"message": result.message, "signIn": result.sign_in}
        else:
            entry["ok"] = True
            entry["fetchedAt"] = timefmt.format_time(result.fetched_at)
            entry["account"] = result.account
            entry["plan"] = result.plan
            entry["note"] = result.note
            entry["windows"] = [
                {
                    "group": window.group,
                    "label": window.label,
                    "used": int(window.used) if window.used.is_integer() else window.used,
                    "resetsAt": timefmt.format_time(window.resets_at) if window.resets_at is not None else None,
                    "resetText": window.reset_text,
                }
                for window in result.windows
            ]
        providers.append(entry)
    return json.dumps({"providers": providers}, ensure_ascii=False, indent=2)


# MARK: - Running


def _debug_log(provider: str) -> Callable[[str], None]:
    def log(message: str) -> None:
        sys.stderr.write(f"[{provider}] {display_text(message)}\n")

    return log


# A fetch stops itself at its deadline; this is for one stuck where it cannot notice (inside a regular
# expression match, say). Its thread is a daemon and is left behind.
_GRACE = 5.0
# After Ctrl+C, how long cancelled fetches get to kill their processes and remove their temporary files.
_CLEANUP_TIME = 5.0


def run_fetches(documents: Sequence[Provider], debug: bool) -> List[Outcome]:
    contexts = [Context(log=_debug_log(document.id) if debug else None) for document in documents]
    results: Dict[int, Union[Snapshot, UsageError]] = {}

    def one(index: int, document: Provider, context: Context) -> None:
        try:
            results[index] = fetch(document, context)
        except UsageError as error:
            results[index] = error
        except Exception as error:  # noqa: BLE001 - one provider's bug must not take the others down
            if debug:
                sys.stderr.write(f"[{document.id}] {type(error).__name__}: {display_text(str(error))}\n")
            results[index] = UsageError(f"{document.name} failed unexpectedly: {type(error).__name__}.")

    threads = [
        threading.Thread(target=one, args=(index, document, context), daemon=True)
        for index, (document, context) in enumerate(zip(documents, contexts))
    ]
    for thread in threads:
        thread.start()
    give_up_at = time.monotonic() + FETCH_DEADLINE + _GRACE
    try:
        while any(thread.is_alive() for thread in threads) and time.monotonic() < give_up_at:
            time.sleep(0.05)
    except KeyboardInterrupt:
        # Stop every fetch and wait for their probes to kill the processes they started (which are in their
        # own sessions, so Ctrl+C never reached them) and clean up. Another Ctrl+C gives up waiting.
        for context in contexts:
            context.cancel()
        stop_waiting_at = time.monotonic() + _CLEANUP_TIME
        for thread in threads:
            thread.join(max(0.0, stop_waiting_at - time.monotonic()))
        raise
    for context in contexts:
        context.cancel()
    outcomes: List[Outcome] = []
    for index, document in enumerate(documents):
        result = results.get(index)
        if result is None:
            result = UsageError(deadline_message(document.name))
        outcomes.append(Outcome(document, result))
    return outcomes


def _parse_arguments(argv: Optional[Sequence[str]], provider_ids: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="headroom",
        description="Show how much of each AI CLI's plan quota is used: " + ", ".join(provider_ids) + ".",
    )
    parser.add_argument(
        "providers", nargs="*", metavar="provider",
        help="providers to check (default: every one whose CLI is installed)",
    )  # fmt: skip
    parser.add_argument("--json", action="store_true", help="print the report as JSON")
    parser.add_argument("--debug", action="store_true", help="write script errors and log output to stderr")
    parser.add_argument("--version", action="version", version=f"headroom {__version__}")
    arguments = parser.parse_args(argv)
    unknown = [name for name in arguments.providers if name not in provider_ids]
    if unknown:
        parser.error(f"unknown provider {unknown[0]} (choose from {', '.join(provider_ids)})")
    return arguments


def _load_error(error: Exception) -> int:
    where = "" if is_packaged() else " (from the source checkout or HEADROOM_CORE_DIR)"
    sys.stderr.write(f"headroom: could not load the provider scripts{where}: {error}\n")
    return 2


def main(argv: Optional[Sequence[str]] = None) -> int:
    core = CoreFolder()
    try:
        provider_ids = core.provider_ids()
    except OSError as error:
        return _load_error(error)
    arguments = _parse_arguments(argv, provider_ids)
    try:
        documents = load_providers(list(dict.fromkeys(arguments.providers)) or None, core)
    except (ScriptError, OSError) as error:
        return _load_error(error)

    if not arguments.providers:
        documents = [document for document in documents if is_installed(document)]
        if not documents:
            sys.stderr.write("headroom: none of the supported CLIs is installed (" + ", ".join(provider_ids) + ").\n")
            return 1

    try:
        outcomes = run_fetches(documents, arguments.debug)
    except KeyboardInterrupt:
        return 130

    if arguments.json:
        print(render_json(outcomes))
    else:
        color = sys.stdout.isatty() and not os.environ.get("NO_COLOR") and os.environ.get("TERM") != "dumb"
        print(render_text(outcomes, Style(color)))
    return 0 if all(isinstance(outcome.result, Snapshot) for outcome in outcomes) else 1


if __name__ == "__main__":
    sys.exit(main())
