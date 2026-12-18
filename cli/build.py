#!/usr/bin/env python3
"""Builds the single-file `headroom` zipapp in cli/dist, with the provider scripts inside it.

Usage: python3 cli/build.py [--output PATH] [--version X.Y.Z]
"""

from __future__ import annotations

import argparse
import re
import shutil
import stat
import tempfile
import zipapp
from pathlib import Path
from typing import Optional

CLI = Path(__file__).resolve().parent
CORE = CLI.parent / "core"


def build(output: Path, version: Optional[str] = None) -> Path:
    with tempfile.TemporaryDirectory(prefix="headroom-build-") as staging:
        package = Path(staging) / "headroom"
        shutil.copytree(CLI / "headroom", package, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", "core"))
        # The scripts live once in core/; the archive gets a copy at headroom/core/.
        (package / "core" / "providers").mkdir(parents=True)
        shutil.copy2(CORE / "prelude.xml", package / "core" / "prelude.xml")
        for script in sorted((CORE / "providers").glob("*.xml")):
            shutil.copy2(script, package / "core" / "providers" / script.name)
        if version is not None:
            init = package / "__init__.py"
            text, count = re.subn(r'^__version__ = ".*"$', f'__version__ = "{version}"', init.read_text(encoding="utf-8"), flags=re.M)
            assert count == 1, "__version__ not found"
            init.write_text(text, encoding="utf-8")

        # zipapp's generated entry point ignores the return value, so the exit status would be lost.
        (Path(staging) / "__main__.py").write_text(
            "import sys\n\nfrom headroom.__main__ import main\n\nsys.exit(main())\n", encoding="utf-8"
        )
        output.parent.mkdir(parents=True, exist_ok=True)
        zipapp.create_archive(staging, target=output, interpreter="/usr/bin/env python3", compressed=True)
    output.chmod(output.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return output


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--output", type=Path, default=CLI / "dist" / "headroom")
    parser.add_argument("--version", help="the version the archive reports (default: the source's)")
    arguments = parser.parse_args()
    output = build(arguments.output, arguments.version)
    print(f"Built {output} ({output.stat().st_size // 1024} KB)")


if __name__ == "__main__":
    main()
