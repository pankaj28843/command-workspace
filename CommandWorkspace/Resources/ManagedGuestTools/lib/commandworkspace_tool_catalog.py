"""Read immutable managed-tool requests from the app-owned catalog."""

from __future__ import annotations

import json
import os
import re
from pathlib import Path

from commandworkspace_tool_model import (
    MANAGED_MOUNT,
    RUNNER_ABI,
    ToolRequest,
    ToolRunnerError,
    canonical_name,
    package_name_from_spec,
    validate_requirement,
)
from commandworkspace_tool_state import RELEASE_ID_PATTERN


def _catalog_text(root: Path, tool_id: str) -> str:
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]*", tool_id):
        raise ToolRunnerError(f"invalid managed tool identifier: {tool_id!r}")
    path = root / "catalog" / f"{tool_id}.json"
    if path.is_symlink() or not path.is_file():
        raise ToolRunnerError(f"managed tool is not in the app catalog: {tool_id}")
    return path.read_text(encoding="utf-8")


def _validate_fallback(tool_id: str, fallback: object, requirements: tuple[str, ...]) -> None:
    if (
        not isinstance(fallback, dict)
        or set(fallback) != {"path", "payload_sha256", "artifacts"}
        or not isinstance(fallback["path"], str)
        or not isinstance(fallback["payload_sha256"], str)
        or not isinstance(fallback["artifacts"], list)
        or RELEASE_ID_PATTERN.fullmatch(fallback["payload_sha256"]) is None
    ):
        raise ToolRunnerError(f"managed tool fallback is invalid: {tool_id}")

    artifact_packages: set[str] = set()
    for artifact in fallback["artifacts"]:
        if (
            not isinstance(artifact, dict)
            or set(artifact) != {"package", "version", "filename", "sha256"}
            or not all(isinstance(value, str) and value for value in artifact.values())
            or not artifact["filename"].endswith(".whl")
            or RELEASE_ID_PATTERN.fullmatch(artifact["sha256"]) is None
        ):
            raise ToolRunnerError(f"managed fallback artifact is invalid: {tool_id}")
        artifact_packages.add(canonical_name(artifact["package"]))
    expected_packages = {
        canonical_name(package_name_from_spec(value))
        for value in requirements
    }
    if artifact_packages != expected_packages:
        raise ToolRunnerError(f"managed fallback closure does not match requirements: {tool_id}")


def load_managed_request(
    tool_id: str,
    command_args: list[str],
    root: Path = MANAGED_MOUNT,
) -> ToolRequest:
    try:
        record = json.loads(_catalog_text(root, tool_id))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ToolRunnerError(f"invalid managed tool catalog for {tool_id}: {error}") from error

    expected_keys = {
        "schema",
        "runner_abi",
        "id",
        "package",
        "distribution",
        "import",
        "command",
        "script",
        "with",
        "fallback",
    }
    if not isinstance(record, dict) or set(record) != expected_keys:
        raise ToolRunnerError(f"managed tool catalog has unexpected fields: {tool_id}")
    if record["schema"] != 1 or record["runner_abi"] != RUNNER_ABI:
        raise ToolRunnerError(f"managed tool catalog is incompatible: {tool_id}")
    if record["id"] != tool_id:
        raise ToolRunnerError(f"managed tool catalog identifier mismatch: {tool_id}")

    extras = record["with"]
    scalar_fields = (
        record["package"],
        record["distribution"],
        record["import"],
        record["command"],
        record["script"],
    )
    if (
        not all(isinstance(value, str) and value for value in scalar_fields)
        or not isinstance(extras, list)
        or not all(isinstance(value, str) for value in extras)
    ):
        raise ToolRunnerError(f"managed tool catalog has invalid values: {tool_id}")

    requirements = (record["package"], *extras)
    fallback = record["fallback"]
    _validate_fallback(tool_id, fallback, requirements)
    script = Path(record["script"])
    fallback_root = Path(fallback["path"])
    if (
        not script.is_absolute()
        or not script.is_relative_to(MANAGED_MOUNT)
        or not fallback_root.is_absolute()
        or not fallback_root.is_relative_to(MANAGED_MOUNT)
    ):
        raise ToolRunnerError(f"managed tool paths escape the app mount: {tool_id}")

    return ToolRequest(
        package_spec=validate_requirement(record["package"]),
        package_name=record["distribution"],
        command=record["command"],
        command_args=tuple(command_args),
        extras=tuple(validate_requirement(value) for value in extras),
        refresh=os.environ.get("CW_MANAGED_TOOLS_OFFLINE", "0") != "1",
        script=record["script"],
        import_name=record["import"],
        managed_id=tool_id,
        fallback_root=fallback["path"],
        fallback_digest=fallback["payload_sha256"],
    )
