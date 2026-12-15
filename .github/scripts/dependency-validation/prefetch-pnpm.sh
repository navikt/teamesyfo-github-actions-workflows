#!/usr/bin/env bash
# Run in the clean directory created by install-pnpm.sh.
set -euo pipefail
xargs -r -n 32 pnpm --config.ignore-scripts=true --config.ignore-pnpmfile=true store add < packages

version=$(pnpm --version)
case "$version" in
  10.* | 11.*) registry_cache=v11/metadata-full/npm.pkg.github.com ;;
  12.*) registry_cache=v11/metadata-full/https%3A+npm.pkg.github.com ;;
  *) echo "::error::Unsupported pnpm metadata cache version: $version"; exit 1 ;;
esac

# pnpm uses complete registry metadata to enforce minimumReleaseAge. Its
# metadata cache is keyed differently in pnpm 12 than in pnpm 11.
cache="${pnpm_config_cache_dir:?}/$registry_cache"
while IFS= read -r spec; do
  name=${spec%@*}
  file="$cache/$name.jsonl"
  if [[ ! -f "$file" ]]; then
    mkdir -p "$cache/${name%/*}"
    {
      printf '{}\n'
      curl --fail --silent --show-error --max-time 40 --retry 2 \
        --header "Authorization: Bearer $NPM_AUTH_TOKEN" --header 'Accept: application/json' \
        "https://npm.pkg.github.com/${name/\//%2F}" |
        jq -ce --arg name "$name" 'select(.name == $name and (.time | type == "object"))'
    } > "$file.tmp"
    mv "$file.tmp" "$file"
  fi
done < packages
