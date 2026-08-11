#!/usr/bin/env python3
"""Check the generated native-provider contract without Xcode dependencies."""

from __future__ import annotations

import argparse
import json
import plistlib
import re
from pathlib import Path


COMMAND_SOURCE_MARKERS = (
    "/bsd_find",
    "/bsd_diff",
    "/file_cmds/",
    "/shell_cmds/",
    "/text_cmds/",
)


def target_name(prefix: str, provider: str) -> str:
    return prefix + "".join(part[:1].upper() + part[1:] for part in provider.split("_"))


def source_folder(provider: str, folders: list[str]) -> str:
    special = {"find": "bsd_find", "diff": "bsd_diff"}
    if provider in special:
        return special[provider]
    matches = [folder for folder in folders if folder.rsplit("/", 1)[-1] == provider]
    if len(matches) != 1:
        raise ValueError(f"provider {provider!r} maps to {matches!r}, expected one folder")
    return matches[0]


def provider_library(catalog: dict, provider: str) -> str:
    if provider == "core":
        return "SELF"
    target = target_name(catalog["build"]["targetPrefix"], provider)
    return f"{target}.framework/{target}"


def validate_catalog(catalog: dict, dictionary: dict | None = None, spec: str | None = None) -> list[str]:
    commands = catalog.get("commands", [])
    providers = catalog.get("commandProviders", {})
    build = catalog.get("build", {})
    errors: list[str] = []

    duplicates = sorted({name for name in commands if commands.count(name) > 1})
    if duplicates:
        errors.append("duplicate catalog commands: " + ", ".join(duplicates))

    missing = sorted(set(commands) - set(providers))
    if missing:
        errors.append("commands without providers: " + ", ".join(missing))

    source_folders = catalog.get("sourceFolders", [])
    for provider in sorted(set(providers.values()) - {"core"}):
        try:
            source_folder(provider, source_folders)
        except ValueError as error:
            errors.append(str(error))

    if build.get("kind") != "per-command-framework":
        errors.append("build.kind must be per-command-framework")
    if not build.get("targetPrefix"):
        errors.append("build.targetPrefix is required")

    if dictionary is not None:
        expected_commands = set(commands)
        actual_commands = set(dictionary)
        if actual_commands != expected_commands:
            errors.append(
                "dictionary command set differs: "
                f"missing={sorted(expected_commands - actual_commands)!r} "
                f"extra={sorted(actual_commands - expected_commands)!r}"
            )
        for command in sorted(expected_commands & actual_commands):
            entry = dictionary[command]
            if not isinstance(entry, list) or len(entry) < 2:
                errors.append(f"dictionary entry is malformed: {command}")
                continue
            expected_library = provider_library(catalog, providers[command])
            if entry[0] != expected_library:
                errors.append(
                    f"dictionary provider mismatch for {command}: "
                    f"{entry[0]!r} != {expected_library!r}"
                )

    if spec is not None:
        prefix = build["targetPrefix"]
        for provider in sorted(set(providers.values()) - {"core"}):
            target = target_name(prefix, provider)
            if re.search(rf"^  {re.escape(target)}:\n", spec, re.MULTILINE) is None:
                errors.append(f"generated spec has no target for provider {provider}")

        core_start = spec.find("  NativeIOSSystemCore:\n")
        core_end = spec.find("\n  ", core_start + len("  NativeIOSSystemCore:\n"))
        if core_start < 0 or core_end < 0:
            errors.append("generated spec has no recognizable native core/test boundary")
        else:
            core_block = spec[core_start:core_end]
            stale = [marker for marker in COMMAND_SOURCE_MARKERS if marker in core_block]
            if stale:
                errors.append("native core still owns command source folders: " + ", ".join(stale))

    return errors


def load_dictionary(path: Path) -> dict:
    with path.open("rb") as stream:
        value = plistlib.load(stream)
    if not isinstance(value, dict):
        raise ValueError(f"dictionary is not a plist dictionary: {path}")
    return value


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--catalog", type=Path, required=True)
    parser.add_argument("--dictionary", type=Path)
    parser.add_argument("--spec", type=Path)
    args = parser.parse_args()

    catalog = json.loads(args.catalog.read_text(encoding="utf-8"))
    dictionary = load_dictionary(args.dictionary) if args.dictionary else None
    spec = args.spec.read_text(encoding="utf-8") if args.spec else None
    errors = validate_catalog(catalog, dictionary=dictionary, spec=spec)
    if errors:
        for error in errors:
            print(f"native-provider-check: {error}")
        return 1
    print(f"native-provider-check: {len(set(catalog['commandProviders'].values()) - {'core'})} modules, {len(set(catalog['commands']))} commands")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
