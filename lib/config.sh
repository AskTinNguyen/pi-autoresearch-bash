#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

AR_SESSION_DIR=""
AR_CONFIG_PATH=""
AR_WORK_DIR=""
AR_JSONL_PATH=""
AR_MD_PATH=""
AR_SH_PATH=""
AR_CHECKS_PATH=""
AR_IDEAS_PATH=""
AR_ADAPTER_STUB_PATH=""
AR_GIT_DIR=""
AR_CONTROL_DIR=""
AR_LOCK_PATH=""
AR_STOP_PATH=""
AR_RUNTIME_PATH=""
AR_PENDING_RUN_PATH=""
AR_MAX_ITERATIONS=""
AR_DEFAULT_ADAPTER=""
AR_GENERIC_ADAPTER_CMD_CONFIG=""

ar_load_paths() {
  local session_dir="${1:-$PWD}"
  session_dir="$(cd "$session_dir" && pwd)"

  AR_SESSION_DIR="$session_dir"
  AR_CONFIG_PATH="$AR_SESSION_DIR/autoresearch.config.json"

  local working_dir=""
  if [[ -f "$AR_CONFIG_PATH" ]]; then
    ar_require_cmd jq
    working_dir="$(jq -r '.workingDir // empty' "$AR_CONFIG_PATH")"
    AR_MAX_ITERATIONS="$(jq -r '.maxIterations // empty' "$AR_CONFIG_PATH")"
    AR_DEFAULT_ADAPTER="$(jq -r '.defaultAdapter // empty' "$AR_CONFIG_PATH")"
    AR_GENERIC_ADAPTER_CMD_CONFIG="$(jq -r '.genericAdapterCommand // empty' "$AR_CONFIG_PATH")"
  else
    AR_MAX_ITERATIONS=""
    AR_DEFAULT_ADAPTER=""
    AR_GENERIC_ADAPTER_CMD_CONFIG=""
  fi

  if [[ -n "$working_dir" ]]; then
    if [[ "$working_dir" = /* ]]; then
      AR_WORK_DIR="$working_dir"
    else
      AR_WORK_DIR="$(cd "$AR_SESSION_DIR" && cd "$working_dir" && pwd)"
    fi
  else
    AR_WORK_DIR="$AR_SESSION_DIR"
  fi

  [[ -d "$AR_WORK_DIR" ]] || ar_die "workingDir does not exist: $AR_WORK_DIR"

  AR_JSONL_PATH="$AR_WORK_DIR/autoresearch.jsonl"
  AR_MD_PATH="$AR_WORK_DIR/autoresearch.md"
  AR_SH_PATH="$AR_WORK_DIR/autoresearch.sh"
  AR_CHECKS_PATH="$AR_WORK_DIR/autoresearch.checks.sh"
  AR_IDEAS_PATH="$AR_WORK_DIR/autoresearch.ideas.md"
  AR_ADAPTER_STUB_PATH="$AR_WORK_DIR/autoresearch.adapter.sh"

  AR_GIT_DIR="$(git -C "$AR_WORK_DIR" rev-parse --git-dir 2>/dev/null || true)"
  [[ -n "$AR_GIT_DIR" ]] || ar_die "Current target is not inside a git repository: $AR_WORK_DIR"
  if [[ "$AR_GIT_DIR" != /* ]]; then
    AR_GIT_DIR="$AR_WORK_DIR/$AR_GIT_DIR"
  fi

  AR_CONTROL_DIR="$AR_GIT_DIR/autoresearch"
  mkdir -p "$AR_CONTROL_DIR"
  AR_LOCK_PATH="$AR_CONTROL_DIR/loop.lock"
  AR_STOP_PATH="$AR_CONTROL_DIR/loop.stop"
  AR_RUNTIME_PATH="$AR_CONTROL_DIR/runtime.json"
  AR_PENDING_RUN_PATH="$AR_CONTROL_DIR/pending-run.json"
}

ar_write_config() {
  local working_dir="${1:-}"
  local max_iterations="${2:-}"
  local default_adapter="${3:-}"
  local generic_adapter_command="${4:-}"

  if [[ -z "$working_dir" && -z "$max_iterations" && -z "$default_adapter" && -z "$generic_adapter_command" ]]; then
    return 0
  fi

  ar_require_cmd jq
  local tmp
  tmp="$(ar_temp_file)"
  jq -n \
    --arg workingDir "$working_dir" \
    --argjson hasWorkingDir "$( [[ -n "$working_dir" ]] && printf 'true' || printf 'false' )" \
    --arg maxIterations "$max_iterations" \
    --argjson hasMaxIterations "$( [[ -n "$max_iterations" ]] && printf 'true' || printf 'false' )" \
    --arg defaultAdapter "$default_adapter" \
    --argjson hasDefaultAdapter "$( [[ -n "$default_adapter" ]] && printf 'true' || printf 'false' )" \
    --arg genericAdapterCommand "$generic_adapter_command" \
    --argjson hasGenericAdapterCommand "$( [[ -n "$generic_adapter_command" ]] && printf 'true' || printf 'false' )" \
    '{
      workingDir: (if $hasWorkingDir then $workingDir else null end),
      maxIterations: (if $hasMaxIterations then ($maxIterations|tonumber) else null end),
      defaultAdapter: (if $hasDefaultAdapter then $defaultAdapter else null end),
      genericAdapterCommand: (if $hasGenericAdapterCommand then $genericAdapterCommand else null end)
    } | with_entries(select(.value != null))' > "$tmp"
  mv "$tmp" "$AR_CONFIG_PATH"
}
