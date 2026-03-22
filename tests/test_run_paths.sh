#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

test_baseline_auto_run_and_keep() {
  local repo output status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\nMETRIC cpu_ms=40\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_ADAPTER_ATTEMPTS=2 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="improve benchmark" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\nMETRIC cpu_ms=30\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  assert_eq "0" "$status" "fresh run should succeed"
  assert_contains "$output" "No baseline found for current segment. Running baseline first."
  assert_eq "2" "$(jsonl_result_count "$repo")" "fresh run should append baseline plus one experiment"
  assert_eq "keep" "$(jsonl_last_result_field "$repo" '.status')" "improved run should be kept"
  assert_eq "improved_primary_metric" "$(jsonl_last_result_field "$repo" '.failureReason')"
}

test_discard_path() {
  local repo output status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\nMETRIC cpu_ms=40\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="regress benchmark" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=130\\nMETRIC cpu_ms=45\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  assert_eq "0" "$status" "discard path should still return success"
  assert_eq "discard" "$(jsonl_last_result_field "$repo" '.status')" "worse metric should be discarded"
  assert_eq "primary_metric_not_improved" "$(jsonl_last_result_field "$repo" '.failureReason')"
}

test_crash_path() {
  local repo output status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="break benchmark" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY='printf "boom\n" >&2; exit 7' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  assert_eq "0" "$status" "benchmark crash should be recorded without failing the command"
  assert_eq "crash" "$(jsonl_last_result_field "$repo" '.status')" "benchmark failure should classify as crash"
  assert_eq "benchmark_failed" "$(jsonl_last_result_field "$repo" '.failureReason')"
}

test_checks_failed_path() {
  local repo output status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="trip checks" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\n"' \
    AR_ADAPTER_WRITE_CHECKS_BODY='printf "checks failed\n" >&2; exit 9' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  assert_eq "0" "$status" "checks_failed should be a non-fatal experiment result"
  assert_eq "checks_failed" "$(jsonl_last_result_field "$repo" '.status')" "failing checks should classify as checks_failed"
  assert_eq "checks_failed" "$(jsonl_last_result_field "$repo" '.failureReason')"
}

test_timeout_path() {
  local repo output status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'sleep 2\nprintf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_TIMEOUT_SECONDS=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  assert_ne "0" "$status" "baseline timeout should fail the command"
  assert_eq "crash" "$(jsonl_last_result_field "$repo" '.status')" "timed out benchmark should classify as crash"
  assert_eq "benchmark_timeout" "$(jsonl_last_result_field "$repo" '.failureReason')"
}

test_baseline_auto_run_and_keep
test_discard_path
test_crash_path
test_checks_failed_path
test_timeout_path
