#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

repo="$(make_test_repo)"

run_capture output status \
  "$AUTORESEARCH_BIN" init-experiment \
  --project-dir "$repo" \
  --name "Codex Flow" \
  --objective "Measure then log manually" \
  --metric-name total_ms \
  --metric-unit ms \
  --direction lower \
  --benchmark-command 'printf "METRIC total_ms=100\n"' \
  --checks-command 'true'

assert_eq "0" "$status" "init-experiment should succeed"
assert_contains "$output" "Codex-managed next steps:"

write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
write_checks_script "$repo" 'true'

run_capture output status \
  "$AUTORESEARCH_BIN" run-experiment --project-dir "$repo" --json

assert_eq "0" "$status" "run-experiment should succeed"
assert_json_expr "$output" '
  .baselineMissing == true and
  .pendingRun.metric == 100 and
  .pendingRun.metrics == {} and
  .pendingRun.benchmarkPassed == true and
  .pendingRun.checksPass == true
'
assert_file_exists "$repo/.git/autoresearch/pending-run.json"

run_capture output status \
  "$AUTORESEARCH_BIN" log-experiment \
  --project-dir "$repo" \
  --description "baseline measurement" \
  --hypothesis "establish a clean baseline" \
  --json

assert_eq "0" "$status" "log-experiment should succeed"
assert_contains "$output" "\"status\":\"keep\""
assert_eq "keep" "$(jsonl_last_result_field "$repo" '.status')" "baseline log should be kept"
assert_eq "manual" "$(jsonl_last_result_field "$repo" '.adapter')" "manual codex flow should record adapter=manual"
assert_not_exists "$repo/.git/autoresearch/pending-run.json"

write_benchmark_script "$repo" $'printf "METRIC total_ms=120\\n"'

run_capture output status \
  "$AUTORESEARCH_BIN" run-experiment --project-dir "$repo" --json

assert_eq "0" "$status" "second run-experiment should succeed"
assert_json_expr "$output" '.baselineMissing == false and .pendingRun.metric == 120'

run_capture output status \
  "$AUTORESEARCH_BIN" status-experiment --project-dir "$repo"

assert_eq "0" "$status" "status-experiment should succeed"
assert_json_expr "$output" '.pendingRun.metric == 120'

run_capture output status \
  "$AUTORESEARCH_BIN" log-experiment \
  --project-dir "$repo" \
  --description "slower change" \
  --hypothesis "this may regress and should be discarded"

assert_eq "0" "$status" "discard log-experiment should succeed"
assert_eq "discard" "$(jsonl_last_result_field "$repo" '.status')" "slower run should be discarded"

run_capture output status \
  "$AUTORESEARCH_BIN" clear-experiment --project-dir "$repo"

assert_eq "0" "$status" "clear-experiment should succeed"
assert_not_exists "$repo/autoresearch.jsonl"
assert_not_exists "$repo/.git/autoresearch/pending-run.json"
