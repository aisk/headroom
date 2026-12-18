"""Runs the shared conformance tests in core/conformance (see its README)."""

from __future__ import annotations

import unittest
from pathlib import Path
from typing import Dict, List, Optional, Tuple, Union

from headroom.script import jsonvalue, timefmt
from headroom.script.document import Element, Node, parse_document, validate_block
from headroom.script.engine import Library, run_deep, snapshot
from headroom.script.host import Host
from headroom.script.interpreter import Env, Interpreter
from headroom.script.values import Probe, ScriptError, Value, equals, without_nulls

CORE = Path(__file__).resolve().parents[2] / "core"

Outcome = Union[Tuple[str, Value], Tuple[str, ScriptError]]


def _files(folder: Path) -> List[Path]:
    return sorted(path for path in folder.iterdir() if path.suffix == ".xml")


def _describe(value: Value) -> str:
    try:
        return jsonvalue.encode(value)
    except ScriptError:
        return repr(value)


class ConformanceTests(unittest.TestCase):
    library: Library

    @classmethod
    def setUpClass(cls) -> None:
        cls.library = Library.load((CORE / "prelude.xml").read_bytes())

    def _host(self, test: Element, probes: Dict[str, Probe]) -> Host:
        now = timefmt.parse_formatted(test.attributes.get("now", "2026-01-01T00:00:00Z"))
        zone = timefmt.zone_named(test.attributes.get("zone", "UTC"))
        assert now is not None and zone is not None, test.location
        return Host(probes, now=lambda: now, zone=zone)

    def _evaluate(self, block: List[Node], host: Host) -> Outcome:
        try:
            validate_block(block, self.library.reserved, self.library.builtins)
            value = run_deep(lambda: Interpreter(host).eval_block(block, Env(self.library.global_env)))
            return ("value", value)
        except ScriptError as error:
            return ("error", error)

    def _check(self, test: Element, outcome: Outcome) -> None:
        label = f"{test.location} {test.attributes.get('name', '')}"
        children = {child.name: child for child in test.element_children}
        if "expect" in children:
            kind, actual = outcome
            if kind == "error":
                self.fail(f"{label}: unexpected error {actual}")
            expected_kind, expected = self._evaluate(children["expect"].children, Host({}))
            if expected_kind == "error":
                self.fail(f"{label}: <expect> failed: {expected}")
            a, e = without_nulls(actual), without_nulls(expected)  # type: ignore[arg-type]
            if not equals(a, e):
                self.fail(f"{label}: expected {_describe(e)}, got {_describe(a)}")
        elif "error" in children:
            kind, actual = outcome
            if kind != "error":
                self.fail(f"{label}: expected an error, got {_describe(actual)}")  # type: ignore[arg-type]
            assert isinstance(actual, ScriptError)
            attributes = children["error"].attributes
            if "kind" in attributes and attributes["kind"] != actual.kind:
                self.fail(f"{label}: expected kind {attributes['kind']}, got {actual}")
            if "message" in attributes and attributes["message"] != actual.message:
                self.fail(f"{label}: expected message {attributes['message']}, got {actual.message}")
            if "contains" in attributes and attributes["contains"] not in actual.message:
                self.fail(f"{label}: expected message containing {attributes['contains']}, got {actual.message}")
        else:
            self.fail(f"{label}: needs <expect> or <error>")

    def test_language(self) -> None:
        count = 0
        for path in _files(CORE / "conformance"):
            root = parse_document(path.read_bytes(), path.name)
            self.assertEqual(root.name, "tests", path.name)
            for test in root.element_children:
                count += 1
                with self.subTest(f"{test.location} {test.attributes.get('name', '')}"):
                    run = next(child for child in test.element_children if child.name == "run")
                    self._check(test, self._evaluate(run.children, self._host(test, {})))
        self.assertGreater(count, 0)

    def test_providers(self) -> None:
        count = 0
        library = self.library
        for path in _files(CORE / "conformance" / "providers"):
            root = parse_document(path.read_bytes(), path.name)
            self.assertEqual(root.name, "provider-tests", path.name)
            script = f"{root.attributes['provider']}.xml"
            document = library.load_provider((CORE / "providers" / script).read_bytes(), script)
            for test in root.element_children:
                count += 1
                with self.subTest(f"{test.location} {test.attributes.get('name', '')}"):
                    probes: Dict[str, Probe] = {}
                    for probe in test.element_children:
                        if probe.name == "probe":
                            probes[probe.attributes["name"]] = self._fake_probe(probe)
                    host = self._host(test, probes)
                    outcome: Outcome
                    try:
                        value = document.evaluate(host)
                        snapshot(value, host.now())
                        outcome = ("value", value)
                    except ScriptError as error:
                        outcome = ("error", error)
                    self._check(test, outcome)
        self.assertGreater(count, 0)

    def _fake_probe(self, probe: Element) -> Probe:
        global_env = self.library.global_env

        def run() -> Optional[Value]:
            return Interpreter(None).eval_block(probe.children, global_env)

        return run


if __name__ == "__main__":
    unittest.main()
