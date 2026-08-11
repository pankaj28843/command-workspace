#!/usr/bin/env python3
"""Install a verified PyPI wheel into a versioned, atomically activated store."""

from __future__ import annotations

import argparse
import hashlib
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


PYPI_ROOT = "https://pypi.org/pypi"


class ToolBootstrapError(RuntimeError):
    pass


def fetch_metadata(package: str, version: str | None) -> dict:
    encoded = urllib.parse.quote(package, safe="")
    suffix = f"/{urllib.parse.quote(version, safe='')}" if version else ""
    url = f"{PYPI_ROOT}/{encoded}{suffix}/json"
    with urllib.request.urlopen(url) as response:
        return json.load(response)


def select_wheel(metadata: dict, mode: str, wheel_tag: str | None) -> dict:
    candidates = [
        item
        for item in metadata.get("urls", [])
        if item.get("packagetype") == "bdist_wheel"
    ]
    if mode == "python":
        candidates = [item for item in candidates if item["filename"].endswith("py3-none-any.whl")]
    else:
        tags = [wheel_tag] if wheel_tag else ["musllinux_1_2_i686", "musllinux_1_1_i686"]
        candidates = next(
            (
                [item]
                for tag in tags
                for item in candidates
                if f"{tag}.whl" in item["filename"]
            ),
            [],
        )

    if not candidates:
        raise ToolBootstrapError(
            f"no compatible wheel for {metadata.get('info', {}).get('name')} "
            f"({mode}, {wheel_tag or 'default'})"
        )
    return candidates[0]


def safe_target(root: Path, member: str) -> Path:
    relative = Path(member)
    if relative.is_absolute() or ".." in relative.parts:
        raise ToolBootstrapError(f"unsafe wheel member: {member}")
    target = (root / relative).resolve()
    if os.path.commonpath((str(root.resolve()), str(target))) != str(root.resolve()):
        raise ToolBootstrapError(f"wheel member escapes output: {member}")
    return target


def extract_python_wheel(archive: zipfile.ZipFile, output: Path) -> None:
    for info in archive.infolist():
        if info.is_dir():
            continue
        member = Path(info.filename)
        if member.parts and member.parts[0].endswith(".data") and len(member.parts) >= 3:
            section = member.parts[1]
            if section in {"purelib", "platlib"}:
                member = Path(*member.parts[2:])
            elif section == "scripts":
                member = Path("bin", *member.parts[2:])
            else:
                member = Path("data", *member.parts[2:])
        target = safe_target(output, str(member))
        target.parent.mkdir(parents=True, exist_ok=True)
        with archive.open(info) as source, target.open("wb") as destination:
            shutil.copyfileobj(source, destination)
        target.chmod(0o755 if (info.external_attr >> 16) & 0o111 else 0o644)


def extract_uv_wheel(archive: zipfile.ZipFile, output: Path) -> None:
    bin_root = output / "bin"
    bin_root.mkdir(parents=True, exist_ok=True)
    for executable in ("uv", "uvx"):
        matches = [
            info
            for info in archive.infolist()
            if info.filename.endswith(f".data/scripts/{executable}")
        ]
        if len(matches) != 1:
            raise ToolBootstrapError(f"wheel does not contain one {executable} executable")
        target = bin_root / executable
        with archive.open(matches[0]) as source, target.open("wb") as destination:
            shutil.copyfileobj(source, destination)
        target.chmod(0o755)


def activate(output: Path, version: str) -> None:
    pointer = output / f".current-version-{uuid.uuid4().hex}"
    pointer.write_text(f"{version}\n", encoding="utf-8")
    os.replace(pointer, output / "current-version")


def install(
    package: str,
    output: Path,
    mode: str,
    version: str | None,
    wheel_tag: str | None,
    expected_wheel_name: str | None,
    expected_wheel_sha256: str | None,
) -> str:
    metadata = fetch_metadata(package, version)
    selected = select_wheel(metadata, mode, wheel_tag)
    if expected_wheel_name and selected["filename"] != expected_wheel_name:
        raise ToolBootstrapError(
            f"selected wheel differs from manifest: {selected['filename']} != {expected_wheel_name}"
        )
    selected_sha256 = selected.get("digests", {}).get("sha256")
    if expected_wheel_sha256 and selected_sha256 != expected_wheel_sha256:
        raise ToolBootstrapError(
            f"selected wheel digest differs from manifest: "
            f"{selected_sha256} != {expected_wheel_sha256}"
        )
    actual_version = metadata["info"]["version"]
    output.mkdir(parents=True, exist_ok=True)
    versions = output / "versions"
    versions.mkdir(parents=True, exist_ok=True)
    destination = versions / actual_version

    if destination.is_dir():
        recorded_name = (destination / "wheel-name").read_text(encoding="utf-8").strip()
        recorded_sha256 = (destination / "wheel-sha256").read_text(encoding="utf-8").strip()
        if expected_wheel_name and recorded_name != expected_wheel_name:
            raise ToolBootstrapError(
                f"existing wheel differs from manifest: {recorded_name} != {expected_wheel_name}"
            )
        if expected_wheel_sha256 and recorded_sha256 != expected_wheel_sha256:
            raise ToolBootstrapError(
                f"existing wheel digest differs from manifest: "
                f"{recorded_sha256} != {expected_wheel_sha256}"
            )
        activate(output, actual_version)
        return actual_version

    stage = output / f".staging-{uuid.uuid4().hex}"
    wheel_path: Path | None = None
    try:
        stage.mkdir(parents=True)
        with tempfile.NamedTemporaryFile(prefix="wheel-", suffix=".whl", dir=stage, delete=False) as file:
            wheel_path = Path(file.name)
            with urllib.request.urlopen(selected["url"]) as response:
                shutil.copyfileobj(response, file)

        digest = hashlib.sha256(wheel_path.read_bytes()).hexdigest()
        expected = selected.get("digests", {}).get("sha256")
        if expected and digest != expected:
            raise ToolBootstrapError(
                f"sha256 mismatch for {selected['filename']}: {digest} != {expected}"
            )

        with zipfile.ZipFile(wheel_path) as archive:
            if mode == "python":
                extract_python_wheel(archive, stage)
                if not any(
                    info.filename.endswith(".dist-info/METADATA")
                    for info in archive.infolist()
                ):
                    raise ToolBootstrapError("Python wheel has no distribution metadata")
            else:
                extract_uv_wheel(archive, stage)
        wheel_path.unlink()
        wheel_path = None

        (stage / "package-version").write_text(f"{actual_version}\n", encoding="utf-8")
        (stage / "wheel-name").write_text(f"{selected['filename']}\n", encoding="utf-8")
        (stage / "wheel-sha256").write_text(f"{digest}\n", encoding="utf-8")
        if destination.exists():
            shutil.rmtree(stage)
        else:
            stage.rename(destination)
            stage = None
        activate(output, actual_version)
        return actual_version
    finally:
        if stage is not None and stage.exists():
            shutil.rmtree(stage)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--package", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--mode", choices=("python", "uv"), required=True)
    parser.add_argument("--version")
    parser.add_argument("--wheel-tag")
    parser.add_argument("--wheel-name")
    parser.add_argument("--wheel-sha256")
    args = parser.parse_args()

    try:
        version = install(
            package=args.package,
            output=args.output,
            mode=args.mode,
            version=args.version,
            wheel_tag=args.wheel_tag,
            expected_wheel_name=args.wheel_name,
            expected_wheel_sha256=args.wheel_sha256,
        )
    except (OSError, urllib.error.URLError, zipfile.BadZipFile, ToolBootstrapError) as error:
        print(f"pypi-tool-bootstrap: {error}", file=sys.stderr)
        return 2
    print(version)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
