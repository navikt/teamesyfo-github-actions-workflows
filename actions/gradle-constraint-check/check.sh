#!/usr/bin/env bash
# Resolves the checked configurations once with all constraints, and once more
# for each checked module that has a constraint, without the constraints on
# that module only. Writes the comparison to $CONSTRAINT_CHECK_FINDINGS.
# See docs/gradle-constraint-check.md.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gradle_command="${GRADLE_COMMAND:-./gradlew}"
project_dir="${GRADLE_PROJECT_DIR:-.}"
findings="${CONSTRAINT_CHECK_FINDINGS:?CONSTRAINT_CHECK_FINDINGS must be set}"
: "${CONSTRAINT_CHECK_MODULES:?CONSTRAINT_CHECK_MODULES must be set}"
: "${CONSTRAINT_CHECK_CONFIGURATIONS:?CONSTRAINT_CHECK_CONFIGURATIONS must be set}"
export CONSTRAINT_CHECK_MODULES CONSTRAINT_CHECK_CONFIGURATIONS

reports="$(mktemp -d)"
trap 'rm -rf "$reports"' EXIT

run_gradle() {
  local remove="$1" output_dir="$2"
  CONSTRAINT_CHECK_REMOVE="$remove" CONSTRAINT_CHECK_OUTPUT_DIR="$output_dir" \
    "$gradle_command" -p "$project_dir" --quiet --no-configuration-cache \
    --init-script "$script_dir/constraint-report.init.gradle" constraintCheckReport
}

echo "::group::Resolve with constraints"
run_gradle "" "$reports/with"
echo "::endgroup::"

status=0
declared_list="$(node "$script_dir/constraint-check.js" declared "$reports/with" "$findings")" || status=$?
if [[ "$status" -eq 3 ]]; then
  echo "::warning::Gradle could not resolve every checked configuration. No constraint is recommended for removal."
  exit 0
elif [[ "$status" -ne 0 ]]; then
  exit "$status"
fi
declared=()
if [[ -n "$declared_list" ]]; then
  mapfile -t declared <<<"$declared_list"
fi
without_dirs=()
for i in "${!declared[@]}"; do
  echo "::group::Resolve without the constraints on ${declared[$i]}"
  run_gradle "${declared[$i]}" "$reports/without-$i"
  echo "::endgroup::"
  without_dirs+=("$reports/without-$i")
done

node "$script_dir/constraint-check.js" compare "$reports/with" "$findings" "${without_dirs[@]}"
