#!/usr/bin/env bash
# Prepare a clean directory for the registry step, without a token.
set -euo pipefail
base=$(git merge-base --all HEAD "$HEAD_SHA")
[[ "$base" =~ ^[0-9a-f]{40}$ ]]
git checkout --quiet --detach "$base"
tools="$GITHUB_WORKSPACE/workflow/actions/dependabot-automerge/copilot-fix"
# Changes to source files, Nais manifests and workflow definitions do not
# affect the dependency install. Each changed package.json in the workspace
# may only update or remove dependencies. Other package inputs need review.
GITHUB_OUTPUT="$RUNNER_TEMP/validation-selection" node "$tools/manifests.js" "$base" "$HEAD_SHA" "$RUNNER_TEMP/validation-manifests" --workflows || {
  echo "::error::Pakkeoppsettet har endret seg. Installasjonen krever manuell kontroll."
  exit 1
}
grep -Fqx 'lockfile=pnpm-lock.yaml' "$RUNNER_TEMP/validation-selection"
tmp="$RUNNER_TEMP/validation-packages"
mkdir "$tmp"
ruby "$tools/check-pnpm-config.rb"
jq -ec '{private: true, packageManager: (.packageManager | select(startswith("pnpm@")))}' package.json > "$tmp/package.json"
git cat-file blob "$HEAD_SHA:pnpm-lock.yaml" | ruby "$GITHUB_WORKSPACE/workflow/.github/scripts/dependency-validation/registry-packages.rb" > "$tmp/packages"
cat > "$tmp/.npmrc" <<'CONFIG'
@navikt:registry=https://npm.pkg.github.com/
@nais:registry=https://npm.pkg.github.com/
//npm.pkg.github.com/:_authToken=${NPM_AUTH_TOKEN}
CONFIG
