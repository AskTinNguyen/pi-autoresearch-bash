#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

mapfile -t bash_files < <(cd "$REPO_ROOT" && rg --files bin lib tests -g '*.sh' | sort)

[[ "${#bash_files[@]}" -gt 0 ]] || fail "no bash files found"

for file in "${bash_files[@]}"; do
  bash -n "$REPO_ROOT/$file"
done
