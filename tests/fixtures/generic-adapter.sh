#!/usr/bin/env bash
set -euo pipefail

write_script() {
  local path="$1"
  local body="$2"
  cat > "$path" <<EOF
#!/usr/bin/env bash
set -euo pipefail

$body
EOF
  chmod +x "$path"
}

record_attempt() {
  local count=1
  if [[ -n "${AR_ADAPTER_ATTEMPT_FILE:-}" ]]; then
    if [[ -f "$AR_ADAPTER_ATTEMPT_FILE" ]]; then
      count="$(<"$AR_ADAPTER_ATTEMPT_FILE")"
      count=$((count + 1))
    fi
    printf '%s\n' "$count" > "$AR_ADAPTER_ATTEMPT_FILE"
  fi
  printf '%s\n' "$count"
}

main() {
  cat >/dev/null || true

  local attempt
  attempt="$(record_attempt)"
  local invalid_until="${AR_ADAPTER_INVALID_UNTIL:-0}"
  if (( attempt <= invalid_until )); then
    printf '{invalid-json\n'
    exit 0
  fi

  if [[ -n "${AR_ADAPTER_WRITE_BENCHMARK_BODY:-}" ]]; then
    write_script "$PWD/autoresearch.sh" "$AR_ADAPTER_WRITE_BENCHMARK_BODY"
  fi

  if [[ -n "${AR_ADAPTER_WRITE_CHECKS_BODY:-}" ]]; then
    write_script "$PWD/autoresearch.checks.sh" "$AR_ADAPTER_WRITE_CHECKS_BODY"
  fi

  if [[ -n "${AR_ADAPTER_TOUCH_PATH:-}" ]]; then
    printf '%s\n' "${AR_ADAPTER_TOUCH_CONTENT:-updated}" > "$PWD/${AR_ADAPTER_TOUCH_PATH}"
  fi

  jq -nc \
    --arg description "${AR_ADAPTER_DESCRIPTION:-generic adapter experiment}" \
    --arg hypothesis "${AR_ADAPTER_HYPOTHESIS:-test hypothesis}" \
    --arg notes "${AR_ADAPTER_NOTES:-}" \
    --argjson ideas "${AR_ADAPTER_IDEAS_JSON:-[]}" \
    '{
      description: $description,
      hypothesis: $hypothesis,
      notes: (if $notes == "" then null else $notes end),
      ideas: $ideas
    }'
}

main "$@"
