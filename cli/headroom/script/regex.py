"""Regular expressions (SPEC §5.4) on Python's `re`.

Scripts write patterns in the dialect .NET and ICU share. The only part `re` spells differently is the
named group: `(?<name>…)` becomes `(?P<name>…)` before compiling.
"""

from __future__ import annotations

import functools
import re
import warnings
from typing import List, Match, Pattern, Tuple

from .values import ScriptError, ScriptMap


def translate(pattern: str) -> str:
    """Rewrites named groups to Python's syntax, leaving escapes and character classes alone."""
    out: List[str] = []
    i, n = 0, len(pattern)
    in_class = False
    while i < n:
        char = pattern[i]
        if char == "\\":
            out.append(pattern[i : i + 2])
            i += 2
            continue
        if in_class:
            if char == "]":
                in_class = False
            out.append(char)
            i += 1
            continue
        if char == "[":
            in_class = True
            out.append(char)
            i += 1
            # A ']' right after '[' or '[^' is a literal.
            if pattern.startswith("^", i):
                out.append("^")
                i += 1
            if pattern.startswith("]", i):
                out.append("]")
                i += 1
            continue
        if pattern.startswith("(?<", i) and i + 3 < n and pattern[i + 3].isascii() and pattern[i + 3].isalpha():
            out.append("(?P<")
            i += 3
            continue
        out.append(char)
        i += 1
    return "".join(out)


class Compiled:
    __slots__ = ("regex", "groups")

    def __init__(self, regex: Pattern[str], groups: Tuple[str, ...]) -> None:
        self.regex = regex
        # Named groups in pattern order.
        self.groups = groups


@functools.lru_cache(maxsize=256)
def compile_pattern(pattern: str, ignore_case: bool, multiline: bool, dotall: bool) -> Compiled:
    flags = 0
    if ignore_case:
        flags |= re.IGNORECASE
    if multiline:
        flags |= re.MULTILINE
    if dotall:
        flags |= re.DOTALL
    try:
        with warnings.catch_warnings():
            # `re` warns about class syntax it may change later (e.g. "[[" or "--"); the meaning is the same today.
            warnings.simplefilter("ignore", FutureWarning)
            regex = re.compile(translate(pattern), flags)
    except re.error:
        raise ScriptError.script(f"invalid pattern {pattern}") from None
    groups = tuple(name for name, _ in sorted(regex.groupindex.items(), key=lambda item: item[1]))
    return Compiled(regex, groups)


def match_map(match: Match[str], compiled: Compiled) -> ScriptMap:
    """Key "0" for the whole match, then one key per named group in pattern order (null when it did not take part)."""
    result: ScriptMap = {"0": match.group(0)}
    for name in compiled.groups:
        result[name] = match.group(name)
    return result
