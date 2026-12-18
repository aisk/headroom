"""The built-in functions (SPEC §5)."""

from __future__ import annotations

import decimal
import math
import re
import time
from typing import AbstractSet, Callable, Dict, List, Optional

from . import jsonvalue, regex, timefmt
from .interpreter import MAX_ITEMS, Builtin, Call, check_items, check_scalars
from .values import (
    ScriptError,
    ScriptFunction,
    Value,
    ascii_lower,
    ascii_upper,
    checked_number,
    equals,
    is_number,
    parse_number,
    split_lines,
    text_form,
    trim,
    truthy,
)

Table = Dict[str, Builtin]


def _define(
    table: Table,
    name: str,
    min_args: int,
    max_args: Optional[int],
    run: Callable[[Call], Value],
    attributes: AbstractSet[str] = frozenset(),
) -> None:
    table[name] = Builtin(name, min_args, max_args, frozenset(attributes), False, run)


def standard_library() -> Table:
    """The built-in functions of SPEC §5."""
    table: Table = {}
    _values(table)
    _collections(table)
    _strings(table)
    _regex(table)
    _time(table)
    return table


# MARK: - Values and numbers


def _compare(call: Call) -> int:
    a, b = call.args
    if is_number(a) and is_number(b):
        assert isinstance(a, float) and isinstance(b, float)
        return -1 if a < b else (1 if a > b else 0)
    if isinstance(a, str) and isinstance(b, str):
        # Python compares strings by code points, which are scalar values here.
        return -1 if a < b else (1 if a > b else 0)
    raise ScriptError.script(f"<{call.element.name}> compares two numbers or two strings")


def _round_half_away(value: float) -> float:
    magnitude = abs(value)
    whole = math.floor(magnitude)
    # The difference is exact, unlike adding 0.5 (0.49999999999999994 + 0.5 rounds up to 1).
    if magnitude - whole >= 0.5:
        whole += 1
    return math.copysign(whole, value)


def _div(call: Call) -> Value:
    divisor = call.number(1)
    if divisor == 0:
        raise ScriptError.script("division by zero")
    return checked_number(call.number(0) / divisor)


def _mod(call: Call) -> Value:
    divisor = call.number(1)
    if divisor == 0:
        raise ScriptError.script("division by zero")
    return checked_number(math.fmod(call.number(0), divisor))


def _values(t: Table) -> None:
    _define(t, "eq", 2, 2, lambda c: equals(c.args[0], c.args[1]))
    _define(t, "ne", 2, 2, lambda c: not equals(c.args[0], c.args[1]))
    _define(t, "lt", 2, 2, lambda c: _compare(c) < 0)
    _define(t, "le", 2, 2, lambda c: _compare(c) <= 0)
    _define(t, "gt", 2, 2, lambda c: _compare(c) > 0)
    _define(t, "ge", 2, 2, lambda c: _compare(c) >= 0)
    _define(t, "not", 1, 1, lambda c: not truthy(c.args[0]))
    _define(t, "add", 2, 2, lambda c: checked_number(c.number(0) + c.number(1)))
    _define(t, "sub", 2, 2, lambda c: checked_number(c.number(0) - c.number(1)))
    _define(t, "mul", 2, 2, lambda c: checked_number(c.number(0) * c.number(1)))
    _define(t, "div", 2, 2, _div)
    _define(t, "mod", 2, 2, _mod)
    _define(t, "min", 1, None, lambda c: min(c.number(i) for i in range(len(c.args))))
    _define(t, "max", 1, None, lambda c: max(c.number(i) for i in range(len(c.args))))
    _define(t, "abs", 1, 1, lambda c: abs(c.number(0)))
    _define(t, "floor", 1, 1, lambda c: checked_number(float(math.floor(c.number(0)))))
    _define(t, "ceil", 1, 1, lambda c: checked_number(float(math.ceil(c.number(0)))))
    _define(t, "round", 1, 1, lambda c: checked_number(_round_half_away(c.number(0))))
    _define(t, "clamp", 3, 3, lambda c: min(max(c.number(0), c.number(1)), c.number(2)))
    _define(t, "is-integer", 1, 1, lambda c: is_number(c.args[0]) and float(c.args[0]).is_integer())  # type: ignore[arg-type]
    _define(t, "is-null", 1, 1, lambda c: c.args[0] is None)
    _define(t, "is-bool", 1, 1, lambda c: isinstance(c.args[0], bool))
    _define(t, "is-number", 1, 1, lambda c: is_number(c.args[0]))
    _define(t, "is-string", 1, 1, lambda c: isinstance(c.args[0], str))
    _define(t, "is-list", 1, 1, lambda c: isinstance(c.args[0], list))
    _define(t, "is-map", 1, 1, lambda c: isinstance(c.args[0], dict))
    _define(t, "is-fn", 1, 1, lambda c: isinstance(c.args[0], ScriptFunction))


# MARK: - Collections


def _len(call: Call) -> Value:
    value = call.args[0]
    if isinstance(value, (str, list, dict)):
        return float(len(value))
    raise call.type_error(0, "string, list or map")


def _at(call: Call) -> Value:
    container, key = call.args
    if isinstance(container, dict) and isinstance(key, str):
        return container.get(key)
    if isinstance(container, list) and is_number(key):
        assert isinstance(key, float)
        if key.is_integer() and 0 <= key < len(container):
            return container[int(key)]
    return None


def _put(call: Call) -> Value:
    result = dict(call.map(0))
    result[call.string(1)] = call.args[2]
    return result


def _remove(call: Call) -> Value:
    key = call.string(1)
    return {k: v for k, v in call.map(0).items() if k != key}


def _merge(call: Call) -> Value:
    result: Dict[str, Value] = {}
    for index in range(len(call.args)):
        result.update(call.map(index))
    return result


def _range(call: Call) -> Value:
    count = call.integer(0)
    if count > MAX_ITEMS:
        raise ScriptError.script(f"a list has more than {MAX_ITEMS} items")
    return [float(i) for i in range(max(count, 0))]


def _sort_keys(call: Call, keys: List[Value]) -> None:
    """Sort keys must be all numbers or all strings (SPEC §5.2)."""
    if all(is_number(key) for key in keys) or all(isinstance(key, str) for key in keys):
        return
    raise ScriptError.script(f"<{call.element.name}> sorts numbers or strings, not a mix")


def _sort(call: Call) -> Value:
    items = call.list(0)
    _sort_keys(call, items)
    return sorted(items, key=lambda item: item)  # type: ignore[arg-type,return-value]


def _sort_by(call: Call) -> Value:
    items = call.list(0)
    f = call.function(1)
    keys = [call.call(f, [item]) for item in items]
    _sort_keys(call, keys)
    order = sorted(range(len(items)), key=lambda i: keys[i])  # type: ignore[arg-type,return-value]
    return [items[i] for i in order]


# Results are measured before they are built, so a size limit is hit before the memory is spent (SPEC §7).


def _concat(call: Call) -> Value:
    lists = [call.list(index) for index in range(len(call.args))]
    check_items(sum(len(items) for items in lists))
    result: List[Value] = []
    for items in lists:
        result.extend(items)
    return result


def _flatten(call: Call) -> Value:
    lists: List[List[Value]] = []
    for item in call.list(0):
        if not isinstance(item, list):
            raise ScriptError.script("<flatten> needs a list of lists")
        lists.append(item)
    check_items(sum(len(items) for items in lists))
    result: List[Value] = []
    for items in lists:
        result.extend(items)
    return result


def _slice(call: Call) -> Value:
    value = call.args[0]
    if not isinstance(value, (list, str)):
        raise call.type_error(0, "list or string")
    count = len(value)
    start = min(max(call.integer(1), 0), count)
    end = min(max(call.integer(2), 0), count) if len(call.args) == 3 else count
    return value[start : max(start, end)]


def _index_of(call: Call, last: bool) -> Value:
    value, item = call.args
    if isinstance(value, list):
        indices = range(len(value) - 1, -1, -1) if last else range(len(value))
        return float(next((i for i in indices if equals(value[i], item)), -1))
    if isinstance(value, str):
        needle = call.string(1)
        if last and len(needle) > len(value):
            return -1.0
        return float(value.rfind(needle) if last else value.find(needle))
    raise call.type_error(0, "list or string")


def _any(call: Call) -> Value:
    f = call.function(1)
    return any(truthy(call.call(f, [item])) for item in call.list(0))


def _all(call: Call) -> Value:
    f = call.function(1)
    return all(truthy(call.call(f, [item])) for item in call.list(0))


def _find(call: Call) -> Value:
    f = call.function(1)
    return next((item for item in call.list(0) if truthy(call.call(f, [item]))), None)


def _find_index(call: Call) -> Value:
    f = call.function(1)
    return float(next((i for i, item in enumerate(call.list(0)) if truthy(call.call(f, [item]))), -1))


def _fold(call: Call) -> Value:
    f = call.function(2)
    accumulator = call.args[1]
    for item in call.list(0):
        accumulator = call.call(f, [accumulator, item])
    return accumulator


def _collections(t: Table) -> None:
    _define(t, "len", 1, 1, _len)
    _define(t, "at", 2, 2, _at)
    _define(t, "has-key", 2, 2, lambda c: c.string(1) in c.map(0))
    _define(t, "put", 3, 3, _put)
    _define(t, "remove", 2, 2, _remove)
    _define(t, "keys", 1, 1, lambda c: list(c.map(0).keys()))
    _define(t, "values", 1, 1, lambda c: list(c.map(0).values()))
    _define(t, "merge", 0, None, _merge)
    _define(t, "append", 2, 2, lambda c: c.list(0) + [c.args[1]])
    _define(t, "concat", 0, None, _concat)
    _define(t, "flatten", 1, 1, _flatten)
    _define(t, "range", 1, 1, _range)
    _define(t, "first", 1, 1, lambda c: c.list(0)[0] if c.list(0) else None)
    _define(t, "last", 1, 1, lambda c: c.list(0)[-1] if c.list(0) else None)
    _define(t, "slice", 2, 3, _slice)
    _define(t, "index-of", 2, 2, lambda c: _index_of(c, last=False))
    _define(t, "last-index-of", 2, 2, lambda c: _index_of(c, last=True))
    _define(t, "sort", 1, 1, _sort)
    _define(t, "sort-by", 2, 2, _sort_by)
    _define(t, "any", 2, 2, _any)
    _define(t, "all", 2, 2, _all)
    _define(t, "find", 2, 2, _find)
    _define(t, "find-index", 2, 2, _find_index)
    _define(t, "fold", 3, 3, _fold)


# MARK: - Strings

_ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-Z\\-_]")
_IGNORE_CASE = frozenset({"ignore-case"})


def _fold_case(call: Call, *texts: str) -> List[str]:
    return [ascii_lower(text) for text in texts] if call.flag("ignore-case") else list(texts)


def _contains(call: Call) -> Value:
    text, part = _fold_case(call, call.string(0), call.string(1))
    return part in text


def _starts_with(call: Call) -> Value:
    text, prefix = _fold_case(call, call.string(0), call.string(1))
    return text.startswith(prefix)


def _ends_with(call: Call) -> Value:
    text, suffix = _fold_case(call, call.string(0), call.string(1))
    return text.endswith(suffix)


def _capitalize(call: Call) -> Value:
    text = call.optional_string(0)
    if text is None or not trim(text):
        return None
    return ascii_upper(text[0]) + text[1:]


def _split(call: Call) -> Value:
    separator = call.string(1)
    if not separator:
        raise ScriptError.script("<split> needs a non-empty separator")
    return list(call.string(0).split(separator))


def _joined(parts: List[str], separator: str = "") -> str:
    check_scalars(sum(len(part) for part in parts) + len(separator) * max(len(parts) - 1, 0))
    return separator.join(parts)


def _join(call: Call) -> Value:
    separator = call.string(1)
    return _joined([text_form(item) for item in call.list(0)], separator)


def _to_fixed(call: Call) -> Value:
    value = call.number(0)
    digits = call.integer(1)
    if not 0 <= digits <= 20:
        raise ScriptError.script("<to-fixed> takes 0 to 20 digits")
    if abs(value) >= 1e21:
        raise ScriptError.script("<to-fixed> needs a number below 1e21 in magnitude")
    with decimal.localcontext() as context:
        context.prec = 100
        # Decimal(float) is the exact binary value; ROUND_HALF_UP rounds halves away from zero.
        rounded = decimal.Decimal(value).quantize(decimal.Decimal(1).scaleb(-digits), rounding=decimal.ROUND_HALF_UP)
    if rounded == 0:
        rounded = abs(rounded)
    return f"{rounded:f}"


def _to_number(call: Call) -> Value:
    value = call.args[0]
    return parse_number(value) if isinstance(value, str) else None


def _strings(t: Table) -> None:
    _define(t, "str", 0, None, lambda c: _joined([text_form(arg) for arg in c.args]))
    _define(t, "contains", 2, 2, _contains, _IGNORE_CASE)
    _define(t, "starts-with", 2, 2, _starts_with, _IGNORE_CASE)
    _define(t, "ends-with", 2, 2, _ends_with, _IGNORE_CASE)
    _define(t, "lower", 1, 1, lambda c: ascii_lower(c.string(0)))
    _define(t, "upper", 1, 1, lambda c: ascii_upper(c.string(0)))
    _define(t, "capitalize", 1, 1, _capitalize)
    _define(t, "trim", 1, 1, lambda c: trim(c.string(0)))
    _define(t, "trim-end", 1, 1, lambda c: trim(c.string(0), leading=False))
    _define(t, "lines", 1, 1, lambda c: list(split_lines(c.string(0))))
    _define(t, "split", 2, 2, _split)
    _define(t, "join", 2, 2, _join)
    _define(t, "strip-ansi", 1, 1, lambda c: _ANSI.sub("", c.string(0)))
    _define(t, "to-number", 1, 1, _to_number)
    _define(t, "to-fixed", 2, 2, _to_fixed)
    _define(t, "to-json", 1, 1, lambda c: jsonvalue.encode(c.args[0]))
    _define(t, "json-parse", 1, 1, lambda c: jsonvalue.parse(c.string(0)))


# MARK: - Regular expressions

_REGEX_OPTIONS = frozenset({"pattern", "ignore-case", "multiline", "dotall"})


def _compile(call: Call) -> regex.Compiled:
    pattern = call.attributes.get("pattern")
    if pattern is None:
        raise ScriptError.script(f"<{call.element.name}> needs a pattern")
    return regex.compile_pattern(pattern, call.flag("ignore-case"), call.flag("multiline"), call.flag("dotall"))


def _test(call: Call) -> Value:
    return _compile(call).regex.search(call.string(0)) is not None


def _match(call: Call) -> Value:
    compiled = _compile(call)
    found = compiled.regex.search(call.string(0))
    return None if found is None else regex.match_map(found, compiled)


def _scan(call: Call) -> Value:
    compiled = _compile(call)
    return [regex.match_map(found, compiled) for found in compiled.regex.finditer(call.string(0))]


def _replace(call: Call) -> Value:
    compiled = _compile(call)
    text = call.string(0)
    replacement = call.string(1)
    size = len(text)
    for found in compiled.regex.finditer(text):
        size += len(replacement) - (found.end() - found.start())
    check_scalars(size)
    return compiled.regex.sub(lambda _: replacement, text)


def _regex(t: Table) -> None:
    _define(t, "test", 1, 1, _test, _REGEX_OPTIONS)
    _define(t, "match", 1, 1, _match, _REGEX_OPTIONS)
    _define(t, "scan", 1, 1, _scan, _REGEX_OPTIONS)
    _define(t, "replace", 2, 2, _replace, _REGEX_OPTIONS)


# MARK: - Time and logging


def _now(call: Call) -> Value:
    context = call.interpreter.context
    return timefmt.format_time(context.now() if context is not None else time.time())


def _parse_time(call: Call) -> Value:
    seconds = timefmt.parse_time(call.args[0])
    return None if seconds is None else timefmt.format_time(seconds)


def _log(call: Call) -> Value:
    context = call.interpreter.context
    if context is not None and context.log is not None:
        context.log("".join(text_form(arg) for arg in call.args))
    return None


def _time(t: Table) -> None:
    _define(t, "now", 0, 0, _now)
    _define(t, "parse-time", 1, 1, _parse_time)
    _define(t, "log", 0, None, _log)
