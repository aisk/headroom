"""Loading the provider scripts and running fetches.

The zipapp carries the prelude and the provider scripts inside the archive and reads them only from there
(PROFILE.md §1). Run from a source checkout, they come from the repository's core/headroom folder, or from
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
from .profile import Provider, Snapshot, UsageError, create_engine, fetch_snapshot, load_provider
from .script.context import Context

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
    folder = Path(override) if override else Path(__file__).resolve().parents[2] / "core" / "headroom"
    return lambda path: (folder / path).read_bytes()


def load_providers(ids: Optional[List[str]] = None) -> List[Provider]:
    """Loads the profile and the given providers (all by default). Errors are ScriptError or OSError."""
    read = _reader()
    engine = create_engine(read)
    return [load_provider(engine, read(f"providers/{id}.xml"), f"{id}.xml") for id in ids or PROVIDER_IDS]


def is_installed(provider: Provider) -> bool:
    return locate(provider.binary, provider.override_env) is not None


def fetch(provider: Provider, context: Context) -> Snapshot:
    """Runs one provider's fetch with a fresh probe session supplying the probes."""
    session = ProbeSession(context)
    context.functions.update(session.functions())
    try:
        return fetch_snapshot(provider, context)
    finally:
        session.close()


__all__ = ["PROVIDER_IDS", "Provider", "Snapshot", "UsageError", "fetch", "is_installed", "is_packaged", "load_providers"]
