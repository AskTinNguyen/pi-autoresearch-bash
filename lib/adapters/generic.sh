#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/common.sh"

ar_adapter_generic() {
  local prompt_file="$1"
  local result_file="$2"
  local cmd="${AUTORESEARCH_GENERIC_ADAPTER_CMD:-}"
  [[ -n "$cmd" ]] || ar_die "Set AUTORESEARCH_GENERIC_ADAPTER_CMD for the generic adapter"

  local stdout_file stderr_file
  stdout_file="$(ar_temp_file)"
  stderr_file="$(ar_temp_file)"

  if ! (
      cd "$AR_WORK_DIR"
      bash -lc "$cmd" < "$prompt_file" > "$stdout_file" 2> "$stderr_file"
    ); then
    ar_die "generic adapter failed: $(<"$stderr_file")"
  fi

  if [[ ! -s "$stdout_file" ]]; then
    ar_die "generic adapter produced no output"
  fi

  cp "$stdout_file" "$result_file"
}
