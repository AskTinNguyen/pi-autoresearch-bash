#!/usr/bin/env bash
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$TESTS_DIR/.." && pwd)"

cd "$ROOT_DIR"

mapfile -t TEST_FILES < <(find "$TESTS_DIR" -maxdepth 1 -type f -name 'test_*.sh' | sort)

if [[ "${#TEST_FILES[@]}" -eq 0 ]]; then
  printf 'No tests found under %s\n' "$TESTS_DIR" >&2
  exit 1
fi

pass_count=0
fail_count=0

for test_file in "${TEST_FILES[@]}"; do
  printf '==> %s\n' "$(basename "$test_file")"
  if bash "$test_file"; then
    printf 'PASS %s\n\n' "$(basename "$test_file")"
    pass_count=$((pass_count + 1))
  else
    printf 'FAIL %s\n\n' "$(basename "$test_file")" >&2
    fail_count=$((fail_count + 1))
  fi
done

printf 'Summary: %s passed, %s failed\n' "$pass_count" "$fail_count"

if [[ "$fail_count" -ne 0 ]]; then
  exit 1
fi
