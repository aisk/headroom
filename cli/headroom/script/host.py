"""Per-fetch host state: the clock, the local time zone, the probes and cancellation (SPEC §5.5, §8, §9)."""

from __future__ import annotations

import threading
import time
from datetime import tzinfo
from typing import Callable, Dict, Mapping, Optional

from .values import Probe

PROBE_NAMES = (
    "grok-version", "grok-usage", "agy-version", "agy-usage",
    "claude-version", "claude-auth-status", "claude-usage", "codex-usage",
)  # fmt: skip


class Host:
    def __init__(
        self,
        probes: Mapping[str, Probe],
        now: Optional[Callable[[], float]] = None,
        zone: Optional[tzinfo] = None,
        deadline: Optional[float] = None,
        log: Optional[Callable[[str], None]] = None,
    ) -> None:
        from .timefmt import local_zone

        self.probes: Dict[str, Probe] = dict(probes)
        self.now: Callable[[], float] = now or time.time
        self.zone: tzinfo = zone or local_zone()
        # time.monotonic() value after which the fetch is cancelled.
        self.deadline = deadline
        self.log = log
        self.cancel_event = threading.Event()

    def is_cancelled(self) -> bool:
        if self.cancel_event.is_set():
            return True
        return self.deadline is not None and time.monotonic() > self.deadline

    def remaining(self) -> Optional[float]:
        """Seconds left before the deadline, for capping process timeouts."""
        return None if self.deadline is None else self.deadline - time.monotonic()
