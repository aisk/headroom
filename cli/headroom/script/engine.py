"""The embedding interface (SPEC §6): engines, host functions, preludes, modules and calls."""

from __future__ import annotations

import sys
import threading
from typing import AbstractSet, Callable, Dict, List, Optional, Sequence, TypeVar

from .builtins import standard_library
from .context import Context
from .document import SPECIAL_FORMS, Element, Node, parse_document, validate_block
from .interpreter import Builtin, Env, Implementation, Interpreter
from .values import ScriptError, ScriptFunction, Value

LANGUAGE_VERSION = "1"

# Calls nest 256 deep and each one is several Python frames, so scripts run on a thread with a big stack.
# Windows refuses stacks of 256 MiB or more.
_STACK_SIZE = 255 * 1024 * 1024
_RECURSION_LIMIT = 30_000

T = TypeVar("T")


def run_deep(body: Callable[[], T]) -> T:
    """Runs `body` on a thread whose stack fits the deepest script, and returns its result or raises its error."""
    if sys.getrecursionlimit() < _RECURSION_LIMIT:
        sys.setrecursionlimit(_RECURSION_LIMIT)
    outcome: Dict[str, object] = {}

    def target() -> None:
        try:
            outcome["value"] = body()
        except BaseException as error:  # noqa: B036 - handed to the calling thread
            outcome["error"] = error

    previous = threading.stack_size()
    threading.stack_size(_STACK_SIZE)
    try:
        thread = threading.Thread(target=target, name="headroom-script", daemon=True)
        thread.start()
    finally:
        threading.stack_size(previous)
    thread.join()
    if "error" in outcome:
        raise outcome["error"]  # type: ignore[misc]
    return outcome["value"]  # type: ignore[return-value]


class Module:
    """A loaded module: its top-level bindings, readable and callable by name."""

    def __init__(self, file: str, lets: Dict[str, Element], env: Env) -> None:
        self.file = file
        self._lets = lets
        self._env = env

    @property
    def names(self) -> List[str]:
        return list(self._lets)

    def has(self, name: str) -> bool:
        return name in self._lets

    def get(self, name: str) -> Value:
        if name not in self._lets:
            raise KeyError(name)
        return self._env.lookup(name)[1]

    def call(self, name: str, args: Sequence[Value], context: Context) -> Value:
        """Calls a top-level function; errors are ScriptError, cancellation is Cancelled."""
        function = self.get(name)
        if not isinstance(function, ScriptFunction):
            raise ScriptError.script(f"{self.file}: {name} is not a function")
        at = self._lets[name]
        return run_deep(lambda: Interpreter(context).apply(function, list(args), Element(name, {}, at.file, at.line)))


class Engine:
    """Built-ins, registered host functions and preludes, shared by every module loaded with it."""

    def __init__(self, profile: Optional[str] = None) -> None:
        self.profile = profile
        self.functions: Dict[str, Builtin] = standard_library()
        self._builtin_env = Env(None, {})
        self._global_env = Env(self._builtin_env, {})
        self._loaded_module = False
        self._sealed = False

    def register(
        self,
        name: str,
        min_args: int,
        max_args: Optional[int],
        run: Optional[Implementation] = None,
        *,
        attributes: AbstractSet[str] = frozenset(),
        effectful: bool = False,
    ) -> None:
        """Adds a host function (SPEC §6.1). Effectful ones may leave `run` to each call's context."""
        if self._sealed:
            raise ValueError("register host functions before loading documents")
        if name in SPECIAL_FORMS or name in self.functions:
            raise ValueError(f"{name} is already defined")
        if run is None and not effectful:
            raise ValueError(f"pure host function {name} needs an implementation")
        self.functions[name] = Builtin(name, min_args, max_args, frozenset(attributes), effectful, run)

    @property
    def global_env(self) -> Env:
        return self._global_env

    @property
    def reserved(self) -> AbstractSet[str]:
        return set(SPECIAL_FORMS) | set(self.functions) | set(self._global_env.table)

    def _seal(self) -> None:
        if not self._sealed:
            self._sealed = True
            for name, builtin in self.functions.items():
                self._builtin_env.table[name] = ScriptFunction(name, builtin=builtin)

    def _parse(self, data: bytes, file: str) -> List[Element]:
        """Parses a module and runs the static checks; returns its <let> elements."""
        self._seal()
        root = parse_document(data, file)
        if root.name != "module":
            raise root.error("the root must be <module>")
        unknown = sorted(name for name in root.attributes if name not in ("lang", "profile"))
        if unknown:
            raise root.error(f"unknown attribute {unknown[0]} on <module>")
        lang = root.attributes.get("lang")
        if lang != LANGUAGE_VERSION:
            raise root.error(f"lang must be {LANGUAGE_VERSION}, not {lang or 'missing'}")
        profile = root.attributes.get("profile")
        if profile != self.profile:
            expected = f"profile {self.profile}" if self.profile else "no profile"
            raise root.error(f"this host runs modules with {expected}, not {profile or 'none'}")
        lets: List[Element] = []
        for node in root.children:
            if not isinstance(node, Element) or node.name != "let":
                raise root.error("<module> may only contain <let> elements")
            if "name" not in node.attributes:
                raise node.error("<let> needs a name")
            lets.append(node)
        validate_block(lets, self.reserved, self.functions)
        return lets

    def load_prelude(self, data: bytes, file: str) -> None:
        """Loads a module whose bindings join the global scope. Preludes come before every other module."""
        if self._loaded_module:
            raise ValueError("load preludes before modules")
        lets = self._parse(data, file)
        scope = run_deep(lambda: Interpreter(None).eval_bindings(lets, Env(self._global_env)))
        for element in lets:
            name = element.attributes["name"]
            self._global_env.table[name] = scope.lookup(name)[1]

    def load(self, data: bytes, file: str) -> Module:
        """Loads a module: checks it and evaluates its bindings, with effectful functions unavailable."""
        self._loaded_module = True
        lets = self._parse(data, file)
        env = run_deep(lambda: Interpreter(None).eval_bindings(lets, Env(self._global_env)))
        return Module(file, {element.attributes["name"]: element for element in lets}, env)

    def evaluate(self, block: Sequence[Node], context: Context) -> Value:
        """Checks and evaluates a block in a fresh scope inside the global scope (used by tests)."""
        self._seal()
        validate_block(block, self.reserved, self.functions)
        return run_deep(lambda: Interpreter(context).eval_block(block, Env(self._global_env)))
