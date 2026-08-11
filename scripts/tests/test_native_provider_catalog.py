#!/usr/bin/env python3
"""Focused contract tests for the declarative native-provider catalog."""

from __future__ import annotations

import importlib.util
import json
import plistlib
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "native_provider_catalog", ROOT / "scripts/validate-native-provider-catalog.py"
)
MODULE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(MODULE)


class NativeProviderCatalogTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.catalog = json.loads(
            (ROOT / "scripts/ios-system-native-catalog.json").read_text(encoding="utf-8")
        )
        with (ROOT / "CommandWorkspace/Runtime/Native/Resources/commandDictionary.plist").open("rb") as stream:
            cls.dictionary = plistlib.load(stream)
        cls.spec = (ROOT / "project.generated.yml").read_text(encoding="utf-8")

    def test_checked_in_catalog_matches_generated_dictionary_and_spec(self) -> None:
        self.assertEqual(
            MODULE.validate_catalog(self.catalog, self.dictionary, self.spec), []
        )

    def test_missing_provider_is_rejected(self) -> None:
        catalog = json.loads(json.dumps(self.catalog))
        del catalog["commandProviders"][catalog["commands"][0]]
        errors = MODULE.validate_catalog(catalog)
        self.assertTrue(any("without providers" in error for error in errors))

    def test_dictionary_cannot_point_at_a_different_framework(self) -> None:
        dictionary = json.loads(json.dumps(self.dictionary))
        dictionary["cat"][0] = "NativeIOSSystemCommandWrong.framework/Wrong"
        errors = MODULE.validate_catalog(self.catalog, dictionary=dictionary)
        self.assertTrue(any("cat" in error for error in errors))


if __name__ == "__main__":
    unittest.main()
