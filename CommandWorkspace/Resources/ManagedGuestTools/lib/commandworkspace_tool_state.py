"""Durable state primitives for app-managed guest tools."""

from __future__ import annotations

import fcntl
import hashlib
import json
import os
import re
import stat
import tempfile
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Iterator


ACTIVATION_FILE = "activation.json"
RELEASE_MANIFEST = ".commandworkspace-release.json"
RELEASE_ID_PATTERN = re.compile(r"[0-9a-f]{64}")


class ManagedStateError(RuntimeError):
    pass


@dataclass(frozen=True)
class Activation:
    active: str | None
    previous: str | None


def release_id(value: object) -> str | None:
    if isinstance(value, str) and RELEASE_ID_PATTERN.fullmatch(value):
        return value
    return None


def payload_digest(root: Path) -> str:
    digest = hashlib.sha256()
    paths = sorted(root.rglob("*"), key=lambda value: value.relative_to(root).as_posix())
    for path in paths:
        relative = path.relative_to(root).as_posix()
        if relative == RELEASE_MANIFEST:
            continue
        if path.is_symlink():
            raise ManagedStateError(f"release payload contains a symlink: {relative}")
        if not path.is_file():
            continue
        file_digest = hashlib.sha256()
        with path.open("rb") as source:
            while chunk := source.read(1024 * 1024):
                file_digest.update(chunk)
        digest.update(relative.encode("utf-8"))
        digest.update(b"\0")
        digest.update(file_digest.digest())
    return digest.hexdigest()


def read_activation(root: Path) -> Activation:
    path = root / ACTIVATION_FILE
    if path.is_symlink() or not path.is_file():
        return Activation(active=None, previous=None)
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError):
        return Activation(active=None, previous=None)
    if not isinstance(record, dict) or set(record) != {"schema", "active", "previous"}:
        return Activation(active=None, previous=None)
    if record["schema"] != 1:
        return Activation(active=None, previous=None)
    return Activation(
        active=release_id(record["active"]),
        previous=release_id(record["previous"]),
    )


def _fsync_directory(path: Path) -> None:
    descriptor = os.open(path, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def write_activation(root: Path, activation: Activation) -> None:
    root.mkdir(parents=True, exist_ok=True)
    record = {
        "schema": 1,
        "active": release_id(activation.active),
        "previous": release_id(activation.previous),
    }
    descriptor, temporary_name = tempfile.mkstemp(prefix=".activation-", dir=root)
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as destination:
            json.dump(record, destination, sort_keys=True, separators=(",", ":"))
            destination.write("\n")
            destination.flush()
            os.fsync(destination.fileno())
        os.replace(temporary, root / ACTIVATION_FILE)
        _fsync_directory(root)
    finally:
        if temporary.exists():
            temporary.unlink()


@contextmanager
def locked_tool_root(root: Path) -> Iterator[None]:
    root.mkdir(parents=True, exist_ok=True)
    lock_path = root / "activation.lock"
    flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_CLOEXEC", 0)
    flags |= getattr(os, "O_NOFOLLOW", 0)
    descriptor = os.open(lock_path, flags, 0o600)
    try:
        lock_stat = os.fstat(descriptor)
        if not stat.S_ISREG(lock_stat.st_mode) or lock_stat.st_nlink != 1:
            raise ManagedStateError(f"unsafe managed-tool lock: {lock_path}")
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    finally:
        os.close(descriptor)


def fsync_tree(root: Path) -> None:
    directories = [root]
    for path in root.rglob("*"):
        if path.is_symlink():
            raise ManagedStateError(f"release payload contains a symlink: {path}")
        if path.is_dir():
            directories.append(path)
            continue
        descriptor = os.open(path, os.O_RDONLY)
        try:
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
    for directory in reversed(directories):
        _fsync_directory(directory)


def fsync_directory(path: Path) -> None:
    _fsync_directory(path)
