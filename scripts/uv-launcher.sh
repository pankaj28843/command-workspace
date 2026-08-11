#!/bin/sh
set -eu

invoked_as=${0##*/}
bundle_root=/usr/local/lib/commandworkspace/uv/bundled
user_root=${HOME:-/tmp}/.local/share/commandworkspace/uv
bootstrap=/usr/local/lib/commandworkspace/pypi-tool-bootstrap.py
python_tool_runner=/usr/local/lib/commandworkspace/python-tool-runtime/uvx-tool-runner.py

if [ "$invoked_as" = uv ] && [ "${1:-}" = self ] && [ "${2:-}" = update ]; then
    python3 "$bootstrap" \
        --package uv \
        --mode uv \
        --output "$user_root"
    exit 0
fi

active_root=""
if [ -f "$user_root/current-version" ]; then
    version=$(sed -n '1p' "$user_root/current-version")
    if [ -x "$user_root/versions/$version/bin/$invoked_as" ]; then
        active_root="$user_root/versions/$version"
    fi
fi
if [ -z "$active_root" ] && [ -f "$bundle_root/current-version" ]; then
    version=$(sed -n '1p' "$bundle_root/current-version")
    if [ -x "$bundle_root/versions/$version/bin/$invoked_as" ]; then
        active_root="$bundle_root/versions/$version"
    fi
fi

if [ "$invoked_as" = uvx ]; then
    if [ -n "$active_root" ]; then
        # The official binary owns normal uvx semantics. The iSH guest's
        # current uv tool runner can terminate with SIGILL before it launches
        # a tool; only then use the package-shaped Python fallback.
        set +e
        "$active_root/bin/uvx" "$@"
        status=$?
        set -e
        if [ "$status" -ne 132 ] || [ ! -x "$python_tool_runner" ]; then
            exit "$status"
        fi
        printf '%s\n' "uvx: guest uv could not execute this tool; using the Python package fallback" >&2
    fi
    if [ -x "$python_tool_runner" ]; then
        exec python3 "$python_tool_runner" "$@"
    fi
fi

if [ -z "$active_root" ]; then
    printf '%s\n' "$invoked_as: no compatible bundled release is installed" >&2
    exit 127
fi

exec "$active_root/bin/$invoked_as" "$@"
