"""The context of one call from the host (SPEC §6.3): clock, local time zone, log, effectful function
implementations and cancellation."""

from __future__ import annotations

import threading
import time
from datetime import tzinfo
from typing import TYPE_CHECKING, Callable, Dict, Mapping, Optional

if TYPE_CHECKING:
    from .interpreter import Implementation


class Context:
    def __init__(
        self,
        functions: Optional[Mapping[str, Implementation]] = None,
        now: Optional[Callable[[], float]] = None,
        zone: Optional[tzinfo] = None,
        deadline: Optional[float] = None,
        log: Optional[Callable[[str], None]] = None,
    ) -> None:
        from .timefmt import local_zone

        # Implementations of effectful host functions for this call, by name.
        self.functions: Dict[str, Implementation] = dict(functions or {})
        self.now: Callable[[], float] = now or time.time
        self.zone: tzinfo = zone or local_zone()
        # time.monotonic() value after which the call is cancelled.
        self.deadline = deadline
        self.log = log
        self._cancelled = threading.Event()

    def cancel(self) -> None:
        """Stops the call at its next element; safe to call from another thread."""
        self._cancelled.set()

    def is_cancelled(self) -> bool:
        if self._cancelled.is_set():
            return True
        return self.deadline is not None and time.monotonic() > self.deadline
