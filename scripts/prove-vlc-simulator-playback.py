#!/usr/bin/env python3
"""Prove that a Files-visible CommandWorkspace download plays in VLC."""

from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import json
import os
import plistlib
import shutil
import subprocess
import sys
from collections.abc import Sequence
from pathlib import Path
from types import ModuleType
from urllib.parse import urlparse


REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
PAPERKITE_SLUG = "pankaj28843/paperkite"
COMMANDWORKSPACE_BUNDLE_ID = "dev.pankajsingh.commandworkspace"
VLC_BUNDLE_ID = "com.example.vlc-ios"


class PlaybackProofError(RuntimeError):
    """A deterministic VLC handoff proof failure."""


def run_capture(
    command: Sequence[str], *, cwd: Path = REPOSITORY_ROOT, check: bool = True
) -> str:
    result = subprocess.run(
        list(command),
        cwd=cwd,
        check=False,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout).strip().splitlines()
        suffix = f": {detail[-1][:240]}" if detail else ""
        raise PlaybackProofError(f"command failed ({command[0]}){suffix}")
    return result.stdout.strip()


def is_paperkite_remote(raw: str) -> bool:
    """Recognize the canonical repository across common Git transports."""

    value = raw.strip().rstrip("/")
    if value.startswith("git@github.com:"):
        host = "github.com"
        path = value.removeprefix("git@github.com:")
    else:
        parsed = urlparse(value)
        host = (parsed.hostname or "").lower()
        path = parsed.path.lstrip("/")
    if path.lower().endswith(".git"):
        path = path[:-4]
    return host == "github.com" and path.lower() == PAPERKITE_SLUG


def validated_paperkite_root(candidate: Path) -> Path:
    root = candidate.expanduser().resolve()
    if not (root / ".git").exists():
        raise PlaybackProofError(f"PaperKite checkout is not a Git worktree: {root}")
    remote = run_capture(["git", "-C", str(root), "remote", "get-url", "origin"])
    if not is_paperkite_remote(remote):
        raise PlaybackProofError(
            f"checkout origin is not github.com/{PAPERKITE_SLUG}: {root}"
        )
    harness = root / "scripts/oss-vlc-ios-local-benchmark"
    installer = root / "scripts/oss-vlc-ios-simulator"
    if not harness.is_file() or not installer.is_file():
        raise PlaybackProofError("PaperKite checkout lacks its VLC simulator harness")
    return root


def find_paperkite_root() -> Path:
    explicit = os.environ.get("COMMANDWORKSPACE_PAPERKITE_ROOT", "").strip()
    if explicit:
        return validated_paperkite_root(Path(explicit))

    code_root = Path.home() / "Personal/Code"
    preferred = code_root / "samsung-hetzner-player"
    try:
        return validated_paperkite_root(preferred)
    except PlaybackProofError:
        pass

    matches: list[Path] = []
    for candidate in sorted(code_root.iterdir() if code_root.is_dir() else []):
        if candidate == preferred or not (candidate / ".git").exists():
            continue
        remote = run_capture(
            ["git", "-C", str(candidate), "remote", "get-url", "origin"],
            check=False,
        )
        if is_paperkite_remote(remote):
            matches.append(candidate.resolve())
    if len(matches) != 1:
        raise PlaybackProofError(
            "could not resolve one PaperKite checkout by origin; "
            "set COMMANDWORKSPACE_PAPERKITE_ROOT"
        )
    return validated_paperkite_root(matches[0])


def load_paperkite_harness(root: Path) -> ModuleType:
    path = root / "scripts/oss-vlc-ios-local-benchmark"
    loader = importlib.machinery.SourceFileLoader(
        "paperkite_vlc_harness", str(path)
    )
    spec = importlib.util.spec_from_loader(loader.name, loader)
    if spec is None or spec.loader is None:
        raise PlaybackProofError("PaperKite VLC harness is not importable")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    required = (
        "BenchmarkError",
        "available_simulator",
        "app_container",
        "capture_screenshot",
        "create_run_directory",
        "install_vlc",
        "launch_vlc_file",
        "prepare_vlc_first_launch",
        "sample_case",
        "sha256",
        "validate_udid",
        "write_private_json",
    )
    if any(not hasattr(module, name) for name in required):
        raise PlaybackProofError("PaperKite VLC harness contract has changed")
    return module


def read_app_plist(harness: ModuleType, udid: str, bundle_id: str) -> tuple[Path, dict]:
    app = Path(
        harness.run_capture(
            ["xcrun", "simctl", "get_app_container", udid, bundle_id, "app"]
        )
    )
    with (app / "Info.plist").open("rb") as stream:
        return app, plistlib.load(stream)


def media_probe(path: Path) -> dict:
    document = json.loads(
        run_capture(
            [
                "ffprobe",
                "-v",
                "error",
                "-show_entries",
                "format=duration,size,format_name:stream=codec_name,codec_type,width,height",
                "-of",
                "json",
                str(path),
            ]
        )
    )
    streams = document.get("streams")
    if not isinstance(streams, list) or not any(
        isinstance(stream, dict) and stream.get("codec_type") == "video"
        for stream in streams
    ):
        raise PlaybackProofError("download has no video stream")
    return document


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def main() -> int:
    os.umask(0o077)
    try:
        paperkite_root = find_paperkite_root()
        harness = load_paperkite_harness(paperkite_root)
        udid = harness.validate_udid(
            os.environ.get("COMMANDWORKSPACE_SIMULATOR_UDID", "")
        )
        harness.available_simulator(udid)

        workspace_container = harness.app_container(udid, COMMANDWORKSPACE_BUNDLE_ID)
        home = (workspace_container / "Documents/Home").resolve()
        relative_media = Path(
            os.environ.get(
                "COMMANDWORKSPACE_VLC_MEDIA", "Downloads/native-yt-dlp-proof.mp4"
            )
        )
        if relative_media.is_absolute():
            raise PlaybackProofError("COMMANDWORKSPACE_VLC_MEDIA must be Home-relative")
        source = (home / relative_media).resolve()
        try:
            source.relative_to(home)
        except ValueError as error:
            raise PlaybackProofError("media path escapes CommandWorkspace Home") from error
        if not source.is_file() or source.stat().st_size <= 0:
            raise PlaybackProofError(f"download is missing or empty: {source}")

        workspace_app, workspace_plist = read_app_plist(
            harness, udid, COMMANDWORKSPACE_BUNDLE_ID
        )
        file_flags = {
            "UIFileSharingEnabled": workspace_plist.get("UIFileSharingEnabled") is True,
            "LSSupportsOpeningDocumentsInPlace": workspace_plist.get(
                "LSSupportsOpeningDocumentsInPlace"
            )
            is True,
        }
        if not all(file_flags.values()):
            raise PlaybackProofError("deployed app does not expose Home through Files")

        source_hash = sha256(source)
        source_facts = {
            "path": str(source),
            "relativeToHome": str(source.relative_to(home)),
            "byteLength": source.stat().st_size,
            "sha256": source_hash,
            "ffprobe": media_probe(source),
        }

        oss_root = Path(
            os.environ.get("OSS_ROOT", str(paperkite_root.parent / "OSS"))
        ).expanduser().resolve()
        try:
            vlc_container = harness.app_container(udid, VLC_BUNDLE_ID)
        except harness.BenchmarkError:
            harness.install_vlc(udid, oss_root)
            vlc_container = harness.app_container(udid, VLC_BUNDLE_ID)

        vlc_source = oss_root / "vlc-ios"
        if not (vlc_source / ".git").is_dir():
            raise PlaybackProofError(f"VLC source checkout is missing: {vlc_source}")
        if run_capture(["git", "-C", str(vlc_source), "status", "--porcelain"]):
            raise PlaybackProofError("canonical VLC source checkout is dirty")
        vlc_source_commit = run_capture(
            ["git", "-C", str(vlc_source), "rev-parse", "HEAD"]
        )
        vlc_app, vlc_plist = read_app_plist(harness, udid, VLC_BUNDLE_ID)

        artifact_root = Path(
            os.environ.get(
                "COMMANDWORKSPACE_VLC_ARTIFACT_ROOT",
                str(REPOSITORY_ROOT / ".artifacts/runtime-vlc-playback"),
            )
        ).expanduser().resolve()
        run_directory = harness.create_run_directory(artifact_root)
        screenshots = run_directory / "screenshots"
        screenshots.mkdir(mode=0o700)

        onboarding = harness.prepare_vlc_first_launch(udid)
        stage_directory = vlc_container / "Documents" / f"commandworkspace-{run_directory.name}"
        stage_directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        staged = stage_directory / source.name
        shutil.copyfile(source, staged)
        os.chmod(staged, 0o600)
        staged_hash = sha256(staged)
        if staged_hash != source_hash:
            raise PlaybackProofError("VLC handoff changed the downloaded bytes")

        pid = harness.launch_vlc_file(udid, staged)
        sample_seconds = int(
            os.environ.get("COMMANDWORKSPACE_VLC_SAMPLE_SECONDS", "6")
        )
        if not 5 <= sample_seconds <= 30:
            raise PlaybackProofError("VLC sample seconds must be between 5 and 30")
        playback = harness.sample_case(
            udid=udid,
            pid=pid,
            destination=screenshots,
            sample_seconds=sample_seconds,
        )

        paperkite_commit = run_capture(
            ["git", "-C", str(paperkite_root), "rev-parse", "HEAD"]
        )
        report = {
            "runtime": "commandworkspace-files-to-source-vlc-simulator",
            "simulatorUDID": udid,
            "commandWorkspace": {
                "app": str(workspace_app),
                "bundleID": COMMANDWORKSPACE_BUNDLE_ID,
                "filesIntegration": file_flags,
                "home": str(home),
                "media": source_facts,
            },
            "paperkite": {
                "root": str(paperkite_root),
                "origin": run_capture(
                    ["git", "-C", str(paperkite_root), "remote", "get-url", "origin"]
                ),
                "commit": paperkite_commit,
                "harnessSha256": sha256(
                    paperkite_root / "scripts/oss-vlc-ios-local-benchmark"
                ),
            },
            "vlc": {
                "app": str(vlc_app),
                "bundleID": VLC_BUNDLE_ID,
                "bundleVersion": vlc_plist.get("CFBundleVersion"),
                "executable": vlc_plist.get("CFBundleExecutable"),
                "source": str(vlc_source),
                "sourceCommit": vlc_source_commit,
                "firstLaunchSetup": onboarding,
                "stagedPath": str(staged),
                "stagedSha256": staged_hash,
                "processID": pid,
                "playback": playback,
            },
        }
        harness.write_private_json(run_directory / "report.json", report)
        print(
            "commandworkspace_vlc_playback=PASS "
            f"bytes={source.stat().st_size} frames={playback['uniqueScreenHashes']} "
            f"evidence={run_directory}"
        )
        return 0
    except (OSError, RuntimeError, ValueError, json.JSONDecodeError) as error:
        print(f"commandworkspace_vlc_playback=FAIL reason={error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
