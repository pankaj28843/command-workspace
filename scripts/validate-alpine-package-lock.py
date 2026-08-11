#!/usr/bin/env python3
"""Validate the resolved Alpine package lock and, when present, its rootfs."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from alpine_package_inventory import record  # noqa: E402


REQUIRED_PACKAGE_FIELDS = (
    "name",
    "version",
    "architecture",
    "license",
    "sourceUrl",
    "apkChecksum",
    "repositoryCommit",
)


def load_json(path: Path) -> dict:
    with path.open(encoding="utf-8") as stream:
        value = json.load(stream)
    if not isinstance(value, dict):
        raise ValueError(f"JSON root must be an object: {path}")
    return value


def validate(manifest: dict, repository_root: Path, rootfs: Path | None) -> list[str]:
    errors: list[str] = []
    components = manifest.get("components")
    component = components.get("alpine-rootfs") if isinstance(components, dict) else None
    if not isinstance(component, dict):
        return ["components.alpine-rootfs is required"]

    prefix = "components.alpine-rootfs"
    lock_name = component.get("packageLockPath")
    if not isinstance(lock_name, str) or not lock_name:
        return [f"{prefix}.packageLockPath is required"]
    lock_path = repository_root / lock_name
    try:
        lock = load_json(lock_path)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        return [f"{prefix}.packageLockPath cannot be read: {error}"]

    if lock.get("schemaVersion") != 2:
        errors.append(f"{prefix} package lock schemaVersion must be 2")
    if lock.get("release") != component.get("version"):
        errors.append(
            f"{prefix} package lock release disagrees with version: "
            f"{lock.get('release')} != {component.get('version')}"
        )
    if lock.get("architecture") != component.get("architecture"):
        errors.append(
            f"{prefix} package lock architecture disagrees: "
            f"{lock.get('architecture')} != {component.get('architecture')}"
        )
    repositories = component.get("repositories")
    if not isinstance(repositories, list) or not repositories or not all(repositories):
        errors.append(f"{prefix}.repositories must list at least one repository")
    elif lock.get("repositories") != repositories:
        errors.append(f"{prefix} package lock repositories disagree with manifest")

    packages = lock.get("packages")
    if not isinstance(packages, list) or not packages:
        errors.append(f"{prefix} package lock must contain packages")
    else:
        names: list[str] = []
        for index, package in enumerate(packages):
            package_prefix = f"{prefix} package lock packages[{index}]"
            if not isinstance(package, dict):
                errors.append(f"{package_prefix} must be an object")
                continue
            name = package.get("name")
            if not isinstance(name, str) or not name:
                errors.append(f"{package_prefix}.name is required")
            else:
                names.append(name)
            for field in REQUIRED_PACKAGE_FIELDS[1:]:
                if not package.get(field):
                    errors.append(f"{package_prefix}.{field} is required")
            if package.get("architecture") != component.get("architecture"):
                errors.append(f"{package_prefix}.architecture disagrees with rootfs")
        if len(names) != len(set(names)):
            errors.append(f"{prefix} package lock contains duplicate package names")
        missing_requested = sorted(set(component.get("rootfsPackages", [])) - set(names))
        if missing_requested:
            errors.append(
                f"{prefix} package lock misses requested packages: {', '.join(missing_requested)}"
            )

    if rootfs is not None and rootfs.is_dir():
        try:
            actual = record(rootfs)
        except (OSError, ValueError) as error:
            errors.append(f"{prefix} rootfs cannot be recorded: {error}")
        else:
            for field in ("release", "architecture", "repositories", "packages"):
                if actual.get(field) != lock.get(field):
                    errors.append(f"{prefix} package lock disagrees with rootfs: {field}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--rootfs", type=Path)
    args = parser.parse_args()

    try:
        manifest = load_json(args.manifest.resolve())
        rootfs = args.rootfs.resolve() if args.rootfs else None
        errors = validate(manifest, args.root.resolve(), rootfs)
    except (OSError, ValueError, json.JSONDecodeError) as error:
        print(f"alpine-package-lock-check: {error}", file=sys.stderr)
        return 2
    if errors:
        for error in errors:
            print(f"alpine-package-lock-check: {error}", file=sys.stderr)
        return 1
    print("alpine-package-lock-check: resolved Alpine package inventory validated")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
