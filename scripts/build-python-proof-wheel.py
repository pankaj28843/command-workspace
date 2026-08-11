#!/usr/bin/env python3
"""Build the tiny offline wheel used by the simulator Python proof."""

import base64
import hashlib
import sys
import zipfile
from pathlib import Path


VERSION = "0.1.0"
DIST_INFO = f"commandworkspace_proof-{VERSION}.dist-info"
WHEEL_NAME = f"commandworkspace_proof-{VERSION}-py3-none-any.whl"


def digest(data: bytes) -> str:
    encoded = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=")
    return f"sha256={encoded.decode('ascii')}"


def write_entry(archive: zipfile.ZipFile, name: str, data: bytes) -> None:
    info = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    info.external_attr = 0o644 << 16
    archive.writestr(info, data)


def build(source_root: Path, output_root: Path) -> Path:
    module = (source_root / "commandworkspace_proof.py").read_bytes()
    metadata = (
        "Metadata-Version: 2.1\n"
        "Name: commandworkspace-proof\n"
        f"Version: {VERSION}\n"
        "Summary: CommandWorkspace offline Python proof\n"
    ).encode("utf-8")
    wheel = (
        "Wheel-Version: 1.0\n"
        "Generator: CommandWorkspace\n"
        "Root-Is-Purelib: true\n"
        "Tag: py3-none-any\n"
    ).encode("utf-8")
    top_level = b"commandworkspace_proof\n"
    entry_points = b"[console_scripts]\ncommandworkspace-proof = commandworkspace_proof:main\n"

    payload = {
        "commandworkspace_proof.py": module,
        f"{DIST_INFO}/METADATA": metadata,
        f"{DIST_INFO}/WHEEL": wheel,
        f"{DIST_INFO}/top_level.txt": top_level,
        f"{DIST_INFO}/entry_points.txt": entry_points,
    }
    records = "".join(
        f"{name},{digest(data)},{len(data)}\n"
        for name, data in payload.items()
    )
    payload[f"{DIST_INFO}/RECORD"] = records.encode("utf-8")

    output_root.mkdir(parents=True, exist_ok=True)
    wheel_path = output_root / WHEEL_NAME
    with zipfile.ZipFile(wheel_path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, data in payload.items():
            write_entry(archive, name, data)
    return wheel_path


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: build-python-proof-wheel.py SOURCE_ROOT OUTPUT_ROOT")
    result = build(Path(sys.argv[1]), Path(sys.argv[2]))
    print(result)
