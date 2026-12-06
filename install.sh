#!/usr/bin/env bash
# Install prebuilt Basalt Linux x64 (RTX 3090 / sm_86) binaries, server, configs, and helper scripts.
set -euo pipefail

REPO="${BASALT_LINUX_REPO:-cicalooo/basalt-linux}"
PREFIX="${BASALT_PREFIX:-/opt/basalt}"
TAG="${BASALT_LINUX_TAG:-latest}"
SETUP_VENV=1
FORCE=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Install prebuilt Basalt (sm_86 / RTX 3090) into PREFIX (default: /opt/basalt).

Options:
  --prefix DIR   Install root (default: /opt/basalt)
  --tag TAG      GitHub release tag (default: latest)
  --no-venv      Skip creating PREFIX/.venv and installing requirements.txt
  --force        Proceed even if GPU compute capability is not 8.6
  -h, --help     Show this help message

Environment: BASALT_PREFIX, BASALT_LINUX_TAG, BASALT_LINUX_REPO
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prefix) PREFIX="$2"; shift 2 ;;
    --tag) TAG="$2"; shift 2 ;;
    --no-venv) SETUP_VENV=0; shift ;;
    --force) FORCE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

need() {
  command -v "$1" >/dev/null || {
    printf 'install.sh: missing required command: %s\n' "$1" >&2
    exit 1
  }
}

need curl
need tar
need sha256sum

if command -v nvidia-smi >/dev/null; then
  cap="$(nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -n1 | tr -d '[:space:]')"
  gpu="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n1 || true)"
  printf 'GPU: %s (compute %s)\n' "${gpu:-unknown}" "${cap:-unknown}"

  case "$cap" in
    8.6)
      asset="basalt-linux-x64-sm86.tar.gz"
      ;;
    12.0|12.1)
      if [[ "$FORCE" -ne 1 ]]; then
        printf 'install.sh: RTX 50-series / Blackwell needs an sm_120/sm_121 build.\n' >&2
        printf 'This release targets RTX 3090 (sm_86). Use upstream: https://github.com/jesdga95/basalt\n' >&2
        exit 1
      fi
      asset="basalt-linux-x64-sm86.tar.gz"
      ;;
    *)
      if [[ "$FORCE" -ne 1 ]]; then
        printf 'install.sh: this release targets RTX 3090 (compute 8.6), detected %s.\n' "${cap:-unknown}" >&2
        printf 'Pass --force to install anyway.\n' >&2
        exit 1
      fi
      asset="basalt-linux-x64-sm86.tar.gz"
      ;;
  esac
else
  if [[ "$FORCE" -ne 1 ]]; then
    printf 'install.sh: nvidia-smi not found. Install an NVIDIA driver (CUDA 13 / 580+), or pass --force.\n' >&2
    exit 1
  fi
  asset="basalt-linux-x64-sm86.tar.gz"
fi

if [[ "$TAG" == latest ]]; then
  base="https://github.com/${REPO}/releases/latest/download"
else
  base="https://github.com/${REPO}/releases/download/${TAG}"
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
printf 'Downloading %s...\n' "$asset"
curl -fL --retry 3 -o "$tmp/$asset" "$base/$asset"
curl -fL --retry 3 -o "$tmp/SHA256SUMS.txt" "$base/SHA256SUMS.txt"
(
  cd "$tmp"
  grep -F " $asset" SHA256SUMS.txt | sha256sum --check --strict
)

use_sudo=0
if [[ ! -w "$(dirname "$PREFIX")" ]] || { [[ -e "$PREFIX" ]] && [[ ! -w "$PREFIX" ]]; }; then
  if [[ "$(id -u)" -ne 0 ]]; then
    use_sudo=1
    printf 'install.sh: %s is not writable; using sudo\n' "$PREFIX"
  fi
fi

run_priv() {
  if [[ "$use_sudo" -eq 1 ]]; then
    sudo "$@"
  else
    "$@"
  fi
}

run_priv mkdir -p "$PREFIX"
run_priv tar -xzf "$tmp/$asset" --strip-components=1 -C "$PREFIX"
run_priv chmod 0755 "$PREFIX"/bin/* "$PREFIX"/scripts/*

if [[ "$SETUP_VENV" -eq 1 ]]; then
  if command -v python3 >/dev/null; then
    printf 'Setting up Python venv in %s/.venv...\n' "$PREFIX"
    run_priv python3 -m venv "$PREFIX/.venv"
    run_priv "$PREFIX/.venv/bin/python" -m pip install --upgrade pip
    run_priv "$PREFIX/.venv/bin/pip" install -r "$PREFIX/requirements.txt"
  else
    printf 'install.sh: warning: python3 not found; skipping .venv setup (needed for basalt serve).\n' >&2
  fi
fi

"$PREFIX/bin/basalt" --version
printf 'Installed Basalt (sm_86) to %s\n' "$PREFIX"
printf 'Next steps:\n'
printf '  %s/scripts/get-model.sh\n' "$PREFIX"
printf '  %s/bin/basalt serve --config %s/configs/rtx3090-parasyte-vision.json\n' "$PREFIX" "$PREFIX"
