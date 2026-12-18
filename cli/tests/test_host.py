"""Keeps the host's own tables (PROFILE.md §5, §9) in step with the profile and the provider scripts."""

from __future__ import annotations

import unittest

from headroom.probes.session import CLIS, ProbeSession, version_text
from headroom.profile import PROBE_NAMES
from headroom.providers import CoreFolder, load_providers
from headroom.script.context import Context


class HostTableTests(unittest.TestCase):
    def test_every_profile_probe_is_implemented(self) -> None:
        self.assertEqual(set(ProbeSession(Context()).functions()), set(PROBE_NAMES))

    def test_every_provider_has_a_host_entry(self) -> None:
        self.assertEqual(sorted(CLIS), CoreFolder().provider_ids())

    def test_scripts_agree_with_the_host_table(self) -> None:
        for provider in load_providers():
            with self.subTest(provider.id):
                cli = CLIS[provider.id]
                self.assertEqual(provider.binary, cli.binary)
                self.assertEqual(provider.override_env, cli.override_variable)
                # The host's version gate and the script's own check must use the same minimum.
                script_minimum = provider.module.get("min-version") if provider.module.has("min-version") else None
                host_minimum = version_text(cli.minimum) if cli.minimum is not None else None
                self.assertEqual(script_minimum, host_minimum)


if __name__ == "__main__":
    unittest.main()
