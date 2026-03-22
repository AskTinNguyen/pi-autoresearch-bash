#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

wait_for_path() {
  local path="$1"
  local attempts="${2:-50}"
  local delay="${3:-0.1}"
  local i
  for ((i = 0; i < attempts; i++)); do
    [[ -e "$path" ]] && return 0
    sleep "$delay"
  done
  return 1
}

wait_for_pid_exit() {
  local pid="$1"
  local attempts="${2:-100}"
  local delay="${3:-0.1}"
  local i
  for ((i = 0; i < attempts; i++)); do
    if ! kill -0 "$pid" >/dev/null 2>&1; then
      return 0
    fi
    sleep "$delay"
  done
  return 1
}

test_lock_blocks_second_loop() {
  local repo second_output second_status first_pid
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'sleep 2\nprintf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="hold lock" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'sleep 2\nprintf "METRIC total_ms=110\\n"' \
    "$AUTORESEARCH_BIN" loop --project-dir "$repo" --adapter generic --iterations 1 >/tmp/pi-autoresearch-lock-test.log 2>&1 &
  first_pid=$!

  wait_for_path "$repo/.git/autoresearch/loop.lock" || fail "lock file was not created"

  run_capture second_output second_status \
    env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    "$AUTORESEARCH_BIN" loop --project-dir "$repo" --adapter generic --iterations 1

  assert_ne "0" "$second_status" "second loop should fail while lock is held"
  assert_contains "$second_output" "Another autoresearch loop is already running"

  wait_for_pid_exit "$first_pid" 120 0.1 || fail "first loop did not finish"
}

test_stop_requests_end_loop_cleanly() {
  local repo loop_pid stop_output stop_status
  repo="$(make_test_repo)"
  init_session "$repo"

  write_benchmark_script "$repo" $'sleep 1\nprintf "METRIC total_ms=100\\n"'
  write_checks_script "$repo" 'true'

  env \
    NO_COLOR=1 \
    AUTORESEARCH_GENERIC_ADAPTER_CMD="$GENERIC_ADAPTER_FIXTURE" \
    AR_ADAPTER_DESCRIPTION="keep looping" \
    AR_ADAPTER_WRITE_BENCHMARK_BODY=$'sleep 1\nprintf "METRIC total_ms=110\\n"' \
    "$AUTORESEARCH_BIN" loop --project-dir "$repo" --adapter generic >/tmp/pi-autoresearch-stop-test.log 2>&1 &
  loop_pid=$!

  wait_for_path "$repo/.git/autoresearch/loop.lock" || fail "loop lock not created"
  sleep 0.3

  run_capture stop_output stop_status \
    "$AUTORESEARCH_BIN" stop --project-dir "$repo"

  assert_eq "0" "$stop_status" "stop should succeed"
  assert_contains "$stop_output" "Stop requested"

  wait_for_pid_exit "$loop_pid" 150 0.1 || fail "loop did not stop after stop request"
  assert_not_exists "$repo/.git/autoresearch/loop.lock"
  assert_not_exists "$repo/.git/autoresearch/loop.stop"
}

test_lock_blocks_second_loop
test_stop_requests_end_loop_cleanly
