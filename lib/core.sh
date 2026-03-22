#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=lib/config.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"
# shellcheck source=lib/metrics.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/metrics.sh"
# shellcheck source=lib/state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/state.sh"
# shellcheck source=lib/runner.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/runner.sh"
# shellcheck source=lib/git.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/git.sh"
# shellcheck source=lib/adapter.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/adapter.sh"

AR_LOCK_OWNER_PID="$$"
AR_RUNTIME_PHASE="idle"

ar_usage() {
  cat <<'EOF'
Usage: autoresearch <command> [options]

Commands:
  init      Bootstrap autoresearch files and append a config header
  run       Run one autoresearch iteration (or baseline if none exists)
  loop      Run iterations until interrupted, stopped, or maxIterations reached
  resume    Alias for loop
  status    Show current session summary and recent runs
  clear     Delete autoresearch.jsonl and reset runtime control files
  stop      Ask a running loop to stop at the next safe boundary
  doctor    Validate dependencies, scripts, and adapter availability

Common options:
  --project-dir <dir>   Operate on a different target directory (default: current dir)

Examples:
  autoresearch init \
    --name "Optimize test runtime" \
    --objective "Reduce end-to-end test wall time" \
    --metric-name total_ms \
    --metric-unit ms \
    --direction lower \
    --benchmark-command 'pnpm test:perf'

  autoresearch loop --adapter claude-code
  autoresearch run --adapter codex-cli
  autoresearch status
EOF
}

ar_runtime_write() {
  local phase="$1"
  local adapter="${2:-}"
  local note="${3:-}"
  ar_require_cmd jq
  jq -nc \
    --arg phase "$phase" \
    --arg adapter "$adapter" \
    --arg note "$note" \
    --arg pid "$$" \
    --arg startedAt "$(date +%s)" \
    '{phase: $phase, adapter: $adapter, note: $note, pid: ($pid|tonumber), startedAt: ($startedAt|tonumber)}' > "$AR_RUNTIME_PATH"
  AR_RUNTIME_PHASE="$phase"
}

ar_runtime_clear() {
  rm -f "$AR_RUNTIME_PATH"
  AR_RUNTIME_PHASE="idle"
}

ar_lock_acquire() {
  if [[ -f "$AR_LOCK_PATH" ]]; then
    local pid
    pid="$(jq -r '.pid // 0' "$AR_LOCK_PATH" 2>/dev/null || printf '0')"
    if [[ "$pid" != "0" ]] && kill -0 "$pid" >/dev/null 2>&1; then
      ar_die "Another autoresearch loop is already running (pid $pid). Use 'autoresearch stop' or remove the stale lock after checking."
    fi
    ar_warn "Removing stale lock: $AR_LOCK_PATH"
    rm -f "$AR_LOCK_PATH"
  fi

  jq -nc \
    --arg pid "$$" \
    --arg cwd "$AR_WORK_DIR" \
    --arg startedAt "$(date +%s)" \
    '{pid: ($pid|tonumber), cwd: $cwd, startedAt: ($startedAt|tonumber)}' > "$AR_LOCK_PATH"

  trap 'ar_lock_release' EXIT INT TERM
}

ar_lock_release() {
  if [[ -f "$AR_LOCK_PATH" ]]; then
    local pid
    pid="$(jq -r '.pid // 0' "$AR_LOCK_PATH" 2>/dev/null || printf '0')"
    if [[ "$pid" == "$AR_LOCK_OWNER_PID" ]]; then
      rm -f "$AR_LOCK_PATH"
    fi
  fi
  ar_runtime_clear
}

ar_require_session_files() {
  [[ -f "$AR_MD_PATH" ]] || ar_die "Missing $AR_MD_PATH"
  [[ -x "$AR_SH_PATH" ]] || ar_die "Missing executable benchmark script: $AR_SH_PATH"
}

ar_write_file_from_template() {
  local template_path="$1"
  local destination_path="$2"
  local content
  content="$(<"$template_path")"
  shift 2 || true
  while (( "$#" )); do
    local key="$1"
    local value="$2"
    shift 2 || true
    content="${content//${key}/${value}}"
  done
  printf '%s\n' "$content" > "$destination_path"
}

ar_init_command() {
  local project_dir="$PWD"
  local name=""
  local objective=""
  local metric_name=""
  local metric_unit=""
  local direction="lower"
  local benchmark_command=""
  local checks_command=""
  local files_in_scope='- Add paths here.'
  local off_limits='- None yet.'
  local constraints='- Keep the benchmark honest.'
  local working_dir=""
  local max_iterations=""
  local force=0

  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --name) name="$2"; shift 2 ;;
      --objective) objective="$2"; shift 2 ;;
      --metric-name) metric_name="$2"; shift 2 ;;
      --metric-unit) metric_unit="$2"; shift 2 ;;
      --direction) direction="$2"; shift 2 ;;
      --benchmark-command) benchmark_command="$2"; shift 2 ;;
      --checks-command) checks_command="$2"; shift 2 ;;
      --files-in-scope) files_in_scope="$2"; shift 2 ;;
      --off-limits) off_limits="$2"; shift 2 ;;
      --constraints) constraints="$2"; shift 2 ;;
      --working-dir) working_dir="$2"; shift 2 ;;
      --max-iterations) max_iterations="$2"; shift 2 ;;
      --force) force=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown init option: $1" ;;
    esac
  done

  [[ -n "$name" ]] || ar_die "init requires --name"
  [[ -n "$metric_name" ]] || ar_die "init requires --metric-name"
  [[ -n "$benchmark_command" ]] || ar_die "init requires --benchmark-command"
  [[ "$direction" == "lower" || "$direction" == "higher" ]] || ar_die "--direction must be lower or higher"
  [[ -n "$objective" ]] || objective="$name"

  ar_load_paths "$project_dir"
  if [[ -n "$working_dir" || -n "$max_iterations" ]]; then
    AR_SESSION_DIR="$(cd "$project_dir" && pwd)"
    AR_CONFIG_PATH="$AR_SESSION_DIR/autoresearch.config.json"
    ar_write_config "$working_dir" "$max_iterations"
    ar_load_paths "$project_dir"
  fi

  ar_require_cmd jq

  local checks_line=''
  if [[ -n "$checks_command" ]]; then
    checks_line='- `./autoresearch.checks.sh` — correctness gate run after a passing benchmark.'
  fi

  if [[ ! -f "$AR_MD_PATH" || "$force" == "1" ]]; then
    ar_write_file_from_template \
      "$AR_TOOL_ROOT/templates/autoresearch.md.tpl" \
      "$AR_MD_PATH" \
      '__NAME__' "$name" \
      '__OBJECTIVE__' "$objective" \
      '__METRIC_NAME__' "$metric_name" \
      '__METRIC_UNIT_TEXT__' "${metric_unit:-unitless}" \
      '__DIRECTION__' "$direction" \
      '__CHECKS_LINE__' "$checks_line" \
      '__FILES_IN_SCOPE__' "$files_in_scope" \
      '__OFF_LIMITS__' "$off_limits" \
      '__CONSTRAINTS__' "$constraints"
  fi

  if [[ ! -f "$AR_SH_PATH" || "$force" == "1" ]]; then
    ar_write_file_from_template \
      "$AR_TOOL_ROOT/templates/autoresearch.sh.tpl" \
      "$AR_SH_PATH" \
      '__METRIC_NAME__' "$metric_name" \
      '__BENCHMARK_COMMAND__' "$benchmark_command"
    chmod +x "$AR_SH_PATH"
  fi

  if [[ -n "$checks_command" && ( ! -f "$AR_CHECKS_PATH" || "$force" == "1" ) ]]; then
    ar_write_file_from_template \
      "$AR_TOOL_ROOT/templates/autoresearch.checks.sh.tpl" \
      "$AR_CHECKS_PATH" \
      '__CHECKS_COMMAND__' "$checks_command"
    chmod +x "$AR_CHECKS_PATH"
  fi

  touch "$AR_IDEAS_PATH"
  touch "$AR_JSONL_PATH"
  ar_state_append_config_header "$name" "$metric_name" "$metric_unit" "$direction"

  ar_info "Initialized autoresearch in $AR_WORK_DIR"
  ar_info "Files:"
  printf '  - %s\n' "$AR_MD_PATH" "$AR_SH_PATH" "$AR_JSONL_PATH" "$AR_IDEAS_PATH"
  if [[ -f "$AR_CHECKS_PATH" ]]; then
    printf '  - %s\n' "$AR_CHECKS_PATH"
  fi
  if [[ -f "$AR_CONFIG_PATH" ]]; then
    printf '  - %s\n' "$AR_CONFIG_PATH"
  fi
  ar_info "Next step: run 'autoresearch loop --adapter claude-code' or 'autoresearch run --adapter codex-cli' from the target repo."
}

ar_should_stop_loop() {
  [[ -f "$AR_STOP_PATH" ]]
}

ar_predict_confidence_for_result() {
  local status="$1"
  local metric="$2"
  local baseline="$AR_STATE_BASELINE_METRIC"
  local best="$AR_STATE_BEST_METRIC"
  local values=("${AR_STATE_CURRENT_VALUES[@]}")

  if [[ -z "$baseline" ]]; then
    baseline="$metric"
  fi
  if [[ "$metric" != "0" ]]; then
    values+=("$metric")
  fi
  if [[ "$status" == "keep" && "$metric" != "0" ]]; then
    if [[ -z "$best" ]] || ar_metric_is_better "$metric" "$best" "$AR_STATE_DIRECTION"; then
      best="$metric"
    fi
  fi
  [[ -n "$best" ]] || best="$baseline"
  ar_metric_compute_confidence "$baseline" "$best" "${values[@]}"
}

ar_emit_run_summary() {
  local status="$1"
  local metric="$2"
  local description="$3"
  local confidence="$4"
  local unit="$AR_STATE_METRIC_UNIT"
  printf '%s %s — %s\n' "$(ar_color '36' '[run]')" "$status" "$description"
  if [[ -n "$metric" && "$metric" != "0" ]]; then
    printf '  metric: %s=%s\n' "$AR_STATE_METRIC_NAME" "$(ar_metric_pretty "$metric" "$unit")"
  fi
  printf '  wall: %ss\n' "$AR_RUN_DURATION_SECONDS"
  if [[ "$AR_RUN_CHECKS_PASS" == "true" ]]; then
    printf '  checks: passed in %ss\n' "$AR_RUN_CHECKS_DURATION"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    printf '  checks: failed in %ss\n' "$AR_RUN_CHECKS_DURATION"
  fi
  if [[ "$confidence" != "null" ]]; then
    printf '  confidence: %sx\n' "$confidence"
  fi
}

ar_run_one_result() {
  local status="$1"
  local description="$2"
  local hypothesis="$3"
  local notes="$4"
  local adapter="$5"
  local metrics_json="$6"
  local metric="$7"
  local confidence="$8"

  local commit_ref
  commit_ref="$(ar_git_short_head)"

  if [[ "$status" == "keep" ]]; then
    local commit_note
    commit_note="$(ar_git_commit_keep "$description" "$AR_STATE_METRIC_NAME" "$metric" "$metrics_json")"
    commit_ref="$(ar_git_short_head)"
    if [[ -n "$commit_note" ]]; then
      ar_info "Git: $commit_note"
    fi
    ar_state_append_result "$commit_ref" "$metric" "$metrics_json" "$status" "$description" "$AR_STATE_CURRENT_SEGMENT" "$confidence" "$AR_RUN_DURATION_SECONDS" "$adapter" "$hypothesis" "$notes" "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_CHECKS_PASS" "$AR_RUN_CHECKS_TIMED_OUT" "$AR_RUN_CHECKS_DURATION"
  else
    ar_state_append_result "$commit_ref" "$metric" "$metrics_json" "$status" "$description" "$AR_STATE_CURRENT_SEGMENT" "$confidence" "$AR_RUN_DURATION_SECONDS" "$adapter" "$hypothesis" "$notes" "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_CHECKS_PASS" "$AR_RUN_CHECKS_TIMED_OUT" "$AR_RUN_CHECKS_DURATION"
    ar_git_revert_non_keep
    ar_info "Git: reverted worktree changes ($status), autoresearch files preserved"
  fi
}

ar_run_baseline_if_needed() {
  if [[ "$AR_STATE_CURRENT_COUNT" != "0" ]]; then
    return 0
  fi

  ar_info "No baseline found for current segment. Running baseline first."
  ar_runtime_write benchmark baseline "baseline"
  ar_runner_run_benchmark "${AUTORESEARCH_TIMEOUT_SECONDS:-600}" "${AUTORESEARCH_CHECKS_TIMEOUT_SECONDS:-300}" "$AR_STATE_METRIC_NAME"

  local status description metric metrics_json confidence
  description="baseline"
  metrics_json="$(ar_metric_metrics_json "$AR_STATE_METRIC_NAME")"
  metric="${AR_PARSED_PRIMARY:-0}"

  if [[ "$AR_RUN_BENCHMARK_PASSED" != "1" ]]; then
    status="crash"
    confidence="null"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    status="checks_failed"
    confidence="null"
  elif [[ -z "$AR_PARSED_PRIMARY" ]]; then
    status="crash"
    confidence="null"
    notes="benchmark passed but did not emit primary METRIC line"
  else
    status="keep"
    confidence="null"
  fi

  ar_run_one_result "$status" "$description" "establish baseline" "baseline run" "baseline" "$metrics_json" "$metric" "$confidence"
  ar_emit_run_summary "$status" "$metric" "$description" "$confidence"

  if [[ "$status" != "keep" ]]; then
    ar_error "Baseline did not complete successfully. Fix the benchmark/checks and try again."
    return 1
  fi

  ar_state_replay
  return 0
}

ar_classify_result() {
  local metric="$1"
  if [[ "$AR_RUN_BENCHMARK_PASSED" != "1" ]]; then
    printf 'crash\n'
    return 0
  fi
  if [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    printf 'checks_failed\n'
    return 0
  fi
  if [[ -z "$AR_PARSED_PRIMARY" ]]; then
    printf 'crash\n'
    return 0
  fi

  local best_reference="$AR_STATE_BEST_METRIC"
  [[ -n "$best_reference" ]] || best_reference="$AR_STATE_BASELINE_METRIC"
  if [[ -z "$best_reference" ]]; then
    printf 'keep\n'
    return 0
  fi

  if ar_metric_is_better "$metric" "$best_reference" "$AR_STATE_DIRECTION"; then
    printf 'keep\n'
  else
    printf 'discard\n'
  fi
}

ar_run_iteration() {
  local adapter="$1"
  ar_require_session_files
  ar_state_replay

  if [[ -n "$AR_STATE_MAX_ITERATIONS" && "$AR_STATE_CURRENT_COUNT" -ge "$AR_STATE_MAX_ITERATIONS" ]]; then
    ar_warn "Maximum experiments reached for current segment (${AR_STATE_MAX_ITERATIONS})."
    return 1
  fi

  if ! ar_run_baseline_if_needed; then
    return 1
  fi

  ar_runtime_write agent "$adapter" "making one experiment"
  ar_run_adapter "$adapter"
  ar_info "Adapter: $adapter"
  ar_info "Experiment: ${AR_ADAPTER_DESCRIPTION}"

  ar_runtime_write benchmark "$adapter" "running benchmark"
  ar_runner_run_benchmark "${AUTORESEARCH_TIMEOUT_SECONDS:-600}" "${AUTORESEARCH_CHECKS_TIMEOUT_SECONDS:-300}" "$AR_STATE_METRIC_NAME"

  local metric status metrics_json confidence
  metric="${AR_PARSED_PRIMARY:-0}"
  metrics_json="$(ar_metric_metrics_json "$AR_STATE_METRIC_NAME")"
  status="$(ar_classify_result "$metric")"
  confidence="$(ar_predict_confidence_for_result "$status" "$metric")"

  ar_run_one_result "$status" "${AR_ADAPTER_DESCRIPTION}" "${AR_ADAPTER_HYPOTHESIS}" "${AR_ADAPTER_NOTES}" "$adapter" "$metrics_json" "$metric" "$confidence"
  ar_emit_run_summary "$status" "$metric" "${AR_ADAPTER_DESCRIPTION}" "$confidence"

  if [[ "$status" == "crash" ]]; then
    printf '  benchmark tail:\n%s\n' "${AR_RUN_OUTPUT_TAIL:-}" >&2
  elif [[ "$status" == "checks_failed" ]]; then
    printf '  checks tail:\n%s\n' "${AR_RUN_CHECKS_TAIL:-}" >&2
  fi
}

ar_run_command() {
  local project_dir="$PWD"
  local adapter="${AUTORESEARCH_ADAPTER:-claude-code}"
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --adapter) adapter="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown run option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  local exit_code=0
  if ! ar_run_iteration "$adapter"; then
    exit_code=$?
  fi
  ar_runtime_clear
  return "$exit_code"
}

ar_loop_command() {
  local project_dir="$PWD"
  local adapter="${AUTORESEARCH_ADAPTER:-claude-code}"
  local iterations=""

  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --adapter) adapter="$2"; shift 2 ;;
      --iterations) iterations="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown loop option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  ar_lock_acquire
  ar_require_session_files
  rm -f "$AR_STOP_PATH"

  local count=0
  while true; do
    if ar_should_stop_loop; then
      ar_warn "Stop file detected. Ending loop."
      rm -f "$AR_STOP_PATH"
      break
    fi

    if [[ -n "$iterations" && "$count" -ge "$iterations" ]]; then
      ar_info "Requested loop iteration limit reached: $iterations"
      break
    fi

    if ! ar_run_iteration "$adapter"; then
      ar_warn "Loop stopped after an unsuccessful iteration."
      break
    fi

    count=$((count + 1))
  done
}

ar_status_command() {
  local project_dir="$PWD"
  local limit=8
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --limit) limit="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown status option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  ar_state_replay
  ar_state_print_summary

  local total="${#AR_STATE_RUN_STATUS[@]}"
  if [[ "$total" == "0" ]]; then
    return 0
  fi

  printf '\nrecent runs:\n'
  local start=0
  local i metric pct sign
  if (( total > limit )); then
    start=$((total - limit))
  fi
  for ((i = start; i < total; i++)); do
    metric="${AR_STATE_RUN_METRICS[$i]}"
    pct=""
    sign=""
    if [[ -n "$AR_STATE_BASELINE_METRIC" && "$AR_STATE_BASELINE_METRIC" != "0" && "${AR_STATE_RUN_SEGMENTS[$i]}" == "$AR_STATE_CURRENT_SEGMENT" && "$metric" != "0" ]]; then
      pct="$(ar_metric_percent_delta "$AR_STATE_BASELINE_METRIC" "$metric")"
      if [[ "$pct" != -* ]]; then
        sign='+'
      fi
      pct=" (${sign}${pct}%)"
    fi
    printf '  #%s %-14s %-10s %-8s %s%s\n' \
      "$((i + 1))" \
      "${AR_STATE_RUN_STATUS[$i]}" \
      "${AR_STATE_RUN_COMMITS[$i]}" \
      "$metric" \
      "${AR_STATE_RUN_DESCRIPTIONS[$i]}" \
      "$pct"
  done

  if [[ -f "$AR_RUNTIME_PATH" ]]; then
    printf '\nruntime:\n'
    jq -r 'to_entries[] | "  \(.key): \(.value)"' "$AR_RUNTIME_PATH"
  fi
}

ar_clear_command() {
  local project_dir="$PWD"
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown clear option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  rm -f "$AR_JSONL_PATH" "$AR_RUNTIME_PATH" "$AR_STOP_PATH" "$AR_LOCK_PATH"
  ar_info "Cleared autoresearch.jsonl and runtime control files."
}

ar_stop_command() {
  local project_dir="$PWD"
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown stop option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  mkdir -p "$AR_CONTROL_DIR"
  printf 'stop\n' > "$AR_STOP_PATH"
  ar_info "Stop requested. Any running loop will exit at the next safe boundary."
}

ar_doctor_command() {
  local project_dir="$PWD"
  local adapter=""
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --adapter) adapter="$2"; shift 2 ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown doctor option: $1" ;;
    esac
  done

  ar_require_cmd bash
  ar_require_cmd git
  ar_require_cmd jq
  ar_load_paths "$project_dir"

  printf 'doctor:\n'
  printf '  tool root: %s\n' "$AR_TOOL_ROOT"
  printf '  session dir: %s\n' "$AR_SESSION_DIR"
  printf '  work dir: %s\n' "$AR_WORK_DIR"
  printf '  git dir: %s\n' "$AR_GIT_DIR"
  printf '  benchmark script: %s\n' "$AR_SH_PATH"
  printf '  checks script: %s\n' "$AR_CHECKS_PATH"
  printf '  jsonl: %s\n' "$AR_JSONL_PATH"
  [[ -f "$AR_MD_PATH" ]] && printf '  autoresearch.md: present\n' || printf '  autoresearch.md: missing\n'
  [[ -x "$AR_SH_PATH" ]] && printf '  autoresearch.sh: executable\n' || printf '  autoresearch.sh: missing or not executable\n'
  if [[ -f "$AR_CHECKS_PATH" ]]; then
    [[ -x "$AR_CHECKS_PATH" ]] && printf '  autoresearch.checks.sh: executable\n' || printf '  autoresearch.checks.sh: present but not executable\n'
  else
    printf '  autoresearch.checks.sh: not configured\n'
  fi

  case "$adapter" in
    claude-code)
      if command -v claude >/dev/null 2>&1; then printf '  adapter claude-code: ok\n'; else printf '  adapter claude-code: missing claude CLI\n'; fi
      ;;
    codex-cli)
      if command -v codex >/dev/null 2>&1; then printf '  adapter codex-cli: ok\n'; else printf '  adapter codex-cli: missing codex CLI\n'; fi
      ;;
    generic)
      if [[ -n "${AUTORESEARCH_GENERIC_ADAPTER_CMD:-}" ]]; then printf '  adapter generic: configured\n'; else printf '  adapter generic: set AUTORESEARCH_GENERIC_ADAPTER_CMD\n'; fi
      ;;
  esac
}

ar_main() {
  local command="${1:-}"
  if [[ -z "$command" ]]; then
    ar_usage
    return 0
  fi
  shift || true

  case "$command" in
    init) ar_init_command "$@" ;;
    run) ar_run_command "$@" ;;
    loop|resume) ar_loop_command "$@" ;;
    status) ar_status_command "$@" ;;
    clear) ar_clear_command "$@" ;;
    stop) ar_stop_command "$@" ;;
    doctor) ar_doctor_command "$@" ;;
    -h|--help|help) ar_usage ;;
    *) ar_die "Unknown command: $command" ;;
  esac
}
