#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

test_status_json_is_valid() {
  local repo json
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'printf "METRIC total_ms=100\\nMETRIC cpu_ms=40\\n"'
  write_checks_script "$repo" 'true'

  env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="regress benchmark" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'printf "METRIC total_ms=120\\nMETRIC cpu_ms=42\\n"' \
    "$AUTORESEARCH_BIN" run --project-dir "$repo" --adapter generic >/dev/null

  json="$(status_json "$repo")"
  assert_json_expr "$json" '
    .name == "Test Session" and
    .metric.name == "total_ms" and
    .metric.direction == "lower" and
    .counts.totalRuns == 2 and
    .counts.currentRuns == 2 and
    (.recentRuns | length) == 2 and
    .recentRuns[0].status == "keep" and
    .recentRuns[1].status == "discard" and
    .runtime == null and
    .lock == null
  '
}

test_repair_truncates_from_first_bad_line() {
  local repo repair_output repair_status backup_path
  repo="$(make_test_repo)"
  init_session "$repo"

  printf '{not-json\n' >> "$repo/autoresearch.jsonl"
  printf '{"run":99,"status":"keep"}\n' >> "$repo/autoresearch.jsonl"

  run_capture repair_output repair_status \
    "$AUTORESEARCH_BIN" repair --project-dir "$repo"

  assert_eq "0" "$repair_status" "repair should succeed"
  assert_contains "$repair_output" "Repaired"
  jq -e . "$repo/autoresearch.jsonl" >/dev/null || fail "expected repaired autoresearch.jsonl to be valid JSONL"
  assert_eq "1" "$(jq -s 'map(select(type == "object")) | length' "$repo/autoresearch.jsonl")" "repair should keep only the valid JSON prefix"

  backup_path="$(find "$repo" -maxdepth 1 -type f -name 'autoresearch.jsonl.bak.*' | head -n 1)"
  [[ -n "$backup_path" ]] || fail "expected repair backup to be created"
  assert_file_exists "$backup_path"
}

test_status_json_is_valid
test_repair_truncates_from_first_bad_line
