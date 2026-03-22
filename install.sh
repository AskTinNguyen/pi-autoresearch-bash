#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_PREFIX="${HOME}/.local"
DEFAULT_BIN_DIR="${DEFAULT_PREFIX}/bin"
DEFAULT_INSTALL_DIR="${HOME}/.local/share/pi-autoresearch-bash"

detect_source_dir() {
  if [[ -f "$SCRIPT_DIR/bin/autoresearch" && -f "$SCRIPT_DIR/lib/core.sh" ]]; then
    printf '%s\n' "$SCRIPT_DIR"
  fi
}

usage() {
  cat <<'EOF'
Usage: install.sh [options]

Install pi-autoresearch-bash into a user-local prefix and create an
`autoresearch` shim on PATH.

Options:
  --prefix <dir>       Prefix for the install (default: ~/.local)
  --bin-dir <dir>      Directory for the autoresearch shim
  --install-dir <dir>  Directory for the installed repo copy
  --source-dir <dir>   Copy from a local checkout instead of cloning
  --repo-url <url>     Clone from a git URL when no local source is available
  --force              Replace an existing install
  -h, --help           Show this help

Examples:
  ./install.sh
  ./install.sh --prefix "$HOME/.local"
  curl -fsSL https://example.com/install.sh | bash -s -- --repo-url https://github.com/your-org/pi-autoresearch-bash.git
EOF
}

info() {
  printf '[install] %s\n' "$*"
}

die() {
  printf '[install] %s\n' "$*" >&2
  exit 1
}

copy_source_tree() {
  local source_dir="$1"
  local install_dir="$2"
  mkdir -p "$install_dir"
  cp -R "$source_dir"/. "$install_dir"
}

main() {
  local prefix="$DEFAULT_PREFIX"
  local bin_dir="$DEFAULT_BIN_DIR"
  local install_dir="$DEFAULT_INSTALL_DIR"
  local source_dir=""
  local repo_url=""
  local force=0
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
      --source-dir)
        source_dir="$2"
        shift 2
        ;;
      --repo-url)
        repo_url="$2"
        shift 2
        ;;
      --force)
        force=1
        shift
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

  command -v bash >/dev/null 2>&1 || die "bash is required"
  command -v git >/dev/null 2>&1 || die "git is required"
  command -v jq >/dev/null 2>&1 || die "jq is required"

  if [[ -z "$source_dir" ]]; then
    source_dir="$(detect_source_dir)"
  fi

  if [[ -d "$install_dir" ]]; then
    if [[ "$force" == "1" ]]; then
      rm -rf "$install_dir"
    else
      die "Install directory already exists: $install_dir (use --force to replace it)"
    fi
  fi

  mkdir -p "$bin_dir"

  if [[ -n "$source_dir" ]]; then
    [[ -d "$source_dir" ]] || die "source dir does not exist: $source_dir"
    info "Installing from local source: $source_dir"
    copy_source_tree "$source_dir" "$install_dir"
  else
    [[ -n "$repo_url" ]] || die "Provide --repo-url when install.sh is not run from a repo checkout"
    info "Cloning from $repo_url"
    git clone --depth 1 "$repo_url" "$install_dir"
  fi

  cat > "$bin_dir/autoresearch" <<EOF
#!/usr/bin/env bash
exec "$install_dir/bin/autoresearch" "\$@"
EOF
  chmod +x "$bin_dir/autoresearch"

  "$bin_dir/autoresearch" --help >/dev/null

  info "Installed pi-autoresearch-bash to $install_dir"
  info "Command shim created at $bin_dir/autoresearch"
  case ":${PATH:-}:" in
    *":$bin_dir:"*) ;;
    *)
      info "Add $bin_dir to PATH if autoresearch is not found in new shells."
      ;;
  esac
  info "Next: cd /path/to/your/repo && autoresearch setup --metric-name total_ms --benchmark-command 'your benchmark command'"
}

main "$@"
