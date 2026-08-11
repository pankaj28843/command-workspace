#!/usr/bin/env python3
"""Expand the native provider catalog into XcodeGen command targets.

The dispatcher and each command module are deliberately separate dynamic
frameworks.  Several BSD utilities use the same global C identifiers, so one
large framework would either fail to link or silently share command state.
"""

from __future__ import annotations

import argparse
import json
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


def yaml_string(value: str) -> str:
    return json.dumps(value)


def yaml_list(values: list[str], indent: str) -> list[str]:
    return [f"{indent}- {yaml_string(value)}\n" for value in values]


def source_block(
    source_path: str,
    excludes: list[str],
    compiler_flags: str | None,
    group: str | None,
    name: str | None,
) -> list[str]:
    lines = [f"      - path: {yaml_string(source_path)}\n"]
    if group is not None:
        lines.append(f"        group: {yaml_string(group)}\n")
    if name is not None:
        lines.append(f"        name: {yaml_string(name)}\n")
    if excludes:
        lines.append("        excludes:\n")
        lines.extend(yaml_list(excludes, "          "))
    if compiler_flags:
        lines.append(f"        compilerFlags: {yaml_string(compiler_flags)}\n")
    return lines


def filter_core_sources(spec: str) -> str:
    core_start = spec.index("  NativeIOSSystemCore:\n")
    sources_start = spec.index("    sources:\n", core_start)
    settings_start = spec.index("    settings:\n", sources_start)
    source_header_end = sources_start + len("    sources:\n")
    source_text = spec[source_header_end:settings_start]
    lines = source_text.splitlines(keepends=True)

    blocks: list[list[str]] = []
    current: list[str] = []
    for line in lines:
        if line.startswith("      - path:"):
            if current:
                blocks.append(current)
            current = [line]
        elif current:
            current.append(line)
    if current:
        blocks.append(current)

    kept: list[str] = []
    for block in blocks:
        path_match = re.search(r"path:\s*(.+)", block[0])
        path = path_match.group(1).strip().strip('"') if path_match else ""
        if not any(marker in path for marker in COMMAND_SOURCE_MARKERS):
            kept.extend(block)

    return spec[:source_header_end] + "".join(kept) + spec[settings_start:]


def module_folder(provider: str, source_folders: list[str]) -> str:
    special = {"find": "bsd_find", "diff": "bsd_diff"}
    if provider in special:
        return special[provider]
    matches = [folder for folder in source_folders if folder.rsplit("/", 1)[-1] == provider]
    if len(matches) != 1:
        raise SystemExit(f"provider {provider!r} does not map to one source folder: {matches}")
    return matches[0]


def module_targets(catalog: dict) -> tuple[list[str], str]:
    build = catalog["build"]
    prefix = build["targetPrefix"]
    providers = sorted(set(catalog["commandProviders"].values()) - {"core"})
    source_folders = catalog["sourceFolders"]
    common_excludes = build.get("commonExcludes", [])
    overrides = build.get("moduleOverrides", {})
    blocks: list[str] = []
    target_names: list[str] = []

    for provider in providers:
        override = overrides.get(provider, {})
        target = target_name(prefix, provider)
        target_names.append(target)
        source_entries: list[str] = []
        source_files = override.get("sourceFiles")
        if source_files:
            for source_file in source_files:
                source_entries.extend(
                    source_block(
                        f"CommandWorkspace/Runtime/Vendor/ios-system-core/{source_file}",
                        [],
                        override.get("compilerFlags"),
                        override.get("group"),
                        Path(source_file).name if override.get("group") else None,
                    )
                )
        else:
            folder = module_folder(provider, source_folders)
            source_entries.extend(
                source_block(
                    f"CommandWorkspace/Runtime/Vendor/ios-system-core/{folder}",
                    common_excludes,
                    override.get("compilerFlags"),
                    None,
                    None,
                )
            )

        bundle_id = f"dev.pankajsingh.commandworkspace.{target.lower()}"
        block = [
            f"  {target}:\n",
            "    type: framework\n",
            "    platform: iOS\n",
            "    sources:\n",
            *source_entries,
            "    dependencies:\n",
            "      - target: NativeIOSSystemCore\n",
            "        link: true\n",
            "    settings:\n",
            "      base:\n",
            f"        PRODUCT_BUNDLE_IDENTIFIER: {bundle_id}\n",
            f"        PRODUCT_NAME: {target}\n",
            "        GENERATE_INFOPLIST_FILE: YES\n",
            "        CLANG_ENABLE_MODULES: YES\n",
            "        HEADER_SEARCH_PATHS: $(inherited) $(SRCROOT)/CommandWorkspace/Runtime/Vendor/ios-system-core $(SRCROOT)/CommandWorkspace/Runtime/Vendor/ios-system-core/ios_system $(SRCROOT)/CommandWorkspace/Runtime/Vendor/ios-system-core/libinfo/membership.subproj $(SRCROOT)/CommandWorkspace/Runtime/Vendor/ios-system-core/libutil\n",
            "        OTHER_LDFLAGS: $(inherited) -lz\n",
            "\n",
        ]

        if override.get("preprocessorDefinitions"):
            insertion = block.index("        CLANG_ENABLE_MODULES: YES\n") + 1
            block.insert(
                insertion,
                f"        GCC_PREPROCESSOR_DEFINITIONS: {override['preprocessorDefinitions']}\n",
            )
        blocks.extend(block)

    return target_names, "".join(blocks)


def expand(base: str, catalog: dict) -> str:
    spec = filter_core_sources(base)
    target_names, blocks = module_targets(catalog)

    dependency_marker = "      - target: NativeIOSSystemCore\n        link: true\n        embed: true\n"
    dependencies = "".join(
        f"      - target: {target}\n        link: true\n        embed: true\n\n" for target in target_names
    )
    if dependency_marker not in spec:
        raise SystemExit("could not locate app NativeIOSSystemCore dependency")
    spec = spec.replace(dependency_marker, dependency_marker + dependencies, 1)

    tests_marker = "  CommandWorkspaceTests:\n"
    if tests_marker not in spec:
        raise SystemExit("could not locate test target marker")
    return spec.replace(tests_marker, blocks + tests_marker, 1)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", type=Path, required=True)
    parser.add_argument("--catalog", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    catalog = json.loads(args.catalog.read_text())
    generated = expand(args.base.read_text(), catalog)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(generated)


if __name__ == "__main__":
    main()
