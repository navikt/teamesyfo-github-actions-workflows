#!/usr/bin/env bash
# Resolves the checked configurations twice, with and without the checked
# constraints, and writes the comparison to $CONSTRAINT_CHECK_WORK_DIR/findings.json.
# See docs/gradle-constraint-check.md.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gradle_command="${GRADLE_COMMAND:-./gradlew}"
project_dir="${GRADLE_PROJECT_DIR:-.}"
work_dir="${CONSTRAINT_CHECK_WORK_DIR:?CONSTRAINT_CHECK_WORK_DIR must be set}"
: "${CONSTRAINT_CHECK_MODULES:?CONSTRAINT_CHECK_MODULES must be set}"
: "${CONSTRAINT_CHECK_CONFIGURATIONS:?CONSTRAINT_CHECK_CONFIGURATIONS must be set}"
export CONSTRAINT_CHECK_MODULES CONSTRAINT_CHECK_CONFIGURATIONS

rm -rf "$work_dir"
mkdir -p "$work_dir"

run_gradle() {
  local remove="$1" output_dir="$2"
  CONSTRAINT_CHECK_REMOVE="$remove" CONSTRAINT_CHECK_OUTPUT_DIR="$output_dir" \
    "$gradle_command" -p "$project_dir" --quiet --no-configuration-cache \
    --init-script "$script_dir/constraint-report.init.gradle" constraintCheckReport
}

echo "::group::Resolve with constraints"
run_gradle false "$work_dir/with"
echo "::endgroup::"

echo "::group::Resolve without the checked constraints"
run_gradle true "$work_dir/without"
echo "::endgroup::"

node "$script_dir/constraint-check.js" compare "$work_dir/with" "$work_dir/without" "$work_dir/findings.json"
