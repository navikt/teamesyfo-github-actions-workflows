#!/usr/bin/env bash
# Run in the clean directory created by install-pnpm.sh.
set -euo pipefail
xargs -r -n 32 corepack pnpm --config.ignore-scripts=true --config.ignore-pnpmfile=true store add < packages

# pnpm 11 stores tarballs separately from the full registry metadata used
# to enforce minimumReleaseAge. Seed that cache from GitHub's full response.
cache="${pnpm_config_cache_dir:?}/v11/metadata-full/npm.pkg.github.com"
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
