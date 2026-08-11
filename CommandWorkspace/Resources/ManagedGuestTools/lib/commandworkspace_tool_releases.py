"""Validate, install, and atomically activate managed Python releases."""

from __future__ import annotations

import importlib.metadata
import json
import shutil
import sys
import tempfile
from pathlib import Path

from commandworkspace_tool_model import (
    RUNNER_ABI,
    ToolRequest,
    ToolRunnerError,
    cache_key,
    canonical_name,
    package_name_from_spec,
)
from commandworkspace_tool_state import (
    RELEASE_MANIFEST,
    Activation,
    fsync_directory,
    fsync_tree,
    locked_tool_root,
    payload_digest,
    read_activation,
    write_activation,
)


def distributions(root: Path) -> list[importlib.metadata.Distribution]:
    return list(importlib.metadata.distributions(path=[str(root)]))


def primary_distribution(root: Path, package_name: str) -> importlib.metadata.Distribution:
    expected = canonical_name(package_name)
    for distribution in distributions(root):
        name = distribution.metadata.get("Name", "")
        if canonical_name(name) == expected:
            return distribution
    raise ToolRunnerError(f"installed package has no distribution metadata for {package_name}")


def matching_entry_point(
    root: Path,
    command: str,
    package_name: str | None = None,
) -> importlib.metadata.EntryPoint | None:
    expected = canonical_name(command)
    available = (
        [primary_distribution(root, package_name)]
        if package_name is not None
        else distributions(root)
    )
    all_entry_points: list[importlib.metadata.EntryPoint] = []
    for distribution in available:
        for entry_point in distribution.entry_points:
            if entry_point.group not in {"console_scripts", "gui_scripts"}:
                continue
            all_entry_points.append(entry_point)
            if canonical_name(entry_point.name) == expected:
                return entry_point
    if package_name is None and len(all_entry_points) == 1:
        return all_entry_points[0]
    return None


def distribution_inventory(root: Path) -> list[dict[str, str]]:
    inventory = [
        {
            "name": canonical_name(distribution.metadata.get("Name", "")),
            "version": distribution.version,
        }
        for distribution in distributions(root)
    ]
    return sorted(inventory, key=lambda item: (item["name"], item["version"]))


def request_identity(request: ToolRequest) -> dict[str, object]:
    return {
        "managed_id": request.managed_id,
        "package": request.package_spec,
        "distribution": canonical_name(request.package_name),
        "command": request.command,
        "with": list(request.extras),
        "import": request.import_name,
        "script": request.script,
    }


def validate_payload_metadata(root: Path, request: ToolRequest) -> None:
    primary_distribution(root, request.package_name)
    available = {
        canonical_name(distribution.metadata.get("Name", ""))
        for distribution in distributions(root)
    }
    expected_extras = {
        canonical_name(package_name_from_spec(requirement))
        for requirement in request.extras
    }
    missing = expected_extras - available
    if missing:
        raise ToolRunnerError(
            f"installed package is missing dependencies: {', '.join(sorted(missing))}"
        )
    if request.import_name is not None:
        module = Path(*request.import_name.split("."))
        if not (root / module).with_suffix(".py").is_file() and not (
            root / module / "__init__.py"
        ).is_file():
            raise ToolRunnerError(
                f"installed package has no importable module {request.import_name!r}"
            )
    if request.script is None and matching_entry_point(
        root,
        request.command,
        request.package_name,
    ) is None:
        raise ToolRunnerError(
            f"{request.package_name} has no console entry point named {request.command!r}"
        )


def release_manifest(root: Path, request: ToolRequest, digest: str) -> dict[str, object]:
    return {
        "schema": 1,
        "runner_abi": RUNNER_ABI,
        "payload_sha256": digest,
        "identity": request_identity(request),
        "distributions": distribution_inventory(root),
    }


def write_release_manifest(root: Path, request: ToolRequest, digest: str) -> None:
    (root / RELEASE_MANIFEST).write_text(
        json.dumps(release_manifest(root, request, digest), sort_keys=True, separators=(",", ":"))
        + "\n",
        encoding="utf-8",
    )


def validate_release(
    root: Path,
    request: ToolRequest,
    *,
    expected_digest: str | None = None,
    require_manifest: bool = True,
    verify_payload: bool = True,
) -> str:
    if root.is_symlink() or not root.is_dir():
        raise ToolRunnerError(f"managed release is unavailable: {root}")
    validate_payload_metadata(root, request)
    manifest_path = root / RELEASE_MANIFEST
    record: object = None
    if require_manifest:
        if manifest_path.is_symlink() or not manifest_path.is_file():
            raise ToolRunnerError(f"managed release has no manifest: {root}")
        try:
            record = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeError, json.JSONDecodeError) as error:
            raise ToolRunnerError(f"managed release manifest is invalid: {root}") from error

    if verify_payload:
        digest = payload_digest(root)
    elif expected_digest is not None:
        digest = expected_digest
    elif isinstance(record, dict) and isinstance(record.get("payload_sha256"), str):
        digest = record["payload_sha256"]
    elif not require_manifest:
        digest = "trusted-app-bundle"
    else:
        raise ToolRunnerError(f"managed release has no trusted payload identity: {root}")
    if expected_digest is not None and digest != expected_digest:
        raise ToolRunnerError(f"managed release payload digest mismatch: {root}")
    if not require_manifest:
        return digest
    if record != release_manifest(root, request, digest):
        raise ToolRunnerError(f"managed release manifest does not match its payload: {root}")
    return digest


def tool_storage_name(request: ToolRequest) -> str:
    return request.managed_id or cache_key(request)


def install(request: ToolRequest, root: Path, pip_main=None) -> Path:
    tool_root = root / tool_storage_name(request)
    releases_root = tool_root / "releases"
    releases_root.mkdir(parents=True, exist_ok=True)

    with locked_tool_root(tool_root):
        stage: Path | None = Path(tempfile.mkdtemp(prefix=".staging-", dir=tool_root))
        try:
            print(
                f"uvx: installing {request.package_spec}"
                + (f" with {', '.join(request.extras)}" if request.extras else ""),
                file=sys.stderr,
                flush=True,
            )
            if pip_main is None:
                from pip._internal.cli.main import main as run_pip
            else:
                run_pip = pip_main

            result = run_pip([
                "--isolated",
                "install",
                "--disable-pip-version-check",
                "--no-cache-dir",
                "--no-compile",
                "--only-binary=:all:",
                "--progress-bar",
                "on",
                "--target",
                str(stage),
                "--",
                request.package_spec,
                *request.extras,
            ])
            if result != 0:
                raise ToolRunnerError(
                    f"pip could not install {request.package_spec} (exit {result})"
                )

            validate_payload_metadata(stage, request)
            digest = payload_digest(stage)
            write_release_manifest(stage, request, digest)
            fsync_tree(stage)
            destination = releases_root / digest
            if destination.is_symlink():
                raise ToolRunnerError(f"refusing symlinked release directory: {destination}")
            if destination.exists():
                validate_release(destination, request, expected_digest=digest)
                shutil.rmtree(stage)
            else:
                stage.rename(destination)
                stage = None
                fsync_directory(releases_root)

            current = read_activation(tool_root)
            previous = current.active if current.active != digest else current.previous
            write_activation(tool_root, Activation(active=digest, previous=previous))
            return destination
        finally:
            if stage is not None and stage.exists():
                shutil.rmtree(stage)
