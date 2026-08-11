#!/usr/bin/env python3
"""Focused tests for the PaperKite-backed VLC playback adapter."""

from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "vlc_simulator_playback", ROOT / "scripts/prove-vlc-simulator-playback.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class PaperKiteRemoteTests(unittest.TestCase):
    def test_supported_git_transport_forms_resolve_to_paperkite(self) -> None:
        self.assertTrue(
            MODULE.is_paperkite_remote(
                "ssh://git@github.com/pankaj28843/paperkite.git"
            )
        )
        self.assertTrue(
            MODULE.is_paperkite_remote("git@github.com:pankaj28843/paperkite.git")
        )
        self.assertTrue(
            MODULE.is_paperkite_remote("https://github.com/pankaj28843/paperkite")
        )

    def test_repository_name_without_matching_owner_is_rejected(self) -> None:
        self.assertFalse(
            MODULE.is_paperkite_remote("https://github.com/example/paperkite.git")
        )


if __name__ == "__main__":
    unittest.main()
