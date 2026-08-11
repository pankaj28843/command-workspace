#!/usr/bin/env python3
"""Build one complete, verified pure-Python managed-tool fallback."""

from __future__ import annotations

import argparse
import hashlib
import importlib.metadata
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import uuid
import zipfile
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
BOOTSTRAP_PATH = REPO_ROOT / "scripts/pypi-tool-bootstrap.py"
STATE_LIB = REPO_ROOT / "CommandWorkspace/Resources/ManagedGuestTools/lib"
PYPI_ROOT = "https://pypi.org/pypi"

sys.path.insert(0, str(STATE_LIB))
from commandworkspace_tool_state import payload_digest  # noqa: E402


class FallbackBuildError(RuntimeError):
    pass


def load_bootstrap_module():
    spec = importlib.util.spec_from_file_location("commandworkspace_pypi_bootstrap", BOOTSTRAP_PATH)
    if spec is None or spec.loader is None:
        raise FallbackBuildError(f"cannot load {BOOTSTRAP_PATH}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def artifact_record(package: str, version: str, filename: str) -> dict:
    package_path = urllib.parse.quote(package, safe="")
    version_path = urllib.parse.quote(version, safe="")
    with urllib.request.urlopen(f"{PYPI_ROOT}/{package_path}/{version_path}/json") as response:
        metadata = json.load(response)
    matches = [item for item in metadata.get("urls", []) if item.get("filename") == filename]
    if len(matches) != 1 or matches[0].get("packagetype") != "bdist_wheel":
        raise FallbackBuildError(f"PyPI does not expose exactly one wheel named {filename}")
    return matches[0]


def download_verified(artifact: dict, destination: Path) -> None:
    selected = artifact_record(
        package=artifact["package"],
        version=artifact["version"],
        filename=artifact["filename"],
    )
    index_digest = selected.get("digests", {}).get("sha256")
    if index_digest != artifact["sha256"]:
        raise FallbackBuildError(
            f"catalog digest for {artifact['filename']} differs from the PyPI index"
        )
    with urllib.request.urlopen(selected["url"]) as source, destination.open("wb") as target:
        shutil.copyfileobj(source, target)
    actual = hashlib.sha256(destination.read_bytes()).hexdigest()
    if actual != artifact["sha256"]:
        raise FallbackBuildError(
            f"downloaded digest for {artifact['filename']} is {actual}, expected {artifact['sha256']}"
        )


def installed_distributions(root: Path) -> set[str]:
    canonical = lambda value: value.lower().replace("_", "-").replace(".", "-")
    return {
        canonical(distribution.metadata.get("Name", ""))
        for distribution in importlib.metadata.distributions(path=[str(root)])
    }


def write_catalog(path: Path, record: dict) -> None:
    descriptor, temporary_name = tempfile.mkstemp(prefix=".catalog-", dir=path.parent)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as destination:
            json.dump(record, destination, indent=2)
            destination.write("\n")
            destination.flush()
            os.fsync(destination.fileno())
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def replace_directory(stage: Path, destination: Path) -> None:
    backup = destination.parent / f".previous-{destination.name}-{uuid.uuid4().hex}"
    had_destination = destination.exists()
    if had_destination:
        os.replace(destination, backup)
    try:
        os.replace(stage, destination)
    except Exception:
        if had_destination and backup.exists() and not destination.exists():
            os.replace(backup, destination)
        raise
    if backup.exists():
        shutil.rmtree(backup)


def build(catalog_path: Path, output: Path) -> str:
    catalog = json.loads(catalog_path.read_text(encoding="utf-8"))
    fallback = catalog.get("fallback")
    artifacts = fallback.get("artifacts") if isinstance(fallback, dict) else None
    if not isinstance(artifacts, list) or not artifacts:
        raise FallbackBuildError("catalog fallback has no artifacts")
    for artifact in artifacts:
        if not isinstance(artifact, dict) or set(artifact) != {
            "package",
            "version",
            "filename",
            "sha256",
        }:
            raise FallbackBuildError("catalog fallback artifact is malformed")

    output.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=f".{output.name}-staging-", dir=output.parent))
    downloads = Path(tempfile.mkdtemp(prefix="commandworkspace-fallback-wheels-"))
    bootstrap = load_bootstrap_module()
    try:
        for artifact in artifacts:
            wheel = downloads / artifact["filename"]
            download_verified(artifact, wheel)
            with zipfile.ZipFile(wheel) as archive:
                bootstrap.extract_python_wheel(archive, stage)

        closure = {
            "schema": 1,
            "artifacts": artifacts,
        }
        (stage / ".commandworkspace-fallback.json").write_text(
            json.dumps(closure, sort_keys=True, separators=(",", ":")) + "\n",
            encoding="utf-8",
        )
        expected = {artifact["package"].lower().replace("_", "-") for artifact in artifacts}
        missing = expected - installed_distributions(stage)
        if missing:
            raise FallbackBuildError(
                f"fallback is missing installed distributions: {', '.join(sorted(missing))}"
            )

        digest = payload_digest(stage)
        replace_directory(stage, output)
        stage = None
        fallback["payload_sha256"] = digest
        write_catalog(catalog_path, catalog)
        return digest
    finally:
        if stage is not None and stage.exists():
            shutil.rmtree(stage)
        if downloads.exists():
            shutil.rmtree(downloads)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--catalog", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        digest = build(args.catalog, args.output)
    except (
        FallbackBuildError,
        OSError,
        UnicodeError,
        json.JSONDecodeError,
        urllib.error.URLError,
        zipfile.BadZipFile,
    ) as error:
        print(f"build-managed-tool-fallback: {error}", file=sys.stderr)
        return 2
    print(digest)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
