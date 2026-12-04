#!/usr/bin/env bash
# Updates the lockfile after the agent in dependabot-copilot-fix changed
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

before=$(git status --porcelain --untracked-files=all)
if [ "$before" != " M package.json" ]; then
  echo "::error::Arbeidskatalogen skal bare ha endringen i package.json:"
  printf '%s\n' "$before"
  exit 1
fi

if [ "$tool" = pnpm ]; then
  hooks=$(ls -a | grep -E '^\.?pnpmfile\.(c|m)?js$' || true)
  config=$(grep -sElE '^[[:space:]]*"?(pnpmfile|global-?pnpmfile|configDependencies|config-dependencies)"?[[:space:]]*[:=]' \
    pnpm-workspace.yaml .npmrc || true)
  if [ -n "$hooks$config" ]; then
    echo "::error::Repoet har pnpm-hooks eller configDependencies (${hooks}${config:+ $config}). Workflowen oppdaterer ikke lockfila."
    exit 1
  fi
fi

case "$tool" in
  # pnpm uses frozen-lockfile in CI, so turn it off explicitly.
  pnpm)
    corepack enable
    pnpm install --lockfile-only --ignore-scripts --ignore-pnpmfile --no-frozen-lockfile
    ;;
  npm) npm install --package-lock-only --ignore-scripts --no-audit --no-fund ;;
esac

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
