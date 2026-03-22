#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

declare -gA AR_PARSED_METRICS=()
declare -ga AR_PARSED_METRIC_NAMES=()
AR_PARSED_PRIMARY=""
AR_DENIED_METRIC_NAMES=("__proto__" "constructor" "prototype")

ar_metric_reset() {
  AR_PARSED_PRIMARY=""
  AR_PARSED_METRIC_NAMES=()
  AR_PARSED_METRICS=()
}

ar_metric_infer_unit() {
  local name="$1"
  case "$name" in
    *µs) printf 'µs' ;;
    *_ms) printf 'ms' ;;
    *_s|*_sec) printf 's' ;;
    *_kb) printf 'kb' ;;
    *_mb) printf 'mb' ;;
    *) printf '' ;;
  esac
}

ar_metric_is_numeric() {
  [[ "${1:-}" =~ ^-?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][-+]?[0-9]+)?$ ]]
}

ar_metric_is_better() {
  local current="$1"
  local best="$2"
  local direction="$3"
  awk -v current="$current" -v best="$best" -v direction="$direction" 'BEGIN {
    if (direction == "higher") exit !(current > best)
    exit !(current < best)
  }'
}

ar_metric_abs() {
  awk -v n="$1" 'BEGIN { if (n < 0) n = -n; printf "%.10f", n }'
}

ar_metric_percent_delta() {
  local baseline="$1"
  local value="$2"
  awk -v baseline="$baseline" -v value="$value" 'BEGIN {
    if (baseline == 0) { print "0.0"; exit }
    printf "%.1f", ((value - baseline) / baseline) * 100
  }'
}

ar_metric_median_from_lines() {
  local values=()
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    values+=("$line")
  done
  if [[ ${#values[@]} -eq 0 ]]; then
    printf '0\n'
    return 0
  fi
  printf '%s\n' "${values[@]}" | sort -n | awk '
    { vals[NR] = $1 }
    END {
      if (NR == 0) { print 0; exit }
      mid = int((NR + 1) / 2)
      if (NR % 2 == 1) printf "%.10f\n", vals[mid]
      else printf "%.10f\n", (vals[mid] + vals[mid + 1]) / 2
    }
  '
}

ar_metric_compute_confidence() {
  local baseline="$1"
  local best="$2"
  shift 2 || true
  local values=("$@")
  if [[ ${#values[@]} -lt 3 ]]; then
    printf 'null\n'
    return 0
  fi

  local median
  median="$(printf '%s\n' "${values[@]}" | ar_metric_median_from_lines)"

  local deviations=()
  local value
  for value in "${values[@]}"; do
    deviations+=("$(awk -v a="$value" -v b="$median" 'BEGIN { d = a - b; if (d < 0) d = -d; printf "%.10f", d }')")
  done

  local mad
  mad="$(printf '%s\n' "${deviations[@]}" | ar_metric_median_from_lines)"
  if awk -v mad="$mad" 'BEGIN { exit !(mad == 0) }'; then
    printf 'null\n'
    return 0
  fi

  awk -v baseline="$baseline" -v best="$best" -v mad="$mad" 'BEGIN {
    delta = best - baseline
    if (delta < 0) delta = -delta
    printf "%.4f\n", delta / mad
  }'
}

ar_metric_parse_output_file() {
  local file="$1"
  local primary_metric_name="$2"
  ar_metric_reset

  local line name value denied
  while IFS= read -r line; do
    if [[ "$line" =~ ^METRIC[[:space:]]+([[:alnum:]_.µ]+)=([^[:space:]]+)$ ]]; then
      name="${BASH_REMATCH[1]}"
      value="${BASH_REMATCH[2]}"
      denied=0
      for denied_name in "${AR_DENIED_METRIC_NAMES[@]}"; do
        if [[ "$name" == "$denied_name" ]]; then
          denied=1
          break
        fi
      done
      [[ "$denied" == "0" ]] || continue
      ar_metric_is_numeric "$value" || continue
      if [[ -z "${AR_PARSED_METRICS[$name]+x}" ]]; then
        AR_PARSED_METRIC_NAMES+=("$name")
      fi
      AR_PARSED_METRICS[$name]="$value"
    fi
  done < "$file"

  if [[ -n "${AR_PARSED_METRICS[$primary_metric_name]+x}" ]]; then
    AR_PARSED_PRIMARY="${AR_PARSED_METRICS[$primary_metric_name]}"
  fi
}

ar_metric_metrics_json() {
  local primary_name="$1"
  local json='{}'
  local name
  for name in "${AR_PARSED_METRIC_NAMES[@]}"; do
    [[ "$name" == "$primary_name" ]] && continue
    json="$(jq -nc --argjson obj "$json" --arg name "$name" --arg value "${AR_PARSED_METRICS[$name]}" '$obj + {($name): ($value|tonumber)}')"
  done
  printf '%s\n' "$json"
}

ar_metric_pretty() {
  local value="$1"
  local unit="${2:-}"
  awk -v value="$value" -v unit="$unit" 'BEGIN {
    if (value == int(value)) printf "%d%s", value, unit
    else printf "%.2f%s", value, unit
  }'
}
