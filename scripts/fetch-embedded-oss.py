#!/usr/bin/env python3
"""Ensure every inspectable embedded OSS checkout exists under OSS_ROOT."""

from __future__ import annotations

import argparse
import json
import subprocess
from pathlib import Path


def run(command: list[str], cwd: Path | None = None) -> str:
    result = subprocess.run(command, cwd=cwd, check=True, text=True, capture_output=True)
    return result.stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--oss-root", type=Path)
    parser.add_argument("--update", action="store_true", help="fetch the pinned revisions")
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    oss_root = (args.oss_root or Path.home() / "Personal/Code/OSS").expanduser().resolve()
    oss_root.mkdir(parents=True, exist_ok=True)

    for name, component in manifest["components"].items():
        checkout_name = component.get("checkout")
        repository = component.get("repository")
        revision = component.get("revision")
        if not checkout_name or not repository or not revision:
            continue

        checkout = oss_root / checkout_name
        if not (checkout / ".git").exists():
            print(f"fetching {name} into {checkout}")
            run(["git", "clone", "--filter=blob:none", repository, str(checkout)])
        elif args.update:
            print(f"fetching pinned revision for {name}")
            run(["git", "fetch", "--filter=blob:none", "origin", revision], cwd=checkout)

        run(["git", "cat-file", "-e", f"{revision}^{{commit}}"], cwd=checkout)
        print(f"available: {name} {revision}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
