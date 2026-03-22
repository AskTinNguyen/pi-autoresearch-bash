#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"
# shellcheck source=lib/state.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/state.sh"

# shellcheck source=lib/adapters/claude-code.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/adapters/claude-code.sh"
# shellcheck source=lib/adapters/codex-cli.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/adapters/codex-cli.sh"
# shellcheck source=lib/adapters/generic.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/adapters/generic.sh"

AR_ADAPTER_RESULT_JSON=""
AR_ADAPTER_DESCRIPTION=""
AR_ADAPTER_HYPOTHESIS=""
AR_ADAPTER_NOTES=""
AR_ADAPTER_IDEAS_JSON='[]'
AR_ADAPTER_ERROR=""
AR_ADAPTER_ATTEMPT_COUNT=0

ar_adapter_reset() {
  AR_ADAPTER_RESULT_JSON='{}'
  AR_ADAPTER_DESCRIPTION=''
  AR_ADAPTER_HYPOTHESIS=''
  AR_ADAPTER_NOTES=''
  AR_ADAPTER_IDEAS_JSON='[]'
  AR_ADAPTER_ERROR=''
  AR_ADAPTER_ATTEMPT_COUNT=0
}

ar_adapter_recent_runs_text() {
  local limit="${1:-5}"
  local total="${#AR_STATE_RUN_STATUS[@]}"
  local start=0
  local i reason
  if (( total > limit )); then
    start=$((total - limit))
  fi
  for ((i = start; i < total; i++)); do
    [[ "${AR_STATE_RUN_SEGMENTS[$i]}" == "$AR_STATE_CURRENT_SEGMENT" ]] || continue
    reason="${AR_STATE_RUN_FAILURE_REASONS[$i]}"
    printf -- '- run #%s | status=%s | metric=%s | commit=%s | adapter=%s | description=%s' \
      "$((i + 1))" \
      "${AR_STATE_RUN_STATUS[$i]}" \
      "${AR_STATE_RUN_METRICS[$i]}" \
      "${AR_STATE_RUN_COMMITS[$i]}" \
      "${AR_STATE_RUN_ADAPTERS[$i]:-unknown}" \
      "${AR_STATE_RUN_DESCRIPTIONS[$i]}"
    if [[ -n "$reason" ]]; then
      printf ' | reason=%s' "$reason"
    fi
    printf '\n'
  done
}

ar_adapter_ideas_context() {
  if [[ ! -f "$AR_IDEAS_PATH" ]]; then
    return 0
  fi
  local bullets
  bullets="$(grep -E '^[[:space:]]*-' "$AR_IDEAS_PATH" | head -10 || true)"
  [[ -n "$bullets" ]] || return 0
  cat <<EOF
Existing ideas backlog (top items):
$bullets
EOF
}

ar_build_agent_prompt() {
  local adapter_name="$1"
  local extra_context="${2:-}"
  local ideas_note=""
  local current_best="${AR_STATE_BEST_METRIC:-}"
  local confidence_note=""
  local secondary_note="none tracked yet"
  local ideas_instruction="If you discover good but deferred ideas, include them in the JSON ideas array."
  if [[ -f "$AR_IDEAS_PATH" ]]; then
    ideas_note="- $AR_IDEAS_PATH (prune stale items, keep only promising unresolved ideas)"
  fi
  if [[ "$AR_STATE_CONFIDENCE" != "null" ]]; then
    confidence_note="Current confidence score: ${AR_STATE_CONFIDENCE}x noise floor."
  fi
  if (( ${#AR_STATE_SECONDARY_NAMES[@]} > 0 )); then
    secondary_note="$(ar_join_by ', ' "${AR_STATE_SECONDARY_NAMES[@]}")"
  fi

  cat <<EOF
You are performing exactly one autoresearch iteration in this repository.

Read these files first:
- $AR_MD_PATH
- $AR_JSONL_PATH (if it exists)
${ideas_note:-}

Rules:
1. Make one coherent experiment aimed at improving the primary metric.
2. Do not commit, revert, clean the repo, or manage the loop.
3. Do not run ./autoresearch.sh or ./autoresearch.checks.sh yourself.
4. You may update source files, autoresearch.md, autoresearch.sh, autoresearch.checks.sh, and autoresearch.ideas.md if justified.
5. Keep the benchmark honest. Do not cheat by shrinking fixtures, skipping workload paths, delaying work until after measurement, or hiding work from the benchmark.
6. Keep the metric schema stable. Do not remove existing secondary metrics from benchmark output.
7. Return JSON only matching the provided schema. No prose, no markdown fences, no explanation before or after the JSON.
8. ${ideas_instruction}

Current session summary:
- Name: ${AR_STATE_NAME:-unnamed}
- Primary metric: ${AR_STATE_METRIC_NAME} (${AR_STATE_METRIC_UNIT:-unitless}, ${AR_STATE_DIRECTION} is better)
- Secondary metrics tracked: ${secondary_note}
- Baseline: ${AR_STATE_BASELINE_METRIC:-unknown}
- Best kept: ${current_best:-unknown}
- Current segment: ${AR_STATE_CURRENT_SEGMENT}
- Current segment run counts: kept=${AR_STATE_KEEP_COUNT}, discarded=${AR_STATE_DISCARD_COUNT}, crashed=${AR_STATE_CRASH_COUNT}, checks_failed=${AR_STATE_CHECKS_FAILED_COUNT}
- ${confidence_note:-Confidence score: not available yet.}

Recent runs:
$(ar_adapter_recent_runs_text 5)
$(ar_adapter_ideas_context)
${extra_context}

Output JSON fields:
- description: short summary of the single experiment attempted
- hypothesis: why this may improve the primary metric
- notes: optional extra implementation notes
- ideas: optional list of deferred ideas
EOF
}

ar_adapter_validate_result_file() {
  local json_file="$1"
  ar_require_cmd jq
  if ! jq -e . "$json_file" >/dev/null 2>&1; then
    AR_ADAPTER_ERROR="adapter returned invalid JSON"
    return 1
  fi
  if ! jq -e '
      (type == "object") and
      (.description? | type == "string") and
      (.hypothesis? | type == "string") and
      ((.notes? // "") | type == "string") and
      ((.ideas? // []) | type == "array") and
      (((.ideas? // []) | all(.[]?; type == "string")))
    ' "$json_file" >/dev/null 2>&1; then
    AR_ADAPTER_ERROR="adapter JSON did not match required schema"
    return 1
  fi
  return 0
}

ar_adapter_parse_result() {
  local json_file="$1"
  if ! ar_adapter_validate_result_file "$json_file"; then
    return 1
  fi
  AR_ADAPTER_RESULT_JSON="$(jq -c . "$json_file")"
  AR_ADAPTER_DESCRIPTION="$(jq -r '.description' "$json_file")"
  AR_ADAPTER_HYPOTHESIS="$(jq -r '.hypothesis' "$json_file")"
  AR_ADAPTER_NOTES="$(jq -r '.notes // ""' "$json_file")"
  AR_ADAPTER_IDEAS_JSON="$(jq -c '.ideas // []' "$json_file")"
  return 0
}

ar_adapter_append_ideas() {
  local ideas_json="$1"
  [[ -n "$ideas_json" && "$ideas_json" != "[]" && "$ideas_json" != "null" ]] || return 0
  touch "$AR_IDEAS_PATH"
  local idea
  while IFS= read -r idea; do
    [[ -n "$idea" ]] || continue
    if ! grep -Fqx -- "- $idea" "$AR_IDEAS_PATH" 2>/dev/null; then
      printf -- '- %s\n' "$idea" >> "$AR_IDEAS_PATH"
    fi
  done < <(jq -r '.[]' <<<"$ideas_json")
}

ar_adapter_invoke_once() {
  local adapter_name="$1"
  local prompt_file="$2"
  local result_file="$3"
  case "$adapter_name" in
    claude-code) ar_adapter_claude_code "$prompt_file" "$result_file" ;;
    codex-cli) ar_adapter_codex_cli "$prompt_file" "$result_file" ;;
    generic) ar_adapter_generic "$prompt_file" "$result_file" ;;
    *) AR_ADAPTER_ERROR="unsupported adapter: $adapter_name"; return 1 ;;
  esac
}

ar_run_adapter() {
  local adapter_name="$1"
  local prompt_file result_file max_attempts attempt extra_context
  ar_adapter_reset

  prompt_file="$(ar_temp_file)"
  result_file="$(ar_temp_file)"
  max_attempts="${AUTORESEARCH_ADAPTER_ATTEMPTS:-2}"
  extra_context=""

  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    AR_ADAPTER_ATTEMPT_COUNT="$attempt"
    ar_build_agent_prompt "$adapter_name" "$extra_context" > "$prompt_file"

    if ar_adapter_invoke_once "$adapter_name" "$prompt_file" "$result_file" && ar_adapter_parse_result "$result_file"; then
      ar_adapter_append_ideas "$AR_ADAPTER_IDEAS_JSON"
      return 0
    fi

    extra_context=$(cat <<EOF

The previous adapter response was invalid.
Reason: ${AR_ADAPTER_ERROR:-unknown error}
Retry now.
Return JSON only.
Do not wrap it in markdown.
Do not explain the failure.
EOF
)
  done

  ar_die "Adapter failed after ${max_attempts} attempts: ${AR_ADAPTER_ERROR:-unknown error}"
}
