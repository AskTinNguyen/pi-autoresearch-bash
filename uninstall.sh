#!/usr/bin/env bash
set -euo pipefail

DEFAULT_PREFIX="${HOME}/.local"
DEFAULT_BIN_DIR="${DEFAULT_PREFIX}/bin"
DEFAULT_INSTALL_DIR="${HOME}/.local/share/pi-autoresearch-bash"

usage() {
  cat <<'EOF'
Usage: uninstall.sh [options]

Options:
  --prefix <dir>       Prefix used during install (default: ~/.local)
  --bin-dir <dir>      Directory containing the autoresearch shim
  --install-dir <dir>  Installed repo directory
  -h, --help           Show this help
EOF
}

info() {
  printf '[uninstall] %s\n' "$*"
}

die() {
  printf '[uninstall] %s\n' "$*" >&2
  exit 1
}

main() {
  local prefix="$DEFAULT_PREFIX"
  local bin_dir="$DEFAULT_BIN_DIR"
  local install_dir="$DEFAULT_INSTALL_DIR"
  local prefix_overridden=0
  local bin_dir_overridden=0
  local install_dir_overridden=0

  while (( "$#" )); do
    case "$1" in
      --prefix)
        prefix="$2"
        prefix_overridden=1
        shift 2
        ;;
      --bin-dir)
        bin_dir="$2"
        bin_dir_overridden=1
        shift 2
        ;;
      --install-dir)
        install_dir="$2"
        install_dir_overridden=1
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1"
        ;;
    esac
  done

  if [[ "$prefix_overridden" == "1" ]]; then
    if [[ "$bin_dir_overridden" == "0" ]]; then
      bin_dir="$prefix/bin"
    fi
    if [[ "$install_dir_overridden" == "0" ]]; then
      install_dir="${prefix}/share/pi-autoresearch-bash"
    fi
  fi

  rm -f "$bin_dir/autoresearch"
  rm -rf "$install_dir"

  info "Removed $bin_dir/autoresearch and $install_dir"
}

main "$@"
