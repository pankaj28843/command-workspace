#!/usr/bin/env python3
"""Focused tests for the repository-wide embedded OSS contract."""

from __future__ import annotations

import importlib.util
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "embedded_oss", ROOT / "scripts/validate-embedded-oss.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class EmbeddedOSSManifestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.manifest = json.loads(
            (ROOT / "docs/oss/embedded-sources.json").read_text(encoding="utf-8")
        )

    def test_checked_in_inventory_matches_repository_contract(self) -> None:
        self.assertEqual(
            MODULE.validate(
                self.manifest,
                ROOT,
                Path.home() / "Personal/Code/OSS",
                check_checkouts=False,
                check_artifacts=False,
            ),
            [],
        )

    def test_rootfs_checksum_is_required(self) -> None:
        manifest = json.loads(json.dumps(self.manifest))
        manifest["components"]["alpine-rootfs"]["sha256"] = "not-a-checksum"
        errors = MODULE.validate(
            manifest,
            ROOT,
            Path.home() / "Personal/Code/OSS",
            check_checkouts=False,
            check_artifacts=False,
        )
        self.assertTrue(any("sha256" in error for error in errors))

    def test_catalog_revision_cannot_drift_from_inventory(self) -> None:
        manifest = json.loads(json.dumps(self.manifest))
        manifest["components"]["ios-system"]["revision"] = "different"
        errors = MODULE.validate(
            manifest,
            ROOT,
            Path.home() / "Personal/Code/OSS",
            check_checkouts=False,
            check_artifacts=False,
        )
        self.assertTrue(any("revision disagrees" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
