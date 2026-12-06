#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$ROOT/basalt"
VENV_DIR="$SRC_DIR/.venv"
PYTHON_BIN="${PYTHON_BIN:-python3}"

if [ ! -d "$SRC_DIR" ]; then
  echo "error: $SRC_DIR does not exist. Run scripts/fetch-source.sh first." >&2
  exit 1
fi

install_venv() {
  local py="$1"
  rm -rf "$VENV_DIR"
  echo "Creating venv with $py ($("$py" --version))..."
  "$py" -m venv "$VENV_DIR"
  "$VENV_DIR/bin/python" -m pip install --upgrade pip
  "$VENV_DIR/bin/pip" install -r "$SRC_DIR/requirements.txt" -r "$SRC_DIR/requirements-test.txt"
}

if ! install_venv "$PYTHON_BIN"; then
  FALLBACK_PY=""
  if [ -x "$HOME/.local/bin/python3.13" ]; then
    FALLBACK_PY="$HOME/.local/bin/python3.13"
  elif command -v python3.13 >/dev/null 2>&1; then
    FALLBACK_PY="$(command -v python3.13)"
  fi

  if [ -n "$FALLBACK_PY" ] && [ "$FALLBACK_PY" != "$PYTHON_BIN" ]; then
    echo "warning: pip install failed with $PYTHON_BIN; retrying with $FALLBACK_PY..." >&2
    install_venv "$FALLBACK_PY"
  else
    echo "error: venv setup failed with $PYTHON_BIN and no python3.13 fallback found." >&2
    exit 1
  fi
fi

echo "Python environment ready at $VENV_DIR"
