#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ar_git_short_head() {
  git -C "$AR_WORK_DIR" rev-parse --short=7 HEAD 2>/dev/null || printf 'unknown'
}

ar_git_is_clean() {
  git -C "$AR_WORK_DIR" diff --quiet --ignore-submodules -- && git -C "$AR_WORK_DIR" diff --cached --quiet --ignore-submodules --
}

ar_git_commit_keep() {
  local description="$1"
  local metric_name="$2"
  local metric_value="$3"
  local metrics_json="$4"

  local result_json commit_message add_output commit_output
  result_json="$(jq -nc --arg status keep --arg metricName "$metric_name" --argjson metric "$metric_value" --argjson metrics "$metrics_json" '{status: $status} + {($metricName): $metric} + $metrics')"
  commit_message="$description

Result: $result_json"

  add_output="$(git -C "$AR_WORK_DIR" add -A 2>&1 || true)"
  if ! git -C "$AR_WORK_DIR" diff --cached --quiet --ignore-submodules --; then
    if ! commit_output="$(git -C "$AR_WORK_DIR" commit -m "$commit_message" 2>&1)"; then
      ar_warn "git commit failed: ${commit_output:-unknown error}"
      printf '%s\n' ""
      return 0
    fi
    printf '%s\n' "$(sed -n '1p' <<<"$commit_output")"
    return 0
  fi

  if [[ -n "$add_output" ]]; then
    ar_warn "git add output: $add_output"
  fi
  printf '%s\n' "nothing to commit"
}

ar_git_revert_non_keep() {
  local protected=()
  local path
  for path in "$AR_JSONL_PATH" "$AR_MD_PATH" "$AR_IDEAS_PATH" "$AR_SH_PATH" "$AR_CHECKS_PATH" "$AR_ADAPTER_STUB_PATH" "$AR_CONFIG_PATH"; do
    [[ -e "$path" ]] && protected+=("$path")
  done

  if [[ ${#protected[@]} -gt 0 ]]; then
    git -C "$AR_WORK_DIR" add "${protected[@]}" >/dev/null 2>&1 || true
  fi

  git -C "$AR_WORK_DIR" checkout -- . >/dev/null 2>&1 || true
  git -C "$AR_WORK_DIR" clean -fd >/dev/null 2>&1 || true
}
