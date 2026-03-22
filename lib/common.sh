#!/usr/bin/env bash
set -euo pipefail

AR_TOOL_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AR_COLOR=1
if [[ ! -t 1 ]] || [[ "${NO_COLOR:-}" == "1" ]]; then
  AR_COLOR=0
fi

ar_color() {
  local code="$1"
  shift
  if [[ "$AR_COLOR" == "1" ]]; then
    printf '\033[%sm%s\033[0m' "$code" "$*"
  else
    printf '%s' "$*"
  fi
}

ar_info() {
  printf '%s\n' "$(ar_color '36' "[autoresearch]") $*"
}

ar_warn() {
  printf '%s\n' "$(ar_color '33' "[autoresearch]") $*" >&2
}

ar_error() {
  printf '%s\n' "$(ar_color '31' "[autoresearch]") $*" >&2
}

ar_die() {
  ar_error "$*"
  exit 1
}

ar_require_cmd() {
  local cmd="$1"
  command -v "$cmd" >/dev/null 2>&1 || ar_die "Missing required command: $cmd"
}

ar_abs_path() {
  local input="$1"
  if [[ "$input" = /* ]]; then
    printf '%s\n' "$input"
  else
    (cd "$PWD" && cd "$(dirname "$input")" && printf '%s/%s\n' "$PWD" "$(basename "$input")")
  fi
}

ar_now_ms() {
  if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PY'
import time
print(int(time.time() * 1000))
PY
  elif command -v perl >/dev/null 2>&1; then
    perl -MTime::HiRes=time -e 'printf("%d\n", time()*1000)'
  else
    printf '%s000\n' "$(date +%s)"
  fi
}

ar_ms_to_seconds() {
  local start_ms="$1"
  local end_ms="$2"
  awk -v start="$start_ms" -v end="$end_ms" 'BEGIN { printf "%.3f", (end - start) / 1000 }'
}

ar_trim() {
  local value="$*"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  printf '%s' "$value"
}

ar_json_escape() {
  jq -Rn --arg value "$*" '$value'
}

ar_join_by() {
  local delimiter="$1"
  shift || true
  local out=""
  local item
  for item in "$@"; do
    if [[ -z "$out" ]]; then
      out="$item"
    else
      out+="$delimiter$item"
    fi
  done
  printf '%s' "$out"
}

ar_bool() {
  case "${1:-}" in
    1|true|TRUE|yes|YES|on|ON) printf '1' ;;
    *) printf '0' ;;
  esac
}

ar_temp_file() {
  mktemp "${TMPDIR:-/tmp}/autoresearch.XXXXXX"
}

ar_hostname() {
  hostname 2>/dev/null || printf 'unknown-host'
}

ar_process_command() {
  local pid="$1"
  ps -p "$pid" -o command= 2>/dev/null | sed -e 's/^[[:space:]]*//' || true
}
