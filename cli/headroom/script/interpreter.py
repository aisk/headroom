"""The evaluator (SPEC §3–4). One interpreter runs one evaluation: a module load or a fetch."""

from __future__ import annotations

from typing import TYPE_CHECKING, AbstractSet, Callable, Dict, List, Optional, Sequence

from .document import Element, Node
from .values import (
    Cancelled,
    ScriptError,
    ScriptFunction,
    ScriptMap,
    Value,
    is_number,
    parse_number,
    text_form,
    truthy,
    type_name,
)

if TYPE_CHECKING:
    from .context import Context

# Limits (SPEC §7).
MAX_DEPTH = 256
MAX_STEPS = 1_000_000
MAX_ITEMS = 1_000_000
MAX_SCALARS = 8_388_608


class Env:
    """A scope: a table (built-ins, prelude) or a single binding on top of a parent."""

    __slots__ = ("parent", "table")

    def __init__(self, parent: Optional[Env], table: Optional[Dict[str, Value]] = None) -> None:
        self.parent = parent
        self.table: Dict[str, Value] = table if table is not None else {}

    @staticmethod
    def bind(parent: Env, name: str, value: Value) -> Env:
        return Env(parent, {name: value})

    def lookup(self, name: str) -> tuple[bool, Value]:
        env: Optional[Env] = self
        while env is not None:
            if name in env.table:
                return True, env.table[name]
            env = env.parent
        return False, None


class Call:
    """The arguments of a built-in call, with typed accessors."""

    __slots__ = ("element", "args", "interpreter")

    def __init__(self, element: Element, args: List[Value], interpreter: Interpreter) -> None:
        self.element = element
        self.args = args
        self.interpreter = interpreter

    @property
    def attributes(self) -> Dict[str, str]:
        return self.element.attributes

    def flag(self, name: str) -> bool:
        value = self.attributes.get(name)
        if value is None or value == "false":
            return False
        if value == "true":
            return True
        raise ScriptError.script(f"{name} must be true or false, not {value}")

    def type_error(self, index: int, expected: str) -> ScriptError:
        return ScriptError.script(
            f"<{self.element.name}> argument {index + 1} must be a {expected}, not {type_name(self.args[index])}"
        )

    def string(self, index: int) -> str:
        value = self.args[index]
        if not isinstance(value, str):
            raise self.type_error(index, "string")
        return value

    def optional_string(self, index: int) -> Optional[str]:
        return None if self.args[index] is None else self.string(index)

    def number(self, index: int) -> float:
        value = self.args[index]
        if not is_number(value):
            raise self.type_error(index, "number")
        assert isinstance(value, float)
        return value

    def integer(self, index: int) -> int:
        value = self.number(index)
        if value != int(value) or abs(value) >= 1e15:
            raise self.type_error(index, "integer")
        return int(value)

    def list(self, index: int) -> List[Value]:
        value = self.args[index]
        if not isinstance(value, list):
            raise self.type_error(index, "list")
        return value

    def map(self, index: int) -> ScriptMap:
        value = self.args[index]
        if not isinstance(value, dict):
            raise self.type_error(index, "map")
        return value

    def function(self, index: int) -> ScriptFunction:
        value = self.args[index]
        if not isinstance(value, ScriptFunction):
            raise self.type_error(index, "fn")
        return value

    def call(self, function: ScriptFunction, arguments: List[Value]) -> Value:
        return self.interpreter.apply(function, arguments, self.element)


Implementation = Callable[[Call], Value]


class Builtin:
    """A built-in or host function (SPEC §6.1)."""

    __slots__ = ("name", "min_args", "max_args", "attributes", "effectful", "run")

    def __init__(
        self,
        name: str,
        min_args: int,
        max_args: Optional[int],
        attributes: AbstractSet[str],
        effectful: bool,
        run: Optional[Implementation],
    ) -> None:
        self.name = name
        self.min_args = min_args
        # None means any number.
        self.max_args = max_args
        self.attributes = attributes
        # Effectful functions are unavailable while modules load; each call may supply their implementation.
        self.effectful = effectful
        self.run = run


def check_size(value: Value) -> Value:
    """Rejects function results over the collection and string limits (SPEC §7)."""
    if isinstance(value, (list, dict)) and len(value) > MAX_ITEMS:
        kind = "list" if isinstance(value, list) else "map"
        raise ScriptError.script(f"a {kind} has more than {MAX_ITEMS} items")
    if isinstance(value, str) and len(value) > MAX_SCALARS:
        raise ScriptError.script(f"a string has more than {MAX_SCALARS} characters")
    return value


def check_items(count: int) -> None:
    """Checks a list's length before it is built."""
    if count > MAX_ITEMS:
        raise ScriptError.script(f"a list has more than {MAX_ITEMS} items")


def check_scalars(count: int) -> None:
    """Checks a string's length before it is built."""
    if count > MAX_SCALARS:
        raise ScriptError.script(f"a string has more than {MAX_SCALARS} characters")


def step(value: Value, key: str) -> Value:
    """One `<get path>` step: anything that does not resolve is null."""
    if isinstance(value, dict):
        return value.get(key)
    if isinstance(value, list):
        if not key or not all("0" <= char <= "9" for char in key):
            return None
        index = int(key)
        return value[index] if index < len(value) else None
    return None


class Interpreter:
    def __init__(self, context: Optional[Context]) -> None:
        # The call's context; None while a module loads.
        self.context = context
        self.depth = 0
        self.steps = 0
        # Inside <finally>, cancellation is not checked so cleanup can finish.
        self.finally_depth = 0

    def eval_block(self, nodes: Sequence[Node], env: Env) -> Value:
        result: Value = None
        for node in nodes:
            if isinstance(node, Element) and node.name == "let":
                env = self._bind(node, env)
                result = None
            else:
                result = self.eval(node, env)
        return result

    def eval_bindings(self, lets: Sequence[Element], env: Env) -> Env:
        """Evaluates `<let>` elements in order and returns the scope with all of them bound."""
        for element in lets:
            env = self._bind(element, env)
        return env

    def _bind(self, element: Element, env: Env) -> Env:
        name = element.attributes.get("name")
        if name is None:
            raise element.error("<let> needs a name")
        children = element.children
        # A single <fn> can see its own name, so it can call itself.
        if len(children) == 1 and isinstance(children[0], Element) and children[0].name == "fn":
            scope = Env.bind(env, name, None)
            scope.table[name] = self._closure(children[0], scope, name)
            return scope
        value = self._located(element, lambda: self.eval_block(children, env))
        return Env.bind(env, name, value)

    def eval(self, node: Node, env: Env) -> Value:
        if isinstance(node, str):
            return node
        return self._located(node, lambda: self._eval_element(node, env))

    @staticmethod
    def _located(element: Element, body: Callable[[], Value]) -> Value:
        """Adds the element's location to script errors raised below it that have none yet."""
        try:
            return body()
        except ScriptError as error:
            if error.kind == "script" and not error.located:
                raise ScriptError("script", f"{element.location}: {error.message}", located=True) from None
            raise
        except RecursionError:
            raise ScriptError("script", f"{element.location}: the script nests too deeply", located=True) from None

    def _check_limits(self) -> None:
        self.steps += 1
        if self.steps > MAX_STEPS:
            raise ScriptError.script(f"the evaluation took more than {MAX_STEPS} steps")
        if self.finally_depth == 0 and self.context is not None and self.context.is_cancelled():
            raise Cancelled()

    def _eval_element(self, element: Element, env: Env) -> Value:
        self._check_limits()
        children = element.children
        name = element.name

        if name == "s":
            return element.raw_text
        if name == "num":
            number = parse_number(element.raw_text)
            if number is None:
                raise ScriptError.script(f"not a number: {element.raw_text}")
            return number
        if name == "true":
            return True
        if name == "false":
            return False
        if name == "null":
            return None
        if name == "list":
            return [self.eval(child, env) for child in children]
        if name == "map":
            result: ScriptMap = {}
            for entry in element.element_children:
                if entry.name in result:
                    raise entry.error(f"duplicate key {entry.name}")
                result[entry.name] = self._located(entry, lambda: self.eval_block(entry.children, env))
            return result
        if name == "get":
            return self._get(element, env)
        if name == "let":
            raise ScriptError.script("<let> is only allowed in a block")
        if name == "do":
            return self.eval_block(children, env)
        if name == "fn":
            return self._closure(element, env, "fn")
        if name == "call":
            if not children:
                raise ScriptError.script("<call> needs a function")
            function = self.eval(children[0], env)
            if not isinstance(function, ScriptFunction):
                raise ScriptError.script("<call> needs a function as its first child")
            return self.apply(function, [self.eval(child, env) for child in children[1:]], element)
        if name == "if":
            if len(children) not in (2, 3):
                raise ScriptError.script("<if> needs two or three children")
            if truthy(self.eval(children[0], env)):
                return self.eval(children[1], env)
            return self.eval(children[2], env) if len(children) == 3 else None
        if name == "when":
            if not children:
                raise ScriptError.script("<when> needs a test")
            return self.eval_block(children[1:], env) if truthy(self.eval(children[0], env)) else None
        if name == "cond":
            for branch in element.element_children:
                if branch.name == "else":
                    return self._located(branch, lambda: self.eval_block(branch.children, env))
                if not branch.children:
                    raise branch.error("<case> needs a test")
                if truthy(self.eval(branch.children[0], env)):
                    return self._located(branch, lambda: self.eval_block(branch.children[1:], env))
            return None
        if name == "and":
            value: Value = True
            for child in children:
                value = self.eval(child, env)
                if not truthy(value):
                    return value
            return value
        if name == "or":
            value = None
            for child in children:
                value = self.eval(child, env)
                if truthy(value):
                    return value
            return value
        if name == "for":
            return self._eval_for(element, env)
        if name == "fail":
            message = "".join(text_form(self.eval(child, env)) for child in children)
            raise ScriptError(element.attributes.get("kind", "general"), message)
        if name == "raise":
            error = self.eval(children[0], env) if len(children) == 1 else None
            kind = error.get("kind") if isinstance(error, dict) else None
            text = error.get("message") if isinstance(error, dict) else None
            if not isinstance(kind, str) or not isinstance(text, str):
                raise ScriptError.script("<raise> needs a map with string kind and message")
            if kind == "script":
                raise ScriptError.script("a script cannot raise kind script")
            raise ScriptError(kind, text)
        if name == "try":
            return self._eval_try(element, env)
        return self._eval_call(element, env)

    def _get(self, element: Element, env: Env) -> Value:
        name = element.attributes.get("name")
        if name is None:
            raise ScriptError.script("<get> needs a name")
        found, value = env.lookup(name)
        if not found:
            raise ScriptError.script(f"unbound variable {name}")
        path = element.attributes.get("path")
        if path is not None:
            for key in path.split("."):
                value = step(value, key)
        return value

    @staticmethod
    def _closure(element: Element, env: Env, name: str) -> ScriptFunction:
        params = element.attributes.get("params", "").split(" ")
        params = [param for param in params if param]
        if len(set(params)) != len(params):
            raise element.error("duplicate parameter names")
        return ScriptFunction(name, params=params, body=element.children, env=env)

    def _eval_for(self, element: Element, env: Env) -> Value:
        name = element.attributes.get("name")
        if name is None:
            raise ScriptError.script("<for> needs a name")
        if not element.children:
            raise ScriptError.script("<for> needs a list")
        items = self.eval(element.children[0], env)
        if not isinstance(items, list):
            raise ScriptError.script("<for> needs a list as its first child")
        body = element.children[1:]
        index_name = element.attributes.get("index")
        results: List[Value] = []
        for index, item in enumerate(items):
            scope = Env.bind(env, name, item)
            if index_name is not None:
                scope = Env.bind(scope, index_name, float(index))
            result = self.eval_block(body, scope)
            if result is not None:
                results.append(result)
        return results

    def _eval_try(self, element: Element, env: Env) -> Value:
        body: List[Node] = []
        catch: Optional[Element] = None
        finally_: Optional[Element] = None
        for child in element.children:
            if isinstance(child, Element) and child.name in ("catch", "finally"):
                if child.name == "catch":
                    if catch is not None or finally_ is not None:
                        raise child.error("misplaced <catch>")
                    catch = child
                else:
                    if finally_ is not None:
                        raise child.error("misplaced <finally>")
                    finally_ = child
            else:
                if catch is not None or finally_ is not None:
                    raise element.error("<catch> and <finally> must come last")
                body.append(child)
        if catch is None and finally_ is None:
            raise ScriptError.script("<try> needs <catch> or <finally>")

        result: Value = None
        pending: Optional[BaseException] = None
        try:
            result = self.eval_block(body, env)
        except ScriptError as error:
            if catch is not None and error.kind != "script" and self._catches(catch, error.kind):
                handler = catch
                name = handler.attributes.get("name")
                scope = Env.bind(env, name, error.as_value()) if name is not None else env
                try:
                    result = self._located(handler, lambda: self.eval_block(handler.children, scope))
                except BaseException as nested:  # noqa: B036 - finally must run on cancellation too
                    pending = nested
            else:
                pending = error
        except BaseException as error:  # noqa: B036
            pending = error

        if finally_ is not None:
            cleanup = finally_
            self.finally_depth += 1
            try:
                self._located(cleanup, lambda: self.eval_block(cleanup.children, env))
            finally:
                self.finally_depth -= 1
        if pending is not None:
            raise pending
        return result

    @staticmethod
    def _catches(catch: Element, kind: str) -> bool:
        kinds = catch.attributes.get("kinds")
        return kinds is None or kind in kinds.split(" ")

    def _eval_call(self, element: Element, env: Env) -> Value:
        found, bound = env.lookup(element.name)
        if not found:
            raise ScriptError.script(f"unknown element <{element.name}>")
        if not isinstance(bound, ScriptFunction):
            raise ScriptError.script(f"<{element.name}> is a {type_name(bound)}, not a function")
        return self.apply(bound, [self.eval(child, env) for child in element.children], element)

    def apply(self, function: ScriptFunction, args: List[Value], element: Element) -> Value:
        self.depth += 1
        try:
            if self.depth > MAX_DEPTH:
                raise ScriptError.script(f"calls nest deeper than {MAX_DEPTH}")
            builtin = function.builtin
            if builtin is not None:
                if len(args) < builtin.min_args or (builtin.max_args is not None and len(args) > builtin.max_args):
                    if builtin.max_args == builtin.min_args:
                        expected = str(builtin.min_args)
                    else:
                        upper = "any" if builtin.max_args is None else str(builtin.max_args)
                        expected = f"{builtin.min_args}–{upper}"
                    raise ScriptError.script(f"<{builtin.name}> takes {expected} arguments, got {len(args)}")
                run = builtin.run
                if builtin.effectful:
                    if self.context is None:
                        raise ScriptError.script(f"<{builtin.name}> is not available while a module loads")
                    run = self.context.functions.get(builtin.name, run)
                if run is None:
                    raise ScriptError.script(f"<{builtin.name}> is not available")
                return check_size(run(Call(element, args, self)))

            if element.name == function.name and element.attributes:
                raise ScriptError.script("calls of user functions take no attributes")
            if len(args) != len(function.params):
                raise ScriptError.script(f"{function.name} takes {len(function.params)} arguments, got {len(args)}")
            scope = function.env
            assert scope is not None
            for param, arg in zip(function.params, args):
                scope = Env.bind(scope, param, arg)
            return self.eval_block(function.body, scope)
        finally:
            self.depth -= 1
