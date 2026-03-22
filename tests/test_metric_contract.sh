#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

test_missing_secondary_metric_fails() {
  local repo output status last_json
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\nMETRIC cpu_ms=40\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="drop secondary metric" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  last_json="$(jsonl_last_result "$repo")"
  assert_ne "0" "$status" "missing expected secondary metric should fail the command"
  assert_json_expr "$last_json" '.status == "crash"'
  assert_json_expr "$last_json" '.failureReason == "secondary_metric_contract_violation"'
  assert_json_expr "$last_json" '.notes | contains("missing secondary metrics: cpu_ms")'
}

test_new_secondary_metric_requires_force() {
  local repo output status last_json
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="add secondary metric" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\nMETRIC cpu_ms=30\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic

  last_json="$(jsonl_last_result "$repo")"
  assert_ne "0" "$status" "new secondary metric should require --force-new-metrics"
  assert_json_expr "$last_json" '.status == "crash"'
  assert_json_expr "$last_json" '.failureReason == "secondary_metric_contract_violation"'
  assert_json_expr "$last_json" '.notes | contains("unexpected new secondary metrics: cpu_ms")'
}

test_force_new_metrics_allows_new_secondary() {
  local repo output status last_json
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  run_capture output status env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="add allowed secondary metric" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=90\\nMETRIC cpu_ms=30\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic --force-new-metrics

  last_json="$(jsonl_last_result "$repo")"
  assert_eq "0" "$status" "--force-new-metrics should allow new metrics"
  assert_json_expr "$last_json" '.status == "keep"'
  assert_json_expr "$last_json" '.failureReason == "improved_primary_metric"'
  assert_json_expr "$(status_json "$repo")" '.metric.secondaryMetrics == ["cpu_ms"]'
}

test_missing_secondary_metric_fails
test_new_secondary_metric_requires_force
test_force_new_metrics_allows_new_secondary
