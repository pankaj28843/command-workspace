#!/usr/bin/env python3
"""Generate the app-owned command dictionary from upstream data and providers."""

from __future__ import annotations

import argparse
import json
import plistlib
from pathlib import Path


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--upstream", type=Path, required=True)
    parser.add_argument("--catalog", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--metadata", type=Path, action="append", default=[])
    args = parser.parse_args()

    upstream_dictionary = args.upstream / "Resources/commandDictionary.plist"
    catalog = json.loads(args.catalog.read_text())
    metadata = {}
    for metadata_path in [upstream_dictionary, *args.metadata]:
        if not metadata_path.is_file():
            continue
        with metadata_path.open("rb") as stream:
            metadata.update(plistlib.load(stream))

    overrides = catalog.get("commandOverrides", {})
    providers = catalog.get("commandProviders", {})
    build = catalog.get("build", {})
    target_prefix = build.get("targetPrefix", "NativeIOSSystemCommand")

    def provider_library(provider: str) -> str:
        if provider == "core":
            return "SELF"
        target = target_prefix + "".join(part.capitalize() for part in provider.split("_"))
        return f"{target}.framework/{target}"

    missing_providers = sorted(set(catalog["commands"]) - set(providers))
    if missing_providers:
        raise SystemExit(
            "catalog commands missing commandProviders entries: "
            + ", ".join(missing_providers)
        )
    missing = [
        name
        for name in catalog["commands"]
        if name not in metadata and name not in overrides
    ]
    if missing:
        raise SystemExit(
            "catalog commands missing from upstream commandDictionary.plist: "
            + ", ".join(missing)
        )

    generated = {}
    for name in sorted(catalog["commands"]):
        if name in metadata:
            entry = list(metadata[name])
        else:
            override = overrides[name]
            entry = [
                "SELF",
                override["function"],
                override.get("options", ""),
                override.get("operatesOn", "no"),
            ]
        entry[0] = provider_library(providers[name])
        generated[name] = entry

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open("wb") as stream:
        plistlib.dump(generated, stream, fmt=plistlib.FMT_BINARY, sort_keys=True)


if __name__ == "__main__":
    main()
