#!/usr/bin/env bash
# Prepare a clean directory for the registry step, without a token.
set -euo pipefail
base=$(git merge-base --all HEAD "$HEAD_SHA")
[[ "$base" =~ ^[0-9a-f]{40}$ ]]
git checkout --quiet --detach "$base"
tools="$GITHUB_WORKSPACE/workflow/actions/dependabot-automerge/copilot-fix"
for file in package.json pnpm-lock.yaml; do
  mode=$(git ls-tree "$base" -- "$file" | cut -d' ' -f1)
  [[ "$mode" =~ ^100(644|755)$ && "$(git ls-tree "$HEAD_SHA" -- "$file" | cut -d' ' -f1)" = "$mode" ]]
done
# Changes to normal application sources, Nais manifests and workflow
# definitions do not affect the dependency install. Other package/workspace
# inputs need review.
ignored=(':(top,exclude)package.json' ':(top,exclude)pnpm-lock.yaml' ':(top,glob,exclude).github/workflows/*' ':(top,glob,exclude)nais/**' ':(top,glob,exclude).nais/**')
for ext in ts tsx js jsx css scss; do ignored+=(":(top,glob,exclude)src/**/*.$ext"); done
git diff --quiet "$base" "$HEAD_SHA" -- . "${ignored[@]}" || {
  echo "::error::Pakkeoppsettet har endret seg. Installasjonen krever manuell kontroll."
  exit 1
}
tmp="$RUNNER_TEMP/validation-packages"
mkdir "$tmp"
git cat-file blob "$HEAD_SHA:package.json" > "$RUNNER_TEMP/validation-manifest"
GITHUB_OUTPUT="$RUNNER_TEMP/validation-selection" node "$tools/package-json.js" package.json "$RUNNER_TEMP/validation-manifest" .
grep -Fqx 'lockfile=pnpm-lock.yaml' "$RUNNER_TEMP/validation-selection"
ruby "$tools/check-pnpm-config.rb"
jq -ec '{private: true, packageManager: (.packageManager | select(startswith("pnpm@")))}' package.json > "$tmp/package.json"
git cat-file blob "$HEAD_SHA:pnpm-lock.yaml" | ruby "$GITHUB_WORKSPACE/workflow/.github/scripts/dependency-validation/registry-packages.rb" > "$tmp/packages"
cat > "$tmp/.npmrc" <<'CONFIG'
@navikt:registry=https://npm.pkg.github.com/
@nais:registry=https://npm.pkg.github.com/
//npm.pkg.github.com/:_authToken=${NPM_AUTH_TOKEN}
CONFIG
