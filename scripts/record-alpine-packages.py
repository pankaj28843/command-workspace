#!/usr/bin/env python3
"""Record the resolved Alpine packages present in an embedded rootfs."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from alpine_package_inventory import record, write_json


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rootfs", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    try:
        inventory = record(args.rootfs.resolve())
        write_json(args.output.resolve(), inventory)
    except (OSError, ValueError) as error:
        print(f"alpine-package-record: {error}", file=sys.stderr)
        return 2
    print(
        f"alpine-package-record: {len(inventory['packages'])} packages recorded "
        f"for Alpine {inventory['release']} {inventory['architecture']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
