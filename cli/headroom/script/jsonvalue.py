"""JSON with insertion-ordered objects (SPEC §5.3)."""

from __future__ import annotations

import math
from typing import List

from .values import ScriptError, ScriptFunction, ScriptMap, Value, format_number

MAX_DEPTH = 64

_ESCAPES = {'"': '"', "\\": "\\", "/": "/", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}
_HEX = frozenset("0123456789abcdefABCDEF")
_DIGITS = frozenset("0123456789")


class _Invalid(Exception):
    pass


class _Parser:
    def __init__(self, text: str) -> None:
        self.text = text
        self.index = 0

    def skip_whitespace(self) -> None:
        text, index = self.text, self.index
        while index < len(text) and text[index] in " \t\n\r":
            index += 1
        self.index = index

    def expect(self, literal: str) -> None:
        if not self.text.startswith(literal, self.index):
            raise _Invalid()
        self.index += len(literal)

    def peek(self) -> str:
        if self.index >= len(self.text):
            raise _Invalid()
        return self.text[self.index]

    def value(self, depth: int) -> Value:
        if depth >= MAX_DEPTH:
            raise ScriptError.script(f"JSON nests deeper than {MAX_DEPTH}")
        char = self.peek()
        if char == "{":
            self.index += 1
            result: ScriptMap = {}
            self.skip_whitespace()
            if self.peek() == "}":
                self.index += 1
                return result
            while True:
                self.skip_whitespace()
                key = self.string()
                self.skip_whitespace()
                self.expect(":")
                self.skip_whitespace()
                # A duplicate key keeps its first position and its last value.
                result[key] = self.value(depth + 1)
                self.skip_whitespace()
                char = self.peek()
                self.index += 1
                if char == ",":
                    continue
                if char == "}":
                    return result
                raise _Invalid()
        if char == "[":
            self.index += 1
            items: List[Value] = []
            self.skip_whitespace()
            if self.peek() == "]":
                self.index += 1
                return items
            while True:
                self.skip_whitespace()
                items.append(self.value(depth + 1))
                self.skip_whitespace()
                char = self.peek()
                self.index += 1
                if char == ",":
                    continue
                if char == "]":
                    return items
                raise _Invalid()
        if char == '"':
            return self.string()
        if char == "t":
            self.expect("true")
            return True
        if char == "f":
            self.expect("false")
            return False
        if char == "n":
            self.expect("null")
            return None
        return self.number()

    def _digits(self) -> int:
        start = self.index
        text = self.text
        while self.index < len(text) and text[self.index] in _DIGITS:
            self.index += 1
        return self.index - start

    def number(self) -> float:
        text = self.text
        start = self.index
        if self.index < len(text) and text[self.index] == "-":
            self.index += 1
        integer_start = self.index
        count = self._digits()
        if count == 0 or (text[integer_start] == "0" and count > 1):
            raise _Invalid()
        if self.index < len(text) and text[self.index] == ".":
            self.index += 1
            if self._digits() == 0:
                raise _Invalid()
        if self.index < len(text) and text[self.index] in "eE":
            self.index += 1
            if self.index < len(text) and text[self.index] in "+-":
                self.index += 1
            if self._digits() == 0:
                raise _Invalid()
        value = float(text[start : self.index])
        if not math.isfinite(value):
            raise _Invalid()
        return 0.0 if value == 0 else value

    def _hex4(self) -> int:
        chunk = self.text[self.index : self.index + 4]
        if len(chunk) != 4 or any(char not in _HEX for char in chunk):
            raise _Invalid()
        self.index += 4
        return int(chunk, 16)

    def string(self) -> str:
        self.expect('"')
        text = self.text
        parts: List[str] = []
        while True:
            if self.index >= len(text):
                raise _Invalid()
            char = text[self.index]
            self.index += 1
            if char == '"':
                return "".join(parts)
            if char == "\\":
                if self.index >= len(text):
                    raise _Invalid()
                escape = text[self.index]
                self.index += 1
                if escape in _ESCAPES:
                    parts.append(_ESCAPES[escape])
                elif escape == "u":
                    code = self._hex4()
                    if 0xD800 <= code <= 0xDBFF and text.startswith("\\u", self.index):
                        saved = self.index
                        self.index += 2
                        low = self._hex4()
                        if 0xDC00 <= low <= 0xDFFF:
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        else:
                            self.index = saved
                    # Lone surrogates cannot be represented as scalars.
                    parts.append("\ufffd" if 0xD800 <= code <= 0xDFFF else chr(code))
                else:
                    raise _Invalid()
            elif ord(char) < 0x20:
                raise _Invalid()
            else:
                parts.append(char)


def parse(text: str) -> Value:
    """Parses JSON text (RFC 8259). Invalid JSON raises `general` with the message `invalid JSON`."""
    parser = _Parser(text)
    try:
        parser.skip_whitespace()
        value = parser.value(0)
        parser.skip_whitespace()
        if parser.index != len(text):
            raise _Invalid()
        return value
    except _Invalid:
        raise ScriptError("general", "invalid JSON") from None


def quote(text: str) -> str:
    parts = ['"']
    for char in text:
        if char == '"':
            parts.append('\\"')
        elif char == "\\":
            parts.append("\\\\")
        elif char == "\n":
            parts.append("\\n")
        elif char == "\r":
            parts.append("\\r")
        elif char == "\t":
            parts.append("\\t")
        elif char == "\b":
            parts.append("\\b")
        elif char == "\f":
            parts.append("\\f")
        elif ord(char) < 0x20:
            parts.append(f"\\u{ord(char):04x}")
        else:
            parts.append(char)
    parts.append('"')
    return "".join(parts)


def encode(value: Value) -> str:
    """Compact JSON: map keys in order, numbers in their text form."""
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, float):
        return format_number(value)
    if isinstance(value, str):
        return quote(value)
    if isinstance(value, list):
        return "[" + ",".join(encode(item) for item in value) + "]"
    if isinstance(value, dict):
        return "{" + ",".join(quote(key) + ":" + encode(item) for key, item in value.items()) + "}"
    assert isinstance(value, ScriptFunction)
    raise ScriptError.script("a fn cannot be written as JSON")
