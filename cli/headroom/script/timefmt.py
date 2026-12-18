"""Times, reset descriptions and versions (SPEC §5.5, §6). Instants are float seconds since the Unix epoch."""

from __future__ import annotations

import math
import os
import re
from datetime import datetime, timedelta, timezone, tzinfo
from typing import Optional, Tuple

from .values import WHITESPACE, Value, parse_number, trim

try:
    from zoneinfo import ZoneInfo
except ImportError:  # pragma: no cover - Python 3.9 and later have zoneinfo
    ZoneInfo = None  # type: ignore[assignment,misc]

UTC = timezone.utc

Version = Tuple[int, int, int]


def format_time(seconds: float) -> str:
    """`YYYY-MM-DDTHH:MM:SSZ`, truncated to whole seconds."""
    m = datetime.fromtimestamp(math.floor(seconds), UTC)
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
    if ZoneInfo is None:
        return UTC if name == "UTC" else None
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


# MARK: - Reset descriptions (SPEC §6)

_ZONE_SUFFIX = re.compile(r"\((?P<tz>[A-Za-z_]+(?:/[A-Za-z0-9_+\-]+)*)\)\s*$")
_RESET_PREFIX = re.compile(r"^resets?\s*", re.IGNORECASE)
_SEPARATORS = re.compile(r"\s+at\s+|,", re.IGNORECASE)
_MERIDIEM = re.compile(r"(?<=\d)\s*(?P<meridiem>am|pm)\b", re.IGNORECASE)

_MONTHS_SHORT = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
_MONTHS_LONG = [
    "january", "february", "march", "april", "may", "june",
    "july", "august", "september", "october", "november", "december",
]  # fmt: skip

_TIME_12 = re.compile(r"(?P<h>\d{1,2})(?::(?P<m>\d{2}))?(?P<a>AM|PM)\Z")
_TIME_24 = re.compile(r"(?P<h>\d{1,2}):(?P<m>\d{2})\Z")
_DATE = re.compile(r"(?P<month>[A-Za-z]+) (?P<day>\d{1,2})(?: (?P<year>\d{4}))?(?: (?P<time>\S+))?\Z")

_DAYS_IN_MONTH = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]


def _clock_12(text: str) -> Optional[Tuple[int, int, bool]]:
    """`h:mma` or `ha` as (hour, minute, had minutes)."""
    match = _TIME_12.match(text)
    if match is None:
        return None
    hour, minute = int(match.group("h")), int(match.group("m") or 0)
    if not 1 <= hour <= 12 or minute > 59:
        return None
    hour = hour % 12 + (12 if match.group("a") == "PM" else 0)
    return hour, minute, match.group("m") is not None


def _wall_clock(year: int, month: int, day: int, hour: int, minute: int, zone: tzinfo) -> float:
    """A wall-clock time in `zone`; a day past the end of the month rolls into the next one."""
    moment = datetime(year, month, 1, hour, minute) + timedelta(days=day - 1)
    return moment.replace(tzinfo=zone).timestamp()


def parse_reset(text: str, now: float, local: tzinfo) -> Optional[float]:
    value = _RESET_PREFIX.sub("", trim(text), count=1)
    zone = local
    suffix = _ZONE_SUFFIX.search(value)
    if suffix is not None:
        found = zone_named(suffix.group("tz"))
        if found is not None:
            zone = found
        value = value[: suffix.start()]

    value = _SEPARATORS.sub(" ", value)
    # Collapse runs of whitespace into one space and trim.
    value = " ".join(part for part in "".join(" " if char in WHITESPACE else char for char in value).split(" ") if part)
    value = _MERIDIEM.sub(lambda match: match.group("meridiem").upper(), value)
    if not value:
        return None

    today = datetime.fromtimestamp(now, zone)

    # Time only: today at that time in the zone, or tomorrow when that is not after now.
    clock = _clock_12(value)
    if clock is None:
        match = _TIME_24.match(value)
        if match is not None and int(match.group("h")) <= 23 and int(match.group("m")) <= 59:
            clock = (int(match.group("h")), int(match.group("m")), True)
    if clock is not None:
        hour, minute, _ = clock
        candidate = _wall_clock(today.year, today.month, today.day, hour, minute, zone)
        if candidate <= now:
            candidate = _wall_clock(today.year, today.month, today.day + 1, hour, minute, zone)
        return candidate

    match = _DATE.match(value)
    if match is None:
        return None
    name = match.group("month").lower()
    if name in _MONTHS_SHORT:
        month, long_name = _MONTHS_SHORT.index(name) + 1, False
    elif name in _MONTHS_LONG:
        month, long_name = _MONTHS_LONG.index(name) + 1, True
    else:
        return None
    day = int(match.group("day"))
    year_text, time_text = match.group("year"), match.group("time")
    # Full month names have no forms with a year (SPEC §6).
    if long_name and year_text is not None:
        return None
    hour = minute = 0
    if time_text is not None:
        clock = _clock_12(time_text)
        if clock is None:
            return None
        hour, minute, _ = clock

    year = int(year_text) if year_text is not None else today.year
    leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
    limit = _DAYS_IN_MONTH[month - 1] if month != 2 or year_text is None or leap else 28
    if not 1 <= day <= limit:
        return None

    try:
        result = _wall_clock(year, month, day, hour, minute, zone)
        if year_text is None and result < now - 86_400:
            result = _wall_clock(year + 1, month, day, hour, minute, zone)
    except (OverflowError, ValueError):
        return None
    return result


# MARK: - Versions

_VERSION = re.compile(r"([0-9]+)\.([0-9]+)(?:\.([0-9]+))?")


def parse_version(text: Optional[str]) -> Optional[Version]:
    """The first `major.minor[.patch]` in `text`; the patch defaults to 0."""
    if text is None:
        return None
    match = _VERSION.search(text)
    if match is None:
        return None
    return int(match.group(1)), int(match.group(2)), int(match.group(3) or 0)


def version_text(version: Version) -> str:
    return ".".join(str(part) for part in version)
