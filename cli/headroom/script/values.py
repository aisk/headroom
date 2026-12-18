"""Script values, errors and text helpers (SPEC §2, §3.5).

Values are plain Python objects: None, bool, float, str, list, dict (insertion ordered) and ScriptFunction.
Lists and dicts are never changed after they are created; operations that "change" one build a new one.
Numbers are always float; bool is checked before float everywhere because bool is a subclass of int.
"""

from __future__ import annotations

import math
import re
from typing import TYPE_CHECKING, Callable, Dict, List, Optional, Sequence, Union

if TYPE_CHECKING:
    from .document import Node
    from .interpreter import Builtin, Env


class ScriptError(Exception):
    """An error raised while running a script. Kind `script` is never caught by `<catch>`."""

    def __init__(self, kind: str, message: str, located: bool = False) -> None:
        super().__init__(f"{kind}: {message}")
        self.kind = kind
        self.message = message
        # Whether `message` already starts with `file:line:`.
        self.located = located

    @staticmethod
    def script(message: str) -> ScriptError:
        return ScriptError("script", message)

    def as_value(self) -> Dict[str, Value]:
        return {"kind": self.kind, "message": self.message}


class Cancelled(BaseException):
    """Stops an evaluation when the host gives up on it. No `<catch>` sees it."""


class ScriptFunction:
    """A closure or built-in function. Functions compare by identity."""

    __slots__ = ("name", "params", "body", "env", "builtin")

    def __init__(
        self,
        name: str,
        params: Sequence[str] = (),
        body: Sequence[Node] = (),
        env: Optional[Env] = None,
        builtin: Optional[Builtin] = None,
    ) -> None:
        self.name = name
        self.params = list(params)
        self.body = list(body)
        self.env = env
        self.builtin = builtin


Value = Union[None, bool, float, str, List["Value"], Dict[str, "Value"], ScriptFunction]
ScriptMap = Dict[str, Value]


def type_name(value: Value) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "bool"
    if isinstance(value, float):
        return "number"
    if isinstance(value, str):
        return "string"
    if isinstance(value, list):
        return "list"
    if isinstance(value, dict):
        return "map"
    return "fn"


def is_number(value: Value) -> bool:
    return isinstance(value, float) and not isinstance(value, bool)


def truthy(value: Value) -> bool:
    return not (value is None or value is False)


def checked_number(value: float) -> float:
    """A number result; NaN and infinities never escape (SPEC §2), and -0 becomes 0."""
    if not math.isfinite(value):
        raise ScriptError.script("arithmetic produced a non-finite number")
    return 0.0 if value == 0 else float(value)


def equals(a: Value, b: Value) -> bool:
    """Equality as defined in SPEC §2: same type and same value."""
    if a is None or b is None:
        return a is None and b is None
    if isinstance(a, bool) or isinstance(b, bool):
        return isinstance(a, bool) and isinstance(b, bool) and a == b
    if isinstance(a, float):
        return isinstance(b, float) and a == b
    if isinstance(a, str):
        return isinstance(b, str) and a == b
    if isinstance(a, list):
        return isinstance(b, list) and len(a) == len(b) and all(equals(x, y) for x, y in zip(a, b))
    if isinstance(a, dict):
        if not isinstance(b, dict) or len(a) != len(b):
            return False
        return all(key in b and equals(value, b[key]) for key, value in a.items())
    return a is b


def text_form(value: Value) -> str:
    """The text form used by `str`, `join`, `fail` and `log`."""
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float):
        return format_number(value)
    if isinstance(value, str):
        return value
    raise ScriptError.script(f"a {type_name(value)} has no text form; use to-json")


def format_number(value: float) -> str:
    """Writes a number the way ECMAScript's Number::toString does."""
    if value == 0:
        return "0"
    if value < 0:
        return "-" + format_number(-value)

    # repr gives the shortest digits that round-trip; reuse them.
    text = repr(value)
    mantissa, _, exp = text.partition("e")
    exponent = int(exp) if exp else 0
    integer_part, _, fraction_part = mantissa.partition(".")
    digits = integer_part + fraction_part
    n = len(integer_part) + exponent
    stripped = digits.lstrip("0")
    n -= len(digits) - len(stripped)
    digits = stripped.rstrip("0") or "0"

    k = len(digits)
    if k <= n <= 21:
        return digits + "0" * (n - k)
    if 0 < n <= 21:
        return digits[:n] + "." + digits[n:]
    if -6 < n <= 0:
        return "0." + "0" * (-n) + digits
    sign = "+" if n - 1 >= 0 else "-"
    head = digits if k == 1 else digits[0] + "." + digits[1:]
    return f"{head}e{sign}{abs(n - 1)}"


_NUMBER = re.compile(r"[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?\Z")


def parse_number(text: str) -> Optional[float]:
    """Parses the number grammar of SPEC §2 after trimming whitespace."""
    trimmed = trim(text)
    if not _NUMBER.match(trimmed):
        return None
    value = float(trimmed)
    if not math.isfinite(value):
        return None
    return 0.0 if value == 0 else value


# Characters with the Unicode White_Space property (str.isspace differs from it).
WHITESPACE = frozenset(
    "\t\n\u000b\u000c\r \u0085\u00a0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006"
    "\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000"
)


def is_whitespace(char: str) -> bool:
    return char in WHITESPACE


def trim(text: str, leading: bool = True, trailing: bool = True) -> str:
    start, end = 0, len(text)
    if leading:
        while start < end and text[start] in WHITESPACE:
            start += 1
    if trailing:
        while end > start and text[end - 1] in WHITESPACE:
            end -= 1
    return text[start:end]


_ASCII_LOWER = {code: code + 32 for code in range(65, 91)}
_ASCII_UPPER = {code: code - 32 for code in range(97, 123)}


def ascii_lower(text: str) -> str:
    return text.translate(_ASCII_LOWER)


def ascii_upper(text: str) -> str:
    return text.translate(_ASCII_UPPER)


def first_line(text: Optional[str], max_length: int = 200) -> Optional[str]:
    """The first line that is not empty after trimming, trimmed and cut to `max_length` scalars."""
    if text is None:
        return None
    for line in text.split("\n"):
        trimmed = trim(line)
        if trimmed:
            return trimmed if len(trimmed) <= max_length else trimmed[:max_length] + "…"
    return None


def split_lines(text: str) -> List[str]:
    """Splits on `\\r\\n`, `\\n` and `\\r`."""
    return re.split(r"\r\n|\n|\r", text)


def without_nulls(value: Value) -> Value:
    """Drops map entries whose value is null, recursively (used to compare results in tests)."""
    if isinstance(value, list):
        return [without_nulls(item) for item in value]
    if isinstance(value, dict):
        return {key: without_nulls(item) for key, item in value.items() if item is not None}
    return value


Probe = Callable[[], Value]
