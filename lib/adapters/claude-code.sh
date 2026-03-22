#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/common.sh"

ar_adapter_claude_code() {
  local prompt_file="$1"
  local result_file="$2"
  local schema
  schema="$(<"$AR_TOOL_ROOT/templates/adapter-result.schema.json")"

  ar_require_cmd claude

  local model_args=()
  if [[ -n "${AUTORESEARCH_CLAUDE_MODEL:-}" ]]; then
    model_args+=(--model "$AUTORESEARCH_CLAUDE_MODEL")
  fi

  local permission_mode="${AUTORESEARCH_CLAUDE_PERMISSION_MODE:-bypassPermissions}"
  local output
  if ! output="$(
      cd "$AR_WORK_DIR"
      claude \
        --print \
        --output-format json \
        --json-schema "$schema" \
        --permission-mode "$permission_mode" \
        --dangerously-skip-permissions \
        --add-dir "$AR_WORK_DIR" \
        "${model_args[@]}" \
        "$(<"$prompt_file")" 2>&1
    )"; then
    ar_die "claude adapter failed: $output"
  fi

  printf '%s\n' "$output" > "$result_file"
}
