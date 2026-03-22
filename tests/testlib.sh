#!/usr/bin/env bash
set -euo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
AUTORESEARCH_BIN="$REPO_ROOT/bin/autoresearch"
INSTALL_SCRIPT="$REPO_ROOT/install.sh"
UNINSTALL_SCRIPT="$REPO_ROOT/uninstall.sh"
GENERIC_ADAPTER_FIXTURE="$TESTS_DIR/fixtures/generic-adapter.sh"

declare -a AR_TEST_TMP_DIRS=()

cleanup_test_dirs() {
  local path
  for path in "${AR_TEST_TMP_DIRS[@]}"; do
    [[ -e "$path" ]] && rm -rf "$path"
  done
}

trap cleanup_test_dirs EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local message="${3:-expected '$expected' but got '$actual'}"
  [[ "$actual" == "$expected" ]] || fail "$message"
}

assert_ne() {
  local unexpected="$1"
  local actual="$2"
  local message="${3:-did not expect '$unexpected'}"
  [[ "$actual" != "$unexpected" ]] || fail "$message"
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local message="${3:-expected output to contain '$needle'}"
  [[ "$haystack" == *"$needle"* ]] || fail "$message"
}

assert_file_exists() {
  local path="$1"
  [[ -e "$path" ]] || fail "expected file to exist: $path"
}

assert_not_exists() {
  local path="$1"
  [[ ! -e "$path" ]] || fail "expected path to be absent: $path"
}

assert_executable() {
  local path="$1"
  [[ -x "$path" ]] || fail "expected executable: $path"
}

assert_json_file_expr() {
  local file="$1"
  local expr="$2"
  jq -e "$expr" "$file" >/dev/null || fail "jq assertion failed for $file: $expr"
}

assert_json_expr() {
  local json="$1"
  local expr="$2"
  jq -e "$expr" >/dev/null <<<"$json" || fail "jq assertion failed: $expr"
}

run_capture() {
  local -n output_ref="$1"
  local -n status_ref="$2"
  shift 2

  local captured_output captured_status
  set +e
  captured_output="$("$@" 2>&1)"
  captured_status=$?
  set -e

  output_ref="$captured_output"
  status_ref="$captured_status"
}

make_test_repo() {
  local dir
  dir="$(mktemp -d "${TMPDIR:-/tmp}/pi-autoresearch-bash-test.XXXXXX")"
  AR_TEST_TMP_DIRS+=("$dir")

  git -C "$dir" init -q
  git -C "$dir" config user.name "Autoresearch Test"
  git -C "$dir" config user.email "autoresearch-tests@example.com"

  printf 'seed\n' > "$dir/app.txt"
  git -C "$dir" add app.txt
  git -C "$dir" commit -q -m "Initial commit"

  printf '%s\n' "$dir"
}

init_session() {
  local repo="$1"
  "$AUTORESEARCH_BIN" init \
    --project-dir "$repo" \
    --name "Test Session" \
    --objective "Exercise bash autoresearch paths" \
    --metric-name total_ms \
    --metric-unit ms \
    --direction lower \
    --benchmark-command 'printf "METRIC total_ms=100\n"' \
    --checks-command 'true' >/dev/null
}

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

write_benchmark_script() {
  local repo="$1"
  local body="$2"
  write_script "$repo/autoresearch.sh" "$body"
}

write_checks_script() {
  local repo="$1"
  local body="$2"
  write_script "$repo/autoresearch.checks.sh" "$body"
}

jsonl_result_count() {
  local repo="$1"
  jq -s 'map(select(.type != "config")) | length' "$repo/autoresearch.jsonl"
}

jsonl_last_result() {
  local repo="$1"
  jq -sc 'map(select(.type != "config")) | last' "$repo/autoresearch.jsonl"
}

jsonl_last_result_field() {
  local repo="$1"
  local expr="$2"
  jq -rsc "map(select(.type != \"config\")) | last | $expr" "$repo/autoresearch.jsonl"
}

status_json() {
  local repo="$1"
  "$AUTORESEARCH_BIN" status --project-dir "$repo" --json
}
