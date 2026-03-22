#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=lib/metrics.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/metrics.sh"

AR_RUN_OUTPUT_FILE=""
AR_RUN_OUTPUT_TAIL=""
AR_RUN_EXIT_CODE=0
AR_RUN_TIMED_OUT=0
AR_RUN_DURATION_SECONDS="0.000"
AR_RUN_BENCHMARK_PASSED=0
AR_RUN_CHECKS_PASS="null"
AR_RUN_CHECKS_EXIT_CODE=""
AR_RUN_CHECKS_TIMED_OUT=0
AR_RUN_CHECKS_DURATION="0.000"
AR_RUN_CHECKS_OUTPUT_FILE=""
AR_RUN_CHECKS_TAIL=""
AR_RUN_PASSED=0

ar_runner_reset() {
  AR_RUN_OUTPUT_FILE=""
  AR_RUN_OUTPUT_TAIL=""
  AR_RUN_EXIT_CODE=0
  AR_RUN_TIMED_OUT=0
  AR_RUN_DURATION_SECONDS="0.000"
  AR_RUN_BENCHMARK_PASSED=0
  AR_RUN_CHECKS_PASS="null"
  AR_RUN_CHECKS_EXIT_CODE=""
  AR_RUN_CHECKS_TIMED_OUT=0
  AR_RUN_CHECKS_DURATION="0.000"
  AR_RUN_CHECKS_OUTPUT_FILE=""
  AR_RUN_CHECKS_TAIL=""
  AR_RUN_PASSED=0
  ar_metric_reset
}

ar_runner_tail_file() {
  local file="$1"
  local lines="${2:-80}"
  [[ -f "$file" ]] || return 0
  tail -n "$lines" "$file"
}

ar_runner_exec_command() {
  local command="$1"
  local timeout_seconds="$2"
  local cwd="$3"
  local output_file="$4"

  local start_ms end_ms pid watchdog status=0 timed_out=0
  start_ms="$(ar_now_ms)"

  if command -v setsid >/dev/null 2>&1; then
    (
      cd "$cwd"
      exec setsid bash -lc "$command"
    ) >"$output_file" 2>&1 &
  else
    (
      cd "$cwd"
      exec bash -lc "$command"
    ) >"$output_file" 2>&1 &
  fi
  pid=$!

  (
    sleep "$timeout_seconds"
    if kill -0 "$pid" >/dev/null 2>&1; then
      printf '1' >"$output_file.timeout"
      kill -TERM "-$pid" >/dev/null 2>&1 || kill -TERM "$pid" >/dev/null 2>&1 || true
      sleep 2
      kill -KILL "-$pid" >/dev/null 2>&1 || kill -KILL "$pid" >/dev/null 2>&1 || true
    fi
  ) >/dev/null 2>&1 &
  watchdog=$!

  if wait "$pid"; then
    status=0
  else
    status=$?
  fi
  kill "$watchdog" >/dev/null 2>&1 || true
  wait "$watchdog" 2>/dev/null || true

  if [[ -f "$output_file.timeout" ]]; then
    timed_out=1
    rm -f "$output_file.timeout"
  fi

  end_ms="$(ar_now_ms)"
  printf '%s\n%s\n%s\n' "$status" "$timed_out" "$(ar_ms_to_seconds "$start_ms" "$end_ms")"
}

ar_runner_run_benchmark() {
  local timeout_seconds="$1"
  local checks_timeout_seconds="$2"
  local primary_metric_name="$3"

  ar_runner_reset
  [[ -x "$AR_SH_PATH" ]] || ar_die "Benchmark script is missing or not executable: $AR_SH_PATH"

  AR_RUN_OUTPUT_FILE="$(ar_temp_file)"
  local benchmark_result
  benchmark_result="$(ar_runner_exec_command "$AR_SH_PATH" "$timeout_seconds" "$AR_WORK_DIR" "$AR_RUN_OUTPUT_FILE")"
  AR_RUN_EXIT_CODE="$(sed -n '1p' <<<"$benchmark_result")"
  AR_RUN_TIMED_OUT="$(sed -n '2p' <<<"$benchmark_result")"
  AR_RUN_DURATION_SECONDS="$(sed -n '3p' <<<"$benchmark_result")"
  AR_RUN_OUTPUT_TAIL="$(ar_runner_tail_file "$AR_RUN_OUTPUT_FILE" 80 || true)"

  if [[ "$AR_RUN_EXIT_CODE" == "0" && "$AR_RUN_TIMED_OUT" == "0" ]]; then
    AR_RUN_BENCHMARK_PASSED=1
  fi

  ar_metric_parse_output_file "$AR_RUN_OUTPUT_FILE" "$primary_metric_name"

  if [[ "$AR_RUN_BENCHMARK_PASSED" == "1" && -x "$AR_CHECKS_PATH" ]]; then
    AR_RUN_CHECKS_OUTPUT_FILE="$(ar_temp_file)"
    local checks_result
    checks_result="$(ar_runner_exec_command "$AR_CHECKS_PATH" "$checks_timeout_seconds" "$AR_WORK_DIR" "$AR_RUN_CHECKS_OUTPUT_FILE")"
    AR_RUN_CHECKS_EXIT_CODE="$(sed -n '1p' <<<"$checks_result")"
    AR_RUN_CHECKS_TIMED_OUT="$(sed -n '2p' <<<"$checks_result")"
    AR_RUN_CHECKS_DURATION="$(sed -n '3p' <<<"$checks_result")"
    AR_RUN_CHECKS_TAIL="$(ar_runner_tail_file "$AR_RUN_CHECKS_OUTPUT_FILE" 80 || true)"
    if [[ "$AR_RUN_CHECKS_EXIT_CODE" == "0" && "$AR_RUN_CHECKS_TIMED_OUT" == "0" ]]; then
      AR_RUN_CHECKS_PASS="true"
    else
      AR_RUN_CHECKS_PASS="false"
    fi
  fi

  if [[ "$AR_RUN_BENCHMARK_PASSED" == "1" ]]; then
    if [[ "$AR_RUN_CHECKS_PASS" == "null" || "$AR_RUN_CHECKS_PASS" == "true" ]]; then
      AR_RUN_PASSED=1
    fi
  fi
}
