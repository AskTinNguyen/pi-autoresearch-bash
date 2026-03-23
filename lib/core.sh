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
AR_LAST_FAILURE_REASON=""
AR_LAST_INFRASTRUCTURE_FAILURE=0
AR_LAST_CLASSIFIED_STATUS=""

ar_usage() {
  cat <<'EOF'
Usage: autoresearch <command> [options]

Commands:
  setup     Guided bootstrap for a repo plus recommended next steps
  init      Bootstrap autoresearch files and append a config header
  init-experiment  Initialize a Codex-managed experiment session
  run       Run one autoresearch iteration (or baseline if none exists)
  run-experiment   Run benchmark/checks on the current worktree and persist the result for logging
  log-experiment   Classify and record the most recent run-experiment result
  loop      Run iterations until interrupted, stopped, or maxIterations reached
  resume    Alias for loop
  status    Show current session summary and recent runs
  status-experiment  Show status focused on Codex-managed experiment flow
  watch     Refresh status repeatedly like a lightweight dashboard
  repair    Repair a malformed autoresearch.jsonl by truncating from the first bad line
  clear     Delete autoresearch.jsonl and reset runtime control files
  clear-experiment  Delete autoresearch state plus any pending run result
  stop      Ask a running loop to stop at the next safe boundary
  doctor    Validate dependencies, scripts, and adapter availability

Common options:
  --project-dir <dir>          Operate on a different target directory (default: current dir)
  --force-new-metrics          Allow a run to introduce new secondary metrics for this iteration

Examples:
  autoresearch setup \
    --name "Optimize test runtime" \
    --metric-name total_ms \
    --benchmark-command 'pnpm test:perf'

  autoresearch init \
    --name "Optimize test runtime" \
    --objective "Reduce end-to-end test wall time" \
    --metric-name total_ms \
    --metric-unit ms \
    --direction lower \
    --benchmark-command 'pnpm test:perf'

  autoresearch loop --adapter claude-code
  autoresearch run --adapter codex-cli --force-new-metrics
  autoresearch run-experiment --json
  autoresearch log-experiment --description "memoize parser"
  autoresearch status --json
  autoresearch watch --seconds 2
  autoresearch repair
EOF
}

ar_runtime_write() {
  local phase="$1"
  local adapter="${2:-}"
  local note="${3:-}"
  local description="${4:-}"
  local iteration="${5:-}"
  local now loop_started
  now="$(date +%s)"
  loop_started="$now"
  if [[ -f "$AR_RUNTIME_PATH" ]]; then
    loop_started="$(jq -r --arg now "$now" '.loopStartedAt // ($now|tonumber)' "$AR_RUNTIME_PATH" 2>/dev/null || printf '%s' "$now")"
  fi

  jq -nc \
    --arg phase "$phase" \
    --arg adapter "$adapter" \
    --arg note "$note" \
    --arg description "$description" \
    --arg pid "$$" \
    --arg ppid "$PPID" \
    --arg hostname "$(ar_hostname)" \
    --arg cwd "$AR_WORK_DIR" \
    --arg updatedAt "$now" \
    --arg loopStartedAt "$loop_started" \
    --arg iteration "$iteration" \
    '{
      phase: $phase,
      adapter: $adapter,
      note: $note,
      description: (if $description == "" then null else $description end),
      pid: ($pid|tonumber),
      ppid: ($ppid|tonumber),
      hostname: $hostname,
      cwd: $cwd,
      updatedAt: ($updatedAt|tonumber),
      loopStartedAt: ($loopStartedAt|tonumber),
      iteration: (if $iteration == "" then null else ($iteration|tonumber) end)
    }' > "$AR_RUNTIME_PATH"
  AR_RUNTIME_PHASE="$phase"
}

ar_runtime_clear() {
  rm -f "$AR_RUNTIME_PATH"
  AR_RUNTIME_PHASE="idle"
}

ar_lock_acquire() {
  if [[ -f "$AR_LOCK_PATH" ]]; then
    local pid cmd started hostname
    pid="$(jq -r '.pid // 0' "$AR_LOCK_PATH" 2>/dev/null || printf '0')"
    cmd="$(jq -r '.command // ""' "$AR_LOCK_PATH" 2>/dev/null || true)"
    started="$(jq -r '.startedAt // 0' "$AR_LOCK_PATH" 2>/dev/null || printf '0')"
    hostname="$(jq -r '.hostname // "unknown-host"' "$AR_LOCK_PATH" 2>/dev/null || printf 'unknown-host')"
    if [[ "$pid" != "0" ]] && kill -0 "$pid" >/dev/null 2>&1; then
      ar_die "Another autoresearch loop is already running (pid $pid on $hostname, started $started). Command: ${cmd:-unknown}. Use 'autoresearch stop' or inspect the lock file at $AR_LOCK_PATH."
    fi
    ar_warn "Removing stale lock: $AR_LOCK_PATH"
    rm -f "$AR_LOCK_PATH"
  fi

  jq -nc \
    --arg pid "$$" \
    --arg cwd "$AR_WORK_DIR" \
    --arg startedAt "$(date +%s)" \
    --arg hostname "$(ar_hostname)" \
    --arg user "${USER:-unknown-user}" \
    --arg command "$(ar_process_command "$$")" \
    '{pid: ($pid|tonumber), cwd: $cwd, startedAt: ($startedAt|tonumber), hostname: $hostname, user: $user, command: $command}' > "$AR_LOCK_PATH"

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

ar_parse_common_run_flags() {
  local args=()
  AR_ALLOW_NEW_SECONDARY_METRICS=0
  while (( "$#" )); do
    case "$1" in
      --force-new-metrics)
        AR_ALLOW_NEW_SECONDARY_METRICS=1
        shift
        ;;
      *)
        args+=("$1")
        shift
        ;;
    esac
  done
  printf '%s\n' "${args[@]}"
}

ar_reason_is_fatal() {
  case "$1" in
    missing_primary_metric|secondary_metric_contract_violation|jsonl_corrupt)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

ar_count_ideas() {
  if [[ ! -f "$AR_IDEAS_PATH" ]]; then
    printf '0\n'
    return 0
  fi
  awk 'BEGIN { count = 0 } /^[[:space:]]*-/ { count++ } END { print count }' "$AR_IDEAS_PATH"
}

ar_pending_run_clear() {
  rm -f "$AR_PENDING_RUN_PATH"
}

ar_pending_run_write() {
  local metric="$1"
  local metrics_json="$2"
  local metric_present="${3:-0}"

  jq -nc \
    --arg metricName "$AR_STATE_METRIC_NAME" \
    --arg metricUnit "$AR_STATE_METRIC_UNIT" \
    --arg direction "$AR_STATE_DIRECTION" \
    --argjson metric "$metric" \
    --argjson metricPresent "$metric_present" \
    --argjson metrics "$metrics_json" \
    --argjson benchmarkExitCode "$AR_RUN_EXIT_CODE" \
    --argjson benchmarkTimedOut "$AR_RUN_TIMED_OUT" \
    --argjson benchmarkPassed "$AR_RUN_BENCHMARK_PASSED" \
    --argjson wallClockSeconds "$AR_RUN_DURATION_SECONDS" \
    --arg benchmarkOutputTail "$AR_RUN_OUTPUT_TAIL" \
    --argjson checksPass "$( [[ "$AR_RUN_CHECKS_PASS" == "null" ]] && printf 'null' || printf '%s' "$AR_RUN_CHECKS_PASS" )" \
    --argjson checksTimedOut "$AR_RUN_CHECKS_TIMED_OUT" \
    --argjson checksDuration "$AR_RUN_CHECKS_DURATION" \
    --arg checksOutputTail "$AR_RUN_CHECKS_TAIL" \
    --argjson createdAt "$(date +%s)" \
    '{
      metricName: $metricName,
      metricUnit: $metricUnit,
      direction: $direction,
      metric: (if $metricPresent == 1 then $metric else null end),
      metrics: $metrics,
      benchmarkExitCode: $benchmarkExitCode,
      benchmarkTimedOut: ($benchmarkTimedOut == 1),
      benchmarkPassed: ($benchmarkPassed == 1),
      wallClockSeconds: $wallClockSeconds,
      benchmarkOutputTail: (if $benchmarkOutputTail == "" then null else $benchmarkOutputTail end),
      checksPass: $checksPass,
      checksTimedOut: ($checksTimedOut == 1),
      checksDuration: $checksDuration,
      checksOutputTail: (if $checksOutputTail == "" then null else $checksOutputTail end),
      createdAt: $createdAt
    }' > "$AR_PENDING_RUN_PATH"
}

ar_pending_run_json() {
  if [[ -f "$AR_PENDING_RUN_PATH" ]]; then
    cat "$AR_PENDING_RUN_PATH"
  else
    printf 'null\n'
  fi
}

ar_pending_run_hydrate_runner_state() {
  local pending_json="$1"

  ar_metric_reset
  AR_RUN_EXIT_CODE="$(jq -r '.benchmarkExitCode' <<<"$pending_json")"
  AR_RUN_TIMED_OUT="$(jq -r 'if .benchmarkTimedOut then 1 else 0 end' <<<"$pending_json")"
  AR_RUN_BENCHMARK_PASSED="$(jq -r 'if .benchmarkPassed then 1 else 0 end' <<<"$pending_json")"
  AR_RUN_DURATION_SECONDS="$(jq -r '.wallClockSeconds' <<<"$pending_json")"
  AR_RUN_OUTPUT_TAIL="$(jq -r '.benchmarkOutputTail // ""' <<<"$pending_json")"
  AR_RUN_OUTPUT_FILE=""
  AR_RUN_CHECKS_PASS="$(jq -r 'if .checksPass == null then "null" else (.checksPass|tostring) end' <<<"$pending_json")"
  AR_RUN_CHECKS_TIMED_OUT="$(jq -r 'if .checksTimedOut then 1 else 0 end' <<<"$pending_json")"
  AR_RUN_CHECKS_DURATION="$(jq -r '.checksDuration' <<<"$pending_json")"
  AR_RUN_CHECKS_TAIL="$(jq -r '.checksOutputTail // ""' <<<"$pending_json")"
  AR_RUN_CHECKS_OUTPUT_FILE=""
  AR_PARSED_PRIMARY="$(jq -r 'if .metric == null then "" else (.metric|tostring) end' <<<"$pending_json")"
}

ar_run_experiment_print_json() {
  local pending_json
  pending_json="$(ar_pending_run_json)"
  jq -nc \
    --argjson run "$pending_json" \
    --argjson baselineMissing "$( [[ "$AR_STATE_CURRENT_COUNT" == "0" ]] && printf 'true' || printf 'false' )" \
    '{
      pendingRun: $run,
      baselineMissing: $baselineMissing
    }'
}

ar_cli_command() {
  local installed
  installed="$(command -v autoresearch 2>/dev/null || true)"
  if [[ -n "$installed" ]]; then
    printf 'autoresearch\n'
  else
    printf '%s/bin/autoresearch\n' "$AR_TOOL_ROOT"
  fi
}

ar_default_adapter() {
  if [[ -n "${AUTORESEARCH_ADAPTER:-}" ]]; then
    printf '%s\n' "$AUTORESEARCH_ADAPTER"
  elif [[ -n "$AR_DEFAULT_ADAPTER" ]]; then
    printf '%s\n' "$AR_DEFAULT_ADAPTER"
  elif [[ -n "${AUTORESEARCH_GENERIC_ADAPTER_CMD:-}" || -n "$AR_GENERIC_ADAPTER_CMD_CONFIG" ]]; then
    printf 'generic\n'
  elif command -v codex >/dev/null 2>&1; then
    printf 'codex-cli\n'
  elif command -v claude >/dev/null 2>&1; then
    printf 'claude-code\n'
  else
    printf 'generic\n'
  fi
}

ar_prompt_with_default() {
  local label="$1"
  local default_value="${2:-}"
  local response=""

  if [[ -n "$default_value" ]]; then
    printf '%s [%s]: ' "$label" "$default_value" >&2
  else
    printf '%s: ' "$label" >&2
  fi
  IFS= read -r response
  if [[ -n "$response" ]]; then
    printf '%s\n' "$response"
  else
    printf '%s\n' "$default_value"
  fi
}

ar_setup_write_generic_adapter_stub() {
  local force="${1:-0}"
  if [[ -f "$AR_ADAPTER_STUB_PATH" && "$force" != "1" ]]; then
    return 0
  fi

  ar_write_file_from_template \
    "$AR_TOOL_ROOT/templates/autoresearch.adapter.sh.tpl" \
    "$AR_ADAPTER_STUB_PATH"
  chmod +x "$AR_ADAPTER_STUB_PATH"
}

ar_setup_print_next_steps() {
  local adapter="$1"
  local cli_cmd
  cli_cmd="$(ar_cli_command)"

  ar_info "Setup complete."
  case "$adapter" in
    generic)
      ar_info "Next steps:"
      printf '  1. Review %s and replace the stub with your real agent command.\n' "$AR_ADAPTER_STUB_PATH"
      printf '  2. Run %s run --project-dir %s\n' "$cli_cmd" "$AR_SESSION_DIR"
      printf '  3. When ready, run %s loop --project-dir %s\n' "$cli_cmd" "$AR_SESSION_DIR"
      printf '  4. Check progress with %s status --project-dir %s --json\n' "$cli_cmd" "$AR_SESSION_DIR"
      ;;
    *)
      ar_info "Next steps:"
      printf '  1. Run %s run --project-dir %s --adapter %s\n' "$cli_cmd" "$AR_SESSION_DIR" "$adapter"
      printf '  2. Then run %s loop --project-dir %s --adapter %s\n' "$cli_cmd" "$AR_SESSION_DIR" "$adapter"
      printf '  3. Check progress with %s status --project-dir %s --json\n' "$cli_cmd" "$AR_SESSION_DIR"
      ;;
  esac
}

ar_setup_command() {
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
  local adapter=""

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
      --adapter) adapter="$2"; shift 2 ;;
      --force) force=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown setup option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"

  local repo_name
  repo_name="$(basename "$AR_SESSION_DIR")"
  if [[ -t 0 ]]; then
    [[ -n "$name" ]] || name="$(ar_prompt_with_default "Research session name" "Optimize $repo_name")"
    [[ -n "$objective" ]] || objective="$(ar_prompt_with_default "Objective" "$name")"
    [[ -n "$metric_name" ]] || metric_name="$(ar_prompt_with_default "Primary metric name" "total_ms")"
    [[ -n "$metric_unit" ]] || metric_unit="$(ar_prompt_with_default "Primary metric unit" "ms")"
    [[ -n "$direction" ]] || direction="$(ar_prompt_with_default "Metric direction (lower|higher)" "lower")"
    [[ -n "$benchmark_command" ]] || benchmark_command="$(ar_prompt_with_default "Benchmark command" "")"
    if [[ -z "$adapter" ]]; then
      adapter="$(ar_prompt_with_default "Adapter (generic|codex-cli|claude-code)" "$(ar_default_adapter)")"
    fi
  fi

  [[ -n "$name" ]] || ar_die "setup requires --name in non-interactive mode"
  [[ -n "$metric_name" ]] || ar_die "setup requires --metric-name in non-interactive mode"
  [[ -n "$benchmark_command" ]] || ar_die "setup requires --benchmark-command in non-interactive mode"
  [[ -n "$objective" ]] || objective="$name"
  [[ -n "$adapter" ]] || adapter="$(ar_default_adapter)"
  case "$adapter" in
    generic|codex-cli|claude-code) ;;
    *) ar_die "setup --adapter must be one of: generic, codex-cli, claude-code" ;;
  esac

  local -a init_args=(
    --project-dir "$project_dir"
    --name "$name"
    --objective "$objective"
    --metric-name "$metric_name"
    --metric-unit "$metric_unit"
    --direction "$direction"
    --benchmark-command "$benchmark_command"
    --files-in-scope "$files_in_scope"
    --off-limits "$off_limits"
    --constraints "$constraints"
  )
  if [[ -n "$checks_command" ]]; then
    init_args+=(--checks-command "$checks_command")
  fi
  if [[ -n "$working_dir" ]]; then
    init_args+=(--working-dir "$working_dir")
  fi
  if [[ -n "$max_iterations" ]]; then
    init_args+=(--max-iterations "$max_iterations")
  fi
  if [[ "$force" == "1" ]]; then
    init_args+=(--force)
  fi

  ar_init_command "${init_args[@]}"

  ar_load_paths "$project_dir"

  local generic_adapter_command=""
  if [[ "$adapter" == "generic" ]]; then
    ar_setup_write_generic_adapter_stub "$force"
    generic_adapter_command="./$(basename "$AR_ADAPTER_STUB_PATH")"
  fi

  ar_write_config "$working_dir" "$max_iterations" "$adapter" "$generic_adapter_command"
  ar_load_paths "$project_dir"
  ar_setup_print_next_steps "$adapter"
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
  local cli_cmd
  cli_cmd="$(ar_cli_command)"
  ar_info "Next step: run '$cli_cmd setup --project-dir $AR_SESSION_DIR --adapter generic' or '$cli_cmd loop --project-dir $AR_SESSION_DIR --adapter codex-cli'."
}

ar_init_experiment_command() {
  local project_dir="$PWD"
  local args=("$@")
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      *) shift ;;
    esac
  done

  ar_init_command "${args[@]}"
  ar_load_paths "$project_dir"
  local cli_cmd
  cli_cmd="$(ar_cli_command)"
  ar_info "Codex-managed next steps:"
  printf '  1. Edit files for one experiment.\n'
  printf '  2. Run %s run-experiment --project-dir %s --json\n' "$cli_cmd" "$AR_SESSION_DIR"
  printf '  3. Run %s log-experiment --project-dir %s --description \"...\" --hypothesis \"...\"\n' "$cli_cmd" "$AR_SESSION_DIR"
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
  printf '  reason: %s\n' "${AR_LAST_FAILURE_REASON:-unspecified}"
  printf '  benchmark: exit=%s timed_out=%s output=%s\n' "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_OUTPUT_FILE"

  if [[ "$AR_RUN_CHECKS_PASS" == "true" ]]; then
    printf '  checks: passed in %ss\n' "$AR_RUN_CHECKS_DURATION"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    printf '  checks: failed in %ss (timed_out=%s, output=%s)\n' "$AR_RUN_CHECKS_DURATION" "$AR_RUN_CHECKS_TIMED_OUT" "$AR_RUN_CHECKS_OUTPUT_FILE"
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
  local failure_reason="$9"

  local commit_ref
  commit_ref="$(ar_git_short_head)"

  if [[ "$status" == "keep" ]]; then
    local commit_note
    ar_runtime_write commit "$adapter" "committing kept experiment" "$description" "$((AR_STATE_TOTAL_RUNS + 1))"
    commit_note="$(ar_git_commit_keep "$description" "$AR_STATE_METRIC_NAME" "$metric" "$metrics_json")"
    commit_ref="$(ar_git_short_head)"
    if [[ -n "$commit_note" ]]; then
      ar_info "Git: $commit_note"
    fi
    ar_state_append_result "$commit_ref" "$metric" "$metrics_json" "$status" "$description" "$AR_STATE_CURRENT_SEGMENT" "$confidence" "$AR_RUN_DURATION_SECONDS" "$adapter" "$hypothesis" "$notes" "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_CHECKS_PASS" "$AR_RUN_CHECKS_TIMED_OUT" "$AR_RUN_CHECKS_DURATION" "$failure_reason"
  else
    ar_state_append_result "$commit_ref" "$metric" "$metrics_json" "$status" "$description" "$AR_STATE_CURRENT_SEGMENT" "$confidence" "$AR_RUN_DURATION_SECONDS" "$adapter" "$hypothesis" "$notes" "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_CHECKS_PASS" "$AR_RUN_CHECKS_TIMED_OUT" "$AR_RUN_CHECKS_DURATION" "$failure_reason"
    ar_runtime_write revert "$adapter" "reverting non-kept experiment" "$description" "$((AR_STATE_TOTAL_RUNS + 1))"
    ar_git_revert_non_keep
    ar_info "Git: reverted worktree changes ($status), autoresearch files preserved"
  fi
}

ar_classify_result() {
  local metric="$1"
  local metrics_json="$2"
  local allow_new_metrics="$3"
  AR_LAST_FAILURE_REASON=""
  AR_LAST_INFRASTRUCTURE_FAILURE=0
  AR_LAST_CLASSIFIED_STATUS=""

  if [[ "$AR_RUN_TIMED_OUT" == "1" ]]; then
    AR_LAST_FAILURE_REASON="benchmark_timeout"
    AR_LAST_CLASSIFIED_STATUS="crash"
    return 0
  fi

  if [[ "$AR_RUN_BENCHMARK_PASSED" != "1" ]]; then
    AR_LAST_FAILURE_REASON="benchmark_failed"
    AR_LAST_CLASSIFIED_STATUS="crash"
    return 0
  fi

  if [[ "$AR_RUN_CHECKS_PASS" == "false" && "$AR_RUN_CHECKS_TIMED_OUT" == "1" ]]; then
    AR_LAST_FAILURE_REASON="checks_timeout"
    AR_LAST_CLASSIFIED_STATUS="checks_failed"
    return 0
  fi

  if [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    AR_LAST_FAILURE_REASON="checks_failed"
    AR_LAST_CLASSIFIED_STATUS="checks_failed"
    return 0
  fi

  if [[ -z "$AR_PARSED_PRIMARY" ]]; then
    AR_LAST_FAILURE_REASON="missing_primary_metric"
    AR_LAST_INFRASTRUCTURE_FAILURE=1
    AR_LAST_CLASSIFIED_STATUS="crash"
    return 0
  fi

  if ! ar_state_validate_secondary_metrics "$metrics_json" "$allow_new_metrics"; then
    AR_LAST_FAILURE_REASON="secondary_metric_contract_violation"
    AR_LAST_INFRASTRUCTURE_FAILURE=1
    AR_LAST_CLASSIFIED_STATUS="crash"
    return 0
  fi

  local best_reference="$AR_STATE_BEST_METRIC"
  [[ -n "$best_reference" ]] || best_reference="$AR_STATE_BASELINE_METRIC"
  if [[ -z "$best_reference" ]]; then
    AR_LAST_FAILURE_REASON="baseline_established"
    AR_LAST_CLASSIFIED_STATUS="keep"
    return 0
  fi

  if ar_metric_is_better "$metric" "$best_reference" "$AR_STATE_DIRECTION"; then
    AR_LAST_FAILURE_REASON="improved_primary_metric"
    AR_LAST_CLASSIFIED_STATUS="keep"
  else
    AR_LAST_FAILURE_REASON="primary_metric_not_improved"
    AR_LAST_CLASSIFIED_STATUS="discard"
  fi
}

ar_run_baseline_if_needed() {
  if [[ "$AR_STATE_CURRENT_COUNT" != "0" ]]; then
    return 0
  fi

  ar_info "No baseline found for current segment. Running baseline first."
  ar_runtime_write benchmark baseline "baseline" "baseline" "$((AR_STATE_TOTAL_RUNS + 1))"
  ar_runner_run_benchmark "${AUTORESEARCH_TIMEOUT_SECONDS:-600}" "${AUTORESEARCH_CHECKS_TIMEOUT_SECONDS:-300}" "$AR_STATE_METRIC_NAME"

  local status description metric metrics_json confidence notes
  description="baseline"
  notes="baseline run"
  metrics_json="$(ar_metric_metrics_json "$AR_STATE_METRIC_NAME")"
  metric="${AR_PARSED_PRIMARY:-0}"
  confidence="null"

  if [[ "$AR_RUN_TIMED_OUT" == "1" ]]; then
    status="crash"
    AR_LAST_FAILURE_REASON="benchmark_timeout"
  elif [[ "$AR_RUN_BENCHMARK_PASSED" != "1" ]]; then
    status="crash"
    AR_LAST_FAILURE_REASON="benchmark_failed"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" && "$AR_RUN_CHECKS_TIMED_OUT" == "1" ]]; then
    status="checks_failed"
    AR_LAST_FAILURE_REASON="checks_timeout"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    status="checks_failed"
    AR_LAST_FAILURE_REASON="checks_failed"
  elif [[ -z "$AR_PARSED_PRIMARY" ]]; then
    status="crash"
    AR_LAST_FAILURE_REASON="missing_primary_metric"
    notes="benchmark passed but did not emit primary METRIC line"
  else
    status="keep"
    AR_LAST_FAILURE_REASON="baseline_established"
  fi

  ar_run_one_result "$status" "$description" "establish baseline" "$notes" "baseline" "$metrics_json" "$metric" "$confidence" "$AR_LAST_FAILURE_REASON"
  ar_emit_run_summary "$status" "$metric" "$description" "$confidence"

  if [[ "$status" != "keep" ]]; then
    ar_error "Baseline did not complete successfully. Fix the benchmark/checks and try again."
    return 1
  fi

  ar_state_replay
  return 0
}

ar_run_iteration() {
  local adapter="$1"
  local allow_new_metrics="${2:-0}"
  ar_require_session_files
  ar_state_replay

  if [[ -n "$AR_STATE_MAX_ITERATIONS" && "$AR_STATE_CURRENT_COUNT" -ge "$AR_STATE_MAX_ITERATIONS" ]]; then
    ar_warn "Maximum experiments reached for current segment (${AR_STATE_MAX_ITERATIONS})."
    return 1
  fi

  if ! ar_run_baseline_if_needed; then
    return 1
  fi

  ar_runtime_write agent "$adapter" "making one experiment" "" "$((AR_STATE_TOTAL_RUNS + 1))"
  ar_run_adapter "$adapter"
  ar_info "Adapter: $adapter"
  ar_info "Experiment: ${AR_ADAPTER_DESCRIPTION}"

  ar_runtime_write benchmark "$adapter" "running benchmark" "${AR_ADAPTER_DESCRIPTION}" "$((AR_STATE_TOTAL_RUNS + 1))"
  ar_runner_run_benchmark "${AUTORESEARCH_TIMEOUT_SECONDS:-600}" "${AUTORESEARCH_CHECKS_TIMEOUT_SECONDS:-300}" "$AR_STATE_METRIC_NAME"

  local metric status metrics_json confidence notes
  metric="${AR_PARSED_PRIMARY:-0}"
  metrics_json="$(ar_metric_metrics_json "$AR_STATE_METRIC_NAME")"
  ar_classify_result "$metric" "$metrics_json" "$allow_new_metrics"
  status="$AR_LAST_CLASSIFIED_STATUS"
  confidence="$(ar_predict_confidence_for_result "$status" "$metric")"
  notes="${AR_ADAPTER_NOTES}"
  if [[ "$AR_LAST_FAILURE_REASON" == "secondary_metric_contract_violation" ]]; then
    notes="$(ar_trim "$notes ${AR_STATE_METRIC_VALIDATION_ERROR}")"
  elif [[ "$AR_LAST_FAILURE_REASON" == "missing_primary_metric" ]]; then
    notes="$(ar_trim "$notes benchmark passed but did not emit primary METRIC line")"
  fi

  ar_run_one_result "$status" "${AR_ADAPTER_DESCRIPTION}" "${AR_ADAPTER_HYPOTHESIS}" "$notes" "$adapter" "$metrics_json" "$metric" "$confidence" "$AR_LAST_FAILURE_REASON"
  ar_emit_run_summary "$status" "$metric" "${AR_ADAPTER_DESCRIPTION}" "$confidence"

  if [[ "$status" == "crash" ]]; then
    printf '  benchmark tail:\n%s\n' "${AR_RUN_OUTPUT_TAIL:-}" >&2
  elif [[ "$status" == "checks_failed" ]]; then
    printf '  checks tail:\n%s\n' "${AR_RUN_CHECKS_TAIL:-}" >&2
  fi

  if ar_reason_is_fatal "$AR_LAST_FAILURE_REASON"; then
    ar_error "Stopping loop because this looks like a broken benchmark contract: ${AR_LAST_FAILURE_REASON}"
    return 1
  fi

  return 0
}

ar_status_recent_runs_json() {
  local limit="$1"
  local total="${#AR_STATE_RUN_STATUS[@]}"
  local start=0
  local recent='[]'
  local i metric delta
  if (( total > limit )); then
    start=$((total - limit))
  fi
  for ((i = start; i < total; i++)); do
    metric="${AR_STATE_RUN_METRICS[$i]}"
    delta="null"
    if [[ -n "$AR_STATE_BASELINE_METRIC" && "$AR_STATE_BASELINE_METRIC" != "0" && "${AR_STATE_RUN_SEGMENTS[$i]}" == "$AR_STATE_CURRENT_SEGMENT" && "$metric" != "0" ]]; then
      delta="$(ar_metric_percent_delta "$AR_STATE_BASELINE_METRIC" "$metric")"
    fi
    recent="$(jq -nc \
      --argjson arr "$recent" \
      --argjson run "$((i + 1))" \
      --argjson segment "${AR_STATE_RUN_SEGMENTS[$i]}" \
      --arg status "${AR_STATE_RUN_STATUS[$i]}" \
      --arg commit "${AR_STATE_RUN_COMMITS[$i]}" \
      --arg description "${AR_STATE_RUN_DESCRIPTIONS[$i]}" \
      --arg adapter "${AR_STATE_RUN_ADAPTERS[$i]}" \
      --arg failureReason "${AR_STATE_RUN_FAILURE_REASONS[$i]}" \
      --arg timestamp "${AR_STATE_RUN_TIMESTAMPS[$i]}" \
      --argjson metric "$metric" \
      --argjson metrics "${AR_STATE_RUN_SECONDARY_JSON[$i]}" \
      --arg confidence "${AR_STATE_RUN_CONFIDENCE[$i]}" \
      --arg delta "$delta" \
      '$arr + [{
        run: $run,
        segment: $segment,
        status: $status,
        commit: $commit,
        description: $description,
        adapter: $adapter,
        failureReason: (if $failureReason == "" then null else $failureReason end),
        timestamp: ($timestamp|tonumber),
        metric: $metric,
        metrics: $metrics,
        confidence: (if $confidence == "null" or $confidence == "" then null else ($confidence|tonumber) end),
        deltaPctFromCurrentBaseline: (if $delta == "null" then null else ($delta|tonumber) end)
      }]' )"
  done
  printf '%s\n' "$recent"
}

ar_status_segments_json() {
  declare -A seg_total=()
  declare -A seg_keep=()
  declare -A seg_discard=()
  declare -A seg_crash=()
  declare -A seg_checks_failed=()
  local i seg segments='[]'

  for ((i = 0; i < ${#AR_STATE_RUN_STATUS[@]}; i++)); do
    seg="${AR_STATE_RUN_SEGMENTS[$i]}"
    seg_total[$seg]=$(( ${seg_total[$seg]:-0} + 1 ))
    case "${AR_STATE_RUN_STATUS[$i]}" in
      keep) seg_keep[$seg]=$(( ${seg_keep[$seg]:-0} + 1 )) ;;
      discard) seg_discard[$seg]=$(( ${seg_discard[$seg]:-0} + 1 )) ;;
      crash) seg_crash[$seg]=$(( ${seg_crash[$seg]:-0} + 1 )) ;;
      checks_failed) seg_checks_failed[$seg]=$(( ${seg_checks_failed[$seg]:-0} + 1 )) ;;
    esac
  done

  local seg_id
  while IFS= read -r seg_id; do
    [[ -n "$seg_id" ]] || continue
    segments="$(jq -nc \
      --argjson arr "$segments" \
      --argjson segment "$seg_id" \
      --argjson total "${seg_total[$seg_id]:-0}" \
      --argjson keep "${seg_keep[$seg_id]:-0}" \
      --argjson discard "${seg_discard[$seg_id]:-0}" \
      --argjson crash "${seg_crash[$seg_id]:-0}" \
      --argjson checksFailed "${seg_checks_failed[$seg_id]:-0}" \
      '$arr + [{segment: $segment, total: $total, keep: $keep, discard: $discard, crash: $crash, checksFailed: $checksFailed}]' )"
  done < <(printf '%s\n' "${!seg_total[@]}" | sort -n)

  printf '%s\n' "$segments"
}

ar_status_runtime_json() {
  if [[ -f "$AR_RUNTIME_PATH" ]]; then
    cat "$AR_RUNTIME_PATH"
  else
    printf 'null\n'
  fi
}

ar_status_lock_json() {
  if [[ -f "$AR_LOCK_PATH" ]]; then
    cat "$AR_LOCK_PATH"
  else
    printf 'null\n'
  fi
}

ar_status_print_json() {
  local limit="$1"
  local recent segments runtime_json lock_json secondary_json pending_run_json
  recent="$(ar_status_recent_runs_json "$limit")"
  segments="$(ar_status_segments_json)"
  runtime_json="$(ar_status_runtime_json)"
  lock_json="$(ar_status_lock_json)"
  pending_run_json="$(ar_pending_run_json)"
  secondary_json="$(printf '%s\n' "${AR_STATE_SECONDARY_NAMES[@]:-}" | jq -Rcs 'split("\n") | map(select(length > 0))')"

  jq -nc \
    --arg name "${AR_STATE_NAME:-unnamed}" \
    --arg metricName "$AR_STATE_METRIC_NAME" \
    --arg metricUnit "$AR_STATE_METRIC_UNIT" \
    --arg direction "$AR_STATE_DIRECTION" \
    --argjson currentSegment "$AR_STATE_CURRENT_SEGMENT" \
    --argjson totalRuns "$AR_STATE_TOTAL_RUNS" \
    --argjson currentRuns "$AR_STATE_CURRENT_COUNT" \
    --argjson kept "$AR_STATE_KEEP_COUNT" \
    --argjson discarded "$AR_STATE_DISCARD_COUNT" \
    --argjson crashed "$AR_STATE_CRASH_COUNT" \
    --argjson checksFailed "$AR_STATE_CHECKS_FAILED_COUNT" \
    --arg baseline "$AR_STATE_BASELINE_METRIC" \
    --arg best "$AR_STATE_BEST_METRIC" \
    --arg confidence "$AR_STATE_CONFIDENCE" \
    --arg maxIterations "${AR_STATE_MAX_ITERATIONS:-}" \
    --argjson secondaryMetrics "$secondary_json" \
    --argjson ideasCount "$(ar_count_ideas)" \
    --argjson recentRuns "$recent" \
    --argjson segments "$segments" \
    --argjson runtime "$runtime_json" \
    --argjson lock "$lock_json" \
    --argjson pendingRun "$pending_run_json" \
    '{
      name: $name,
      metric: {
        name: $metricName,
        unit: $metricUnit,
        direction: $direction,
        secondaryMetrics: $secondaryMetrics
      },
      currentSegment: $currentSegment,
      counts: {
        totalRuns: $totalRuns,
        currentRuns: $currentRuns,
        kept: $kept,
        discarded: $discarded,
        crashed: $crashed,
        checksFailed: $checksFailed
      },
      baselineMetric: (if $baseline == "" then null else ($baseline|tonumber) end),
      bestMetric: (if $best == "" then null else ($best|tonumber) end),
      confidence: (if $confidence == "null" or $confidence == "" then null else ($confidence|tonumber) end),
      maxIterations: (if $maxIterations == "" then null else ($maxIterations|tonumber) end),
      ideasCount: $ideasCount,
      recentRuns: $recentRuns,
      segments: $segments,
      runtime: $runtime,
      lock: $lock,
      pendingRun: $pendingRun
    }'
}

ar_status_experiment_command() {
  local args=(--json)
  while (( "$#" )); do
    case "$1" in
      --project-dir|--limit)
        args+=("$1" "$2")
        shift 2
        ;;
      --json)
        shift
        ;;
      -h|--help)
        ar_usage
        return 0
        ;;
      *)
        ar_die "Unknown status-experiment option: $1"
        ;;
    esac
  done

  ar_status_command "${args[@]}"
}

ar_status_command() {
  local project_dir="$PWD"
  local limit=8
  local json_mode=0
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --limit) limit="$2"; shift 2 ;;
      --json) json_mode=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown status option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  ar_state_replay

  if [[ "$json_mode" == "1" ]]; then
    ar_status_print_json "$limit"
    return 0
  fi

  printf '%s\n' "$(ar_color '36' 'pi-autoresearch-bash status')"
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
  if (( ${#AR_STATE_SECONDARY_NAMES[@]} > 0 )); then
    printf 'secondary metrics: %s\n' "$(ar_join_by ', ' "${AR_STATE_SECONDARY_NAMES[@]}")"
  fi
  printf 'ideas backlog: %s item(s)\n' "$(ar_count_ideas)"

  if [[ ${#AR_STATE_RUN_STATUS[@]} -gt 0 ]]; then
    printf '\nsegment summary:\n'
    ar_status_segments_json | jq -r '.[] | "  segment \(.segment): total=\(.total) keep=\(.keep) discard=\(.discard) crash=\(.crash) checks_failed=\(.checksFailed)"'

    printf '\nrecent runs:\n'
    printf '  %-4s %-4s %-14s %-10s %-8s %-10s %-12s %s\n' '#' 'seg' 'status' 'metric' 'delta' 'adapter' 'commit' 'description'
    local total="${#AR_STATE_RUN_STATUS[@]}"
    local start=0
    local i metric pct sign delta_text
    if (( total > limit )); then
      start=$((total - limit))
    fi
    for ((i = start; i < total; i++)); do
      metric="${AR_STATE_RUN_METRICS[$i]}"
      delta_text='—'
      if [[ -n "$AR_STATE_BASELINE_METRIC" && "$AR_STATE_BASELINE_METRIC" != "0" && "${AR_STATE_RUN_SEGMENTS[$i]}" == "$AR_STATE_CURRENT_SEGMENT" && "$metric" != "0" ]]; then
        pct="$(ar_metric_percent_delta "$AR_STATE_BASELINE_METRIC" "$metric")"
        sign=""
        [[ "$pct" != -* ]] && sign='+'
        delta_text="${sign}${pct}%"
      fi
      printf '  %-4s %-4s %-14s %-10s %-8s %-10s %-12s %s\n' \
        "$((i + 1))" \
        "${AR_STATE_RUN_SEGMENTS[$i]}" \
        "${AR_STATE_RUN_STATUS[$i]}" \
        "$metric" \
        "$delta_text" \
        "${AR_STATE_RUN_ADAPTERS[$i]:-unknown}" \
        "${AR_STATE_RUN_COMMITS[$i]}" \
        "${AR_STATE_RUN_DESCRIPTIONS[$i]}"
      if [[ -n "${AR_STATE_RUN_FAILURE_REASONS[$i]}" ]]; then
        printf '       reason: %s\n' "${AR_STATE_RUN_FAILURE_REASONS[$i]}"
      fi
    done
  fi

  if [[ -f "$AR_LOCK_PATH" ]]; then
    printf '\nlock:\n'
    jq -r 'to_entries[] | "  \(.key): \(.value)"' "$AR_LOCK_PATH"
  fi
  if [[ -f "$AR_RUNTIME_PATH" ]]; then
    printf '\nruntime:\n'
    jq -r 'to_entries[] | "  \(.key): \(.value)"' "$AR_RUNTIME_PATH"
  fi
}

ar_watch_command() {
  local project_dir="$PWD"
  local limit=8
  local seconds=2
  local json_mode=0
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --limit) limit="$2"; shift 2 ;;
      --seconds) seconds="$2"; shift 2 ;;
      --json) json_mode=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown watch option: $1" ;;
    esac
  done

  while true; do
    if [[ -t 1 && "$json_mode" != "1" ]]; then
      printf '\033[2J\033[H'
    fi
    if [[ "$json_mode" == "1" ]]; then
      ar_status_command --project-dir "$project_dir" --limit "$limit" --json
    else
      ar_status_command --project-dir "$project_dir" --limit "$limit"
      printf '\n(refreshing every %ss — Ctrl+C to stop)\n' "$seconds"
    fi
    sleep "$seconds"
  done
}

ar_repair_command() {
  local project_dir="$PWD"
  local dry_run=0
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --dry-run) dry_run=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown repair option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  [[ -f "$AR_JSONL_PATH" ]] || ar_die "No autoresearch.jsonl found at $AR_JSONL_PATH"

  if ar_state_find_first_malformed_line "$AR_JSONL_PATH"; then
    ar_info "autoresearch.jsonl is already valid. No repair needed."
    return 0
  fi

  local bad_line="$AR_STATE_JSONL_ERROR_LINE"
  local backup_path="${AR_JSONL_PATH}.bak.$(date +%Y%m%d%H%M%S)"
  ar_warn "Found malformed JSONL entry at line $bad_line"
  ar_warn "Bad line: ${AR_STATE_JSONL_ERROR_TEXT}"
  if [[ "$dry_run" == "1" ]]; then
    ar_info "Dry run only. No files changed."
    return 0
  fi

  cp "$AR_JSONL_PATH" "$backup_path"
  awk -v max_line="$((bad_line - 1))" 'NR <= max_line { print }' "$backup_path" > "$AR_JSONL_PATH"
  ar_info "Repaired $AR_JSONL_PATH by truncating from line $bad_line onward. Backup: $backup_path"
}

ar_run_command() {
  local project_dir="$PWD"
  local adapter=""
  local parsed=()
  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --adapter) adapter="$2"; shift 2 ;;
      --force-new-metrics) parsed+=("$1"); shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown run option: $1" ;;
    esac
  done
  if (( ${#parsed[@]} > 0 )); then
    ar_parse_common_run_flags "${parsed[@]}" >/dev/null
  else
    AR_ALLOW_NEW_SECONDARY_METRICS=0
  fi

  ar_load_paths "$project_dir"
  ar_pending_run_clear
  [[ -n "$adapter" ]] || adapter="$(ar_default_adapter)"
  local exit_code=0
  if ar_run_iteration "$adapter" "$AR_ALLOW_NEW_SECONDARY_METRICS"; then
    exit_code=0
  else
    exit_code=$?
  fi
  ar_runtime_clear
  return "$exit_code"
}

ar_run_experiment_command() {
  local project_dir="$PWD"
  local timeout_seconds="${AUTORESEARCH_TIMEOUT_SECONDS:-600}"
  local checks_timeout_seconds="${AUTORESEARCH_CHECKS_TIMEOUT_SECONDS:-300}"
  local json_mode=0

  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --timeout-seconds) timeout_seconds="$2"; shift 2 ;;
      --checks-timeout-seconds) checks_timeout_seconds="$2"; shift 2 ;;
      --json) json_mode=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown run-experiment option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  ar_require_session_files
  ar_state_replay
  ar_pending_run_clear
  ar_runtime_write benchmark manual "running benchmark" "manual experiment"
  ar_runner_run_benchmark "$timeout_seconds" "$checks_timeout_seconds" "$AR_STATE_METRIC_NAME"

  local metric metrics_json
  metric="${AR_PARSED_PRIMARY:-0}"
  metrics_json="$(ar_metric_metrics_json "$AR_STATE_METRIC_NAME")"
  ar_pending_run_write "$metric" "$metrics_json" "$( [[ -n "$AR_PARSED_PRIMARY" ]] && printf '1' || printf '0' )"
  ar_runtime_clear

  if [[ "$json_mode" == "1" ]]; then
    ar_run_experiment_print_json
    return 0
  fi

  printf 'run-experiment complete\n'
  printf '  baseline_missing: %s\n' "$( [[ "$AR_STATE_CURRENT_COUNT" == "0" ]] && printf 'true' || printf 'false' )"
  printf '  benchmark_exit=%s timed_out=%s duration=%ss\n' "$AR_RUN_EXIT_CODE" "$AR_RUN_TIMED_OUT" "$AR_RUN_DURATION_SECONDS"
  if [[ -n "$AR_PARSED_PRIMARY" ]]; then
    printf '  metric: %s=%s\n' "$AR_STATE_METRIC_NAME" "$(ar_metric_pretty "$AR_PARSED_PRIMARY" "$AR_STATE_METRIC_UNIT")"
  else
    printf '  metric: missing\n'
  fi
  if [[ "$AR_RUN_CHECKS_PASS" == "true" ]]; then
    printf '  checks: passed in %ss\n' "$AR_RUN_CHECKS_DURATION"
  elif [[ "$AR_RUN_CHECKS_PASS" == "false" ]]; then
    printf '  checks: failed in %ss (timed_out=%s)\n' "$AR_RUN_CHECKS_DURATION" "$AR_RUN_CHECKS_TIMED_OUT"
  else
    printf '  checks: not run\n'
  fi
  printf '  pending_run: %s\n' "$AR_PENDING_RUN_PATH"
}

ar_log_experiment_command() {
  local project_dir="$PWD"
  local description=""
  local hypothesis=""
  local notes=""
  local json_mode=0
  local ideas_json='[]'
  local parsed=()

  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --description) description="$2"; shift 2 ;;
      --hypothesis) hypothesis="$2"; shift 2 ;;
      --notes) notes="$2"; shift 2 ;;
      --idea)
        ideas_json="$(jq -nc --argjson arr "$ideas_json" --arg idea "$2" '$arr + [$idea]')"
        shift 2
        ;;
      --force-new-metrics) parsed+=("$1"); shift ;;
      --json) json_mode=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown log-experiment option: $1" ;;
    esac
  done

  [[ -n "$description" ]] || ar_die "log-experiment requires --description"
  [[ -n "$hypothesis" ]] || ar_die "log-experiment requires --hypothesis"

  if (( ${#parsed[@]} > 0 )); then
    ar_parse_common_run_flags "${parsed[@]}" >/dev/null
  else
    AR_ALLOW_NEW_SECONDARY_METRICS=0
  fi

  ar_load_paths "$project_dir"
  ar_require_session_files
  ar_state_replay
  [[ -f "$AR_PENDING_RUN_PATH" ]] || ar_die "No pending run. Run 'autoresearch run-experiment' first."

  local pending_json metric metrics_json status confidence final_notes
  pending_json="$(ar_pending_run_json)"
  metric="$(jq -r 'if .metric == null then "0" else (.metric|tostring) end' <<<"$pending_json")"
  metrics_json="$(jq -c '.metrics // {}' <<<"$pending_json")"
  ar_pending_run_hydrate_runner_state "$pending_json"
  ar_classify_result "$metric" "$metrics_json" "$AR_ALLOW_NEW_SECONDARY_METRICS"
  status="$AR_LAST_CLASSIFIED_STATUS"
  confidence="$(ar_predict_confidence_for_result "$status" "$metric")"
  final_notes="$notes"

  if [[ "$AR_LAST_FAILURE_REASON" == "secondary_metric_contract_violation" ]]; then
    final_notes="$(ar_trim "$final_notes ${AR_STATE_METRIC_VALIDATION_ERROR}")"
  elif [[ "$AR_LAST_FAILURE_REASON" == "missing_primary_metric" ]]; then
    final_notes="$(ar_trim "$final_notes benchmark passed but did not emit primary METRIC line")"
  elif [[ "$AR_STATE_CURRENT_COUNT" == "0" && "$status" == "keep" ]]; then
    final_notes="$(ar_trim "$final_notes baseline run")"
  fi

  ar_run_one_result "$status" "$description" "$hypothesis" "$final_notes" "manual" "$metrics_json" "$metric" "$confidence" "$AR_LAST_FAILURE_REASON"
  ar_emit_run_summary "$status" "$metric" "$description" "$confidence"
  ar_pending_run_clear
  ar_adapter_append_ideas "$ideas_json"
  ar_runtime_clear

  if [[ "$status" == "crash" ]]; then
    printf '  benchmark tail:\n%s\n' "${AR_RUN_OUTPUT_TAIL:-}" >&2
  elif [[ "$status" == "checks_failed" ]]; then
    printf '  checks tail:\n%s\n' "${AR_RUN_CHECKS_TAIL:-}" >&2
  fi

  if [[ "$json_mode" == "1" ]]; then
    jq -nc \
      --arg status "$status" \
      --arg failureReason "$AR_LAST_FAILURE_REASON" \
      --arg confidence "$confidence" \
      '{
        status: $status,
        failureReason: $failureReason,
        confidence: (if $confidence == "null" then null else ($confidence|tonumber) end)
      }'
  fi
}

ar_loop_command() {
  local project_dir="$PWD"
  local adapter=""
  local iterations=""
  local allow_new_metrics=0

  while (( "$#" )); do
    case "$1" in
      --project-dir) project_dir="$2"; shift 2 ;;
      --adapter) adapter="$2"; shift 2 ;;
      --iterations) iterations="$2"; shift 2 ;;
      --force-new-metrics) allow_new_metrics=1; shift ;;
      -h|--help) ar_usage; return 0 ;;
      *) ar_die "Unknown loop option: $1" ;;
    esac
  done

  ar_load_paths "$project_dir"
  ar_pending_run_clear
  [[ -n "$adapter" ]] || adapter="$(ar_default_adapter)"
  ar_lock_acquire
  ar_require_session_files
  rm -f "$AR_STOP_PATH"

  local count=0
  local exit_code=0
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

    if ar_run_iteration "$adapter" "$allow_new_metrics"; then
      count=$((count + 1))
    else
      exit_code=$?
      ar_warn "Loop stopped after an unsuccessful iteration."
      break
    fi
  done

  return "$exit_code"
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
  rm -f "$AR_JSONL_PATH" "$AR_RUNTIME_PATH" "$AR_STOP_PATH" "$AR_LOCK_PATH" "$AR_PENDING_RUN_PATH"
  ar_info "Cleared autoresearch.jsonl and runtime control files."
}

ar_clear_experiment_command() {
  ar_clear_command "$@"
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
  if git -C "$AR_WORK_DIR" config user.name >/dev/null 2>&1 && git -C "$AR_WORK_DIR" config user.email >/dev/null 2>&1; then
    printf '  git identity: configured\n'
  else
    printf '  git identity: missing user.name or user.email\n'
  fi
  if [[ -f "$AR_JSONL_PATH" ]]; then
    if ar_state_find_first_malformed_line "$AR_JSONL_PATH"; then
      printf '  jsonl integrity: ok\n'
    else
      printf '  jsonl integrity: malformed at line %s\n' "$AR_STATE_JSONL_ERROR_LINE"
    fi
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
    setup) ar_setup_command "$@" ;;
    init) ar_init_command "$@" ;;
    init-experiment) ar_init_experiment_command "$@" ;;
    run) ar_run_command "$@" ;;
    run-experiment) ar_run_experiment_command "$@" ;;
    log-experiment) ar_log_experiment_command "$@" ;;
    loop|resume) ar_loop_command "$@" ;;
    status) ar_status_command "$@" ;;
    status-experiment) ar_status_experiment_command "$@" ;;
    watch) ar_watch_command "$@" ;;
    repair) ar_repair_command "$@" ;;
    clear) ar_clear_command "$@" ;;
    clear-experiment) ar_clear_experiment_command "$@" ;;
    stop) ar_stop_command "$@" ;;
    doctor) ar_doctor_command "$@" ;;
    -h|--help|help) ar_usage ;;
    *) ar_die "Unknown command: $command" ;;
  esac
}
