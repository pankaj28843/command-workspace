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

import importlib.util
import os
import runpy
import sys
from pathlib import Path

# Python's isolated mode intentionally omits the script directory. Restore only
# this immutable app-owned library directory before loading sibling modules.
sys.path.insert(0, str(Path(__file__).resolve().parent))

from commandworkspace_tool_catalog import load_managed_request
from commandworkspace_tool_model import (
    MANAGED_MOUNT,
    ToolRequest,
    ToolRunnerError,
    cache_key,
    canonical_name,
    package_name_from_spec,
    validate_requirement,
)
from commandworkspace_tool_releases import (
    distributions,
    install,
    matching_entry_point,
    tool_storage_name,
    validate_release,
)
from commandworkspace_tool_state import (
    Activation,
    ManagedStateError,
    payload_digest,
    read_activation,
    write_activation,
)

def parse_request(arguments: list[str]) -> ToolRequest:
    if not arguments:
        raise ToolRunnerError("uvx needs a command; try uvx <tool> [args]")

    from_spec: str | None = None
    extras: list[str] = []
    script: str | None = None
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
        if argument == "--script":
            if index + 1 >= len(arguments):
                raise ToolRunnerError("--script needs an absolute Python script path")
            script = arguments[index + 1]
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
        package_spec=validate_requirement(package_spec),
        package_name=package_name,
        command=command,
        command_args=command_args,
        extras=tuple(validate_requirement(value) for value in extras),
        refresh=refresh,
        script=script,
    )


def parse_invocation(arguments: list[str]) -> ToolRequest:
    if arguments[:1] != ["--managed"]:
        return parse_request(arguments)
    if len(arguments) < 3 or arguments[2] != "--":
        raise ToolRunnerError("managed invocation must be: --managed <tool> -- [args]")
    return load_managed_request(arguments[1], arguments[3:])




def read_active(root: Path) -> Path | None:
    pointer = root / "current-version"
    if pointer.is_symlink() or not pointer.is_file():
        return None
    version = pointer.read_text(encoding="utf-8").splitlines()[0].strip()
    if not version or "/" in version or version in {".", ".."}:
        return None
    candidate = root / "versions" / version
    return candidate if not candidate.is_symlink() and candidate.is_dir() else None


def run_python_tool(root: Path, request: ToolRequest) -> int:
    entry_point = matching_entry_point(root, request.command, request.package_name)
    root_string = str(root)
    if root_string not in sys.path:
        sys.path.insert(0, root_string)
    os.environ["PYTHONPATH"] = root_string
    os.environ["PATH"] = f"{root / 'bin'}{os.pathsep}{os.environ.get('PATH', '')}"
    sys.argv = [request.command, *request.command_args]

    if request.script is not None:
        script = Path(request.script)
        if not script.is_absolute() or script.is_symlink() or not script.is_file():
            raise ToolRunnerError(f"managed Python script is unavailable: {script}")
        try:
            runpy.run_path(str(script), run_name="__main__")
        except SystemExit as error:
            return int(error.code or 0)
        return 0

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


def bundled_roots() -> list[Path]:
    configured = (
        os.environ.get("CW_UVX_BUNDLED_ROOTS")
        or os.environ.get("CW_UVX_BUNDLED_ROOT")
        or os.pathsep.join((
            "/opt/commandworkspace/python-tools",
            "/usr/local/lib/commandworkspace/python-tools",
        ))
    )
    return [Path(value) for value in configured.split(os.pathsep) if value]


def run(request: ToolRequest) -> int:
    home = Path(os.environ.get("HOME", "/tmp"))
    if request.managed_id is not None:
        cache_root = home / ".cache/commandworkspace/managed-tools"
    else:
        cache_root = Path(
            os.environ.get("CW_UVX_CACHE", str(home / ".cache/commandworkspace/uvx"))
        )
    cache_root.mkdir(parents=True, exist_ok=True)

    user_root = cache_root / tool_storage_name(request)
    bundled_fallback = Path(request.fallback_root) if request.fallback_root else None
    if bundled_fallback is None:
        for bundled_root in bundled_roots():
            bundled = read_active(bundled_root / request.package_name)
            if bundled is not None:
                bundled_fallback = bundled
                break

    if request.refresh:
        try:
            install(request, cache_root)
        except (OSError, UnicodeError, ImportError, ManagedStateError, ToolRunnerError) as error:
            print(
                f"uvx: refresh failed ({error}); checking verified releases",
                file=sys.stderr,
                flush=True,
            )

    activation = read_activation(user_root)
    candidates: list[tuple[Path, str | None, bool]] = []
    for release in (activation.active, activation.previous):
        if release is not None:
            candidates.append((user_root / "releases" / release, release, True))
    if bundled_fallback is not None:
        candidates.append((bundled_fallback, request.fallback_digest, False))

    seen: set[Path] = set()
    last_error: Exception | None = None
    for candidate, expected_digest, require_manifest in candidates:
        if candidate in seen:
            continue
        seen.add(candidate)
        try:
            trusted_app_fallback = candidate.is_relative_to(MANAGED_MOUNT)
            validate_release(
                candidate,
                request,
                expected_digest=expected_digest,
                require_manifest=require_manifest,
                verify_payload=expected_digest is None and not trusted_app_fallback,
            )
            return run_python_tool(candidate, request)
        except (OSError, UnicodeError, ImportError, ManagedStateError, ToolRunnerError) as error:
            last_error = error
            print(f"uvx: rejected release {candidate} ({error})", file=sys.stderr, flush=True)

    if last_error is not None:
        raise ToolRunnerError(f"no verified release could run: {last_error}")
    raise ToolRunnerError("no verified release is available")


def main() -> int:
    try:
        return run(parse_invocation(sys.argv[1:]))
    except (OSError, UnicodeError, ImportError, ManagedStateError, ToolRunnerError) as error:
        print(f"uvx: {error}", file=sys.stderr)
        return 127


if __name__ == "__main__":
    raise SystemExit(main())
