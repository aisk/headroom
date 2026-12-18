"""Loading the provider scripts and running fetches.

The zipapp carries the prelude and the provider scripts inside the archive and reads them only from there
(SPEC §1.1). Run from a source checkout, they come from the repository's core/ folder, or from
HEADROOM_CORE_DIR when that is set.
"""

from __future__ import annotations

import os
import pkgutil
import zipimport
from pathlib import Path
from typing import Callable, List, Optional

import headroom

from .probes.session import ProbeSession, locate
from .script.engine import Library, ProviderDocument, Snapshot, UsageError
from .script.host import Host
from .script.values import ScriptError

PROVIDER_IDS = ("antigravity", "claude", "codex", "grok")


def is_packaged() -> bool:
    """Whether this runs from the zipapp rather than from a source checkout."""
    spec = getattr(headroom, "__spec__", None)
    return isinstance(getattr(spec, "loader", None), zipimport.zipimporter)


def _reader() -> Callable[[str], bytes]:
    if is_packaged():

        def read_packaged(path: str) -> bytes:
            data = pkgutil.get_data("headroom", f"core/{path}")
            if data is None:
                raise FileNotFoundError(path)
            return data

        return read_packaged

    override = os.environ.get("HEADROOM_CORE_DIR", "").strip()
    folder = Path(override) if override else Path(__file__).resolve().parents[2] / "core"
    return lambda path: (folder / path).read_bytes()


def load_providers(ids: Optional[List[str]] = None) -> List[ProviderDocument]:
    """Loads the library and the given providers (all by default). Errors are ScriptError or OSError."""
    read = _reader()
    library = Library.load(read("prelude.xml"))
    documents = []
    for provider_id in ids or PROVIDER_IDS:
        file = f"{provider_id}.xml"
        documents.append(library.load_provider(read(f"providers/{file}"), file))
    return documents


def is_installed(document: ProviderDocument) -> bool:
    return locate(document.binary, document.override_env) is not None


def fetch(document: ProviderDocument, host: Host) -> Snapshot:
    """Runs one provider's fetch with a fresh probe session."""
    session = ProbeSession(host)
    host.probes = session.probes()
    try:
        return document.fetch_snapshot(host)
    except ScriptError as error:  # not expected: fetch_snapshot converts script errors
        raise UsageError(error.message) from None
    finally:
        session.close()
