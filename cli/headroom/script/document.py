"""Parsing script documents into syntax trees, and the static checks made when they load (SPEC §1.1, §3)."""

from __future__ import annotations

import re
from typing import TYPE_CHECKING, AbstractSet, Dict, List, Mapping, Optional, Sequence, Union
from xml.parsers import expat

from .values import ScriptError, is_whitespace

if TYPE_CHECKING:
    from .interpreter import Builtin


class Element:
    """An element of a script: an expression. Text literals are plain `str` nodes."""

    __slots__ = ("name", "attributes", "file", "line", "children", "raw_text")

    def __init__(self, name: str, attributes: Dict[str, str], file: str, line: int) -> None:
        self.name = name
        self.attributes = attributes
        self.file = file
        self.line = line
        # Children after text normalization; dropped whitespace is not included.
        self.children: List[Node] = []
        # All character data directly inside the element, unnormalized (used by <s> and <num>).
        self.raw_text = ""

    @property
    def element_children(self) -> List[Element]:
        return [child for child in self.children if isinstance(child, Element)]

    @property
    def location(self) -> str:
        return f"{self.file}:{self.line}"

    def error(self, message: str) -> ScriptError:
        return ScriptError("script", f"{self.location}: {message}", located=True)


Node = Union[Element, str]


def normalize_text(text: str, has_cdata: bool) -> Optional[str]:
    """Turns one run of character data into a text literal, or None when it is dropped (SPEC §3.1)."""
    if has_cdata:
        return text
    first = next((i for i, char in enumerate(text) if not is_whitespace(char)), None)
    if first is None:
        return None
    last = max(i for i, char in enumerate(text) if not is_whitespace(char))
    start = first if "\n" in text[:first] else 0
    end = last + 1 if "\n" in text[last + 1 :] else len(text)
    return text[start:end]


class _Builder:
    def __init__(self, file: str, parser: expat.XMLParserType) -> None:
        self.file = file
        self.parser = parser
        self.stack: List[Element] = []
        self.root: Optional[Element] = None
        self.pending: List[str] = []
        self.has_data = False
        self.has_cdata = False

    def start(self, name: str, attributes: Dict[str, str]) -> None:
        if len(self.stack) >= MAX_NESTING:
            line = self.parser.CurrentLineNumber
            raise ScriptError.script(f"{self.file}:{line}: elements nest more than {MAX_NESTING} deep")
        self.flush()
        self.stack.append(Element(name, dict(attributes), self.file, self.parser.CurrentLineNumber))

    def end(self, name: str) -> None:
        self.flush()
        element = self.stack.pop()
        if self.stack:
            self.stack[-1].children.append(element)
        else:
            self.root = element

    def characters(self, text: str) -> None:
        self.pending.append(text)
        self.has_data = True
        if self.stack:
            self.stack[-1].raw_text += text

    def start_cdata(self) -> None:
        self.has_cdata = True
        self.has_data = True

    def doctype(self, *args: object) -> None:
        raise ScriptError.script(f"{self.file}: DOCTYPE declarations are not allowed")

    def flush(self) -> None:
        text = "".join(self.pending)
        has_data, has_cdata = self.has_data, self.has_cdata
        self.pending, self.has_data, self.has_cdata = [], False, False
        if not has_data or not self.stack:
            return
        literal = normalize_text(text, has_cdata)
        if literal is not None:
            self.stack[-1].children.append(literal)


MAX_NESTING = 64
_ENCODING = re.compile(rb"""^(?:\xef\xbb\xbf)?<\?xml[^>]*?\sencoding\s*=\s*["']([^"']*)["']""")


def parse_document(data: bytes, file: str) -> Element:
    """Parses a UTF-8 script document (SPEC §1.1). Comments and processing instructions are ignored."""
    try:
        data.decode("utf-8")
    except UnicodeDecodeError:
        raise ScriptError.script(f"{file}: documents must be UTF-8") from None
    declared = _ENCODING.match(data)
    if declared is not None and declared.group(1).lower() not in (b"utf-8", b"utf8"):
        raise ScriptError.script(f"{file}: documents must be UTF-8")
    if b"<!doctype" in data.lower():
        raise ScriptError.script(f"{file}: DOCTYPE declarations are not allowed")

    parser = expat.ParserCreate("UTF-8")
    parser.SetParamEntityParsing(expat.XML_PARAM_ENTITY_PARSING_NEVER)
    builder = _Builder(file, parser)
    parser.StartElementHandler = builder.start
    parser.EndElementHandler = builder.end
    parser.CharacterDataHandler = builder.characters
    parser.StartCdataSectionHandler = builder.start_cdata
    parser.StartDoctypeDeclHandler = builder.doctype
    try:
        parser.Parse(data, True)
    except expat.ExpatError as error:
        raise ScriptError.script(f"{file}:{error.lineno}: {expat.ErrorString(error.code)}") from None
    if builder.root is None:
        raise ScriptError.script(f"{file}: invalid XML")
    return builder.root


# Allowed attributes of each special form (required ones are checked where the form is evaluated).
SPECIAL_FORMS: Mapping[str, AbstractSet[str]] = {
    "s": set(), "num": set(), "true": set(), "false": set(), "null": set(), "list": set(), "map": set(),
    "get": {"name", "path"}, "let": {"name"}, "do": set(), "fn": {"params"}, "call": set(),
    "if": set(), "when": set(), "cond": set(), "and": set(), "or": set(), "for": {"name", "index"},
    "fail": {"kind"}, "raise": set(), "try": set(),
}  # fmt: skip


def validate_block(block: Sequence[Node], reserved: AbstractSet[str], builtins: Mapping[str, Builtin]) -> None:
    for node in block:
        if isinstance(node, Element):
            validate(node, reserved, builtins)


def validate(element: Element, reserved: AbstractSet[str], builtins: Mapping[str, Builtin]) -> None:
    """Static checks: unknown attributes and binding reserved names (SPEC §1.1, §3.3)."""

    def check_attributes(allowed: AbstractSet[str], target: Element) -> None:
        unknown = sorted(name for name in target.attributes if name not in allowed)
        if unknown:
            raise target.error(f"unknown attribute {unknown[0]} on <{target.name}>")

    def check_name(name: Optional[str], target: Element) -> None:
        if name is not None and name in reserved:
            raise target.error(f"{name} is a reserved name")

    def children(target: Element) -> None:
        validate_block(target.children, reserved, builtins)

    name = element.name
    if name in SPECIAL_FORMS:
        check_attributes(SPECIAL_FORMS[name], element)
    elif name in builtins:
        check_attributes(builtins[name].attributes, element)
    elif name in ("case", "else", "catch", "finally"):
        raise element.error(f"<{name}> is not allowed here")
    else:
        check_attributes(set(), element)

    if name in ("s", "num"):
        if element.element_children:
            raise element.error(f"<{name}> may only contain text")
    elif name == "let":
        check_name(element.attributes.get("name"), element)
        children(element)
    elif name == "fn":
        for param in element.attributes.get("params", "").split():
            check_name(param, element)
        children(element)
    elif name == "for":
        check_name(element.attributes.get("name"), element)
        check_name(element.attributes.get("index"), element)
        children(element)
    elif name == "fail":
        if element.attributes.get("kind") == "script":
            raise element.error("a script cannot raise kind script")
        children(element)
    elif name == "map":
        for child in element.children:
            if not isinstance(child, Element):
                raise element.error("<map> may only contain key elements")
            check_attributes(set(), child)
            children(child)
    elif name == "cond":
        for child in element.children:
            if not isinstance(child, Element) or child.name not in ("case", "else"):
                raise element.error("<cond> may only contain <case> and <else>")
            check_attributes(set(), child)
            children(child)
    elif name == "try":
        for child in element.children:
            if isinstance(child, Element) and child.name in ("catch", "finally"):
                check_attributes({"name", "kinds"} if child.name == "catch" else set(), child)
                if child.name == "catch":
                    check_name(child.attributes.get("name"), child)
                children(child)
            elif isinstance(child, Element):
                validate(child, reserved, builtins)
    else:
        children(element)
