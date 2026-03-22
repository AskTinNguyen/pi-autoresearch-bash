#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

repo="$(make_test_repo)"
init_session "$repo"

write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
write_checks_script "$repo" 'true'

attempt_file="$(mktemp "${TMPDIR:-/tmp}/autoresearch-adapter-attempts.XXXXXX")"
AR_TEST_TMP_DIRS+=("$attempt_file")
rm -f "$attempt_file"

run_capture output status env \
  NO_COLOR=1 \
  AUTORESEARCH_ADAPTER_ATTEMPTS=2 \
  AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
  AR_ADAPTER_ATTEMPT_FILE="$attempt_file" \
  AR_ADAPTER_INVALID_UNTIL=1 \
  AR_ADAPTER_DESCRIPTION="retry then succeed" \
  AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\n"' \
  "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

assert_eq "0" "$status" "adapter retry should recover and succeed"
assert_eq "2" "$(tr -d ' \n' < "$attempt_file")" "adapter should have been invoked twice"
assert_contains "$output" "Adapter: generic"
assert_eq "keep" "$(jsonl_last_result_field "$repo" '.status')"
