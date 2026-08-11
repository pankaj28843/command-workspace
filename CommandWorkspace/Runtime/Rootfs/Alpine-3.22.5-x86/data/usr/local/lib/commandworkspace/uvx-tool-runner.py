#!/usr/bin/env python3
"""Run Python console tools when the guest uv process cannot execute a wheel.

The normal path remains the official uvx binary.  This runner is deliberately
package-shaped rather than tool-shaped: it resolves a PyPI requirement (or a
local wheel), installs its dependencies into an immutable versioned directory,
finds the package's declared console entry point, and runs it in-process.
That keeps pure-Python tools useful under the current iSH translation boundary
without making the runtime know the names of individual tools.
"""

from __future__ import annotations

import fcntl
import hashlib
import importlib.metadata
import importlib.util
import os
import re
import runpy
import shutil
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path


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


def canonical_name(value: str) -> str:
    return re.sub(r"[-_.]+", "-", value).lower()


def package_name_from_spec(spec: str) -> str:
    match = re.match(r"([A-Za-z0-9][A-Za-z0-9._-]*)", spec)
    if match:
        return match.group(1)
    return Path(spec).stem or "tool"


def parse_request(arguments: list[str]) -> ToolRequest:
    if not arguments:
        raise ToolRunnerError("uvx needs a command; try uvx <tool> [args]")

    from_spec: str | None = None
    extras: list[str] = []
    refresh = os.environ.get("CW_UVX_REFRESH", "0") == "1"
    index = 0

    while index < len(arguments):
        argument = arguments[index]
        if argument == "--":
            index += 1
            break
        if argument in {"--refresh", "--upgrade"}:
            refresh = True
            index += 1
            continue
        if argument in {"--from", "--with"}:
            if index + 1 >= len(arguments):
                raise ToolRunnerError(f"{argument} needs a package requirement")
            value = arguments[index + 1]
            if argument == "--from":
                from_spec = value
            else:
                extras.append(value)
            index += 2
            continue
        if argument.startswith("--from="):
            from_spec = argument.split("=", 1)[1]
            index += 1
            continue
        if argument.startswith("--with="):
            extras.append(argument.split("=", 1)[1])
            index += 1
            continue
        if argument.startswith("-"):
            raise ToolRunnerError(
                f"guest uvx could not run this option in its Python fallback: {argument}"
            )
        break

    if index >= len(arguments):
        raise ToolRunnerError("uvx needs a command after its options")

    command_token = arguments[index]
    command_args = tuple(arguments[index + 1 :])
    if from_spec is not None:
        package_spec = from_spec
        package_name = package_name_from_spec(from_spec)
        command = command_token
    else:
        package_name = command_token
        package_spec = command_token
        command = command_token
        if "@" in command_token:
            possible_name, requested_version = command_token.rsplit("@", 1)
            if possible_name and requested_version:
                package_name = possible_name
                command = possible_name
                if requested_version == "latest":
                    package_spec = possible_name
                    refresh = True
                else:
                    package_spec = f"{possible_name}=={requested_version}"

    return ToolRequest(
        package_spec=package_spec,
        package_name=package_name,
        command=command,
        command_args=command_args,
        extras=tuple(extras),
        refresh=refresh,
    )


def cache_key(request: ToolRequest) -> str:
    identity = "\0".join((request.package_spec, *request.extras))
    digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:12]
    slug = re.sub(r"[^A-Za-z0-9._-]+", "-", canonical_name(request.package_name)).strip("-")
    return f"{slug or 'tool'}-{digest}"


def read_active(root: Path) -> Path | None:
    pointer = root / "current-version"
    if not pointer.is_file():
        return None
    version = pointer.read_text(encoding="utf-8").splitlines()[0].strip()
    if not version or "/" in version or version in {".", ".."}:
        return None
    candidate = root / "versions" / version
    return candidate if candidate.is_dir() else None


def distributions(root: Path) -> list[importlib.metadata.Distribution]:
    return list(importlib.metadata.distributions(path=[str(root)]))


def distribution_version(root: Path, package_name: str, command: str) -> str:
    expected = canonical_name(package_name)
    available = distributions(root)
    for distribution in available:
        name = distribution.metadata.get("Name", "")
        if canonical_name(name) == expected:
            return distribution.version
    for distribution in available:
        if any(
            canonical_name(entry.name) == canonical_name(command)
            for entry in distribution.entry_points
            if entry.group in {"console_scripts", "gui_scripts"}
        ):
            return distribution.version
    if len(available) == 1:
        return available[0].version
    raise ToolRunnerError(f"installed package has no distribution metadata for {package_name}")


def matching_entry_point(
    root: Path,
    command: str,
) -> importlib.metadata.EntryPoint | None:
    expected = canonical_name(command)
    all_entry_points: list[importlib.metadata.EntryPoint] = []
    for distribution in distributions(root):
        for entry_point in distribution.entry_points:
            if entry_point.group in {"console_scripts", "gui_scripts"}:
                all_entry_points.append(entry_point)
                if canonical_name(entry_point.name) == expected:
                    return entry_point

    if len(all_entry_points) == 1:
        return all_entry_points[0]
    return None


def run_python_tool(root: Path, request: ToolRequest) -> int:
    entry_point = matching_entry_point(root, request.command)
    root_string = str(root)
    if root_string not in sys.path:
        sys.path.insert(0, root_string)
    previous_pythonpath = os.environ.get("PYTHONPATH")
    os.environ["PYTHONPATH"] = (
        root_string
        if not previous_pythonpath
        else f"{root_string}{os.pathsep}{previous_pythonpath}"
    )
    os.environ["PATH"] = f"{root / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}"
    sys.argv = [request.command, *request.command_args]

    if entry_point is not None:
        try:
            result = entry_point.load()()
        except SystemExit as error:
            return int(error.code or 0)
        return int(result or 0)

    module_name = request.command.replace("-", "_")
    if importlib.util.find_spec(module_name) is not None:
        try:
            runpy.run_module(module_name, run_name="__main__")
        except SystemExit as error:
            return int(error.code or 0)
        return 0

    available = sorted(
        entry.name
        for distribution in distributions(root)
        for entry in distribution.entry_points
        if entry.group in {"console_scripts", "gui_scripts"}
    )
    names = ", ".join(available) if available else "no console entry points"
    raise ToolRunnerError(f"no console entry point named {request.command!r} ({names})")


def install(request: ToolRequest, root: Path) -> Path:
    tool_root = root / cache_key(request)
    versions_root = tool_root / "versions"
    versions_root.mkdir(parents=True, exist_ok=True)

    lock_path = tool_root / "activation.lock"
    with lock_path.open("a+", encoding="utf-8") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        stage: Path | None = Path(tempfile.mkdtemp(prefix=".staging-", dir=tool_root))
        try:
            print(
                f"uvx: installing {request.package_spec}"
                + (f" with {', '.join(request.extras)}" if request.extras else ""),
                file=sys.stderr,
                flush=True,
            )
            # iSH can execute a shell child, but Python's fork/exec path is
            # not a reliable primitive in this embedded Linux boundary. Run
            # pip in-process so generic pure-Python packages do not depend on
            # a second guest process.
            from pip._internal.cli.main import main as pip_main

            result = pip_main([
                "install",
                "--disable-pip-version-check",
                "--no-cache-dir",
                "--no-compile",
                "--progress-bar",
                "on",
                "--target",
                str(stage),
                request.package_spec,
                *request.extras,
            ])
            if result != 0:
                raise ToolRunnerError(
                    f"pip could not install {request.package_spec} (exit {result})"
                )

            version = distribution_version(stage, request.package_name, request.command)
            destination = versions_root / version
            if destination.exists():
                shutil.rmtree(stage)
            else:
                stage.rename(destination)
                stage = None
            pointer = tool_root / f".current-version-{os.getpid()}"
            pointer.write_text(f"{version}\n", encoding="utf-8")
            os.replace(pointer, tool_root / "current-version")
            return destination
        finally:
            if stage is not None and stage.exists():
                shutil.rmtree(stage)


def bundled_roots() -> list[Path]:
    configured = os.environ.get(
        "CW_UVX_BUNDLED_ROOT", "/usr/local/lib/commandworkspace/python-tools"
    )
    return [Path(configured)]


def run(request: ToolRequest) -> int:
    home = Path(os.environ.get("HOME", "/tmp"))
    cache_root = Path(
        os.environ.get("CW_UVX_CACHE", str(home / ".cache/commandworkspace/uvx"))
    )
    cache_root.mkdir(parents=True, exist_ok=True)

    user_root = cache_root / cache_key(request)
    active = None if request.refresh else read_active(user_root)
    if active is None and not request.refresh and request.package_spec == request.package_name and not request.extras:
        for bundled_root in bundled_roots():
            bundled = read_active(bundled_root / request.package_name)
            if bundled is not None:
                active = bundled
                break

    if active is None:
        active = install(request, cache_root)
    return run_python_tool(active, request)


def main() -> int:
    try:
        return run(parse_request(sys.argv[1:]))
    except (OSError, ImportError, ToolRunnerError) as error:
        print(f"uvx: {error}", file=sys.stderr)
        return 127


if __name__ == "__main__":
    raise SystemExit(main())
