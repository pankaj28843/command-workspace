#!/usr/bin/env python3
"""Focused tests for the generated Alpine package inventory."""

from __future__ import annotations

import importlib.util
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "alpine_package_inventory", ROOT / "scripts/alpine_package_inventory.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class AlpinePackageRecordTests(unittest.TestCase):
    def test_records_scalar_apk_fields_and_sorts_packages(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            data = root / "data"
            (data / "etc/apk").mkdir(parents=True)
            (data / "lib/apk/db").mkdir(parents=True)
            (data / "etc/alpine-release").write_text("3.22.5\n", encoding="utf-8")
            (data / "etc/apk/repositories").write_text(
                "https://example.invalid/main\n", encoding="utf-8"
            )
            (data / "lib/apk/db/installed").write_text(
                "P:zeta\nV:2\nA:x86\nS:20\nI:30\n"
                "T:Zed\nU:https://example.invalid/zeta\nL:MIT\n"
                "o:zeta\nm:Maintainer\nt:123\nC:Q1checksum-zeta=\nc:abc\n\n"
                "P:alpha\nV:1\nA:x86\nS:10\nI:15\n"
                "T:Alf\nU:https://example.invalid/alpha\nL:BSD-2-Clause\n"
                "o:alpha\nm:Maintainer\nt:124\nC:Q1checksum-alpha=\nc:def\n",
                encoding="utf-8",
            )

            result = MODULE.record(root)

        self.assertEqual(result["release"], "3.22.5")
        self.assertEqual(result["architecture"], "x86")
        self.assertEqual(result["repositories"], ["https://example.invalid/main"])
        self.assertEqual([package["name"] for package in result["packages"]], ["alpha", "zeta"])
        self.assertEqual(result["packages"][0]["installedBytes"], 15)
        self.assertEqual(result["schemaVersion"], 2)
        self.assertEqual(result["packages"][1]["apkChecksum"], "Q1checksum-zeta=")
        self.assertEqual(result["packages"][1]["repositoryCommit"], "abc")

    def test_rejects_mixed_architectures(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            data = root / "data"
            (data / "etc").mkdir(parents=True)
            (data / "lib/apk/db").mkdir(parents=True)
            (data / "etc/alpine-release").write_text("3.22.5\n", encoding="utf-8")
            (data / "lib/apk/db/installed").write_text(
                "P:one\nV:1\nA:x86\n\nP:two\nV:1\nA:aarch64\n",
                encoding="utf-8",
            )

            with self.assertRaises(ValueError):
                MODULE.record(root)


if __name__ == "__main__":
    unittest.main()
