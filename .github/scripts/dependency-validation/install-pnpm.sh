#!/usr/bin/env bash
# Run in the default-branch checkout. Only reviewed registry configuration
# and validated manifests are exposed to the read-only packages token.
set -euo pipefail
base=$(git merge-base --all HEAD "$HEAD_SHA")
[[ "$base" =~ ^[0-9a-f]{40}$ ]]
git checkout --quiet --detach "$base"
tools="$GITHUB_WORKSPACE/workflow/actions/dependabot-automerge/copilot-fix"
for file in package.json pnpm-lock.yaml; do
  mode=$(git ls-tree "$base" -- "$file" | cut -d' ' -f1)
  [[ "$mode" =~ ^100(644|755)$ && "$(git ls-tree "$HEAD_SHA" -- "$file" | cut -d' ' -f1)" = "$mode" ]]
done
# Changes to normal application sources and workflow definitions do not
# affect the dependency install. Other package/workspace inputs need review.
ignored=(':(top,exclude)package.json' ':(top,exclude)pnpm-lock.yaml' ':(top,glob,exclude).github/workflows/*')
for ext in ts tsx js jsx css scss; do ignored+=(":(top,glob,exclude)src/**/*.$ext"); done
git diff --quiet "$base" "$HEAD_SHA" -- . "${ignored[@]}" || {
  echo "::error::Pakkeoppsettet har endret seg. Installasjonen krever manuell kontroll."
  exit 1
}
tmp=$(mktemp -d "$RUNNER_TEMP/validation-install.XXXXXX")
git cat-file blob "$HEAD_SHA:package.json" > "$tmp/manifest"
GITHUB_OUTPUT="$tmp/selection" node "$tools/package-json.js" package.json "$tmp/manifest" .
grep -Fqx 'lockfile=pnpm-lock.yaml' "$tmp/selection"
ruby "$tools/check-pnpm-config.rb"
if ! cmp -s package.json "$tmp/manifest"; then
  cp "$tmp/manifest" package.json
  GITHUB_OUTPUT=/dev/null bash "$tools/lockfile.sh" pnpm pnpm-lock.yaml
fi
[[ "$(git hash-object --no-filters pnpm-lock.yaml)" = "$(git rev-parse "$HEAD_SHA:pnpm-lock.yaml")" ]] || {
  echo "::error::Lockfila på PR-committen kunne ikke gjenskapes. Installasjonen er stoppet."
  exit 1
}
corepack pnpm install --frozen-lockfile --ignore-scripts --ignore-pnpmfile
git restore --source="$base" --worktree -- package.json pnpm-lock.yaml
