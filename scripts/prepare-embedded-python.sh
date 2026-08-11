#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
oss_root=${OSS_ROOT:-"$HOME/Personal/Code/OSS"}
support_root=${PYTHON_APPLE_SUPPORT_ROOT:-"$oss_root/Python-Apple-support"}
python_version=${PYTHON_VERSION:-3.14}
manifest_path="$repo_root/docs/oss/embedded-sources.json"

manifest_value() {
    python3 -c 'import json, sys
manifest=json.load(open(sys.argv[1], encoding="utf-8"))
value=manifest
for part in sys.argv[2].split("."):
    value=value[part]
print(value)' "$manifest_path" "$1"
}

expected_revision=$(manifest_value components.python-apple-support.revision)
expected_version=$(manifest_value components.python-apple-support.version)
[ "$python_version" = "$expected_version" ] || {
    echo "PYTHON_VERSION=$python_version disagrees with embedded OSS manifest $expected_version" >&2
    exit 2
}
[ -d "$support_root/.git" ] || {
    echo "missing Python Apple support checkout: $support_root" >&2
    exit 2
}
actual_revision=$(git -C "$support_root" rev-parse HEAD)
[ "$actual_revision" = "$expected_revision" ] || {
    echo "Python Apple support checkout is at $actual_revision; expected $expected_revision" >&2
    exit 2
}

source_root="$support_root/support/$python_version/iOS/Python.xcframework"
stage_root="$repo_root/.build/EmbeddedPython"
framework_stage="$stage_root/Python.xcframework"

for required in "$source_root/Info.plist" "$source_root/build/utils.sh" \
    "$source_root/ios-arm64/Python.framework/Python" \
    "$source_root/ios-arm64/lib-arm64/python${python_version}/lib-dynload" \
    "$source_root/ios-arm64_x86_64-simulator/Python.framework/Python" \
    "$source_root/ios-arm64_x86_64-simulator/lib-arm64/python${python_version}/lib-dynload"; do
    if [ ! -e "$required" ]; then
        echo "missing Python Apple support artifact: $required" >&2
        exit 2
    fi
done

mkdir -p "$stage_root"
rsync -a --delete \
    --exclude '__pycache__/' \
    --exclude "lib/python${python_version}/test/" \
    --exclude "lib/python${python_version}/idlelib/" \
    --exclude "lib/python${python_version}/tkinter/" \
    --exclude "lib/python${python_version}/turtledemo/" \
    "$source_root/" "$framework_stage/"

# An older staging layout copied one platform's raw extension modules as app
# resources. The official installer now selects the active Xcode platform and
# converts every extension into a signed framework at build time.
rm -rf "$stage_root/python"

cat > "$stage_root/PROVENANCE.md" <<EOF
# Embedded Python provenance

- Source checkout: $support_root
- Python support version: $python_version
- Runtime slices: iOS ARM64 device and simulator
- Prepared by: scripts/prepare-embedded-python.sh

The framework and extension modules are copied from the pinned local
Python-Apple-support checkout. Its official build utility selects the current
Xcode platform, moves extension modules into signed frameworks, and writes the
import redirects required by CPython on iOS. The staged archive omits CPython's
tests, idle, tkinter, and bytecode caches; the full checkout remains under the
workspace's persistent OSS root for inspection and rebuilds.
EOF

echo "  framework: $framework_stage"
