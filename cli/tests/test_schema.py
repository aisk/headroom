"""Keeps lang/headroom-script.xsd in step with the interpreter, and checks the scripts against it."""

from __future__ import annotations

import shutil
import subprocess
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Dict, Set

from headroom.script.builtins import standard_library
from headroom.script.document import SPECIAL_FORMS

REPOSITORY = Path(__file__).resolve().parents[2]
SCHEMA = REPOSITORY / "lang" / "headroom-script.xsd"
XS = "{http://www.w3.org/2001/XMLSchema}"


def _declared() -> Dict[str, Set[str]]:
    """Each global element of the schema with the attributes it accepts."""
    root = ET.parse(SCHEMA).getroot()
    result: Dict[str, Set[str]] = {}
    for element in root.findall(f"{XS}element"):
        result[element.attrib["name"]] = {attribute.attrib["name"] for attribute in element.iter(f"{XS}attribute")}
    return result


class SchemaTests(unittest.TestCase):
    def test_declares_every_form_and_builtin(self) -> None:
        expected: Dict[str, Set[str]] = {name: set(attributes) for name, attributes in SPECIAL_FORMS.items()}
        expected.update({name: set(builtin.attributes) for name, builtin in standard_library().items()})
        expected.update({"module": {"lang", "profile"}, "catch": {"name", "kinds"}, "finally": set()})
        self.assertEqual(_declared(), expected)

    @unittest.skipIf(shutil.which("xmllint") is None, "xmllint is not installed")
    def test_scripts_validate(self) -> None:
        scripts = [REPOSITORY / "core" / "prelude.xml", *sorted((REPOSITORY / "core" / "providers").glob("*.xml"))]
        result = subprocess.run(
            ["xmllint", "--noout", "--schema", str(SCHEMA), *map(str, scripts)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
