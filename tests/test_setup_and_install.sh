#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/testlib.sh"

test_setup_bootstraps_generic_repo() {
  local repo output status last_status
  repo="$(make_test_repo)"

  run_capture output status \
    "$AUTORESEARCH_BIN" setup \
    --project-dir "$repo" \
    --name "Setup Smoke" \
    --objective "Bootstrap quickly" \
    --metric-name total_ms \
    --metric-unit ms \
    --direction lower \
    --benchmark-command 'printf "METRIC total_ms=100\n"' \
    --adapter generic

  assert_eq "0" "$status" "setup should succeed"
  assert_contains "$output" "Setup complete."
  assert_file_exists "$repo/autoresearch.adapter.sh"
  assert_executable "$repo/autoresearch.adapter.sh"
  assert_json_file_expr "$repo/autoresearch.config.json" '.defaultAdapter == "generic" and .genericAdapterCommand == "./autoresearch.adapter.sh"'

  run_capture output status \
    "$AUTORESEARCH_BIN" run --project-dir "$repo"

  assert_eq "0" "$status" "run should use configured generic adapter"
  last_status="$(jsonl_last_result_field "$repo" '.status')"
  assert_eq "discard" "$last_status" "generic stub should produce a non-improving experiment by default"
}

test_install_and_uninstall_scripts() {
  local install_root bin_dir install_dir output status
  install_root="$(mktemp -d "${TMPDIR:-/tmp}/pi-autoresearch-install.XXXXXX")"
  AR_TEST_TMP_DIRS+=("$install_root")
  bin_dir="$install_root/bin"
  install_dir="$install_root/share/pi-autoresearch-bash"

  run_capture output status \
    bash "$INSTALL_SCRIPT" \
    --prefix "$install_root" \
    --source-dir "$REPO_ROOT"

  assert_eq "0" "$status" "install.sh should succeed from a local source dir"
  assert_executable "$bin_dir/autoresearch"
  assert_file_exists "$install_dir/bin/autoresearch"
  assert_contains "$output" "Installed pi-autoresearch-bash"

  run_capture output status \
    env PATH="$bin_dir:$PATH" autoresearch --help

  assert_eq "0" "$status" "installed autoresearch shim should run"
  assert_contains "$output" "Usage: autoresearch"

  run_capture output status \
    bash "$UNINSTALL_SCRIPT" --prefix "$install_root"

  assert_eq "0" "$status" "uninstall.sh should succeed"
  assert_not_exists "$bin_dir/autoresearch"
  assert_not_exists "$install_dir"
}

test_setup_bootstraps_generic_repo
test_install_and_uninstall_scripts
