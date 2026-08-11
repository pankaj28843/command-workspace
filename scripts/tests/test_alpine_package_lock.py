#!/usr/bin/env python3
"""Focused tests for the Alpine lock validator."""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "validate_alpine_package_lock", ROOT / "scripts/validate-alpine-package-lock.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class AlpinePackageLockTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.manifest = json.loads(
            (ROOT / "docs/oss/embedded-sources.json").read_text(encoding="utf-8")
        )

    def test_checked_in_lock_matches_manifest_and_rootfs(self) -> None:
        self.assertEqual(
            MODULE.validate(
                self.manifest,
                ROOT,
                ROOT / "CommandWorkspace/Runtime/Rootfs/Alpine-3.22.5-x86",
            ),
            [],
        )

    def test_lock_release_cannot_drift_from_manifest(self) -> None:
        manifest = json.loads(json.dumps(self.manifest))
        manifest["components"]["alpine-rootfs"]["version"] = "3.22.4"
        errors = MODULE.validate(manifest, ROOT, None)
        self.assertTrue(any("release disagrees" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
