#!/usr/bin/env -S uv run --script
# CommandWorkspace-owned copy of ~/.dotfiles/.shell-scripts/youtube-dl.
# Refresh with `make youtube-dl-wrapper-sync`; the app mounts this file
# read-only at `/opt/commandworkspace` and supplies its dependencies first.
# /// script
# dependencies = ["yt-dlp[default,curl-cffi]", "yt-dlp-ejs", "charset-normalizer"]
# ///
"""Opinionated yt-dlp wrapper with FFmpeg MP4 publishing.

The wrapper keeps deterministic yt-dlp defaults, downloads raw media into a
stable staging directory, then publishes a final fast-start MP4 through FFmpeg.
Final names match the yt-meta app:

  YYYY-MM-DD - uploader - title [video_id].mp4

Use --download-dir to choose a destination root and --channel-dir to place final
files under a dashed uploader/channel folder. Legacy --hb-* options are still
accepted where they have an FFmpeg equivalent.
"""

from __future__ import annotations

import copy
import ctypes
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yt_dlp

OUTPUT_TEMPLATE = (
    "%(upload_date>%Y-%m-%d|unknown-date)s - "
    "%(uploader|unknown-uploader)s - "
    "%(title).180s [%(id)s].%(ext)s"
)

FORMAT_SELECTOR = (
    "bv[height<=1080][fps<=30]+ba/"
    "b[height<=1080][fps<=30]/"
    "bv[height<=1080]+ba/"
    "b[height<=1080]"
)
FORMAT_SORT = "res:1080,fps,hdr:12,vcodec:h264,acodec:aac,br,ext"
SUBTITLE_LANGS = "en,-live_chat"
SUBTITLE_FORMAT = "srt/vtt/best"
PREFERRED_SUBTITLE_EXTENSIONS = ("srt", "vtt")
MP4_VIDEO_COPY_CODECS = {"h264", "hevc", "mpeg4"}
MP4_AUDIO_COPY_CODECS = {"aac", "mp3", "ac3", "eac3", "alac"}

DEFAULT_FFMPEG_VIDEO_PRESET = "slow"
DEFAULT_FFMPEG_VIDEO_CRF = "21"
DEFAULT_FFMPEG_AUDIO_BITRATE = "160k"
DEFAULT_FFMPEG_MAX_HEIGHT = 1080
DEFAULT_FFMPEG_MAX_FPS = 30.0
DEFAULT_FFMPEG_THREADS = "2"
DEFAULT_STAGING_ROOT = Path(tempfile.gettempdir()) / "ytmeta-downloads"
PROGRESS_MARKER = "[ytmeta-progress]"

DEFAULT_ARGS = [
    "--ignore-config",
    "--js-runtimes",
    "node",
    "--format",
    FORMAT_SELECTOR,
    "--format-sort",
    FORMAT_SORT,
    "--merge-output-format",
    "mkv",
    "--write-subs",
    "--write-auto-subs",
    "--sub-langs",
    SUBTITLE_LANGS,
    "--sub-format",
    SUBTITLE_FORMAT,
    "--windows-filenames",
    "--output",
    OUTPUT_TEMPLATE,
    "--retries",
    "10",
    "--fragment-retries",
    "10",
    "--file-access-retries",
    "3",
    "--http-chunk-size",
    "8M",
    "--concurrent-fragments",
    "4",
]

DELEGATE_FLAGS = {
    "-h",
    "--help",
    "--version",
    "-F",
    "--list-formats",
    "--list-subs",
    "--list-thumbnails",
    "-j",
    "-J",
    "--dump-json",
    "--dump-single-json",
    "--simulate",
    "-s",
    "--skip-download",
    "--download-sections",
    "--split-chapters",
    "--extract-audio",
    "-x",
    "--remux-video",
    "--recode-video",
    "--embed-subs",
    "--write-info-json",
    "--write-thumbnail",
    "--write-description",
    "--download-archive",
    "--batch-file",
    "-a",
}
DELEGATE_PREFIXES = ("--print", "-O", "--get-")


@dataclass
class WrapperConfig:
    staging_root: Path = DEFAULT_STAGING_ROOT
    video_preset: str = DEFAULT_FFMPEG_VIDEO_PRESET
    video_crf: str = DEFAULT_FFMPEG_VIDEO_CRF
    audio_bitrate: str = DEFAULT_FFMPEG_AUDIO_BITRATE
    max_height: int = DEFAULT_FFMPEG_MAX_HEIGHT
    max_fps: float = DEFAULT_FFMPEG_MAX_FPS
    threads: str = DEFAULT_FFMPEG_THREADS
    keep_source: bool = False
    output_dir: Path | None = None
    channel_folders: bool = False
    legacy_preset: str = ""


def default_cookie_file() -> Path:
    override = os.environ.get("YOUTUBE_DL_COOKIE_FILE")
    if override:
        return Path(override).expanduser()
    state_home = os.environ.get("XDG_STATE_HOME")
    root = (
        Path(state_home).expanduser()
        if state_home
        else Path.home() / ".local" / "state"
    )
    return root / "yt-dlp" / "cookies.txt"


def env_bool(name: str, *, default: bool = False) -> bool:
    value = os.environ.get(name)
    if value is None:
        return default
    return value.strip().lower() in {"1", "true", "yes", "on"}


def env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, default))
    except (TypeError, ValueError):
        return default


def env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except (TypeError, ValueError):
        return default


def default_config() -> WrapperConfig:
    output_dir = (
        os.environ.get("YOUTUBE_DL_OUTPUT_DIR")
        or os.environ.get("YOUTUBE_DL_HANDBRAKE_OUTPUT_DIR")
        or ""
    )
    video_crf = (
        os.environ.get("YOUTUBE_DL_FFMPEG_CRF")
        or os.environ.get("YTMETA_FFMPEG_VIDEO_CRF")
        or os.environ.get("YOUTUBE_DL_HANDBRAKE_QUALITY")
        or DEFAULT_FFMPEG_VIDEO_CRF
    )
    return WrapperConfig(
        staging_root=Path(
            os.environ.get("YOUTUBE_DL_STAGING_ROOT")
            or os.environ.get("YTMETA_DOWNLOAD_STAGING_ROOT")
            or DEFAULT_STAGING_ROOT
        ),
        video_preset=(
            os.environ.get("YOUTUBE_DL_FFMPEG_PRESET")
            or os.environ.get("YTMETA_FFMPEG_VIDEO_PRESET")
            or os.environ.get("YOUTUBE_DL_HANDBRAKE_ENCODER_PRESET")
            or DEFAULT_FFMPEG_VIDEO_PRESET
        ),
        video_crf=video_crf,
        audio_bitrate=(
            os.environ.get("YOUTUBE_DL_FFMPEG_AUDIO_BITRATE")
            or os.environ.get("YTMETA_FFMPEG_AUDIO_BITRATE")
            or DEFAULT_FFMPEG_AUDIO_BITRATE
        ),
        max_height=env_int(
            "YOUTUBE_DL_FFMPEG_MAX_HEIGHT",
            env_int(
                "YTMETA_FFMPEG_MAX_HEIGHT",
                env_int("YOUTUBE_DL_HANDBRAKE_MAX_HEIGHT", DEFAULT_FFMPEG_MAX_HEIGHT),
            ),
        ),
        max_fps=env_float("YOUTUBE_DL_FFMPEG_MAX_FPS", DEFAULT_FFMPEG_MAX_FPS),
        threads=os.environ.get("YOUTUBE_DL_FFMPEG_THREADS")
        or os.environ.get("YTMETA_FFMPEG_THREADS")
        or DEFAULT_FFMPEG_THREADS,
        keep_source=env_bool(
            "YOUTUBE_DL_KEEP_SOURCE",
            default=env_bool("YOUTUBE_DL_HANDBRAKE_KEEP_SOURCE"),
        ),
        output_dir=Path(output_dir).expanduser() if output_dir else None,
        channel_folders=env_bool("YOUTUBE_DL_CHANNEL_FOLDERS"),
        legacy_preset=os.environ.get("YOUTUBE_DL_HANDBRAKE_PRESET", ""),
    )


def pop_value_arg(args: list[str], index: int, option: str) -> tuple[str, int]:
    if "=" in option:
        return option.split("=", 1)[1], index + 1
    try:
        return args[index + 1], index + 2
    except IndexError:
        raise SystemExit(f"error: {option} requires a value")


def split_wrapper_args(user_args: list[str]) -> tuple[WrapperConfig, list[str], bool]:
    config = default_config()
    passthrough: list[str] = []
    show_wrapper_help = False
    index = 0
    while index < len(user_args):
        arg = user_args[index]
        if arg == "--":
            passthrough.extend(user_args[index:])
            break
        if arg in {"--wrapper-help", "--ffmpeg-wrapper-help", "--hb-help"}:
            show_wrapper_help = True
            index += 1
            continue
        if arg in {"--download-dir", "--output-dir", "--hb-output-dir"} or arg.startswith(
            ("--download-dir=", "--output-dir=", "--hb-output-dir=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            config.output_dir = Path(value).expanduser()
            continue
        if arg in {"--channel-dir", "--channel-folders"}:
            config.channel_folders = True
            index += 1
            continue
        if arg in {"--no-channel-dir", "--no-channel-folders"}:
            config.channel_folders = False
            index += 1
            continue
        if arg in {"--staging-root", "--ffmpeg-staging-root"} or arg.startswith(
            ("--staging-root=", "--ffmpeg-staging-root=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            config.staging_root = Path(value).expanduser()
            continue
        if arg in {"--ffmpeg-preset", "--hb-encoder-preset"} or arg.startswith(
            ("--ffmpeg-preset=", "--hb-encoder-preset=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            config.video_preset = value
            continue
        if arg in {"--ffmpeg-crf", "--hb-quality"} or arg.startswith(
            ("--ffmpeg-crf=", "--hb-quality=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            if value.lower() not in {"none", "preset"}:
                config.video_crf = value
            continue
        if arg in {"--ffmpeg-audio-bitrate"} or arg.startswith("--ffmpeg-audio-bitrate="):
            value, index = pop_value_arg(user_args, index, arg)
            config.audio_bitrate = value
            continue
        if arg in {"--ffmpeg-max-height", "--hb-max-height"} or arg.startswith(
            ("--ffmpeg-max-height=", "--hb-max-height=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            config.max_height = int(value)
            continue
        if arg in {"--ffmpeg-max-fps"} or arg.startswith("--ffmpeg-max-fps="):
            value, index = pop_value_arg(user_args, index, arg)
            config.max_fps = float(value)
            continue
        if arg in {"--ffmpeg-threads"} or arg.startswith("--ffmpeg-threads="):
            value, index = pop_value_arg(user_args, index, arg)
            config.threads = value
            continue
        if arg in {"--keep-source", "--hb-keep-source"}:
            config.keep_source = True
            index += 1
            continue
        if arg in {"--no-keep-source", "--hb-no-keep-source"}:
            config.keep_source = False
            index += 1
            continue
        if arg in {"--hb-preset", "--handbrake-preset"} or arg.startswith(
            ("--hb-preset=", "--handbrake-preset=")
        ):
            value, index = pop_value_arg(user_args, index, arg)
            config.legacy_preset = value
            continue
        passthrough.append(arg)
        index += 1
    return config, passthrough, show_wrapper_help


def print_wrapper_help() -> None:
    print(
        f"""Usage: {Path(sys.argv[0]).name} [wrapper options] URL [URL ...] [yt-dlp options]
       {Path(sys.argv[0]).name} [wrapper options] /path/to/video.mp4 [...]

FFmpeg wrapper options:
  --download-dir DIR           Final output directory
  --channel-dir                Put final files under a dashed channel/uploader folder
  --no-channel-dir             Disable channel/uploader subfolders
  --staging-root DIR           Stable resumable staging root (default: {DEFAULT_STAGING_ROOT})
  --ffmpeg-preset NAME         libx264 preset when transcode is needed (default: {DEFAULT_FFMPEG_VIDEO_PRESET})
  --ffmpeg-crf CRF             libx264 CRF when transcode is needed (default: {DEFAULT_FFMPEG_VIDEO_CRF})
  --ffmpeg-audio-bitrate RATE  AAC bitrate when audio transcode is needed (default: {DEFAULT_FFMPEG_AUDIO_BITRATE})
  --ffmpeg-max-height PIXELS   Max copied/transcoded height (default: {DEFAULT_FFMPEG_MAX_HEIGHT})
  --ffmpeg-max-fps FPS         Max copied/transcoded FPS (default: {DEFAULT_FFMPEG_MAX_FPS:g})
  --ffmpeg-threads N           Video encoder thread count (default: {DEFAULT_FFMPEG_THREADS})
  --keep-source                Keep raw staging files after successful publish
  --no-keep-source             Remove raw staging files after successful publish

Legacy aliases still accepted:
  --hb-output-dir, --hb-quality, --hb-max-height, --hb-encoder-preset,
  --hb-keep-source, --hb-no-keep-source

Install FFmpeg:
  Debian/Ubuntu: sudo apt install ffmpeg
  macOS:         brew install ffmpeg

Authenticated YouTube downloads:
  Run refresh-youtube-cookies first. It opens and hard-refreshes its own headed
  Chrome tab through cdp, then writes an owner-only Netscape cookie file to:
  {default_cookie_file()}
""",
        file=sys.stderr,
    )


def build_args(user_args: list[str]) -> list[str]:
    args = [*DEFAULT_ARGS]
    cookie_file = default_cookie_file()
    if cookie_file.exists():
        args.extend(["--cookies", str(cookie_file)])
    args.extend(user_args)
    return args


def should_delegate(user_args: list[str]) -> bool:
    for arg in user_args:
        if arg == "--":
            return False
        if arg in DELEGATE_FLAGS or any(
            arg == prefix or arg.startswith(f"{prefix}=") for prefix in DELEGATE_PREFIXES
        ):
            return True
    return False


def is_subtitle_download_enabled(ydl_opts: dict[str, Any]) -> bool:
    return bool(ydl_opts.get("writesubtitles") or ydl_opts.get("writeautomaticsub"))


def iter_video_infos(ydl: yt_dlp.YoutubeDL, result: dict[str, Any] | None):
    if not result:
        return
    entries = result.get("entries")
    if entries is not None:
        for entry in entries:
            if entry:
                yield from iter_video_infos(ydl, entry)
        return
    if result.get("_type") in {"url", "url_transparent"}:
        nested = ydl.extract_info(result["url"], download=False, ie_key=result.get("ie_key"))
        yield from iter_video_infos(ydl, nested)
        return
    yield result


def safe_path_component(value: Any, *, default: str = "video") -> str:
    text = str(value or default)
    safe = "".join(char if char.isalnum() or char in "._-" else "_" for char in text)
    return safe.strip("._") or default


def dashed_channel_folder(info: dict[str, Any]) -> str:
    label = (
        info.get("channel")
        or info.get("uploader")
        or info.get("playlist_uploader")
        or info.get("channel_id")
        or info.get("uploader_id")
        or "Uncategorized"
    )
    dashed = re.sub(r"[^A-Za-z0-9]+", "-", str(label)).strip("-")
    return dashed or "Uncategorized"


def final_output_path(ydl: yt_dlp.YoutubeDL, info: dict[str, Any], config: WrapperConfig) -> Path:
    filename = ydl.prepare_filename(info, warn=True)
    if not filename:
        raise RuntimeError("yt-dlp did not produce an output filename")
    base = Path(filename).with_suffix(".mp4")
    root = config.output_dir or base.parent
    if config.channel_folders:
        root = root / dashed_channel_folder(info)
    return root / base.name


def local_output_path(source: Path, config: WrapperConfig) -> Path:
    output_dir = config.output_dir or source.parent
    return output_dir / f"{source.stem}.ffmpeg.mp4"


def prepare_parts_dir(final_path: Path, info: dict[str, Any], config: WrapperConfig) -> Path:
    parts_dir = config.staging_root / safe_path_component(info.get("id") or final_path.stem)
    parts_dir.mkdir(parents=True, exist_ok=True)
    return parts_dir


def local_temp_output_path(parts_dir: Path, final_path: Path) -> Path:
    return parts_dir / f"{safe_path_component(final_path.stem)}.ffmpeg.tmp{final_path.suffix}"


def final_publish_temp_path(final_path: Path, info: dict[str, Any]) -> Path:
    safe_id = safe_path_component(info.get("id") or final_path.stem)
    return final_path.with_name(f".ytmeta-{safe_id}.publishing.tmp{final_path.suffix}")


def raw_download_opts(
    ydl_opts: dict[str, Any],
    info: dict[str, Any],
    parts_dir: Path,
) -> dict[str, Any]:
    safe_id = safe_path_component(info.get("id") or "video")
    opts = copy.deepcopy(ydl_opts)
    opts["outtmpl"] = {
        "default": str(parts_dir / f"{safe_id}.raw.%(ext)s"),
        "subtitle": str(parts_dir / f"{safe_id}.%(lang)s.%(ext)s"),
    }
    opts["paths"] = {}
    opts["writesubtitles"] = False
    opts["writeautomaticsub"] = False
    opts["postprocessors"] = only_raw_download_postprocessors(opts.get("postprocessors"))
    opts["progress_hooks"] = [*opts.get("progress_hooks", []), emit_download_progress]
    return opts


def only_raw_download_postprocessors(
    postprocessors: list[dict[str, Any]] | None,
) -> list[dict[str, Any]]:
    return [
        postprocessor
        for postprocessor in postprocessors or []
        if postprocessor.get("key") == "FFmpegConcat" and postprocessor.get("when") == "playlist"
    ]


def find_downloaded_raw_source(parts_dir: Path) -> Path | None:
    ignored_suffixes = {".part", ".ytdl", ".srt", ".vtt", ".ssa", ".ass"}
    candidates = [
        path
        for path in parts_dir.iterdir()
        if path.is_file() and path.suffix.lower() not in ignored_suffixes
    ]
    return max(candidates, key=lambda path: path.stat().st_size) if candidates else None


def find_resumable_raw_source(parts_dir: Path) -> Path | None:
    candidates = [
        path
        for path in parts_dir.glob("*.raw.*")
        if path.is_file() and path.stat().st_size > 0 and not is_fragment_or_temp_raw(path)
    ]
    return max(candidates, key=lambda path: path.stat().st_mtime) if candidates else None


def is_fragment_or_temp_raw(path: Path) -> bool:
    name = path.name
    return ".raw.f" in name or name.endswith((".raw.temp.mkv", ".part", ".ytdl"))


def download_raw_source(
    ydl_opts: dict[str, Any],
    info: dict[str, Any],
    parts_dir: Path,
) -> tuple[Path, float]:
    raw_info = copy.deepcopy(info)
    started = time.monotonic()
    with yt_dlp.YoutubeDL(raw_download_opts(ydl_opts, raw_info, parts_dir)) as raw_ydl:
        raw_ydl.process_info(raw_info)
    raw_path = Path(raw_info.get("filepath") or "")
    if not raw_path.exists():
        raw_path = find_downloaded_raw_source(parts_dir) or raw_path
    if not raw_path.exists():
        raise RuntimeError("yt-dlp did not leave a raw source file for FFmpeg")
    return raw_path, time.monotonic() - started


def emit_download_progress(status: dict[str, Any]) -> None:
    state = status.get("status")
    if state not in {"downloading", "finished"}:
        return
    percent = download_phase_percent(status)
    if percent is None and state == "finished":
        percent = 100.0
    emit_progress_marker(
        download_progress_phase(status),
        percent=percent,
        eta=status.get("eta"),
        speed=download_speed_text(status),
    )


def download_phase_percent(status: dict[str, Any]) -> float | None:
    downloaded = positive_float(status.get("downloaded_bytes"))
    total = positive_float(status.get("total_bytes")) or positive_float(
        status.get("total_bytes_estimate")
    )
    if downloaded is None or total is None:
        return None
    return min(100.0, max(0.0, downloaded / total * 100))


def download_progress_phase(status: dict[str, Any]) -> str:
    info = status.get("info_dict") or {}
    video_codec = str(info.get("vcodec") or "").lower()
    audio_codec = str(info.get("acodec") or "").lower()
    has_video = video_codec and video_codec != "none"
    has_audio = audio_codec and audio_codec != "none"
    if has_video and not has_audio:
        return "download-video"
    if has_audio and not has_video:
        return "download-audio"
    return "download-media"


def download_speed_text(status: dict[str, Any]) -> str:
    speed = positive_float(status.get("speed"))
    return compact_rate(speed) if speed else ""


def compact_rate(bytes_per_second: float) -> str:
    return f'{human_size(int(bytes_per_second)).replace(" ", "")}/s'


def emit_progress_marker(
    phase: str,
    *,
    percent: float | None = None,
    eta: Any = None,
    speed: str = "",
) -> None:
    fields = [f"phase={phase}"]
    if percent is not None:
        fields.append(f"percent={max(0.0, min(100.0, float(percent))):.1f}")
    eta_seconds = safe_eta_seconds(eta)
    if eta_seconds is not None:
        fields.append(f"eta={eta_seconds}")
    if speed:
        fields.append(f"speed={safe_progress_value(speed)}")
    print(f'{PROGRESS_MARKER} {" ".join(fields)}', flush=True)


def safe_eta_seconds(value: Any) -> int | None:
    try:
        parsed = int(float(value))
    except (TypeError, ValueError):
        return None
    return max(0, parsed)


def safe_progress_value(value: str) -> str:
    return re.sub(r"\s+", "", str(value))


def raw_source_for_publish(
    ydl: yt_dlp.YoutubeDL,
    ydl_opts: dict[str, Any],
    info: dict[str, Any],
    parts_dir: Path,
) -> tuple[Path, float]:
    raw_path = find_resumable_raw_source(parts_dir)
    if raw_path:
        ydl.to_screen(f"[ffmpeg] Reusing raw source {raw_path}")
        return raw_path, 0.0
    return download_raw_source(ydl_opts, info, parts_dir)


def selected_subtitles(info: dict[str, Any]) -> list[tuple[str, dict[str, Any]]]:
    requested = info.get("requested_subtitles") or {}
    if requested:
        return list(requested.items())
    selected = select_available_subtitle(info.get("subtitles") or {})
    if selected is None:
        selected = select_available_subtitle(info.get("automatic_captions") or {})
    return [selected] if selected else []


def select_available_subtitle(
    subtitles: dict[str, list[dict[str, Any]]],
) -> tuple[str, dict[str, Any]] | None:
    for lang in sorted(subtitles, key=subtitle_language_priority):
        if lang == "live_chat":
            continue
        subtitle_info = select_subtitle_format(subtitles[lang])
        if subtitle_info:
            return lang, subtitle_info
    return None


def subtitle_language_priority(lang: str) -> tuple[int, str]:
    normalized = lang.lower()
    return (0 if normalized == "en" or normalized.startswith("en-") else 1, normalized)


def select_subtitle_format(formats: list[dict[str, Any]]) -> dict[str, Any] | None:
    for extension in PREFERRED_SUBTITLE_EXTENSIONS:
        for subtitle_format in formats:
            if subtitle_format.get("ext") == extension:
                return subtitle_format
    return formats[0] if formats else None


def with_common_info(subtitle_info: dict[str, Any], info: dict[str, Any]) -> dict[str, Any]:
    part_info = copy.deepcopy(subtitle_info)
    for key in ("id", "title", "extractor", "extractor_key", "webpage_url"):
        part_info.setdefault(key, info.get(key))
    return part_info


def download_subtitle_parts(
    ydl: yt_dlp.YoutubeDL,
    info: dict[str, Any],
    parts_dir: Path,
    *,
    enabled: bool,
) -> list[tuple[str, Path, dict[str, Any]]]:
    if not enabled:
        return []
    subtitle_parts = []
    for lang, subtitle_info in selected_subtitles(info):
        safe_id = safe_path_component(info.get("id"))
        extension = subtitle_info.get("ext") or "vtt"
        path = parts_dir / f"{safe_id}.{lang}.{extension}"
        ydl.to_screen(f"[ffmpeg] Downloading subtitle {lang} to {path}")
        try:
            ok, _real_download = ydl.dl(str(path), with_common_info(subtitle_info, info), subtitle=True)
        except Exception as exc:
            ydl.report_warning(f"Skipping subtitle {lang}; download failed: {exc}")
            continue
        if ok:
            subtitle_parts.append((lang, path, subtitle_info))
        else:
            ydl.report_warning(f"Skipping subtitle {lang}; download failed")
    return subtitle_parts


def find_existing_subtitle_parts(
    parts_dir: Path,
    info: dict[str, Any],
) -> list[tuple[str, Path, dict[str, Any]]]:
    safe_id = safe_path_component(info.get("id"))
    subtitle_parts = []
    for path in sorted(parts_dir.glob(f"{safe_id}.*.*")):
        suffix = path.suffix.lower().lstrip(".")
        if suffix not in {"srt", "vtt"} or not path.is_file() or path.stat().st_size == 0:
            continue
        subtitle_parts.append((subtitle_lang_from_path(path, safe_id), path, {"ext": suffix}))
    return subtitle_parts


def subtitle_lang_from_path(path: Path, safe_id: str) -> str:
    stem = path.name[: -len(path.suffix)]
    prefix = f"{safe_id}."
    return stem[len(prefix) :] if stem.startswith(prefix) and stem[len(prefix) :] else "und"


def subtitle_parts_for_publish(
    ydl: yt_dlp.YoutubeDL,
    info: dict[str, Any],
    parts_dir: Path,
    *,
    enabled: bool,
) -> list[tuple[str, Path, dict[str, Any]]]:
    existing = find_existing_subtitle_parts(parts_dir, info)
    if existing:
        ydl.to_screen(f"[ffmpeg] Reusing {len(existing)} subtitle file(s) from {parts_dir}")
        return existing
    return download_subtitle_parts(ydl, info, parts_dir, enabled=enabled)


def convert_vtt_to_srt(path: Path) -> Path:
    blocks = parse_vtt_blocks(path.read_text(encoding="utf-8-sig", errors="replace"))
    srt_path = path.with_suffix(".srt")
    with srt_path.open("w", encoding="utf-8", newline="\n") as handle:
        for index, (time_line, lines) in enumerate(blocks, start=1):
            handle.write(f"{index}\n{time_line}\n")
            handle.write("\n".join(lines))
            handle.write("\n\n")
    return srt_path


def parse_vtt_blocks(text: str) -> list[tuple[str, list[str]]]:
    blocks: list[tuple[str, list[str]]] = []
    current_time = ""
    current_text: list[str] = []
    skip_block = False
    for raw_line in text.splitlines():
        line = raw_line.strip("\ufeff")
        stripped = line.strip()
        if not stripped:
            current_time, current_text, skip_block = flush_vtt_block(
                blocks, current_time, current_text
            )
            continue
        if skip_block or stripped.startswith(("NOTE", "STYLE", "REGION")):
            skip_block = True
            continue
        if stripped == "WEBVTT" or stripped.startswith(("Kind:", "Language:")):
            continue
        if "-->" in stripped:
            current_time, current_text, _skip_block = flush_vtt_block(
                blocks, current_time, current_text
            )
            current_time = srt_time_range(stripped)
            continue
        if current_time:
            current_text.append(line)
    flush_vtt_block(blocks, current_time, current_text)
    return blocks


def flush_vtt_block(
    blocks: list[tuple[str, list[str]]],
    current_time: str,
    current_text: list[str],
) -> tuple[str, list[str], bool]:
    if current_time and current_text:
        blocks.append((current_time, current_text))
    return "", [], False


def srt_time_range(time_line: str) -> str:
    start, end = time_line.split("-->", 1)
    return f"{vtt_timestamp_to_srt(start)} --> {vtt_timestamp_to_srt(end)}"


def vtt_timestamp_to_srt(value: str) -> str:
    stamp = value.strip().split()[0]
    if stamp.count(":") == 1:
        stamp = f"00:{stamp}"
    return stamp.replace(".", ",")


def prepare_srt_subtitles(
    subtitle_parts: list[tuple[str, Path, dict[str, Any]]],
) -> list[tuple[str, Path]]:
    prepared = []
    for lang, path, _subtitle_info in subtitle_parts:
        if path.suffix.lower() == ".srt":
            prepared.append((lang, path))
        elif path.suffix.lower() == ".vtt":
            prepared.append((lang, convert_vtt_to_srt(path)))
    return prepared


def probe_media(source: Path) -> dict[str, Any]:
    completed = subprocess.run(
        [
            "ffprobe",
            "-v",
            "error",
            "-print_format",
            "json",
            "-show_streams",
            "-show_format",
            str(source),
        ],
        check=True,
        capture_output=True,
        text=True,
        preexec_fn=terminate_child_when_parent_dies,
    )
    return json.loads(completed.stdout or "{}")


def streams_of_type(probe: dict[str, Any], codec_type: str) -> list[dict[str, Any]]:
    return [stream for stream in probe.get("streams", []) if stream.get("codec_type") == codec_type]


def first_stream(probe: dict[str, Any], codec_type: str) -> dict[str, Any] | None:
    streams = streams_of_type(probe, codec_type)
    return streams[0] if streams else None


def codec_name(stream: dict[str, Any]) -> str:
    return str(stream.get("codec_name") or "").lower()


def stream_height(stream: dict[str, Any]) -> int:
    try:
        return int(stream.get("height") or 0)
    except (TypeError, ValueError):
        return 0


def stream_fps(stream: dict[str, Any]) -> float:
    return fraction_to_float(stream.get("avg_frame_rate") or stream.get("r_frame_rate") or "0/1")


def fraction_to_float(value: Any) -> float:
    text = str(value or "0").strip()
    if "/" not in text:
        try:
            return float(text)
        except ValueError:
            return 0.0
    numerator, denominator = text.split("/", 1)
    try:
        denominator_value = float(denominator)
        return float(numerator) / denominator_value if denominator_value else 0.0
    except ValueError:
        return 0.0


def format_fps(value: float) -> str:
    return str(int(value)) if value.is_integer() else f"{value:g}"


def can_copy_video_to_mp4(stream: dict[str, Any], config: WrapperConfig) -> bool:
    return (
        codec_name(stream) in MP4_VIDEO_COPY_CODECS
        and stream_height(stream) <= config.max_height
        and stream_fps(stream) <= config.max_fps + 0.05
    )


def video_filters(stream: dict[str, Any] | None, config: WrapperConfig) -> list[str]:
    if not stream:
        return []
    filters = []
    if stream_height(stream) > config.max_height:
        filters.append(f"scale=-2:{config.max_height}")
    if stream_fps(stream) > config.max_fps + 0.05:
        filters.append(f"fps={format_fps(config.max_fps)}")
    return filters


def video_codec_args(stream: dict[str, Any] | None, config: WrapperConfig) -> list[str]:
    if stream and can_copy_video_to_mp4(stream, config):
        args = ["-c:v", "copy"]
        if codec_name(stream) == "hevc":
            args.extend(["-tag:v", "hvc1"])
        return args
    args = [
        "-c:v",
        "libx264",
        "-preset",
        config.video_preset,
        "-crf",
        str(config.video_crf),
        "-profile:v",
        "high",
        "-pix_fmt",
        "yuv420p",
    ]
    filters = video_filters(stream, config)
    if filters:
        args.extend(["-vf", ",".join(filters)])
    if config.threads:
        args.extend(["-threads:v:0", str(config.threads)])
    return args


def audio_codec_args(streams: list[dict[str, Any]], config: WrapperConfig) -> list[str]:
    args: list[str] = []
    for index, stream in enumerate(streams):
        if codec_name(stream) in MP4_AUDIO_COPY_CODECS:
            args.extend([f"-c:a:{index}", "copy"])
            continue
        args.extend([f"-c:a:{index}", "aac", f"-b:a:{index}", config.audio_bitrate])
    return args


def subtitle_iso639_2(lang: str) -> str:
    normalized = lang.lower().split("-", 1)[0]
    if normalized == "en":
        return "eng"
    if len(normalized) == 3:
        return normalized
    return "und"


def subtitle_codec_args(subtitles: list[tuple[str, Path]]) -> list[str]:
    if not subtitles:
        return []
    args = ["-c:s", "mov_text", "-disposition:s:0", "default"]
    for index, (lang, _path) in enumerate(subtitles):
        args.extend([f"-metadata:s:s:{index}", f"language={subtitle_iso639_2(lang)}"])
    return args


def build_ffmpeg_cmd(
    source: Path,
    destination: Path,
    subtitles: list[tuple[str, Path]],
    probe: dict[str, Any],
    config: WrapperConfig,
) -> list[str]:
    cmd = [
        "ffmpeg",
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        "-nostats",
        "-progress",
        "pipe:1",
        "-i",
        str(source),
    ]
    for _lang, subtitle_path in subtitles:
        cmd.extend(["-i", str(subtitle_path)])
    cmd.extend(["-map", "0:v:0", "-map", "0:a?"])
    for input_index in range(1, len(subtitles) + 1):
        cmd.extend(["-map", f"{input_index}:0"])
    cmd.extend(video_codec_args(first_stream(probe, "video"), config))
    cmd.extend(audio_codec_args(streams_of_type(probe, "audio"), config))
    cmd.extend(subtitle_codec_args(subtitles))
    cmd.extend(["-movflags", "+faststart", str(destination)])
    return cmd


def run_ffmpeg_publish(
    source: Path,
    subtitles: list[tuple[str, Path]],
    temp_output: Path,
    config: WrapperConfig,
) -> float:
    started = time.monotonic()
    probe = probe_media(source)
    return run_ffmpeg_command(
        build_ffmpeg_cmd(source, temp_output, subtitles, probe, config),
        duration=media_duration_seconds(probe),
        started=started,
    )


def run_ffmpeg_command(cmd: list[str], *, duration: float, started: float) -> float:
    emit_progress_marker("ffmpeg", percent=0.0)
    process = subprocess.Popen(
        cmd,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
        preexec_fn=terminate_child_when_parent_dies,
    )
    assert process.stdout is not None
    output_lines = consume_ffmpeg_progress(process.stdout, duration=duration)
    returncode = process.wait()
    if returncode:
        raise subprocess.CalledProcessError(returncode, cmd, output="\n".join(output_lines))
    return time.monotonic() - started


def consume_ffmpeg_progress(stdout, *, duration: float) -> list[str]:
    output_lines = []
    progress = {}
    for raw_line in stdout:
        line = raw_line.strip()
        if not line:
            continue
        if "=" not in line:
            output_lines.append(line)
            print(line, file=sys.stderr, flush=True)
            continue
        key, value = line.split("=", 1)
        progress[key] = value
        if key == "progress":
            emit_ffmpeg_progress(progress, duration=duration)
            progress = {}
    return output_lines


def emit_ffmpeg_progress(progress: dict[str, str], *, duration: float) -> None:
    out_time = ffmpeg_out_time_seconds(progress)
    speed = normalized_ffmpeg_speed(progress.get("speed"))
    percent = ffmpeg_phase_percent(out_time, duration)
    eta = ffmpeg_eta_seconds(out_time, duration, speed)
    emit_progress_marker("ffmpeg", percent=percent, eta=eta, speed=speed)


def ffmpeg_phase_percent(out_time: float | None, duration: float) -> float | None:
    if out_time is None or duration <= 0:
        return None
    return min(100.0, max(0.0, out_time / duration * 100))


def ffmpeg_eta_seconds(out_time: float | None, duration: float, speed: str) -> int | None:
    parsed_speed = parse_ffmpeg_speed(speed)
    if out_time is None or duration <= 0 or parsed_speed <= 0:
        return None
    return max(0, int((duration - out_time) / parsed_speed))


def ffmpeg_out_time_seconds(progress: dict[str, str]) -> float | None:
    for key in ("out_time_us", "out_time_ms"):
        value = progress.get(key)
        parsed = positive_float(value)
        if parsed is not None:
            return parsed / 1_000_000
    return seconds_from_timestamp(progress.get("out_time"))


def media_duration_seconds(probe: dict[str, Any]) -> float:
    duration = positive_float((probe.get("format") or {}).get("duration"))
    if duration:
        return duration
    for stream in probe.get("streams") or []:
        duration = positive_float(stream.get("duration"))
        if duration:
            return duration
    return 0.0


def seconds_from_timestamp(value: str | None) -> float | None:
    if not value:
        return None
    fields = value.split(":")
    if len(fields) != 3:
        return positive_float(value)
    hours, minutes, seconds = fields
    try:
        return int(hours) * 3600 + int(minutes) * 60 + float(seconds)
    except ValueError:
        return None


def parse_ffmpeg_speed(value: str | None) -> float:
    try:
        return float(str(value or "").strip().rstrip("x"))
    except ValueError:
        return 0.0


def normalized_ffmpeg_speed(value: str | None) -> str:
    text = str(value or "").strip()
    return text if parse_ffmpeg_speed(text) > 0 else ""


def positive_float(value: Any) -> float | None:
    try:
        parsed = float(value)
    except (TypeError, ValueError):
        return None
    return parsed if parsed > 0 else None


def publish_to_target(local_output: Path, final_temp: Path, final_path: Path) -> None:
    final_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(local_output, final_temp)
    os.replace(final_temp, final_path)


def remove_failed_temp_output(path: Path) -> None:
    try:
        path.unlink(missing_ok=True)
    except OSError:
        return


def remove_stale_temp_output(path: Path, reporter: Any) -> None:
    if path.exists():
        remove_failed_temp_output(path)
        reporter.to_screen(f"[ffmpeg] Removed stale temp output {path}")


def publish_final_candidate(
    ydl: yt_dlp.YoutubeDL,
    raw_path: Path,
    info: dict[str, Any],
    parts_dir: Path,
    temp_output: Path,
    config: WrapperConfig,
    *,
    download_subtitles: bool,
) -> float:
    subtitle_parts = subtitle_parts_for_publish(ydl, info, parts_dir, enabled=download_subtitles)
    return run_ffmpeg_publish(raw_path, prepare_srt_subtitles(subtitle_parts), temp_output, config)


def download_one(
    ydl: yt_dlp.YoutubeDL,
    ydl_opts: dict[str, Any],
    info: dict[str, Any],
    *,
    config: WrapperConfig,
    download_subtitles: bool,
    overwrites: bool,
) -> None:
    final_path = final_output_path(ydl, info, config)
    final_path.parent.mkdir(parents=True, exist_ok=True)
    if final_path.exists() and not overwrites:
        ydl.to_screen(f"[download] {final_path} has already been downloaded")
        return
    parts_dir = prepare_parts_dir(final_path, info, config)
    temp_output = local_temp_output_path(parts_dir, final_path)
    final_temp = final_publish_temp_path(final_path, info)
    try:
        remove_stale_temp_output(temp_output, ydl)
        remove_stale_temp_output(final_temp, ydl)
        raw_path, download_seconds = raw_source_for_publish(ydl, ydl_opts, info, parts_dir)
        encode_seconds = publish_final_candidate(
            ydl,
            raw_path,
            info,
            parts_dir,
            temp_output,
            config,
            download_subtitles=download_subtitles,
        )
        publish_to_target(temp_output, final_temp, final_path)
        ydl.to_screen(f"[download] Wrote {final_path}")
        report_metrics(
            ydl,
            raw_path=raw_path,
            final_path=final_path,
            download_seconds=download_seconds,
            encode_seconds=encode_seconds,
        )
    except Exception:
        remove_failed_temp_output(temp_output)
        remove_failed_temp_output(final_temp)
        ydl.to_screen(f"[ffmpeg] Kept failed download parts in {parts_dir}")
        raise
    else:
        if not config.keep_source:
            shutil.rmtree(parts_dir, ignore_errors=True)


class LocalReporter:
    def to_screen(self, message: str) -> None:
        print(message, file=sys.stderr)

    def report_warning(self, message: str) -> None:
        print(f"WARNING: {message}", file=sys.stderr)


def encode_local_file(source: Path, config: WrapperConfig, *, overwrites: bool) -> None:
    reporter = LocalReporter()
    final_path = local_output_path(source, config)
    final_path.parent.mkdir(parents=True, exist_ok=True)
    if final_path.exists() and not overwrites:
        reporter.to_screen(f"[download] {final_path} has already been downloaded")
        return
    temp_output = final_path.with_name(f".{final_path.stem}.ffmpeg.tmp{final_path.suffix}")
    try:
        encode_seconds = run_ffmpeg_publish(source, [], temp_output, config)
        os.replace(temp_output, final_path)
        reporter.to_screen(f"[ffmpeg] Wrote {final_path}")
        report_metrics(
            reporter,
            raw_path=source,
            final_path=final_path,
            download_seconds=0.0,
            encode_seconds=encode_seconds,
        )
    except Exception:
        remove_failed_temp_output(temp_output)
        raise


def describe_video(info: dict[str, Any]) -> str:
    video_id = info.get("id") or info.get("display_id") or "unknown-id"
    title = info.get("title")
    return f"{video_id} ({title})" if title else str(video_id)


def report_nonfatal_download_failure(ydl: yt_dlp.YoutubeDL, info: dict[str, Any], exc: Exception) -> None:
    message = f"[ffmpeg] Failed {describe_video(info)}: {exc}"
    report_warning = getattr(ydl, "report_warning", None)
    if callable(report_warning):
        report_warning(message)
    else:
        print(f"WARNING: {message}", file=sys.stderr)


def run_ffmpeg_download(args: list[str], config: WrapperConfig) -> int:
    parsed = yt_dlp.parse_options(args)
    if not parsed.urls:
        print(f"Usage: {Path(sys.argv[0]).name} URL [URL ...] [yt-dlp options]", file=sys.stderr)
        return 2
    ydl_opts = dict(parsed.ydl_opts)
    ydl_opts["extract_flat"] = False
    download_subtitles = is_subtitle_download_enabled(ydl_opts)
    overwrites = ydl_opts.get("overwrites") is True
    download_count = 0
    failure_count = 0
    with yt_dlp.YoutubeDL(ydl_opts) as ydl:
        for url in parsed.urls:
            result = ydl.extract_info(url, download=False)
            if not result:
                return 1
            before = download_count + failure_count
            for info in iter_video_infos(ydl, result):
                try:
                    download_one(
                        ydl,
                        ydl_opts,
                        info,
                        config=config,
                        download_subtitles=download_subtitles,
                        overwrites=overwrites,
                    )
                except Exception as exc:
                    failure_count += 1
                    report_nonfatal_download_failure(ydl, info, exc)
                    continue
                download_count += 1
            if download_count + failure_count == before:
                return 1
    return 1 if failure_count else 0 if download_count else 1


def run_local_encodes(paths: list[Path], config: WrapperConfig) -> int:
    failure_count = 0
    for path in paths:
        try:
            encode_local_file(path, config, overwrites=False)
        except Exception as exc:
            failure_count += 1
            print(f"WARNING: [ffmpeg] Failed {path}: {exc}", file=sys.stderr)
    return 1 if failure_count else 0


def local_input_paths(args: list[str]) -> list[Path] | None:
    if not args or any(arg.startswith("-") for arg in args):
        return None
    paths = [Path(arg).expanduser() for arg in args]
    return paths if all(path.is_file() for path in paths) else None


def ensure_ffmpeg_tools() -> None:
    missing = [tool for tool in ("ffmpeg", "ffprobe") if shutil.which(tool) is None]
    if not missing:
        return
    joined = ", ".join(missing)
    print(f"error: {joined} required for final video publishing. Install ffmpeg.", file=sys.stderr)
    raise SystemExit(127)


def terminate_child_when_parent_dies() -> None:
    if os.name != "posix":
        return
    try:
        libc = ctypes.CDLL(None)
        libc.prctl(1, signal.SIGTERM)
    except Exception:
        return


def file_size(path: Path) -> int:
    try:
        return path.stat().st_size
    except OSError:
        return 0


def human_size(size: int) -> str:
    value = float(size)
    for unit in ("B", "KiB", "MiB", "GiB"):
        if value < 1024 or unit == "GiB":
            return f"{value:.1f} {unit}" if unit != "B" else f"{size} B"
        value /= 1024
    return f"{size} B"


def report_metrics(
    reporter: Any,
    *,
    raw_path: Path,
    final_path: Path,
    download_seconds: float,
    encode_seconds: float,
) -> None:
    raw_size = file_size(raw_path)
    final_size = file_size(final_path)
    ratio = (final_size / raw_size * 100) if raw_size else 0
    reporter.to_screen(
        "[ffmpeg] "
        f"download={download_seconds:.1f}s encode={encode_seconds:.1f}s "
        f"total={download_seconds + encode_seconds:.1f}s "
        f"raw={human_size(raw_size)} final={human_size(final_size)} "
        f"final/raw={ratio:.1f}%"
    )


def main() -> None:
    user_args = sys.argv[1:]
    config, yt_args, show_wrapper_help = split_wrapper_args(user_args)
    if show_wrapper_help:
        print_wrapper_help()
        return
    if not yt_args:
        print(f"Usage: {Path(sys.argv[0]).name} URL [URL ...] [yt-dlp options]", file=sys.stderr)
        print("Tip: run with --help for yt-dlp or --wrapper-help for wrapper options.", file=sys.stderr)
        raise SystemExit(2)
    args = build_args(yt_args)
    if should_delegate(yt_args):
        yt_dlp.main(args)
        return
    ensure_ffmpeg_tools()
    local_paths = local_input_paths(yt_args)
    if local_paths is not None:
        raise SystemExit(run_local_encodes(local_paths, config))
    raise SystemExit(run_ffmpeg_download(args, config))


if __name__ == "__main__":
    main()
