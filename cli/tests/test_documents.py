"""Host checks on documents that the conformance format cannot express (SPEC §1.1)."""

from __future__ import annotations

import unittest

from headroom.script.document import parse_document
from headroom.script.values import ScriptError


class DocumentTests(unittest.TestCase):
    def assert_rejected(self, data: bytes, fragment: str) -> None:
        with self.assertRaises(ScriptError) as caught:
            parse_document(data, "test.xml")
        self.assertIn(fragment, caught.exception.message)

    def test_nesting_is_limited(self) -> None:
        parse_document(b"<do>" * 64 + b"</do>" * 64, "test.xml")
        self.assert_rejected(b"<do>" * 65 + b"</do>" * 65, "nest more than 64")
        self.assert_rejected(b"<do>" * 200_000 + b"</do>" * 200_000, "nest more than 64")

    def test_documents_are_utf8(self) -> None:
        parse_document('\ufeff<?xml version="1.0" encoding="UTF-8"?><s>é</s>'.encode("utf-8"), "test.xml")
        self.assert_rejected('<?xml version="1.0" encoding="UTF-16"?><s/>'.encode("utf-16"), "UTF-8")
        self.assert_rejected(b'<?xml version="1.0" encoding="ISO-8859-1"?><s>\xe9</s>', "UTF-8")
        self.assert_rejected(b'<?xml version="1.0" encoding="latin1"?><s>a</s>', "UTF-8")


if __name__ == "__main__":
    unittest.main()
