"""Runs the shared conformance tests: core/lang/conformance and core/headroom/conformance (see their READMEs)."""

from __future__ import annotations

import unittest
from pathlib import Path
from typing import Callable, Dict, List, Tuple, Union

from headroom.profile import create_engine, load_provider, snapshot
from headroom.script import jsonvalue, timefmt
from headroom.script.context import Context
from headroom.script.document import Element, Node, parse_document
from headroom.script.engine import Engine
from headroom.script.interpreter import Call, Implementation, Interpreter
from headroom.script.values import ScriptError, ScriptFunction, Value, equals, without_nulls

CORE = Path(__file__).resolve().parents[2] / "core"
LANG = CORE / "lang" / "conformance"
HEADROOM = CORE / "headroom"

Outcome = Union[Tuple[str, Value], Tuple[str, ScriptError]]


def _files(folder: Path) -> List[Path]:
    return sorted(path for path in folder.iterdir() if path.suffix == ".xml")


def _describe(value: Value) -> str:
    try:
        return jsonvalue.encode(value)
    except ScriptError:
        return repr(value)


def _context(test: Element, functions: Dict[str, Implementation]) -> Context:
    now = timefmt.parse_formatted(test.attributes.get("now", "2026-01-01T00:00:00Z"))
    zone = timefmt.zone_named(test.attributes.get("zone", "UTC"))
    assert now is not None and zone is not None, test.location
    return Context(functions, now=lambda: now, zone=zone)


def _outcome(body: Callable[[], Value]) -> Outcome:
    try:
        return ("value", body())
    except ScriptError as error:
        return ("error", error)


class Runner:
    def __init__(self, case: unittest.TestCase, engine: Engine) -> None:
        self.case = case
        self.engine = engine

    def check(self, test: Element, outcome: Outcome) -> None:
        case = self.case
        label = f"{test.location} {test.attributes.get('name', '')}"
        children = {child.name: child for child in test.element_children}
        kind, actual = outcome
        if "expect" in children:
            if kind == "error":
                case.fail(f"{label}: unexpected error {actual}")
            expect: List[Node] = children["expect"].children
            expected_kind, expected = _outcome(lambda: self.engine.evaluate(expect, Context()))
            if expected_kind == "error":
                case.fail(f"{label}: <expect> failed: {expected}")
            a, e = without_nulls(actual), without_nulls(expected)  # type: ignore[arg-type]
            if not equals(a, e):
                case.fail(f"{label}: expected {_describe(e)}, got {_describe(a)}")
        elif "error" in children:
            if kind != "error":
                case.fail(f"{label}: expected an error, got {_describe(actual)}")  # type: ignore[arg-type]
            assert isinstance(actual, ScriptError)
            attributes = children["error"].attributes
            if "kind" in attributes and attributes["kind"] != actual.kind:
                case.fail(f"{label}: expected kind {attributes['kind']}, got {actual}")
            if "message" in attributes and attributes["message"] != actual.message:
                case.fail(f"{label}: expected message {attributes['message']}, got {actual.message}")
            if "contains" in attributes and attributes["contains"] not in actual.message:
                case.fail(f"{label}: expected message containing {attributes['contains']}, got {actual.message}")
        else:
            case.fail(f"{label}: needs <expect> or <error>")

    def run_tests(self, root: Element) -> int:
        """Expression tests: <tests> with <run> blocks."""
        for test in root.element_children:
            with self.case.subTest(f"{test.location} {test.attributes.get('name', '')}"):
                run = next(child for child in test.element_children if child.name == "run")
                context = _context(test, {})
                self.check(test, _outcome(lambda: self.engine.evaluate(run.children, context)))
        return len(root.element_children)

    def stub(self, stub: Element) -> Implementation:
        """A <stub>: a function evaluated in the global scope when the host function is called."""
        params = [param for param in stub.attributes.get("params", "").split(" ") if param]
        function = ScriptFunction(stub.attributes["name"], params=params, body=stub.children, env=self.engine.global_env)

        def run(call: Call) -> Value:
            return Interpreter(None).apply(function, call.args, call.element)

        return run


class ConformanceTests(unittest.TestCase):
    def test_language(self) -> None:
        engine = Engine()
        engine.register("effect", 0, 0, effectful=True)
        runner = Runner(self, engine)
        count = 0
        for path in _files(LANG):
            root = parse_document(path.read_bytes(), path.name)
            self.assertEqual(root.name, "tests", path.name)
            count += runner.run_tests(root)
        self.assertGreater(count, 0)

    def test_headroom_profile(self) -> None:
        engine = create_engine(lambda path: (HEADROOM / path).read_bytes())
        runner = Runner(self, engine)
        count = 0
        for path in _files(HEADROOM / "conformance"):
            root = parse_document(path.read_bytes(), path.name)
            if root.name == "tests":
                count += runner.run_tests(root)
                continue
            self.assertEqual(root.name, "module-tests", path.name)
            self.assertEqual(root.attributes.get("entry"), "fetch", path.name)
            file = f"{root.attributes['module']}.xml"
            provider = load_provider(engine, (HEADROOM / "providers" / file).read_bytes(), file)
            for test in root.element_children:
                count += 1
                with self.subTest(f"{test.location} {test.attributes.get('name', '')}"):
                    stubs = {
                        stub.attributes["name"]: runner.stub(stub) for stub in test.element_children if stub.name == "stub"
                    }
                    context = _context(test, stubs)

                    def call() -> Value:
                        value = provider.module.call("fetch", [], context)
                        snapshot(value, context.now())  # PROFILE.md §3 checks
                        return value

                    runner.check(test, _outcome(call))
        self.assertGreater(count, 0)


if __name__ == "__main__":
    unittest.main()
