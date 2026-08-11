#!/bin/sh
set -eu

command_name=${0##*/}
exec python3 /usr/local/lib/commandworkspace/python-tool-runtime/uvx-tool-runner.py \
    "$command_name" "$@"
