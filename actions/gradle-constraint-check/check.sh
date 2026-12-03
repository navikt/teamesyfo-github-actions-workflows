#!/usr/bin/env bash
# Resolves the checked configurations twice, with and without the checked
# constraints, and writes the comparison to $CONSTRAINT_CHECK_FINDINGS.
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
run_gradle false "$reports/with"
echo "::endgroup::"

echo "::group::Resolve without the checked constraints"
run_gradle true "$reports/without"
echo "::endgroup::"

node "$script_dir/constraint-check.js" compare "$reports/with" "$reports/without" "$findings"
