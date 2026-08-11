#!/usr/bin/env python3

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
RUNTIME_SOURCE = (
    ROOT
    / "CommandWorkspace"
    / "Runtime"
    / "Native"
    / "CommandWorkspaceEmbeddedPythonRuntime.m"
)
PROJECT_SPEC = ROOT / "project.yml"
PACKAGING_SCRIPT = ROOT / "scripts" / "install-embedded-python.sh"


class EmbeddedPythonRuntimeTests(unittest.TestCase):
    def test_runtime_bootstrap_does_not_load_cross_compile_configuration(self) -> None:
        source = RUNTIME_SOURCE.read_text(encoding="utf-8")
        implementation = source.index("@implementation CommandWorkspaceEmbeddedPythonRuntime")
        start = source.index("- (NSInteger)prepareOnQueue", implementation)
        end = source.index("- (BOOL)canExecute:", start)
        bootstrap = source[start:end]

        self.assertNotIn('@"platform-config/', bootstrap)
        self.assertIn('unsetenv("PYTHONPATH")', bootstrap)
        self.assertNotIn("_can_fork_exec", bootstrap)

    def test_build_uses_platform_aware_python_extension_packaging(self) -> None:
        project = PROJECT_SPEC.read_text(encoding="utf-8")
        packaging = PACKAGING_SCRIPT.read_text(encoding="utf-8")

        self.assertNotIn(".build/EmbeddedPython/python", project)
        self.assertIn("scripts/install-embedded-python.sh", project)
        self.assertIn('install_python "$python_xcframework"', packaging)
        self.assertIn("EXPANDED_CODE_SIGN_IDENTITY", packaging)


if __name__ == "__main__":
    unittest.main()
