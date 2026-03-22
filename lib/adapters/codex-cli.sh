#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/common.sh"

ar_adapter_codex_cli() {
  local prompt_file="$1"
  local result_file="$2"
  local schema_file="$AR_TOOL_ROOT/templates/adapter-result.schema.json"

  ar_require_cmd codex

  local model_args=()
  if [[ -n "${AUTORESEARCH_CODEX_MODEL:-}" ]]; then
    model_args+=(--model "$AUTORESEARCH_CODEX_MODEL")
  fi

  local output_file
  output_file="$(ar_temp_file)"
  local stderr_file
  stderr_file="$(ar_temp_file)"

  if ! (
      cd "$AR_WORK_DIR"
      codex exec \
        --dangerously-bypass-approvals-and-sandbox \
        --output-schema "$schema_file" \
        --output-last-message "$output_file" \
        -C "$AR_WORK_DIR" \
        "${model_args[@]}" \
        - < "$prompt_file" 2>"$stderr_file"
    ); then
    ar_die "codex adapter failed: $(<"$stderr_file")"
  fi

  if [[ ! -s "$output_file" ]]; then
    ar_die "codex adapter did not write structured output"
  fi

  cp "$output_file" "$result_file"
}
