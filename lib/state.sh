#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=lib/metrics.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/metrics.sh"

declare -ga AR_STATE_RUN_COMMITS=()
declare -ga AR_STATE_RUN_METRICS=()
declare -ga AR_STATE_RUN_STATUS=()
declare -ga AR_STATE_RUN_DESCRIPTIONS=()
declare -ga AR_STATE_RUN_SEGMENTS=()
declare -ga AR_STATE_RUN_TIMESTAMPS=()
declare -ga AR_STATE_RUN_SECONDARY_JSON=()
declare -ga AR_STATE_RUN_ADAPTERS=()
declare -ga AR_STATE_RUN_FAILURE_REASONS=()
declare -ga AR_STATE_RUN_CONFIDENCE=()
declare -ga AR_STATE_RUN_WALLCLOCK=()
declare -ga AR_STATE_RUN_BENCHMARK_EXIT_CODES=()
declare -ga AR_STATE_RUN_BENCHMARK_TIMED_OUT=()
declare -ga AR_STATE_RUN_CHECKS_PASS=()
declare -ga AR_STATE_RUN_CHECKS_TIMED_OUT=()
declare -ga AR_STATE_RUN_CHECKS_DURATION=()

declare -ga AR_STATE_SECONDARY_NAMES=()
declare -gA AR_STATE_SECONDARY_UNITS=()
declare -ga AR_STATE_CURRENT_VALUES=()

declare -g AR_STATE_NAME=""
declare -g AR_STATE_METRIC_NAME="metric"
declare -g AR_STATE_METRIC_UNIT=""
declare -g AR_STATE_DIRECTION="lower"
declare -g AR_STATE_CURRENT_SEGMENT=0
declare -g AR_STATE_TOTAL_RUNS=0
declare -g AR_STATE_CURRENT_COUNT=0
declare -g AR_STATE_KEEP_COUNT=0
declare -g AR_STATE_DISCARD_COUNT=0
declare -g AR_STATE_CRASH_COUNT=0
declare -g AR_STATE_CHECKS_FAILED_COUNT=0
declare -g AR_STATE_BASELINE_METRIC=""
declare -g AR_STATE_BASELINE_RUN=""
declare -g AR_STATE_BEST_METRIC=""
declare -g AR_STATE_BEST_RUN=""
declare -g AR_STATE_BEST_COMMIT=""
declare -g AR_STATE_CONFIDENCE="null"
declare -g AR_STATE_MAX_ITERATIONS=""
declare -g AR_STATE_JSONL_ERROR_LINE=0
declare -g AR_STATE_JSONL_ERROR_TEXT=""
declare -g AR_STATE_METRIC_VALIDATION_ERROR=""

ar_state_reset() {
  AR_STATE_RUN_COMMITS=()
  AR_STATE_RUN_METRICS=()
  AR_STATE_RUN_STATUS=()
  AR_STATE_RUN_DESCRIPTIONS=()
  AR_STATE_RUN_SEGMENTS=()
  AR_STATE_RUN_TIMESTAMPS=()
  AR_STATE_RUN_SECONDARY_JSON=()
  AR_STATE_RUN_ADAPTERS=()
  AR_STATE_RUN_FAILURE_REASONS=()
  AR_STATE_RUN_CONFIDENCE=()
  AR_STATE_RUN_WALLCLOCK=()
  AR_STATE_RUN_BENCHMARK_EXIT_CODES=()
  AR_STATE_RUN_BENCHMARK_TIMED_OUT=()
  AR_STATE_RUN_CHECKS_PASS=()
  AR_STATE_RUN_CHECKS_TIMED_OUT=()
  AR_STATE_RUN_CHECKS_DURATION=()
  AR_STATE_SECONDARY_NAMES=()
  AR_STATE_SECONDARY_UNITS=()
  AR_STATE_CURRENT_VALUES=()
  AR_STATE_NAME=""
  AR_STATE_METRIC_NAME="metric"
  AR_STATE_METRIC_UNIT=""
  AR_STATE_DIRECTION="lower"
  AR_STATE_CURRENT_SEGMENT=0
  AR_STATE_TOTAL_RUNS=0
  AR_STATE_CURRENT_COUNT=0
  AR_STATE_KEEP_COUNT=0
  AR_STATE_DISCARD_COUNT=0
  AR_STATE_CRASH_COUNT=0
  AR_STATE_CHECKS_FAILED_COUNT=0
  AR_STATE_BASELINE_METRIC=""
  AR_STATE_BASELINE_RUN=""
  AR_STATE_BEST_METRIC=""
  AR_STATE_BEST_RUN=""
  AR_STATE_BEST_COMMIT=""
  AR_STATE_CONFIDENCE="null"
  AR_STATE_MAX_ITERATIONS=""
  AR_STATE_JSONL_ERROR_LINE=0
  AR_STATE_JSONL_ERROR_TEXT=""
  AR_STATE_METRIC_VALIDATION_ERROR=""
}

ar_state_register_secondary_from_json() {
  local metrics_json="$1"
  [[ -n "$metrics_json" && "$metrics_json" != "null" ]] || return 0
  local name
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    if [[ -z "${AR_STATE_SECONDARY_UNITS[$name]+x}" ]]; then
      AR_STATE_SECONDARY_NAMES+=("$name")
      AR_STATE_SECONDARY_UNITS[$name]="$(ar_metric_infer_unit "$name")"
    fi
  done < <(jq -r 'keys[]' <<<"$metrics_json")
}

ar_state_finalize_confidence() {
  if [[ -n "$AR_STATE_BASELINE_METRIC" && -n "$AR_STATE_BEST_METRIC" ]]; then
    AR_STATE_CONFIDENCE="$(ar_metric_compute_confidence "$AR_STATE_BASELINE_METRIC" "$AR_STATE_BEST_METRIC" "${AR_STATE_CURRENT_VALUES[@]}")"
  else
    AR_STATE_CONFIDENCE="null"
  fi
}

ar_state_find_first_malformed_line() {
  local jsonl_path="$1"
  AR_STATE_JSONL_ERROR_LINE=0
  AR_STATE_JSONL_ERROR_TEXT=""
  [[ -f "$jsonl_path" ]] || return 0

  local line line_number=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line_number=$((line_number + 1))
    [[ -n "$line" ]] || continue
    if ! jq -e . >/dev/null 2>&1 <<<"$line"; then
      AR_STATE_JSONL_ERROR_LINE="$line_number"
      AR_STATE_JSONL_ERROR_TEXT="$line"
      return 1
    fi
  done < "$jsonl_path"
  return 0
}

ar_state_replay() {
  ar_require_cmd jq
  ar_state_reset
  [[ -f "$AR_JSONL_PATH" ]] || return 0

  if ! ar_state_find_first_malformed_line "$AR_JSONL_PATH"; then
    ar_die "Malformed JSONL entry at line ${AR_STATE_JSONL_ERROR_LINE} in $AR_JSONL_PATH"
  fi

  local line type name metric_name metric_unit best_direction metric status description timestamp segment metrics_json commit
  local adapter failure_reason confidence wall_clock_seconds benchmark_exit_code benchmark_timed_out checks_pass checks_timed_out checks_duration
  local saw_results=0
  segment=0

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue

    type="$(jq -r '.type // empty' <<<"$line")"
    if [[ "$type" == "config" ]]; then
      name="$(jq -r '.name // empty' <<<"$line")"
      metric_name="$(jq -r '.metricName // empty' <<<"$line")"
      metric_unit="$(jq -r '.metricUnit // empty' <<<"$line")"
      best_direction="$(jq -r '.bestDirection // empty' <<<"$line")"
      [[ -n "$name" ]] && AR_STATE_NAME="$name"
      [[ -n "$metric_name" ]] && AR_STATE_METRIC_NAME="$metric_name"
      AR_STATE_METRIC_UNIT="$metric_unit"
      if [[ "$best_direction" == "lower" || "$best_direction" == "higher" ]]; then
        AR_STATE_DIRECTION="$best_direction"
      fi
      if [[ "$saw_results" == "1" ]]; then
        segment=$((segment + 1))
        AR_STATE_SECONDARY_NAMES=()
        AR_STATE_SECONDARY_UNITS=()
        AR_STATE_CURRENT_VALUES=()
        AR_STATE_CURRENT_COUNT=0
        AR_STATE_KEEP_COUNT=0
        AR_STATE_DISCARD_COUNT=0
        AR_STATE_CRASH_COUNT=0
        AR_STATE_CHECKS_FAILED_COUNT=0
        AR_STATE_BASELINE_METRIC=""
        AR_STATE_BASELINE_RUN=""
        AR_STATE_BEST_METRIC=""
        AR_STATE_BEST_RUN=""
        AR_STATE_BEST_COMMIT=""
        AR_STATE_CONFIDENCE="null"
      fi
      AR_STATE_CURRENT_SEGMENT="$segment"
      continue
    fi

    saw_results=1
    AR_STATE_TOTAL_RUNS=$((AR_STATE_TOTAL_RUNS + 1))
    AR_STATE_CURRENT_SEGMENT="$segment"

    commit="$(jq -r '.commit // ""' <<<"$line")"
    metric="$(jq -r '.metric // 0' <<<"$line")"
    status="$(jq -r '.status // "discard"' <<<"$line")"
    description="$(jq -r '.description // ""' <<<"$line")"
    timestamp="$(jq -r '.timestamp // 0' <<<"$line")"
    metrics_json="$(jq -c '.metrics // {}' <<<"$line")"
    adapter="$(jq -r '.adapter // ""' <<<"$line")"
    failure_reason="$(jq -r '.failureReason // ""' <<<"$line")"
    confidence="$(jq -r 'if .confidence == null then "null" else (.confidence|tostring) end' <<<"$line")"
    wall_clock_seconds="$(jq -r '.wallClockSeconds // ""' <<<"$line")"
    benchmark_exit_code="$(jq -r '.benchmarkExitCode // ""' <<<"$line")"
    benchmark_timed_out="$(jq -r '.benchmarkTimedOut // ""' <<<"$line")"
    checks_pass="$(jq -r 'if .checksPass == null then "null" else (.checksPass|tostring) end' <<<"$line")"
    checks_timed_out="$(jq -r '.checksTimedOut // ""' <<<"$line")"
    checks_duration="$(jq -r '.checksDuration // ""' <<<"$line")"

    AR_STATE_RUN_COMMITS+=("$commit")
    AR_STATE_RUN_METRICS+=("$metric")
    AR_STATE_RUN_STATUS+=("$status")
    AR_STATE_RUN_DESCRIPTIONS+=("$description")
    AR_STATE_RUN_SEGMENTS+=("$segment")
    AR_STATE_RUN_TIMESTAMPS+=("$timestamp")
    AR_STATE_RUN_SECONDARY_JSON+=("$metrics_json")
    AR_STATE_RUN_ADAPTERS+=("$adapter")
    AR_STATE_RUN_FAILURE_REASONS+=("$failure_reason")
    AR_STATE_RUN_CONFIDENCE+=("$confidence")
    AR_STATE_RUN_WALLCLOCK+=("$wall_clock_seconds")
    AR_STATE_RUN_BENCHMARK_EXIT_CODES+=("$benchmark_exit_code")
    AR_STATE_RUN_BENCHMARK_TIMED_OUT+=("$benchmark_timed_out")
    AR_STATE_RUN_CHECKS_PASS+=("$checks_pass")
    AR_STATE_RUN_CHECKS_TIMED_OUT+=("$checks_timed_out")
    AR_STATE_RUN_CHECKS_DURATION+=("$checks_duration")

    if [[ "$segment" -ne "$AR_STATE_CURRENT_SEGMENT" ]]; then
      continue
    fi

    AR_STATE_CURRENT_COUNT=$((AR_STATE_CURRENT_COUNT + 1))
    [[ "$metric" != "0" ]] && AR_STATE_CURRENT_VALUES+=("$metric")
    ar_state_register_secondary_from_json "$metrics_json"

    if [[ -z "$AR_STATE_BASELINE_METRIC" ]]; then
      AR_STATE_BASELINE_METRIC="$metric"
      AR_STATE_BASELINE_RUN="$AR_STATE_TOTAL_RUNS"
    fi

    case "$status" in
      keep)
        AR_STATE_KEEP_COUNT=$((AR_STATE_KEEP_COUNT + 1))
        if [[ "$metric" != "0" ]]; then
          if [[ -z "$AR_STATE_BEST_METRIC" ]] || ar_metric_is_better "$metric" "$AR_STATE_BEST_METRIC" "$AR_STATE_DIRECTION"; then
            AR_STATE_BEST_METRIC="$metric"
            AR_STATE_BEST_RUN="$AR_STATE_TOTAL_RUNS"
            AR_STATE_BEST_COMMIT="$commit"
          fi
        fi
        ;;
      discard) AR_STATE_DISCARD_COUNT=$((AR_STATE_DISCARD_COUNT + 1)) ;;
      crash) AR_STATE_CRASH_COUNT=$((AR_STATE_CRASH_COUNT + 1)) ;;
      checks_failed) AR_STATE_CHECKS_FAILED_COUNT=$((AR_STATE_CHECKS_FAILED_COUNT + 1)) ;;
    esac
  done < "$AR_JSONL_PATH"

  if [[ -n "$AR_MAX_ITERATIONS" ]]; then
    AR_STATE_MAX_ITERATIONS="$AR_MAX_ITERATIONS"
  fi
  ar_state_finalize_confidence
}

ar_state_validate_secondary_metrics() {
  local metrics_json="$1"
  local allow_new_metrics="${2:-0}"
  AR_STATE_METRIC_VALIDATION_ERROR=""

  local known_count="${#AR_STATE_SECONDARY_NAMES[@]}"
  if [[ "$known_count" == "0" ]]; then
    return 0
  fi

  declare -A provided=()
  local name
  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    provided["$name"]=1
  done < <(jq -r 'keys[]' <<<"$metrics_json")

  local missing=()
  local new=()

  for name in "${AR_STATE_SECONDARY_NAMES[@]}"; do
    if [[ -z "${provided[$name]+x}" ]]; then
      missing+=("$name")
    fi
  done

  while IFS= read -r name; do
    [[ -n "$name" ]] || continue
    if [[ -z "${AR_STATE_SECONDARY_UNITS[$name]+x}" ]]; then
      new+=("$name")
    fi
  done < <(jq -r 'keys[]' <<<"$metrics_json")

  if (( ${#missing[@]} > 0 )); then
    AR_STATE_METRIC_VALIDATION_ERROR="missing secondary metrics: $(ar_join_by ', ' "${missing[@]}")"
    return 1
  fi

  if (( ${#new[@]} > 0 )) && [[ "$allow_new_metrics" != "1" ]]; then
    AR_STATE_METRIC_VALIDATION_ERROR="unexpected new secondary metrics: $(ar_join_by ', ' "${new[@]}")"
    return 1
  fi

  return 0
}

ar_state_append_config_header() {
  ar_require_cmd jq
  local name="$1"
  local metric_name="$2"
  local metric_unit="$3"
  local direction="$4"
  jq -nc \
    --arg type config \
    --arg name "$name" \
    --arg metricName "$metric_name" \
    --arg metricUnit "$metric_unit" \
    --arg bestDirection "$direction" \
    --argjson timestamp "$(date +%s)" \
    '{type: $type, name: $name, metricName: $metricName, metricUnit: $metricUnit, bestDirection: $bestDirection, timestamp: $timestamp}' >> "$AR_JSONL_PATH"
  printf '\n' >> "$AR_JSONL_PATH"
}

ar_state_append_result() {
  ar_require_cmd jq
  local commit="$1"
  local metric="$2"
  local metrics_json="$3"
  local status="$4"
  local description="$5"
  local segment="$6"
  local confidence="$7"
  local wall_clock_seconds="$8"
  local adapter="$9"
  local hypothesis="${10}"
  local notes="${11}"
  local benchmark_exit_code="${12}"
  local benchmark_timed_out="${13}"
  local checks_pass="${14}"
  local checks_timed_out="${15}"
  local checks_duration="${16}"
  local failure_reason="${17:-}"

  local run_number=$((AR_STATE_TOTAL_RUNS + 1))
  jq -nc \
    --argjson run "$run_number" \
    --arg commit "$commit" \
    --argjson metric "$metric" \
    --argjson metrics "$metrics_json" \
    --arg status "$status" \
    --arg description "$description" \
    --argjson timestamp "$(date +%s)" \
    --argjson segment "$segment" \
    --arg adapter "$adapter" \
    --arg hypothesis "$hypothesis" \
    --arg notes "$notes" \
    --argjson wallClockSeconds "$wall_clock_seconds" \
    --argjson benchmarkExitCode "$benchmark_exit_code" \
    --argjson benchmarkTimedOut "$benchmark_timed_out" \
    --arg checksPass "$checks_pass" \
    --arg checksTimedOut "$checks_timed_out" \
    --argjson checksDuration "$checks_duration" \
    --arg confidence "$confidence" \
    --arg failureReason "$failure_reason" \
    '{
      run: $run,
      commit: $commit,
      metric: $metric,
      metrics: $metrics,
      status: $status,
      description: $description,
      timestamp: $timestamp,
      segment: $segment,
      adapter: $adapter,
      hypothesis: (if $hypothesis == "" then null else $hypothesis end),
      notes: (if $notes == "" then null else $notes end),
      wallClockSeconds: $wallClockSeconds,
      benchmarkExitCode: $benchmarkExitCode,
      benchmarkTimedOut: $benchmarkTimedOut,
      checksPass: (if $checksPass == "null" then null else ($checksPass == "true") end),
      checksTimedOut: ($checksTimedOut == "true"),
      checksDuration: $checksDuration,
      confidence: (if $confidence == "null" then null else ($confidence|tonumber) end),
      failureReason: (if $failureReason == "" then null else $failureReason end)
    }' >> "$AR_JSONL_PATH"
  printf '\n' >> "$AR_JSONL_PATH"
}

ar_state_print_summary() {
  ar_state_replay
  printf 'name: %s\n' "${AR_STATE_NAME:-unnamed}"
  printf 'metric: %s (%s, %s is better)\n' "$AR_STATE_METRIC_NAME" "${AR_STATE_METRIC_UNIT:-unitless}" "$AR_STATE_DIRECTION"
  printf 'segment: %s\n' "$AR_STATE_CURRENT_SEGMENT"
  printf 'runs: total=%s current=%s kept=%s discarded=%s crashed=%s checks_failed=%s\n' \
    "$AR_STATE_TOTAL_RUNS" "$AR_STATE_CURRENT_COUNT" "$AR_STATE_KEEP_COUNT" "$AR_STATE_DISCARD_COUNT" "$AR_STATE_CRASH_COUNT" "$AR_STATE_CHECKS_FAILED_COUNT"
  if [[ -n "$AR_STATE_BASELINE_METRIC" ]]; then
    printf 'baseline: %s\n' "$(ar_metric_pretty "$AR_STATE_BASELINE_METRIC" "$AR_STATE_METRIC_UNIT")"
  fi
  if [[ -n "$AR_STATE_BEST_METRIC" ]]; then
    printf 'best: %s (run #%s, commit %s)\n' "$(ar_metric_pretty "$AR_STATE_BEST_METRIC" "$AR_STATE_METRIC_UNIT")" "$AR_STATE_BEST_RUN" "$AR_STATE_BEST_COMMIT"
  fi
  if [[ "$AR_STATE_CONFIDENCE" != "null" ]]; then
    printf 'confidence: %sx noise floor\n' "$AR_STATE_CONFIDENCE"
  fi
}
