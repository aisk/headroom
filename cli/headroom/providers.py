"""Loading the provider scripts and running fetches.

The zipapp carries the prelude and the provider scripts inside the archive and reads them only from there
(PROFILE.md §1). Run from a source checkout, they come from the repository's core folder, or from
HEADROOM_CORE_DIR when that is set.
"""

from __future__ import annotations

import os
import sys
import zipimport
from importlib.resources import files
from pathlib import Path
from typing import TYPE_CHECKING, List, Optional, Sequence

import headroom

from .probes.session import ProbeSession, locate
from .profile import Provider, Snapshot, UsageError, create_engine, fetch_snapshot, load_provider
from .script import Context

if TYPE_CHECKING:
    if sys.version_info >= (3, 11):
        from importlib.resources.abc import Traversable
    else:
        from importlib.abc import Traversable


def is_packaged() -> bool:
    """Whether this runs from the zipapp rather than from a source checkout."""
    spec = getattr(headroom, "__spec__", None)
    return isinstance(getattr(spec, "loader", None), zipimport.zipimporter)


class CoreFolder:
    """The prelude and provider scripts: inside the zipapp, or a folder laid out like the repository's core."""

    def __init__(self) -> None:
        self._root: Traversable
        if is_packaged():
            self._root = files("headroom") / "core"
        else:
            override = os.environ.get("HEADROOM_CORE_DIR", "").strip()
            self._root = Path(override) if override else Path(__file__).resolve().parents[2] / "core"

    def read(self, path: str) -> bytes:
        target = self._root
        for part in path.split("/"):
            target = target / part
        return target.read_bytes()

    def provider_ids(self) -> List[str]:
        """Every provider script's id, from the file names in providers/, in alphabetical order."""
        folder = self._root / "providers"
        return sorted(entry.name[: -len(".xml")] for entry in folder.iterdir() if entry.name.endswith(".xml"))


def load_providers(ids: Optional[Sequence[str]] = None, core: Optional[CoreFolder] = None) -> List[Provider]:
    """Loads the profile and the given providers (all by default). Errors are ScriptError or OSError."""
    core = core or CoreFolder()
    engine = create_engine(core.read)
    return [load_provider(engine, core.read(f"providers/{id}.xml"), f"{id}.xml") for id in ids or core.provider_ids()]


def is_installed(provider: Provider) -> bool:
    return locate(provider.binary, provider.override_env) is not None


def fetch(provider: Provider, context: Context, session: Optional[ProbeSession] = None) -> Snapshot:
    """Runs one provider's fetch with a probe session for that context (a fresh one by default)."""
    session = session or ProbeSession(context)
    context.functions.update(session.functions())
    try:
        return fetch_snapshot(provider, context)
    finally:
        session.close()


__all__ = ["CoreFolder", "Provider", "Snapshot", "UsageError", "fetch", "is_installed", "is_packaged", "load_providers"]
