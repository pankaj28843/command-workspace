#!/usr/bin/env python3
"""Validate the app-owned guest command catalog and fallback closures."""

from __future__ import annotations

import argparse
import json
import stat
import sys
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]


class CheckError(RuntimeError):
    pass


def require(condition: bool, message: str) -> None:
    if not condition:
        raise CheckError(message)


def check(root: Path) -> None:
    library = root / "lib"
    sys.path.insert(0, str(library))
    from commandworkspace_tool_catalog import load_managed_request
    from commandworkspace_tool_releases import distributions, validate_release

    for command in ("youtube-dl", "uvx"):
        launcher = root / "bin" / command
        require(launcher.is_file(), f"missing launcher: {launcher}")
        require(
            stat.S_IMODE(launcher.stat().st_mode) & 0o111 != 0,
            f"launcher is not executable: {launcher}",
        )
    for filename in (
        "uvx-tool-runner.py",
        "youtube-dl.py",
        "commandworkspace_tool_catalog.py",
        "commandworkspace_tool_model.py",
        "commandworkspace_tool_releases.py",
        "commandworkspace_tool_state.py",
    ):
        require((library / filename).is_file(), f"missing managed-tool library: {filename}")

    catalog_path = root / "catalog/youtube-dl.json"
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    request = load_managed_request("youtube-dl", [], root=root)
    guest_fallback = Path(catalog["fallback"]["path"])
    mount_root = Path("/opt/commandworkspace")
    require(guest_fallback.is_relative_to(mount_root), "fallback path escapes app mount")
    fallback = root / guest_fallback.relative_to(mount_root)
    validate_release(
        fallback,
        request,
        expected_digest=catalog["fallback"]["payload_sha256"],
        require_manifest=False,
    )

    installed = {
        distribution.metadata["Name"].lower().replace("_", "-").replace(".", "-")
        for distribution in distributions(fallback)
    }
    expected = {artifact["package"] for artifact in catalog["fallback"]["artifacts"]}
    require(expected.issubset(installed), f"fallback closure is incomplete: {expected - installed}")

    closure = json.loads(
        (fallback / ".commandworkspace-fallback.json").read_text(encoding="utf-8")
    )
    require(closure == {"schema": 1, "artifacts": catalog["fallback"]["artifacts"]},
            "fallback closure record differs from the catalog")

    for path in root.rglob("*"):
        require(not path.is_symlink(), f"managed tools contain a symlink: {path}")
        require(path.name != "__pycache__" and path.suffix != ".pyc",
                f"managed tools contain Python bytecode: {path}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    args = parser.parse_args()
    try:
        check(args.root)
    except (CheckError, OSError, UnicodeError, ValueError, json.JSONDecodeError) as error:
        print(f"check-managed-guest-tools: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
