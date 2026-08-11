"""Parse and materialize the resolved package inventory of an Alpine rootfs."""

from __future__ import annotations

import json
import tempfile
from pathlib import Path


SCALAR_FIELDS = {
    "P": "name",
    "V": "version",
    "A": "architecture",
    "S": "archiveBytes",
    "I": "installedBytes",
    "T": "summary",
    "U": "sourceUrl",
    "L": "license",
    "o": "origin",
    "m": "maintainer",
    "t": "buildTimestamp",
    "C": "apkChecksum",
    "c": "repositoryCommit",
}


def parse_installed_database(path: Path) -> list[dict]:
    records: list[dict[str, str]] = []
    current: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line:
            if current:
                records.append(current)
                current = {}
            continue
        prefix, separator, value = line.partition(":")
        if separator and prefix in SCALAR_FIELDS:
            current[SCALAR_FIELDS[prefix]] = value
    if current:
        records.append(current)

    packages: list[dict] = []
    for record in records:
        required = {"name", "version", "architecture"}
        missing = sorted(required - record.keys())
        if missing:
            raise ValueError(
                f"package record is missing {', '.join(missing)} in {path}"
            )
        package: dict[str, object] = {
            key: record[key]
            for key in (
                "name",
                "version",
                "architecture",
                "summary",
                "sourceUrl",
                "license",
                "origin",
                "maintainer",
                "apkChecksum",
                "repositoryCommit",
            )
            if key in record
        }
        for key in ("archiveBytes", "installedBytes", "buildTimestamp"):
            if key in record:
                package[key] = int(record[key])
        packages.append(package)

    if not packages:
        raise ValueError(f"no packages found in {path}")
    packages.sort(key=lambda package: str(package["name"]))
    names = [str(package["name"]) for package in packages]
    if len(names) != len(set(names)):
        raise ValueError(f"duplicate package names in {path}")
    return packages


def read_lines(path: Path) -> list[str]:
    if not path.is_file():
        return []
    return [
        line.strip()
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]


def record(rootfs: Path, rootfs_name: str | None = None) -> dict:
    data_root = rootfs / "data"
    release_path = data_root / "etc/alpine-release"
    database_path = data_root / "lib/apk/db/installed"
    repositories_path = data_root / "etc/apk/repositories"
    if not release_path.is_file():
        raise ValueError(f"missing Alpine release file: {release_path}")
    if not database_path.is_file():
        raise ValueError(f"missing apk database: {database_path}")

    release = release_path.read_text(encoding="utf-8").strip()
    if not release:
        raise ValueError(f"empty Alpine release file: {release_path}")
    packages = parse_installed_database(database_path)
    architectures = {str(package["architecture"]) for package in packages}
    if len(architectures) != 1:
        raise ValueError(f"mixed package architectures in {database_path}: {architectures}")

    return {
        "schemaVersion": 2,
        "distribution": "Alpine Linux",
        "release": release,
        "architecture": next(iter(architectures)),
        "rootfs": rootfs_name or rootfs.name,
        "repositories": read_lines(repositories_path),
        "packages": packages,
    }


def write_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        "w", encoding="utf-8", dir=path.parent, delete=False
    ) as stream:
        json.dump(value, stream, indent=2)
        stream.write("\n")
        temporary = Path(stream.name)
    temporary.replace(path)
