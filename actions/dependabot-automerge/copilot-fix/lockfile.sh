#!/usr/bin/env bash
# Prepares the lockfile before dependabot-copilot-fix pushes a change to
# package.json. Runs in a checkout of the validated commit where only
# package.json differs, so no other file from the agent can affect the package
# manager. Installs nothing and runs no scripts or pnpm hooks. Refuses a pnpm
# repository with hooks or config dependencies, because pnpm would run their
# code. Writes changed=true|false to GITHUB_OUTPUT.
# See docs/dependabot-copilot-fix.md.
#
# lockfile.sh <pnpm|npm> <pnpm-lock.yaml|package-lock.json>
set -euo pipefail

tool=$1
lockfile=$2
case "$tool:$lockfile" in
  pnpm:pnpm-lock.yaml | npm:package-lock.json) ;;
  *) echo "::error::Ukjent verktøy eller lockfil: $tool $lockfile"; exit 1 ;;
esac

for file in package.json "$lockfile"; do
  if [ ! -f "$file" ] || [ -L "$file" ] || ! git ls-files --error-unmatch -- "$file" >/dev/null; then
    echo "::error::$file må være en vanlig, versjonert fil."
    exit 1
  fi
done
manifest=$(git hash-object --no-filters package.json)
before=$(git status --porcelain --untracked-files=all)
if [ "$before" != " M package.json" ]; then
  echo "::error::Arbeidskatalogen skal bare ha endringen i package.json:"
  printf '%s\n' "$before"
  exit 1
fi

case "$tool" in
  # pnpm uses frozen-lockfile in CI, so turn it off explicitly.
  pnpm)
    ruby "$(dirname "$0")/check-pnpm-config.rb"
    COREPACK_ENV_FILE=0 COREPACK_ENABLE_UNSAFE_CUSTOM_URLS=0 COREPACK_DEFAULT_TO_LATEST=0 \
      corepack pnpm install --lockfile-only --ignore-scripts --ignore-pnpmfile --no-frozen-lockfile
    ;;
  npm) npm install --package-lock=true --package-lock-only --ignore-scripts --no-audit --no-fund ;;
esac

if [ ! -f "$lockfile" ] || [ -L "$lockfile" ] || [ "$(git hash-object --no-filters package.json)" != "$manifest" ]; then
  echo "::error::$tool endret package.json eller erstattet lockfila."
  exit 1
fi
after=$(git status --porcelain --untracked-files=all)
case "$after" in
  " M package.json") changed=false ;;
  " M package.json"$'\n'" M $lockfile" | " M $lockfile"$'\n'" M package.json") changed=true ;;
  *)
    echo "::error::$tool endret andre filer enn package.json og $lockfile:"
    printf '%s\n' "$after"
    exit 1
    ;;
esac
echo "changed=$changed" >> "${GITHUB_OUTPUT:-/dev/null}"
echo "Lockfila er endret: $changed"
