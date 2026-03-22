#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

repo="$(make_test_repo)"

run_capture output status \
  "$AUTORESEARCH_BIN" init \
  --project-dir "$repo" \
  --name "Smoke Init" \
  --objective "Create session files" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command 'printf "METRIC total_ms=100\n"' \
  --checks-command 'true'

assert_eq "0" "$status" "init should succeed"
assert_contains "$output" "Initialized autoresearch"
assert_file_exists "$repo/autoresearch.md"
assert_executable "$repo/autoresearch.sh"
assert_executable "$repo/autoresearch.checks.sh"
assert_file_exists "$repo/autoresearch.jsonl"
assert_file_exists "$repo/autoresearch.ideas.md"
jq -e -s 'map(select(.type == "config")) | length == 1 and .[0].metricName == "total_ms"' \
  "$repo/autoresearch.jsonl" >/dev/null || fail "expected config header in autoresearch.jsonl"
