#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
oss_root=${OSS_ROOT:-"$HOME/Personal/Code/OSS"}
upstream_root=${IOS_SYSTEM_ROOT:-"$oss_root/ios_system"}

exec "$repo_root/scripts/sync-native-provider.sh" \
  --manifest "$repo_root/scripts/ios-system-native-catalog.json" \
  --upstream "$upstream_root" \
  --metadata "$oss_root/a-shell/Resources/commandDictionary.plist"
