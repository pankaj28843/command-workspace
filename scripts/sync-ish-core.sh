#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
user_home=${HOME}
ish_root=${ISH_ROOT:-"$user_home/Personal/Code/OSS/ish"}
manifest_path="$repo_root/docs/oss/embedded-sources.json"
manifest_value() {
    python3 -c 'import json, sys
manifest=json.load(open(sys.argv[1], encoding="utf-8"))
value=manifest
for part in sys.argv[2].split("."):
    value=value[part]
print("\n".join(value) if isinstance(value, list) else value)' \
        "$manifest_path" "$1"
}

ish_revision=$(manifest_value components.ish-core.revision)
import_paths=$(manifest_value components.ish-core.importPaths)
generated_inputs=$(manifest_value components.ish-core.generatedInputs)
ish_build_root=${ISH_BUILD_DIR:-"$ish_root/build"}
vendor_root="$repo_root/CommandWorkspace/Runtime/Vendor/ish-core"
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/commandworkspace-ish-core.XXXXXX")

cleanup() {
    rm -rf "$staging_root"
}
trap cleanup EXIT INT TERM

fail() {
    printf '%s\n' "sync-ish-core: $*" >&2
    exit 2
}

command -v git >/dev/null 2>&1 || fail "git is required"
command -v tar >/dev/null 2>&1 || fail "tar is required"
command -v rsync >/dev/null 2>&1 || fail "rsync is required"
[ -f "$manifest_path" ] || fail "missing embedded OSS manifest: $manifest_path"
[ -d "$ish_root/.git" ] || fail "missing iSH checkout: $ish_root"
[ -d "$vendor_root" ] || fail "missing checked-in vendor directory: $vendor_root"

actual_revision=$(git -C "$ish_root" rev-parse HEAD)
[ "$actual_revision" = "$ish_revision" ] || fail "checkout is at $actual_revision; expected pinned revision $ish_revision"

for generated in $generated_inputs; do
    [ -f "$ish_build_root/$generated" ] || fail "missing generated input: $ish_build_root/$generated; run make oss-ish-host-build"
done

# These are complete upstream source directories. Adding a file below one of
# them does not require changing this script; changing the directory boundary
# does require an intentional review.
git -C "$ish_root" archive --format=tar "$ish_revision" $import_paths \
    | tar -xf - -C "$staging_root"

mv "$staging_root/README.md" "$staging_root/UPSTREAM-README.md"
for generated in $generated_inputs; do
    mkdir -p "$staging_root/$(dirname "$generated")"
    cp "$ish_build_root/$generated" "$staging_root/$generated"
done
cp "$vendor_root/PROVENANCE.md" "$staging_root/PROVENANCE.md"

rsync -a --delete "$staging_root/" "$vendor_root/"
printf '%s\n' "synced iSH source directories at $ish_revision into $vendor_root"
