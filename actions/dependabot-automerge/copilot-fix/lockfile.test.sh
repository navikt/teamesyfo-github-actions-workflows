#!/usr/bin/env bash
# Tests lockfile.sh with npm and pnpm against the public registry.
# bash actions/dependabot-automerge/copilot-fix/lockfile.test.sh
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/lockfile.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

fail() {
  echo "::error::$1"
  failures=$((failures + 1))
}

# A repository with left-pad and is-number in package.json and the lockfile.
# The preinstall script shows whether the package manager ran scripts.
fixture() {
  local tool=$1 dir=$2
  mkdir -p "$dir"
  cd "$dir"
  git init -q
  local manager=
  [ "$tool" = pnpm ] && manager='"packageManager": "pnpm@10.12.1",'
  cat > package.json <<EOF
{
  "name": "fixture",
  "private": true,
  $manager
  "scripts": { "preinstall": "touch scripts-ran" },
  "dependencies": { "left-pad": "1.3.0", "is-number": "7.0.0" }
}
EOF
  case "$tool" in
    pnpm) corepack pnpm install --lockfile-only --ignore-scripts > /dev/null ;;
    npm) npm install --package-lock-only --ignore-scripts --no-audit --no-fund > /dev/null ;;
  esac
  git add -A
  git -c user.name=test -c user.email=test@example.com commit -qm fixture
}

remove_left_pad() {
  node -e 'const fs = require("fs"); const p = JSON.parse(fs.readFileSync("package.json")); delete p.dependencies["left-pad"]; fs.writeFileSync("package.json", JSON.stringify(p, null, 2) + "\n")'
}

for case in pnpm:pnpm-lock.yaml npm:package-lock.json; do
  tool=${case%%:*}
  lockfile=${case#*:}

  fixture "$tool" "$work/$tool-removed"
  remove_left_pad
  out="$work/$tool-removed.out"
  if ! GITHUB_OUTPUT="$out" "$script" "$tool" "$lockfile"; then
    fail "$tool: lockfile.sh failed on a removed dependency"
  else
    grep -qx 'changed=true' "$out" || fail "$tool: expected changed=true"
    grep -q 'left-pad' "$lockfile" && fail "$tool: left-pad is still in $lockfile"
    grep -q 'is-number' "$lockfile" || fail "$tool: is-number is missing from $lockfile"
    [ ! -e scripts-ran ] || fail "$tool: the preinstall script ran"
    [ ! -e node_modules ] || fail "$tool: node_modules was created"
  fi

  fixture "$tool" "$work/$tool-other-file"
  remove_left_pad
  echo "module.exports = {}" > .pnpmfile.cjs
  if GITHUB_OUTPUT=/dev/null "$script" "$tool" "$lockfile" > /dev/null 2>&1; then
    fail "$tool: lockfile.sh ran with another changed file"
  fi
done

# A hook that the repository itself has committed would run with the token.
hook='require("fs").writeFileSync("hook-ran", ""); module.exports = {}'
for setup in "pnpmfile:.pnpmfile.cjs" "pnpmfile:pnpmfile.mjs" "workspace:pnpm-workspace.yaml"; do
  kind=${setup%%:*}
  file=${setup#*:}
  dir="$work/pnpm-$kind-${file//\//_}"
  fixture pnpm "$dir"
  case "$kind" in
    pnpmfile) echo "$hook" > "$file" ;;
    workspace) printf 'configDependencies:\n  some-config: "1.0.0+sha512-x"\n' > "$file" ;;
  esac
  git add -A
  git -c user.name=test -c user.email=test@example.com commit -qm hook
  remove_left_pad
  if GITHUB_OUTPUT=/dev/null "$script" pnpm pnpm-lock.yaml > /dev/null 2>&1; then
    fail "pnpm: lockfile.sh ran with a committed $file"
  fi
  [ ! -e hook-ran ] || fail "pnpm: the hook in $file ran"
done

if [ "$failures" -gt 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "lockfile.sh: all tests passed"
