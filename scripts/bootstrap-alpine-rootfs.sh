#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
user_home=${HOME}
ish_root=${ISH_ROOT:-"$user_home/Personal/Code/OSS/ish"}
embedded_manifest="$repo_root/docs/oss/embedded-sources.json"
[ -f "$embedded_manifest" ] || {
    printf '%s\n' "bootstrap-alpine-rootfs: missing embedded OSS manifest: $embedded_manifest" >&2
    exit 2
}

manifest_value() {
    python3 -c 'import json, sys
manifest=json.load(open(sys.argv[1], encoding="utf-8"))
value=manifest
for part in sys.argv[2].split("."):
    value=value[part]
print(" ".join(value) if isinstance(value, list) else value)' \
        "$embedded_manifest" "$1"
}

alpine_version=${ALPINE_VERSION:-$(manifest_value components.alpine-rootfs.version)}
alpine_url=${ALPINE_URL:-$(manifest_value components.alpine-rootfs.archiveUrl)}
alpine_sha256=${ALPINE_SHA256:-$(manifest_value components.alpine-rootfs.sha256)}
rootfs_packages=${ROOTFS_PACKAGES:-$(manifest_value components.alpine-rootfs.rootfsPackages)}
uv_version=${UV_VERSION:-$(manifest_value components.uv.version)}
uv_wheel_name=${UV_WHEEL_NAME:-$(manifest_value components.uv.artifact.wheelFilename)}
uv_wheel_sha256=${UV_WHEEL_SHA256:-$(manifest_value components.uv.artifact.wheelSha256)}
install_packages=${ROOTFS_INSTALL_PACKAGES:-1}
python_fixture_root="$repo_root/scripts/fixtures/cw-proof"
cache_root="$repo_root/.build/alpine"
archive_path="$cache_root/alpine-minirootfs-$alpine_version-x86.tar.gz"
rootfs_root="$repo_root/CommandWorkspace/Runtime/Rootfs/Alpine-$alpine_version-x86"
recovery_root="$repo_root/.build/rootfs-recovery"
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/commandworkspace-rootfs.XXXXXX")

cleanup() {
    rm -rf "$staging_root"
}
trap cleanup EXIT INT TERM

fail() {
    printf '%s\n' "bootstrap-alpine-rootfs: $*" >&2
    exit 2
}

command -v curl >/dev/null 2>&1 || fail "curl is required"
command -v shasum >/dev/null 2>&1 || fail "shasum is required"
command -v tar >/dev/null 2>&1 || fail "tar is required"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"
[ -d "$python_fixture_root" ] || fail "missing Python proof fixture: $python_fixture_root"
fakefsify="$ish_root/build/tools/fakefsify"
[ -x "$fakefsify" ] || fail "missing $fakefsify; run make oss-ish-host-build"
ish="$ish_root/build/ish"
[ -x "$ish" ] || fail "missing $ish; run make oss-ish-host-build"

mkdir -p "$cache_root"
if [ ! -f "$archive_path" ]; then
    download_path="$archive_path.download"
    rm -f "$download_path"
    curl --fail --location --retry 3 --output "$download_path" "$alpine_url"
    mv "$download_path" "$archive_path"
fi

actual_sha256=$(shasum -a 256 "$archive_path" | awk '{print $1}')
[ "$actual_sha256" = "$alpine_sha256" ] || fail "checksum mismatch for $archive_path"

if [ -e "$rootfs_root" ] && [ "${ROOTFS_REFRESH:-0}" != 1 ]; then
    [ -f "$rootfs_root/meta.db" ] && [ -d "$rootfs_root/data" ] || \
        fail "existing rootfs is incomplete; use ROOTFS_REFRESH=1 to preserve it and rebuild"
    printf '%s\n' "rootfs already present: $rootfs_root"
    exit 0
fi

unpacked_root="$staging_root/alpine"
mkdir -p "$unpacked_root"
tar -xzf "$archive_path" -C "$unpacked_root"
mkdir -p "$unpacked_root/home/workspace"
mkdir -p "$unpacked_root/usr/local/share/commandworkspace/python"
mkdir -p "$unpacked_root/usr/local/bin"
mkdir -p "$unpacked_root/usr/local/lib/commandworkspace"
mkdir -p "$unpacked_root/etc/yt-dlp"
bootstrap_tool="$repo_root/scripts/pypi-tool-bootstrap.py"
uv_launcher="$repo_root/scripts/uv-launcher.sh"
python_tool_runtime="$repo_root/CommandWorkspace/Resources/ManagedGuestTools/lib"
python_tool_shim="$repo_root/scripts/python-tool-shim.sh"
[ -f "$bootstrap_tool" ] || fail "missing PyPI tool bootstrap: $bootstrap_tool"
[ -f "$uv_launcher" ] || fail "missing uv launcher: $uv_launcher"
[ -d "$python_tool_runtime" ] || fail "missing Python tool runtime: $python_tool_runtime"
[ -f "$python_tool_shim" ] || fail "missing Python tool shim: $python_tool_shim"
cp "$bootstrap_tool" "$unpacked_root/usr/local/lib/commandworkspace/pypi-tool-bootstrap.py"
cp -R "$python_tool_runtime" \
    "$unpacked_root/usr/local/lib/commandworkspace/python-tool-runtime"
cp "$python_tool_shim" "$unpacked_root/usr/local/lib/commandworkspace/python-tool-shim"
cp "$uv_launcher" "$unpacked_root/usr/local/bin/uv"
cp "$uv_launcher" "$unpacked_root/usr/local/bin/uvx"
chmod 755 \
    "$unpacked_root/usr/local/lib/commandworkspace/pypi-tool-bootstrap.py" \
    "$unpacked_root/usr/local/lib/commandworkspace/python-tool-runtime/uvx-tool-runner.py" \
    "$unpacked_root/usr/local/lib/commandworkspace/python-tool-shim" \
    "$unpacked_root/usr/local/bin/uv" \
    "$unpacked_root/usr/local/bin/uvx"
python3 "$bootstrap_tool" \
    --package uv \
    --mode uv \
    --version "$uv_version" \
    --wheel-name "$uv_wheel_name" \
    --wheel-sha256 "$uv_wheel_sha256" \
    --output "$unpacked_root/usr/local/lib/commandworkspace/uv/bundled"
cp "$unpacked_root/usr/local/lib/commandworkspace/python-tool-shim" \
    "$unpacked_root/usr/local/bin/yt-dlp"
chmod 755 "$unpacked_root/usr/local/bin/yt-dlp"
printf '%s\n' '--extractor-args youtube:player_client=android' > "$unpacked_root/etc/yt-dlp/config"
cp -R "$python_fixture_root" \
    "$unpacked_root/usr/local/share/commandworkspace/python/cw-proof"
python3 "$repo_root/scripts/build-python-proof-wheel.py" \
    "$python_fixture_root" \
    "$unpacked_root/usr/local/share/commandworkspace/python/cw-proof"

prepared_archive="$staging_root/alpine-with-workspace-home.tar.gz"
tar -czf "$prepared_archive" -C "$unpacked_root" .

staged_rootfs="$staging_root/rootfs"
"$fakefsify" "$prepared_archive" "$staged_rootfs"
[ -f "$staged_rootfs/meta.db" ] || fail "fakefsify did not produce meta.db"
[ -d "$staged_rootfs/data" ] || fail "fakefsify did not produce data/"

if [ "$install_packages" = 1 ]; then
    # fakefsify creates the host-visible index database. Package installation
    # must happen through the guest so the database sees every new file.
    # shellcheck disable=SC2086
    set -- $rootfs_packages
    "$ish" -f "$staged_rootfs" /bin/sh -c '
        set -eu
        printf "%s\n" "nameserver 1.1.1.1" "nameserver 8.8.8.8" > /etc/resolv.conf
        apk update
        apk add "$@"
        apk info -vv > /etc/commandworkspace-packages.txt
        rm -rf /var/cache/apk/*
    ' commandworkspace-bootstrap "$@"
else
    printf '%s\n' "skipping package provisioning (ROOTFS_INSTALL_PACKAGES=$install_packages)"
fi

new_rootfs="$staging_root/Alpine-$alpine_version-x86"
mv "$staged_rootfs" "$new_rootfs"
mkdir -p "$(dirname -- "$rootfs_root")"

if [ -e "$rootfs_root" ]; then
    recovery_path="$recovery_root/Alpine-$alpine_version-x86-$(date +%Y%m%dT%H%M%S)"
    mkdir -p "$recovery_root"
    mv "$rootfs_root" "$recovery_path"
    printf '%s\n' "preserved previous rootfs at $recovery_path"
fi

mv "$new_rootfs" "$rootfs_root"
printf '%s\n' "bootstrapped Alpine $alpine_version x86 rootfs at $rootfs_root"
