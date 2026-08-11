#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
manifest=""
upstream_override=""
metadata=()

while (($# > 0)); do
  case "$1" in
    --manifest)
      manifest=$2
      shift 2
      ;;
    --upstream)
      upstream_override=$2
      shift 2
      ;;
    --metadata)
      metadata+=("$2")
      shift 2
      ;;
    *)
      echo "unknown option: $1" >&2
      exit 2
      ;;
  esac
done

test -n "$manifest" || {
  echo "--manifest is required" >&2
  exit 2
}

oss_root=${OSS_ROOT:-"$HOME/Personal/Code/OSS"}
manifest_path=$(cd "$(dirname "$manifest")" && pwd)/$(basename "$manifest")

json_value() {
  python3 -c 'import json, sys; value=json.load(open(sys.argv[1])); key=sys.argv[2];
for part in key.split("."): value=value[part]
print(value)' "$manifest_path" "$1"
}

provider_id=$(json_value id)
repository=$(json_value repository)
revision=$(json_value revision)
checkout_name=$(json_value checkout)
vendor_relative=$(json_value vendorRoot)
template_relative=$(json_value templateRoot)
dictionary_relative=$(json_value dictionaryOutput)
upstream_root=${upstream_override:-"$oss_root/$checkout_name"}

if [[ ! -d "$upstream_root/.git" ]]; then
  mkdir -p "$(dirname "$upstream_root")"
  git clone --filter=blob:none "$repository" "$upstream_root"
fi

if ! git -C "$upstream_root" cat-file -e "$revision^{commit}" 2>/dev/null; then
  git -C "$upstream_root" fetch --filter=blob:none origin "$revision"
fi

git -C "$upstream_root" cat-file -e "$revision^{commit}" || {
  echo "revision is unavailable in $upstream_root: $revision" >&2
  exit 2
}

stage=$(mktemp -d "${TMPDIR:-/tmp}/commandworkspace-native-provider.XXXXXX")
trap 'rm -rf "$stage"' EXIT

archive_paths=()
while IFS= read -r path; do
  archive_paths+=("$path")
done < <(python3 -c 'import json, sys; manifest=json.load(open(sys.argv[1])); print(*manifest.get("requiredFiles", []), *manifest.get("sourceFolders", []), sep="\n")' "$manifest_path")

git -C "$upstream_root" archive --format=tar "$revision" "${archive_paths[@]}" \
  | tar -xf - -C "$stage"

vendor_root="$repo_root/$vendor_relative"
rm -rf "$vendor_root"
mkdir -p "$vendor_root"
cp -R "$stage"/. "$vendor_root"/
while IFS= read -r template_file; do
  cp "$repo_root/$template_relative/$template_file" "$vendor_root/$template_file"
done < <(python3 -c 'import json, sys; manifest=json.load(open(sys.argv[1])); print(*manifest.get("templateFiles", []), sep="\n")' "$manifest_path")
sed "s/Revision: recorded by the sync script below/Revision: \`$revision\`/" \
  "$repo_root/$template_relative/PROVENANCE.md" > "$vendor_root/PROVENANCE.md"

generator_args=(
  --upstream "$upstream_root"
  --catalog "$manifest_path"
  --output "$repo_root/$dictionary_relative"
)
for metadata_path in "${metadata[@]}"; do
  generator_args+=(--metadata "$metadata_path")
done
python3 "$repo_root/scripts/generate-native-command-dictionary.py" "${generator_args[@]}"

echo "Synced native provider $provider_id at $revision"
