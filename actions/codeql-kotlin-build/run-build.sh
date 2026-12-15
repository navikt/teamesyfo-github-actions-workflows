#!/usr/bin/env bash
set -euo pipefail

case "$CODEQL_TOOLS" in linked | nightly) ;; *) echo "::error::Unsupported CodeQL tools: $CODEQL_TOOLS"; exit 2 ;; esac
[ -n "$COMMAND" ] || { echo "::error::A Kotlin build command is required."; exit 2; }

if [ -n "${BUILD_GITHUB_TOKEN:-}" ]; then
  export ORG_GRADLE_PROJECT_githubUser=x-access-token
  export ORG_GRADLE_PROJECT_githubPassword="$BUILD_GITHUB_TOKEN"
  unset BUILD_GITHUB_TOKEN
fi

log="${RUNNER_TEMP:?}/codeql-kotlin-build.log"
set +e
bash -c "$COMMAND" 2>&1 | tee "$log"
pipeline_status=("${PIPESTATUS[@]}")
status=${pipeline_status[0]}
tee_status=${pipeline_status[1]}
set -e
[ "$tee_status" -eq 0 ] || exit "$tee_status"

if [ "$status" -eq 0 ]; then
  echo "kotlin-too-new=false" >> "$GITHUB_OUTPUT"
  exit 0
fi

if grep -Eq 'Kotlin version [^ ]+ is too recent\. CodeQL currently supports versions below' "$log"; then
  if [ "$CODEQL_TOOLS" = linked ]; then
    echo "kotlin-too-new=true" >> "$GITHUB_OUTPUT"
    echo "::warning::The linked CodeQL bundle does not yet support this Kotlin version; retrying with the nightly bundle."
    exit 0
  fi
fi

exit "$status"
