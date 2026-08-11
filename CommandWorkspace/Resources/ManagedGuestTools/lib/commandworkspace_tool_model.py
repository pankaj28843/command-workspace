"""Shared value objects and identifiers for guest Python tools."""

from __future__ import annotations

import hashlib
import re
from dataclasses import dataclass
from pathlib import Path


RUNNER_ABI = 1
MANAGED_MOUNT = Path("/opt/commandworkspace")


class ToolRunnerError(RuntimeError):
    pass


@dataclass(frozen=True)
class ToolRequest:
    package_spec: str
    package_name: str
    command: str
    command_args: tuple[str, ...]
    extras: tuple[str, ...]
    refresh: bool
    script: str | None
    import_name: str | None = None
    managed_id: str | None = None
    fallback_root: str | None = None
    fallback_digest: str | None = None


def canonical_name(value: str) -> str:
    return re.sub(r"[-_.]+", "-", value).lower()


def package_name_from_spec(spec: str) -> str:
    artifact = spec.split("#", 1)[0].split("?", 1)[0]
    filename = Path(artifact).name
    if filename.lower().endswith(".whl"):
        wheel_fields = filename[:-4].split("-")
        if len(wheel_fields) >= 5 and wheel_fields[0]:
            return wheel_fields[0]

    match = re.match(r"([A-Za-z0-9][A-Za-z0-9._-]*)", spec)
    if match:
        return match.group(1)
    return Path(spec).stem or "tool"


def validate_requirement(value: str) -> str:
    if (
        not value
        or value != value.strip()
        or value.startswith("-")
        or any(character in value for character in ("\0", "\r", "\n"))
    ):
        raise ToolRunnerError(f"invalid package requirement: {value!r}")
    return value


def cache_key(request: ToolRequest) -> str:
    identity = "\0".join((request.package_spec, *request.extras))
    digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:12]
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", canonical_name(request.package_name)).strip("-")
    return f"{slug or 'tool'}-{digest}"
