"""Times (SPEC §5.5). Instants are float seconds since the Unix epoch."""

from __future__ import annotations

import math
import os
import re
from datetime import datetime, timedelta, timezone, tzinfo
from typing import Optional

from .values import Value, parse_number, trim

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover - Python 3.9 and later have zoneinfo
    ZoneInfo = None  # type: ignore[assignment,misc]

UTC = timezone.utc
# datetime.fromtimestamp rejects times before 1970 on Windows; adding to the epoch works everywhere.
_EPOCH = datetime(1970, 1, 1, tzinfo=UTC)


def format_time(seconds: float) -> str:
    """`YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds."""
    m = _EPOCH + timedelta(seconds=math.floor(seconds))
    return f"{m.year:04d}-{m.month:02d}-{m.day:02d}T{m.hour:02d}:{m.minute:02d}:{m.second:02d}Z"


_ISO = re.compile(
    r"([0-9]{4})-([0-9]{2})-([0-9]{2})"
    r"(?:[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(Z|z|[+-][0-9]{2}:?[0-9]{2})?)?\Z"
)


def parse_time(value: Value) -> Optional[float]:
    """Reads epoch seconds (number or string), ISO 8601 date-times and dates; None when unreadable."""
    if isinstance(value, float) and not isinstance(value, bool):
        seconds: Optional[float] = value
    elif isinstance(value, str):
        text = trim(value)
        seconds = parse_number(text)
        if seconds is None:
            match = _ISO.match(text)
            if match is None:
                return None
            try:
                base = datetime(
                    int(match.group(1)), int(match.group(2)), int(match.group(3)),
                    int(match.group(4) or 0), int(match.group(5) or 0), int(match.group(6) or 0), tzinfo=UTC,
                )  # fmt: skip
            except ValueError:
                return None
            offset = 0
            zone = match.group(8)
            if zone is not None and zone not in ("Z", "z"):
                digits = zone[1:].replace(":", "")
                offset = (int(digits[:2]) * 3600 + int(digits[-2:]) * 60) * (-1 if zone.startswith("-") else 1)
            seconds = base.timestamp() - offset
    else:
        return None
    assert seconds is not None
    try:
        format_time(seconds)
    except (OverflowError, OSError, ValueError):
        return None
    return seconds


def parse_formatted(text: str) -> Optional[float]:
    """Reads the `YYYY-MM-DDTHH:MM:SSZ` strings that `format_time` writes."""
    return parse_time(text)


# MARK: - Time zones


def zone_named(name: str) -> Optional[tzinfo]:
    # UTC needs no tz database, which Windows lacks unless the tzdata package is installed.
    if name == "UTC":
        return UTC
    if ZoneInfo is None:
        return None
    try:
        return ZoneInfo(name)
    except Exception:  # unknown zone, invalid key, missing tz database
        return None


def local_zone() -> tzinfo:
    """The local time zone, as an IANA zone when it can be found (so DST is right on other days)."""
    name = os.environ.get("TZ", "").lstrip(":")
    if name:
        zone = zone_named(name)
        if zone is not None:
            return zone
    try:
        target = os.path.realpath("/etc/localtime")
        marker = "/zoneinfo/"
        if marker in target:
            zone = zone_named(target.split(marker, 1)[1])
            if zone is not None:
                return zone
    except OSError:
        pass
    return datetime.now().astimezone().tzinfo or UTC
