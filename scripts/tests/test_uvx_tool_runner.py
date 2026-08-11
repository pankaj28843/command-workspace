import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True


REPO_ROOT = Path(__file__).resolve().parents[2]
MANAGED_ROOT = REPO_ROOT / "CommandWorkspace/Resources/ManagedGuestTools"
RUNNER_PATH = MANAGED_ROOT / "lib/uvx-tool-runner.py"


def load_runner():
    sys.path.insert(0, str(RUNNER_PATH.parent))
    spec = importlib.util.spec_from_file_location("commandworkspace_uvx_tool_runner", RUNNER_PATH)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


class UVXToolRunnerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.runner = load_runner()

    def test_script_request_keeps_generic_package_and_command_boundaries(self):
        request = self.runner.parse_request([
            "--refresh",
            "--from",
            "yt-dlp",
            "--with",
            "yt-dlp-ejs",
            "--with",
            "charset-normalizer",
            "--script",
            "/opt/commandworkspace/lib/youtube-dl.py",
            "youtube-dl",
            "https://example.invalid/video",
        ])

        self.assertTrue(request.refresh)
        self.assertEqual(request.package_spec, "yt-dlp")
        self.assertEqual(request.command, "youtube-dl")
        self.assertEqual(request.script, "/opt/commandworkspace/lib/youtube-dl.py")
        self.assertEqual(request.extras, ("yt-dlp-ejs", "charset-normalizer"))
        self.assertEqual(request.command_args, ("https://example.invalid/video",))

    def test_option_looking_requirements_are_rejected(self):
        with self.assertRaises(self.runner.ToolRunnerError):
            self.runner.parse_request(["--from", "--target", "youtube-dl"])

    def test_local_wheel_request_uses_its_distribution_field(self):
        request = self.runner.parse_request([
            "--from",
            "/opt/proof/commandworkspace_proof-0.1.0-py3-none-any.whl",
            "commandworkspace-proof",
        ])

        self.assertEqual(request.package_name, "commandworkspace_proof")

    def test_malformed_activation_state_is_treated_as_unavailable(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "activation.json").write_bytes(b"{not-json")

            self.assertEqual(
                self.runner.read_activation(root),
                self.runner.Activation(active=None, previous=None),
            )

    def test_payload_digest_changes_when_a_dependency_changes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            package = root / "dependency"
            package.mkdir()
            module = package / "__init__.py"
            module.write_text("VERSION = 1\n", encoding="utf-8")
            first = self.runner.payload_digest(root)
            module.write_text("VERSION = 2\n", encoding="utf-8")

            self.assertNotEqual(first, self.runner.payload_digest(root))

    def test_install_uses_wheels_and_retains_the_previous_generation(self):
        with tempfile.TemporaryDirectory() as temporary:
            cache = Path(temporary)
            request = self.runner.ToolRequest(
                package_spec="yt-dlp",
                package_name="yt-dlp",
                command="youtube-dl",
                command_args=(),
                extras=("yt-dlp-ejs", "charset-normalizer"),
                refresh=True,
                script="/opt/commandworkspace/lib/youtube-dl.py",
                import_name="yt_dlp",
                managed_id="youtube-dl",
            )
            captured: list[list[str]] = []

            def fake_pip(version: str):
                def run(arguments: list[str]) -> int:
                    captured.append(arguments)
                    target = Path(arguments[arguments.index("--target") + 1])
                    (target / "yt_dlp").mkdir()
                    (target / "yt_dlp/__init__.py").write_text(
                        f"VERSION = {version!r}\n", encoding="utf-8"
                    )
                    for name in ("yt-dlp", "yt-dlp-ejs", "charset-normalizer"):
                        metadata = target / f"{name.replace('-', '_')}-{version}.dist-info"
                        metadata.mkdir()
                        (metadata / "METADATA").write_text(
                            f"Metadata-Version: 2.1\nName: {name}\nVersion: {version}\n",
                            encoding="utf-8",
                        )
                    return 0

                return run

            first = self.runner.install(request, cache, pip_main=fake_pip("1"))
            second = self.runner.install(request, cache, pip_main=fake_pip("2"))
            activation = self.runner.read_activation(cache / "youtube-dl")

            self.assertEqual(activation.active, second.name)
            self.assertEqual(activation.previous, first.name)
            self.assertNotEqual(first.name, second.name)
            for arguments in captured:
                self.assertIn("--isolated", arguments)
                self.assertIn("--only-binary=:all:", arguments)
                terminator = arguments.index("--")
                self.assertEqual(
                    arguments[terminator + 1 :],
                    ["yt-dlp", "yt-dlp-ejs", "charset-normalizer"],
                )

    def test_failed_refresh_runs_the_immutable_verified_fallback(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            fallback = MANAGED_ROOT / "python-tools/yt-dlp/versions/2026.7.4"
            request = self.runner.ToolRequest(
                package_spec="yt-dlp",
                package_name="yt-dlp",
                command="youtube-dl",
                command_args=(),
                extras=("yt-dlp-ejs", "charset-normalizer"),
                refresh=True,
                script="/opt/commandworkspace/lib/youtube-dl.py",
                import_name="yt_dlp",
                managed_id="youtube-dl",
                fallback_root=str(fallback),
                fallback_digest=self.runner.payload_digest(fallback),
            )

            with mock.patch.dict(os.environ, {"HOME": str(home)}, clear=False), mock.patch.object(
                self.runner, "install", side_effect=self.runner.ToolRunnerError("offline")
            ), mock.patch.object(
                self.runner, "run_python_tool", return_value=9
            ) as run_python_tool:
                result = self.runner.run(request)

            self.assertEqual(result, 9)
            run_python_tool.assert_called_once_with(fallback, request)

    def test_broken_active_execution_rolls_back_to_the_fallback(self):
        with tempfile.TemporaryDirectory() as temporary:
            home = Path(temporary)
            fallback = MANAGED_ROOT / "python-tools/yt-dlp/versions/2026.7.4"
            request = self.runner.ToolRequest(
                package_spec="yt-dlp",
                package_name="yt-dlp",
                command="youtube-dl",
                command_args=(),
                extras=("yt-dlp-ejs", "charset-normalizer"),
                refresh=False,
                script="/opt/commandworkspace/lib/youtube-dl.py",
                import_name="yt_dlp",
                managed_id="youtube-dl",
                fallback_root=str(fallback),
                fallback_digest=self.runner.payload_digest(fallback),
            )
            tool_root = home / ".cache/commandworkspace/managed-tools/youtube-dl"
            active_id = "a" * 64
            active = tool_root / "releases" / active_id
            active.mkdir(parents=True)
            self.runner.write_activation(
                tool_root,
                self.runner.Activation(active=active_id, previous=None),
            )

            with mock.patch.dict(os.environ, {"HOME": str(home)}, clear=False), mock.patch.object(
                self.runner, "validate_release", return_value=active_id
            ), mock.patch.object(
                self.runner,
                "run_python_tool",
                side_effect=[self.runner.ToolRunnerError("broken import"), 7],
            ) as run_python_tool:
                result = self.runner.run(request)

            self.assertEqual(result, 7)
            self.assertEqual(
                [call.args[0] for call in run_python_tool.call_args_list],
                [active, fallback],
            )

    def test_active_release_rejects_symlinked_state(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "tool"
            outside = Path(temporary) / "outside"
            outside.mkdir()
            (root / "versions").mkdir(parents=True)
            (root / "versions/2026.7.4").symlink_to(outside, target_is_directory=True)
            (root / "current-version").write_text("2026.7.4\n", encoding="utf-8")

            self.assertIsNone(self.runner.read_active(root))

    def test_default_fallback_prefers_the_read_only_app_mount(self):
        with mock.patch.dict(os.environ, {}, clear=True):
            roots = self.runner.bundled_roots()

        self.assertEqual(roots[0], Path("/opt/commandworkspace/python-tools"))

    def test_app_resource_owns_the_immutable_youtube_dl_launcher(self):
        launcher = (MANAGED_ROOT / "bin/youtube-dl").read_text(encoding="utf-8")
        uvx_launcher = (MANAGED_ROOT / "bin/uvx").read_text(encoding="utf-8")
        catalog = json.loads(
            (MANAGED_ROOT / "catalog/youtube-dl.json").read_text(encoding="utf-8")
        )
        runtime = (
            REPO_ROOT / "CommandWorkspace/Runtime/Native/CommandWorkspaceNativeRuntime.m"
        ).read_text(encoding="utf-8")

        self.assertIn("/opt/commandworkspace", runtime)
        self.assertIn("MS_READONLY_", runtime)
        self.assertIn("MS_LOCKED_", runtime)
        self.assertIn("/usr/bin/python3 -I -B", launcher)
        self.assertIn("--managed youtube-dl --", launcher)
        self.assertNotIn("--from", launcher)
        self.assertIn("CW_UVX_REFRESH=1", uvx_launcher)
        self.assertIn("/usr/bin/python3 -I -B", uvx_launcher)
        self.assertEqual(catalog["id"], "youtube-dl")
        self.assertEqual(catalog["distribution"], "yt-dlp")
        self.assertEqual(catalog["import"], "yt_dlp")
        self.assertEqual(catalog["with"], ["yt-dlp-ejs", "charset-normalizer"])
        artifacts = catalog["fallback"]["artifacts"]
        self.assertEqual(
            {artifact["package"] for artifact in artifacts},
            {"yt-dlp", "yt-dlp-ejs", "charset-normalizer"},
        )
        fallback = MANAGED_ROOT / "python-tools/yt-dlp/versions/2026.7.4"
        installed = {
            self.runner.canonical_name(distribution.metadata["Name"])
            for distribution in self.runner.distributions(fallback)
        }
        self.assertTrue(
            {"yt-dlp", "yt-dlp-ejs", "charset-normalizer"}.issubset(installed)
        )
        self.assertEqual(
            self.runner.payload_digest(fallback),
            catalog["fallback"]["payload_sha256"],
        )


if __name__ == "__main__":
    unittest.main()
