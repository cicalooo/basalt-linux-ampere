#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PORT_REPO="${PORT_REPO:-https://github.com/giocom/basalt-3060X2.git}"
PORT_BRANCH="${PORT_BRANCH:-sm86-rtx3060}"
PORT_SHA="${PORT_SHA:-bf3dceaf75170317ae4419620c2b7e192eed241c}"
SRC_DIR="$ROOT/basalt"

if [ ! -d "$SRC_DIR/.git" ]; then
  echo "Cloning $PORT_REPO ($PORT_BRANCH) into $SRC_DIR..."
  git clone --filter=blob:none -b "$PORT_BRANCH" "$PORT_REPO" "$SRC_DIR"
else
  if [ -n "$(git -C "$SRC_DIR" status --porcelain --untracked-files=no)" ]; then
    echo "error: $SRC_DIR has uncommitted changes; aborting to avoid clobbering local edits." >&2
    exit 1
  fi
  if ! git -C "$SRC_DIR" cat-file -e "${PORT_SHA}^{commit}" 2>/dev/null; then
    echo "Fetching $PORT_BRANCH from origin..."
    git -C "$SRC_DIR" fetch --filter=blob:none origin "$PORT_BRANCH"
  fi
fi

git -C "$SRC_DIR" checkout --detach "$PORT_SHA"

shopt -s nullglob
patches=("$ROOT"/patches/*.patch)
shopt -u nullglob

if [ ${#patches[@]} -gt 0 ]; then
  echo "Applying ${#patches[@]} patch(es) from $ROOT/patches/..."
  git -C "$SRC_DIR" am "${patches[@]}"
fi

echo "Source ready at $(git -C "$SRC_DIR" log -1 --format='%h %s')"
