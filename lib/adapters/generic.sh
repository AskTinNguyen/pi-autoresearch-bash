#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/common.sh"

ar_adapter_generic() {
  local prompt_file="$1"
  local result_file="$2"
  local cmd="${AUTORESEARCH_GENERIC_ADAPTER_CMD:-${AR_GENERIC_ADAPTER_CMD_CONFIG:-}}"
  [[ -n "$cmd" ]] || {
    AR_ADAPTER_ERROR="set AUTORESEARCH_GENERIC_ADAPTER_CMD for the generic adapter"
    return 1
  }

  local stdout_file stderr_file
  stdout_file="$(ar_temp_file)"
  stderr_file="$(ar_temp_file)"

  if ! (
      cd "$AR_WORK_DIR"
      bash -lc "$cmd" < "$prompt_file" > "$stdout_file" 2> "$stderr_file"
    ); then
    AR_ADAPTER_ERROR="generic adapter failed: $(<"$stderr_file")"
    return 1
  fi

  if [[ ! -s "$stdout_file" ]]; then
    AR_ADAPTER_ERROR="generic adapter produced no output"
    return 1
  fi

  cp "$stdout_file" "$result_file"
  return 0
}
