#!/usr/bin/env python3
"""Validate the repository's embedded OSS inventory and its local contracts."""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path


HEX_SHA256 = re.compile(r"^[0-9a-f]{64}$")


def load_manifest(path: Path) -> dict:
    with path.open(encoding="utf-8") as stream:
        value = json.load(stream)
    if not isinstance(value, dict):
        raise ValueError("manifest root must be an object")
    return value


def git_revision(checkout: Path) -> str | None:
    result = subprocess.run(
        ["git", "-C", str(checkout), "rev-parse", "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    return result.stdout.strip()


def make_targets(makefile: Path) -> set[str]:
    targets: set[str] = set()
    for line in makefile.read_text(encoding="utf-8").splitlines():
        if not line or line[0].isspace() or ":" not in line:
            continue
        left = line.split(":", 1)[0]
        for target in left.split():
            if target and not target.startswith("."):
                targets.add(target)
    return targets


def validate(
    manifest: dict,
    repository_root: Path,
    oss_root: Path,
    check_checkouts: bool,
    check_artifacts: bool,
) -> list[str]:
    errors: list[str] = []
    if manifest.get("schemaVersion") != 1:
        errors.append("schemaVersion must be 1")
    if manifest.get("ossRootEnvironment") != "OSS_ROOT":
        errors.append("ossRootEnvironment must be OSS_ROOT")

    components = manifest.get("components")
    if not isinstance(components, dict) or not components:
        return errors + ["components must be a non-empty object"]

    available_targets = make_targets(repository_root / "Makefile")
    known_kinds = {
        "vendored-folder-whitelist",
        "embedded-build-artifact",
        "rootfs-artifact",
        "package-artifact",
    }

    for name, component in components.items():
        prefix = f"components.{name}"
        if not isinstance(component, dict):
            errors.append(f"{prefix} must be an object")
            continue

        kind = component.get("kind")
        if kind not in known_kinds:
            errors.append(f"{prefix}.kind is unsupported: {kind!r}")

        if not component.get("repository") and not component.get("upstream"):
            errors.append(f"{prefix} needs repository or upstream")

        revision = component.get("revision")
        checkout_name = component.get("checkout")
        checkout: Path | None = None
        if checkout_name is not None:
            if not isinstance(checkout_name, str) or not checkout_name or Path(checkout_name).is_absolute():
                errors.append(f"{prefix}.checkout must be a relative checkout name")
            else:
                checkout = oss_root / checkout_name
                if not isinstance(revision, str) or not revision:
                    errors.append(f"{prefix}.revision is required for a checkout")
                if check_checkouts:
                    if not (checkout / ".git").exists():
                        errors.append(f"{prefix} checkout is missing: {checkout}")
                    else:
                        actual = git_revision(checkout)
                        if actual != revision:
                            errors.append(
                                f"{prefix} checkout is {actual or 'unreadable'}, expected {revision}"
                            )

                license_files = component.get("licenseFiles", [])
                if not isinstance(license_files, list) or not license_files:
                    errors.append(f"{prefix}.licenseFiles must list at least one file")
                elif checkout.exists():
                    for license_file in license_files:
                        license_path = checkout / str(license_file)
                        if not license_path.is_file():
                            errors.append(f"{prefix} license file is missing: {license_path}")

        vendor_path = component.get("vendorPath")
        if vendor_path is not None:
            path = repository_root / str(vendor_path)
            if not path.is_dir():
                errors.append(f"{prefix}.vendorPath is missing: {path}")
            if not (path / "PROVENANCE.md").is_file():
                errors.append(f"{prefix}.vendorPath needs PROVENANCE.md: {path}")

        artifact_paths = component.get("artifactPaths", [])
        if not isinstance(artifact_paths, list):
            errors.append(f"{prefix}.artifactPaths must be a list")
        elif check_artifacts:
            for artifact in artifact_paths:
                if not (repository_root / str(artifact)).exists():
                    errors.append(f"{prefix} artifact is missing: {artifact}")

        targets = component.get("makeTargets", [])
        if not isinstance(targets, list) or not targets:
            errors.append(f"{prefix}.makeTargets must list at least one target")
        else:
            for target in targets:
                if target not in available_targets:
                    errors.append(f"{prefix} references missing Make target: {target}")

        catalog_path = component.get("catalogPath")
        if catalog_path:
            catalog_file = repository_root / str(catalog_path)
            try:
                catalog = json.loads(catalog_file.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError) as error:
                errors.append(f"{prefix}.catalogPath cannot be read: {error}")
            else:
                if catalog.get("revision") != revision:
                    errors.append(
                        f"{prefix} revision disagrees with {catalog_path}: "
                        f"{revision} != {catalog.get('revision')}"
                    )

        if kind == "rootfs-artifact":
            for field in ("version", "architecture", "archiveUrl", "cachePath", "rootfsPath"):
                if not component.get(field):
                    errors.append(f"{prefix}.{field} is required")
            checksum = component.get("sha256")
            if not isinstance(checksum, str) or not HEX_SHA256.fullmatch(checksum):
                errors.append(f"{prefix}.sha256 must be a 64-character lowercase SHA-256")
            packages = component.get("rootfsPackages")
            if not isinstance(packages, list) or not packages or not all(packages):
                errors.append(f"{prefix}.rootfsPackages must be a non-empty list")

        if kind == "package-artifact":
            for field in ("package", "version", "delivery"):
                if not component.get(field):
                    errors.append(f"{prefix}.{field} is required")
            artifact = component.get("artifact")
            if not isinstance(artifact, dict):
                errors.append(f"{prefix}.artifact is required")
            else:
                for field in ("index", "wheelFilename", "wheelSha256"):
                    if not artifact.get(field):
                        errors.append(f"{prefix}.artifact.{field} is required")
                if not HEX_SHA256.fullmatch(str(artifact.get("wheelSha256", ""))):
                    errors.append(f"{prefix}.artifact.wheelSha256 must be a SHA-256")

    return errors


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--oss-root", type=Path)
    parser.add_argument("--check-checkouts", action="store_true")
    parser.add_argument("--check-artifacts", action="store_true")
    args = parser.parse_args()

    repository_root = args.root.resolve()
    oss_root = (args.oss_root or Path.home() / "Personal/Code/OSS").expanduser().resolve()
    try:
        manifest = load_manifest(args.manifest.resolve())
        errors = validate(
            manifest,
            repository_root,
            oss_root,
            args.check_checkouts,
            args.check_artifacts,
        )
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"embedded-oss-check: {error}", file=sys.stderr)
        return 2

    if errors:
        for error in errors:
            print(f"embedded-oss-check: {error}", file=sys.stderr)
        return 1

    print(f"embedded-oss-check: {len(manifest['components'])} embedded components validated")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
