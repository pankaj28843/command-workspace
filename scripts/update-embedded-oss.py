#!/usr/bin/env python3
"""Advance one embedded OSS pin after a clean, explicit checkout update."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from pathlib import Path


def run(command: list[str], cwd: Path) -> str:
    result = subprocess.run(command, cwd=cwd, check=True, text=True, capture_output=True)
    return result.stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, required=True)
    parser.add_argument("--oss-root", type=Path, required=True)
    parser.add_argument("--component", required=True)
    parser.add_argument("--ref")
    parser.add_argument("--version")
    parser.add_argument("--archive-url")
    parser.add_argument("--sha256")
    parser.add_argument("--wheel-name")
    parser.add_argument("--wheel-sha256")
    args = parser.parse_args()

    if bool(args.wheel_name) != bool(args.wheel_sha256):
        print("--wheel-name and --wheel-sha256 must be provided together", file=sys.stderr)
        return 2

    manifest_path = args.manifest.resolve()
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    component = manifest["components"].get(args.component)
    if component is None:
        raise SystemExit(f"unknown embedded OSS component: {args.component}")

    checkout_name = component.get("checkout")
    if args.ref:
        if not checkout_name:
            raise SystemExit(f"{args.component} has no inspectable checkout")
        checkout = args.oss_root.expanduser().resolve() / checkout_name
        if not (checkout / ".git").exists():
            raise SystemExit(f"missing checkout: {checkout}; run make oss-fetch first")
        if run(["git", "status", "--porcelain"], checkout):
            raise SystemExit(f"checkout is dirty; commit or stash it before updating: {checkout}")
        run(["git", "fetch", "--filter=blob:none", "origin", args.ref], checkout)
        resolved = run(["git", "rev-parse", f"{args.ref}^{{commit}}"], checkout)
        run(["git", "checkout", "--detach", resolved], checkout)
        component["revision"] = resolved

    if args.version:
        component["version"] = args.version
    if args.archive_url:
        component["archiveUrl"] = args.archive_url
    if args.sha256:
        component["sha256"] = args.sha256
    if args.wheel_name or args.wheel_sha256:
        artifact = component.setdefault("artifact", {})
        if args.wheel_name:
            artifact["wheelFilename"] = args.wheel_name
        if args.wheel_sha256:
            artifact["wheelSha256"] = args.wheel_sha256

    if not any(
        (
            args.ref,
            args.version,
            args.archive_url,
            args.sha256,
            args.wheel_name,
            args.wheel_sha256,
        )
    ):
        raise SystemExit(
            "provide --ref, --version, --archive-url, --sha256, "
            "--wheel-name, or --wheel-sha256"
        )

    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        "w", encoding="utf-8", dir=manifest_path.parent, delete=False
    ) as stream:
        json.dump(manifest, stream, indent=2)
        stream.write("\n")
        temporary = Path(stream.name)
    temporary.replace(manifest_path)
    print(f"updated embedded OSS component: {args.component}")
    if args.ref:
        print(f"  revision: {component['revision']}")
    if args.version:
        print(f"  version: {component['version']}")
    if args.wheel_name:
        print(f"  wheel: {component['artifact']['wheelFilename']}")
    if args.wheel_sha256:
        print(f"  wheel sha256: {component['artifact']['wheelSha256']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
