#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
source_path=${YOUTUBE_DL_WRAPPER_SOURCE:-"$HOME/.dotfiles/.shell-scripts/youtube-dl"}
destination="$repo_root/CommandWorkspace/Resources/ManagedGuestTools/lib/youtube-dl.py"

[ -f "$source_path" ] || {
    printf '%s\n' "youtube-dl wrapper source is missing: $source_path" >&2
    exit 2
}

cp "$source_path" "$destination"
chmod 644 "$destination"
printf '%s\n' "synced $source_path -> $destination"
